public struct Presses: Sendable {
    struct Result: Sendable {
        let button: String
        let patches: [Patch]
        let cost: Int

        init(button: String, patches: [Patch]) {
            self.button = button
            self.patches = patches
            cost = patches.reduce(0) { $0 + $1.cost }
        }
    }

    public static let since = Layout.introduced["node.pressed"]!
    static let maximumButtons = 16
    static let maximumCost = 256

    public let warnings: [String]
    let results: [Result]
    private let shown: JSONValue
    private let revision: Int

    public init(on state: LyktaActivity.ContentState, template: JSONValue, data: JSONValue, revision: Int,
                refusal: (LyktaActivity.ContentState) throws -> String?) throws {
        let prepared = try PreparedParts(template, saved: [:], for: .activity)
        let shown = try prepared.filled(with: data)
        guard let layout = state.layout else {
            self.init(showing: shown, revision: revision, results: [], late: [:])
            return
        }
        var results: [Result] = []
        var late: [String: [Late]] = [:]
        var foreseen = 0
        for (button, effects) in layout.buttons.sorted(by: { $0.key < $1.key }) {
            do {
                guard let changed = try effects.foreseen(in: data) else { continue }
                foreseen += 1
                guard foreseen <= Self.maximumButtons else {
                    late[button] = [Late(.crowded)]
                    continue
                }
                let filled = try prepared.filled(with: changed)
                guard filled != shown else { continue }
                let next = try LyktaActivity.ContentState(title: state.title, layout: filled.json)
                var found: [Result] = []
                for ((path, old), (_, new)) in zip(layout.regions, next.layout?.regions ?? []) {
                    guard let old, let new, old.shown.contains(where: { $0.isButton(button) }) else { continue }
                    switch old.change(to: new, at: path) {
                    case .none: break
                    case .shown where path == Layout.lockScreenPath && layout.background?.isOpaque != true: late[button, default: []].append(Late(.background))
                    case let .shown(replacements):
                        found.append(Result(button: button, patches: replacements.map { Patch(path: $0.path, old: $0.old, new: $0.new, in: filled) }))
                    case let .controls(path): late[button, default: []].append(Late(.controls, at: path))
                    case let .late(reason): late[button, default: []].append(reason)
                    }
                }
                guard !found.isEmpty else { continue }
                if let refusal = try refusal(next) { late[button, default: []].append(Late(.refused(refusal))) } else { results += found }
            } catch let error as LayoutError {
                late[button] = [Late(.refused(error.description))]
            }
        }
        results.sort { ($0.cost, $0.button) < ($1.cost, $1.button) }
        var cost = 0
        let drawn = results.prefix { cost += $0.cost; return cost <= Self.maximumCost }
        for result in results.dropFirst(drawn.count) {
            late[result.button, default: []].append(Late(.large, at: result.patches.max { $0.cost < $1.cost }!.path))
        }
        self.init(showing: shown, revision: revision, results: Array(drawn), late: late)
    }

    private init(showing shown: JSONValue, revision: Int, results: [Result], late: [String: [Late]]) {
        self.shown = shown
        self.revision = revision
        self.results = results
        warnings = Late.warnings(for: late)
    }

    public var count: Int { results.count }

    func layout(showing count: Int) -> JSONValue {
        let marked = results.prefix(count).reduce(shown) { layout, result in
            result.patches.reduce(layout) { $0.marking($1.path[...], button: result.button, node: $1.node) }
        }
        guard case var .object(fields) = marked else { preconditionFailure("a decoded layout is an object") }
        fields["revision"] = .number(Double(revision))
        return .object(fields)
    }
}

struct Patch: Sendable {
    let path: Path
    let node: JSONValue
    let cost: Int

    init(path: Path, old: Node, new: Node, in layout: JSONValue) {
        self.path = path
        node = layout.node(at: path)
        cost = new.copies(replacing: old) * new.drawingCost
    }
}

