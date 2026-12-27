public struct Presses: Sendable {
    struct Result: Sendable {
        let button: String
        let presentation: Step
        let patches: [Patch]
        let cost: Int

        init(button: String, presentation: Step, patches: [Patch], shownTimes occurrences: Int) {
            self.button = button
            self.presentation = presentation
            self.patches = patches
            cost = occurrences * patches.reduce(Presses.buttonCost) { $0 + $1.cost }
        }
    }

    public static let since = Layout.introduced["node.pressed"]!
    static let maximumButtons = 16
    static let maximumCost = 560
    private static let buttonCost = 7

    let results: [Result]
    private let late: [String: [Late]]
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
        let islandButtons = Set(layout.regions.filter { $0.path != Layout.lockScreenPath }.flatMap { $0.root?.shown.compactMap(\.buttonName) ?? [] })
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
                    guard let old, let new else { continue }
                    let occurrences = old.shown.count { $0.buttonName == button }
                    if occurrences == 0 {
                        if path != Layout.lockScreenPath, islandButtons.contains(button), old != new,
                           case .shown = old.change(to: new, at: path) {
                            late[button, default: []].append(Late(.region, at: path))
                        }
                        continue
                    }
                    let isCovered = path != Layout.lockScreenPath || layout.background?.isOpaque == true && layout.background == next.layout?.background
                    switch old.change(to: new, at: path) {
                    case .none: break
                    case .shown where !isCovered: late[button, default: []].append(Late(.background))
                    case .shown where old.stackedControls.contains(.button(button)): late[button, default: []].append(Late(.stacked))
                    case let .shown(replacements):
                        let patches = replacements.map { Patch(path: $0.path, old: $0.old, new: $0.new, in: filled) }
                        found.append(Result(button: button, presentation: path[0], patches: patches, shownTimes: occurrences))
                    case let .controls(path, _): late[button, default: []].append(Late(.controls, at: path))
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
        var costs = layout.regions.reduce(into: [Step: Int]()) { $0[$1.path[0], default: 0] += $1.root?.drawingCost ?? 0 }
        var drawn: [Result] = []
        for result in results {
            costs[result.presentation, default: 0] += result.cost
            if costs[result.presentation]! <= Self.maximumCost {
                drawn.append(result)
            } else {
                late[result.button, default: []].append(Late(.large, at: result.patches.max { $0.cost < $1.cost }!.path))
            }
        }
        self.init(showing: shown, revision: revision, results: drawn, late: late)
    }

    private init(showing shown: JSONValue, revision: Int, results: [Result], late: [String: [Late]]) {
        self.shown = shown
        self.revision = revision
        self.results = results
        self.late = late
    }

    public var count: Int { results.count }

    public func warnings(showing count: Int) -> [String] {
        Late.warnings(for: results.dropFirst(count).reduce(into: late) { $0[$1.button, default: []].append(Late(.crammed)) })
    }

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
        let layers = new.earlyLayers(replacing: old)
        cost = 2 * (layers.covers + layers.pictures * new.drawingCost + old.drawingCost)
    }
}

private struct Late: Hashable, Sendable {
    enum Cause: Hashable, Sendable {
        case background, region, moves, controls, stacked, spills, large, crowded, crammed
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
        case .background: "\(late), because only an opaque background that stays the same can cover the old value. Set the layout's background to a fixed color, such as \"#101418\"."
        case .region: "For \(names), \(does("change")) after the gateway answers. Put the value and button in the same expanded region for feedback at the touch."
        case .moves: "\(late), because \(does("change")) size or place. Give it a frame with width and height, or one line of text a frame with width and lineLimit 1."
        case .controls: "\(late), because \(does("replace")) controls. Keep the same controls there and change only how they look. For on and off, use one button whose set swaps two opposite values, or a toggle."
        case .stacked: "\(late), because another control can lie over \(buttons.count == 1 ? "it" : "them"). Keep controls side by side, without zstack, overlay, offset, scale or negative spacing."
        case .spills: "\(late), because \(does("draw")) outside its frame with shadow, offset, rotation, scale or blur. Remove that, or clip the node around it."
        case .large: "\(late), because \(places) \(paths.count == 1 ? "is" : "are") too much to draw ahead. Keep the values a press changes in small nodes outside zstack and viewThatFits, and use few charts and gauges."
        case .crowded: "\(late), because only \(Presses.maximumButtons) buttons with set or add are drawn ahead."
        case .crammed: "\(late), because the content leaves too little room within Apple's 4 KB and Lykta's \(Layout.maximumBytes / 1024) KB limits. Shorten the layout or its data."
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
    public func earlyLayers(replacing old: Node) -> (covers: Int, pictures: Int) {
        texts == old.texts ? (0, 1) : (2, shown.count > 4 ? 1 : 2)
    }

    public var strokeOverflow: Double {
        shown.reduce(0) { if case let .shape(shape) = $1.content, shape.stroke != nil { max($0, shape.lineWidth / 2) } else { $0 } }
    }

