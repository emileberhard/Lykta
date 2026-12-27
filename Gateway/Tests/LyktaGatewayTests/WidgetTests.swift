import Foundation
import LyktaCore
import Synchronization
import Testing
@testable import LyktaGateway

struct WidgetTests {
    let store: Store
    let push = FakePush()
    let api: API
    let credentials: Credentials
    let token: String
    let now = Int(Date().timeIntervalSince1970)
    private let reports = Reports()

    init() async throws {
        store = try Store(path: ":memory:")
        api = API(store: store, maximumDevices: 2, maximumLiveActivities: 2, environments: [.development],
                  enrolment: Enrolment(appID: AppAttestTests.appID), version: Version(0, 12, 0), shutdown: Shutdown(), renders: RenderQueue(workerTokenHash: nil))
        let registration = Registration(environment: .development, appVersion: Layout.version.description, proof: .invite(try await store.invite(now: now)))
        credentials = try await api.handle(HTTPRequest(method: "POST", target: "/v1/devices", headers: [:], body: Array(try JSONEncoder().encode(registration)))).decoded()
        let response = await api.handle(HTTPRequest(method: "POST", target: "/v1/device/widgets/credential", headers: ["authorization": "Bearer \(credentials.deviceSecret)"], body: []))
        token = (try response.decoded() as WidgetCredential).widgetToken
    }

    private static let request: JSONValue = ["title": "Steps", "layout": ["systemSmall": ["text": "{{steps}}"]], "data": ["steps": "10"], "staleAfter": .number(60)]

    private struct Status: Decodable {
        struct Fetch: Decodable { let revision: Int; let at: String }
        let id: UUID
        let revision: Int
        let delivery: String
        let nextPush: String?
        let error: String?
        let placed: [WidgetLayout.Family]
        let fetched: Fetch?
        let layout: JSONValue?
        let data: JSONValue?
    }

    @Test func widgetListReflectsEachPlaceAndKeepsFetchReceipts() async throws {
        let first: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        let second: Status = try await send("PUT", "/v1/widgets/other", Self.request).decoded()
        try await report([first.id, second.id])
        #expect(await fetch(first.id).status == 200)
        try await report([first.id, first.id])
        let list: [String: [Status]] = try await send("GET", "/v1/widgets").decoded()
        let widgets = try #require(list["widgets"])
        #expect(widgets.count == 2)
        let placed = try #require(widgets.first { $0.id == first.id })
        #expect(placed.placed == [.systemSmall])
        #expect(placed.fetched?.revision == 1)
        #expect(placed.delivery == "fetched")
        #expect(widgets.first { $0.id == second.id }?.delivery == "notPlaced")
    }

    @Test func createsUpdatesDeletesAndRecreationGetsANewIdentity() async throws {
        let created = await send("PUT", "/v1/widgets/steps", Self.request)
        #expect(created.status == 201)
        let first: Status = try created.decoded()
        #expect(first.revision == 1)
        let repeated: Status = try await send("PUT", "/v1/widgets/steps", ["data": ["steps": "10"]]).decoded()
        #expect(repeated.revision == 1)
        let updated: Status = try await send("PUT", "/v1/widgets/steps", ["data": ["steps": "20"], "ifRevision": .number(1)]).decoded()
        #expect(updated.revision == 2)
        #expect(updated.id == first.id)
        let detail: Status = try await send("GET", "/v1/widgets/steps").decoded()
        #expect(detail.data == ["steps": "20"])
        #expect(detail.layout == ["systemSmall": ["text": "{{steps}}"]])
        #expect(await send("DELETE", "/v1/widgets/steps").status == 204)
        #expect(await send("GET", "/v1/widgets/steps").status == 404)
        #expect(await fetch(first.id).status == 410)
        let replacement: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        #expect(replacement.id != first.id)
    }

