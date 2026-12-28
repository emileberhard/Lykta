import Foundation
import LyktaCore

struct WidgetRequest: ContentRequest, Sendable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case title, layout, data, set, now, ifRevision, staleAfter, cursor
    }

    let title: String?
    let layout: JSONValue?
    let data: JSONValue?
    let set: [String: JSONValue]?
    let now: [String: Double]?
    let ifRevision: Int?
    let cursor: Int64?
    let staleAfter: Int?
}

struct WidgetStatus: Encodable, Sendable {
    enum Delivery: String, Encodable, Sendable { case notPlaced, pending, accepted, fetched, failed }
    struct Fetch: Encodable, Sendable {
        let revision: Int
        let at: Date
    }

    let name: Name
    let id: UUID
    let title: String
    let revision: Int
    let delivery: Delivery
    let nextPush: Date?
    let error: String?
    let placed: [WidgetLayout.Family]
    let fetched: Fetch?
    let createdAt: Date
    let updatedAt: Date
}

struct WidgetDetail: Encodable, Sendable {
    let status: WidgetStatus
    let layout: JSONValue
    let data: JSONValue

    func encode(to encoder: any Encoder) throws {
        try status.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(layout, forKey: .layout)
        try fields.encode(data, forKey: .data)
    }

    private enum CodingKeys: String, CodingKey { case layout, data }
}

struct Widget: Sendable {
    let id: UUID
    let name: Name
    let title: String
    let layout: JSONValue
    let data: JSONValue
    let content: JSONValue
    let requires: Version
    let staleAfter: Int?
    let revision: Int
    let generation: Int?
    let createdAt: Int
    let updatedAt: Int

    init(_ row: Row) throws {
        id = try row["id"]
        name = try row["name"]
        title = try row["title"]
        layout = try row["layout"]
        data = try row["data"]
        content = try row["content"]
        requires = try row["requires"]
        staleAfter = try row["stale_after"]
        revision = try row["revision"]
        generation = try row["generation"]
        createdAt = try row["created_at"]
        updatedAt = try row["updated_at"]
    }
}
