#if LYKTA_WIDGET
import AppIntents
import LyktaCore
import SwiftUI

private struct PressableRoot: View {
    let node: Node?
    let activity: UUID?
    let isStale: Bool
    let revision: Int?
    let card: ColorValue?
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        Root(node: node, target: isDimmed ? nil : activity.map(Action.Target.activity), isStale: isStale)
            .environment(\.earlyButtons, isDimmed || card == nil || activity == nil ? [] : node?.pressedButtons ?? [])
            .environment(\.earlyRevision, revision)
            .overlayPreferenceValue(PressPlaces.self, alignment: .topLeading) { places in
                if let card, let activity {
                    PressLayer(places: places, activity: activity, revision: revision, card: card)
                }
            }
    }
}

struct LockScreenRoot: View {
    let layout: LyktaCore.Layout
    let activity: UUID?
    let isStale: Bool
    @Environment(\.isLuminanceReduced) private var isDimmed
    @Environment(\.isActivityFullscreen) private var isFullscreen

    var body: some View {
        let card = isDimmed || isFullscreen || layout.background?.isOpaque != true ? nil : layout.background
        PressableRoot(node: layout.lockScreen, activity: activity, isStale: isStale, revision: layout.revision, card: card)
            .background { card?.value.padding(-300) }
    }
}

struct ExpandedRoot: View {
    let node: Node?
    let activity: UUID
    let isStale: Bool
    let revision: Int?
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        if !isDimmed {
            PressableRoot(node: node, activity: activity, isStale: isStale, revision: revision, card: .named(.black))
        }
    }
}

private struct PressPlaces: PreferenceKey {
    struct Button {
        let name: String
        let spoken: Text
        let anchor: Anchor<CGRect>
    }

    struct Value {
        var buttons: [Button] = []
        var patches: [Patch] = []
    }

    struct Patch {
        let node: Node
        let environment: EnvironmentValues
        let anchor: Anchor<CGRect>
        var behind: [ColorValue] = []
        var clips: [Clip] = []
    }

    struct Clip {
        let shape: AnyShape
        let anchor: Anchor<CGRect>
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.buttons += next.buttons
        value.patches += next.patches
    }
}

private struct PressLayer: View {
    let places: PressPlaces.Value
    let activity: UUID
    let revision: Int?
    let card: ColorValue

    var body: some View {
        GeometryReader { proxy in
            ForEach(places.buttons.indices, id: \.self) { index in
                let button = places.buttons[index]
                let frame = proxy[button.anchor]
                Toggle(isOn: false, intent: ButtonIntent(activity: activity, button: button.name)) { button.spoken }
                    .toggleStyle(EarlyStyle(size: frame.size, patches: patches(for: button.name, in: proxy, from: frame.origin)))
                    .accessibilityLabel(button.spoken)
                    .accessibilityRemoveTraits(.isToggle)
                    .accessibilityAddTraits(.isButton)
                    .offset(x: frame.minX, y: frame.minY)
                    .id("\(revision ?? 0) \(index)")
                    .transition(.identity)
            }
        }
    }

    private func patches(for button: String, in proxy: GeometryProxy, from origin: CGPoint) -> [EarlyStyle.Patch] {
        places.patches.compactMap { place in
            place.node.pressed[button].map { pressed in
                let frame = proxy[place.anchor]
                let covering = place.behind.firstIndex(where: \.isOpaque).map { place.behind[...$0] } ?? place.behind + [card]
                return EarlyStyle.Patch(shown: place.node, pressed: pressed, environment: place.environment, behind: covering.map(\.value),
                                        clip: clip(of: frame, by: place.clips.map { $0.shape.path(in: proxy[$0.anchor]) }),
                                        frame: frame.offsetBy(dx: -origin.x, dy: -origin.y))
            }
        }
    }

    private func clip(of frame: CGRect, by outlines: [Path]) -> Path? {
        let corners = [frame.minX, frame.maxX].flatMap { x in [frame.minY, frame.maxY].map { CGPoint(x: x, y: $0) } }
        let cutting = outlines.filter { outline in !corners.allSatisfy { outline.contains($0) } }
        guard let first = cutting.first else { return nil }
        return cutting.dropFirst().reduce(first) { $0.intersection($1) }.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }
}

