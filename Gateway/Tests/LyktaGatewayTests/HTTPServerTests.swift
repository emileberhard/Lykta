import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import Testing
@testable import LyktaGateway

struct HTTPServerTests {
    @Test func idleTimeoutWaitsForBothPipelinedResponses() throws {
        let channel = try connection()
        let request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
        try channel.writeInbound(ByteBuffer(string: request + request))
        for _ in 0..<2 {
            channel.pipeline.fireUserInboundEventTriggered(IdleStateHandler.IdleStateEvent.all)
            try #require(channel.isActive)
            try channel.writeOutbound(HTTPServerResponsePart.head(.init(version: .http1_1, status: .noContent)))
            try channel.writeOutbound(HTTPServerResponsePart.end(nil))
        }
        channel.pipeline.fireUserInboundEventTriggered(IdleStateHandler.IdleStateEvent.all)
        #expect(!channel.isActive)
        _ = try channel.finish(acceptAlreadyClosed: true)
    }

    @Test func incompleteBodiesStillTimeOut() throws {
        let channel = try connection()
        try channel.writeInbound(ByteBuffer(string: "POST / HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\n\r\na"))
        channel.pipeline.fireUserInboundEventTriggered(IdleStateHandler.IdleStateEvent.all)
        #expect(!channel.isActive)
        #expect(throws: HTTPParserError.invalidEOFState) { try channel.finish(acceptAlreadyClosed: true) }
    }

    @Test func aPipelinedFragmentAndAnUnflushedResponseHoldAdmission() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        let maintenance = try Maintenance(path: path)
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + ".waiting")
        }
        let channel = try connection(RequestAdmission(maintenance))
        let owner = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        let request = "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
        try channel.writeInbound(ByteBuffer(string: request + "G"))
        try channel.writeOutbound(HTTPServerResponsePart.head(.init(version: .http1_1, status: .noContent)))
        try channel.writeOutbound(HTTPServerResponsePart.end(nil))
        #expect(flock(owner.fileDescriptor, LOCK_EX | LOCK_NB) != 0)
        try channel.writeInbound(ByteBuffer(string: "ET / HTTP/1.1\r\nHost: localhost\r\n\r\n"))
        try channel.writeOutbound(HTTPServerResponsePart.head(.init(version: .http1_1, status: .noContent)))
        let written = channel.write(HTTPServerResponsePart.end(nil))
        #expect(flock(owner.fileDescriptor, LOCK_EX | LOCK_NB) != 0)
        channel.flush()
        try written.wait()
        #expect(flock(owner.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(try maintenance.admit() == nil)
        try owner.close()
        #expect(try maintenance.admit() != nil)
        _ = try channel.finish()
    }

    private func connection(_ admission: RequestAdmission? = nil) throws -> EmbeddedChannel {
        let channel = EmbeddedChannel()
        try HTTPServer.configure(channel.pipeline.syncOperations, admission: admission)
        try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 80)).wait()
        return channel
    }
}