private struct Late: Hashable, Sendable {
    enum Cause: Hashable, Sendable {
        case background, moves, controls, spills, large, crowded
        case refused(String)
    }

    let cause: Cause
    let path: Path

    init(_ cause: Cause, at path: Path = []) {
        self.cause = cause
        self.path = path
    }

    static func warnings(for late: [String: [Late]]) -> [String] {
        struct Group: Hashable {
            let cause: Cause
            let buttons: [String]
        }
        let buttons = Dictionary(late.flatMap { button, reasons in reasons.map { ($0, Set([button])) } }) { $0.union($1) }
        let groups = Dictionary(grouping: buttons.keys) { Group(cause: $0.cause, buttons: buttons[$0]!.sorted()) }
        return groups.map { $0.cause.warning(for: $0.buttons, at: $1.map(\.path.text).sorted()) }.sorted()
    }
}

private extension Late.Cause {
    func warning(for buttons: [String], at paths: [String]) -> String {
        let (names, shows) = buttons.count == 1 ? ("Button \(buttons[0])", "shows its result") : ("Buttons \(buttons.joined(separator: ", "))", "show their results")
        let late = "\(names) \(shows) about a second after the press instead of at once"
        let places = paths.joined(separator: " and ")
        func does(_ verb: String) -> String { paths.count == 1 ? "\(places) \(verb)s" : "\(places) \(verb)" }
        return switch self {
        case .background: "\(late), because only an opaque background can cover the old value. Set the layout's background, such as \"#101418\"."
        case .moves: "\(late), because \(does("change")) size or place. Give it a frame with width and height, or one line of text a frame with width and lineLimit 1."
        case .controls: "\(late), because \(does("replace")) controls. Keep the same controls there and change only how they look, or use a toggle for an on/off value."
        case .spills: "\(late), because \(does("draw")) outside its frame with offset, rotation, scale or blur. Put it in a node with a frame that has width and height."
        case .large: "\(late), because \(places) \(paths.count == 1 ? "is" : "are") too much to draw ahead. Keep the values a press changes in small nodes outside zstack and viewThatFits."
        case .crowded: "\(late), because only \(Presses.maximumButtons) buttons with set or add are drawn ahead."
        case let .refused(reason): "\(names) would be refused when pressed now: \(reason)"
        }
    }
}

typealias Path = [Step]

enum Step: Hashable, Sendable, ExpressibleByStringLiteral {
    case key(String)
    case index(Int)

    init(stringLiteral key: String) { self = .key(key) }
}

extension Path {
    var text: String {
        reduce("") { path, step in
            switch step {
            case let .index(index): "\(path)[\(index)]"
            case let .key(key): path.isEmpty ? key : "\(path).\(key)"
            }
        }
    }
}

private extension Layout {
    static let lockScreenPath: Path = ["lockScreen"]

    var regions: [(path: Path, root: Node?)] {
        [(Self.lockScreenPath, lockScreen), (["expanded", "leading"], expanded?.leading), (["expanded", "center"], expanded?.center),
         (["expanded", "trailing"], expanded?.trailing), (["expanded", "bottom"], expanded?.bottom)]
    }
}

extension ColorValue {
    public var isOpaque: Bool {
        switch self {
        case let .named(name): name != .clear
        case let .rgb(_, _, _, opacity): opacity == 1
        }
    }
}

extension Node {
    public func copies(replacing old: Node) -> Int {
        texts == old.texts ? 1 : max(1, min(4, 8 / shown.count))
    }

    public var strokeOverflow: Double {
        shown.reduce(0) { if case let .shape(shape) = $1.content, shape.stroke != nil { max($0, shape.lineWidth / 2) } else { $0 } }
    }

    fileprivate var drawingCost: Int {
        shown.reduce(2) { cost, node in
            switch node.content {
            case let .svg(drawing): cost + 1 + drawing.items.count
            case let .chart(chart): cost + 1 + chart.marks.count
            case .button, .toggle, .link, .gauge: cost + 4
            default: cost + 1
            }
        }
    }