private struct EarlyStyle: ToggleStyle {
    struct Patch {
        let shown: Node
        let pressed: Node
        let environment: EnvironmentValues
        let behind: [Color]
        let clip: Path?
        let frame: CGRect

        var overflow: Double { max(shown.strokeOverflow, pressed.strokeOverflow) }
    }

    private static let expiry = 1.8

    let size: CGSize
    let patches: [Patch]

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            Color.clear.frame(width: size.width, height: size.height).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(patches.indices, id: \.self) { index in
                    let patch = patches[index]
                    let layers = patch.pressed.earlyLayers(replacing: patch.shown)
                    ForEach(0..<layers.covers, id: \.self) { _ in layer(patch, showing: nil, isOn: isOn, appears: 0, leaves: Self.expiry) }
                    ForEach(0..<layers.pictures, id: \.self) { _ in layer(patch, showing: patch.pressed, isOn: isOn, appears: 0, leaves: Self.expiry) }
                    layer(patch, showing: patch.shown, isOn: isOn, appears: Self.expiry, leaves: 0)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func layer(_ patch: Patch, showing node: Node?, isOn: Bool, appears: Double, leaves: Double) -> some View {
        clipped(ZStack {
            ForEach(patch.behind.indices.reversed(), id: \.self) { patch.behind[$0] }.padding(-patch.overflow)
            if let node {
                NodeView(node)
                    .environment(\.actionTarget, nil)
                    .environment(\.earlyButtons, [])
                    .environment(\.self, patch.environment)
            }
        }.frame(width: patch.frame.width, height: patch.frame.height), to: patch.clip)
        .compositingGroup()
        .opacity(isOn ? 1 : 0)
        .animation(.linear(duration: 0.01).delay(isOn ? appears : leaves), value: isOn)
        .offset(x: patch.frame.minX, y: patch.frame.minY)
    }

    @ViewBuilder private func clipped(_ view: some View, to clip: Path?) -> some View {
        if let clip { view.clipShape(clip) } else { view }
    }
}

extension EnvironmentValues {
    @Entry var earlyButtons: Set<String> = []
    @Entry var earlyRevision: Int?
}

extension View {
    func early(_ node: Node) -> some View {
        modifier(EarlyPlace(node: node))
    }

    func steady(_ node: Node) -> some View {
        modifier(SteadyPlace(node: node))
    }

    func early(button: String, spoken: Text) -> some View {
        transformAnchorPreference(key: PressPlaces.self, value: .bounds) { $0.buttons.append(.init(name: button, spoken: spoken, anchor: $1)) }
    }
}

private struct EarlyPlace: ViewModifier {
    let node: Node
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content
            .transformAnchorPreference(key: PressPlaces.self, value: .bounds) { places, anchor in
                for index in places.patches.indices {
                    places.patches[index].behind += node.modifiers.compactMap(\.plainBackground)
                    places.patches[index].clips += node.modifiers.compactMap(\.outline).map { .init(shape: $0, anchor: anchor) }
                }
                if !node.pressed.isEmpty, !environment.earlyButtons.isEmpty {
                    places.patches.append(.init(node: node, environment: environment, anchor: anchor))
                }
            }
            .id(node.pressed.isEmpty ? nil : environment.earlyRevision)
    }
}

private struct SteadyPlace: ViewModifier {
    let node: Node
    @Environment(\.earlyRevision) private var revision

    func body(content: Content) -> some View {
        if node.pressed.isEmpty, node.modifiers.contains(where: \.isTransition) {
            content
        } else {
            content.transition(revision == nil ? .opacity : .identity)
        }
    }
}

private extension Modifier {
    var isTransition: Bool {
        if case .transition = self { true } else { false }
    }

    var plainBackground: ColorValue? {
        if case let .background(.color(color)) = self { color } else { nil }
    }

    var outline: AnyShape? {
        if case let .clip(clip) = self { clip.shape } else { nil }
    }
}
#endif
