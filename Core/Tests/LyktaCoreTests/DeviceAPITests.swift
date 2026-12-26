import Foundation
import Testing
import LyktaCore

struct DeviceAPITests {
    @Test(arguments: [
        ("pushToStartToken", JSONValue.string("ABCDEF"), "pushToStartToken: expected lowercase hex"),
        ("pushToStartToken", .string("abc"), "pushToStartToken: expected lowercase hex"),
        ("appVersion", .string(String(repeating: "9", count: 33)), "appVersion: must be at most 32 characters"),
        ("bundleInstance", .string("one"), "bundleInstance: "),
        ("activities", .array([.object(["id": .string(UUID().uuidString), "state": .string("gone")])]), #"activities[0].state: "gone" is not one of"#),
    ])
    func rejectsMalformedReports(key: String, value: JSONValue, message: String) throws {
        var fields: [String: JSONValue] = [
            "pushToStartToken": .string("abcdef"), "appVersion": .string("1.0 (1)"),
            "bundleInstance": .string(UUID().uuidString), "activities": .array([]),
        ]
        fields[key] = value
        let error = try #require(throws: DecodingError.self) {
            try JSONDecoder().decode(DeviceReport.self, from: Data(JSONValue.object(fields).json))
        }
        #expect(LayoutError(error).description.hasPrefix(message))
    }

    @Test func actionsAreAButtonOrAToggleOnAnActivityOrAWidget() throws {
        for target in [Action.Target.activity(UUID()), .widget(UUID())] {
            let toggle = Action(id: UUID(), target: target, input: .toggle("items.0.done", isOn: true))
            #expect(try JSONDecoder().decode(Action.self, from: JSONEncoder().encode(toggle)) == toggle)
        }
        let mixed = #"{"id": "\#(UUID())", "activity": "\#(UUID())", "button": "retry", "isOn": true}"#
        let mixedError = try #require(throws: DecodingError.self) { try JSONDecoder().decode(Action.self, from: Data(mixed.utf8)) }
        #expect(LayoutError(mixedError).description.hasPrefix(#"an action is a button or a toggle"#))
        let both = #"{"id": "\#(UUID())", "activity": "\#(UUID())", "widget": "\#(UUID())", "button": "retry"}"#
        let bothError = try #require(throws: DecodingError.self) { try JSONDecoder().decode(Action.self, from: Data(both.utf8)) }
        #expect(LayoutError(bothError).description.hasPrefix(#"an action names either an activity or a widget"#))
    }

    @Test func readsANotificationsLinkFromItsDeliveredContent() throws {
        let id = UUID()
        let lykta = try JSONSerialization.jsonObject(with: Data(#"""
            {"id": "\#(id)", "sender": "ci", "token": "lykta_fetch_x", "link": "shortcuts://run-shortcut?name=Lights%20Off", "future": 1}
            """#.utf8))
        let payload = try #require(NotificationPayload(userInfo: ["aps": ["alert": "Done"], "lykta": lykta]))
        #expect(payload.id == id)
        #expect(payload.link == URL(string: "shortcuts://run-shortcut?name=Lights%20Off"))
        #expect(NotificationPayload(userInfo: ["aps": ["alert": "Done"]]) == nil)
    }

    @Test func readsTheSyncAnswerOfAGatewayThatSendsNoTimes() throws {
        let id = UUID()
        let result = try JSONDecoder().decode(SyncResult.self, from: Data(#"{"end": ["\#(id)"]}"#.utf8))
        #expect(result.end == [id])
        #expect(result.activities.isEmpty)
    }

    @Test func widgetReportsNameKnownFamiliesAndBoundTheirPlaces() throws {
        let place = #"{"widget": "\#(UUID())", "family": "systemSmall"}"#
        let report = try JSONDecoder().decode(WidgetReport.self, from: Data(#"{"sequence": 1, "layoutVersion": "0.12.0", "places": [\#(place)]}"#.utf8))
        #expect(report.pushToken == nil && report.places.map(\.family) == [.systemSmall])
        let unknown = #"{"sequence": 1, "layoutVersion": "0.12.0", "places": [{"widget": "\#(UUID())", "family": "systemHuge"}]}"#
        let unknownError = try #require(throws: DecodingError.self) { try JSONDecoder().decode(WidgetReport.self, from: Data(unknown.utf8)) }
        #expect(LayoutError(unknownError).description.hasPrefix(#"places[0].family: "systemHuge" is not one of"#))
        let many = #"{"sequence": 1, "layoutVersion": "0.12.0", "places": [\#(Array(repeating: place, count: WidgetReport.maximumPlaces + 1).joined(separator: ","))]}"#
        let manyError = try #require(throws: DecodingError.self) { try JSONDecoder().decode(WidgetReport.self, from: Data(many.utf8)) }
        #expect(LayoutError(manyError).description.hasPrefix(#"places: must list at most"#))
    }

    @Test(arguments: [Version(0, 7, 1), Layout.version])
    func actionUpdateDecodesExactWireKeysForBothForms(layoutVersion: Version) throws {
        let filled = JSONValue.object(["lockScreen": .string("Step 2"), "compactLeading": .string(""), "compactTrailing": .string(""), "minimal": .string("")])
        let state = try LyktaActivity.ContentState(title: "Build", layout: filled.json).encoded(for: layoutVersion)
        let stateJSON = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        let wire = #"{"from":"1234abcd","contentState":\#(stateJSON),"timestamp":1793000000.5,"staleDate":1793000300,"relevanceScore":75}"#
        let decoded = try JSONDecoder().decode(ActionUpdate.self, from: Data(wire.utf8))
        #expect(decoded == ActionUpdate(from: "1234abcd", contentState: state, timestamp: 1_793_000_000.5, staleDate: 1_793_000_300, relevanceScore: 75))
        #expect(decoded.contentState.layout != nil)
    }
}
