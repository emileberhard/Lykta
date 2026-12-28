import Foundation
import LyktaCore

nonisolated struct Example: Identifiable, Sendable {
    static let activityName = "example"

    let preview: LyktaActivity.ContentState
    private let file: ExampleFile

    var id: String { file.id }
    var title: String { file.title }

    @concurrent static func load(from folder: URL, at date: Date) async throws -> [Example] {
        try folder.examples { try Example(file: $0, at: date) }
    }

    private init(file: URL, at date: Date) throws {
        self.file = try ExampleFile(file)
        preview = try LyktaActivity.ContentState(title: self.file.title, layout: self.file.layout(for: .activity, at: date).json)
    }

    func request(at date: Date) -> JSONValue { file.request(at: date) }
}

nonisolated struct ExampleFile: Sendable {
    let id: String
    let title: String
    private let layout: JSONValue
    private let fields: [String: JSONValue]

    init(_ file: URL) throws {
        guard case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)),
              case let .string(title) = fields["title"], let layout = fields["layout"] else {
            throw LayoutError("expected a PUT body with a title and a layout")
        }
        id = file.deletingPathExtension().lastPathComponent
        self.title = title
        self.layout = layout
        self.fields = fields
    }

    func layout(for surface: Surface, at date: Date) throws(LayoutError) -> JSONValue {
        try layout.filled(with: data(at: date), for: surface)
    }

    func request(at date: Date) -> JSONValue {
        .object(fields.merging(["data": data(at: date)]) { $1 })
    }

    private func data(at date: Date) -> JSONValue {
        (fields["data"] ?? .object([:])).movingExampleTimes(to: date)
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
