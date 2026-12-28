import Foundation
@testable import LyktaCore
import Testing
@testable import LyktaGateway

struct GatewayTests {
    let store: Store
    let push = FakePush()
    let api: API
    let credentials: Credentials
    let now = Int(Date().timeIntervalSince1970)
    let bundleInstance = UUID()

    init() async throws {
        store = try Store(path: ":memory:")
        api = API(store: store, maximumDevices: 2, maximumLiveActivities: 2, environments: [.development],
                  enrolment: Enrolment(appID: AppAttestTests.appID), version: Version(9, 9, 9), shutdown: Shutdown(), renders: RenderQueue(workerTokenHash: nil))
        credentials = try await api.handle(Self.registration(.invite(try await store.invite(now: now)))).decoded()
        _ = try await report([])
    }

    @Test(arguments: [("budget", "APNs allows 4096"), (String(repeating: "n", count: 64), "iOS allows 4096 for a Live Activity")])
    func admissionNamesTheTighterLimitAndLeavesRoomToEnd(name: String, limit: String) async throws {
        try await put(name, ["title": "Build", "layout": Self.layout("{{text}}"), "data": ["text": ""]])
        try await deliver(at: now)
        var admitted: Admitted?
        var refusal: Refusal?
        for length in stride(from: 3_600, to: 4_400, by: 16) {
            let response = try await send("PUT", "/v1/activities/\(name)", body: ["data": ["text": .string(Self.noise(length))]])
            guard response.status == 200 else {
                #expect(response.status == 413)
                refusal = try response.decoded()
                break
            }
            admitted = try response.decoded()
        }
        let message = try #require(refusal?.message)
        #expect(message.contains(limit), "\(message)")
        #expect(try #require(admitted).payloadBytes > 4_040)
        try await deliver(at: now + 2)
        #expect(try await send("DELETE", "/v1/activities/\(name)").status == 200)
        try await deliver(at: now + 4)
        #expect(push.sent.suffix(2) == ["update 10", "end 10"])
        #expect(try await status(name) == Status(state: "ended", delivery: "accepted", error: nil))
    }

    @Test func aPutThatChangesNothingMeasuresTheStoredContent() async throws {
        let composed = String(repeating: "\u{E9}", count: 120)
        let decomposed = String(repeating: "e\u{301}", count: 120)
        let started: Admitted = try await send("PUT", "/v1/activities/accent",
                                               body: ["title": .string(composed), "layout": Self.layout("{{text}}"), "data": ["text": "x"]]).decoded()
        let unchanged: Admitted = try await send("PUT", "/v1/activities/accent", body: ["title": .string(decomposed)]).decoded()
        #expect(unchanged.payloadBytes == started.payloadBytes)
    }

    @Test func phonesThatReadTheCompactFormFitMoreContent() async throws {
        for (index, (name, version)) in [("legacy", Version(0, 7, 1)), ("compact", Layout.version)].enumerated() {
            try await reportVersion("1.0", layoutVersion: version)
            try await put(name, ["title": "Build", "layout": Self.layout("{{text}}"), "data": ["text": ""]])
            let path = "/v1/activities/\(name)"
            if version == Version(0, 7, 1) {
                let refused = try await send("PUT", path, body: ["data": ["text": .string(Self.noise(3_700))]])
                #expect(refused.status == 413)
                #expect(try refused.decoded() as Failure == Failure(error: "payload_too_large"))
            }
            let length = version == Version(0, 7, 1) ? 3_500 : 3_920
            try await put(name, ["data": ["text": .string(Self.noise(length))]])
            try await deliver(at: now + 10 * index)
            #expect(try await send("DELETE", "/v1/activities/\(name)").status == 200)
            try await deliver(at: now + 10 * index + 2)
            #expect(try await status(name) == Status(state: "ended", delivery: "accepted", error: nil))
        }
    }

    @Test(arguments: [(Layout.version, true), (Version(0, 7, 1), false)])
    func eachPhoneGetsTheLayoutFormItReads(version: Version, compact: Bool) async throws {
        try await reportVersion("1.0", layoutVersion: version)
        try await put("build", Self.start)
        try await deliver(at: now)
        try await put("build", ["data": ["step": "Test"]])
        try await deliver(at: now + 2)
        #expect(push.layouts.map { $0.hasPrefix("~1") } == [compact, compact])
        let events: Events = try await send("GET", "/v1/events").decoded()
        let pushes = events.events.filter { $0.name.hasPrefix("push.") }
        #expect(pushes.map { $0.detail["compact"] } == [.bool(compact), .bool(compact)])
        let fingerprints = events.events.filter { $0.name == "activity.put" }.compactMap { $0.detail["fingerprint"] }
        #expect(fingerprints.count == 2)
        #expect(pushes.compactMap { $0.detail["fingerprint"] } == fingerprints)
    }

    @Test func oversizedLayoutsNameTheirCostliestPartsAndChangeNothing() async throws {
        try await put("budget", Self.start)
        let response = try await send("PUT", "/v1/activities/budget", body: ["layout": Self.layout(["vstack": .array(["logo", .string(Self.noise(7_000))])])])
        let refusal: Refusal = try response.decoded()
        #expect(response.status == 413)
        #expect(refusal.message.contains("layout.lockScreen.vstack[1] ~"), "\(refusal.message)")
        let unchanged: Detail = try await send("GET", "/v1/activities/budget").decoded()
        #expect(unchanged.revision == 1)
    }

    @Test func oversizedLayoutsOfManyShortRowsNameTheContainerThatHoldsThem() async throws {
        try await put("budget", Self.start)
        let text = Array(Self.noise(90 * 60))
        let rows = (0..<60).map { JSONValue.string(String(text[$0 * 90..<($0 + 1) * 90])) }
        let response = try await send("PUT", "/v1/activities/budget", body: ["layout": Self.layout(["vstack": .array(["logo", ["vstack": .array(rows)]])])])
        let refusal: Refusal = try response.decoded()
        #expect(response.status == 413)
        #expect(refusal.message.contains("layout.lockScreen.vstack[1].vstack ~"), "\(refusal.message)")
        #expect(!refusal.message.contains("layout.lockScreen ~"), "\(refusal.message)")
    }

    @Test func resetBetweenAuthenticationAndSyncReturnsUnauthorized() async throws {
        let device = try #require(try await store.device(secret: credentials.deviceSecret))
        try await store.deleteDevice(device)
        let report = DeviceReport(pushToStartToken: nil, appVersion: "1.0", layoutVersion: Layout.version,
                                  bundleInstance: bundleInstance, activities: [],
                                  notifications: NotificationSettings(authorization: .notDetermined, alertStyle: .banner, registration: .pending))
        let error = try await #require(throws: APIError.self) { try await store.sync(device, report: report, now: now) }
        #expect(error.code == .unauthorized)
    }

