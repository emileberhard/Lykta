import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization

struct HTTPRequest: Sendable {
    let method: String
    let path: [String]
    let query: [String: String]
    let headers: [String: String]
    let body: [UInt8]

    init(method: String, target: String, headers: [String: String], body: [UInt8]) {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        self.method = method
        path = parts[0].split(separator: "/").map(String.init)
        query = parts.count > 1 ? Self.parse(query: parts[1]) : [:]
        self.headers = headers
        self.body = body
    }

    private static func parse(query: Substring) -> [String: String] {
        var values: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let field = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            values[field[0].formDecoded()] = field.count > 1 ? field[1].formDecoded() : ""
        }
        return values
    }
}

struct HTTPResponse: Sendable {
    let status: Int
    let contentType: String
    let body: [UInt8]
    var headers: [String: String] = [:]

    static let noContent = HTTPResponse(status: 204, contentType: "text/plain", body: [])
}

final class HTTPServer: Sendable {
    private let host: String
    private let port: Int
    private let bodyLimit: @Sendable (_ method: String, _ target: String) -> Int
    private let shutdown: Shutdown
    private let handler: @Sendable (HTTPRequest) async -> HTTPResponse
    private let inFlight = Atomic<Int>(0)

    init(host: String, port: Int, bodyLimit: @escaping @Sendable (_ method: String, _ target: String) -> Int, shutdown: Shutdown,
         handler: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) {
        self.host = host
        self.port = port
        self.bodyLimit = bodyLimit
        self.shutdown = shutdown
        self.handler = handler
    }

    func run(alongside work: @escaping @Sendable () async throws -> Void) async throws {
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .bind(host: host, port: port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    let admission = self.shutdown.maintenance.map(RequestAdmission.init)
                    try Self.configure(channel.pipeline.syncOperations, admission: admission)
                    let connection = try NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>(wrappingChannelSynchronously: channel)
                    return (connection, NIOLoopBound(admission, eventLoop: channel.eventLoop))
                }
            }
        try await withThrowingDiscardingTaskGroup { group in
            group.addTask { [shutdown] in
                try await work()
                shutdown.startClosing()
                try await server.channel.close()
            }
            try await withThrowingDiscardingTaskGroup { connections in
                do {
                    try await server.executeThenClose { accepted in
                        for try await (connection, admission) in accepted {
                            connections.addTask { [self] in
                                defer { withExtendedLifetime(admission) {} }
                                try? await serve(connection)
                            }
                        }
                    }
                } catch {
                    guard shutdown.isRequested else { throw error }
                }
                guard shutdown.isRequested else { throw ListenerClosed() }
                let deadline = ContinuousClock.now + Shutdown.drainLimit
                while inFlight.load(ordering: .acquiring) > 0, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                connections.cancelAll()
            }
        }
    }

    static func configure(_ pipeline: ChannelPipeline.SynchronousOperations, admission: RequestAdmission? = nil) throws {
        try pipeline.addHandler(IdleStateHandler(allTimeout: .seconds(30)))
        if let admission { try pipeline.addHandler(admission) }
        try pipeline.configureHTTPServerPipeline(withErrorHandling: true)
        if let admission {
            let serializer = try pipeline.handler(type: HTTPServerPipelineHandler.self)
            try pipeline.addHandler(ResponseCompletion(admission), position: .before(serializer))
        }
        try pipeline.addHandler(CloseWhenIdle())
    }

    private func serve(_ connection: NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>) async throws {
        try await connection.executeThenClose { inbound, outbound in
            var head: HTTPRequestHead?
            var body: [UInt8] = []
            var limit = 0
            var tooLarge = false
            for try await part in inbound {
                switch part {
                case let .head(value):
                    head = value
                    body = []
                    limit = bodyLimit(value.method.rawValue, value.uri)
                    tooLarge = false
                case let .body(chunk):
                    tooLarge = tooLarge || body.count + chunk.readableBytes > limit
                    if !tooLarge { body += chunk.readableBytesView }
                case .end:
                    guard let head else { return }
                    inFlight.add(1, ordering: .acquiringAndReleasing)
                    defer { inFlight.subtract(1, ordering: .acquiringAndReleasing) }
                    let headers = Dictionary(head.headers.map { ($0.name.lowercased(), $0.value) }) { _, last in last }
                    let response = tooLarge
                        ? HTTPResponse(APIError(.payloadTooLarge, "The request body is over \(limit >> 20) MiB, the most this route takes."))
                        : await handler(HTTPRequest(method: head.method.rawValue, target: head.uri, headers: headers, body: body))
                    var responseHeaders = HTTPHeaders([("content-type", response.contentType), ("content-length", String(response.body.count))])
                    responseHeaders.add(contentsOf: response.headers.sorted { $0.key < $1.key })
                    let closes = !head.isKeepAlive || shutdown.isRequested
                    if closes { responseHeaders.add(name: "connection", value: "close") }
                    try await outbound.write(.head(HTTPResponseHead(version: head.version, status: .init(statusCode: response.status), headers: responseHeaders)))
                    try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: response.body))))
                    try await outbound.write(.end(nil))
                    if closes { return }
                }
            }
        }
    }
}

