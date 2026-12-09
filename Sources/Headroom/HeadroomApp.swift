import AppKit
import SwiftUI

@main
struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = UsageStore()
    @AppStorage(SettingsKey.showRemaining) private var showRemaining = false

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
        } label: {
            Image(nsImage: MenuBarIcon.image(top: iconLevel(at: 0), bottom: iconLevel(at: 1)))
                .accessibilityLabel("Headroom, usage limits")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
        }
    }

    /// The tightest limit of the subscription at `index`, as the bar should draw it.
    private func iconLevel(at index: Int) -> Double {
        guard store.subscriptions.indices.contains(index) else { return 0 }
        let used = store.subscriptions[index].tightest
        return showRemaining ? 1 - used : used
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon, also when run with `swift run` (no Info.plist).
        NSApp.setActivationPolicy(.accessory)
    }
}

enum SettingsKey {
    static let showRemaining = "showRemaining"
}