    fileprivate var drawingCost: Int {
        shown.reduce(2) { cost, node in
            switch node.content {
            case let .svg(drawing): cost + 2 + drawing.items.drawn
            case let .chart(chart): cost + 15 + chart.marks.count
            case .gauge: cost + 10
            case .button, .toggle, .link, .progress: cost + 4
            default: cost + 2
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

private extension [Drawing.Item] {
    var drawn: Int {
        reduce(0) { if case let .group(items) = $1.shape { $0 + 1 + items.drawn } else { $0 + 1 } }
    }
}

private enum Control: Hashable {
    case button(String)
    case toggle(String, isOn: Bool)
    case link(String)
}

private struct FixedSize: Equatable {
    let width, height: Double
    let around: [Modifier]
}

private struct Replacement {
    let path: Path
    let old: Node
    let new: Node
}

private enum Change {
    case none
    case shown([Replacement])
    case controls(Path, moves: Bool)
    case late(Late)

    static func joined(_ changes: [Change]) -> Change {
        var replacements: [Replacement] = []
        var controls: (path: Path, moves: Bool)?
        var late: Late?
        for change in changes {
            switch change {
            case .none: break
            case let .shown(shown): replacements += shown
            case let .controls(path, moves): controls = (controls?.path ?? path, moves || controls?.moves == true)
            case let .late(reason): late = late ?? reason
            }
        }
        if let controls, controls.moves || late != nil { return .controls(controls.path, moves: true) }
        if let late { return .late(late) }
        return replacements.isEmpty ? controls.map { .controls($0.path, moves: false) } ?? .none : .shown(replacements)
    }
}

private extension Node {
    enum Inside {
        case same
        case children([Replacement])
        case repainted
        case controls(Path, moves: Bool)
        case late(Late)

        init(_ change: Change, isOpen: Bool = true) {
            self = switch change {
            case .none: .same
            case let .shown(replacements): isOpen ? .children(replacements) : .repainted
            case let .controls(path, moves): .controls(path, moves: moves)
            case let .late(reason): .late(reason)
            }
        }
    }

    var buttonName: String? {
        if case let .button(name, _, _, _) = content { name } else { nil }
    }

    var control: Control? {
        switch content {
        case let .button(name, _, _, _): .button(name)
        case let .toggle(path, isOn, _, _): .toggle(path, isOn: isOn)
        case let .link(url, _): .link(url.absoluteString)
        default: nil
        }
    }

    var controls: [Control] { shown.compactMap(\.control) }

    var stackedControls: Set<Control> {
        let parts = (content.visible + Self.overlays(modifiers)).filter { !$0.controls.isEmpty }
        let isLayered = content.stacksItsChildren || Self.overlays(modifiers).contains { !$0.controls.isEmpty }
        if parts.count + (control == nil ? 0 : 1) > 1, isLayered || parts.contains(where: \.movesControls) { return Set(controls) }
        return parts.reduce(into: []) { $0.formUnion($1.stackedControls) }
    }

    private var movesControls: Bool {
        !controls.isEmpty && (modifiers.contains(where: \.isMove) || (content.visible + Self.overlays(modifiers)).contains(where: \.movesControls))
    }

    var spills: Bool {
        modifiers.reduce(content.visible.contains(where: \.spills)) { spills, modifier in
            if case let .overlay(node) = modifier { spills || node.spills } else { !modifier.isClip && (spills || modifier.role == .spill) }
        }
    }

    var fixedSize: FixedSize? {
        let around = modifiers.filter { $0.role == .layout }
        for (index, modifier) in around.enumerated().reversed() {
            if case let .frame(frame) = modifier, let width = frame.width, let height = frame.height {
                return FixedSize(width: width, height: height, around: Array(around[(index + 1)...]))
            }
        }
        let inner: Node? = switch content {
        case let .conditional(.value(holds), then, otherwise): holds ? then : otherwise
        case let .button(_, label, style, _) where !style.isBordered: label
        case let .link(_, label): label
        default: nil
        }
        return inner?.fixedSize.map { FixedSize(width: $0.width, height: $0.height, around: $0.around + around) }
    }

    func change(to new: Node, at path: Path, isConstrained: Bool = true) -> Change {
        let before = modifiers.filter { $0.role != .unseen }, after = new.modifiers.filter { $0.role != .unseen }
        let isWide = hasFixedWidth(isConstrained: isConstrained), isBox = isWide && hasFixedHeight
        let keepsFrame = fixedSize != nil && fixedSize == new.fixedSize
        func isEqual(_ role: Modifier.Role) -> Bool { before.filter { $0.role == role } == after.filter { $0.role == role } }
        func late(_ cause: Late.Cause, at place: Path = path) -> Change {
            controls == new.controls ? .late(Late(cause, at: place)) : .controls(path, moves: !keepsFrame)
        }
        func redrawn() -> Change {
            spills || new.spills || controls != new.controls ? late(.spills) : .shown([Replacement(path: path, old: self, new: new)])
        }

        guard isEqual(.layout) else { return late(.moves) }
        switch inside(new, at: path, isWide: isWide, isConstrained: constrainsContent(isConstrained)) {
        case let .controls(path, moves): return .controls(path, moves: moves && !keepsFrame)
        case .same where before == after: return .none
        case let .children(replacements) where before == after && isTransparent(before): return .shown(replacements)
        case let .late(reason) where reason.cause == .moves: return isBox && controls.isEmpty && new.controls.isEmpty ? redrawn() : late(.moves, at: reason.path)
        case let .late(reason): return spills || new.spills ? late(reason.cause, at: reason.path) : redrawn()
        case .same, .children, .repainted:
            let keepsSize = isEqual(.type) && (isEqual(.weight) || isWide && isLine && new.isLine) || isBox && controls.isEmpty
            return keepsSize ? redrawn() : late(.moves)
        }
    }

    private func isTransparent(_ modifiers: [Modifier]) -> Bool {
        let afterClip = modifiers.drop { !$0.isClip }
        return modifiers.allSatisfy { $0.role != .group && $0.role != .spill } && afterClip.allSatisfy { $0.role != .layout }
    }

    private func inside(_ new: Node, at path: Path, isWide: Bool, isConstrained: Bool) -> Inside {
        func child(_ old: Node, _ new: Node, _ steps: Step...) -> Change { old.change(to: new, at: path + steps, isConstrained: isConstrained) }
        func children(_ old: [Node], _ new: [Node], _ steps: Step..., measuresContent: Bool = false) -> Change {
            guard old.count == new.count else { return .late(Late(.moves, at: path)) }
            return .joined(zip(old, new).enumerated().map {
                $1.0.change(to: $1.1, at: path + steps + [.index($0)], isConstrained: isConstrained && !measuresContent)
            })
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
            return Inside(children(old, new, "viewThatFits", measuresContent: true), isOpen: false)
        case let (.grid(old, alignment, horizontal, vertical), .grid(new, newAlignment, newHorizontal, newVertical))
            where alignment == newAlignment && horizontal == newHorizontal && vertical == newVertical && old.count == new.count:
            return Inside(.joined(old.indices.map { children(old[$0], new[$0], "grid", .index($0), measuresContent: true) }))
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
            return wasOn == isOn ? Inside(child(old, new, "label"), isOpen: false) : .controls(path, moves: old != new)
        case let (.text(old), .text(new)):
            return old == new ? .same : isWide && isLine || hasSameWidth(old, new) ? .repainted : .late(Late(.moves, at: path))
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

    private var isLine: Bool {
        modifiers.contains(.lineLimit(1)) && !modifiers.contains { if case .minimumScaleFactor = $0 { true } else { false } }
    }

    private func hasSameWidth(_ old: String, _ new: String) -> Bool {
        old.count == new.count && modifiers.contains(.monospacedDigit(true))
            && zip(old, new).allSatisfy { $0 == $1 || $0.isASCII && $1.isASCII && $0.isNumber && $1.isNumber }
    }

    private var hasFixedHeight: Bool {
        modifiers.contains { if case let .frame(frame) = $0 { frame.height != nil } else { false } }
    }

    private func hasFixedWidth(isConstrained: Bool) -> Bool {
        var isConstrained = isConstrained
        for modifier in modifiers.reversed() {
            if case let .frame(frame) = modifier, frame.width != nil || frame.maxWidth == .infinity && isConstrained { return true }
            if modifier.hugsWidth { isConstrained = false }
        }
        return false
    }

    private func constrainsContent(_ isConstrained: Bool) -> Bool {
        modifiers.reversed().reduce(isConstrained) { isConstrained, modifier in
            if case let .frame(frame) = modifier, frame.width != nil { return true }
            return isConstrained && !modifier.hugsWidth
        }
    }
}

private extension Node.Content {
    var visible: [Node] {
        if case let .conditional(.value(holds), then, otherwise) = self { [holds ? then : otherwise].compactMap(\.self) } else { children }
    }

    var stacksItsChildren: Bool {
        switch self {
        case .zstack: true
        case let .hstack(_, _, spacing), let .vstack(_, _, spacing): spacing ?? 0 < 0
        case let .grid(_, _, horizontal, vertical): min(horizontal ?? 0, vertical ?? 0) < 0
        default: false
        }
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
        case .foreground, .tint, .underline, .strikethrough, .symbolRenderingMode, .background(.color), .clip: .paint
        case .background, .opacity, .overlay, .grayscale, .saturation, .brightness, .privacySensitive: .group
        case .shadow, .offset, .rotation, .scale, .blur: .spill
        case .contentTransition, .transition, .animation, .id, .accessibilityLabel: .unseen
        }
    }

    var isClip: Bool { if case .clip = self { true } else { false } }
    var isMove: Bool {
        switch self {
        case .offset, .rotation, .scale: true
        case let .padding(insets): min(insets.top, insets.leading, insets.bottom, insets.trailing) < 0
        default: false
        }
    }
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