    @Test func registersOnlyAttestedAppsAndInvitedDevices() async throws {
        let invite = try await store.invite(now: now)
        let refusals: [(Registration.Proof, String)] = [
            (.invite("lykta_invite_unknown"), "The invite is unknown, used or expired."),
            (.attestation(keyID: AppAttestTests.keyID, object: AppAttestTests.object, challenge: Data(count: 56)),
             "The challenge did not come from this gateway. Ask for a new one."),
            (.attestation(keyID: AppAttestTests.keyID, object: AppAttestTests.object, challenge: try await challenge()),
             "The app could not prove it is a genuine Lykta install: its certificate does not lead to Apple's App Attest root."),
        ]
        for (proof, message) in refusals {
            let response = await api.handle(Self.registration(proof))
            #expect(response.status == 403)
            #expect(try response.decoded() as Refusal == Refusal(error: "registration_refused", message: message))
        }
        #expect(await api.handle(Self.registration(.invite(invite))).status == 201)
        let reset = HTTPRequest(method: "DELETE", target: "/v1/device", headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: [])
        try #require(await api.handle(reset).status == 204)
        let replay = await api.handle(Self.registration(.invite(invite)))
        #expect(replay.status == 403)
        #expect(try replay.decoded() as Failure == Failure(error: "registration_refused"))
        let unproven = await api.handle(HTTPRequest(method: "POST", target: "/v1/devices", headers: [:],
                                                    body: #"{"environment": "development", "appVersion": "1.0 (1)"}"#.utf8.map { $0 }))
        #expect(unproven.status == 400)
    }

    @Test func aPushAndItsWaitingPutSurviveReset() async throws {
        let seen = store.changes.generation
        async let pending = send("PUT", "/v1/activities/build?wait=5", body: Self.start)
        try await store.changes.requireChange(since: seen)
        let jobs = try await store.claim(now: now, limit: 4)
        let reset = await api.handle(HTTPRequest(method: "DELETE", target: "/v1/device",
                                                 headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: []))
        #expect(reset.status == 204)
        let delivery = Delivery(store: store, push: push, shutdown: Shutdown())
        for job in jobs {
            try await store.finish(job, try await delivery.send(job, now: now), now: now)
        }
        #expect(push.sent == ["createChannel"])
        #expect(try await store.channels().isEmpty)
        let response = try await pending
        #expect(response.status == 404)
    }

    @Test func aPendingStartWaitsForDeliveryToResumeAfterShutdown() async throws {
        try await put("build", Self.start)
        let shutdown = Shutdown()
        let delivery = Delivery(store: store, push: push, shutdown: shutdown)
        let jobs = try await store.claim(now: now, limit: 4)
        shutdown.request()
        for job in jobs {
            try await store.finish(job, try await delivery.send(job, now: now), now: now)
        }
        #expect(!push.sent.contains("start"))
        try await deliver(at: now + 2)
        #expect(push.sent == ["createChannel", "start"])
        #expect(try await status("build") == Status(state: "live", delivery: "accepted", error: nil))
    }

    @Test func everyAcceptedChangeAdvancesTheRevision() async throws {
        try await put("build", ["title": "Build", "layout": Self.layout("Done")])
        try await put("build", ["layout": Self.layout("{{step}}"), "data": ["step": "Done"]])
        try await put("build", ["layout": Self.layout("{{step}}"), "data": ["step": "Done"]])
        try await put("build", ["endAfter": .number(600)])
        try await put("build", ["data": ["step": "Running"]])
        let detail: Detail = try await send("GET", "/v1/activities/build").decoded()
        #expect(detail.revision == 4)
        #expect(detail.data == ["step": "Running"])
    }

    @Test func eventCursorsNeverPointBackwards() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite").path()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let old = try Store(path: path)
        let registered = Store.newCredentials()
        try await old.registerDevice(environment: .development, appVersion: "1.0 (1)", admission: .invited(try await old.invite(now: now)),
                                     credentials: registered, maximumDevices: 1, now: now)
        try Database(path: path).execute("""
            ALTER TABLE events RENAME TO new_events; DROP INDEX device_events; DROP INDEX event_age;
            CREATE TABLE events (
              seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
              activity_id TEXT, source TEXT NOT NULL CHECK (source IN ('app', 'gateway')), name TEXT NOT NULL, at INTEGER NOT NULL,
              received_at INTEGER NOT NULL, bytes INTEGER NOT NULL, detail TEXT NOT NULL
            ) STRICT;
            CREATE INDEX device_events ON events(device_id, seq);
            CREATE INDEX event_age ON events(received_at);
            INSERT INTO events SELECT * FROM new_events; DROP TABLE new_events; DELETE FROM sqlite_sequence WHERE name = 'events';
            """)
        let migrated = try Store(path: path)
        let first = try await migrated.events(device: nil, after: nil, limit: 10)
        #expect(first.map(\.name) == ["device.registered"])
        try await migrated.housekeep(now: now + Store.eventRetention + 60)
        let device = try #require(try await migrated.device(secret: registered.deviceSecret))
        try await migrated.ingest(device, EventBatch(events: [Event(id: UUID(), at: Date(), name: "app.launch", activity: nil, detail: [:])]))
        #expect(try await migrated.events(device: nil, after: first[0].seq, limit: 10).map(\.name) == ["app.launch"])
        let error = try await #require(throws: APIError.self) { try await migrated.events(device: nil, after: first[0].seq + 5, limit: 10) }
        #expect(error.code == .invalidRequest)
    }

    @Test(arguments: [false, true])
    func repeatedPickersWriteStableIdsAndKeepNewerPresses(widget: Bool) async throws {
        let path = widget ? "/v1/widgets/choice" : "/v1/activities/choice"
        let label: JSONValue = [
            "if": ["equals": .array(["{{item}}", "{{pick.id}}"])], "then": "YES", "else": "NO",
            "modifiers": .array([["frame": ["width": .number(48), "height": .number(36)]]]),
        ]
        let row: JSONValue = ["button": "{{item}}", "label": label, "set": ["pick.id": "{{item}}"]]
        let picker: JSONValue = ["hstack": .array([["each": "items", "as": "item", "do": row]])]
        let layout = try widget ? JSONValue.object(["systemSmall": picker]) : Self.layout(picker).setting("background", to: "black")
        let data: JSONValue = ["items": .array(["a", "b"]), "pick": ["id": "a"], "note": "old"]
        let start = try await send("PUT", path, body: ["title": "Choices", "layout": layout, "data": data])
        let started: Identified = try start.decoded()
        if !widget {
            try await deliver(at: now)
            let content = try Self.contentState(#require(push.layouts.last))
            #expect(content.layout?.lockScreen.pressedButtons == ["b"])
        }
        let tap = await act(Action(id: UUID(), target: widget ? .widget(started.id) : .activity(started.id), input: .button("b")))
        #expect(tap.status == (widget ? 204 : 200))
        let patch: JSONValue = ["set": ["pick.id": "a", "note": .null, "items": .array(["b", "a"])], "cursor": .number(0)]
        #expect(try await send("PUT", path, body: patch.setting("ifRevision", to: .number(1))).status == 409)
        #expect(try await send("PUT", path, body: ["set": ["pick": .null], "cursor": .number(0)]).status == 409)
        let updated: Detail = try await send("PUT", path, body: patch).decoded()
        #expect(updated.revision == 3)
        #expect(try updated.data.value(at: "pick.id") == "b")
        #expect(try updated.data.value(at: "note") == .null)
        let shown = try layout.filled(with: updated.data, for: widget ? .widget : .activity)
        let rows = try shown.value(at: widget ? "systemSmall.hstack" : "lockScreen.hstack")
        #expect(try rows.value(at: "0.label.if") == .bool(true))
        #expect(try rows.value(at: "1.label.if") == .bool(false))
        let same: Detail = try await send("PUT", path, body: patch).decoded()
        #expect(same.revision == 3)
        let acknowledged: Detail = try await send("PUT", path, body: patch.setting("cursor", to: .number(1))).decoded()
        #expect(try acknowledged.data.value(at: "pick.id") == "a")
    }

    @Test(arguments: [false, true])
    func invalidPartialUpdatesAreAtomic(widget: Bool) async throws {
        let path = widget ? "/v1/widgets/counter" : "/v1/activities/counter"
        _ = try await send("PUT", path, body: widget ? Self.widgetCounter : Self.buttonCounter)
        let rejected: [JSONValue] = [
            ["set": [:]], ["set": ["count": .number(3)], "data": ["count": .number(4)]],
            ["set": ["count": .number(3), "missing": .null]], ["set": ["count..a": .null]],
            ["set": ["count": .number(3)], "now": ["count": .number(1)]],
            ["set": ["count": .number(3), "count.a": .number(1)]],
        ]
        for body in rejected { #expect(try await send("PUT", path, body: body).status == 400) }
        let original: Detail = try await send("GET", path).decoded()
        #expect(original.revision == 1)
        #expect(try original.data.value(at: "count") == .number(0))
    }

    @Test func aClaimedStartHoldsAdmissionUntilDeliveryFinishes() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        let shutdown = try Shutdown(maintenance: Maintenance(path: path))
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + ".waiting")
        }
        let owner = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        let entered = Signal(), resume = Signal()
        let push = FakePush {
            entered.notify()
            do { try await resume.requireChange(since: 0) }
            catch { Issue.record(error) }
        }
        try await put("build", Self.start)
        async let run: Void = Delivery(store: store, push: push, shutdown: shutdown).run()
        defer { shutdown.request(); resume.notify() }
        try await entered.requireChange(since: 0)
        #expect(flock(owner.fileDescriptor, LOCK_EX | LOCK_NB) != 0)
        shutdown.request()
        resume.notify()
        try await run
        #expect(flock(owner.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(try await status("build").delivery == "accepted")
        try owner.close()
    }

    private final class BlockingExecutor: TaskExecutor {
        private let queue = DispatchQueue(label: "blocked-store")

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }

