import SwiftUI
import UIKit

struct HandoffView: View {
    let model: Model
    let handoff: Model.Handoff
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch handoff.state {
            case .opening:
                DelayedProgress()
            case .opened:
                Color.clear
                    .task(id: scenePhase) {
                        guard scenePhase == .active, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                        model.leaveHandoff()
                    }
            case .away:
                Color.clear
            case .failed:
                ContentUnavailableView {
                    Label("Couldn’t Open Link", systemImage: "link")
                } description: {
                    Text(handoff.link.absoluteString)
                        .lineLimit(3)
                        .textSelection(.enabled)
                } actions: {
                    Button("Try Again") { model.retryHandoff() }
                        .buttonStyle(.borderedProminent)
                    ActionButton(title: "Copy Link", systemImage: "doc.on.doc", working: "Copying…", done: "Copied") {
                        UIPasteboard.general.url = handoff.link
                        return true
                    }
                    Button("Open Lykta") { model.leaveHandoff() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: handoff) {
            await model.openHandoff()
        }
    }
}

struct DelayedProgress: View {
    @State private var isShown = false

    var body: some View {
        ProgressView()
            .opacity(isShown ? 1 : 0)
            .onAppear { withAnimation(.easeIn.delay(1)) { isShown = true } }
    }
}