    private var texts: [Content] {
        shown.map(\.content).filter {
            switch $0 {
            case .text, .concat, .timer, .date: true
            default: false
            }
        }
    }
}

private struct Replacement {
    let path: Path
    let old: Node
    let new: Node
}

private enum Change {
    case none
    case shown([Replacement])
    case controls(Path)
    case late(Late)

    static func joined(_ changes: [Change]) -> Change {
        var replacements: [Replacement] = []
        var controls: Path?
        var late: Late?
        for change in changes {
            switch change {
            case .none: break
            case let .shown(shown): replacements += shown
            case let .controls(path): controls = controls ?? path
            case let .late(reason): late = late ?? reason
            }
        }
        if let late { return controls.map { .controls($0) } ?? .late(late) }
        return replacements.isEmpty ? controls.map { .controls($0) } ?? .none : .shown(replacements)
    }
}

private extension Node {
    enum Inside {
        case same
        case children([Replacement])
        case repainted
        case controls(Path)
        case late(Late)

        init(_ change: Change, isOpen: Bool = true) {
            self = switch change {
            case .none: .same
            case let .shown(replacements): isOpen ? .children(replacements) : .repainted
            case let .controls(path): .controls(path)
            case let .late(reason): .late(reason)
            }
        }
    }

    enum Side { case width, height }

    func isButton(_ name: String) -> Bool {
        if case .button(name, _, _, _) = content { true } else { false }
    }

    var controls: [String] {
        shown.compactMap {
            switch $0.content {
            case let .button(name, _, _, _): "button \(name)"
            case let .toggle(path, _, _, _): "toggle \(path)"
            case let .link(url, _): "link \(url)"
            default: nil
            }
        }
    }

    var spills: Bool {
        if modifiers.contains(where: { $0.role == .spill }) { return true }
        guard !(isFixed(.width) && isFixed(.height)), !modifiers.contains(where: \.isClip) else { return false }
        return content.visible.contains(where: \.spills)
    }

    func change(to new: Node, at path: Path) -> Change {
        let before = modifiers.filter { $0.role != .unseen }, after = new.modifiers.filter { $0.role != .unseen }
        let isBox = isFixed(.width) && isFixed(.height)
        func isEqual(_ role: Modifier.Role) -> Bool { before.filter { $0.role == role } == after.filter { $0.role == role } }
        func late(_ cause: Late.Cause, at place: Path = path) -> Change { controls == new.controls ? .late(Late(cause, at: place)) : .controls(path) }
        func redrawn() -> Change {
            spills || new.spills || controls != new.controls ? late(.spills) : .shown([Replacement(path: path, old: self, new: new)])
        }

        guard isEqual(.layout) else { return late(.moves) }
        switch inside(new, at: path) {
        case let .controls(path): return .controls(path)
        case .same where before == after: return .none
        case let .children(replacements) where before == after && isTransparent(before): return .shown(replacements)
        case let .late(reason) where reason.cause == .moves: return isBox && controls.isEmpty && new.controls.isEmpty ? redrawn() : late(.moves, at: reason.path)
        case let .late(reason): return spills || new.spills ? late(reason.cause, at: reason.path) : redrawn()
        case .same, .children, .repainted:
            let keepsSize = isEqual(.type) && (isEqual(.weight) || isBoundedLine && new.isBoundedLine) || isBox && controls.isEmpty
            return keepsSize ? redrawn() : late(.moves)
        }
    }

    private func isTransparent(_ modifiers: [Modifier]) -> Bool {
        let afterClip = modifiers.drop { !$0.isClip }
        return modifiers.allSatisfy { $0.role != .group && $0.role != .spill } && afterClip.allSatisfy { $0.role != .layout }
    }

