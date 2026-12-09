import Observation
import SwiftUI

/// What hovering a limit row shows: when it resets, where an even pace would
/// be, where the current pace leads, and a button to spend a reset.
struct LimitDetail: View {
    let limit: Limit
    let showRemaining: Bool
    var now: Date = Date()
    /// Spends one reset on this limit.
    let useReset: () async -> Void

    @State private var confirming = false
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let resetsAt = limit.resetsAt {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        label("Resets")
                        Text(Self.resetDate(resetsAt, now: now))
                    }
                    if let pace = Pace(limit: limit, now: now) {
                        GridRow {
                            label("Even pace")
                            Text("\(percent(pace.elapsed)) by now")
                        }
                        GridRow {
                            label("At this pace")
                            trajectory(pace, resetsAt: resetsAt)
                        }
                    }
                }
                .monospacedDigit()
            }
            if limit.resetsAt != nil, limit.reset != nil {
                Divider()
            }
            if let reset = limit.reset {
                resetLine(reset)
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .fixedSize()
    }

    private func label(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func trajectory(_ pace: Pace, resetsAt: Date) -> some View {
        if limit.used >= 1 {
            Text("Limit reached")
        } else if let runsOutAt = pace.runsOutAt {
            VStack(alignment: .leading, spacing: 2) {
                Text("Runs out in \(LimitRow.countdown(to: runsOutAt, from: now))")
                    .foregroundStyle(.orange)
                Text("\(LimitRow.countdown(to: resetsAt, from: runsOutAt)) before the reset")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        } else if let projected = pace.projected {
            Text("\(percent(min(projected, 1))) at reset")
        } else {
            Text("Too early to tell")
        }
    }

    /// Both states are always laid out and only one is shown, so the detail
    /// keeps its size when the question replaces the summary.
    private func resetLine(_ reset: LimitReset) -> some View {
        HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                Text(Self.resetSummary(reset, now: now))
                    .shown(!confirming)
                Text("Clear this limit now?")
                    .shown(confirming)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            Spacer(minLength: 0)
            // Two clicks: a spent reset does not come back.
            ZStack(alignment: .trailing) {
                Button("Use") { confirming = true }
                    // Nothing to clear on a limit that is not used.
                    .disabled(limit.used <= 0)
                    .shown(!confirming)
                Button("Confirm") {
                    working = true
                    Task {
                        await useReset()
                        working = false
                        confirming = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(working)
                .shown(confirming)
            }
        }
        .controlSize(.small)
    }

    /// "62% used" or "38% left", following the "Bars show" setting.
    private func percent(_ used: Double) -> String {
        let shown = showRemaining ? 1 - used : used
        return "\(Int((shown * 100).rounded()))% \(showRemaining ? "left" : "used")"
    }

    /// "1 reset left · expires in 1d 6h".
    static func resetSummary(_ reset: LimitReset, now: Date = Date()) -> String {
        var text = "\(reset.remaining) \(reset.remaining == 1 ? "reset" : "resets") left"
        if let expiresAt = reset.expiresAt {
            text += " · expires in \(LimitRow.countdown(to: expiresAt, from: now))"
        }
        return text
    }

    /// "Today 19:30" or "Saturday 09:00". The date is added when the weekday
    /// alone could mean two days.
    static func resetDate(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return "Today \(date.formatted(.dateTime.hour().minute()))"
        }
        if date.timeIntervalSince(now) < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.wide).hour().minute())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
}

private extension View {
    /// Keeps the view's space when it is not shown, unlike `if`.
    func shown(_ shown: Bool) -> some View {
        opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

/// Which limit's detail is open. Rows and the detail report the pointer; this
/// decides when to open, switch and close, so that the pointer can travel from
/// a row to its detail and sweeping over the list does not flash details.
@MainActor
@Observable
final class HoverDetail {
    private(set) var limitID: Limit.ID?
    /// The row under the pointer, set at once.
    private var hoveredRow: Limit.ID?

    /// The row to highlight. It follows the pointer at once, so a row answers
    /// before its detail opens, and stays on the open detail's row while the
    /// pointer is in the detail or on its way there.
    var highlightedRow: Limit.ID? {
        hoveredRow ?? limitID
    }

    @ObservationIgnored private var overDetail = false
    @ObservationIgnored private var pending: Task<Void, Never>?

    func pointer(overRow id: Limit.ID, _ inside: Bool) {
        if inside {
            hoveredRow = id
        } else if hoveredRow == id {
            hoveredRow = nil
        }
        settle()
    }

    func pointer(overDetail inside: Bool) {
        overDetail = inside
        settle()
    }

    func close() {
        pending?.cancel()
        hoveredRow = nil
        overDetail = false
        limitID = nil
    }

    private func settle() {
        pending?.cancel()
        let target = overDetail ? limitID : hoveredRow
        guard target != limitID else { return }
        // Opening waits for the pointer to rest. Switching and closing wait just
        // long enough to cross the gap between a row and its detail.
        let delay: Duration = limitID == nil ? .milliseconds(350) : .milliseconds(250)
        pending = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            limitID = target
        }
    }
}
