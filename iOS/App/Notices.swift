import LyktaCore
import SwiftUI
import UIKit

struct ActivitiesOffNotice: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Notice(Label("Live Activities Are Off", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor),
               action: "Turn On") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    }
}

struct ForgottenNotice: View {
    let model: Model
    @State private var isConfirmingReset = false

    var body: some View {
        Notice(Problem("The gateway no longer knows this iPhone."), action: "Reset") { isConfirmingReset = true }
            .resetConfirmation(isPresented: $isConfirmingReset, model: model)
    }
}

extension View {
    func resetConfirmation(isPresented: Binding<Bool>, model: Model) -> some View {
        confirmationDialog("Reset Lykta?", isPresented: isPresented) {
            Button("Reset", role: .destructive) {
                Task { await model.reset() }
            }
        } message: {
            Text("Ends every activity, deletes your widgets and disconnects your agents. To connect one again, give it a new setup.")
        }
    }
}

struct NotificationsNotice: View {
    let settings: NotificationSettings
    let allow: () async -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch (settings.authorization, settings.alertStyle, settings.registration) {
        case (.notDetermined, _, _):
            Section {
                Notice(Label("Agent Notifications", systemImage: "bell.badge.fill"), action: "Allow") { Task { await allow() } }
            }
        case (.denied, _, _):
            Section {
                Notice(Label("Notifications Are Off", systemImage: "bell.slash.fill"), action: "Turn On") { openSettings() }
            }
        case let (_, _, .failed(error)):
            Section { Problem("Notifications can’t reach this iPhone: \(error)") }
        case (_, .banner, _):
            Section {
                Notice(Label("Temporary Banners Cut Sounds Short", systemImage: "bell.badge.waveform.fill"), action: "Change") { openSettings() }
            }
        default:
            EmptyView()
        }
    }

    private func openSettings() {
        openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
    }
}

struct Problem: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.red)
        }
    }
}

struct Notice<Message: View>: View {
    let message: Message
    let action: LocalizedStringKey
    let perform: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(_ message: Message, action: LocalizedStringKey, perform: @escaping () -> Void) {
        self.message = message
        self.action = action
        self.perform = perform
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            message.frame(maxWidth: .infinity, alignment: .leading)
            Button(action, action: perform)
                .buttonStyle(.bordered)
                .tint(.primary)
        }
    }
}
