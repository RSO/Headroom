import Foundation

/// One usage limit of a subscription, e.g. "Weekly" or "Gemini · 5-hour".
struct Limit: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    /// Fraction of the limit that is used, 0...1.
    var used: Double
    /// When the limit window resets. `nil` when the window has not started.
    var resetsAt: Date?
}

/// One subscription (a section in the popover) with its limits.
struct Subscription: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var limits: [Limit]

    /// The most-used limit, which the menu bar icon shows.
    var tightest: Double {
        limits.map(\.used).max() ?? 0
    }
}
