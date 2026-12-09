import SwiftUI

/// One limit: name and reset time on the first line, bar and percentage on the second.
/// Resting the pointer on it opens `LimitDetail` beside the popover.
struct LimitRow: View {
    let limit: Limit
    let showRemaining: Bool
    var now: Date = Date()
    let hover: HoverDetail
    /// Spends one reset on this limit.
    let useReset: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(limit.name)
                Spacer(minLength: 0)
                Text(resetText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 8) {
                UsageBar(level: shownLevel, tint: tint)
                Text(valueText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 62, alignment: .trailing)
            }
            .frame(height: 14)
        }
        .accessibilityElement(children: .combine)
        // The hover area reaches the popover's edges, so the detail's arrow starts
        // there, and halfway to the next row, so there is no dead zone between rows.
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(isHighlighted ? AnyShapeStyle(.quaternary.opacity(0.5)) : AnyShapeStyle(.clear))
        .contentShape(Rectangle())
        .onHover { inside in
            guard hasDetail || !inside else { return }
            hover.pointer(overRow: limit.id, inside)
        }
        .popover(isPresented: detailShown, arrowEdge: .leading) {
            LimitDetail(limit: limit, showRemaining: showRemaining, now: now, useReset: useReset)
                .onHover { hover.pointer(overDetail: $0) }
        }
        .padding(.horizontal, -14)
        .padding(.vertical, -6)
    }

    /// An unused limit without resets has nothing to add to its row.
    private var hasDetail: Bool {
        limit.resetsAt != nil || limit.reset != nil
    }

    private var showsDetail: Bool {
        hasDetail && hover.limitID == limit.id
    }

    private var isHighlighted: Bool {
        hasDetail && hover.highlightedRow == limit.id
    }

    private var detailShown: Binding<Bool> {
        Binding {
            showsDetail
        } set: { shown in
            // The system closed it, e.g. on a click elsewhere.
            if !shown, showsDetail { hover.close() }
        }
    }

    private var shownLevel: Double {
        showRemaining ? 1 - limit.used : limit.used
    }

    private var valueText: String {
        let percent = Int((shownLevel * 100).rounded())
        return "\(percent)% \(showRemaining ? "left" : "used")"
    }

    private var resetText: String {
        guard let resetsAt = limit.resetsAt else { return "Unused" }
        return "Resets in \(Self.countdown(to: resetsAt, from: now))"
    }

    /// Accent normally; orange from 75% used, red from 90% used.
    private var tint: Color {
        if limit.used >= 0.9 { return .red }
        if limit.used >= 0.75 { return .orange }
        return .accentColor
    }

    /// "2d 16h", "2h 30m" or "12m".
    static func countdown(to date: Date, from now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }
}

/// A 6 pt capsule bar. Custom rather than `ProgressView` so the height and tint match the design.
struct UsageBar: View {
    let level: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint)
                    .frame(width: proxy.size.width * min(max(level, 0), 1))
            }
        }
        .frame(height: 6)
    }
}
