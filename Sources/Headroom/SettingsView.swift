import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKey.showRemaining) private var showRemaining = false
    @AppStorage(SettingsKey.notifyNearLimit) private var notifyNearLimit = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            settingRow("Bars show") {
                Picker("Bars show", selection: $showRemaining) {
                    Text("Used").tag(false)
                    Text("Left").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            Divider()

            // Only works from the packaged Headroom.app, not from `swift run`.
            settingRow(
                "Notify near limit",
                subtitle: "At 90% used, if the reset isn’t soon."
            ) {
                Toggle("Notify near limit", isOn: $notifyNearLimit)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: notifyNearLimit) { _, enabled in
                        if enabled {
                            LimitNotifier.requestAuthorizationIfNeeded()
                        }
                    }
            }

            Divider()

            // Only works from the packaged Headroom.app, not from `swift run`.
            settingRow("Launch at login") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(width: 360)
        .fixedSize()
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
        // Escape closes the window. A Settings window ignores it by default.
        .background {
            Button("Close", action: { dismiss() })
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func settingRow<Control: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            control()
        }
    }
}
