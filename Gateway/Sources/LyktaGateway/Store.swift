import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import LyktaCore

extension PushToken: SQLBindable {
    var sqlValue: SQLValue { .text(description) }
}

extension PushEnvironment: SQLBindable {}
extension ObservedState: SQLBindable {}
extension DeliveryState: SQLBindable {}
extension Name: SQLBindable {}
extension Activity.Phase: SQLBindable {}
extension NotificationSettings.Authorization: SQLBindable {}
extension NotificationSettings.AlertStyle: SQLBindable {}

extension ActionRecord {
    init(_ row: Row) throws {
        seq = try row.integer("seq")
        target = if let name = try row.optionalText("activity", as: Name.init(rawValue:)) {
            .activity(name)
        } else {
            .widget(try row.text("widget", as: Name.init(rawValue:)))
        }
        input = if let button = try row.optionalString("button") {
            .button(button)
        } else {
            .toggle(try row.string("toggle"), isOn: try row.integer("is_on") != 0)
        }
        at = Date(timeIntervalSince1970: Double(try row.integer("at")))
    }
}

extension StoredEvent {
    init(_ row: Row) throws {
        seq = try row.integer("seq")
        device = try row.text("device_id", as: UUID.init(uuidString:))
        activity = try row.optionalText("activity_id", as: UUID.init(uuidString:))
        source = try row.string("source")
        name = try row.string("name")
        at = Date(timeIntervalSince1970: Double(try row.integer("at")) / 1000)
        receivedAt = Date(timeIntervalSince1970: Double(try row.integer("received_at")) / 1000)
        detail = try JSONValue(stored: row.string("detail"))
    }
}

