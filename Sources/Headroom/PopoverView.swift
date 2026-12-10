import AppKit
import SwiftUI

/// The window shown under the menu bar icon. Target: docs/reference/design-dark.png.
struct PopoverView: View {
    private static let providersDocURL = URL(string: "https://github.com/RSO/Headroom#providers")!

    let store: UsageStore
    @AppStorage(SettingsKey.showRemaining) private var showRemaining = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var hover = HoverDetail()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 0) {
                sections(now: context.date)
                    .padding(EdgeInsets(top: 14, leading: 14, bottom: 12, trailing: 14))
                Divider()
                footer(now: context.date)
                    .padding(5)
            }
        }
        .font(.system(size: 13))
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .task { await store.refreshIfStale() }
        .onDisappear { hover.close() }
        .onChange(of: visibleLimitIDs) { _, ids in
            if let openID = hover.limitID, !ids.contains(openID) {
                hover.close()
            } else if let highlighted = hover.highlightedRow, !ids.contains(highlighted) {
                hover.close()
            }
        }
    }

    private var visibleSubscriptions: [Subscription] {
        store.subscriptions.compactMap { $0.hidingUnusedLimits() }
    }

    private var visibleLimitIDs: [Limit.ID] {
        visibleSubscriptions.flatMap { $0.limits.map(\.id) }
    }

    private func sections(now: Date) -> some View {
        let visible = visibleSubscriptions
        return VStack(alignment: .leading, spacing: 12) {
            if store.subscriptions.isEmpty {
                if let error = store.lastError {
                    Text(error)
                        .foregroundStyle(.secondary)
                } else if store.lastUpdated == nil {
                    Text("Loading…")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No supported tools installed.")
                            .foregroundStyle(.secondary)
                        Link(destination: Self.providersDocURL) {
                            HStack(spacing: 3) {
                                Text("Setup guide")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                        }
                        .font(.system(size: 12))
                    }
                }
            } else if visible.isEmpty {
                Text("No usage yet")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, subscription in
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
                            LimitRow(limit: limit, showRemaining: showRemaining, now: now, hover: hover) {
                                // The open detail describes the window that the reset just ended.
                                if await store.useReset(on: limit) { hover.close() }
                            }
                        }
                    }
                }
            }
        }
    }

    private func footer(now: Date) -> some View {
        let status = statusText(now: now)
        return VStack(alignment: .leading, spacing: 0) {
            DevInstanceLabel()
            MenuRowButton(isDisabled: store.isRefreshing) {
                Task { await store.refresh(force: true) }
            } content: {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .help(status)
            .keyboardShortcut("r", modifiers: .command)
            .accessibilityLabel("Refresh")
            .accessibilityValue(status)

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

    private func statusText(now: Date) -> String {
        if let error = store.lastError {
            return "Couldn’t update: \(error)"
        }
        guard let updated = store.lastUpdated else { return "Updating…" }
        if SampleUsageProvider.isRequested {
            // Never let placeholder numbers pass for live ones.
            return "Sample data"
        }
        if now.timeIntervalSince(updated) < 45 {
            return "Updated just now"
        }
        return "Updated \(updated.formatted(.relative(presentation: .named)))"
    }
}

/// Shared neutral hover highlight for popover rows, matching macOS menu bar
/// popovers (e.g. Battery) rather than a blue accent selection.
enum RowHighlight {
    static func style(_ active: Bool) -> AnyShapeStyle {
        active ? AnyShapeStyle(.quaternary.opacity(0.5)) : AnyShapeStyle(.clear)
    }
}

/// A menu bar popover action row with a neutral hover highlight.
struct MenuRow: View {
    let title: String
    let shortcut: String
    let action: () -> Void

    var body: some View {
        MenuRowButton(action: action) {
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(shortcut)
                .foregroundStyle(.secondary)
        }
    }
}

/// Shared menu-style button chrome for actionable rows in the popover footer.
struct MenuRowButton<Content: View>: View {
    let isDisabled: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    init(
        isDisabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isDisabled = isDisabled
        self.action = action
        self.content = content
    }

    private var highlighted: Bool {
        hovering && !isDisabled
    }

    var body: some View {
        Button(action: action) {
            HStack {
                content()
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                RowHighlight.style(highlighted),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
    }
}