final class RequestAdmission: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer

    private let maintenance: Maintenance
    private var lease: FileHandle?
    private var partial = false
    private var outstanding = 0

    init(_ maintenance: Maintenance) {
        self.maintenance = maintenance
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var bytes = unwrapInboundIn(data)
        guard bytes.readableBytes > 0 else { return }
        if lease == nil {
            do { lease = try maintenance.admit() }
            catch {
                context.fireErrorCaught(error)
                context.close(promise: nil)
                return
            }
            guard lease != nil else {
                let channel = context.channel
                let busy = ByteBuffer(string: "HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\nRetry-After: 1\r\n\r\n")
                context.writeAndFlush(NIOAny(IOData.byteBuffer(busy))).whenComplete { _ in channel.close(promise: nil) }
                return
            }
        }
        if bytes.readableBytes > 1 {
            context.fireChannelRead(wrapInboundOut(bytes.readSlice(length: bytes.readableBytes - 1)!))
        }
        partial = true
        context.fireChannelRead(wrapInboundOut(bytes))
    }

    fileprivate func received() {
        partial = false
        outstanding += 1
    }

    fileprivate func completed() {
        outstanding -= 1
        if outstanding == 0 && !partial { lease = nil }
    }
}

private final class ResponseCompletion: ChannelDuplexHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart
    private let admission: RequestAdmission

    init(_ admission: RequestAdmission) { self.admission = admission }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .end = unwrapInboundIn(data) { admission.received() }
        context.fireChannelRead(data)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        guard case .end = unwrapOutboundIn(data) else {
            context.write(data, promise: promise)
            return
        }
        let completion = promise ?? context.eventLoop.makePromise(of: Void.self)
        let owner = NIOLoopBound(admission, eventLoop: context.eventLoop)
        completion.futureResult.whenComplete { _ in owner.value.completed() }
        context.write(data, promise: completion)
    }
}

private struct ListenerClosed: Error, CustomStringConvertible {
    var description: String { "The HTTP listener closed unexpectedly." }
}

private final class CloseWhenIdle: ChannelDuplexHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundIn = HTTPServerResponsePart

    private var awaitingResponse = false

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .end = unwrapInboundIn(data) { awaitingResponse = true }
        context.fireChannelRead(data)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        if case .head = unwrapOutboundIn(data) { awaitingResponse = false }
        context.write(data, promise: promise)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            if !awaitingResponse { context.close(promise: nil) }
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }
}

private extension Substring {
    func formDecoded() -> String {
        var bytes: [UInt8] = []
        var iterator = utf8.makeIterator()
        while let byte = iterator.next() {
            if byte == UInt8(ascii: "%"), let high = iterator.next(), let low = iterator.next(),
               let value = UInt8(String(decoding: [high, low], as: UTF8.self), radix: 16) {
                bytes.append(value)
            } else {
                bytes.append(byte == UInt8(ascii: "+") ? UInt8(ascii: " ") : byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
