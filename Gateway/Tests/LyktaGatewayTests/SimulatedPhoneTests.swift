import Foundation
import LyktaCore
import Testing
@testable import LyktaGateway

struct SimulatedPhoneTests {
    private let store: Store
    private let phone: SimulatedPhone
    private let api: API
    private let now = Int(Date().timeIntervalSince1970)

    init() async throws {
        store = try Store(path: ":memory:")
        phone = try await SimulatedPhone(store: store, now: now)
        api = API(store: store, maximumDevices: 1, maximumLiveActivities: 5, environments: phone.environments,
                  enrolment: Enrolment(appID: "simulated"), version: nil, shutdown: Shutdown(), renders: RenderQueue(workerTokenHash: nil))
    }

    private func request(_ method: String, _ path: String, _ body: JSONValue? = nil) async -> HTTPResponse {
        await api.handle(HTTPRequest(method: method, target: path,
                                    headers: ["authorization": "Bearer \(SimulatedPhone.credentials.agentToken)"], body: body?.json ?? []))
    }

    private func wait<T: Decodable>(for path: String, until ready: (T) -> Bool) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let seen = store.changes.generation
            let detail: T = try await request("GET", path).decoded()
            if ready(detail) { return detail }
            let remaining = deadline - ContinuousClock.now
            try #require(remaining > .zero, "Timed out waiting for \(path), last response was \(detail)")
            try await store.changes.wait(since: seen, timeout: remaining)
        }
    }

    @Test func showsUpdatesAndEndsWhatAnAgentStarts() async throws {
        struct Shown: Decodable, Equatable {
            let state: String
            let device: String?
            let layoutReadable: Bool?
        }
        let path = "/v1/activities/build"
        func shown(_ expected: Shown) async throws {
            _ = try await wait(for: path) { $0 == expected }
        }

        #expect(await request("PUT", path, GatewayTests.start).status == 200)
        try await deliverClaimed(store, phone, at: now)
        try await shown(Shown(state: "live", device: "active", layoutReadable: true))
        let observed = Int(Date().timeIntervalSince1970)

        #expect(await request("PUT", path, ["data": ["step": "Build"]]).status == 200)
        try await deliverClaimed(store, phone, at: observed + 1)
        #expect(await request("PUT", path, ["data": ["step": "Test"]]).status == 200)
        #expect(await request("DELETE", path).status == 200)
        try await deliverClaimed(store, phone, at: observed + 2)
        try await shown(Shown(state: "ended", device: "ended", layoutReadable: true))

        let events: Events = try await request("GET", "/v1/events").decoded()
        let shownContent = events.events.filter { $0.name == "activity.content" }.compactMap { $0.detail["fingerprint"] }
        let updates = events.events.filter { $0.name == "activity.put" }.dropFirst().compactMap { $0.detail["fingerprint"] }
        #expect(shownContent.count == 2)
        #expect(shownContent == updates)
    }

    private struct Widget: Decodable {
        let revision: Int
        let delivery: String
        let placed: [WidgetLayout.Family]
        let data: JSONValue
    }

    @Test func placesNewWidgetsAndFetchesTheirUpdatesWhenPushed() async throws {
        let path = "/v1/widgets/steps"
        let body: JSONValue = ["title": "Steps", "layout": ["systemSmall": ["text": "{{steps}}"]], "data": ["steps": "10"]]
        #expect(await request("PUT", path, body).status == 201)
        let placed: Widget = try await wait(for: path) { $0.delivery == "fetched" }
        #expect(placed.placed == [.systemSmall])
        #expect(await request("PUT", path, ["data": ["steps": "20"]]).status == 200)
        try await deliverClaimed(store, phone, at: now + 1)
        let updated: Widget = try await request("GET", path).decoded()
        #expect(updated.revision == 2)
        #expect(updated.delivery == "fetched")
    }

    @Test func pressesEachNewWidgetsControlsOnceAndFetchesTheChangedData() async throws {
        let path = "/v1/widgets/water"
        let body: JSONValue = ["title": "Water", "layout": ["systemSmall": ["vstack": .array([
            ["button": "drink", "label": "Drink", "add": ["count": .number(1)]],
            ["toggle": "done", "label": "Done"]
        ])]], "data": ["count": .number(0), "done": .bool(false)]]
        #expect(await request("PUT", path, body).status == 201)
        let detail: Widget = try await wait(for: path) { $0.revision == 3 && $0.delivery == "fetched" }
        #expect(detail.data == ["count": .number(1), "done": .bool(true)])
        let device = try #require(await store.device(secret: SimulatedPhone.credentials.deviceSecret))
        #expect(try await store.actions(device, after: 0, limit: 10).count == 2)
        _ = try await phone.reloadWidgets(deviceToken: PushToken(Data(repeating: 9, count: 32)), environment: .development, id: UUID())
        #expect(try await store.actions(device, after: 0, limit: 10).count == 2)
    }
}
