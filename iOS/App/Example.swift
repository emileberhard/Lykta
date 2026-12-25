import Foundation
import LyktaCore

nonisolated struct Example: Identifiable, Sendable {
    static let activityName = "example"

    let id: String
    let title: String
    let preview: LyktaActivity.ContentState
    private let fields: [String: JSONValue]

    @concurrent static func bundled(at date: Date) async -> [Example] {
        guard let folder = Bundle.main.url(forResource: "examples", withExtension: nil) else {
            preconditionFailure("The app bundles the skill's examples folder")
        }
        do {
            return try await load(from: folder, at: date)
        } catch {
            preconditionFailure("examples/\(error)")
        }
    }

    @concurrent static func load(from folder: URL, at date: Date) async throws -> [Example] {
        try folder.examples { try Example(file: $0, at: date) }
    }

    private init(file: URL, at date: Date) throws {
        guard case let .object(fields) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)),
              case let .string(title) = fields["title"], let layout = fields["layout"] else {
            throw LayoutError("expected a PUT body with a title and a layout")
        }
        id = file.deletingPathExtension().lastPathComponent
        self.title = title
        self.fields = fields
        preview = try LyktaActivity.ContentState(title: title, layout: layout.filled(with: Self.data(fields["data"], at: date), for: .activity).json)
    }

    func request(at date: Date) -> JSONValue {
        .object(fields.merging(["data": Self.data(fields["data"], at: date)]) { $1 })
    }

    private static func data(_ data: JSONValue?, at date: Date) -> JSONValue {
        (data ?? .object([:])).movingExampleTimes(to: date)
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
