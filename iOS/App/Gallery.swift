import LyktaCore
import SwiftUI

struct Gallery: View {
    struct Route: Hashable {}

    fileprivate static let spacing: CGFloat = 12
    private static let cardShape = RoundedRectangle(cornerRadius: 26)

    let model: Model
    @Namespace private var transition

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.spacing) {
                Heading("Live Activities")
                ForEach(model.examples) { example in
                    GalleryCard(route: .activity(example.id), shape: Self.cardShape, transition: transition) {
                        LockScreenCard(state: example.preview, activity: nil, isStale: false)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .background(example.preview.layout?.background?.value ?? Color(.secondarySystemGroupedBackground))
                            .clipShape(Self.cardShape)
                    }
                    .accessibilityLabel(example.request.title)
                }
                Heading("Widgets")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: WidgetLayout.Family.systemSmall.size.width), spacing: Self.spacing, alignment: .leading)],
                          alignment: .leading, spacing: Self.spacing) {
                    ForEach(model.widgetExamples) { example in
                        GalleryCard(route: .widget(example.id), shape: WidgetPreview.shape, transition: transition) {
                            WidgetPreview(layout: example.layout, family: example.families[0])
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .accessibilityLabel(example.request.title)
                    }
                }
                Heading("Notifications")
                ForEach(model.notificationExamples) { example in
                    GalleryCard(route: .notification(example.id), shape: Self.cardShape, transition: transition) {
                        NotificationBanner(example: example)
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: Self.cardShape)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .contentMargins(.vertical, Self.spacing, for: .scrollContent)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Examples")
        .navigationDestination(for: ExampleRoute.self) { route in
            destination(route)
                .navigationTransition(.zoom(sourceID: route, in: transition))
        }
    }

    @ViewBuilder private func destination(_ route: ExampleRoute) -> some View {
        switch route {
        case let .activity(id):
            if let example = model.examples.first(where: { $0.id == id }) { ExampleView(example: example, model: model) }
        case let .widget(id):
            if let example = model.widgetExamples.first(where: { $0.id == id }) { WidgetExampleView(example: example, model: model) }
        case let .notification(id):
            if let example = model.notificationExamples.first(where: { $0.id == id }) { NotificationExampleView(example: example, model: model) }
        }
    }
}

private struct Heading: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .padding(.top, Gallery.spacing)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct GalleryCard<Content: View>: View {
    let route: ExampleRoute
    let shape: RoundedRectangle
    let transition: Namespace.ID
    @ViewBuilder let content: Content

    var body: some View {
        NavigationLink(value: route) {
            content.contentShape(shape)
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: route, in: transition) { $0.clipShape(shape) }
    }
}

#if DEBUG
struct BundledExamples: PreviewModifier {
    static func makeSharedContext() async -> Model {
        let model = Model.preview(.ready)
        await model.loadExamples()
        return model
    }

    func body(content: Content, context: Model) -> some View {
        content.environment(context)
    }
}

#Preview("Examples", traits: .modifier(BundledExamples())) {
    @Previewable @Environment(Model.self) var model
    NavigationStack {
        Gallery(model: model)
    }
}
#endif
