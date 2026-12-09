import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKey.showRemaining) private var showRemaining = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Picker("Bars show", selection: $showRemaining) {
                Text("Used").tag(false)
                Text("Left").tag(true)
            }
            .pickerStyle(.segmented)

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
    }
}
