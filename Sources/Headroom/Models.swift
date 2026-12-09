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

/// The marks `ProviderLogoView` can draw.
enum ProviderLogo: Sendable {
    case claude
    case antigravity
}

/// One subscription (a section in the popover) with its limits.
struct Subscription: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    /// Shown in front of the name. `nil` shows the name alone.
    var logo: ProviderLogo? = nil
    var limits: [Limit]
}
