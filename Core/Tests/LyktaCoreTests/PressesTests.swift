import Foundation
import Testing
@testable import LyktaCore

struct PressesTests {
    @Test(arguments: [
        (#"{"text":"{{n}}","modifiers":[{"lineLimit":1},{"frame":{"width":40}}]}"#, ""),
        (#"{"text":"{{small}}","modifiers":[{"monospacedDigit":true}]}"#, ""),
        (#"{"text":"{{n}} minutes left in this round","modifiers":[{"frame":{"width":80,"height":40}}]}"#, ""),
        (#"{"gauge":"{{n}}","max":100,"style":"linearCapacity"}"#, ""),
        (#"{"shape":"circle","fill":"{{tone}}"}"#, ""),
        (#"{"vstack":["Volume",{"gauge":"{{n}}","max":100}]}"#, ".vstack[1]"),
        (#"{"zstack":[{"shape":"circle"},{"text":"{{small}}","modifiers":[{"monospacedDigit":true}]}]}"#, ""),
        (#"{"hstack":["a",{"gauge":"{{n}}","max":100}],"modifiers":[{"opacity":0.5}]}"#, ""),
        (#"{"hstack":["a",{"gauge":"{{n}}","max":100}],"modifiers":[{"padding":4},{"background":"gray"},{"clip":"capsule"}]}"#, ".hstack[1]"),
        (#"{"hstack":["a",{"gauge":"{{n}}","max":100}],"modifiers":[{"clip":"capsule"},{"padding":4}]}"#, ""),
        (#"{"button":"other","label":{"shape":"circle","fill":"{{tone}}"},"style":"plain"}"#, ".label"),
        (#"{"button":"other","label":{"shape":"circle","fill":"{{tone}}"},"style":"bordered"}"#, ""),
        (#"{"zstack":[{"gauge":"{{n}}","max":100,"modifiers":[{"offset":[0,30]}]}],"modifiers":[{"frame":{"width":60,"height":60}},{"clip":"circle"}]}"#, ""),
    ])
    func drawsAheadTheSmallestNodeThatKeepsItsPlace(node: String, path: String) throws {
        let presses = try Self.presses(node)
        #expect(presses.results.map(\.button) == ["up"])
        #expect(presses.results.flatMap(\.patches).map(\.path.text) == ["lockScreen.hstack[0]\(path)"])
        #expect(presses.warnings(showing: presses.count) == [])
    }

    @Test(arguments: [
        (#""{{n}}""#, "lockScreen.hstack[0] changes size or place"),
        (#"{"text":"{{n}}","modifiers":[{"monospacedDigit":true}]}"#, "lockScreen.hstack[0] changes size or place"),
        (#"{"text":"{{n}} minutes left","modifiers":[{"frame":{"width":40}}]}"#, "lockScreen.hstack[0] changes size or place"),
        (#"{"symbol":"{{icon}}"}"#, "lockScreen.hstack[0] changes size or place"),
        (#"{"text":"Hi","modifiers":[{"frame":{"width":"{{n}}"}}]}"#, "lockScreen.hstack[0] changes size or place"),
        (#"{"text":"{{n}}","modifiers":[{"frame":{"width":15}}]}"#, "lockScreen.hstack[0] changes size or place"),
        (#"{"text":"{{n}}","modifiers":[{"lineLimit":1},{"minimumScaleFactor":0.5},{"frame":{"width":40}}]}"#, "lockScreen.hstack[0] changes size or place"),
        (#"{"hstack":[{"text":"{{n}}","modifiers":[{"lineLimit":1},{"frame":{"maxWidth":"infinity"}}]}],"modifiers":[{"fixedSize":"horizontal"}]}"#, "lockScreen.hstack[0].hstack[0] changes size or place"),
        (#"{"toggle":"on","label":"x"}"#, "lockScreen.hstack[0] replaces controls"),
        (#"{"hstack":[{"if":"{{on}}","then":{"button":"remove","label":"x"}},{"gauge":"{{n}}","max":100}]}"#, "lockScreen.hstack[0].hstack[0] replaces controls"),
        (#"{"gauge":"{{n}}","max":100,"modifiers":[{"shadow":{"color":"black","radius":4}}]}"#, "lockScreen.hstack[0] draws outside its frame"),
        (#"{"zstack":[{"gauge":"{{n}}","max":100,"modifiers":[{"offset":[0,30]}]}],"modifiers":[{"frame":{"width":60,"height":60}}]}"#, "draws outside its frame"),
        (#"{"if":"{{on}}","then":{"button":"stop","label":"x"},"else":{"button":"start","label":"x"}}"#, "lockScreen.hstack[0].else replaces controls"),
        (#"{"vstack":[{"if":"{{on}}","then":"now"},{"if":"{{on}}","then":{"button":"stop","label":"x"}}]}"#, "lockScreen.hstack[0]"),
        (#"{"gauge":"{{n}}","max":100,"modifiers":[{"offset":[0,30]}]}"#, "lockScreen.hstack[0] draws outside its frame"),
        (#"{"progress":"{{fraction}}"}"#, "expected a value within 0...1"),
        (#"{"text":"{{names[n]}}","modifiers":[{"lineLimit":1},{"frame":{"width":40}}]}"#, "Button up would be refused when pressed now"),
    ])
    func saysWhatMakesAPressWait(node: String, reason: String) throws {
        let presses = try Self.presses(node)
        #expect(presses.count == 0)
        #expect(presses.warnings(showing: presses.count).count == 1 && presses.warnings(showing: presses.count)[0].contains(reason), "\(presses.warnings(showing: presses.count))")
    }

    @Test func drawsAheadAroundAControlThatWaits() throws {
        let label = #""label":{"symbol":"play","modifiers":[{"frame":{"width":40,"height":38}}]}"#
        let presses = try Self.presses(#"{"vstack":[{"if":"{{on}}","then":{"button":"stop",\#(label)},"else":{"button":"start",\#(label)}},{"gauge":"{{n}}","max":100}]}"#)
        #expect(presses.results.flatMap(\.patches).map(\.path.text) == ["lockScreen.hstack[0].vstack[1]"])
    }

    @Test(arguments: [
        (#"{"zstack":[{{up}},{{other}}]}"#, false), (#"{"button":"up","label":"+","add":{"n":1},"modifiers":[{"overlay":{{other}}}]}"#, false),
        (#"{"hstack":[{{up}},{{other}}],"spacing":-8}"#, false),
        (#"{"hstack":[{{up}},{"vstack":[{{other}}],"modifiers":[{"offset":[-20,0]}]}]}"#, false),
        (#"{"zstack":[{"shape":"circle"},{"hstack":[{{up}},{{other}}],"modifiers":[{"padding":{"top":-8}}]}]}"#, true),
    ])
    func aButtonUnderAnotherControlWaits(controls: String, isEarly: Bool) throws {
        let controls = controls.replacing("{{up}}", with: #"{"button":"up","label":"+","add":{"n":1}}"#).replacing("{{other}}", with: #"{"button":"other","label":"x"}"#)
        let presses = try Self.presses(layout: #"{"lockScreen":{"vstack":[{"gauge":"{{n}}","max":100},\#(controls)]},"compactLeading":"a","compactTrailing":"b","minimal":"c","background":"black"}"#)
        #expect(presses.count == (isEarly ? 1 : 0))
        #expect(presses.warnings(showing: presses.count).contains { $0.contains("another control can lie over it") } == !isEarly)
    }

    @Test(arguments: ["null", #""clear""#, ##""#10141880""##, #""{{tone}}""#])
    func onlyAnOpaqueBackgroundCoversTheOldValueOnTheLockScreen(background: String) throws {
        let presses = try Self.presses(#"{"gauge":"{{n}}","max":100}"#, background: background)
        #expect(presses.count == 0)
        #expect(presses.warnings(showing: presses.count).count == 1 && presses.warnings(showing: presses.count)[0].contains("opaque background"), "\(presses.warnings(showing: presses.count))")
    }

    @Test(arguments: [#""set":{"n":9}"#, #""now":{"n":0}"#, #""add":{"n":{"since":"date"}}"#])
    func leavesUnchangedAndClockDependentResultsToTheGateway(change: String) throws {
        let presses = try Self.presses(#"{"gauge":"{{n}}","max":100}"#, change: change)
        #expect(presses.count == 0)
        #expect(presses.warnings(showing: presses.count) == [])
    }

    @Test func warnsWhenAnIslandButtonAndItsResultAreInDifferentRegions() throws {
        let presses = try Self.presses(layout: #"""
        {"lockScreen":"Test","compactLeading":"a","compactTrailing":"b","minimal":"c",
         "expanded":{"leading":{"button":"up","label":"+","add":{"n":1}},"bottom":{"gauge":"{{n}}","max":100}}}
        """#)
        #expect(presses.count == 0)
        let warning = try #require(presses.warnings(showing: 0).first)
        #expect(warning.contains("Button up") && warning.contains("expanded.bottom") && warning.contains("same expanded region"))
    }

    @Test func aResultTheGatewayWouldRefuseIsNotDrawn() throws {
        let presses = try Self.presses(#"{"gauge":"{{n}}","max":100}"#) { _ in "too large" }
        #expect(presses.count == 0)
        #expect(presses.warnings(showing: presses.count) == ["Button up would be refused when pressed now: too large"])
    }

    @Test func nestedDrawingsStayWithinTheirBudget() throws {
        let circles = "<g>" + String(repeating: "<circle r='1'/>", count: Presses.maximumCost / 4) + "</g>"
        let presses = try Self.presses(#"{"zstack":[{"svg":"<svg viewBox='0 0 9 9'>\#(circles)</svg>"},{"gauge":"{{n}}","max":100}]}"#)
        #expect(presses.count == 0)
        #expect(presses.warnings(showing: presses.count).count == 1 && presses.warnings(showing: presses.count)[0].contains("too much to draw ahead"), "\(presses.warnings(showing: presses.count))")
    }

    @Test(arguments: [(false, 0, 8), (true, 0, 16), (false, 12, 5)])
    func eachPresentationHasRoomForSomeDrawings(isInBoth: Bool, charts: Int, count: Int) throws {
        let buttons = (0..<8).map { #"{"button":"b\#($0)","label":"x","set":{"n":\#($0 + 20)}}"# }
        let still = Array(repeating: #"{"chart":[{"bar":[1,2]}]}"#, count: charts)
        let node = #"{"vstack":[{"gauge":"{{n}}","max":100},\#((buttons + still).joined(separator: ","))]}"#
        let expanded = isInBoth ? #","expanded":{"bottom":\#(node)}"# : ""
        let presses = try Self.presses(layout: #"{"lockScreen":\#(node),"compactLeading":"a","compactTrailing":"b","minimal":"c","background":"black"\#(expanded)}"#)
        #expect(presses.count == count)
        #expect(presses.warnings(showing: presses.count).contains { $0.contains("too much to draw ahead") } == (charts > 0))
    }

    @Test func onlySomeButtonsAreDrawnAhead() throws {
        let extra = (0..<Presses.maximumButtons).map { #"{"button":"b\#($0)","label":"x","set":{"n":\#($0 + 20)}}"# }.joined(separator: ",")
        let presses = try Self.presses(#"{"vstack":[{"shape":"circle","fill":"rgb({{n}}, 0, 0)"},\#(extra)]}"#)
        #expect(presses.count == Presses.maximumButtons)
        #expect(presses.warnings(showing: presses.count).count == 1 && presses.warnings(showing: presses.count)[0].hasPrefix("Button up "), "\(presses.warnings(showing: presses.count))")
    }

    @Test func oneWarningNamesEveryPlaceWithTheSameCause() throws {
        let row = #"{"hstack":["{{n}}",{"button":"up","label":"+","add":{"n":1}},{"button":"down","label":"-","add":{"n":-1}}]}"#
        let presses = try Self.presses(layout: #"{"lockScreen":\#(row),"compactLeading":"a","compactTrailing":"b","minimal":"c","background":"black","expanded":{"bottom":\#(row)}}"#)
        let warnings = presses.warnings(showing: presses.count)
        try #require(warnings.count == 1)
        #expect(warnings[0].contains("down, up"))
        #expect(warnings[0].contains("expanded.bottom.hstack[0]"))
        #expect(warnings[0].contains("lockScreen.hstack[0]"))
    }

    @Test func aPhoneReadsTheResultsBesideTheContentTheyReplace() throws {
        let (state, presses) = try Self.prepared(layout: Self.layout(#"{"text":"{{n}}","modifiers":[{"lineLimit":1},{"frame":{"width":40}}]}"#))
        let marked = try #require(try state.encoded(showing: presses.count, of: presses))
        let decoded = try JSONDecoder().decode(LyktaActivity.ContentState.self, from: JSONEncoder().encode(marked))
        let layout = try #require(decoded.layout)
        #expect(decoded.fingerprint == state.fingerprint)
        #expect(layout.revision == 7)
        #expect(layout.lockScreen.pressedButtons == ["up"])
        #expect(layout.requirement?.version == Version(0, 5, 0))
        let number = try #require(layout.lockScreen.children.first)
        #expect(number.content == .text("9"))
        #expect(number.pressed["up"]?.content == .text("10"))
        #expect(number.pressed["up"]?.modifiers == number.modifiers)
    }

    @Test(arguments: [
        (layoutJSON(#"{"text":"a","pressed":{}}"#), "lockScreen.pressed"),
        (layoutJSON(#""a""#, extra: #","revision":1"#), "revision"),
    ])
    func agentsCannotWriteWhatTheGatewayAdds(layout: String, path: String) throws {
        let error = try #require(throws: LayoutError.self) { try Layout(json: Array(layout.utf8)) }
        #expect(error.description.hasPrefix("\(path): unknown key"))
    }

    @Test(arguments: [
        ("agent-question", [], ["retry", "rollback", "stop"]), ("living-room", ["brighten", "dim", "film", "read"], []), ("movie-night", [], []),
        ("printer", [], []), ("puppy-potty", [], []), ("recipe-steps", ["back", "next"], ["stop-timer"]),
    ] as [(String, Set<String>, [String])])
    func examplesAnswerAtOnceWhereTheyCan(name: String, early: Set<String>, late: [String]) throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Gateway/Sources/LyktaGateway/Skill/examples")
        let body = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: folder.appending(path: "\(name).json")))
        let template = try PreparedParts(#require(body["layout"]), saved: [:], for: .activity).value
        var waiting = [try #require(body["data"])], seen = Set(waiting), isFirst = true
        while let data = waiting.popLast(), seen.count < 40 {
            let filled = try template.filled(with: data, for: .activity)
            let state = try LyktaActivity.ContentState(title: "Example", layout: filled.json)
            let presses = try Presses(on: state, template: template, data: data, revision: 7) { _ in nil }
            if isFirst {
                #expect(Set(presses.results.map(\.button)) == early)
                #expect(presses.warnings(showing: presses.count).count == (late.isEmpty ? 0 : 1) && presses.warnings(showing: presses.count).allSatisfy { warning in late.allSatisfy(warning.contains) }, "\(presses.warnings(showing: presses.count))")
                isFirst = false
            }
            let marked = try #require(try state.encoded(showing: presses.count, of: presses))
            let delivered = try #require(try JSONDecoder().decode(LyktaActivity.ContentState.self, from: JSONEncoder().encode(marked)).layout)
            guard case var .object(fields) = presses.layout(showing: presses.count) else { throw LayoutError("Expected a layout object") }
            #expect(fields.removeValue(forKey: "revision") == .number(7))
            #expect(JSONValue.object(fields).plain == filled.plain)
            let regions = [delivered.lockScreen, delivered.expanded?.leading, delivered.expanded?.center, delivered.expanded?.trailing, delivered.expanded?.bottom]
            #expect(regions.reduce(into: Set()) { $0.formUnion($1?.pressedButtons ?? []) } == Set(presses.results.map(\.button)))
            for effects in state.layout!.buttons.values {
                let next = try effects.applied(to: data, at: Date(timeIntervalSince1970: 1_793_000_100))
                if (try? template.filled(with: next, for: .activity)) != nil, seen.insert(next).inserted { waiting.append(next) }
            }
        }
    }

    private static func layout(_ node: String, change: String = #""add":{"n":1,"small":1,"fraction":1},"set":{"on":true,"tone":"red","icon":"moon"}"#, background: String = ##""#101418""##) -> String {
        #"""
        {"lockScreen":{"hstack":[\#(node),{"button":"up","label":"+",\#(change)}]},"compactLeading":"a","compactTrailing":"b","minimal":"c"\#(background == "null" ? "" : ",\"background\":\(background)")}
        """#
    }

    private static func presses(_ node: String, change: String? = nil, background: String = ##""#101418""##,
                                refusal: (LyktaActivity.ContentState) -> String? = { _ in nil }) throws -> Presses {
        try prepared(layout: change.map { layout(node, change: $0, background: background) } ?? layout(node, background: background), refusal: refusal).presses
    }

    private static func presses(layout: String) throws -> Presses {
        try prepared(layout: layout).presses
    }

    private static func prepared(layout: String, refusal: (LyktaActivity.ContentState) -> String? = { _ in nil }) throws
        -> (state: LyktaActivity.ContentState, presses: Presses) {
        let data: JSONValue = .object(["n": .number(9), "small": .number(7), "fraction": .number(0.5), "on": .bool(false), "tone": .string("green"),
                                       "icon": .string("sun.max"), "date": .number(1_793_000_000), "names": .object(["9": .string("Nine")])])
        let template = try JSONDecoder().decode(JSONValue.self, from: Data(layout.utf8))
        let state = try LyktaActivity.ContentState(title: "Test", layout: template.filled(with: data, for: .activity).json)
        return (state, try Presses(on: state, template: template, data: data, revision: 7, refusal: refusal))
    }
}

private extension JSONValue {
    var plain: JSONValue {
        switch self {
        case let .array(items): .array(items.map(\.plain))
        case let .object(fields):
            fields.count == 1 ? fields["text"] ?? .object(fields.mapValues(\.plain))
                : fields["pressed"] == nil ? .object(fields.mapValues(\.plain)) : JSONValue.object(fields.filter { $0.key != "pressed" }).plain
        default: self
        }
    }
}
