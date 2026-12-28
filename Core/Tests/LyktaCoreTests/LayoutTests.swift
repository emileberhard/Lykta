import Foundation
import Testing
@testable import LyktaCore

func layoutJSON(_ lockScreen: String, extra: String = "") -> String {
    #"{"lockScreen": \#(lockScreen), "compactLeading": "a", "compactTrailing": "b", "minimal": "c"\#(extra)}"#
}

func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

struct LayoutTests {
    @Test(arguments: [
        (#"{"hstack": ["a", {"txt": "b"}]}"#, "lockScreen.hstack[1]: a node is a string or an object with one of"),
        (#"{"hstack": [], "colour": "red"}"#, "lockScreen.colour: unknown key; expected alignment, hstack, modifiers, spacing"),
        (#"{"text": "a", "modifiers": [{"padding": 4, "font": "body"}]}"#, "lockScreen.modifiers[0]: a modifier is an object with exactly one key"),
        (#"{"text": "a", "modifiers": [{"font": "huge"}]}"#, #"lockScreen.modifiers[0].font: "huge" is not one of largeTitle"#),
        (#"{"progress": 1.5}"#, "lockScreen.progress: expected a value within 0...1"),
        (#"{"concat": ["a", {"vstack": ["b"]}]}"#, "lockScreen.concat: parts must be"),
        (#"{"shape": "circle", "cornerRadius": 4}"#, "lockScreen.cornerRadius: only roundedRectangle"),
        (#"{"timer": ["2026-10-21T18:00:00Z", 0]}"#, "lockScreen.timer: expected [start, end] with start before end"),
        (#"{"button": "Retry", "label": "Retry"}"#, "lockScreen.button: use 1 to 64 lowercase letters"),
        (#"{"text": "a", "modifiers": [{"privacySensitive": true}]}"#, "lockScreen.modifiers[0].privacySensitive: privacySensitive works only in a widget's presentations"),
        (#"{"zstack": [{"accessoryBackground": true}]}"#, "lockScreen.zstack[0].accessoryBackground: accessoryBackground works only in accessoryCircular and accessoryRectangular"),
        (#"{"button": "retry", "label": {"link": "https://example.com", "label": "Open"}}"#, "lockScreen.label: a label cannot contain links, buttons or toggles"),
        (#"{"chart": [{"bar": [1, 2], "colors": ["red"]}]}"#, "lockScreen.chart[0].colors: give one color per value"),
        (#"{"chart": [{"sector": [1], "lineWidth": 2}]}"#, "lockScreen.chart[0].lineWidth: unknown key"),
        (#"{"text": "a", "modifiers": [{"animation": {"curve": "spring", "duration": 3, "value": 1}}]}"#, "lockScreen.modifiers[0].animation.duration: must be between 0.05 and 2.0"),
        (#"{"text": "a", "modifiers": [{"transition": [{"move": "top"}, ["opacity", "scale"]]}]}"#, "lockScreen.modifiers[0].transition"),
        (#"{"svg": "<svg viewBox='0 0 9 9'><path d='M0 0' fill='tomato'/></svg>"}"#, "lockScreen.svg: <path> #1: fill: expected none, currentColor"),
        (#"{"if": true}"#, "lockScreen.if: give then, else or both"),
    ])
    func rejectsInvalidNodesAtTheirPath(lockScreen: String, message: String) {
        #expect(error(in: layoutJSON(lockScreen)).hasPrefix(message))
    }

    @Test func rejectsMissingPresentationsAndUnsafeLinks() {
        #expect(error(in: #"{"lockScreen": "a"}"#) == #"missing "compactLeading""#)
        for url in ["http://example.com", "javascript:alert(1)", "file:///etc/hosts"] {
            #expect(error(in: layoutJSON(#""a""#, extra: #", "link": "\#(url)""#)) == "link: expected an https URL or an app URL such as shortcuts://")
        }
    }

    @Test func pointsAGradientBackgroundToTheLockScreenModifier() {
        #expect(error(in: layoutJSON(#""a""#, extra: #", "background": {"gradient": ["red", "blue"]}"#))
            == "background: an activity's background is one color; put a gradient or drawing in a background modifier on lockScreen")
    }

    @Test func placesControlsOnlyWhereTheyWork() {
        let compact = #"{"lockScreen": "a", "compactLeading": {"button": "go", "label": "Go"}, "compactTrailing": "b", "minimal": "c"}"#
        #expect(error(in: compact) == "compactLeading.button: links, buttons and toggles work only in lockScreen and expanded")
    }

    @Test func collectsTheControlsAnActionMayName() throws {
        let json = layoutJSON(#"{"vstack": [{"button": "retry", "label": "Retry"}, {"toggle": "items.0.done", "isOn": true, "label": "Milk"}]}"#,
                          extra: #", "expanded": {"bottom": {"button": "stop", "label": "Stop", "style": "borderedProminent"}}"#)
        let layout = try Layout(json: Array(json.utf8))
        #expect(Set(layout.buttons.keys) == ["retry", "stop"])
        #expect(layout.toggles == ["items.0.done": true])
    }

    @Test func onlyControlsTheDataShowsCanBePressed() throws {
        let json = layoutJSON(#"""
            {"vstack": [{"if": true, "then": {"button": "pause", "label": "Pause"}, "else": {"button": "play", "label": "Play"}},
                        {"if": true, "else": {"button": "skip", "label": "Skip"}}, {"if": false, "else": {"button": "undo", "label": "Undo"}}]}
            """#, extra: #", "expanded": {"bottom": {"if": "dark", "then": {"button": "dim", "label": "Dim"}}}"#)
        #expect(Set(try Layout(json: Array(json.utf8)).buttons.keys) == ["pause", "undo", "dim"])
    }

    @Test func buttonsWithOneNameChangeTheDataAlike() {
        let json = layoutJSON(#"{"vstack": [{"button": "go", "label": "Go", "add": {"n": 1}}, {"button": "go", "label": "Go", "add": {"n": -1}}]}"#)
        #expect(error(in: json) == "buttons named go change the data differently")
        #expect(error(in: layoutJSON(#"{"button": "go", "label": "Go", "set": {"a": {"b": 100}, "a-": 0}, "add": {"a.b": 1}}"#))
            == #"lockScreen: "a" contains "a.b"; change each value once"#)
    }

    @Test func numbersFromDataRenderAsText() throws {
        let layout = try Layout(json: Array(layoutJSON(#"{"hstack": [3, {"text": 0.5}]}"#).utf8))
        guard case let .hstack(nodes, _, _) = layout.lockScreen.content else {
            Issue.record("not an hstack")
            return
        }
        #expect(nodes.map { if case let .text(text) = $0.content { text } else { "" } } == ["3", "0.5"])
    }

    @Test func boundsNesting() {
        let nested = (0..<16).reduce(#""a""#) { node, _ in #"{"vstack": [\#(node)]}"# }
        #expect(error(in: layoutJSON(nested)) == "nodes nest deeper than 16 levels")
    }

    @Test func unreadableLayoutsFallBackToTheTitle() throws {
        let future = Data(try Deflate.compress(Array(layoutJSON(#"{"hologram": true}"#).utf8)))
        let wire = Data(#"{"title": "Build", "layout": "\#(future.base64EncodedString())"}"#.utf8)
        let state = try JSONDecoder().decode(LyktaActivity.ContentState.self, from: wire)
        #expect(state.title == "Build")
        #expect(state.layout == nil)
    }

    private func error(in json: String) -> String {
        do {
            _ = try Layout(json: Array(json.utf8))
            Issue.record("Accepted invalid layout: \(json)")
            return ""
        } catch {
            return error.description
        }
    }
}

struct TemplateTests {
    let data: JSONValue = .object([
        "done": .number(3), "total": .number(5), "fraction": .number(0.6),
        "steps": .array([.object(["name": .string("Build")])]),
    ])

    @Test func placeholdersKeepTheirTypeUnlessEmbeddedInText() throws {
        let template = try json(#"{"progress":"{{fraction}}","text":"{{done}} of {{ total }}: {{steps.0.name}}"}"#)
        #expect(try template.filled(with: data, for: .activity) == json(#"{"progress":0.6,"text":"3 of 5: Build"}"#))
    }

    @Test func valuesInsertedIntoSVGMarkupAreEscaped() throws {
        let data = try json(#"{"team": "R&D <'x'>", "icon": "<svg/>"}"#)
        #expect(try json(#"{"svg": "<text>{{team}}</text>", "text": "Team {{team}}"}"#).filled(with: data, for: .activity)
            == json(#"{"svg": "<text>R&amp;D &lt;&apos;x&apos;&gt;</text>", "text": "Team R&D <'x'>"}"#))
        #expect(try json(#"{"svg": "{{icon}}"}"#).filled(with: data, for: .activity) == json(#"{"svg": "<svg/>"}"#))
    }

    @Test func missingAndCompoundValuesAreErrors() {
        #expect(throws: LayoutError(#"lockScreen: data has no value at "steps.1.name""#)) {
            try JSONValue.object(["lockScreen": .string("{{steps.1.name}}")]).filled(with: data, for: .activity)
        }
        #expect(throws: LayoutError(#"minimal[0]: data "steps" is not a single value and cannot be inserted into text"#)) {
            try JSONValue.object(["minimal": .array([.string("Steps: {{steps}}")])]).filled(with: data, for: .activity)
        }
    }

    @Test func equalityComparesExactlyTwoScalarsWithoutCoercion() throws {
        for (pair, result) in [(#"[1,"1"]"#, false), ("[1,true]", false), ("[null,null]", true), ("[2,2.0]", true)] {
            let template = try json(#"{"if":{"equals":\#(pair)},"then":"yes"}"#)
            #expect(try template.filled(with: .null, for: .activity).value(at: "if") == .bool(result))
        }
        for pair in ["[]", "[1]", "[1,2,3]", "[[],[]]", "[{},{}]"] {
            let template = try json(#"{"if":{"equals":\#(pair)},"then":"yes"}"#)
            #expect(throws: LayoutError.self) { try template.filled(with: .null, for: .widget) }
        }
    }

    @Test func eachRepeatsItsItemForEveryEntry() throws {
        let template = try json(#"["Steps", {"each": "steps", "as": "step", "do": {"text": "{{step.name}}"}}]"#)
        #expect(try template.filled(with: data, for: .activity) == json(#"["Steps", {"text": "Build"}]"#))
        #expect(throws: LayoutError(#"[1].each: data "done" is not a list"#)) {
            try json(#"["Steps", {"each": "done", "as": "step", "do": "x"}]"#).filled(with: data, for: .activity)
        }
    }

    @Test func stopsFillingOnceTheOutputOutgrowsALayout() throws {
        let text = JSONValue.string(String(repeating: "x", count: Layout.maximumBytes))
        let data = JSONValue.object(["text": text, "list": .array([text])])
        let overflow = LayoutError("the filled layout is over \(Layout.maximumBytes) bytes")
        #expect(try JSONValue.string("{{text}}").filled(with: data, for: .activity) == text)
        #expect(throws: overflow) { try JSONValue.string("x{{text}}").filled(with: data, for: .activity) }
        #expect(throws: overflow) { try JSONValue.string("{{text}}{{text}}").filled(with: data, for: .activity) }
        #expect(throws: overflow) { try json(#"["{{list}}",0]"#).filled(with: data, for: .activity) }
    }

    @Test func togglesReadTheirStateFromTheirDataPath() throws {
        let data = try json(#"{"items": [{"name": "Milk", "done": true}]}"#)
        let template = try json(#"[{"each": "items", "as": "item", "do": {"toggle": "item.done", "label": "{{item.name}}"}}]"#)
        #expect(try template.filled(with: data, for: .activity) == json(#"[{"toggle": "items.0.done", "isOn": true, "label": "Milk"}]"#))
        #expect(throws: LayoutError("isOn: a toggle reads isOn from the data at its path")) {
            try json(#"{"toggle": "items.0.done", "isOn": false, "label": "Milk"}"#).filled(with: data, for: .activity)
        }
    }

    @Test func bracketsLookUpAPathFromTheData() throws {
        let data = try json(#"{"step": 2, "steps": {"2": {"text": "Stir"}}, "names": ["a", "b"], "pick": 1, "item": {"key": "2"}}"#)
        #expect(try json(#"["{{steps[step].text}}", "{{names[pick]}}", "{{steps[item.key].text}}"]"#).filled(with: data, for: .activity)
            == json(#"["Stir", "b", "Stir"]"#))
        #expect(throws: LayoutError(#"text: data "steps" must be an index or a key to look up "names[steps]""#)) {
            try json(#"{"text": "{{names[steps]}}"}"#).filled(with: data, for: .activity)
        }
    }

    @Test func buttonEffectsNameConcreteDataPaths() throws {
        let data = try json(#"{"items": [{"count": 1}, {"count": 4}], "paused": 10, "pick": 0}"#)
        let template = try json(#"""
            [{"each": "items", "as": "item", "do": {"button": "more", "label": "+", "add": {"item.count": 1, "items[item.count].count": {"since": "paused"}}}}]
            """#)
        #expect(throws: LayoutError(#"[0].do.add.items[item.count].count: data has no value at "items.4.count""#)) { try template.filled(with: data, for: .activity) }
        #expect(throws: LayoutError(#"set.items[pick].count: "items.0.count" is already changed by this button; change each value once"#)) {
            try json(#"{"button": "go", "label": "Go", "set": {"items[pick].count": 10, "items.0.count": 20}}"#).filled(with: data, for: .activity)
        }
        let each = try json(#"[{"each": "items", "as": "item", "do": {"button": "more", "label": "+", "add": {"item.count": 1}, "set": {"paused": "{{item.count}}"}}}]"#)
        #expect(try each.filled(with: data, for: .activity) == json(#"""
            [{"button": "more", "label": "+", "add": {"items.0.count": 1}, "set": {"paused": 1}},
             {"button": "more", "label": "+", "add": {"items.1.count": 1}, "set": {"paused": 4}}]
            """#))
    }

    @Test func effectsChangeTheDataFromItsStateBeforeThePress() throws {
        let play = try button(#"{"set": {"pausedAt": null, "playing": true}, "add": {"start": {"since": "pausedAt"}, "n": 1}, "now": {"last": 30}}"#)
        let data = try json(#"{"pausedAt": 1000, "playing": false, "start": 400, "n": 2, "last": 0}"#)
        #expect(try play.applied(to: data, at: Date(timeIntervalSince1970: 1060))
            == json(#"{"pausedAt": null, "playing": true, "start": 460, "n": 3, "last": 1090}"#))
        #expect(throws: LayoutError(#""n" would not be a finite number"#)) {
            try button(#"{"add": {"n": 1e308}}"#).applied(to: json(#"{"n": 1e308}"#), at: .now)
        }
    }

    @Test(arguments: [10, 100, 1000])
    func repeatedStepsLandOnTheDecimalsTheAgentWrote(scale: Int) throws {
        for step in [1, 2, 3, 5, 7, 25, 125] {
            for start in [0, 1, scale / 2] {
                let up = try button(#"{"add": {"n": \#(Double(step) / Double(scale))}}"#)
                let down = try button(#"{"add": {"n": \#(-Double(step) / Double(scale))}}"#)
                var data = JSONValue.object(["n": .number(Double(start) / Double(scale))])
                for (press, count) in [(up, Array(1...40)), (down, Array((0..<40).reversed()))] {
                    for count in count {
                        data = try press.applied(to: data, at: .distantPast)
                        #expect(data == .object(["n": .number(Double(start + count * step) / Double(scale))]))
                    }
                }
            }
        }
    }

    private func button(_ effects: String) throws -> Effects {
        let lockScreen = #"{"button": "go", "label": "Go", \#(effects.dropFirst())"#
        return try #require(Layout(json: Array(layoutJSON(lockScreen).utf8))
            .buttons["go"])
    }

    @Test func replacesOneValueAtADataPath() throws {
        let data = try json(#"{"items": [{"done": false}]}"#)
        #expect(try data.replacing("items.0.done", with: .bool(true)) == json(#"{"items": [{"done": true}]}"#))
        #expect(throws: LayoutError(#"data has no value at "items.1.done""#)) { try data.replacing("items.1.done", with: .bool(true)) }
        #expect(throws: LayoutError(#"data has no value at "items.00.done""#)) { try data.replacing("items.00.done", with: .bool(true)) }
    }
}
