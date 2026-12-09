import Foundation

/// One usage limit of a subscription, e.g. "Weekly" or "Gemini · 5-hour".
struct Limit: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    /// Fraction of the limit that is used, 0...1.
    var used: Double
    /// When the limit window resets. `nil` when the window has not started.
    var resetsAt: Date?
    /// Length of the limit window in seconds, e.g. 7 days. `nil` when unknown;
    /// the hover detail then leaves out the pace lines.
    var window: TimeInterval? = nil
    /// Resets the owner can spend to clear this limit early. `nil` when there are none.
    var reset: LimitReset? = nil

    /// Whether any of this limit has been used.
    var isUsed: Bool {
        used > 0
    }
}

/// Resets that can be spent on one limit.
struct LimitReset: Equatable, Sendable {
    /// The provider's name for the reset that "Use" spends next.
    let id: String
    /// How many are left.
    var remaining: Int
    /// When the next one expires, if they expire.
    var expiresAt: Date? = nil
}

/// The marks `ProviderLogoView` can draw.
enum ProviderLogo: Sendable {
    case claude
    case antigravity
    case codex
}

/// One subscription (a section in the popover) with its limits.
struct Subscription: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    /// Shown in front of the name. `nil` shows the name alone.
    var logo: ProviderLogo? = nil
    var limits: [Limit]

    /// Returns this subscription with only limits that have usage, or `nil` if none do.
    func hidingUnusedLimits() -> Subscription? {
        let active = limits.filter(\.isUsed)
        guard !active.isEmpty else { return nil }
        var copy = self
        copy.limits = active
        return copy
    }
}