actor Store {
    static let maximumAttempts = 5
    static let immediateUpdateInterval = 30
    private static let tapAnswerWindow = 10
    private static let tapAnswerInterval = 3
    static let tapAnswerHold = 5
    private static let everyAnswerApplied = Version(0, 22, 0)
    static let maximumPayloadBytes = 4096
    static let eventRetention = 14 * 86400
    static let maximumEventBytesPerDevice = 8 << 20
    static let actionRetention = 86400
    static let maximumActionsPerDevice = 1000
    static let inviteLifetime = 3600
    static let activityLifetime = 8 * 3600
    private static let latestActivityEnd = activityLifetime - 60
    static let notificationLifetime = 86400
    static let maximumNotificationsPerHour = 60
    static let mediaRetention = 86400
    static let maximumMediaBytesPerDevice = 32 << 20

    nonisolated let changes = Signal()
    nonisolated let action = Signal()
    private let db: Database

    init(path: String) throws {
        let db = try Database(path: path)
        try Schema.migrate(db)
        self.db = db
    }

    static func backup(_ database: String, to path: String) throws {
        guard FileManager.default.fileExists(atPath: database) else { throw ConfigurationError("There is no database at \(database).") }
        try Database(path: database).run("VACUUM INTO ?", path)
    }

    func registerDevice(environment: PushEnvironment, appVersion: String, admission: Admission, credentials: Credentials, maximumDevices: Int, now: Int) throws {
        try db.transaction {
            guard try count(db.query("SELECT count(*) AS n FROM devices")) < maximumDevices else {
                throw APIError(.registrationClosed, "This gateway accepts no more devices.")
            }
            let attestationKey: String?
            switch admission {
            case let .attested(keyID):
                attestationKey = keyID.base64EncodedString()
                guard try db.query("SELECT 1 FROM devices WHERE attestation_key = ?", attestationKey).isEmpty else {
                    throw APIError(.registrationRefused, "This App Attest key already registered a device.")
                }
            case let .invited(code):
                attestationKey = nil
                guard try !db.query("SELECT 1 FROM invites WHERE hash = ? AND expires_at > ?", Self.hash(code), now).isEmpty else {
                    throw APIError(.registrationRefused, "The invite is unknown, used or expired.")
                }
                try db.run("DELETE FROM invites WHERE hash = ?", Self.hash(code))
            }
            let id = UUID()
            try db.run("""
                INSERT INTO devices (id, secret_hash, agent_hash, environment, app_version, attestation_key, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                """, id, Self.hash(credentials.deviceSecret), Self.hash(credentials.agentToken), environment, appVersion, attestationKey, now)
            try record("device.registered", device: id, activity: nil, [
                "environment": .string(environment.rawValue), "appVersion": .string(appVersion),
                "admission": .string(attestationKey == nil ? "invite" : "attestation"),
            ])
        }
    }

    static func newCredentials() -> Credentials {
        Credentials(deviceSecret: token("lykta_device_"), agentToken: token("lykta_agent_"))
    }

    func invite(now: Int) throws -> String {
        let code = Self.token("lykta_invite_")
        try db.run("INSERT INTO invites (hash, expires_at) VALUES (?, ?)", Self.hash(code), now + Self.inviteLifetime)
        return code
    }

    func device(secret: String) throws -> Device? {
        try device(column: "secret_hash", hash: Self.hash(secret))
    }

    func device(agentToken: String) throws -> Device? {
        try device(column: "agent_hash", hash: Self.hash(agentToken))
    }

    func sync(_ device: Device, report: DeviceReport, now: Int) throws -> SyncResult {
        let result = try db.transaction {
            guard let row = try db.query("SELECT bundle_instance FROM devices WHERE id = ?", device.id).first else {
                throw APIError.unauthorized
            }
            let previous = try row.optionalText("bundle_instance", as: UUID.init(uuidString:))
            let notifications = report.notifications
            try db.run("""
                UPDATE devices SET push_token = COALESCE(?, push_token), app_version = ?, layout_version = ?, bundle_instance = ?,
                  notification_authorization = ?, alert_style = ? WHERE id = ?
                """, report.pushToStartToken, report.appVersion, report.layoutVersion?.description, report.bundleInstance,
                       notifications?.authorization, notifications?.alertStyle, device.id)
            switch notifications?.registration {
            case .pending: break
            case let .registered(token):
                try db.run("UPDATE devices SET notification_token = ?, notification_error = NULL WHERE id = ?", token, device.id)
            case let .failed(error):
                try db.run("UPDATE devices SET notification_error = ? WHERE id = ?", error, device.id)
            case nil:
                try db.run("UPDATE devices SET notification_token = NULL, notification_error = NULL WHERE id = ?", device.id)
            }
            let reported = Self.text(.array(report.activities.map { .string($0.id.uuidString) }))
            let isNewInstall = previous != nil && previous != report.bundleInstance
            var abandoned: [JSONValue] = []
            if isNewInstall {
                abandoned = try db.query("""
                    UPDATE activities SET phase = 'ended', ended_at = ?, error = 'The app was reinstalled or updated.'
                      WHERE device_id = ? AND phase != 'ended' AND id NOT IN (SELECT value FROM json_each(?)) RETURNING id
                    """, now, device.id, reported).map { .string(try $0.text("id", as: UUID.init(uuidString:)).uuidString) }
            }
            var tombstones: [UUID] = []
            for observed in report.activities {
                let gone = [.ended, .dismissed].contains(observed.state)
                let phase = try db.query("""
                    UPDATE activities SET last_sent_at = CASE WHEN (device_state IS NULL OR device_state IN ('pending', 'unknown'))
                      AND ? IN ('active', 'stale') THEN MAX(last_sent_at, ?) ELSE last_sent_at END,
                      device_state = ?, phase = CASE WHEN ? THEN 'ended' ELSE phase END,
                      ended_at = CASE WHEN ? THEN COALESCE(ended_at, ?) ELSE ended_at END WHERE id = ? AND device_id = ?
                      RETURNING phase
                    """, observed.state, now, observed.state, gone, gone, now, observed.id, device.id).first?.text("phase", as: Activity.Phase.init(rawValue:))
                if phase == .ended, !gone { tombstones.append(observed.id) }
            }
            let token = Self.describe(report.pushToStartToken, previous: device.pushToken)
            try record("device.sync", device: device.id, activity: nil, [
                "appVersion": .string(report.appVersion),
                "layoutVersion": report.layoutVersion.map { .string($0.description) } ?? .null,
                "install": .string(report.bundleInstance.uuidString),
                "newInstall": .bool(isNewInstall),
                "pushToStartToken": .string(token),
                "notifications": notifications.map { settings in
                    var detail: [String: JSONValue] = [
                        "authorization": .string(settings.authorization.rawValue), "alertStyle": .string(settings.alertStyle.rawValue),
                        "token": .string(Self.describe(settings.token, previous: device.notifications?.token)),
                    ]
                    if case let .failed(error) = settings.registration { detail["registrationError"] = .string(error) }
                    return .object(detail)
                } ?? .null,
                "activities": .array(report.activities.map { .object(["id": .string($0.id.uuidString), "state": .string($0.state.rawValue)]) }),
                "endedByReinstall": .array(abandoned),
                "toldToEnd": .array(tombstones.map { .string($0.uuidString) }),
            ])
            let times = try db.query("SELECT * FROM activities WHERE device_id = ? AND id IN (SELECT value FROM json_each(?))", device.id, reported)
                .map { Self.times(of: try Activity($0)) }
            return SyncResult(end: tombstones, activities: times)
        }
        changes.notify()
        return result
    }

    private static func plannedEnd(of activity: Activity) -> Int {
        activity.endsAt.map { min($0, activity.createdAt + latestActivityEnd) } ?? activity.createdAt + activityLifetime
    }

    private static func times(of activity: Activity) -> ActivityTimes {
        return ActivityTimes(id: activity.id, startedAt: date(activity.createdAt), updatedAt: activity.updatedAt.map(date),
                             endsAt: date(activity.endedAt ?? plannedEnd(of: activity)))
    }

    private static func date(_ seconds: Int) -> Date {
        Date(timeIntervalSince1970: Double(seconds))
    }

    func deleteDevice(_ device: Device) throws {
        try db.run("DELETE FROM devices WHERE id = ?", device.id)
        changes.notify()
    }

    struct SavedPart: Encodable {
        let name: Name
        let node: JSONValue
    }

    func putPart(_ device: Device, name: Name, node: JSONValue) throws -> (part: SavedPart, created: Bool) {
        try db.transaction {
            let exists = try !db.query("SELECT 1 FROM parts WHERE device_id = ? AND name = ?", device.id, name).isEmpty
            if !exists, try count(db.query("SELECT count(*) AS n FROM parts WHERE device_id = ?", device.id)) >= 64 {
                throw APIError(.tooManyParts, "Delete a saved part before saving another; the limit is 64.")
            }
            let expanded = try expanding(node, on: device) { saved throws(LayoutError) in try node.expandingPart(saved: saved) }
            try db.run("""
                INSERT INTO parts (device_id, name, node) VALUES (?, ?, ?)
                  ON CONFLICT(device_id, name) DO UPDATE SET node = excluded.node
                """, device.id, name, Self.text(expanded))
            try record("part.put", device: device.id, activity: nil,
                       ["name": .string(name.rawValue), "fingerprint": .string(fingerprint(expanded.json))])
            return (SavedPart(name: name, node: expanded), !exists)
        }
    }

    func parts(_ device: Device) throws -> JSONValue {
        var parts: [String: JSONValue] = [:]
        for row in try db.query("SELECT name, node FROM parts WHERE device_id = ? ORDER BY name", device.id) {
            let name = try row.text("name", as: Name.init(rawValue:))
            parts[name.rawValue] = try JSONValue(stored: row.string("node"))
        }
        return .object(parts)
    }

    func deletePart(_ device: Device, name: Name) throws {
        try db.transaction {
            guard let row = try db.query("DELETE FROM parts WHERE device_id = ? AND name = ? RETURNING node", device.id, name).first else {
                throw APIError(.notFound, "No saved part has the name \(name).")
            }
            let node = try JSONValue(stored: row.string("node"))
            try record("part.delete", device: device.id, activity: nil,
                       ["name": .string(name.rawValue), "fingerprint": .string(fingerprint(node.json))])
        }
    }

    private func expanding<Expanded>(_ value: JSONValue, on device: Device, _ expand: (SavedParts) throws(LayoutError) -> Expanded) throws -> Expanded {
        let references = value.savedPartReferences()
        var saved: SavedParts = [:]
        if !references.isEmpty {
            let requested = JSONValue.array(references.map { .string($0.rawValue) })
            for row in try db.query("SELECT name, node FROM parts WHERE device_id = ? AND name IN (SELECT value FROM json_each(?))", device.id, Self.text(requested)) {
                saved[try row.text("name", as: Name.init(rawValue:))] = try JSONValue(stored: row.string("node"))
            }
        }
        do { return try expand(saved) } catch {
            guard !references.isSubset(of: saved.keys) else { throw APIError(.invalidLayout, error.description) }
            let names = try db.query("SELECT name FROM parts WHERE device_id = ? ORDER BY name", device.id).map { try $0.string("name") }
            throw APIError(.invalidLayout, error.description + (names.isEmpty ? "; no parts are saved" : "; saved parts: " + names.joined(separator: ", ")))
        }
    }

    func put(_ device: Device, name: Name, request: ActivityRequest, maximumLiveActivities: Int, now: Int) throws -> (activity: Activity, payloadBytes: Int) {
        let result = try db.transaction { try putting(device, name: name, request: request, maximumLiveActivities: maximumLiveActivities, now: now) }
        if result.activity.phase == .starting || result.activity.revision > result.activity.sentRevision {
            changes.notify()
        }
        return result
    }

    func renderActivity(_ device: Device, name: Name, request: ActivityRequest, maximumLiveActivities: Int, now: Int) throws -> Activity {
        do {
            try db.transaction { () throws -> Never in
                throw Previewed(activity: try putting(device, name: name, request: request, maximumLiveActivities: maximumLiveActivities, now: now).activity)
            }
        } catch let previewed as Previewed {
            return previewed.activity
        }
    }

    private struct Previewed: Error {
        let activity: Activity
    }

    private func putting(_ device: Device, name: Name, request: ActivityRequest, maximumLiveActivities: Int, now: Int) throws -> (activity: Activity, payloadBytes: Int) {
        var current = try liveActivity(device, name: name)
        if let existing = current, Self.plannedEnd(of: existing) <= now {
            try endScheduled(existing, now: now)
            current = nil
        }
        if let expected = request.ifRevision, current?.revision != expected {
            throw APIError(.conflict, "The activity is no longer at revision \(expected). Read it again, then send your change.")
        }
        guard let title = request.title ?? current?.title, let layout = try request.layout ?? current.map({ try JSONValue(stored: $0.layout) }) else {
            throw APIError(.invalidRequest, "Starting an activity needs a title and a layout.")
        }
        let currentData = try current.map { try JSONValue(stored: $0.data) }
        var data = try Self.changing(currentData, data: request.data, set: request.set, offsets: request.now, at: now, field: "now")
        var kept: [String] = []
        if let current, let currentData, let cursor = request.cursor {
            (data, kept) = try keeping(data, from: currentData, for: .activity(current.id), on: device, after: cursor, partial: request.set != nil)
        }
        let prepared = try expanding(layout, on: device) { saved throws(LayoutError) in try PreparedParts(layout, saved: saved, for: .activity) }
        let expandedLayout = prepared.value
        let state: LyktaActivity.ContentState
        let filled: JSONValue
        do {
            filled = try prepared.filled(with: data)
            state = try LyktaActivity.ContentState(title: title, layout: filled.json)
        } catch let error as LayoutError { throw APIError(.invalidLayout, error.description) }
        try Self.admit(state, on: device)
        let content = try Self.encoded(state)
        let alert = try request.alert.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let staleAfter = request.staleAfter ?? current?.staleAfter
        let relevance = request.relevance ?? current?.relevance
        let endsAt = request.endAfter.map { now + $0 } ?? current?.endsAt
        let id: UUID
        var stored = state
        if let current {
            id = current.id
            let changed = try title != current.title || expandedLayout != JSONValue(stored: current.layout) || data != currentData || alert != nil
                || request.staleAfter != nil || relevance != current.relevance || endsAt != current.endsAt
            if changed {
                let fresh = try state.fingerprint != current.fingerprint()
                let urgent = fresh && current.tappedAt > 0 && now - current.tappedAt <= Self.tapAnswerWindow
                try db.run("""
                    UPDATE activities SET title = ?, layout = ?, data = ?, content = ?, stale_after = ?, ends_at = ?, relevance = ?,
                      alert = COALESCE(?, alert), urgent = MAX(urgent, ?), held_until = ?, revision = revision + 1, updated_at = ? WHERE id = ?
                    """, title, Self.text(expandedLayout), Self.text(data), content, staleAfter, endsAt, relevance, alert, urgent,
                           fresh ? 0 : current.heldUntil, now, id)
            } else {
                stored = try current.contentState()
            }
        } else {
            guard device.pushToken != nil else {
                throw APIError(.deviceNotReady, "The phone has not shared its push token yet. Open Lykta on the phone.")
            }
            let live = try count(db.query("SELECT count(*) AS n FROM activities WHERE device_id = ? AND phase IN ('starting', 'live')", device.id))
            guard live < maximumLiveActivities else {
                throw APIError(.tooManyActivities, "End an activity before starting another; the limit is \(maximumLiveActivities).")
            }
            id = UUID()
            try db.run("""
                INSERT INTO activities (id, device_id, name, phase, title, layout, data, content, stale_after, ends_at, relevance, alert,
                  revision, delivery, created_at, updated_at) VALUES (?, ?, ?, 'starting', ?, ?, ?, ?, ?, ?, ?, ?, 1, 'pending', ?, ?)
                """, id, device.id, name, title, Self.text(expandedLayout), Self.text(data), content, staleAfter, endsAt, relevance, alert, now, now)
        }
        let activity = try self.activity(device, id: id)
        let size = try Self.measure(activity, contentState: stored, filled: filled, on: device, now: now)
        try record("activity.put", device: device.id, activity: id, [
            "name": .string(name.rawValue), "created": .bool(current == nil), "revision": .number(Double(activity.revision)),
            "fingerprint": .string(stored.fingerprint), "urgent": .bool(activity.urgent), "payloadBytes": .number(Double(size)), "alert": .bool(request.alert != nil),
            "cursor": request.cursor.map { .number(Double($0)) } ?? .null, "kept": .array(kept.map(JSONValue.string)),
            "endsAt": activity.endsAt.map { .number(Double($0)) } ?? .null,
        ])
        return (activity, size)
    }

    func renderPart(_ device: Device, name: Name, node: JSONValue) throws -> RenderInput {
        try db.transaction {
            let expanded = try expanding(node, on: device) { saved throws(LayoutError) in try node.expandingPart(saved: saved) }
            let layout = JSONValue.object(["lockScreen": expanded, "compactLeading": .string(""), "compactTrailing": .string(""), "minimal": .string("")])
            let state: LyktaActivity.ContentState
            do { state = try LyktaActivity.ContentState(title: name.rawValue, layout: try layout.filled(with: .object([:]), for: .activity).json) }
            catch let error as LayoutError { throw APIError(.invalidLayout, error.description) }
            try Self.admit(state, on: device)
            return .activity(title: name.rawValue, layout: layout, data: .object([:]))
        }
    }

    func attempted(_ activity: Activity, now: Int) throws -> Bool {
        try db.query("""
            SELECT 1 FROM activities WHERE id = ? AND (in_flight = 1 OR (sent_revision < ? AND phase != 'ended' AND retry_at <= ?))
            """, activity.id, activity.revision, now).isEmpty
    }

    func end(_ device: Device, name: Name, dismissAfter: Int?, now: Int) throws -> ActivityStatus {
        let status = try db.transaction {
            guard let current = try liveActivity(device, name: name) else {
                throw APIError(.notFound, "No live activity is named \(name).")
            }
            return try end(current, dismissAt: dismissAfter.map { now + $0 }, now: now,
                           ["dismissAfter": dismissAfter.map { .number(Double($0)) } ?? .null]).status
        }
        changes.notify()
        return status
    }

    func end(_ device: Device, id: UUID, now: Int) throws {
        let ended = try db.transaction {
            let activity = try self.activity(device, id: id)
            guard [.starting, .live].contains(activity.phase) else { return false }
            _ = try end(activity, dismissAt: now, now: now, ["dismissAfter": .number(0)])
            return true
        }
        if ended { changes.notify() }
    }

    func detail(_ device: Device, name: Name) throws -> ActivityDetail {
        guard let row = try db.query("SELECT * FROM activities WHERE device_id = ? AND name = ? ORDER BY created_at DESC, rowid DESC LIMIT 1",
                                     device.id, name).first else {
            throw APIError(.notFound, "No activity is named \(name).")
        }
        return try detail(device, of: try Activity(row))
    }

    func detail(_ device: Device, id: UUID) throws -> ActivityDetail {
        try detail(device, of: try activity(device, id: id))
    }

    private func detail(_ device: Device, of activity: Activity) throws -> ActivityDetail {
        ActivityDetail(status: try status(of: activity, observations: observations(device, of: [activity])), data: try JSONValue(stored: activity.data))
    }

    func list(_ device: Device) throws -> [ActivityStatus] {
        let activities = try db.query("SELECT * FROM activities WHERE device_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 100", device.id)
            .map(Activity.init)
        let observations = try observations(device, of: activities)
        return try activities.map { try status(of: $0, observations: observations) }
    }

    private func observations(_ device: Device, of activities: [Activity]) throws -> [UUID: [String: Bool]] {
        let rows = try db.query("""
            SELECT activity_id, json_extract(detail, '$.fingerprint') AS fingerprint, json_extract(detail, '$.layoutReadable') AS readable, max(seq)
              FROM events WHERE device_id = ? AND source = 'app' AND name IN ('activity.observed', 'activity.content')
                AND activity_id IN (SELECT value FROM json_each(?))
                AND json_type(detail, '$.fingerprint') = 'text' AND json_type(detail, '$.layoutReadable') IN ('true', 'false')
              GROUP BY activity_id, fingerprint
            """, device.id, String(decoding: try JSONEncoder().encode(activities.map(\.id.uuidString)), as: UTF8.self))
        var observations: [UUID: [String: Bool]] = [:]
        for row in rows {
            observations[try row.text("activity_id", as: UUID.init(uuidString:)), default: [:]][try row.string("fingerprint")] = try row.integer("readable") != 0
        }
        return observations
    }

    private func status(of activity: Activity, observations: [UUID: [String: Bool]]) throws -> ActivityStatus {
        guard let observed = observations[activity.id] else { return activity.status }
        return activity.status(layoutReadable: observed[try activity.fingerprint()])
    }

    func putNotification(_ device: Device, name: Name, request: NotificationRequest, now: Int) throws -> Bool {
        let created = try db.transaction {
            try expireNotifications(now: now)
            try db.run("DELETE FROM notifications WHERE device_id = ? AND name = ? AND expires_at <= ? AND in_flight = 0", device.id, name, now)
            let (request, drawing) = try prepareNotification(request, on: device)
            let canonical = request.canonical
            if let row = try db.query("SELECT * FROM notifications WHERE device_id = ? AND name = ?", device.id, name).first {
                guard try row.string("request") == canonical else {
                    throw APIError(.conflict, "Another notification already uses the name \(name) until \(Self.time(try row.integer("expires_at"))). "
                                   + "Give each event its own name, and repeat a request only to retry it.")
                }
                return false
            }
            try checkReferences(of: request, on: device)
            try Self.admitNotifications(on: device)
            let recent = try db.query("SELECT count(*) AS n, min(created_at) AS oldest FROM notifications WHERE device_id = ? AND created_at > ?",
                                      device.id, now - 3600)
            if try count(recent) >= Self.maximumNotificationsPerHour {
                let wait = max(1, Int(try recent[0].integer("oldest")) + 3600 - now)
                var error = APIError(.tooManyNotifications, "This phone got \(Self.maximumNotificationsPerHour) notifications in the last hour. "
                                     + "Send the next one in \(wait) seconds, or combine updates into one notification or a Live Activity.")
                error.retryAfter = wait
                throw error
            }
            let id = UUID()
            let size = try Self.payloadBytes(of: request, id: id, drawing: drawing)
            try db.run("""
                INSERT INTO notifications (id, device_id, name, request, state, created_at, expires_at) VALUES (?, ?, ?, ?, 'queued', ?, ?)
                """, id, device.id, name, canonical, now, now + Self.notificationLifetime)
            for reference in request.references {
                try db.run("UPDATE media SET used_at = ? WHERE id = ?", now, reference.id.rawValue)
            }
            let sound = switch request.sound {
            case nil: "none"
            case .default?: "default"
            case let .medium(id)?: id.rawValue
            }
            var detail: [String: JSONValue] = [
                "notification": .string(id.uuidString), "name": .string(name.rawValue), "sender": .string(request.sender.id.rawValue),
                "sound": .string(sound), "image": request.image.map { .string($0.rawValue) } ?? .null,
                "fingerprint": .string(fingerprint(canonical.utf8)), "payloadBytes": .number(Double(size)),
            ]
            switch request.sender.avatar {
            case let .medium(id)?: detail["avatar"] = .string(id.rawValue)
            case let .drawing(node)?:
                detail["avatar"] = .string("drawing")
                detail["avatarFingerprint"] = .string(fingerprint(node.json))
            case nil: detail["avatar"] = .null
            }
            try record("notification.put", device: device.id, activity: nil, detail)
            return true
        }
        if created { changes.notify() }
        return created
    }

    func renderNotification(_ device: Device, request: NotificationRequest) throws -> RenderInput {
        try db.transaction {
            let (request, drawing) = try prepareNotification(request, on: device)
            try checkReferences(of: request, on: device)
            _ = try Self.payloadBytes(of: request, id: UUID(), drawing: drawing)
            func bytes(_ id: MediaID) throws -> [UInt8] {
                guard let row = try db.query("SELECT bytes FROM media WHERE id = ? AND device_id = ?", id.rawValue, device.id).first else {
                    throw APIError(.invalidRequest, "\(id) is not a medium of this phone.")
                }
                return try row.blob("bytes")
            }
            let avatar: RenderInput.Avatar? = switch request.sender.avatar {
            case let .drawing(node)?: .drawing(node)
            case let .medium(id)?: .image(try bytes(id))
            case nil: nil
            }
            return .notification(sender: request.sender, body: request.body, avatar: avatar, image: try request.image.map(bytes))
        }
    }

    private func checkReferences(of request: NotificationRequest, on device: Device) throws {
        for reference in request.references {
            guard let medium = try db.query("SELECT kind FROM media WHERE id = ? AND device_id = ?", reference.id.rawValue, device.id).first else {
                throw APIError(.invalidRequest, "\(reference.path) is \(reference.id), which this phone has not uploaded or the gateway removed "
                               + "a day after its last use. Upload the file with POST /v1/media and use the id it returns.")
            }
            guard try medium.string("kind") == reference.kind.rawValue else {
                throw APIError(.invalidRequest, "\(reference.path) must be \(reference.kind == .image ? "an image" : "a sound"); "
                               + "\(reference.id) is \(reference.kind == .image ? "a sound" : "an image").")
            }
        }
    }

    private static func payloadBytes(of request: NotificationRequest, id: UUID, drawing: PackedNode?) throws -> Int {
        let size = try request.payload(id: id, token: token("lykta_fetch_")).count
        guard size <= maximumPayloadBytes else {
            let advice: String
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let text = max(try encoder.encode(request.body).count, try encoder.encode(request.sender.name).count)
            let link = try request.link.map { try encoder.encode($0).count } ?? 0
            if let drawing, let bytes = drawing.compressedBytes, try encoder.encode(drawing).count > max(text, link) {
                advice = "sender.avatar compresses to \(bytes) bytes; simplify its drawing."
            } else if link > text {
                advice = "Shorten the link."
            } else { advice = "Shorten the body." }
            throw APIError(.payloadTooLarge, "The push payload would be \(size) bytes; APNs allows \(maximumPayloadBytes). \(advice)")
        }
        return size
    }

    private func prepareNotification(_ request: NotificationRequest, on device: Device) throws -> (NotificationRequest, PackedNode?) {
        let link = Layout.Requirement.notificationLink
        if request.link != nil, let draws = Self.draws(link.version, on: device) {
            throw APIError(.appUpdateRequired, "\(link.path) uses \(link.feature), which needs Lykta \(link.version) or later, and \(draws). "
                           + "Ask the user to update Lykta and open it once, or send the notification without it.")
        }
        guard case let .drawing(template)? = request.sender.avatar else { return (request, nil) }
        let (node, admitted) = try expanding(template, on: device) { saved throws(LayoutError) in
            let prepared = try PreparedNode(template, saved: saved, at: "sender.avatar")
            return (prepared.value, try prepared.admittingAvatar())
        }
        let requirement = admitted.requirement
        if let draws = Self.draws(requirement.version, on: device) {
            throw APIError(.appUpdateRequired, "sender.avatar uses \(requirement.feature), which needs Lykta \(requirement.version) or later, and \(draws). Ask the user to update Lykta and open it once.")
        }
        return (NotificationRequest(sender: .init(id: request.sender.id, name: request.sender.name, avatar: .drawing(node)),
                                    body: request.body, sound: request.sound, image: request.image, link: request.link), admitted.drawing)
    }

    func notificationAttempted(_ device: Device, name: Name, now: Int) throws -> Bool {
        try !db.query("""
            SELECT 1 FROM notifications WHERE device_id = ? AND name = ? AND in_flight = 0 AND (state NOT IN ('queued', 'sending') OR retry_at > ?)
            """, device.id, name, now).isEmpty
    }

    func notification(_ device: Device, name: Name, now: Int) throws -> NotificationStatus {
        guard let row = try db.query("SELECT * FROM notifications WHERE device_id = ? AND name = ? AND expires_at > ?", device.id, name, now).first else {
            throw APIError(.notFound, "No notification is named \(name); the gateway keeps notifications for a day.")
        }
        return try notificationStatus(row, of: device)
    }

    func putMedium(_ device: Device, bytes: [UInt8], now: Int) throws -> (status: MediumStatus, created: Bool) {
        let medium = try Medium.validate(bytes)
        let hash = Self.hex(Array(SHA256.hash(data: Data(bytes))))
        return try db.transaction {
            try db.run("DELETE FROM media WHERE device_id = ? AND used_at <= ?", device.id, now - Self.mediaRetention)
            if let row = try db.query("SELECT id FROM media WHERE device_id = ? AND hash = ?", device.id, hash).first {
                let id = try row.text("id", as: MediaID.init(rawValue:))
                try db.run("UPDATE media SET used_at = ? WHERE id = ?", now, id.rawValue)
                return (MediumStatus(id: id, type: medium.kind, durationSeconds: medium.seconds), false)
            }
            let stored = try db.query("SELECT coalesce(sum(length(bytes)), 0) AS total FROM media WHERE device_id = ?", device.id)[0].integer("total")
            guard Int(stored) + bytes.count <= Self.maximumMediaBytesPerDevice else {
                throw APIError(.payloadTooLarge, "This phone's media would take \(Self.megabytes(Int(stored) + bytes.count)) MiB; the gateway keeps at most "
                               + "\(Self.maximumMediaBytesPerDevice >> 20) MiB per phone, each file until a day after its last upload or use. "
                               + "Reuse the ids of files you uploaded, or send smaller files.")
            }
            let id = MediaID.random()
            try db.run("""
                INSERT INTO media (id, device_id, hash, kind, content_type, bytes, used_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                """, id.rawValue, device.id, hash, medium.kind.rawValue, medium.contentType, bytes, now)
            try record("media.put", device: device.id, activity: nil, [
                "media": .string(id.rawValue), "type": .string(medium.kind.rawValue), "bytes": .number(Double(bytes.count)),
                "durationSeconds": medium.seconds.map(JSONValue.number) ?? .null, "fingerprint": .string(String(hash.prefix(16))),
            ])
            return (MediumStatus(id: id, type: medium.kind, durationSeconds: medium.seconds), true)
        }
    }

    func notificationMedium(_ id: UUID, token: String, medium mediaID: MediaID, now: Int) throws -> (bytes: [UInt8], contentType: String) {
        try db.transaction {
            guard let row = try db.query("SELECT device_id, request FROM notifications WHERE id = ? AND token_hash = ? AND expires_at > ?",
                                         id, Self.hash(token), now).first else {
                throw APIError(.unauthorized, "The notification is unknown, expired or belongs to another push.")
            }
            let request = try JSONDecoder().decode(NotificationRequest.self, from: Data(try row.string("request").utf8))
            let device = try row.text("device_id", as: UUID.init(uuidString:))
            guard request.references.contains(where: { $0.id == mediaID }),
                  let medium = try db.query("SELECT bytes, content_type FROM media WHERE id = ? AND device_id = ?", mediaID.rawValue, device).first else {
                throw APIError(.notFound, "The notification has no medium \(mediaID).")
            }
            let bytes = try medium.blob("bytes")
            try record("notification.media", source: "app", device: device, activity: nil, [
                "notification": .string(id.uuidString), "media": .string(mediaID.rawValue), "bytes": .number(Double(bytes.count)),
            ])
            return (bytes, try medium.string("content_type"))
        }
    }

    func reportNotification(_ id: UUID, token: String, _ report: NotificationReport, avatarFailure: PackedNode.Failure?, now: Int) throws {
        try db.transaction {
            guard let row = try db.query("SELECT device_id, name, phone FROM notifications WHERE id = ? AND token_hash = ? AND expires_at > ?",
                                         id, Self.hash(token), now).first else {
                throw APIError(.unauthorized, "The notification is unknown, expired or belongs to another push.")
            }
            guard try row.optionalString("phone") == nil else { return }
            let json = try JSONEncoder().encode(report)
            try db.run("UPDATE notifications SET phone = ?, state = 'received', error = NULL WHERE id = ?", String(decoding: json, as: UTF8.self), id)
            try record("notification.received", source: "app", device: try row.text("device_id", as: UUID.init(uuidString:)), activity: nil,
                       try JSONDecoder().decode([String: JSONValue].self, from: json).merging([
                           "notification": .string(id.uuidString), "name": .string(try row.string("name")),
                       ].merging(avatarFailure.map { ["avatarFailure": JSONValue.string($0.rawValue)] } ?? [:]) { $1 }) { $1 })
        }
    }

    private func expireNotifications(now: Int) throws {
        try record("notification.expired", notifications: db.query("""
            UPDATE notifications SET state = 'failed', error = 'The notification expired before Apple accepted it.'
              WHERE state = 'queued' AND expires_at <= ? RETURNING id, device_id, name
            """, now))
    }

    private func record(_ event: String, notifications: [Row]) throws {
        for row in notifications {
            let id = try row.text("id", as: UUID.init(uuidString:))
            try record(event, device: row.text("device_id", as: UUID.init(uuidString:)), activity: nil,
                       ["notification": .string(id.uuidString), "name": .string(try row.string("name"))])
        }
    }

    private func notificationStatus(_ row: Row, of device: Device) throws -> NotificationStatus {
        let state: NotificationStatus.State = switch try row.string("state") {
        case "queued", "sending": .queued
        case "sent": .sent
        case "received": .received
        case "failed": .failed
        case "unknown": .unknown
        case let other: throw SQLiteError(code: 0, message: "notification state \(other) is not one the gateway writes")
        }
        return NotificationStatus(name: try row.text("name", as: Name.init(rawValue:)), state: state, error: try row.optionalString("error"),
                                  phone: try row.optionalString("phone").map { try JSONDecoder().decode(NotificationReport.self, from: Data($0.utf8)) },
                                  banners: NotificationStatus.Banners(device.notifications?.alertStyle),
                                  createdAt: Date(timeIntervalSince1970: Double(try row.integer("created_at"))),
                                  expires: Date(timeIntervalSince1970: Double(try row.integer("expires_at"))))
    }

    private static func draws(_ required: Version, on device: Device) -> String? {
        let phone = device.layoutVersion ?? Version(leading: device.appVersion)
        if let phone, phone >= required { return nil }
        return if let layoutVersion = device.layoutVersion {
            "this phone's Lykta app draws layouts up to \(layoutVersion)"
        } else if phone != nil {
            "this phone runs Lykta \(device.appVersion)"
        } else {
            "this phone's Lykta version (\(device.appVersion)) is unknown"
        }
    }

    private static func admitNotifications(on device: Device) throws {
        guard let settings = device.notifications else {
            throw APIError(.appUpdateRequired, "This phone runs Lykta \(device.appVersion), and notifications need Lykta 0.6.0 or later. "
                           + "Ask the user to update Lykta and open it once, or use a Live Activity.")
        }
        switch settings.authorization {
        case .denied:
            throw APIError(.notificationsNotAllowed, "The user turned off notifications for Lykta. Ask them to allow them in Settings > Notifications > Lykta, "
                           + "or use a Live Activity.")
        case .notDetermined:
            throw APIError(.notificationsNotSetUp, "The user has not allowed notifications yet. Ask them to open Lykta and allow notifications.")
        case .authorized, .provisional, .ephemeral:
            switch settings.registration {
            case .registered:
                break
            case .pending:
                throw APIError(.notificationsNotSetUp, "The phone has not shared its notification token yet. Ask the user to open Lykta.")
            case let .failed(error):
                throw APIError(.notificationsNotSetUp, "iOS refused Lykta a notification token on this phone (“\(error)”). "
                               + "Ask the user to update Lykta, or use a Live Activity.")
            }
        }
    }

    func act(_ device: Device, _ action: Action, arrival: TimeInterval) throws -> (activity: Activity, press: Press)? {
        let now = Int(arrival)
        let started = ContinuousClock.now
        let result: (recorded: Bool, changed: (activity: Activity, press: Press)?) = try db.transaction {
            guard try db.query("SELECT 1 FROM actions WHERE id = ?", action.id).isEmpty else { return (false, nil) }
            let activityID: UUID
            switch action.target {
            case let .widget(id):
                try actOnWidget(device, id: id, action: action, now: now)
                return (true, nil)
            case let .activity(id): activityID = id
            }
            guard let row = try db.query("SELECT * FROM activities WHERE id = ? AND device_id = ? AND phase IN ('starting', 'live')",
                                         activityID, device.id).first else {
                throw APIError(.notFound, "The activity has ended.")
            }
            let activity = try Activity(row)
            let previous = try activity.contentState()
            let layout = previous.layout
            var detail: [String: JSONValue] = ["name": .string(activity.name.rawValue), "action": .string(action.id.uuidString)]
            let data = try JSONValue(stored: activity.data)
            let (changed, sequence) = try press(action, on: device, changing: data, buttons: layout?.buttons ?? [:], toggles: layout?.toggles ?? [:], now: now, detail: &detail)
            var pressed: (activity: Activity, press: Press)?
            var fingerprint = previous.fingerprint
            if changed != data {
                let template = try JSONValue(stored: activity.layout)
                let filled = try Self.pressing { () throws(LayoutError) in try template.filled(with: changed, for: .activity) }
                let state = try Self.pressing { () throws(LayoutError) in
                    try LyktaActivity.ContentState(title: activity.title, layout: filled.json)
                }
                try Self.admit(state, on: device)
                let press = Press(from: previous.fingerprint, arrival: now, stamp: max(arrival, Double(activity.lastSentAt), activity.answerAt) + 0.001)
                let applied = Version(leading: device.appVersion).map { $0 >= Self.everyAnswerApplied } ?? false
                let updated = try Activity(db.query("""
                    UPDATE activities SET data = ?, content = ?, revision = revision + 1, answer_at = ?, held_until = ?, updated_at = ?, tapped_at = ?
                      WHERE id = ? RETURNING *
                    """, Self.text(changed), Self.encoded(state), press.stamp, applied ? now + Self.tapAnswerHold : 0, now, now, activity.id)[0])
                _ = try Self.measure(updated, contentState: state, filled: filled, on: device, now: now)
                fingerprint = state.fingerprint
                pressed = (updated, press)
            } else {
                try db.run("UPDATE activities SET tapped_at = ? WHERE id = ?", now, activity.id)
            }
            let elapsed = started.duration(to: .now).components
            detail["seq"] = .number(Double(sequence))
            detail["ms"] = .number(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            detail["fingerprint"] = .string(fingerprint)
            detail["stamp"] = pressed.map { .number($0.press.stamp) } ?? .null
            detail["revision"] = .number(Double((pressed?.activity ?? activity).revision))
            try record("activity.action", device: device.id, activity: activity.id, detail)
            return (true, pressed)
        }
        if result.recorded { self.action.notify() }
        return result.changed
    }

    func actions(_ device: Device, after: Int64, limit: Int) throws -> [ActionRecord] {
        let actions = try db.query("""
            SELECT x.seq, x.button, x.toggle, x.is_on, x.at, a.name AS activity, w.name AS widget
              FROM actions x LEFT JOIN activities a ON a.id = x.activity_id LEFT JOIN widgets w ON w.id = x.widget_id
              WHERE x.device_id = ? AND x.seq > ? ORDER BY x.seq LIMIT ?
            """, device.id, after, limit).map(ActionRecord.init)
        if let last = actions.last {
            try record("actions.read", device: device.id, activity: nil, ["count": .number(Double(actions.count)), "cursor": .number(Double(last.seq))])
        }
        return actions
    }

    private static func changing(_ current: JSONValue?, data replacement: JSONValue?, set: [String: JSONValue]?,
                                 offsets: [String: Double]?, at now: Int, field: String) throws(APIError) -> JSONValue {
        var data = replacement ?? current ?? .object([:])
        if let set {
            guard replacement == nil, !set.isEmpty, current != nil else {
                throw APIError(.invalidRequest, "Use a nonempty set on an existing activity or widget without data.")
            }
            let paths = Set(set.keys).union((offsets ?? [:]).keys)
            for path in paths {
                guard (1...256).contains(path.utf8.count), !path.contains("{{"),
                      !path.split(separator: ".", omittingEmptySubsequences: false).contains("") else {
                    throw APIError(.invalidRequest, "set: \"\(path)\" is not a data path.")
                }
                guard set[path] == nil || offsets?[path] == nil,
                      !path.indices.contains(where: { path[$0] == "." && paths.contains(String(path[..<$0])) }) else {
                    throw APIError(.invalidRequest, "set and now overlap at \"\(path)\". Set each value once.")
                }
            }
            for (path, value) in set {
                do { data = try data.replacing(path, with: value) }
                catch { throw APIError(.invalidRequest, "set: \(error)") }
            }
        }
        for (path, offset) in offsets ?? [:] {
            do { data = try data.setting(path, to: .number(Double(now) + offset)) }
            catch { throw APIError(.invalidRequest, "\(field): \(error)") }
        }
        return data
    }

    private func keeping(_ data: JSONValue, from current: JSONValue, for target: Action.Target, on device: Device, after cursor: Int64, partial: Bool) throws
        -> (JSONValue, [String]) {
        let (column, id) = switch target {
        case let .activity(id): ("activity_id", id)
        case let .widget(id): ("widget_id", id)
        }
        let rows = try db.query("""
            SELECT paths FROM actions WHERE device_id = ? AND seq > ? AND \(column) = ? AND paths IS NOT NULL
            """, device.id, cursor, id)
        let decoder = JSONDecoder()
        let paths = Set(try rows.flatMap { try decoder.decode([String].self, from: Data($0.string("paths").utf8)) })
        if partial, let path = paths.first(where: { (try? current.value(at: $0)) != nil && (try? data.value(at: $0)) == nil }) {
            throw APIError(.conflict, "A later press changed \"\(path)\". Read it again before replacing its parent.")
        }
        let merged = data.keeping(paths, from: current)
        let kept = paths.filter { path in
            guard let incoming = try? data.value(at: path), let stored = try? current.value(at: path) else { return false }
            return incoming != stored
        }
        return (merged, kept.sorted())
    }

    func latestAction(_ device: Device) throws -> Int64 {
        try db.query("SELECT COALESCE(MAX(seq), 0) AS seq FROM actions WHERE device_id = ?", device.id)[0].integer("seq")
    }

    func recover(now: Int) throws {
        try db.run("""
            UPDATE activities SET phase = 'live', last_sent_at = MAX(last_sent_at, ?), delivery = 'unknown', error = 'The gateway restarted while starting this activity.'
              WHERE in_flight = 1 AND phase = 'starting' AND channel IS NOT NULL
            """, now)
        try db.execute("UPDATE activities SET in_flight = 0 WHERE in_flight = 1")
        try db.run("UPDATE widget_phones SET in_flight = 0, pushed_at = ? WHERE in_flight = 1", now)
        try db.transaction {
            try record("notification.unknown", notifications: db.query("""
                UPDATE notifications SET state = 'unknown', error = 'The gateway restarted while sending this notification.'
                  WHERE state = 'sending' RETURNING id, device_id, name
                """))
            try db.run("UPDATE notifications SET in_flight = 0 WHERE in_flight = 1")
        }
    }

    func housekeep(now: Int) throws {
        try db.transaction {
            for row in try db.query("""
                SELECT * FROM activities WHERE phase != 'ended' AND in_flight = 0 AND created_at <= ?
                """, now - Self.activityLifetime) {
                try endScheduled(Activity(row), now: now)
            }
            for row in try db.query("""
                SELECT id, device_id FROM activities a WHERE phase = 'live' AND delivery = 'accepted' AND device_state IS NULL
                  AND created_at <= ? AND NOT EXISTS (SELECT 1 FROM events WHERE device_id = a.device_id AND activity_id = a.id AND name = 'activity.unseen')
                """, now - 60) {
                try record("activity.unseen", device: try row.text("device_id", as: UUID.init(uuidString:)),
                           activity: try row.text("id", as: UUID.init(uuidString:)),
                           ["reason": .string("""
                               Apple accepted the start over a minute ago, but the phone has not reported the activity. \
                               iOS drops starts when the app's push-to-start budget is spent or Live Activities are off.
                               """)])
            }
        }
        try db.run("DELETE FROM activities WHERE phase = 'ended' AND channel IS NULL AND ended_at <= ?", now - 7 * 86400)
        try db.run("DELETE FROM actions WHERE at < ?", now - Self.actionRetention)
        try db.run("DELETE FROM invites WHERE expires_at <= ?", now)
        try db.transaction {
            try expireNotifications(now: now)
            try db.run("DELETE FROM notifications WHERE expires_at <= ? AND in_flight = 0", now)
        }
        try db.run("DELETE FROM media WHERE used_at <= ?", now - Self.mediaRetention)
        try db.run("""
            DELETE FROM actions WHERE seq IN (SELECT seq FROM (
              SELECT seq, ROW_NUMBER() OVER (PARTITION BY device_id ORDER BY seq DESC) AS n FROM actions) WHERE n > ?)
            """, Self.maximumActionsPerDevice)
        try db.run("DELETE FROM events WHERE received_at < ?", Int64(now - Self.eventRetention) * 1000)
        try db.run("""
            DELETE FROM events WHERE seq IN (SELECT seq FROM (
              SELECT seq, SUM(bytes) OVER (PARTITION BY device_id ORDER BY seq DESC) AS total FROM events) WHERE total > ?)
            """, Self.maximumEventBytesPerDevice)
    }

    func ingest(_ device: Device, _ batch: EventBatch) throws {
        let receivedAt = Self.milliseconds(.now)
        try db.transaction {
            for event in batch.events {
                let detail = String(decoding: event.detail.json, as: UTF8.self)
                try db.run("""
                    INSERT OR IGNORE INTO events (id, device_id, activity_id, source, name, at, received_at, bytes, detail)
                      VALUES (?, ?, ?, 'app', ?, ?, ?, ?, ?)
                    """, event.id, device.id, event.activity, event.name, Self.milliseconds(event.at), receivedAt, detail.utf8.count, detail)
            }
        }
    }

    func events(device: UUID?, after: Int64?, limit: Int) throws -> [StoredEvent] {
        if let after, after > (try db.query("SELECT COALESCE(MAX(seq), 0) AS seq FROM sqlite_sequence WHERE name = 'events'")[0].integer("seq")) {
            throw APIError(.invalidRequest, "after is newer than the newest event; read without after to start again.")
        }
        let rows = switch (device, after) {
        case let (device?, after?):
            try db.query("SELECT * FROM events WHERE device_id = ? AND seq > ? ORDER BY seq LIMIT ?", device, after, limit)
        case let (nil, after?):
            try db.query("SELECT * FROM events WHERE seq > ? ORDER BY seq LIMIT ?", after, limit)
        case let (device?, nil):
            Array(try db.query("SELECT * FROM events WHERE device_id = ? ORDER BY seq DESC LIMIT ?", device, limit).reversed())
        case (nil, nil):
            Array(try db.query("SELECT * FROM events ORDER BY seq DESC LIMIT ?", limit).reversed())
        }
        return try rows.map(StoredEvent.init)
    }

    func recordFailure(token: String, request: String, _ error: APIError) throws {
        guard let device = try device(column: "agent_hash", hash: Self.hash(token)) ?? device(column: "secret_hash", hash: Self.hash(token)) else {
            return
        }
        try record("request.failed", device: device.id, activity: nil, [
            "request": .string(request), "status": .number(Double(error.code.status)),
            "error": .string(error.code.rawValue), "message": .string(error.message),
        ])
    }

    func claim(now: Int, limit: Int) throws -> [Job] {
        try db.transaction {
            for row in try db.query("""
                SELECT * FROM activities WHERE phase IN ('starting', 'live') AND ends_at IS NOT NULL AND min(ends_at, created_at + ?) <= ?
                """, Self.latestActivityEnd, now) {
                try endScheduled(Activity(row), now: now)
            }
            try expireNotifications(now: now)
            let inFlight = try count(db.query("""
                SELECT (SELECT count(*) FROM activities WHERE in_flight = 1)
                     + (SELECT count(*) FROM notifications WHERE in_flight = 1)
                     + (SELECT count(*) FROM widget_phones WHERE in_flight = 1) AS n
                """))
            let free = limit - inFlight
            guard free > 0 else { return [] }
            var jobs = try db.query("""
                SELECT n.id, n.device_id, n.name, n.request, n.expires_at, d.environment, d.notification_token, d.moved_notification_token_hash
                  FROM notifications n JOIN devices d ON d.id = n.device_id
                  WHERE n.state = 'queued' AND n.retry_at <= ? AND d.notification_token IS NOT NULL ORDER BY n.retry_at, n.created_at LIMIT ?
                """, now, free).map { row in
                let id = try row.text("id", as: UUID.init(uuidString:))
                let fetchToken = Self.token("lykta_fetch_")
                let device = try row.text("environment", as: PushEnvironment.init(rawValue:))
                let token = try row.text("notification_token", as: PushToken.init(hex:))
                let moved = try row.optionalString("moved_notification_token_hash") == Self.hash(token.description)
                try db.run("UPDATE notifications SET state = 'sending', in_flight = 1, token_hash = ? WHERE id = ?", Self.hash(fetchToken), id)
                return Job.notification(NotificationJob(
                    id: id, deviceID: try row.text("device_id", as: UUID.init(uuidString:)), name: try row.text("name", as: Name.init(rawValue:)),
                    request: try JSONDecoder().decode(NotificationRequest.self, from: Data(try row.string("request").utf8)),
                    environment: moved ? device.other : device,
                    token: token, tokenMoved: moved, fetchToken: fetchToken,
                    expiresAt: Int(try row.integer("expires_at"))))
            }
            jobs += try claimWidgets(now: now, limit: free - jobs.count)
            guard jobs.count < free else { return jobs }
            let rows = try db.query("""
                SELECT a.*, d.environment, d.push_token, d.moved_push_token_hash, d.layout_version FROM activities a JOIN devices d ON d.id = a.device_id
                WHERE (a.phase != 'ended' OR a.channel IS NOT NULL) AND a.in_flight = 0 AND a.retry_at <= ?1 AND (
                  (a.phase = 'starting' AND d.push_token IS NOT NULL)
                  OR (a.phase = 'live' AND a.last_sent_at < ?1 AND a.answer_at < ?1 AND (a.alert IS NOT NULL OR a.held_until <= ?1)
                    AND (a.revision > a.sent_revision OR (
                      a.refresh_revision = a.revision AND a.immediate_at <= ?3 AND a.created_at > ?4
                      AND (a.refresh_from > a.immediate_at OR a.device_state IN ('active', 'stale'))
                      AND (a.stale_after IS NULL OR a.refresh_from + a.stale_after > ?1))))
                  OR (a.phase = 'ending' AND a.last_sent_at < ?1 AND a.answer_at < ?1)
                  OR (a.phase = 'ended' AND a.ended_at <= ?1 - 300))
                ORDER BY a.retry_at, a.last_sent_at LIMIT ?2
                """, now, free - jobs.count, now - Self.immediateUpdateInterval, now - Self.activityLifetime)
            jobs += try rows.map { row in
                let activity = try Activity(row)
                try db.run("UPDATE activities SET in_flight = 1, last_sent_at = ?, alert = NULL, urgent = 0 WHERE id = ?", now, activity.id)
                let device = try row.text("environment", as: PushEnvironment.init(rawValue:))
                let token = try row.optionalText("push_token", as: PushToken.init(hex:))
                let movedHash = try row.optionalString("moved_push_token_hash")
                let moved = token.map { Self.hash($0.description) == movedHash } ?? false
                let reason: ActivityJob.PriorityReason? = if activity.phase != .live { nil }
                    else if activity.revision == activity.sentRevision { .refresh }
                    else if activity.alert != nil { .alert }
                    else if now - activity.immediateAt >= Self.immediateUpdateInterval { .interval }
                    else if activity.urgent && now - activity.immediateAt >= Self.tapAnswerInterval { .tap }
                    else { .paced }
                return Job.activity(ActivityJob(activity: activity, claimedAt: now, priorityReason: reason,
                                                environment: activity.phase == .starting ? (moved ? device.other : device) : activity.channelEnvironment ?? device,
                                                pushToken: token, tokenMoved: moved,
                                                layoutVersion: try row.optionalText("layout_version", as: Version.init)))
            }
            return jobs
        }
    }

    func discardObsoleteRefresh(_ activity: Activity, now: Int) throws -> Bool {
        guard let original = activity.refreshFrom, now < Self.plannedEnd(of: activity),
              activity.staleAfter.map({ now < original + $0 }) != false,
              try !db.query("SELECT 1 FROM activities WHERE id = ? AND phase = 'live' AND revision = ?", activity.id, activity.revision).isEmpty else {
            try db.run("UPDATE activities SET in_flight = 0, refresh_from = NULL, refresh_revision = NULL WHERE id = ?", activity.id)
            changes.notify()
            return true
        }
        return false
    }

    func setChannel(_ channel: String, environment: PushEnvironment, for activityID: UUID) throws -> Bool {
        try db.run("UPDATE activities SET channel = ?, channel_environment = ? WHERE id = ?", channel, environment, activityID)
        return try !db.query("SELECT 1 FROM activities WHERE id = ?", activityID).isEmpty
    }

    func activePushEnvironments() throws -> Set<PushEnvironment> {
        Set(try db.query("""
            SELECT DISTINCT COALESCE(a.channel_environment, d.environment) AS environment
              FROM activities a JOIN devices d ON d.id = a.device_id
              WHERE a.phase IN ('starting', 'live')
            """).map { try $0.text("environment", as: PushEnvironment.init(rawValue:)) })
    }

    func channels() throws -> Set<String> {
        Set(try db.query("SELECT channel FROM activities WHERE channel IS NOT NULL").map { try $0.string("channel") })
    }

    func finish(_ job: Job, _ attempt: Attempt, now: Int) throws {
        switch job {
        case let .activity(job): try finish(job, attempt, now: now)
        case let .notification(job): try finish(job, attempt, now: now)
        case let .widgets(job): try finish(job, attempt, now: now)
        }
        changes.notify()
    }

    private func finish(_ job: NotificationJob, _ attempt: Attempt, now: Int) throws {
        try db.transaction {
            guard let row = try db.query("UPDATE notifications SET in_flight = 0 WHERE id = ? RETURNING failures", job.id).first else { return }
            try record("push.notification", device: job.deviceID, activity: nil, attempt.detail.merging(attempt.outcome.record) { $1 })
            switch attempt.outcome {
            case .accepted:
                try db.run("UPDATE notifications SET state = 'sent', error = NULL WHERE id = ? AND state = 'sending'", job.id)
            case let .unknown(error):
                try db.run("UPDATE notifications SET state = 'unknown', error = ? WHERE id = ? AND state = 'sending'", error, job.id)
            case let .retry(error, _):
                try db.run("""
                    UPDATE notifications SET state = 'queued', token_hash = NULL, retry_at = ?, failures = failures + 1, error = ?
                      WHERE id = ? AND state = 'sending'
                    """, now + Self.retryDelay(after: Int(try row.integer("failures"))), error, job.id)
            case let .failed(error, clearsPushToken):
                try db.run("UPDATE notifications SET state = 'failed', error = ? WHERE id = ? AND state = 'sending'", error, job.id)
                if clearsPushToken, try !db.query("UPDATE devices SET notification_token = NULL WHERE id = ? AND notification_token = ? RETURNING id",
                                                 job.deviceID, job.token).isEmpty {
                    for waiting in try db.query("""
                        UPDATE notifications SET state = 'failed', error = ? WHERE device_id = ? AND state = 'queued' RETURNING id, name
                        """, error, job.deviceID) {
                        let id = try waiting.text("id", as: UUID.init(uuidString:))
                        try record("notification.failed", device: job.deviceID, activity: nil,
                                   ["notification": .string(id.uuidString), "name": .string(try waiting.string("name")), "error": .string(error)])
                    }
                }
            case .wrongEnvironment:
                try db.run("UPDATE devices SET moved_notification_token_hash = ? WHERE id = ? AND notification_token = ?",
                           Self.hash(job.token.description), job.deviceID, job.token)
                try db.run("UPDATE notifications SET state = 'queued', token_hash = NULL WHERE id = ? AND state = 'sending'", job.id)
            case .channelGone:
                preconditionFailure("notification pushes use no channel")
            }
        }
    }

    private func finish(_ job: ActivityJob, _ attempt: Attempt, now: Int) throws {
        let phase = job.activity.phase
        var outcome = attempt.outcome
        if case let .unknown(error) = outcome, phase != .starting { outcome = .retry(error, throttled: false) }
        let outlastsThrottling = phase == .live || phase == .ending
        var failures = job.activity.failures
        var throttlingEnded = false
        if case let .retry(error, throttled) = outcome {
            throttlingEnded = outlastsThrottling && !throttled && job.activity.delivery == .throttled
            if throttlingEnded { failures = 0 }
            if !(outlastsThrottling && throttled), failures + 1 >= Self.maximumAttempts { outcome = .failed(error, clearsPushToken: false) }
        }
        let id = job.activity.id
        let revision = job.activity.revision
        try db.transaction {
            guard try !db.query("UPDATE activities SET in_flight = 0 WHERE id = ? RETURNING id", id).isEmpty else { return }
            try record(phase.pushEvent, device: job.activity.deviceID, activity: id, attempt.detail.merging(outcome.record) { $1 })
            let alert = try job.activity.alert.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            switch (phase, outcome) {
            case let (_, .retry(error, throttled)):
                try db.run("""
                    UPDATE activities SET retry_at = ?, failures = CASE WHEN ? THEN 1 ELSE failures + 1 END, delivery = ?, error = ?,
                      alert = COALESCE(alert, ?) WHERE id = ? AND phase = ?
                    """, now + Self.retryDelay(after: failures), throttlingEnded, throttled ? DeliveryState.throttled : .pending, error, alert, id, phase)
            case (.ended, _):
                try db.run("UPDATE activities SET channel = NULL WHERE id = ?", id)
            case (.starting, .accepted):
                try db.run("""
                    UPDATE activities SET phase = CASE phase WHEN 'starting' THEN 'live' ELSE phase END, delivery = 'accepted',
                      last_sent_at = MAX(last_sent_at, ?), sent_revision = ?, failures = 0, error = NULL WHERE id = ?
                    """, now, revision, id)
            case let (.starting, .unknown(error)):
                try db.run("""
                    UPDATE activities SET phase = CASE phase WHEN 'starting' THEN 'live' ELSE phase END, delivery = 'unknown',
                      last_sent_at = MAX(last_sent_at, ?), sent_revision = ?, error = ? WHERE id = ?
                    """, now, revision, error, id)
            case (.live, .accepted):
                let unseen = job.activity.deviceState != .active && job.activity.deviceState != .stale
                let refresh = !job.immediate || (unseen && job.priorityReason != .refresh)
                try db.run("""
                    UPDATE activities SET delivery = 'accepted', sent_revision = ?, failures = 0, error = NULL,
                      immediate_at = CASE WHEN ? THEN ? ELSE immediate_at END, refresh_from = ?, refresh_revision = ? WHERE id = ?
                    """, revision, job.immediate, now, refresh ? job.claimedAt : nil, refresh ? revision : nil, id)
            case let (.live, .failed(error, _)):
                try db.run("UPDATE activities SET delivery = 'failed', sent_revision = ?, failures = 0, refresh_from = NULL, refresh_revision = NULL, error = ? WHERE id = ?", revision, error, id)
            case (.ending, .accepted):
                try db.run("UPDATE activities SET phase = 'ended', ended_at = ?, delivery = 'accepted', error = NULL WHERE id = ?", now, id)
            case let (.starting, .failed(error, clearsPushToken)), let (.ending, .failed(error, clearsPushToken)):
                try db.run("UPDATE activities SET phase = 'ended', ended_at = ?, delivery = 'failed', error = ? WHERE id = ?", now, error, id)
                if clearsPushToken {
                    try db.run("UPDATE devices SET push_token = NULL WHERE id = ? AND push_token = ?", job.activity.deviceID, job.pushToken)
                }
            case (_, .channelGone):
                try db.run("""
                    UPDATE activities SET phase = 'ended', ended_at = COALESCE(ended_at, ?), channel = NULL,
                      error = 'The broadcast channel no longer exists.' WHERE id = ?
                    """, now, id)
            case (.starting, .wrongEnvironment):
                try db.run("UPDATE devices SET moved_push_token_hash = ? WHERE id = ? AND push_token = ?",
                           job.pushToken.map { Self.hash($0.description) }, job.activity.deviceID, job.pushToken)
                try db.run("UPDATE activities SET alert = COALESCE(alert, ?) WHERE id = ?", alert, id)
            case (_, .unknown):
                preconditionFailure("unknown outcomes of non-start jobs are retried")
            case (_, .wrongEnvironment):
                preconditionFailure("only pushes to a token change its environment")
            }
        }
    }

    private static func retryDelay(after failures: Int) -> Int {
        min(1 << min(failures + 1, 9), 300)
    }

    private static func pressing<T>(_ change: () throws(LayoutError) -> T) throws(APIError) -> T {
        do {
            return try change()
        } catch {
            throw APIError(.conflict, "The press cannot change the data: \(error)")
        }
    }

    private static func encoded(_ state: LyktaActivity.ContentState) throws -> String {
        String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    }

    private static func admit(_ state: LyktaActivity.ContentState, on device: Device) throws {
        guard let requirement = state.layout?.requirement, let draws = draws(requirement.version, on: device) else { return }
        throw APIError(.appUpdateRequired, "\(requirement.path) uses \(requirement.feature), which needs Lykta \(requirement.version) or later, and \(draws). "
                       + "Ask the user to update Lykta and open it once, or send the layout without it.")
    }

    private static func measure(_ activity: Activity, contentState: LyktaActivity.ContentState, filled: JSONValue, on device: Device, now: Int) throws -> Int {
        let size = try activity.admissionBytes(of: contentState.encoded(for: device.layoutVersion), now: now)
        guard !size.fits else { return size.push }
        let limit = maximumPayloadBytes
        let exceeded = size.push > limit ? "The push payload would be \(size.push) bytes; APNs allows \(limit)."
            : "The activity's name and content would be \(size.activityKit) bytes; iOS allows \(limit) for a Live Activity."
        throw APIError(.payloadTooLarge, "\(exceeded) " + (try LayoutCost.describe(filled, for: device.layoutVersion)))
    }

    private func endScheduled(_ activity: Activity, now: Int) throws {
        if now >= activity.createdAt + Self.activityLifetime {
            try db.run("""
                UPDATE activities SET phase = 'ended', ended_at = ?, error = COALESCE(error, 'Live Activities last at most 8 hours.')
                  WHERE id = ?
                """, now, activity.id)
            try record("activity.expired", device: activity.deviceID, activity: activity.id, [:])
        } else {
            _ = try end(activity, dismissAt: now, now: now, ["dismissAfter": .number(0), "scheduled": .bool(true)])
        }
    }

    private func end(_ activity: Activity, dismissAt: Int?, now: Int, _ detail: [String: JSONValue]) throws -> Activity {
        let ended = try Activity(db.query("""
            UPDATE activities SET phase = CASE WHEN phase = 'starting' AND in_flight = 0 THEN 'ended' ELSE 'ending' END,
              ended_at = CASE WHEN phase = 'starting' AND in_flight = 0 THEN ? END, dismiss_at = ?, retry_at = 0, failures = 0
              WHERE id = ? RETURNING *
            """, now, dismissAt, activity.id)[0])
        try record("activity.end", device: ended.deviceID, activity: ended.id,
                   detail.merging(["name": .string(ended.name.rawValue), "phase": .string(ended.phase.rawValue)]) { $1 })
        return ended
    }

    private func record(_ name: String, source: String = "gateway", device: UUID, activity: UUID?, _ detail: [String: JSONValue]) throws {
        let now = Self.milliseconds(.now)
        let json = String(decoding: JSONValue.object(detail).json, as: UTF8.self)
        try db.run("""
            INSERT INTO events (id, device_id, activity_id, source, name, at, received_at, bytes, detail)
              VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, UUID(), device, activity, source, name, now, now, json.utf8.count, json)
    }

    private static func describe(_ token: PushToken?, previous: PushToken?) -> String {
        switch token {
        case nil: "none"
        case previous: "unchanged"
        case let .some(token): "new \(fingerprint(token.description.utf8))"
        }
    }

    private static func time(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: Double(seconds)).ISO8601Format()
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private func device(column: String, hash: String) throws -> Device? {
        guard let row = try db.query("""
            SELECT id, environment, push_token, app_version, layout_version, notification_authorization, alert_style, notification_token,
                   notification_error
              FROM devices WHERE \(column) = ?
            """, hash).first else {
            return nil
        }
        let notifications = try row.optionalText("notification_authorization", as: NotificationSettings.Authorization.init(rawValue:)).map {
            let registration: NotificationSettings.Registration = if let token = try row.optionalText("notification_token", as: PushToken.init(hex:)) {
                .registered(token)
            } else if let error = try row.optionalString("notification_error") {
                .failed(error)
            } else {
                .pending
            }
            return NotificationSettings(authorization: $0, alertStyle: try row.text("alert_style", as: NotificationSettings.AlertStyle.init(rawValue:)),
                                        registration: registration)
        }
        return Device(id: try row.text("id", as: UUID.init(uuidString:)),
                      environment: try row.text("environment", as: PushEnvironment.init(rawValue:)),
                      pushToken: try row.optionalText("push_token", as: PushToken.init(hex:)),
                      appVersion: try row.string("app_version"),
                      layoutVersion: try row.optionalText("layout_version", as: Version.init),
                      notifications: notifications)
    }

    private func liveActivity(_ device: Device, name: Name) throws -> Activity? {
        try db.query("SELECT * FROM activities WHERE device_id = ? AND name = ? AND phase IN ('starting', 'live')", device.id, name)
            .first.map(Activity.init)
    }

    private func activity(_ device: Device, id: UUID) throws -> Activity {
        guard let row = try db.query("SELECT * FROM activities WHERE id = ? AND device_id = ?", id, device.id).first else {
            throw APIError(.notFound, "No activity has the id \(id).")
        }
        return try Activity(row)
    }

    private func count(_ rows: [Row]) throws -> Int {
        Int(try rows[0].integer("n"))
    }

    private static func text(_ value: JSONValue) -> String {
        String(decoding: value.json, as: UTF8.self)
    }

    private static func token(_ prefix: String) -> String {
        var generator = SystemRandomNumberGenerator()
        return prefix + hex((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func hash(_ token: String) -> String {
        hex(Array(SHA256.hash(data: Data(token.utf8))))
    }

    private static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f", Double(bytes) / Double(1 << 20))
    }

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String($0 >> 4, radix: 16) + String($0 & 0xF, radix: 16) }.joined()
    }
}

extension Store {
    static let maximumWidgets = 32
    static let widgetPushInterval = 20 * 60

    func widgetCredential(_ device: Device) throws -> WidgetCredential {
        try db.transaction {
            let token = Self.token("lykta_widget_")
            try db.run("""
                INSERT INTO widget_phones (device_id, token_hash) VALUES (?, ?)
                  ON CONFLICT(device_id) DO UPDATE SET token_hash = excluded.token_hash
                """, device.id, Self.hash(token))
            try record("widget.credential", device: device.id, activity: nil, [:])
            return WidgetCredential(widgetToken: token)
        }
    }

    func widgetDevice(token: String) throws -> UUID? {
        try db.query("SELECT device_id FROM widget_phones WHERE token_hash = ?", Self.hash(token)).first?.text("device_id", as: UUID.init(uuidString:))
    }

    private func widget(_ device: Device, name: Name) throws -> Widget? {
        try db.query("SELECT * FROM widgets WHERE device_id = ? AND name = ?", device.id, name).first.map(Widget.init)
    }

    func widget(_ device: UUID, id: UUID) throws -> Widget? {
        try db.query("SELECT * FROM widgets WHERE device_id = ? AND id = ?", device, id).first.map(Widget.init)
    }

    func widgets(_ device: UUID) throws -> [Widget] {
        try db.query("SELECT * FROM widgets WHERE device_id = ? ORDER BY updated_at DESC, id", device).map(Widget.init)
    }

    private func widgetGeneration(_ device: Device, id: UUID?) throws -> Int? {
        try db.query("""
            INSERT INTO widget_phones (device_id, token_hash, generation) VALUES (?, ?, 1)
              ON CONFLICT(device_id) DO UPDATE SET generation = generation + 1, error = NULL, failures = 0, retry_at = 0
              WHERE places_known = 0 OR EXISTS (SELECT 1 FROM widget_places WHERE widget_id = ?)
              RETURNING generation
            """, device.id, Self.hash(Self.token("lykta_widget_")), id).first.map { Int(try $0.integer("generation")) }
    }

    func putWidget(_ device: Device, name: Name, request: WidgetRequest, now: Int) throws -> (id: UUID, created: Bool) {
        let (id, created, changed) = try db.transaction {
            let current = try widget(device, name: name)
            let (title, layout, data, content, requirement, kept) = try widgetContent(device, current: current, request: request, now: now)
            let staleAfter = request.staleAfter ?? current?.staleAfter
            let id = current?.id ?? UUID()
            let changed = current == nil || current?.title != title || current?.layout != layout || current?.data != data || request.staleAfter != nil
            let generation = changed ? try widgetGeneration(device, id: current?.id) : current?.generation
            let revision = (current?.revision ?? 0) + (changed ? 1 : 0)
            if changed {
                try db.run("""
                    INSERT INTO widgets (id, device_id, name, title, layout, data, content, requires, stale_after, revision, generation, created_at, updated_at)
                      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                      ON CONFLICT(id) DO UPDATE SET title = excluded.title, layout = excluded.layout, data = excluded.data,
                        content = excluded.content, requires = excluded.requires, stale_after = excluded.stale_after,
                        revision = excluded.revision, generation = excluded.generation, updated_at = excluded.updated_at
                    """, id, device.id, name, title, Self.text(layout), Self.text(data), Self.text(content),
                           requirement.version.description, staleAfter, revision, generation, now, now)
            }
            try record("widget.put", device: device.id, activity: nil, [
                "widget": .string(id.uuidString), "revision": .number(Double(revision)),
                "generation": generation.map { .number(Double($0)) } ?? .null,
                "cursor": request.cursor.map { .number(Double($0)) } ?? .null, "kept": .array(kept.map(JSONValue.string)),
            ])
            return (id, current == nil, changed)
        }
        if changed { changes.notify() }
        return (id, created)
    }

    func renderWidget(_ device: Device, name: Name, request: WidgetRequest, now: Int) throws -> RenderInput {
        try db.transaction {
            let preview = try widgetContent(device, current: try widget(device, name: name), request: request, now: now)
            return .widget(layout: preview.layout, data: preview.data)
        }
    }

    private func widgetContent(_ device: Device, current: Widget?, request: WidgetRequest, now: Int) throws
        -> (title: String, layout: JSONValue, data: JSONValue, content: JSONValue, requirement: Layout.Requirement, kept: [String]) {
        if let expected = request.ifRevision, expected != current?.revision {
            throw APIError(.conflict, "The widget is no longer at revision \(expected). Read it again, then send your change.")
        }
        if current == nil, try count(db.query("SELECT count(*) AS n FROM widgets WHERE device_id = ?", device.id)) >= Self.maximumWidgets {
            throw APIError(.tooManyWidgets, "Delete a widget before creating another; the limit is \(Self.maximumWidgets).")
        }
        guard let title = request.title ?? current?.title, let template = request.layout ?? current?.layout else {
            throw APIError(.invalidRequest, "Creating a widget needs a title and a layout.")
        }
        var data = try Self.changing(current?.data, data: request.data, set: request.set, offsets: request.now, at: now, field: "$.now")
        var kept: [String] = []
        if let current, let cursor = request.cursor {
            (data, kept) = try keeping(data, from: current.data, for: .widget(current.id), on: device, after: cursor, partial: request.set != nil)
        }
        let prepared = try expanding(template, on: device) { saved throws(LayoutError) in try PreparedParts(template, saved: saved, for: .widget) }
        let (layout, content, requirement) = try Self.admitWidget(prepared, data: data, on: device)
        return (title, layout, data, content, requirement, kept)
    }

    private static func admitWidget(_ prepared: PreparedParts, data: JSONValue, on device: Device) throws -> (JSONValue, JSONValue, Layout.Requirement) {
        let layout: JSONValue
        let content: JSONValue
        let admitted: WidgetLayout
        do {
            layout = prepared.value
            content = try prepared.filled(with: data)
            admitted = try WidgetLayout(json: content.json)
        } catch { throw APIError(.invalidLayout, error.description) }
        guard let requirement = admitted.requirement else { preconditionFailure("Every widget records its presentation's required version") }
        if let draws = Self.draws(requirement.version, on: device) {
            throw APIError(.appUpdateRequired, "\(requirement.path) uses \(requirement.feature), which needs Lykta \(requirement.version) or later, and \(draws). "
                           + "Ask the user to update Lykta and open it once.")
        }
        return (layout, content, requirement)
    }

    private func press(_ action: Action, on device: Device, changing data: JSONValue, buttons: [String: Effects], toggles: [String: Bool], now: Int,
                       detail: inout [String: JSONValue]) throws -> (data: JSONValue, sequence: Int64) {
        let (surface, column, target) = switch action.target {
        case let .activity(id): ("activity", "activity_id", id)
        case let .widget(id): ("widget", "widget_id", id)
        }
        switch action.input {
        case let .button(name):
            guard let effects = buttons[name] else { throw APIError(.conflict, "The \(surface) no longer shows the button \(name).") }
            let changed = try Self.pressing { () throws(LayoutError) in try effects.applied(to: data, at: Self.date(now)) }
            let row = try db.query("INSERT INTO actions (id, device_id, \(column), button, at, paths) VALUES (?, ?, ?, ?, ?, ?) RETURNING seq",
                                   action.id, device.id, target, name, now, Self.text(.array(effects.paths.map(JSONValue.string))))
            detail["button"] = .string(name)
            return (changed, try row[0].integer("seq"))
        case let .toggle(path, isOn):
            guard toggles[path] != nil else { throw APIError(.conflict, "The \(surface) no longer shows the toggle \(path).") }
            let changed = try Self.pressing { () throws(LayoutError) in try data.replacing(path, with: .bool(isOn)) }
            let row = try db.query("INSERT INTO actions (id, device_id, \(column), toggle, is_on, at, paths) VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING seq",
                                   action.id, device.id, target, path, isOn, now, Self.text(.array([.string(path)])))
            detail["toggle"] = .string(path)
            detail["isOn"] = .bool(isOn)
            return (changed, try row[0].integer("seq"))
        }
    }

    private func actOnWidget(_ device: Device, id: UUID, action: Action, now: Int) throws {
        guard let widget = try widget(device.id, id: id) else { throw APIError(.notFound, "The widget has been deleted.") }
        let shown = try WidgetLayout(json: widget.content.json)
        var detail: [String: JSONValue] = ["widget": .string(id.uuidString), "name": .string(widget.name.rawValue)]
        let changed = try press(action, on: device, changing: widget.data, buttons: shown.buttons, toggles: shown.toggles, now: now, detail: &detail).data
        if changed != widget.data {
            let content: JSONValue
            let requirement: Layout.Requirement
            do { (_, content, requirement) = try Self.admitWidget(PreparedParts(widget.layout, saved: [:], for: .widget), data: changed, on: device) }
            catch let error as APIError where error.code == .invalidLayout { throw APIError(.conflict, error.message) }
            try db.run("UPDATE widgets SET data = ?, content = ?, requires = ?, revision = revision + 1, updated_at = ? WHERE id = ?",
                       Self.text(changed), Self.text(content), requirement.version.description, now, id)
            detail["revision"] = .number(Double(widget.revision + 1))
        }
        try record("widget.action", device: device.id, activity: nil, detail)
    }

    func deleteWidget(_ device: Device, name: Name) throws {
        let notified = try db.transaction {
            guard let widget = try widget(device, name: name) else { throw APIError(.notFound, "No widget has the name \(name).") }
            let generation = try widgetGeneration(device, id: widget.id)
            try db.run("DELETE FROM widgets WHERE id = ?", widget.id)
            try record("widget.delete", device: device.id, activity: nil,
                       ["widget": .string(widget.id.uuidString), "revision": .number(Double(widget.revision)), "generation": generation.map { .number(Double($0)) } ?? .null])
            return generation != nil
        }
        if notified { changes.notify() }
    }

    func widgetList(_ device: Device, now: Int) throws -> [WidgetStatus] {
        let widgets = try widgets(device.id)
        guard !widgets.isEmpty else { return [] }
        let phone = try widgetPhone(device.id)
        let places = try Dictionary(grouping: widgetPlaces(device.id)) { try $0.text("widget_id", as: UUID.init(uuidString:)) }
        return try widgets.map { try Self.widgetStatus($0, device: device, phone: phone, places: places[$0.id] ?? [], now: now) }
    }

    func widgetDetail(_ device: Device, name: Name, now: Int) throws -> WidgetDetail {
        guard let widget = try widget(device, name: name) else { throw APIError(.notFound, "No widget has the name \(name).") }
        return try widgetDetail(widget, device: device, now: now)
    }

    func widgetDetail(_ device: Device, id: UUID, now: Int) throws -> WidgetDetail {
        guard let widget = try widget(device.id, id: id) else { throw APIError(.notFound, "The widget has been deleted.") }
        return try widgetDetail(widget, device: device, now: now)
    }

    private func widgetPlaces(_ device: UUID) throws -> [Row] {
        try db.query("""
            SELECT p.* FROM widgets w JOIN widget_places p ON p.widget_id = w.id WHERE w.device_id = ? ORDER BY p.family
            """, device)
    }

    private func widgetPhone(_ device: UUID) throws -> Row {
        guard let phone = try db.query("SELECT * FROM widget_phones WHERE device_id = ?", device).first else {
            throw APIError.unauthorized
        }
        return phone
    }

    private func widgetDetail(_ widget: Widget, device: Device, now: Int) throws -> WidgetDetail {
        let places = try db.query("SELECT * FROM widget_places WHERE widget_id = ? ORDER BY family", widget.id)
        let status = try Self.widgetStatus(widget, device: device, phone: widgetPhone(device.id), places: places, now: now)
        return WidgetDetail(status: status, layout: widget.layout, data: widget.data)
    }

    private static func widgetStatus(_ widget: Widget, device: Device, phone: Row, places: [Row], now: Int) throws -> WidgetStatus {
        let families = try places.map { try $0.text("family", as: WidgetLayout.Family.init(rawValue:)) }
        let receipt = try places.compactMap { row -> WidgetStatus.Fetch? in
            guard let revision = try row.optionalInteger("fetched_revision"), let at = try row.optionalInteger("fetched_at") else { return nil }
            return WidgetStatus.Fetch(revision: Int(revision), at: date(Int(at)))
        }.max { ($0.revision, $0.at) < ($1.revision, $1.at) }
        let delivery: WidgetStatus.Delivery
        var error: String?
        var nextPush: Date?
        if let draws = Self.draws(widget.requires, on: device) {
            delivery = .failed
            error = "This widget needs Lykta \(widget.requires) or later, and \(draws). Ask the user to update Lykta and open it once."
        } else if receipt?.revision == widget.revision {
            delivery = .fetched
        } else if families.isEmpty, try phone.integer("places_known") != 0 {
            delivery = .notPlaced
        } else if let generation = widget.generation {
            if try phone.optionalString("push_token") == nil {
                delivery = .failed
                error = try phone.optionalString("error") ?? "The phone has not shared its widget push token yet. Open Lykta on the phone."
            } else if let failure = try phone.optionalString("error"), try phone.integer("retry_at") == 0 {
                delivery = .failed
                error = failure
            } else if generation <= Int(try phone.integer("pushed_generation")) {
                delivery = .accepted
            } else {
                delivery = .pending
                let pushed = Int(try phone.integer("pushed_at"))
                let next = max(now, pushed == 0 ? now : pushed + Self.widgetPushInterval, Int(try phone.integer("retry_at")))
                nextPush = date(next)
            }
        } else {
            delivery = .pending
        }
        return WidgetStatus(name: widget.name, id: widget.id, title: widget.title, revision: widget.revision, delivery: delivery,
                            nextPush: nextPush, error: error, placed: families, fetched: receipt,
                            createdAt: date(widget.createdAt), updatedAt: date(widget.updatedAt))
    }

    func widgetAttempted(_ device: Device, id: UUID, deadline: Int, now: Int) throws -> Bool {
        let status = try widgetDetail(device, id: id, now: now).status
        return [.fetched, .notPlaced, .failed].contains(status.delivery) || status.nextPush.map { $0.timeIntervalSince1970 > Double(deadline) } == true
    }

    func reportWidgets(_ device: UUID, report: WidgetReport) throws {
        try db.transaction {
            let latest = try widgetPhone(device).integer("report_sequence")
            guard report.sequence > latest else {
                try record("widget.reportIgnored", device: device, activity: nil,
                           ["sequence": .number(Double(report.sequence)), "latest": .number(Double(latest))])
                return
            }
            try db.run("UPDATE widget_phones SET report_sequence = ?, places_known = 1 WHERE device_id = ?", report.sequence, device)
            try db.run("UPDATE devices SET layout_version = ? WHERE id = ?", report.layoutVersion.description, device)
            if let token = report.pushToken {
                try db.run("UPDATE widget_phones SET push_token = ?, error = NULL, failures = 0, retry_at = 0 WHERE device_id = ? AND push_token IS NOT ?", token, device, token)
            }
            func recordPlace(_ place: WidgetPlace, placed: Bool) throws {
                try record("widget.placed", device: device, activity: nil,
                           ["widget": .string(place.widget.uuidString), "family": .string(place.family.rawValue), "placed": .bool(placed)])
            }
            var added = Set(report.places)
            for row in try widgetPlaces(device) {
                let place = WidgetPlace(widget: try row.text("widget_id", as: UUID.init(uuidString:)), family: try row.text("family", as: WidgetLayout.Family.init(rawValue:)))
                if added.remove(place) == nil {
                    try db.run("DELETE FROM widget_places WHERE widget_id = ? AND family = ?", place.widget, place.family.rawValue)
                    try recordPlace(place, placed: false)
                }
            }
            for place in added {
                let rows = try db.query("""
                    INSERT INTO widget_places (widget_id, family) SELECT id, ? FROM widgets WHERE device_id = ? AND id = ? RETURNING widget_id
                    """, place.family.rawValue, device, place.widget)
                if !rows.isEmpty { try recordPlace(place, placed: true) }
            }
        }
        changes.notify()
    }

    func widgetSummaries(_ device: UUID) throws -> [WidgetSummary] {
        try db.query("SELECT id, title, updated_at FROM widgets WHERE device_id = ? ORDER BY updated_at DESC, id", device).map {
            try WidgetSummary(id: $0.text("id", as: UUID.init(uuidString:)), title: $0.string("title"), updatedAt: Self.date(Int($0.integer("updated_at"))))
        }
    }

    func fetchWidget(_ device: UUID, id: UUID, family: WidgetLayout.Family, have: Int?, layout: Version, now: Int) throws -> WidgetSnapshot? {
        let snapshot = try db.transaction {
            guard let widget = try widget(device, id: id) else { throw APIError(.widgetDeleted, "This widget was deleted. Choose another widget.") }
            try db.run("UPDATE devices SET layout_version = ? WHERE id = ?", layout.description, device)
            let drawn = if layout >= widget.requires, case let .object(presentations) = widget.content {
                presentations[family.rawValue] != nil
            } else {
                false
            }
            try db.run("""
                INSERT INTO widget_places (widget_id, family, fetched_revision, fetched_at) VALUES (?, ?, ?, ?)
                  ON CONFLICT(widget_id, family) DO UPDATE SET fetched_revision = excluded.fetched_revision, fetched_at = excluded.fetched_at
                  WHERE excluded.fetched_revision IS NOT NULL
                """, id, family.rawValue, drawn ? widget.revision : nil, drawn ? now : nil)
            try record("widget.fetch", device: device, activity: nil,
                       ["widget": .string(id.uuidString), "revision": .number(Double(widget.revision)), "family": .string(family.rawValue), "drawn": .bool(drawn)])
            if drawn, have == widget.revision { return WidgetSnapshot?.none }
            return WidgetSnapshot(id: id, title: widget.title, revision: widget.revision,
                                  staleAt: widget.staleAfter.map { Date(timeIntervalSince1970: Double(widget.updatedAt) + Double($0)) },
                                  content: layout >= widget.requires ? .layout(widget.content) : .requires(widget.requires))
        }
        changes.notify()
        return snapshot
    }

    private func claimWidgets(now: Int, limit: Int) throws -> [Job] {
        try db.query("""
            SELECT p.*, d.environment FROM widget_phones p JOIN devices d ON d.id = p.device_id
              WHERE p.generation > p.pushed_generation AND p.push_token IS NOT NULL AND p.in_flight = 0
                AND (p.error IS NULL OR p.retry_at > 0) AND p.retry_at <= ? AND (p.pushed_at = 0 OR p.pushed_at <= ?)
              ORDER BY p.retry_at, p.pushed_at LIMIT ?
            """, now, now - Self.widgetPushInterval, limit).map { row in
                let device = try row.text("device_id", as: UUID.init(uuidString:))
                let token = try row.text("push_token", as: PushToken.init(hex:))
                let moved = try row.optionalString("moved_push_token_hash") == Self.hash(token.description)
                let environment = try row.text("environment", as: PushEnvironment.init(rawValue:))
                try db.run("UPDATE widget_phones SET in_flight = 1 WHERE device_id = ?", device)
                return .widgets(WidgetJob(deviceID: device, generation: Int(try row.integer("generation")), token: token,
                                          environment: moved ? environment.other : environment, tokenMoved: moved))
            }
    }

    private func finish(_ job: WidgetJob, _ attempt: Attempt, now: Int) throws {
        try db.transaction {
            guard let row = try db.query("UPDATE widget_phones SET in_flight = 0 WHERE device_id = ? RETURNING push_token, failures", job.deviceID).first else { return }
            guard try row.optionalString("push_token") == job.token.description else {
                switch attempt.outcome {
                case .accepted, .unknown: try db.run("UPDATE widget_phones SET pushed_at = ? WHERE device_id = ?", now, job.deviceID)
                default: break
                }
                try record("push.widgets", device: job.deviceID, activity: nil,
                           attempt.detail.merging(["outcome": .string("superseded")]) { $1 })
                return
            }
            var detail = attempt.outcome.record
            switch attempt.outcome {
            case .accepted:
                try db.run("UPDATE widget_phones SET pushed_generation = ?, pushed_at = ?, failures = 0, retry_at = 0, error = NULL WHERE device_id = ?", job.generation, now, job.deviceID)
            case let .retry(message, _):
                detail["outcome"] = .string("retry")
                try db.run("UPDATE widget_phones SET failures = failures + 1, retry_at = ?, error = ? WHERE device_id = ?",
                           now + Self.retryDelay(after: Int(try row.integer("failures"))), message, job.deviceID)
            case let .unknown(message):
                try db.run("UPDATE widget_phones SET failures = failures + 1, pushed_at = ?, retry_at = ?, error = ? WHERE device_id = ?",
                           now, now + Self.widgetPushInterval, message, job.deviceID)
            case .wrongEnvironment:
                try db.run("UPDATE widget_phones SET moved_push_token_hash = ? WHERE device_id = ? AND push_token = ?", Self.hash(job.token.description), job.deviceID, job.token)
            case let .failed(message, clears):
                if clears {
                    try db.run("UPDATE widget_phones SET push_token = NULL WHERE device_id = ? AND push_token = ?", job.deviceID, job.token)
                }
                try db.run("UPDATE widget_phones SET retry_at = 0, error = ? WHERE device_id = ? AND generation = ?", message, job.deviceID, job.generation)
            case .channelGone: preconditionFailure("Widget pushes use no channel")
            }
            try record("push.widgets", device: job.deviceID, activity: nil, attempt.detail.merging(detail) { $1 })
        }
    }
}
