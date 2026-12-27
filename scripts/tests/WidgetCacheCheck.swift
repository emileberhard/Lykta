import CryptoKit
import Foundation
import LyktaCore

enum AppGroup {
    static let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    static func lockingWidgets<Result>(_ body: (URL) throws -> Result) throws -> Result {
        try body(directory)
    }
}

enum KeychainItem {
    case widget

    func load() throws -> WidgetCredential? { WidgetCredential(widgetToken: "fixture") }
}

enum WidgetAnswer {
    case snapshot(WidgetSnapshot), unchanged, deleted, signedOut
}

@main
struct WidgetCacheCheck {
    static func main() throws {
        let directory = AppGroup.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appending(path: "cache.json")
        let snapshots = directory.appending(path: "Snapshots")
        let credential = try KeychainItem.widget.load()!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        let other = UUID()
        let fingerprint = SHA256.hash(data: Data(credential.widgetToken.utf8)).map { String(format: "%02x", $0) }.joined()
        let legacy = #"""
        {"credential":"\#(fingerprint)","entries":{
          "\#(id)":{"title":"First","isDeleted":false,"failures":2,"usedAt":2,
                     "snapshot":{"id":"\#(id)","title":"First","revision":4,"layout":{"systemSmall":"First"}}},
          "\#(other)":{"title":"Other","isDeleted":false,"failures":0,"usedAt":1,
                        "snapshot":{"id":"\#(other)","title":"Other","revision":1,"layout":{"systemSmall":"Other"}}}
        }}
        """#
        try Data(legacy.utf8).write(to: index)
        func record(_ answer: WidgetAnswer) throws -> WidgetCache.Outcome {
            try WidgetCache.record(.success(answer), for: id, fetchedWith: credential, at: now)
        }
        func files() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: snapshots.path)) }
        let original = try WidgetCache.snapshot(of: id, for: credential)
        precondition(original?.revision == 4)
        guard case .unreachable(let cached, 3) = try WidgetCache.record(.failure(CocoaError(.fileReadUnknown)), for: id,
                                                                       fetchedWith: credential, at: now) else { fatalError() }
        precondition(cached?.revision == 4)
        let initial = try files()
        precondition(initial.count == 2)
        let second = try WidgetCache.snapshot(of: other, for: credential)
        precondition(second?.revision == 1)
        let orphan = snapshots.appending(path: UUID().uuidString)
        try Data("interrupted".utf8).write(to: orphan)
        guard case .current(let unchanged) = try record(.unchanged) else { fatalError() }
        let restored = try files()
        precondition(unchanged.revision == 4 && restored == initial)
        let next = WidgetSnapshot(id: id, title: "Next", revision: 5, staleAt: nil, content: .layout(.object(["systemSmall": .string("Next")])))
        _ = try record(.snapshot(next))
        let updated = try files()
        let untouched = updated.intersection(initial)
        precondition(updated.count == 2 && untouched.count == 1)
        let unrelated = snapshots.appending(path: untouched.first!)
        try FileManager.default.removeItem(at: unrelated)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: false)
        guard case .current(let latest) = try record(.snapshot(original!)) else { fatalError() }
        let titles = try WidgetCache.titles(for: credential)
        precondition(latest.revision == 5 && titles.map(\.title) == ["Next", "Other"])
        _ = try record(.deleted)
        guard case .deleted = try record(.snapshot(next)) else { fatalError() }
        let remaining = try files()
        precondition(remaining == untouched)
        _ = try record(.signedOut)
        let emptied = try files()
        precondition(emptied.isEmpty)
        for offset in 0...64 {
            let widget = WidgetSnapshot(id: UUID(), title: String(offset), revision: 1, staleAt: nil, content: .layout(.object(["systemSmall": .string("Test")])))
            _ = try WidgetCache.record(.success(.snapshot(widget)), for: widget.id, fetchedWith: credential, at: now + Double(offset))
        }
        let kept = try files()
        let recent = try WidgetCache.titles(for: credential)
        precondition(kept.count == 64 && recent.count == 64 && recent.last?.title == "1")
        let foreign = WidgetCredential(widgetToken: "replaced")
        guard case .signedOut = try WidgetCache.record(.success(.signedOut), for: id, fetchedWith: foreign, at: now) else { fatalError() }
        let stillKept = try files()
        precondition(kept == stillKept)
        try WidgetCache.removeAll()
        precondition(!FileManager.default.fileExists(atPath: snapshots.path))
    }
}
