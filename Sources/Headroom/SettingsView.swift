import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKey.showRemaining) private var showRemaining = false
    @AppStorage(SettingsKey.notifyNearLimit) private var notifyNearLimit = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Picker("Bars show", selection: $showRemaining) {
                Text("Used").tag(false)
                Text("Left").tag(true)
            }
            .pickerStyle(.segmented)

            // Only works from the packaged Headroom.app, not from `swift run`.
            Toggle(isOn: $notifyNearLimit) {
                Text("Notify near limit")
                Text("At 90% used, if the reset isn’t soon.")
            }
            .onChange(of: notifyNearLimit) { _, enabled in
                if enabled {
                    LimitNotifier.requestAuthorizationIfNeeded()
                }
            }

            // Only works from the packaged Headroom.app, not from `swift run`.
            Toggle("Launch at login", isOn: $launchAtLogin)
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
        .formStyle(.grouped)
        .frame(width: 360)
        .fixedSize()
        // Escape closes the window. A Settings window ignores it by default.
        .background {
            Button("Close", action: { dismiss() })
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}