    @Test func aBlockedStoreDoesNotExtendAnEmptyActionWait() async throws {
        let blocked = Signal()
        let release = DispatchSemaphore(value: 0)
        func stall(_ store: isolated Store) -> Bool? {
            guard store.action.hasWaiters else { return nil }
            blocked.notify()
            return release.wait(timeout: .now() + 10) == .success
        }

        let activity = try await put("pick", Self.question)
        async let page = send("GET", "/v1/actions?after=0&wait=1")
        async let released = withTaskExecutorPreference(BlockingExecutor()) {
            while true {
                if let result = await stall(store) { return result }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        try await blocked.requireChange(since: 0)
        async let pressed = act(Action(id: UUID(), target: .activity(activity.id), input: .button("retry")))
        let response = try await page
        release.signal()
        let releasedByResponse = try await released
        #expect(releasedByResponse)
        let empty: Actions = try response.decoded()
        #expect(empty.actions.isEmpty)
        #expect(empty.cursor == 0)
        let result = await pressed
        #expect(result.status == 204)
        let next: Actions = try await send("GET", "/v1/actions?after=\(empty.cursor)").decoded()
        #expect(next.actions.map(\.button) == ["retry"])
    }

    @Test func slowStartHoldsTheNextRevisionThroughAcceptance() async throws {
        try await put("build", Self.start)
        let job = try #require(try await store.claim(now: now, limit: 1).first)
        let attempt = try await Delivery(store: store, push: push, shutdown: Shutdown()).send(job, now: now)
        try await put("build", ["data": ["step": "Test"]])
        try await store.finish(job, attempt, now: now + 2)
        try await deliver(at: now + 2)
        #expect(push.sent == ["createChannel", "start"])
        try await deliver(at: now + 3)
        #expect(push.sent.last == "update 10")
    }

    @Test func burstEndsWithOneImmediateCopyOfItsNewestRevision() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        for (index, step) in ["Test", "Sign", "Ship"].enumerated() {
            try await put("build", ["data": ["step": .string(step)]])
            try await deliver(at: now + index + 1)
        }
        try await deliver(at: now + Store.immediateUpdateInterval)
        #expect(push.sent.suffix(3) == ["update 10", "update 5", "update 5"])
        try await deliver(at: now + Store.immediateUpdateInterval + 1)
        try await deliver(at: now + 90)
        #expect(push.sent.suffix(4) == ["update 10", "update 5", "update 5", "update 10"])
        #expect(push.layouts.suffix(2).first == push.layouts.last)
    }

    @Test func aLateFirstObservationFencesAndRepairsAnEarlyUpdateWithoutRepeatingItsAlert() async throws {
        let started = try await put("build", Self.start)
        try await deliver(at: now)
        _ = try await report([.init(id: started.id, state: .pending)])
        try await put("build", ["alert": ["body": "Ready"], "staleAfter": .number(100), "relevance": .number(95)])
        try await deliver(at: now + 1)
        try await deliver(at: now + 31)
        #expect(push.sent == ["createChannel", "start", "update 10"])
        let device = try #require(try await store.device(secret: credentials.deviceSecret))
        let report = DeviceReport(pushToStartToken: nil, appVersion: "1.0", layoutVersion: Layout.version, bundleInstance: bundleInstance,
                                  activities: [.init(id: started.id, state: .active)],
                                  notifications: NotificationSettings(authorization: .notDetermined, alertStyle: .banner, registration: .pending))
        _ = try await store.sync(device, report: report, now: now + 32)
        #expect(try await store.claim(now: now + 32, limit: 1).isEmpty)
        let refresh = try #require(try await store.claim(now: now + 33, limit: 1).first)
        guard case let .activity(job) = refresh else { Issue.record("Expected an activity update"); return }
        let payload = try job.activity.payload(.update, now: now + 33, layoutVersion: job.layoutVersion)
        let aps = try JSONDecoder().decode(Payload.self, from: payload.json).aps
        #expect(aps.staleDate == now + 101)
        #expect(aps.timestamp == now + 33)
        #expect(aps.relevanceScore == 95)
        #expect(aps.alert == nil)
        let attempt = try await Delivery(store: store, push: push, shutdown: Shutdown()).send(refresh, now: now + 33)
        try await store.finish(refresh, attempt, now: now + 33)
        try await deliver(at: now + 65)
        #expect(push.sent == ["createChannel", "start", "update 10", "update 10"])
    }

    @Test(arguments: ["rotate", "expire", "stale", "replace"])
    func aRefreshCannotOutliveItsContent(_ change: String) async throws {
        try await put("build", Self.start.setting("staleAfter", to: .number(change == "stale" ? 5 : 28800)))
        try await deliver(at: now)
        for offset in 1...2 {
            try await put("build", ["data": ["step": .string(String(offset))]])
            try await deliver(at: now + offset)
        }
        if change == "rotate" {
            _ = try await send("DELETE", "/v1/activities/build?dismissAfter=0")
            try await put("build", Self.start)
        } else if change == "replace" {
            try await put("build", ["data": ["step": "Done"]])
        }
        try await deliver(at: now + (change == "expire" ? Store.activityLifetime : 31))
        let events: Events = try await send("GET", "/v1/events").decoded()
        let revisions = events.events.filter { $0.name == "push.update" }.compactMap { $0.detail["revision"] }
        #expect(revisions == (change == "replace" ? [.number(2), .number(3), .number(4)] : [.number(2), .number(3)]))
        if change == "rotate" { #expect(push.sent.count(where: { $0 == "start" }) == 2) }
    }

    @Test func aNewRevisionOvertakesAClaimedRefresh() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        for offset in 1...2 {
            try await put("build", ["data": ["step": .string(String(offset))]])
            try await deliver(at: now + offset)
        }
        let refresh = try #require(try await store.claim(now: now + 31, limit: 1).first)
        try await put("build", ["data": ["step": "Done"]])
        try await Delivery(store: store, push: push, shutdown: Shutdown()).deliver(refresh, now: now + 31)
        try await deliver(at: now + 32)
        #expect(push.sent == ["createChannel", "start", "update 10", "update 5", "update 10"])
        let updated = try Self.contentState(#require(push.layouts.last))
        #expect(updated.layout?.lockScreen.content == .text("Done"))
    }

    @Test func renewalAtTheDeadlineDoesNotWriteToTheOldChannel() async throws {
        let body = try Self.start.setting("endAfter", to: .number(28800))
        let first = try await put("build", body)
        try await deliver(at: now)
        let deadline = now + Store.activityLifetime - 60
        let successor: Identified = try await send("PUT", "/v1/activities/build", body: body, at: Double(deadline)).decoded()
        #expect(successor.id != first.id)
        try await deliver(at: deadline)
        let events: Events = try await send("GET", "/v1/events").decoded()
        #expect(events.events.filter { $0.name == "push.start" }.compactMap(\.activity) == [first.id, successor.id])
        #expect(events.events.first { $0.name == "push.end" }?.activity == first.id)
        #expect(push.activityAlerts == ["Live Activity started", "Live Activity started"])
    }

    @Test func startsCoalescesUpdatesAndEnds() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        try await put("build", ["data": ["step": "Test"]])
        try await put("build", ["data": ["step": "Sign"]])
        try await deliver(at: now + 1)
        let updated = try Self.contentState(#require(push.layouts.last))
        #expect(updated.layout?.lockScreen.content == .text("Sign"))
        let ended: Status = try await send("DELETE", "/v1/activities/build?dismissAfter=0").decoded()
        #expect(ended.state == "ending")
        try await deliver(at: now + 2)
        try await deliver(at: now + 302)
        #expect(push.sent == ["createChannel", "start", "update 10", "end 10 dismissed", "deleteChannel"])
        #expect(try await status("build") == Status(state: "ended", delivery: "accepted", error: nil))
    }

    @Test(arguments: ["update", "end"])
    func neverGivesUpOnAnUpdateOrEndAppleHasNotRefused(_ call: String) async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        if call == "update" {
            try await put("build", ["data": ["step": "Test"]])
        } else {
            #expect(try await send("DELETE", "/v1/activities/build").status == 200)
        }
        var time = now + 1
        let errors: [APNsError] = [.rejected(status: 429, reason: "TooManyRequests"), .rejected(status: 503, reason: "ServiceUnavailable"),
                                   .notSent("offline"), .unknown("timed out")]
        for error in errors + errors + errors {
            push.fail(call, error)
            try await deliver(at: time)
            #expect(["throttled", "pending"].contains(try await status("build").delivery))
            time += 301
        }
        try await deliver(at: time)
        #expect(try await status("build") == Status(state: call == "update" ? "live" : "ended", delivery: "accepted", error: nil))
    }

    @Test(arguments: [(60, 60), (28_800, 28_740)])
    func endsAndRemovesAnActivityAtItsDeadlineBeforeIOSEndsIt(endAfter: Int, deadline: Int) async throws {
        try await put("build", Self.start.setting("endAfter", to: .number(Double(endAfter))))
        try await deliver(at: now)
        try await put("build", ["data": ["step": "Sign"]])
        try await deliver(at: now + deadline - 2)
        #expect(try await status("build").state == "live")
        try await deliver(at: now + deadline + 2)
        #expect(push.sent == ["createChannel", "start", "update 10", "end 10 dismissed"])
        #expect(try await status("build") == Status(state: "ended", delivery: "accepted", error: nil))
    }

    @Test func neverRetriesAnUnknownStart() async throws {
        push.fail("start", .unknown("timed out"))
        try await put("build", Self.start)
        try await deliver(at: now)
        try await deliver(at: now + 60)
        #expect(push.sent == ["createChannel", "start"])
        #expect(try await status("build") == Status(state: "live", delivery: "unknown", error: "APNs outcome unknown: timed out"))
    }

    @Test func aThrottledUpdateCannotDelayDismissal() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        try await put("build", ["data": ["step": "Test"]])
        let update = try #require(try await store.claim(now: now + 1, limit: 1).first)
        push.fail("update", .rejected(status: 429, reason: "TooManyRequests"))
        let attempt = try await Delivery(store: store, push: push, shutdown: Shutdown()).send(update, now: now + 1)
        #expect(try await send("DELETE", "/v1/activities/build?dismissAfter=0", at: Double(now + 1)).status == 200)
        try await store.finish(update, attempt, now: now + 1)
        try await deliver(at: now + 2)
        #expect(push.sent.last == "end 10 dismissed")
    }

