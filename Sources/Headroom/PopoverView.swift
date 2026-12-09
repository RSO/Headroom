import AppKit
import SwiftUI

/// The window shown under the menu bar icon. Target: docs/reference/design-dark.png.
struct PopoverView: View {
    let store: UsageStore
    @AppStorage(SettingsKey.showRemaining) private var showRemaining = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sections
                .padding(EdgeInsets(top: 14, leading: 14, bottom: 12, trailing: 14))
            Divider()
            footer
                .padding(5)
        }
        .font(.system(size: 13))
        .frame(width: 300)
        .task { await store.refresh() }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.subscriptions.isEmpty {
                Text(store.lastError ?? "Loading…")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(store.subscriptions.enumerated()), id: \.element.id) { index, subscription in
                if index > 0 {
                    Divider()
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        if let logo = subscription.logo {
                            ProviderLogoView(logo: logo)
                                .frame(width: 14, height: 14)
                        }
                        Text(subscription.name)
                            .font(.system(size: 13, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(subscription.limits) { limit in
                            LimitRow(limit: limit, showRemaining: showRemaining)
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            DevInstanceLabel()
            HStack {
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(store.isRefreshing)
                .keyboardShortcut("r", modifiers: .command)
                .accessibilityLabel("Refresh")
            }
            .padding(.leading, 9)
            .padding(.trailing, 2)
            .frame(height: 24)

            Divider()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)

            MenuRow(title: "Settings…", shortcut: "⌘,") {
                // Close like a menu would, so Settings is the only window left
                // for Escape to act on.
                dismiss()
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)

            MenuRow(title: "Quit Headroom", shortcut: "⌘Q") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }

    private var statusText: String {
        if let error = store.lastError {
            return "Couldn’t update: \(error)"
        }
        guard let updated = store.lastUpdated else { return "Updating…" }
        return "Updated \(updated.formatted(.relative(presentation: .named)))"
    }
}

/// A row that looks and highlights like a standard macOS menu item.
struct MenuRow: View {
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(hovering ? Color.white : Color.primary)
                Spacer(minLength: 8)
                Text(shortcut)
                    .foregroundStyle(hovering ? Color.white.opacity(0.85) : Color.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                hovering ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
