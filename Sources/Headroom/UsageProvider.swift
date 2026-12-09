import Foundation

/// Where usage numbers come from. The live sources are in `Providers/`.
protocol UsageProvider: Sendable {
    /// Subscriptions in display order.
    func fetch() async throws -> [Subscription]

    /// Spends the limit's `reset`. Only called for limits that `fetch`
    /// returned with one. The store fetches again afterwards.
    func useReset(on limit: Limit) async throws
}

extension UsageProvider {
    func useReset(on limit: Limit) async throws {
        throw UsageError.resetsUnsupported
    }
}

enum UsageError: LocalizedError {
    case resetsUnsupported

    var errorDescription: String? {
        switch self {
        case .resetsUnsupported: "This source can’t use resets."
        }
    }
}

/// Placeholder data matching docs/reference/design-dark.png. NOT live data.
/// Using a reset only changes these in-memory numbers.
actor SampleUsageProvider: UsageProvider {
    /// Run with `HEADROOM_SAMPLE_DATA=1` to use these numbers instead of the
    /// live sources, e.g. to try the "Use" button without spending a reset.
    static let isRequested = ProcessInfo.processInfo.environment["HEADROOM_SAMPLE_DATA"] == "1"

    /// Resets spent per limit since launch.
    private var spent: [Limit.ID: Int] = [:]

    func fetch() async throws -> [Subscription] {
        let now = Date()
        func after(days: Double = 0, hours: Double = 0, minutes: Double = 0) -> Date {
            now.addingTimeInterval(days * 86_400 + hours * 3_600 + minutes * 60)
        }
        let week: TimeInterval = 7 * 86_400
        let fiveHours: TimeInterval = 5 * 3_600
        let subscriptions = [
            Subscription(id: "claude", name: "Claude", logo: .claude, limits: [
                Limit(id: "claude.weekly", name: "Weekly", used: 0.09, resetsAt: after(days: 2, hours: 16, minutes: 30), window: week,
                      reset: LimitReset(id: "sample.weekly", remaining: 1, expiresAt: after(days: 1, hours: 6, minutes: 30))),
                Limit(id: "claude.fable.weekly", name: "Fable · Weekly", used: 0.15, resetsAt: after(days: 2, hours: 16, minutes: 30), window: week,
                      reset: LimitReset(id: "sample.fable", remaining: 3, expiresAt: after(days: 89, hours: 15, minutes: 30))),
            ]),
            Subscription(id: "antigravity", name: "Antigravity", logo: .antigravity, limits: [
                Limit(id: "antigravity.gemini.5h", name: "Gemini · 5-hour", used: 0.15, resetsAt: after(hours: 2, minutes: 30), window: fiveHours),
                Limit(id: "antigravity.gemini.weekly", name: "Gemini · Weekly", used: 0.25, resetsAt: after(days: 5, hours: 23, minutes: 30), window: week),
                Limit(id: "antigravity.other.5h", name: "Claude & GPT · 5-hour", used: 0, resetsAt: nil, window: fiveHours),
                Limit(id: "antigravity.other.weekly", name: "Claude & GPT · Weekly", used: 0, resetsAt: nil, window: week),
            ]),
            Subscription(id: "codex", name: "Codex", logo: .codex, limits: [
                Limit(id: "codex.5h", name: "5-hour", used: 0.22, resetsAt: after(hours: 3, minutes: 15), window: fiveHours),
                Limit(id: "codex.weekly", name: "Weekly", used: 0.35, resetsAt: after(days: 4, hours: 12), window: week),
            ]),
        ]
        return subscriptions.map { subscription in
            var subscription = subscription
            subscription.limits = subscription.limits.map(applyingSpentResets)
            return subscription
        }
    }

    func useReset(on limit: Limit) async throws {
        spent[limit.id, default: 0] += 1
    }

    /// A limit that had a reset spent on it is back to unused, with fewer resets left.
    private func applyingSpentResets(to limit: Limit) -> Limit {
        guard let count = spent[limit.id], count > 0 else { return limit }
        var limit = limit
        limit.used = 0
        limit.resetsAt = nil
        if let reset = limit.reset {
            let remaining = reset.remaining - count
            limit.reset = remaining > 0 ? LimitReset(id: reset.id, remaining: remaining, expiresAt: reset.expiresAt) : nil
        }
        return limit
    }
}