    @Test func retriesThrottledUpdatesWithTheirAlert() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        push.fail("update", .rejected(status: 429, reason: "TooManyRequests"))
        try await put("build", ["alert": ["body": "Tests failed"]])
        try await deliver(at: now + 1)
        #expect(try await status("build").delivery == "throttled")
        try await deliver(at: now + 2)
        try await deliver(at: now + 3)
        #expect(push.sent == ["createChannel", "start", "update 10", "update 10"])
        #expect(push.activityAlerts.suffix(2) == ["Tests failed", "Tests failed"])
        #expect(try await status("build") == Status(state: "live", delivery: "accepted", error: nil))
    }

    @Test func sendsAnActivitysUpdatesImmediatelyOnceInEachIntervalAndWithEveryAlert() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        let updates: [(JSONValue, Int)] = [
            (["data": ["step": "Test"]], 1), (["data": ["step": "Sign"]], 2), (["data": ["step": "Upload"]], 30),
            (["data": ["step": "Publish"]], 31), (["alert": ["body": "Published"]], 32), (["data": ["step": "Done"]], 61),
        ]
        for (update, time) in updates {
            try await put("build", update)
            try await deliver(at: now + time)
        }
        #expect(push.sent.suffix(6) == ["update 10", "update 5", "update 5", "update 10", "update 10", "update 5"])
    }

    @Test(arguments: [false, true])
    func anUpdateThatDidNotGoOutKeepsItsAlertAndUrgency(restarted: Bool) async throws {
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        func attempt(at time: Int) async throws {
            if restarted {
                #expect(try await store.claim(now: time, limit: 4).count == 1)
                try await store.recover(now: time)
            } else {
                push.fail("update", .rejected(status: 503, reason: "ServiceUnavailable"))
                try await deliver(at: time)
            }
        }
        try await put("stepper", ["alert": ["body": "Ready"]])
        try await attempt(at: now + 1)
        try await deliver(at: now + 3)
        #expect(push.activityAlerts.last == "Ready")
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(now + 4)).status == 200)
        #expect(try await send("PUT", "/v1/activities/stepper", body: ["data": ["count": .number(5)]], at: Double(now + 7)).status == 200)
        try await attempt(at: now + 7)
        try await deliver(at: now + 9)
        let events: Events = try await send("GET", "/v1/events").decoded()
        #expect(events.events.last { $0.name == "push.update" }?.detail["reason"] == .string("tap"))
        #expect(try await status("stepper").delivery == "accepted")
    }

    @Test(arguments: UInt64(0)..<12)
    func theLastStateAndAlertArriveWhateverInterruptsThem(seed: UInt64) async throws {
        var random = SeededGenerator(state: seed)
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        var time = now
        var sending: Job?
        var lastAlert: String?
        var arrived: [Activity] = []
        func accept(_ job: Job) async throws {
            try await store.finish(job, Attempt(outcome: .accepted, detail: [:]), now: time)
            guard case let .activity(update) = job else { return }
            arrived.append(update.activity)
        }
        for step in 1...60 {
            time += Int.random(in: 1...40, using: &random)
            switch Int.random(in: 0..<8, using: &random) {
            case 0:
                #expect(try await send("PUT", "/v1/activities/stepper", body: ["data": ["count": .number(Double(step * 10))]], at: Double(time)).status == 200)
            case 1:
                lastAlert = "Alert \(step)"
                #expect(try await send("PUT", "/v1/activities/stepper", body: ["alert": ["body": .string("Alert \(step)")]], at: Double(time)).status == 200)
            case 2:
                #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(time)).status == 200)
            default:
                guard let job = sending else {
                    sending = try await store.claim(now: time, limit: 1).first
                    continue
                }
                sending = nil
                switch Int.random(in: 0..<4, using: &random) {
                case 0: try await accept(job)
                case 1: try await store.finish(job, Attempt(outcome: .retry("throttled", throttled: true), detail: [:]), now: time)
                case 2: try await store.finish(job, Attempt(outcome: .unknown("timed out"), detail: [:]), now: time)
                default: try await store.recover(now: time)
                }
            }
        }
        if sending != nil { try await store.recover(now: time) }
        for _ in 0..<4 {
            time += 301
            for job in try await store.claim(now: time, limit: 4) { try await accept(job) }
        }
        let detail: Detail = try await send("GET", "/v1/activities/stepper").decoded()
        #expect(arrived.last?.revision == detail.revision)
        let alerts = arrived.compactMap { $0.alert?.body }
        #expect(alerts.last == lastAlert)
        #expect(Set(alerts).count == alerts.count)
    }

    @Test func aThrottledUpdateStaysImmediateUntilAppleAcceptsIt() async throws {
        try await put("build", Self.start)
        try await deliver(at: now)
        push.fail("update", .rejected(status: 429, reason: "TooManyRequests"))
        try await put("build", ["data": ["step": "Test"]])
        try await deliver(at: now + 1)
        try await deliver(at: now + 3)
        try await put("build", ["data": ["step": "Sign"]])
        try await deliver(at: now + 4)
        #expect(push.sent.suffix(3) == ["update 10", "update 10", "update 5"])
    }

    @Test func enforcesTheDeviceAndActivityLimits() async throws {
        #expect(await api.handle(Self.registration(.invite(try await store.invite(now: now)))).status == 201)
        let third = await api.handle(Self.registration(.invite(try await store.invite(now: now))))
        #expect(try third.decoded() as Failure == Failure(error: "registration_closed"))
        try await put("one", Self.start)
        try await put("two", Self.start)
        let extra = try await send("PUT", "/v1/activities/three", body: Self.start)
        #expect(try extra.decoded() as Failure == Failure(error: "too_many_activities"))
    }

    @Test func forgetsAPushTokenNeitherEnvironmentAccepts() async throws {
        push.acceptTokens(in: [])
        try await put("build", Self.start)
        try await deliver(at: now)
        try await deliver(at: now)
        #expect(try await status("build") == Status(state: "ended", delivery: "failed", error: "APNs 400 BadDeviceToken"))
        let retry = try await send("PUT", "/v1/activities/build", body: Self.start)
        #expect(retry.status == 409)
        #expect(try retry.decoded() as Failure == Failure(error: "device_not_ready"))
    }

    @Test func followsAPushTokenToTheEnvironmentThatAcceptsIt() async throws {
        let start = try Self.start.setting("alert", to: ["body": "Compiling"])
        push.acceptTokens(in: [.production])
        try await put("build", start)
        try await deliver(at: now)
        try await deliver(at: now)
        try await put("build", ["data": ["step": "Sign"]])
        try await deliver(at: now + 1)
        try await put("deploy", Self.start)
        try await deliver(at: now + 2)
        #expect(push.sent == ["createChannel", "start", "createChannel", "start", "update 10", "createChannel", "start"])
        #expect(push.activityAlerts == ["Compiling", "Compiling", "Live Activity started"])
        #expect(try await status("build") == Status(state: "live", delivery: "accepted", error: nil))
        let pushes = try await pushEvents()
        #expect(pushes == [["push.start", "development", "wrongEnvironment"], ["push.start", "production", "accepted"],
                           ["push.update", "production", "accepted"], ["push.start", "production", "accepted"]])
    }

    @Test func endingBeforeDeliverySendsNothing() async throws {
        try await put("build", Self.start)
        _ = try await send("DELETE", "/v1/activities/build")
        try await deliver(at: now)
        #expect(push.sent.isEmpty)
        #expect(try await status("build").state == "ended")
    }

    @Test func tellsThePhoneToEndActivitiesTheGatewayEnded() async throws {
        let started: Identified = try await put("build", Self.start)
        try await deliver(at: now)
        _ = try await send("DELETE", "/v1/activities/build")
        try await deliver(at: now + 1)
        let result = try await report([.init(id: started.id, state: .active)])
        #expect(result.end == [started.id])
    }

    @Test func thePhoneEndsTheActivityItShowsAndNotOneThatReusedItsName() async throws {
        let shown: Identified = try await put("build", Self.start)
        try await deliver(at: now)
        _ = try await send("DELETE", "/v1/activities/build")
        let successor: Identified = try await put("build", Self.start)
        try await deliver(at: now + 1)
        #expect(await endOnPhone(shown.id).status == 204)
        #expect(try await status("build").state == "live")
        #expect(await endOnPhone(successor.id).status == 204)
        #expect(try await status("build").state == "ending")
        #expect(await endOnPhone(UUID()).status == 404)
    }

    @Test func tellsThePhoneWhenItsActivitiesStartedLastChangedAndEnd() async throws {
        let build = try await put("build", Self.start)
        let timed = try await put("timer", Self.start.setting("endAfter", to: .number(60)))
        let later = now + 90
        #expect(try await send("PUT", "/v1/activities/build", body: ["data": ["step": "Sign"]], at: Double(later)).status == 200)
        let result = try await report([.init(id: build.id, state: .active), .init(id: timed.id, state: .active), .init(id: UUID(), state: .active)])
        let times = Dictionary(uniqueKeysWithValues: result.activities.map { ($0.id, $0) })
        #expect(times.count == 2)
        let started = Date(timeIntervalSince1970: Double(now))
        #expect(times[build.id] == ActivityTimes(id: build.id, startedAt: started, updatedAt: Date(timeIntervalSince1970: Double(later)),
                                                 endsAt: started.addingTimeInterval(8 * 3600)))
        #expect(times[timed.id] == ActivityTimes(id: timed.id, startedAt: started, updatedAt: started, endsAt: started.addingTimeInterval(60)))
    }

    @Test(arguments: [
        Rejection(method: "PUT", target: "/v1/activities/build", body: ["title": "Build", "colour": "red"], status: 400, error: "invalid_request"),
        Rejection(method: "PUT", target: "/v1/activities/Build", body: GatewayTests.start, status: 400, error: "invalid_name"),
        Rejection(method: "PUT", target: "/v1/activities/build", body: ["title": "Build", "layout": ["lockScreen": "a"]], status: 400, error: "invalid_layout"),
        Rejection(method: "PUT", target: "/v1/activities/build", body: ["title": "Build", "layout": GatewayTests.oversized], status: 413, error: "payload_too_large"),
        Rejection(method: "PUT", target: "/v1/activities/build", body: ["endAfter": .number(28801)], status: 400, error: "invalid_request"),
        Rejection(method: "DELETE", target: "/v1/activities/build", body: [:], status: 404, error: "not_found"),
    ])
    func rejectsInvalidRequests(_ rejection: Rejection) async throws {
        let response = try await send(rejection.method, rejection.target, body: rejection.body)
        #expect(response.status == rejection.status)
        #expect(try response.decoded() as Failure == Failure(error: rejection.error))
    }

    @Test func recordsWhatTheGatewayAndThePhoneSaw() async throws {
        let started: Identified = try await put("build", Self.start)
        try await deliver(at: now)
        let observed = Event(id: UUID(), at: Date(), name: "activity.observed", activity: started.id, detail: ["state": "active"])
        let upload = EventBatch(events: [observed, observed])
        let uploaded = await api.handle(HTTPRequest(method: "POST", target: "/v1/device/events",
                                                    headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: Self.json(upload)))
        #expect(uploaded.status == 204)
        _ = try await send("PUT", "/v1/activities/Build", body: Self.start)
        let events: Events = try await send("GET", "/v1/events").decoded()
        #expect(events.events.map(\.name) == ["device.registered", "device.sync", "activity.put", "push.start", "activity.observed", "request.failed"])
        let push = try #require(events.events.first { $0.name == "push.start" })
        #expect(push.source == "gateway")
        #expect(push.activity == started.id)
        #expect(push.detail["outcome"] == "accepted")
        #expect(push.detail["uniqueID"] != nil)
        let fingerprint = try #require(push.detail["fingerprint"])
        #expect(events.events.first { $0.name == "activity.put" }?.detail["fingerprint"] == fingerprint)
        #expect(events.events.first { $0.name == "activity.observed" }?.source == "app")
    }

    @Test func refusesFeaturesThePhoneCannotDraw() async throws {
        let orbit: JSONValue = ["title": "Orbit", "layout": Self.layout(["svg": "<svg viewBox='0 0 1 1'><rect width='1' height='1'/></svg>"])]
        try await reportVersion("0.2.2 (7)", layoutVersion: nil)
        #expect(try await refusal("orbit", orbit)
            == "lockScreen.svg uses svg, which needs Lykta 0.2.4 or later, and this phone runs Lykta 0.2.2 (7). Ask the user to update Lykta and open it once, or send the layout without it.")
        try await put("build", Self.start)
        #expect(try await refusal("build", ["data": ["step": .number(5)]])?.hasPrefix("lockScreen uses number, which needs Lykta 0.2.3 or later") == true)
        try await reportVersion("1.0 (1)", layoutVersion: nil)
        #expect(try await refusal("orbit", orbit)?.contains("this phone's Lykta version (1.0 (1)) is unknown") == true)
        try await reportVersion("0.1.0 (1)", layoutVersion: Version(0, 2, 4))
        try await put("orbit", orbit)
        try await reportVersion("0.1.0 (1)", layoutVersion: Version(0, 2, 3))
        #expect(try await refusal("orbit", orbit)?.contains("and this phone's Lykta app draws layouts up to 0.2.3.") == true)
    }

    @Test func showsWhetherThePhoneCouldReadTheCurrentContent() async throws {
        let started: Identified = try await put("build", Self.start)
        let events: Events = try await send("GET", "/v1/events").decoded()
        let fingerprint = try #require(events.events.first { $0.name == "activity.put" }?.detail["fingerprint"])
        func observe(_ fingerprint: JSONValue, readable: Bool) async {
            let event = Event(id: UUID(), at: Date(), name: "activity.content", activity: started.id,
                              detail: ["fingerprint": fingerprint, "layoutReadable": .bool(readable)])
            _ = await api.handle(HTTPRequest(method: "POST", target: "/v1/device/events", headers: ["authorization": "Bearer \(credentials.deviceSecret)"],
                                             body: Self.json(EventBatch(events: [event]))))
        }
        func readable() async throws -> Bool? {
            (try await send("GET", "/v1/activities/build").decoded() as Readability).layoutReadable
        }
        #expect(try await readable() == nil)
        await observe(fingerprint, readable: false)
        #expect(try await readable() == false)
        await observe(fingerprint, readable: true)
        #expect(try await readable() == true)
        await observe("another", readable: false)
        #expect(try await readable() == true)
        try await put("build", ["data": ["step": "Sign"]])
        #expect(try await readable() == nil)
    }

    @Test func reportsItsVersionWithoutAToken() async throws {
        let response = await api.handle(HTTPRequest(method: "GET", target: "/v1/version", headers: [:], body: []))
        #expect(try response.decoded() == ["version": "9.9.9"])
    }

    @Test static func everyFeatureTheSkillUsesHasAVersion() throws {
        let markdown = String(decoding: try #require(API.skillFiles["references/layout.md"]) + #require(API.skillFiles["references/controls.md"]), as: UTF8.self)
        let snippets = try markdown.components(separatedBy: "```json\n").dropFirst().map { block in
            try JSONDecoder().decode([String: JSONValue].self, from: Data(block.components(separatedBy: "\n```")[0].utf8))
        }
        #expect(!snippets.isEmpty)
        let examples = try Self.exampleFiles(in: Self.exampleDirectory).map {
            try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: Self.exampleDirectory.appending(path: $0)))
        }
        var features: Set<String> = []
        for fields in snippets + examples {
            let layout: JSONValue = if let layout = fields["layout"] {
                try layout.filled(with: fields["data"] ?? .object([:]), for: .activity)
            } else {
                Self.layout(try JSONValue.object(fields).filled(with: Self.snippetData, for: .activity))
            }
            features.formUnion(try Layout(json: layout.json).features)
        }
        let unversioned = features.filter { Layout.introduced[$0] == nil }
        #expect(unversioned.isEmpty, "Add each new feature to Layout.introduced with the minor version that ships it: \(unversioned.sorted())")
    }

    @Test func togglesChangeTheDataAndPushIt() async throws {
        let started: Identified = try await put("list", Self.checklist)
        try await deliver(at: now)
        let tick = Action(id: UUID(), target: .activity(started.id), input: .toggle("items.0.done", isOn: true))
        let applied = await act(tick)
        #expect(applied.status == 200)
        let update: ActionUpdate = try applied.decoded()
        #expect(update.timestamp > Double(now))
        #expect(update.from != update.contentState.fingerprint)
        #expect(await act(tick).status == 204)
        let detail: Detail = try await send("GET", "/v1/activities/list").decoded()
        #expect(detail.revision == 2)
        #expect(detail.data == ["items": .array([["name": "Milk", "done": .bool(true)]])])
        try await deliver(at: Int(update.timestamp) + 1)
        #expect(push.sent == ["createChannel", "start", "update 10"])
        let stale = await act(Action(id: UUID(), target: .activity(started.id), input: .toggle("items.1.done", isOn: true)))
        #expect(stale.status == 409)
    }

    @Test func buttonsChangeTheDataTheyShow() async throws {
        let started: Identified = try await put("film", Self.film)
        try await deliver(at: now)
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("play"))).status == 409)
        let pause = await act(Action(id: UUID(), target: .activity(started.id), input: .button("pause")))
        #expect(pause.status == 200)
        let answer: ActionUpdate = try pause.decoded()
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("pause"))).status == 409)
        var detail: Detail = try await send("GET", "/v1/activities/film").decoded()
        #expect(detail.revision == 2)
        #expect(try detail.data.number(at: "pausedAt") == Double(now))
        #expect(try detail.data.value(at: "playing") == .bool(false))
        try await deliver(at: Int(answer.timestamp) + 1)
        #expect(push.sent == ["createChannel", "start", "update 10"])
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("play"))).status == 200)
        detail = try await send("GET", "/v1/activities/film").decoded()
        #expect(detail.revision == 3)
        #expect(try detail.data.value(at: "pausedAt") == .null)
        let pressed: Actions = try await send("GET", "/v1/actions?after=0").decoded()
        #expect(pressed.actions.map(\.button) == ["pause", "play"])
    }

    @Test(arguments: [(Layout.version, true), (Version(0, 22, 0), false)])
    func everyDeliveryCarriesWhatTheNextPressWillShow(version: Version, early: Bool) async throws {
        try await reportVersion("\(version) (1)", layoutVersion: version)
        let started: Identified = try await put("dial", Self.dial)
        try await deliver(at: now)
        let tapped = Double(now) + 5.5
        let answer: ActionUpdate = try await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: tapped).decoded()
        let layout = try #require(answer.contentState.layout)
        let number = layout.lockScreen.children[0]
        #expect(number.content == .text("4"))
        #expect(number.pressed.mapValues(\.content) == (early ? ["up": .text("5"), "down": .text("3")] : [:]))
        #expect(layout.revision == (early ? 2 : nil))
        #expect(abs(answer.timestamp - tapped) < 0.01)
        try await deliver(at: Int(tapped) + Store.tapAnswerHold + 1)
        #expect(try await send("DELETE", "/v1/activities/dial", at: tapped + 9).status == 200)
        try await deliver(at: Int(tapped) + Store.tapAnswerHold + 12)
        let events: Events = try await send("GET", "/v1/events").decoded()
        let presses = events.events.filter { $0.name.hasPrefix("push.") && $0.detail["outcome"] == "accepted" }.map { [.string($0.name), $0.detail["presses"]] }
        #expect(presses == [["push.start", .number(early ? 2 : 0)], ["push.update", .number(early ? 2 : 0)], ["push.end", .number(0)]])
        let shown = try push.layouts.map { try #require(try Self.contentState($0).layout).lockScreen.pressedButtons }
        #expect(shown == [early ? ["up", "down"] : [], early ? ["up", "down"] : [], []])
    }

    private struct Warned: Decodable { let warnings: [String]? }

    @Test func pressResultsGiveWayToTheContentNearTheLimit() async throws {
        var body = Self.dial
        body = try body.replacing("data", with: ["level": .number(3), "text": ""])
        body = try body.replacing("layout.compactLeading", with: "{{text}}")
        let started: Identified = try await put("dial", body)
        try await deliver(at: now)
        var length = 3_600
        while try await send("PUT", "/v1/activities/dial", body: ["data": ["level": .number(3), "text": .string(Self.noise(length + 10))]]).status == 200 { length += 10 }
        #expect(length > 3_600)
        let warned: Warned = try await send("PUT", "/v1/activities/dial", body: try body.replacing("data.text", with: .string(Self.noise(length)))).decoded()
        #expect(warned.warnings?.count == 1 && warned.warnings?.first?.contains("too little room") == true, "\(warned.warnings ?? [])")
        let answer: ActionUpdate = try await act(Action(id: UUID(), target: .activity(started.id), input: .button("up"))).decoded()
        #expect(answer.contentState.layout?.lockScreen.pressedButtons == [])
        #expect(answer.contentState.layout?.revision == nil)
        #expect(push.sent == ["createChannel", "start"])
    }

    @Test func aPutWithALayoutNamesButtonsWhoseResultsWait() async throws {
        let early: Warned = try await send("PUT", "/v1/activities/dial", body: Self.dial).decoded()
        #expect(early.warnings == nil)
        let loose = try Self.dial.replacing("layout.lockScreen.hstack.0", with: "{{level}}")
        let warned: Warned = try await send("PUT", "/v1/activities/dial", body: loose).decoded()
        #expect(warned.warnings?.count == 1)
        #expect(warned.warnings?.first?.contains("down, up") == true)
        let updated: Warned = try await send("PUT", "/v1/activities/dial", body: ["data": ["level": .number(8)]]).decoded()
        #expect(updated.warnings == nil)
        try await reportVersion("0.22.0 (1)", layoutVersion: Version(0, 22, 0))
        let older: Warned = try await send("PUT", "/v1/activities/dial", body: loose).decoded()
        #expect(older.warnings == nil)
    }

    @Test func aPressTheLayoutCannotShowChangesNothing() async throws {
        let started: Identified = try await put("recipe", Self.recipe)
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("next"))).status == 200)
        let refused = await act(Action(id: UUID(), target: .activity(started.id), input: .button("next")))
        #expect(refused.status == 409)
        #expect(try refused.decoded() as Failure == Failure(error: "conflict"))
        let detail: Detail = try await send("GET", "/v1/activities/recipe").decoded()
        #expect(detail.revision == 2)
        #expect(try detail.data.value(at: "step") == .number(2))
        let pressed: Actions = try await send("GET", "/v1/actions?after=0").decoded()
        #expect(pressed.actions.count == 1)
    }

    @Test func buttonPressesReachTheAgentInOrder() async throws {
        let started: Identified = try await put("deploy", Self.question)
        let empty: Actions = try await send("GET", "/v1/actions").decoded()
        #expect(empty.actions.isEmpty)
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("retry"))).status == 204)
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("delete"))).status == 409)
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("stop"))).status == 204)
        let pressed: Actions = try await send("GET", "/v1/actions?after=\(empty.cursor)&wait=1").decoded()
        #expect(pressed.actions.map(\.button) == ["retry", "stop"])
        #expect(pressed.actions.map(\.activity) == ["deploy", "deploy"])
        let none: Actions = try await send("GET", "/v1/actions?after=\(pressed.cursor)").decoded()
        #expect(none.actions.isEmpty)
        #expect(none.cursor == pressed.cursor)
        try await store.housekeep(now: now + Store.actionRetention + 60)
        let expired: Actions = try await send("GET", "/v1/actions?after=0").decoded()
        #expect(expired.actions.isEmpty)
    }

    @Test(arguments: [(Version(0, 7, 1), false), (Layout.version, true)])
    func mutatingActivityTapsReturnWireMatchedActionUpdatesAndChainBursts(layoutVersion: Version, compact: Bool) async throws {
        try await reportVersion(layoutVersion.description, layoutVersion: layoutVersion)
        let body: JSONValue = [
            "title": "Stepper",
            "layout": Self.layout(["hstack": .array(["{{count}}", ["button": "up", "label": "+", "add": ["count": .number(1)]],
                                                     ["toggle": "done", "label": "Done"]])]),
            "data": ["count": .number(0), "done": .bool(false)],
            "staleAfter": .number(120),
            "relevance": .number(42),
        ]
        let started: Identified = try await put("stepper", body)
        let beforePush = await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")))
        #expect(beforePush.status == 200)
        let first: ActionUpdate = try beforePush.decoded()
        #expect(first.timestamp > Double(now))
        #expect(first.relevanceScore == 42)
        #expect(first.staleDate == now + 120)
        let wireText = String(decoding: beforePush.body, as: UTF8.self)
        #expect(wireText.contains("\"layout\":\"~1") == compact)
        let unchangedToggle = Action(id: UUID(), target: .activity(started.id), input: .toggle("done", isOn: false))
        #expect(await act(unchangedToggle).status == 204)
        let sentAt = now + 10
        try await deliver(at: sentAt)
        let burstOne = await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")))
        #expect(burstOne.status == 200)
        let u1: ActionUpdate = try burstOne.decoded()
        #expect(u1.from == first.contentState.fingerprint)
        #expect(u1.timestamp > Double(sentAt) && u1.timestamp < Double(sentAt + 1))
        let fallbackSentAt = sentAt + 1
        try await deliver(at: fallbackSentAt)
        let burstTwo = await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")))
        let burstThree = await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")))
        #expect(burstTwo.status == 200)
        #expect(burstThree.status == 200)
        let u2: ActionUpdate = try burstTwo.decoded()
        let u3: ActionUpdate = try burstThree.decoded()
        #expect(u2.from == u1.contentState.fingerprint)
        #expect(u3.from == u2.contentState.fingerprint)
        #expect(u2.timestamp > Double(fallbackSentAt))
        #expect(u3.timestamp > u2.timestamp && u3.timestamp < Double(fallbackSentAt + 1))
        try await deliver(at: fallbackSentAt + 1)
        let events: Events = try await send("GET", "/v1/events").decoded()
        let pushedFingerprint = events.events.last(where: { $0.name == "push.update" })?.detail["fingerprint"]
        #expect(pushedFingerprint == .string(u3.contentState.fingerprint))
    }

    @Test(arguments: [(0.125, false), (1_200.125, false), (0.125, true)])
    func tapStampsAdvanceBeyondArrivalPushAndEarlierAnswer(offset: Double, fresh: Bool) async throws {
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        if !fresh {
            try await put("stepper", ["data": ["count": .number(1)]])
            try await deliver(at: now + 1)
        }
        let lastPush = now + (fresh ? 0 : 1)
        let arrival = Double(lastPush) + offset
        let first: ActionUpdate = try await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")),
                                                at: arrival).decoded()
        let second: ActionUpdate = try await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")),
                                                 at: arrival).decoded()
        #expect(first.timestamp == arrival + 0.001)
        #expect(first.timestamp > Double(lastPush))
        #expect(second.timestamp == first.timestamp + 0.001)
    }

    @Test(arguments: [false, true])
    func updateAndEndWaitUntilAWholeSecondAfterTheAnswer(ending: Bool) async throws {
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        let second = now + 5
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(second) + 0.5).status == 200)
        if ending { #expect(try await send("DELETE", "/v1/activities/stepper", at: Double(second)).status == 200) }
        #expect(try await store.claim(now: second, limit: 4).isEmpty)
        try await deliver(at: second + 1)
        #expect(push.sent.last == (ending ? "end 10" : "update 10"))
    }

    @Test(arguments: [false, true], ["set", "add", "now", "toggle"])
    func agentCursorKeepsLaterTapPathsAndLetsAcknowledgedAgentValuesWin(widget: Bool, effect: String) async throws {
        let surface = widget ? "widgets" : "activities"
        let target = "/v1/\(surface)/cursor"
        let control: JSONValue = switch effect {
        case "set": ["button": "change", "label": "Set", "set": ["count": .number(7)]]
        case "add": ["button": "change", "label": "Add", "add": ["count": .number(2)]]
        case "now": ["button": "change", "label": "Now", "now": ["count": .number(3)]]
        default: ["toggle": "count", "label": "Toggle"]
        }
        let nodes: JSONValue = ["vstack": .array(["Count {{count}}", "{{other}}", control])]
        let original: JSONValue = effect == "toggle" ? .bool(false) : .number(1)
        let agentValue: JSONValue = effect == "toggle" ? .bool(false) : .number(99)
        let first = try await send("PUT", target, body: [
            "title": "Cursor", "layout": widget ? ["systemSmall": nodes] : Self.layout(nodes),
            "data": ["count": original, "other": "before"],
        ])
        let started: Identified = try first.decoded()
        for offset in [5, 6] {
            let input: Action.Input = effect == "toggle" ? .toggle("count", isOn: true) : .button("change")
            let reply = await act(Action(id: UUID(), target: widget ? .widget(started.id) : .activity(started.id), input: input),
                                  at: Double(now + offset))
            #expect(reply.status == 200 || reply.status == 204)
        }
        let tapped: JSONValue = switch effect {
        case "set": .number(7)
        case "add": .number(5)
        case "now": .number(Double(now + 9))
        default: .bool(true)
        }
        let old: Detail = try await send("PUT", target, body: ["cursor": .number(0), "data": ["count": agentValue, "other": "after"]]).decoded()
        #expect(old.data == ["count": tapped, "other": "after"])
        let current: Detail = try await send("PUT", target, body: ["cursor": .number(2), "data": ["count": agentValue, "other": "after"]]).decoded()
        #expect(current.data == ["count": agentValue, "other": "after"])
    }

    @Test func aFullyKeptWritingDoesNotAdvanceRevisionOrClaimAPush() async throws {
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        let tapped = await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(now + 3))
        #expect(tapped.status == 200)
        try await deliver(at: now + 4)
        let stale: Detail = try await send("PUT", "/v1/activities/stepper", body: ["cursor": .number(0), "data": ["count": .number(0)]]).decoded()
        #expect(stale.revision == 2)
        #expect(stale.data == ["count": .number(1)])
        #expect(try await store.claim(now: now + 5, limit: 4).isEmpty)
        let higher: Detail = try await send("PUT", "/v1/activities/stepper", body: ["cursor": .number(10_000), "data": ["count": .number(0)]]).decoded()
        #expect(higher.revision == 3)
        #expect(higher.data == ["count": .number(0)])
    }

    @Test func aPreMigrationActionKeepsNoPaths() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).sqlite").path()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let prior = try Store(path: path)
        try await prior.registerDevice(environment: .development, appVersion: "1.0 (1)", admission: .invited(try await prior.invite(now: now)),
                                       credentials: credentials, maximumDevices: 1, now: now)
        let registered = try #require(try await prior.device(secret: credentials.deviceSecret))
        let report = DeviceReport(pushToStartToken: nil, appVersion: Layout.version.description, layoutVersion: Layout.version,
                                  bundleInstance: bundleInstance, activities: [],
                                  notifications: NotificationSettings(authorization: .notDetermined, alertStyle: .banner, registration: .pending))
        _ = try await prior.sync(registered, report: report, now: now)
        let device = try #require(try await prior.device(secret: credentials.deviceSecret))
        let name = try #require(Name(rawValue: "legacy"))
        let request = try JSONDecoder().decode(WidgetRequest.self, from: Data(Self.widgetCounter.json))
        let started = try await prior.putWidget(device, name: name, request: request, now: now)
        _ = try await prior.act(device, Action(id: UUID(), target: .widget(started.id), input: .button("up")), arrival: Double(now + 1))
        try Database(path: path).execute("ALTER TABLE actions DROP COLUMN paths")
        let migrated = try Store(path: path)
        let update = try JSONDecoder().decode(WidgetRequest.self, from: Data(#"{"cursor":0,"data":{"count":9}}"#.utf8))
        _ = try await migrated.putWidget(device, name: name, request: update, now: now + 2)
        #expect(try await migrated.widgetDetail(device, name: name, now: now + 2).data == ["count": .number(9)])
    }

    @Test func aTapDoesNotHoldAnAlertWaitingToGoOut() async throws {
        try await reportVersion("0.22.0 (1)", layoutVersion: Layout.version)
        let started = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        try await put("stepper", ["alert": ["body": "Ready"]])
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(now) + 0.5).status == 200)
        try await deliver(at: now + 1)
        let events: Events = try await send("GET", "/v1/events").decoded()
        #expect(events.events.last { $0.name == "push.update" }?.detail["alert"] == .bool(true))
    }

    @Test func aTapsOwnPushWaitsUntilTheTapsPause() async throws {
        try await reportVersion("0.22.0 (1)", layoutVersion: Layout.version)
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        let first = now + 5
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(first) + 0.5).status == 200)
        #expect(try await store.claim(now: first + Store.tapAnswerHold - 1, limit: 4).isEmpty)
        let second = first + Store.tapAnswerHold - 1
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(second) + 0.5).status == 200)
        #expect(try await store.claim(now: second + Store.tapAnswerHold - 1, limit: 4).isEmpty)
        try await deliver(at: second + Store.tapAnswerHold)
        #expect(push.sent == ["createChannel", "start", "update 10"])
        let detail: Detail = try await send("GET", "/v1/activities/stepper").decoded()
        #expect(detail.data == ["count": .number(2)])
    }

    @Test(arguments: [false, true])
    func contentThePhoneLacksAndEndsAreNotHeld(ending: Bool) async throws {
        try await reportVersion("0.22.0 (1)", layoutVersion: Layout.version)
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        let tapped = now + 5
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(tapped) + 0.5).status == 200)
        #expect(try await send("PUT", "/v1/activities/stepper", body: ["data": ["count": .number(1)], "endAfter": .number(600)],
                               at: Double(tapped) + 0.6).status == 200)
        #expect(try await store.claim(now: tapped + 1, limit: 4).isEmpty)
        if ending {
            #expect(try await send("DELETE", "/v1/activities/stepper", at: Double(tapped) + 0.7).status == 200)
        } else {
            #expect(try await send("PUT", "/v1/activities/stepper", body: ["data": ["count": .number(9)]], at: Double(tapped) + 0.7).status == 200)
        }
        try await deliver(at: tapped + 1)
        #expect(push.sent.last == (ending ? "end 10" : "update 10"))
    }

    @Test(arguments: ["0.21.0 (7)", "custom"])
    func aPhoneThatMayDropAnAnswerGetsItsPushInTheNextSecond(appVersion: String) async throws {
        try await reportVersion(appVersion, layoutVersion: Layout.version)
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        let tapped = now + 5
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(tapped) + 0.5).status == 200)
        try await deliver(at: tapped + 1)
        #expect(push.sent == ["createChannel", "start", "update 10"])
    }

    @Test func agentAnswersUseTheTapPriorityWindowAndThreeSecondPacing() async throws {
        let started: Identified = try await put("stepper", Self.buttonCounter)
        try await deliver(at: now)
        #expect(try await send("PUT", "/v1/activities/stepper", body: ["data": ["count": .number(1)]], at: Double(now + 1)).status == 200)
        try await deliver(at: now + 1)
        #expect(await act(Action(id: UUID(), target: .activity(started.id), input: .button("up")), at: Double(now + 2)).status == 200)
        try await deliver(at: now + 3)
        for (offset, count) in [(7, 5), (8, 6), (13, 9)] {
            #expect(try await send("PUT", "/v1/activities/stepper", body: ["data": ["count": .number(Double(count))]],
                                   at: Double(now + offset)).status == 200)
            try await deliver(at: now + offset)
        }
        #expect(push.sent.suffix(5) == ["update 10", "update 5", "update 10", "update 5", "update 5"])
        let events: Events = try await send("GET", "/v1/events").decoded()
        #expect(events.events.filter { $0.name == "push.update" }.compactMap { $0.detail["reason"] }
            == ["interval", "paced", "tap", "paced", "paced"])
    }

    private static let counter: JSONValue = [
        "hstack": .array(["Count {{count}}", ["button": "up", "label": "+", "add": ["count": .number(1)]]]),
    ]
    private static let buttonCounter: JSONValue = ["title": "Counter", "layout": layout(counter), "data": ["count": .number(0)]]
    private static let widgetCounter: JSONValue = ["title": "Counter", "layout": ["systemSmall": counter], "data": ["count": .number(0)]]

    @Test(.timeLimit(.minutes(1))) static func aSignalWakesItsWaitersBeforeTheirTimeout() async throws {
        let signal = Signal()
        let hour = Duration.seconds(3_600)
        let first = signal.generation
        signal.notify()
        try await signal.wait(since: first, timeout: hour)

        let second = signal.generation
        let waiter = Task.immediate { try await signal.wait(since: second, timeout: hour) }
        signal.notify()
        try await waiter.value

        let third = signal.generation
        let cancelled = Task.immediate { try await signal.wait(since: third, timeout: hour) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func ifRevisionRefusesToOverwriteANewerState() async throws {
        try await put("build", Self.start)
        try await put("build", ["data": ["step": "Test"], "ifRevision": .number(1)])
        let stale = try await send("PUT", "/v1/activities/build", body: ["data": ["step": "Sign"], "ifRevision": .number(1)])
        #expect(stale.status == 409)
        #expect(try stale.decoded() as Failure == Failure(error: "conflict"))
    }

    @Test func aWaitingPutAnswersWithApplesOutcomeForItsRevision() async throws {
        let beforeStart = store.changes.generation
        async let started = send("PUT", "/v1/activities/build?wait=5", body: Self.start)
        try await store.changes.requireChange(since: beforeStart)
        try await deliver(at: now)
        #expect(try await started.decoded() as Status == Status(state: "live", delivery: "accepted", error: nil))
        let updated: Status = try await send("PUT", "/v1/activities/build", body: ["data": ["step": "Test"]]).decoded()
        #expect(updated == Status(state: "live", delivery: "pending", error: nil))
        push.fail("update", .rejected(status: 429, reason: "TooManyRequests"))
        let beforeUpdate = store.changes.generation
        async let throttled = send("PUT", "/v1/activities/build?wait=5", body: ["data": ["step": "Sign"]])
        try await store.changes.requireChange(since: beforeUpdate)
        let pending: Detail = try await send("GET", "/v1/activities/build").decoded()
        try #require(pending.revision == 3)
        try await deliver(at: now + 1)
        let answer: Status = try await throttled.decoded()
        #expect(answer.delivery == "throttled")
        #expect(answer.error == "APNs 429 TooManyRequests")
        #expect(push.sent == ["createChannel", "start", "update 10"])
    }

    @Test func aWaitingPutAnswersForItsOwnActivityAfterAnotherTakesItsName() async throws {
        struct Titled: Decodable { let title: String }
        let device = try #require(try await store.device(agentToken: credentials.agentToken))
        let name = try #require(Name(rawValue: "build"))
        let body = try Self.start.replacing("title", with: "Deploy")
        let request = try JSONDecoder().decode(ActivityRequest.self, from: Data(body.json))
        func replace(on store: isolated Store) throws {
            _ = try store.end(device, name: name, dismissAfter: nil, now: now)
            _ = try store.put(device, name: name, request: request, maximumLiveActivities: 2, now: now)
        }
        let seen = store.changes.generation
        async let first = send("PUT", "/v1/activities/build?wait=5", body: Self.start)
        try await store.changes.requireChange(since: seen)
        try await replace(on: store)
        #expect((try await first.decoded() as Titled).title == "Build")
    }

    @Test func aWaitOutOfRangeChangesNothing() async throws {
        let response = try await send("PUT", "/v1/activities/build?wait=26", body: Self.start)
        #expect(try response.decoded() as Refusal == Refusal(error: "invalid_request", message: "wait must be 0 to 25 seconds."))
        #expect(try await send("GET", "/v1/activities/build").status == 404)
    }

    @Test func nowSetsDataToTheTimeTheGatewayReceivesThePut() async throws {
        let start = try Self.start.setting("now", to: ["started": .number(0), "timer.ends": .number(1500)])
        let started: Detail = try await send("PUT", "/v1/activities/build", body: start).decoded()
        #expect(try started.data.number(at: "started") == Double(now))
        #expect(try started.data.number(at: "timer.ends") == Double(now + 1500))
        #expect(try started.data.value(at: "step") == "Compile")
        let restarted: Detail = try await send("PUT", "/v1/activities/build", body: ["now": ["timer.ends": .number(60)]], at: Double(now + 10)).decoded()
        #expect(restarted.revision == 2)
        #expect(try restarted.data.number(at: "started") == Double(now))
        #expect(try restarted.data.number(at: "timer.ends") == Double(now + 70))
        #expect(try restarted.data.value(at: "step") == "Compile")
    }

    @Test(arguments: [
        (["a..b": .number(0)], #"now: "a..b" is not a data path such as "timer.ends"."#),
        (["timer": .number(0), "timer.ends": .number(0)], #"now: "timer" contains "timer.ends"; set each value once."#),
        (["step.ends": .number(0)], #"now: data "step" is not an object or a list, so it cannot hold "step.ends""#),
    ] as [(JSONValue, String)])
    func nowRefusesPathsItCannotSet(_ paths: JSONValue, message: String) async throws {
        let response = try await send("PUT", "/v1/activities/build", body: Self.start.setting("now", to: paths))
        #expect(try response.decoded() as Refusal == Refusal(error: "invalid_request", message: message))
        #expect(try await send("GET", "/v1/activities/build").status == 404)
    }

    @Test func servesEveryFileOfTheSkill() async throws {
        let skill = Self.exampleDirectory.deletingLastPathComponent()
        let files = try FileManager.default.subpathsOfDirectory(atPath: skill.path(percentEncoded: false)).filter { path in
            var directory: ObjCBool = false
            return !path.split(separator: "/").contains { $0.hasPrefix(".") }
                && FileManager.default.fileExists(atPath: skill.appending(path: path).path(percentEncoded: false), isDirectory: &directory) && !directory.boolValue
        }
        #expect(files.contains("scripts/lykta") && files.contains("scripts/lykta.ps1"))
        for file in files {
            let served = await api.handle(HTTPRequest(method: "GET", target: "/skill/\(file)", headers: [:], body: []))
            #expect(served.status == 200, "\(file)")
            #expect(Data(served.body) == (try Data(contentsOf: skill.appending(path: file))), "\(file)")
        }
    }

    @Test static func theSkillsDocsCommandsReadEveryExampleInOutputsHarnessesShowWhole() throws {
        let skill = Self.exampleDirectory.deletingLastPathComponent()
        let commands = String(decoding: try #require(API.skillFiles["SKILL.md"]), as: UTF8.self).split(separator: "\n")
            .filter { $0.hasPrefix("lykta docs ") }.map { $0.split(separator: " ").dropFirst(2).map(String.init) }
        for files in commands {
            let printed = try files.reduce(0) { $0 + $1.utf8.count + 9 + (try Data(contentsOf: skill.appending(path: $1)).count) }
            #expect(printed < 28_000, "\(files)")
        }
        #expect(Set(commands.joined()) == Set(["references/layout.md", "references/controls.md"] + (try Self.exampleFiles(in: Self.exampleDirectory)).map { "examples/\($0)" }))
    }

    @Test func everyAnswerCarriesTheSameSkillDigest() async throws {
        let answers = [
            await api.handle(HTTPRequest(method: "GET", target: "/skill/SKILL.md", headers: [:], body: [])),
            try await send("GET", "/v1/activities"),
            await api.handle(HTTPRequest(method: "GET", target: "/v1/activities", headers: [:], body: [])),
        ]
        #expect(answers.map(\.status) == [200, 200, 401])
        let digests = Set(answers.map { $0.headers["lykta-skill"] })
        #expect(digests.count == 1 && digests.first??.count == 64)
    }

    @Test func requiresTheAgentToken() async throws {
        let response = await api.handle(HTTPRequest(method: "GET", target: "/v1/activities",
                                                    headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: []))
        #expect(response.status == 401)
    }

    @Test(arguments: [GatewayTests.exampleDirectory, GatewayTests.appStoreCards])
    func everyBundledActivityCanBeStarted(folder: URL) async throws {
        for file in try Self.exampleFiles(in: folder) {
            let body = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appending(path: file)))
            try await put("example", body)
            #expect(try await send("DELETE", "/v1/activities/example").status == 200)
        }
    }

    static let exampleDirectory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/LyktaGateway/Skill/examples")
    static let appStoreCards = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../iOS/AppStore/cards")

    private static func exampleFiles(in folder: URL) throws -> [String] {
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasSuffix(".json") }
        try #require(!files.isEmpty)
        return files
    }

    static let snippetData: JSONValue = [
        "steps": .array([["name": "Build"], ["name": "Test"]]), "items": .array([["name": "Milk", "done": .bool(false)]]), "step": "Mix", "index": .number(1),
        "progress": .number(0.6), "paused": .bool(true), "muted": .bool(false), "audible": .bool(true), "pausedAt": .number(1_793_000_000), "start": .number(1_792_999_000), "end": .number(1_793_002_000),
    ]

    static func layout(_ lockScreen: JSONValue) -> JSONValue {
        ["lockScreen": lockScreen, "compactLeading": "a", "compactTrailing": "b", "minimal": "c"]
    }

    static let start: JSONValue = [
        "title": "Build",
        "layout": layout("{{step}}"),
        "data": ["step": "Compile"],
    ]

    static let checklist: JSONValue = [
        "title": "Shopping",
        "layout": layout(["vstack": .array([["each": "items", "as": "item", "do": ["toggle": "item.done", "label": "{{item.name}}"]]])]),
        "data": ["items": .array([["name": "Milk", "done": .bool(false)]])],
    ]

    static let question: JSONValue = [
        "title": "Deploy failed",
        "layout": layout(["hstack": .array([["button": "retry", "label": "Retry"], ["button": "stop", "label": "Stop"]])]),
    ]

    static let film: JSONValue = [
        "title": "Film",
        "layout": layout(["if": "{{playing}}",
                          "then": ["button": "pause", "label": "Pause", "now": ["pausedAt": .number(0)], "set": ["playing": .bool(false)]],
                          "else": ["button": "play", "label": "Play", "set": ["pausedAt": .null, "playing": .bool(true)],
                                   "add": ["start": ["since": "pausedAt"]]]]),
        "data": ["playing": .bool(true), "pausedAt": .null, "start": .number(1_793_000_000)],
    ]

    static let dial: JSONValue = [
        "title": "Volume",
        "layout": ["lockScreen": ["hstack": .array([
            ["text": "{{level}}", "modifiers": .array([["lineLimit": .number(1)], ["frame": ["width": .number(40)]]])],
            ["button": "up", "label": "+", "add": ["level": .number(1)]], ["button": "down", "label": "-", "add": ["level": .number(-1)]],
        ])], "compactLeading": "a", "compactTrailing": "b", "minimal": "c", "background": "#101418"],
        "data": ["level": .number(3)],
    ]

    static func contentState(_ layout: String) throws -> LyktaActivity.ContentState {
        try JSONDecoder().decode(LyktaActivity.ContentState.self, from: Data(JSONValue.object(["title": "", "layout": .string(layout)]).json))
    }

    static let recipe: JSONValue = [
        "title": "Recipe",
        "layout": layout(["vstack": .array(["{{steps[step]}}", ["button": "next", "label": "Next", "add": ["step": .number(1)]]])]),
        "data": ["step": .number(1), "steps": ["1": "Chop", "2": "Fry"]],
    ]

    static func noise(_ length: Int) -> String {
        var seed: UInt64 = 42
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<length).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return alphabet[Int(seed >> 33) % alphabet.count]
        })
    }

    static let oversized = layout(.string(noise(7_000)))

    @discardableResult
    private func put(_ name: String, _ body: JSONValue) async throws -> Identified {
        let response = try await send("PUT", "/v1/activities/\(name)", body: body)
        #expect(response.status == 200, "\(String(decoding: response.body, as: UTF8.self))")
        return try response.decoded()
    }

    private func status(_ name: String) async throws -> Status {
        try await send("GET", "/v1/activities/\(name)").decoded()
    }

    private func pushEvents() async throws -> [[JSONValue?]] {
        let events: Events = try await send("GET", "/v1/events").decoded()
        return events.events.filter { $0.name.hasPrefix("push.") }.map { [.string($0.name), $0.detail["environment"], $0.detail["outcome"]] }
    }

    private func reportVersion(_ appVersion: String, layoutVersion: Version?) async throws {
        var report: [String: JSONValue] = ["pushToStartToken": "abcdef", "appVersion": .string(appVersion),
                                           "bundleInstance": .string(bundleInstance.uuidString), "activities": .array([])]
        report["layoutVersion"] = layoutVersion.map { .string($0.description) }
        let response = await api.handle(HTTPRequest(method: "PUT", target: "/v1/device", headers: ["authorization": "Bearer \(credentials.deviceSecret)"],
                                                    body: JSONValue.object(report).json))
        #expect(response.status == 200)
    }

    private func refusal(_ name: String, _ body: JSONValue) async throws -> String? {
        let response = try await send("PUT", "/v1/activities/\(name)", body: body)
        let failure: Refusal = try response.decoded()
        #expect(response.status == 409 && failure.error == "app_update_required", "\(failure.message)")
        return failure.message
    }

    private func report(_ activities: [DeviceReport.Observed]) async throws -> SyncResult {
        let report = DeviceReport(pushToStartToken: PushToken(hex: "abcdef"), appVersion: "1.0 (1)", layoutVersion: Layout.version, bundleInstance: bundleInstance,
                                  activities: activities, notifications: NotificationSettings(authorization: .notDetermined, alertStyle: .banner, registration: .pending))
        return try await api.handle(HTTPRequest(method: "PUT", target: "/v1/device",
                                                headers: ["authorization": "Bearer \(credentials.deviceSecret)"],
                                                body: Self.json(report))).decoded()
    }

    private func send(_ method: String, _ target: String, body: JSONValue? = nil, at arrival: Double? = nil) async throws -> HTTPResponse {
        await api.handle(HTTPRequest(method: method, target: target, headers: ["authorization": "Bearer \(credentials.agentToken)"],
                                     body: body?.json ?? []), arrival: arrival ?? Double(now))
    }

    private func endOnPhone(_ id: UUID) async -> HTTPResponse {
        await api.handle(HTTPRequest(method: "DELETE", target: "/v1/device/activities/\(id)",
                                     headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: []))
    }

    private func act(_ action: Action, at arrival: Double? = nil) async -> HTTPResponse {
        await api.handle(HTTPRequest(method: "POST", target: "/v1/device/actions",
                                     headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: Self.json(action)), arrival: arrival ?? Double(now))
    }

    private func deliver(at time: Int) async throws {
        try await deliverClaimed(store, push, at: time)
    }

    private func challenge() async throws -> Data {
        let response = await api.handle(HTTPRequest(method: "GET", target: "/v1/devices/challenge", headers: [:], body: []))
        return (try response.decoded() as Challenge).challenge
    }

    private static func registration(_ proof: Registration.Proof) -> HTTPRequest {
        HTTPRequest(method: "POST", target: "/v1/devices", headers: [:],
                    body: json(Registration(environment: .development, appVersion: "1.0 (1)", proof: proof)))
    }

    private static func json(_ value: some Encodable) -> [UInt8] {
        Array(try! JSONEncoder().encode(value))
    }
}
