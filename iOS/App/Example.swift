import Foundation
import LyktaCore

nonisolated enum ExampleRoute: Hashable {
    case activity(Example.ID)
    case widget(WidgetExample.ID)
    case notification(NotificationExample.ID)
}

nonisolated struct ExampleRequest: Sendable {
    let title: String
    private let layout: JSONValue
    private let fields: [String: JSONValue]

    init(file: URL) throws {
        guard case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)),
              case let .string(title) = fields["title"], let layout = fields["layout"] else {
            throw LayoutError("expected a PUT body with a title and a layout")
        }
        self.title = title
        self.layout = layout
        self.fields = fields
    }

    func layout(at date: Date, for surface: Surface) throws -> [UInt8] {
        try layout.filled(with: data(at: date), for: surface).json
    }

    func body(at date: Date) -> JSONValue {
        .object(fields.merging(["data": data(at: date)]) { $1 })
    }

    private func data(at date: Date) -> JSONValue {
        (fields["data"] ?? .object([:])).movingExampleTimes(to: date)
    }
}

nonisolated struct Example: Identifiable, Sendable {
    static let activityName = "example"

    let id: String
    let request: ExampleRequest
    let preview: LyktaActivity.ContentState

    @concurrent static func load(from folder: URL, at date: Date) async throws -> [Example] {
        try folder.examples { file in
            let request = try ExampleRequest(file: file)
            return Example(id: file.deletingPathExtension().lastPathComponent, request: request,
                           preview: try LyktaActivity.ContentState(title: request.title, layout: request.layout(at: date, for: .activity)))
        }
    }
}

extension URL {
    nonisolated func examples<T>(_ read: (URL) throws -> T) throws -> [T] {
        try FileManager.default.contentsOfDirectory(at: self, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { file in
                do {
                    return try read(file)
                } catch {
                    throw LayoutError("\(file.lastPathComponent): \(error)")
                }
            }
    }
}
