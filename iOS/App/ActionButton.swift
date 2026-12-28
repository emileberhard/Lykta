import SwiftUI

struct ActionButton: View {
    private enum Phase { case ready, working, done }

    let title: LocalizedStringKey
    let systemImage: String
    let working: LocalizedStringKey
    let done: LocalizedStringKey
    let action: () async -> Bool
    @State private var phase = Phase.ready

    var body: some View {
        Button {
            Task {
                phase = .working
                phase = await action() ? .done : .ready
            }
        } label: {
            Label(title, systemImage: systemImage)
                .shown(phase == .ready)
                .overlay {
                    Label { Text(working) } icon: { ProgressView() }
                        .shown(phase == .working)
                    Label(done, systemImage: "checkmark")
                        .shown(phase == .done)
                }
                .animation(.easeOut(duration: 0.15), value: phase)
        }
        .disabled(phase == .working)
        .accessibilityShowsLargeContentViewer()
        .sensoryFeedback(trigger: phase) { previous, current -> SensoryFeedback? in
            guard previous == .working else { return nil }
            return current == .done ? .success : .error
        }
        .task(id: phase) {
            guard phase == .done, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            phase = .ready
        }
    }
}

struct ExampleActions<Content: View>: View {
    let error: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 12) {
            if let error {
                Problem(error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .noticeCard()
            }
            content
        }
        .animation(.easeOut(duration: 0.2), value: error)
        .onChange(of: error) { _, error in
            if let error { AccessibilityNotification.Announcement(error).post() }
        }
    }
}

extension View {
    func noticeCard() -> some View {
        font(.subheadline)
            .padding(14)
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
            .padding(.horizontal)
    }

    func mainAction(isReady: Bool) -> some View {
        buttonStyle(.glassProminent)
            .tint(.primary)
            .foregroundStyle(Color(.systemBackground))
            .controlSize(.large)
            .buttonSizing(.flexible)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .disabled(!isReady)
            .padding(.horizontal)
    }

    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0)
            .accessibilityHidden(!isShown)
            .allowsHitTesting(isShown)
    }
}
