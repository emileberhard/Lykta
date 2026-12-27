import CryptoKit
import Foundation
import LyktaCore

nonisolated enum WidgetCache {
    enum Outcome: Sendable {
        case current(WidgetSnapshot)
        case unreachable(WidgetSnapshot?, failures: Int)
        case deleted
        case signedOut

        init(_ answer: Result<WidgetAnswer, any Error>) {
            self = switch answer {
            case let .success(.snapshot(snapshot)): .current(snapshot)
            case .success(.unchanged), .failure: .unreachable(nil, failures: 1)
            case .success(.deleted): .deleted
            case .success(.signedOut): .signedOut
            }
        }
    }

    private struct Contents: Codable {
        let credential: String
        var format: Int?
        var entries: [String: Entry] = [:]
    }

    private struct Entry: Codable {
        var title: String
        var file: UUID?
        var isDeleted = false
        var failures = 0
        var usedAt: Date
    }

    private static let maximumEntries = 64

    static func snapshot(of id: UUID, for credential: WidgetCredential) throws -> WidgetSnapshot? {
        try AppGroup.lockingWidgets { directory in
            let cache = try Cache(in: directory, for: credential)
            return try cache.snapshot(of: id)
        }
    }

    static func record(_ answer: Result<WidgetAnswer, any Error>, for id: UUID, fetchedWith credential: WidgetCredential, at now: Date) throws -> Outcome {
        try update(for: credential) { cache in
            if case .success(.signedOut) = answer {
                cache.index.entries = [:]
                return .signedOut
            }
            var entry = cache.index.entries[id.uuidString] ?? Entry(title: "", usedAt: now)
            entry.usedAt = now
            defer { cache.index.entries[id.uuidString] = entry }
            guard !entry.isDeleted else { return .deleted }
            switch answer {
            case let .success(.snapshot(snapshot)):
                entry.failures = 0
                guard let cached = try cache.snapshot(of: id), cached.revision > snapshot.revision else {
                    entry.file = try cache.store(JSONEncoder().encode(snapshot))
                    entry.title = snapshot.title
                    return .current(snapshot)
                }
                return .current(cached)
            case .success(.unchanged):
                guard let cached = try cache.snapshot(of: id) else {
                    entry.failures += 1
                    return .unreachable(nil, failures: entry.failures)
                }
                entry.failures = 0
                return .current(cached)
            case .success(.deleted):
                entry.isDeleted = true
                entry.file = nil
                return .deleted
            case .success(.signedOut):
                return .signedOut
            case .failure:
                entry.failures += 1
                return .unreachable(try cache.snapshot(of: id), failures: entry.failures)
            }
        } ?? .signedOut
    }

    static func remember(_ widgets: [WidgetSummary], listedWith credential: WidgetCredential, at now: Date) throws {
        _ = try update(for: credential) { cache in
            for widget in widgets where cache.index.entries[widget.id.uuidString]?.isDeleted != true {
                var entry = cache.index.entries[widget.id.uuidString] ?? Entry(title: widget.title, usedAt: now)
                entry.title = widget.title
                cache.index.entries[widget.id.uuidString] = entry
            }
        }
    }

    static func titles(for credential: WidgetCredential) throws -> [(id: UUID, title: String)] {
        try AppGroup.lockingWidgets { directory in
            let cache = try Cache(in: directory, for: credential)
            return cache.index.entries.filter { !$0.value.isDeleted && !$0.value.title.isEmpty }
                .sorted { $0.value.usedAt > $1.value.usedAt }
                .compactMap { key, entry in UUID(uuidString: key).map { ($0, entry.title) } }
        }
    }

    static func removeAll() throws {
        try AppGroup.lockingWidgets { directory in
            for url in [file(in: directory), directory.appending(path: "Snapshots")] {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch CocoaError.fileNoSuchFile {}
            }
        }
    }

    private static func update<Result>(for credential: WidgetCredential, _ body: (inout Cache) throws -> Result) throws -> Result? {
        try AppGroup.lockingWidgets { directory in
            guard try KeychainItem.widget.load()?.widgetToken == credential.widgetToken else { return nil }
            var cache = try Cache(in: directory, for: credential)
            try cache.prepare()
            let result = try body(&cache)
            try cache.commit()
            return result
        }
    }

    private struct Cache {
        let directory: URL
        var index: Contents
        private var legacy: Data?

        private var snapshots: URL { directory.appending(path: "Snapshots") }

        init(in directory: URL, for credential: WidgetCredential) throws {
            self.directory = directory
            index = Contents(credential: fingerprint(credential))
            let data: Data
            do {
                data = try Data(contentsOf: file(in: directory))
            } catch CocoaError.fileReadNoSuchFile {
                return
            }
            guard let stored = try? JSONDecoder().decode(Contents.self, from: data), stored.credential == index.credential else {
                return
            }
            index = stored
            legacy = stored.format == nil ? data : nil
        }

        func snapshot(of id: UUID) throws -> WidgetSnapshot? {
            guard let entry = index.entries[id.uuidString], !entry.isDeleted else { return nil }
            let data: Data
            if let file = entry.file {
                do {
                    data = try Data(contentsOf: snapshots.appending(path: file.uuidString))
                } catch CocoaError.fileReadNoSuchFile {
                    return nil
                }
            } else if let legacy {
                let selected = try? JSONDecoder().decode(Inline.self, from: legacy, configuration: id)
                return selected?.snapshot
            } else {
                return nil
            }
            guard let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data), snapshot.id == id else { return nil }
            return snapshot
        }

        func store(_ data: Data) throws -> UUID {
            let id = UUID()
            try data.write(to: snapshots.appending(path: id.uuidString))
            return id
        }

        func prepare() throws {
            try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
            try prune()
        }

        mutating func commit() throws {
            if index.entries.count > maximumEntries {
                for (key, _) in index.entries.sorted(by: { $0.value.usedAt > $1.value.usedAt }).dropFirst(maximumEntries) {
                    index.entries[key] = nil
                }
            }
            if let legacy, !index.entries.isEmpty {
                for (key, entry) in try Self.embedded(legacy) {
                    guard let metadata = index.entries[key], !metadata.isDeleted, metadata.file == nil,
                          let value = entry["snapshot"] as? [String: Any] else { continue }
                    let file = try store(JSONSerialization.data(withJSONObject: value))
                    index.entries[key]?.file = file
                }
            }
            index.format = 2
            try JSONEncoder().encode(index).write(to: file(in: directory), options: .atomic)
            try prune()
        }

        private func prune() throws {
            let live = Set(index.entries.values.compactMap { $0.file?.uuidString })
            for name in try FileManager.default.contentsOfDirectory(atPath: snapshots.path) where !live.contains(name) {
                try FileManager.default.removeItem(at: snapshots.appending(path: name))
            }
        }

        private struct Inline: DecodableWithConfiguration {
            let snapshot: WidgetSnapshot?

            private struct Field: CodingKey {
                let stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }

            init(from decoder: any Decoder, configuration id: UUID) throws {
                let fields = try decoder.container(keyedBy: Field.self)
                let entries = try fields.nestedContainer(keyedBy: Field.self, forKey: Field(stringValue: "entries"))
                let entry = try entries.nestedContainer(keyedBy: Field.self, forKey: Field(stringValue: id.uuidString))
                let value = try entry.decodeIfPresent(WidgetSnapshot.self, forKey: Field(stringValue: "snapshot"))
                snapshot = value?.id == id ? value : nil
            }
        }

        private static func embedded(_ data: Data) throws -> [String: [String: Any]] {
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let entries = object?["entries"] as? [String: [String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
            return entries
        }
    }

    private static func fingerprint(_ credential: WidgetCredential) -> String {
        SHA256.hash(data: Data(credential.widgetToken.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func file(in directory: URL) -> URL {
        directory.appending(path: "cache.json")
    }
}
