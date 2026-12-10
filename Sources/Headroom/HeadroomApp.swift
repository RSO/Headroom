import AppKit
import SwiftUI

@main
struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = UsageStore(
        providers: SampleUsageProvider.isRequested
            ? [SampleUsageProvider()]
            : [ClaudeUsageProvider(), AntigravityUsageProvider(), CodexUsageProvider()],
        notifier: SampleUsageProvider.isRequested ? nil : LimitNotifier()
    )

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: store)
                .defaultAppStorage(DevInstance.defaults)
        } label: {
            Image(nsImage: MenuBarIcon.image)
                .accessibilityLabel(
                    DevInstance.current.map { "Headroom (\($0.name)), usage limits" } ?? "Headroom, usage limits"
                )
        }
        .menuBarExtraStyle(.window)
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .defaultAppStorage(DevInstance.defaults)
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon, also when run with `swift run` (no Info.plist).
        NSApp.setActivationPolicy(.accessory)
        DevInstance.current?.replaceOlderInstances()
        if !SampleUsageProvider.isRequested {
            LimitNotifier.setUp()
        }
    }
}

enum SettingsKey {
    static let showRemaining = "showRemaining"
    static let notifyNearLimit = "notifyNearLimit"
    static let notifiedLimitResets = "notifiedLimitResets"
}
