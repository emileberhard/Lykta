import Foundation
import LyktaCore

enum DeliveryState: String, Encodable, Sendable {
    case pending, accepted, throttled, unknown, failed
}

struct Alert: Codable, Equatable, Sendable {
    let title: String?
    let body: String
    let sound: Bool?
}

extension String {
    var isDataPath: Bool {
        (1...256).contains(utf8.count) && !contains("{{") && !split(separator: ".", omittingEmptySubsequences: false).contains("")
    }
}

protocol ContentRequest: Decodable {
    associatedtype CodingKeys: CodingKey & CaseIterable
    var title: String? { get }
    var now: [String: Double]? { get }
    var ifRevision: Int? { get }
    var cursor: Int64? { get }
}

struct ActivityRequest: ContentRequest, Sendable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case title, layout, data, set, now, alert, staleAfter, endAfter, relevance, ifRevision, cursor
    }

    let title: String?
    let layout: JSONValue?
    let data: JSONValue?
    let set: [String: JSONValue]?
    let now: [String: Double]?
    let alert: Alert?
    let staleAfter: Int?
    let endAfter: Int?
    let relevance: Double?
    let ifRevision: Int?
    let cursor: Int64?
}

struct ActivityStatus: Encodable, Sendable {
    let name: Name
    let id: UUID
    let title: String
    let state: Activity.Phase
    let revision: Int
    let delivery: DeliveryState
    let device: ObservedState?
    let error: String?
    let layoutReadable: Bool?
    let startedAt: Date
    let endedAt: Date?

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(name, forKey: .name)
        try fields.encode(id, forKey: .id)
        try fields.encode(title, forKey: .title)
        try fields.encode(state, forKey: .state)
        try fields.encode(revision, forKey: .revision)
        try fields.encode(delivery, forKey: .delivery)
        try fields.encode(device, forKey: .device)
        try fields.encode(error, forKey: .error)
        try fields.encode(layoutReadable, forKey: .layoutReadable)
        try fields.encode(startedAt, forKey: .startedAt)
        try fields.encode(endedAt, forKey: .endedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case name, id, title, state, revision, delivery, device, error, layoutReadable, startedAt, endedAt
    }
}

struct ActivityDetail: Encodable, Sendable {
    let status: ActivityStatus
    let data: JSONValue

    func encode(to encoder: any Encoder) throws {
        try status.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(data, forKey: .data)
    }

    private enum CodingKeys: String, CodingKey {
        case data
    }
}

struct ActivityPut: Encodable, Sendable {
    let detail: ActivityDetail
    let payloadBytes: Int
    let warnings: [String]

    func encode(to encoder: any Encoder) throws {
        try detail.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(payloadBytes, forKey: .payloadBytes)
        if !warnings.isEmpty { try fields.encode(warnings, forKey: .warnings) }
    }

    private enum CodingKeys: String, CodingKey {
        case payloadBytes, warnings
    }
}

extension Decodable {
    init(stored text: String) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(text.utf8))
    }
}

struct Press: Sendable {
    let from: String
    let arrival: Int
    let stamp: Double
}

struct Activity: Sendable {
    enum Phase: String, Encodable, Sendable {
        case starting, live, ending, ended

        var pushEvent: String {
            switch self {
            case .starting: "push.start"
            case .live: "push.update"
            case .ending: "push.end"
            case .ended: "push.deleteChannel"
            }
        }
    }

    let id: UUID
    let deviceID: UUID
    let name: Name
    let phase: Phase
    let title: String
    let layout: String
    let data: String
    let content: String
    let staleAfter: Int?
    let endsAt: Int?
    let relevance: Double?
    let alert: Alert?
    let dismissAt: Int?
    let revision: Int
    let sentRevision: Int
    let channel: String?
    let channelEnvironment: PushEnvironment?
    let lastSentAt: Int
    let answerAt: Double
    let tappedAt: Int
    let urgent: Bool
    let heldUntil: Int
    let immediateAt: Int
    let refreshFrom: Int?
    let failures: Int
    let delivery: DeliveryState
    let error: String?
    let deviceState: ObservedState?
    let createdAt: Int
    let updatedAt: Int?
    let endedAt: Int?

    init(_ row: Row) throws {
        id = try row["id"]
        deviceID = try row["device_id"]
        name = try row["name"]
        phase = try row["phase"]
        title = try row["title"]
        layout = try row["layout"]
        data = try row["data"]
        content = try row["content"]
        staleAfter = try row["stale_after"]
        endsAt = try row["ends_at"]
        relevance = try row["relevance"]
        alert = try (row["alert"] as String?).map(Alert.init(stored:))
        dismissAt = try row["dismiss_at"]
        revision = try row["revision"]
        sentRevision = try row["sent_revision"]
        channel = try row["channel"]
        channelEnvironment = try row["channel_environment"]
        lastSentAt = try row["last_sent_at"]
        answerAt = try row["answer_at"]
        tappedAt = try row["tapped_at"]
        urgent = try row["urgent"]
        heldUntil = try row["held_until"]
        immediateAt = try row["immediate_at"]
        refreshFrom = try (row["refresh_revision"] as Int?) == revision ? row["refresh_from"] : nil
        failures = try row["failures"]
        delivery = try row["delivery"]
        error = try row["error"]
        deviceState = try row["device_state"]
        createdAt = try row["created_at"]
        updatedAt = try row["updated_at"]
        endedAt = try row["ended_at"]
    }

    var status: ActivityStatus {
        status(layoutReadable: nil)
    }

    func status(layoutReadable: Bool?) -> ActivityStatus {
        let superseded = phase != .ended && revision > sentRevision && [.accepted, .failed, .unknown].contains(delivery)
        return ActivityStatus(name: name, id: id, title: title, state: phase, revision: revision, delivery: superseded ? .pending : delivery,
                              device: deviceState, error: superseded ? nil : error, layoutReadable: layoutReadable,
                              startedAt: Date(timeIntervalSince1970: Double(createdAt)), endedAt: endedAt.map { Date(timeIntervalSince1970: Double($0)) })
    }

    func contentState() throws -> LyktaActivity.ContentState {
        try LyktaActivity.ContentState(stored: content)
    }

    func fingerprint() throws -> String {
        try contentState().fingerprint
    }
}