    @Test func derivesEveryDeliveryStateFromPlacesPushesAndFetchReceipts() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        #expect(created.delivery == "failed")
        #expect(created.error?.contains("widget push token") == true)
        try await report([])
        #expect(try await status().delivery == "notPlaced")
        try await report([created.id])
        #expect(try await status().delivery == "pending")
        try await deliver(now)
        #expect(try await status().delivery == "accepted")
        #expect(await fetch(created.id).status == 200)
        let fetched = try await status()
        #expect(fetched.delivery == "fetched")
        #expect(fetched.fetched?.revision == 1)
        #expect(fetched.placed == [.systemSmall])
        try await report([created.id])
        #expect(try await status().delivery == "fetched")
        _ = await send("PUT", "/v1/widgets/steps", ["data": ["steps": "30"]])
        push.fail("widgets", .rejected(status: 403, reason: "Forbidden"))
        try await deliver(now + Store.widgetPushInterval)
        #expect(try await status().delivery == "failed")
        #expect(try await status().error == "APNs 403 Forbidden")
    }

    @Test func coalescesRevisionsAndWaitsTwentyMinutesBeforeTheNextPush() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        _ = await send("PUT", "/v1/widgets/steps", ["data": ["steps": "20"]])
        _ = await send("PUT", "/v1/widgets/steps", ["data": ["steps": "30"]])
        try await deliver(now)
        #expect(push.sent == ["widgets"])
        _ = await send("PUT", "/v1/widgets/steps", ["data": ["steps": "40"]])
        try await deliver(now + Store.widgetPushInterval - 1)
        #expect(push.sent == ["widgets"])
        #expect(try await status().delivery == "pending")
        #expect(try await status().nextPush != nil)
        try await deliver(now + Store.widgetPushInterval)
        #expect(push.sent == ["widgets", "widgets"])
        let snapshot: WidgetSnapshot = try await fetch(created.id).decoded()
        #expect(snapshot.revision == 4)
        #expect(snapshot.content == .layout(["systemSmall": ["text": "40"]]))
    }

    @Test func fetchReturnsFullContentUnchangedOrRequiresAndRecordsOnlyDrawnRevisions() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        let full: WidgetSnapshot = try await fetch(created.id).decoded()
        #expect(full.title == "Steps")
        #expect(full.content == .layout(["systemSmall": ["text": "10"]]))
        #expect(full.id == created.id)
        #expect(full.revision == 1)
        #expect(full.staleAt == Date(timeIntervalSince1970: Double(now + 60)))
        #expect(await fetch(created.id, have: 1).status == 204)
        _ = await send("PUT", "/v1/widgets/steps", ["data": ["steps": "20"]])
        let old = await fetch(created.id, have: 1, layout: "0.11.0")
        #expect(old.status == 200)
        let required: WidgetSnapshot = try old.decoded()
        #expect(required.id == created.id)
        #expect(required.revision == 2)
        #expect(required.staleAt == full.staleAt)
        #expect(required.content == .requires(Version(0, 12, 0)))
        let unreadable = try await status()
        #expect(unreadable.fetched?.revision == 1)
        #expect(unreadable.delivery == "failed")
        #expect(unreadable.error?.hasPrefix("This widget needs Lykta 0.12.0 or later, and this phone's Lykta app draws layouts up to 0.11.0.") == true)
        let medium = await send("GET", "/v1/device/widgets/\(created.id)?family=systemMedium&layout=\(Layout.version)", token: token)
        #expect(medium.status == 200)
        #expect(try await status().fetched?.revision == 1)
        #expect(await send("GET", "/v1/device/widgets/\(created.id)?family=unknown&layout=0.12.0", token: token).status == 400)
        #expect(await send("GET", "/v1/device/widgets/\(created.id)?family=systemSmall", token: token).status == 400)
    }

    @Test func wholeDaysStayOffOlderWidgetsAndFetchAfterUpgrade() async throws {
        let layout: JSONValue = ["systemSmall": ["date": .number(1_793_000_000), "style": "days"]]
        let created: Status = try await send("PUT", "/v1/widgets/steps", ["title": "Countdown", "layout": layout]).decoded()
        let old: WidgetSnapshot = try await fetch(created.id, layout: "0.23.0").decoded()
        #expect(old.content == .requires(Version(0, 25, 0)))
        #expect(try await status().fetched == nil)
        let current: WidgetSnapshot = try await fetch(created.id).decoded()
        #expect(current.content == .layout(layout))
        #expect(try await status().fetched?.revision == created.revision)
    }

    @Test func anUncertainPushCountsAgainstTheInterval() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        push.fail("widgets", .unknown("timed out"))
        try await deliver(now)
        #expect(try await status().delivery == "pending")
        _ = await send("PUT", "/v1/widgets/steps", ["data": ["steps": "20"]])
        try await deliver(now + Store.widgetPushInterval - 1)
        #expect(push.sent == ["widgets"])
        try await deliver(now + Store.widgetPushInterval)
        #expect(push.sent == ["widgets", "widgets"])
        #expect(try await status().delivery == "accepted")
    }

    @Test func ignoresAReportOlderThanTheLastOne() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        let stale = WidgetReport(sequence: reports.next(), pushToken: nil, layoutVersion: Layout.version, places: [])
        try await report([created.id])
        let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(stale))
        #expect(await send("PUT", "/v1/device/widgets", body, token: token).status == 204)
        #expect(try await status().placed == [.systemSmall])
    }

    @Test func onlyChangesToPlacedWidgetsPush() async throws {
        try await report([])
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await deliver(now)
        #expect(push.sent.isEmpty)
        try await report([created.id])
        try await deliver(now)
        #expect(push.sent.isEmpty)
        let placed = try await status()
        #expect(placed.delivery == "pending")
        #expect(placed.nextPush == nil)
        #expect(await send("DELETE", "/v1/widgets/steps").status == 204)
        try await deliver(now)
        #expect(push.sent == ["widgets"])
        let gone: Failure = try await fetch(created.id).decoded()
        #expect(gone.error == "widget_deleted")
    }

    @Test func admitsAgainstThePhonesLatestLayoutVersionAndKeepsThePushTokenWhenOmitted() async throws {
        let oldReport = DeviceReport(pushToStartToken: nil, appVersion: "0.11.0", layoutVersion: Version(0, 11, 0),
                                     bundleInstance: UUID(), activities: [], notifications: NotificationSettings(authorization: .denied, alertStyle: .banner, registration: .pending))
        let old = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(oldReport))
        #expect(await send("PUT", "/v1/device", old, token: credentials.deviceSecret).status == 200)
        let refused = await send("PUT", "/v1/widgets/steps", Self.request)
        #expect(refused.status == 409)
        #expect((try refused.decoded() as Failure).error == "app_update_required")
        try await report([])
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        #expect(await send("PUT", "/v1/device", old, token: credentials.deviceSecret).status == 200)
        #expect(await send("PUT", "/v1/widgets/steps", ["title": "Downgraded"]).status == 409)
        let placesOnly: JSONValue = ["sequence": .number(Double(reports.next())), "layoutVersion": .string(Layout.version.description),
                                     "places": .array([["widget": .string(created.id.uuidString), "family": "systemSmall"]])]
        #expect(await send("PUT", "/v1/device/widgets", placesOnly, token: token).status == 204)
        #expect(await send("PUT", "/v1/widgets/steps", ["data": ["steps": "12"]]).status == 200)
        try await deliver(now)
        #expect(push.sent == ["widgets"])
    }

    @Test func widgetCredentialsReadOnlyTheirOwnPhone() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        let registration = Registration(environment: .development, appVersion: Layout.version.description, proof: .invite(try await store.invite(now: now)))
        let other: Credentials = try await api.handle(HTTPRequest(method: "POST", target: "/v1/devices", headers: [:],
                                                                 body: Array(try JSONEncoder().encode(registration)))).decoded()
        let otherCredential: WidgetCredential = try await send("POST", "/v1/device/widgets/credential", token: other.deviceSecret).decoded()
        let response = await send("GET", "/v1/device/widgets/\(created.id)?family=systemSmall&layout=0.12.0", token: otherCredential.widgetToken)
        #expect(response.status == 410)
        #expect((try response.decoded() as Failure).error == "widget_deleted")
        let report: JSONValue = ["sequence": .number(1), "layoutVersion": .string(Layout.version.description), "places": .array([["widget": .string(created.id.uuidString), "family": "systemSmall"]])]
        #expect(await send("PUT", "/v1/device/widgets", report, token: otherCredential.widgetToken).status == 204)
        #expect(try await status().placed.isEmpty)
    }

    @Test func credentialRotationAndResetInvalidateWidgetAccess() async throws {
        _ = await send("PUT", "/v1/widgets/steps", Self.request)
        #expect(await send("GET", "/v1/device/widgets", token: token).status == 200)
        let rotation: WidgetCredential = try await send("POST", "/v1/device/widgets/credential", token: credentials.deviceSecret).decoded()
        #expect(rotation.widgetToken != token)
        #expect(await send("GET", "/v1/device/widgets", token: token).status == 401)
        #expect(await send("GET", "/v1/device/widgets", token: rotation.widgetToken).status == 200)
        #expect(await send("DELETE", "/v1/device", token: credentials.deviceSecret).status == 204)
        #expect(await send("GET", "/v1/device/widgets", token: rotation.widgetToken).status == 401)
    }

    @Test(arguments: ["/v1/widgets", "/v1/activities", "/v1/events", "/v1/device/widgets/credential"])
    func widgetCredentialsCannotUseOtherRoutes(_ route: String) async {
        #expect(await send(route.hasSuffix("credential") ? "POST" : "GET", route, token: token).status == 401)
    }

    @Test(arguments: ["agent", "device"])
    func widgetRoutesRequireTheirOwnCredential(_ kind: String) async {
        let wrong = kind == "agent" ? credentials.agentToken : credentials.deviceSecret
        #expect(await send("GET", "/v1/device/widgets", token: wrong).status == 401)
        #expect(await send("PUT", "/v1/device/widgets", token: wrong).status == 401)
    }

    @Test func enforcesTheLimitAndRevisionPreconditions() async throws {
        for index in 0..<32 { #expect(await send("PUT", "/v1/widgets/w\(index)", Self.request).status == 201) }
        let excess = await send("PUT", "/v1/widgets/excess", Self.request)
        #expect(excess.status == 409)
        #expect((try excess.decoded() as Failure).error == "too_many_widgets")
        #expect(await send("PUT", "/v1/widgets/w0", ["title": "Updated", "ifRevision": .number(1)]).status == 200)
        #expect(await send("PUT", "/v1/widgets/w0", ["title": "Stale", "ifRevision": .number(1)]).status == 409)
        #expect(await send("PUT", "/v1/widgets/missing", ["ifRevision": .number(1)]).status == 409)
        #expect(await send("DELETE", "/v1/widgets/w1").status == 204)
        #expect(await send("PUT", "/v1/widgets/excess", Self.request).status == 201)
    }

    @Test(arguments: ["alert", "endAfter", "dismissAfter", "relevance"])
    func rejectsActivityFieldsAtTheirJSONPath(_ key: String) async throws {
        let response = await send("PUT", "/v1/widgets/steps", .object([key: .number(1)]))
        #expect(response.status == 400)
        let refusal: Refusal = try response.decoded()
        #expect(refusal.error == "invalid_request")
        #expect(refusal.message.hasPrefix(key + ":"))
    }

    @Test func expandsPartsAndNowBeforeAdmission() async throws {
        let response = await send("PUT", "/v1/widgets/steps", ["title": "Timer", "layout": ["parts": ["timer": ["text": "{{ends}}"]], "systemSmall": ["use": "timer"]], "now": ["ends": .number(60)]])
        #expect(response.status == 201)
        let created: Status = try response.decoded()
        #expect(created.layout == ["systemSmall": ["text": "{{ends}}"]])
        let data = try #require(created.data)
        #expect(try data.value(at: "ends") == .number(Double(now + 60)))
    }

    @Test(arguments: [APNsError.notSent("connection refused"), .rejected(status: 429, reason: "TooManyRequests"), .rejected(status: 503, reason: "ServiceUnavailable")])
    func retriesInvalidationsAndMovesBadTokensOnlyOnce(_ failure: APNsError) async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        push.fail("widgets", failure)
        try await deliver(now)
        #expect(try await status().delivery == "pending")
        try await deliver(now + 1)
        #expect(push.sent == ["widgets"])
        push.acceptTokens(in: [.production])
        try await deliver(now + 2)
        try await deliver(now + 2)
        #expect(try await status().delivery == "accepted")
        _ = await send("PUT", "/v1/widgets/steps", ["title": "New"])
        push.acceptTokens(in: [])
        try await deliver(now + 2 + Store.widgetPushInterval)
        #expect(try await status().delivery == "failed")
    }

    @Test func replacingAnInFlightPushTokenDoesNotFailItsReplacement() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        let job = try #require(await store.claim(now: now, limit: 4).first)
        let report: JSONValue = ["sequence": .number(Double(reports.next())),
                                 "pushToken": .string(String(repeating: "ab", count: 32)), "layoutVersion": .string(Layout.version.description),
                                 "places": .array([["widget": .string(created.id.uuidString), "family": "systemSmall"]])]
        #expect(await send("PUT", "/v1/device/widgets", report, token: token).status == 204)
        let delivery = Delivery(store: store, push: push, shutdown: Shutdown())
        push.fail("widgets", .rejected(status: 403, reason: "Forbidden"))
        try await store.finish(job, try await delivery.send(job, now: now), now: now)
        #expect(try await status().delivery == "pending")
        try await deliver(now)
        #expect(try await status().delivery == "accepted")
    }

    @Test func aPushInterruptedByARestartOrAReplacedTokenStillWaitsTheInterval() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        _ = try #require(await store.claim(now: now, limit: 4).first)
        try await store.recover(now: now)
        try await deliver(now + 1)
        #expect(push.sent.isEmpty)
        let job = try #require(await store.claim(now: now + Store.widgetPushInterval, limit: 4).first)
        let replaced: JSONValue = ["sequence": .number(Double(reports.next())), "pushToken": .string(String(repeating: "ab", count: 32)),
                                   "layoutVersion": .string(Layout.version.description),
                                   "places": .array([["widget": .string(created.id.uuidString), "family": "systemSmall"]])]
        #expect(await send("PUT", "/v1/device/widgets", replaced, token: token).status == 204)
        let delivery = Delivery(store: store, push: push, shutdown: Shutdown())
        try await store.finish(job, try await delivery.send(job, now: now + Store.widgetPushInterval), now: now + Store.widgetPushInterval)
        try await deliver(now + Store.widgetPushInterval + 1)
        #expect(push.sent == ["widgets"])
    }

    @Test func aWaitingPutCannotReturnAReplacementWidget() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        func replace(on store: isolated Store) throws {
            let device = try #require(try store.device(agentToken: credentials.agentToken))
            let name = try #require(Name(rawValue: "steps"))
            let request = try JSONDecoder().decode(WidgetRequest.self, from: Data(Self.request.json))
            try store.deleteWidget(device, name: name)
            _ = try store.putWidget(device, name: name, request: request, now: now)
        }
        let seen = store.changes.generation
        async let pending = send("PUT", "/v1/widgets/steps?wait=5", ["data": ["steps": "20"]], at: .now)
        try await store.changes.requireChange(since: seen)
        try #require(try await status().revision == 2)
        try await replace(on: store)
        let response = await pending
        #expect(response.status == 404)
    }

    @Test func aWaitingPutFinishesWhenTheExtensionFetchesTheRevision() async throws {
        let created: Status = try await send("PUT", "/v1/widgets/steps", Self.request).decoded()
        try await report([created.id])
        let seen = store.changes.generation
        async let response = send("PUT", "/v1/widgets/steps?wait=5", ["data": ["steps": "20"]], at: .now)
        try await store.changes.requireChange(since: seen)
        try #require(try await status().revision == 2)
        try await deliver(now)
        _ = await fetch(created.id)
        let result: Status = try await response.decoded()
        #expect(result.delivery == "fetched")
    }

    @Test(arguments: [GatewayTests.exampleDirectory, GatewayTests.appStoreCards])
    func everyBundledWidgetCanBePut(folder: URL) async throws {
        let examples = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "widgets"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        #expect(!examples.isEmpty)
        for example in examples {
            let body = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: example))
            #expect(await send("PUT", "/v1/widgets/\(example.deletingPathExtension().lastPathComponent)", body).status == 201)
        }
    }

    private static let controls: JSONValue = [
        "title": "Water", "data": ["count": .number(0), "done": .bool(false)],
        "layout": ["systemSmall": ["vstack": .array([
            ["if": .bool(true), "then": ["button": "drink", "label": "Drink", "add": ["count": .number(1)]]],
            ["toggle": "done", "label": "Done"]
        ])]]
    ]

    private func act(_ id: UUID, _ input: Action.Input, actionID: UUID = UUID()) async -> HTTPResponse {
        let action = Action(id: actionID, target: .widget(id), input: input)
        return await send("POST", "/v1/device/actions", try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(action)), token: credentials.deviceSecret)
    }

    @Test func widgetControlsChangeDataOnceWithoutAPushAndShareTheActivityCursor() async throws {
        let widget: Status = try await send("PUT", "/v1/widgets/water", Self.controls).decoded()
        try await report([widget.id])
        try await deliver(now)
        let action = UUID()
        #expect(await act(widget.id, .button("drink"), actionID: action).status == 204)
        #expect(await act(widget.id, .button("drink"), actionID: action).status == 204)
        #expect(await act(widget.id, .toggle("done", isOn: true)).status == 204)
        #expect(await act(widget.id, .toggle("done", isOn: true)).status == 204)
        let detail: Status = try await send("GET", "/v1/widgets/water").decoded()
        #expect(detail.revision == 3)
        #expect(detail.data == ["count": .number(1), "done": .bool(true)])
        try await deliver(now + Store.widgetPushInterval)
        #expect(push.sent == ["widgets"])
        let device = try #require(await store.device(secret: credentials.deviceSecret))
        _ = try await store.sync(device, report: DeviceReport(pushToStartToken: PushToken(Data(repeating: 7, count: 32)),
                                  appVersion: Layout.version.description, layoutVersion: Layout.version, bundleInstance: UUID(), activities: [],
                                  notifications: NotificationSettings(authorization: .denied, alertStyle: .banner, registration: .pending)), now: now)
        let activity: Identified = try await send("PUT", "/v1/activities/deploy", GatewayTests.question).decoded()
        let activityAction = Action(id: UUID(), target: .activity(activity.id), input: .button("retry"))
        #expect(await send("POST", "/v1/device/actions", try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(activityAction)), token: credentials.deviceSecret).status == 204)
        let log: JSONValue = try await send("GET", "/v1/actions?after=0").decoded()
        guard case let .array(entries) = try log.value(at: "actions") else { Issue.record("No actions"); return }
        try #require(entries.count == 4)
        #expect(try entries[0].value(at: "widget") == "water")
        #expect(try entries[2].value(at: "isOn") == .bool(true))
        #expect(try entries[3].value(at: "activity") == "deploy")
        #expect(entries.allSatisfy { entry in
            guard case let .object(fields) = entry else { return false }
            return (fields["activity"] == nil) != (fields["widget"] == nil)
        })
        guard case let .number(cursor) = try log.value(at: "cursor") else { Issue.record("No cursor"); return }
        let empty: JSONValue = try await send("GET", "/v1/actions?after=\(Int(cursor))").decoded()
        #expect(try empty.value(at: "actions") == .array([]))
        #expect(await send("PUT", "/v1/widgets/water", ["data": ["count": .number(10), "done": .bool(false)], "ifRevision": .number(1)]).status == 409)
        let events: Events = try await send("GET", "/v1/events").decoded()
        #expect(events.events.filter { $0.name == "widget.action" }.count == 3)
        #expect(await act(widget.id, .toggle("missing", isOn: true)).status == 409)
        #expect(await act(UUID(), .button("drink")).status == 404)
        #expect(await send("DELETE", "/v1/widgets/water").status == 204)
        #expect(await act(widget.id, .button("drink")).status == 404)
    }

    @Test(arguments: ["missing", "hidden", "unfillable", "oversized", "newFeature"])
    func rejectedWidgetTapsChangeNeitherDataNorTheActionLog(reason: String) async throws {
        let data: JSONValue = ["show": .bool(reason != "hidden"), "step": .number(1), "steps": ["1": "First"], "text": "x"]
        let label: JSONValue = reason == "unfillable" ? "{{steps[step]}}" : reason == "oversized" ? .string(String(repeating: "{{text}}", count: 4000)) : "Next"
        let button: JSONValue = ["button": "next", "label": label, "set": ["show": .bool(false), "text": "123456789"], "add": ["step": .number(1)]]
        let layout: JSONValue = ["systemSmall": ["if": "{{show}}", "then": button, "else": "Done"]]
        let widget: Status = try await send("PUT", "/v1/widgets/water", ["title": "Water", "layout": layout, "data": data]).decoded()
        if reason == "newFeature" {
            let device = try #require(await store.device(secret: credentials.deviceSecret))
            _ = try await store.sync(device, report: DeviceReport(pushToStartToken: nil, appVersion: "0.13.0", layoutVersion: Version(0, 13, 0), bundleInstance: UUID(), activities: [], notifications: NotificationSettings(authorization: .denied, alertStyle: .banner, registration: .pending)), now: now)
        }
        let response = await act(widget.id, .button(reason == "missing" ? "missing" : "next"))
        #expect(response.status == 409)
        let detail: Status = try await send("GET", "/v1/widgets/water").decoded()
        #expect(detail.revision == 1)
        #expect(detail.data == data)
        let actions: JSONValue = try await send("GET", "/v1/actions?after=0").decoded()
        #expect(try actions.value(at: "actions") == .array([]))
    }

    @Test func olderPhonesCannotReceiveWidgetControls() async throws {
        let widget: Status = try await send("PUT", "/v1/widgets/water", Self.controls).decoded()
        let fetched: WidgetSnapshot = try await fetch(widget.id, layout: "0.13.0").decoded()
        #expect(fetched.content == .requires(Version(0, 14, 0)))
        let device = try #require(await store.device(secret: credentials.deviceSecret))
        _ = try await store.sync(device, report: DeviceReport(pushToStartToken: nil, appVersion: "0.13.0", layoutVersion: Version(0, 13, 0), bundleInstance: UUID(), activities: [], notifications: NotificationSettings(authorization: .denied, alertStyle: .banner, registration: .pending)), now: now)
        let refused = await send("PUT", "/v1/widgets/old", Self.controls)
        #expect(try refused.decoded() as Failure == Failure(error: "app_update_required"))
    }

    private func send(_ method: String, _ target: String, _ body: JSONValue? = nil, token: String? = nil, at arrival: Date? = nil) async -> HTTPResponse {
        await api.handle(HTTPRequest(method: method, target: target, headers: ["authorization": "Bearer \(token ?? credentials.agentToken)"], body: body?.json ?? []), arrival: arrival?.timeIntervalSince1970 ?? Double(now))
    }

    private func fetch(_ id: UUID, have: Int? = nil, layout: String = Layout.version.description) async -> HTTPResponse {
        await send("GET", "/v1/device/widgets/\(id)?family=systemSmall&layout=\(layout)" + (have.map { "&have=\($0)" } ?? ""), token: token)
    }

    private func status() async throws -> Status { try await send("GET", "/v1/widgets/steps").decoded() }

    private func report(_ ids: [UUID]) async throws {
        let report = WidgetReport(sequence: reports.next(), pushToken: PushToken(Data(repeating: 9, count: 32)), layoutVersion: Layout.version,
                                  places: ids.map { WidgetPlace(widget: $0, family: .systemSmall) })
        let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(report))
        #expect(await send("PUT", "/v1/device/widgets", body, token: token).status == 204)
    }

    private func deliver(_ time: Int) async throws {
        try await deliverClaimed(store, push, at: time)
    }
}

private final class Reports: Sendable {
    private let count = Mutex<Int64>(0)

    func next() -> Int64 {
        count.withLock { $0 += 1; return $0 }
    }
}
