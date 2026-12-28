import LyktaCore
import SwiftUI
import WidgetKit

struct WidgetExampleView: View {
    let example: WidgetExample
    let model: Model

    var body: some View {
        List {
            Section {
                ForEach(example.families, id: \.self) { family in
                    FittedWidget(layout: example.layout, family: family)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .listRowInsets(.horizontal, 0)
                        .listRowBackground(Color.clear)
                }
            } footer: {
                Text("Add the Lykta widget to your Home Screen or Lock Screen and choose “\(example.request.title)”.")
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle(example.request.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            ExampleActions(error: model.problem) {
                ActionButton(title: "Send Widget", systemImage: "square.and.arrow.up.on.square", working: "Sending…", done: "Sent") {
                    await model.send(example)
                }
                .mainAction(isReady: model.phase.isReady)
            }
        }
    }
}

private struct FittedWidget: View {
    let layout: WidgetLayout
    let family: WidgetLayout.Family

    var body: some View {
        let size = WidgetPreview.size(of: family)
        GeometryReader { geometry in
            WidgetPreview(layout: layout, family: family)
                .scaleEffect(geometry.size.width / size.width)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .frame(maxWidth: size.width)
    }
}