    private func inside(_ new: Node, at path: Path) -> Inside {
        func child(_ old: Node, _ new: Node, _ steps: Step...) -> Change { old.change(to: new, at: path + steps) }
        func children(_ old: [Node], _ new: [Node], _ steps: Step...) -> Change {
            guard old.count == new.count else { return .late(Late(.moves, at: path)) }
            return .joined(zip(old, new).enumerated().map { $1.0.change(to: $1.1, at: path + steps + [.index($0)]) })
        }
        func optional(_ old: Node?, _ new: Node?, _ key: String) -> Change {
            switch (old, new) {
            case let (old?, new?): child(old, new, .key(key))
            case (nil, nil): .none
            default: .late(Late(.moves, at: path))
            }
        }
        func stack(_ old: [Node], _ new: [Node], _ key: Step, spacing: Double?) -> Inside {
            Inside(children(old, new, key), isOpen: spacing ?? 0 >= 0 && !old.contains { $0.modifiers.contains { $0.role == .spill } })
        }
        switch (content, new.content) {
        case let (.hstack(old, alignment, spacing), .hstack(new, newAlignment, newSpacing)) where alignment == newAlignment && spacing == newSpacing:
            return stack(old, new, "hstack", spacing: spacing)
        case let (.vstack(old, alignment, spacing), .vstack(new, newAlignment, newSpacing)) where alignment == newAlignment && spacing == newSpacing:
            return stack(old, new, "vstack", spacing: spacing)
        case let (.zstack(old, alignment), .zstack(new, newAlignment)) where alignment == newAlignment:
            return Inside(children(old, new, "zstack"), isOpen: false)
        case let (.viewThatFits(old, axis), .viewThatFits(new, newAxis)) where axis == newAxis:
            return Inside(children(old, new, "viewThatFits"), isOpen: false)
        case let (.grid(old, alignment, horizontal, vertical), .grid(new, newAlignment, newHorizontal, newVertical))
            where alignment == newAlignment && horizontal == newHorizontal && vertical == newVertical && old.count == new.count:
            return Inside(.joined(old.indices.map { children(old[$0], new[$0], "grid", .index($0)) }))
        case let (.concat(old), .concat(new)):
            return Inside(children(old, new, "concat"), isOpen: false)
        case let (.conditional(.environment(old), then, otherwise), .conditional(.environment(new), newThen, newOtherwise)) where old == new:
            return Inside(.joined([optional(then, newThen, "then"), optional(otherwise, newOtherwise, "else")]))
        case let (.conditional(.value(old), then, otherwise), .conditional(.value(new), newThen, newOtherwise)):
            return Inside(optional(old ? then : otherwise, new ? newThen : newOtherwise, old ? "then" : "else"), isOpen: old == new)
        case let (.link(url, old), .link(newURL, new)) where url == newURL:
            return Inside(child(old, new, "label"))
        case let (.button(name, old, style, _), .button(newName, new, newStyle, _)) where name == newName && style.isBordered == newStyle.isBordered:
            let label = Inside(child(old, new, "label"), isOpen: !style.isBordered)
            if case .same = label, style != newStyle { return .repainted }
            return label
        case let (.toggle(name, wasOn, old, style), .toggle(newName, isOn, new, newStyle)) where name == newName && style == newStyle:
            let label = Inside(child(old, new, "label"), isOpen: false)
            if case .same = label, wasOn != isOn { return .repainted }
            return label
        case let (.text(old), .text(new)):
            return old == new ? .same : keepsSize(from: old, to: new) ? .repainted : .late(Late(.moves, at: path))
        case let (.gauge(old), .gauge(new)) where old.style == new.style:
            let labels = Change.joined([optional(old.label, new.label, "label"), optional(old.currentValueLabel, new.currentValueLabel, "currentValueLabel"),
                                        optional(old.minimumValueLabel, new.minimumValueLabel, "minimumValueLabel"),
                                        optional(old.maximumValueLabel, new.maximumValueLabel, "maximumValueLabel")])
            if case .late = labels { return Inside(labels) }
            return old == new ? .same : .repainted
        case let (.symbol(name, _), .symbol(newName, _)) where name == newName:
            return content == new.content ? .same : .repainted
        case let (.svg(old), .svg(drawing)) where old.viewBox == drawing.viewBox && old.size == drawing.size:
            return old == drawing ? .same : .repainted
        case let (.progress(_, style), .progress(_, newStyle)) where style == newStyle:
            return content == new.content ? .same : .repainted
        case (.shape, .shape), (.chart, .chart):
            return content == new.content ? .same : .repainted
        default:
            return content == new.content ? .same : .late(Late(.moves, at: path))
        }
    }

    private var isBoundedLine: Bool {
        guard case let .text(text) = content, isFixed(.width) else { return false }
        return modifiers.contains(.lineLimit(1)) || !text.contains(where: \.isWhitespace)
    }

    private func keepsSize(from old: String, to new: String) -> Bool {
        let isSameWidth = old.count == new.count && modifiers.contains(.monospacedDigit(true))
            && zip(old, new).allSatisfy { $0 == $1 || $0.isASCII && $1.isASCII && $0.isNumber && $1.isNumber }
        return isSameWidth || isFixed(.width) && (modifiers.contains(.lineLimit(1)) || !(old + new).contains(where: \.isWhitespace))
    }

    private func isFixed(_ side: Side) -> Bool {
        modifiers.contains {
            guard case let .frame(frame) = $0 else { return false }
            return switch side {
            case .width: frame.width != nil || frame.maxWidth == .infinity && !modifiers.contains(where: \.hugsWidth)
            case .height: frame.height != nil
            }
        }
    }
}

private extension Node.Content {
    var visible: [Node] {
        if case let .conditional(.value(holds), then, otherwise) = self { [holds ? then : otherwise].compactMap(\.self) } else { children }
    }
}

private extension Node.Content.ButtonStyle {
    var isBordered: Bool { self == .bordered || self == .borderedProminent }
}

private extension Modifier {
    enum Role { case layout, type, weight, paint, group, spill, unseen }

    var role: Role {
        switch self {
        case .padding, .frame, .fixedSize, .layoutPriority: .layout
        case .font, .fontDesign, .monospacedDigit, .tracking, .lineLimit, .minimumScaleFactor, .multilineTextAlignment, .truncationMode,
             .textCase, .imageScale: .type
        case .fontWeight, .fontWidth, .bold, .italic: .weight
        case .foreground, .tint, .underline, .strikethrough, .symbolRenderingMode, .shadow, .background(.color), .clip: .paint
        case .background, .opacity, .overlay, .grayscale, .saturation, .brightness, .privacySensitive: .group
        case .offset, .rotation, .scale, .blur: .spill
        case .contentTransition, .transition, .animation, .id, .accessibilityLabel: .unseen
        }
    }

    var isClip: Bool { if case .clip = self { true } else { false } }
    var hugsWidth: Bool { if case let .fixedSize(size) = self { size != .vertical } else { false } }
}

private extension JSONValue {
    func node(at path: Path) -> JSONValue {
        path.reduce(self) { value, step in
            switch (value, step) {
            case let (.object(fields), .key(key)): fields[key]!
            case let (.array(items), .index(index)): items[index]
            default: preconditionFailure("a decoded layout has its nodes where its JSON does")
            }
        }
    }

    func marking(_ path: ArraySlice<Step>, button: String, node: JSONValue) -> JSONValue {
        switch (self, path.first) {
        case (.object(var fields), let .key(key)?):
            fields[key] = fields[key]!.marking(path.dropFirst(), button: button, node: node)
            return .object(fields)
        case (.array(var items), let .index(index)?):
            items[index] = items[index].marking(path.dropFirst(), button: button, node: node)
            return .array(items)
        default:
            var fields: [String: JSONValue] = if case let .object(fields) = self { fields } else { ["text": self] }
            var pressed: [String: JSONValue] = if case let .object(pressed) = fields["pressed"] { pressed } else { [:] }
            pressed[button] = node
            fields["pressed"] = .object(pressed)
            return .object(fields)
        }
    }
}
