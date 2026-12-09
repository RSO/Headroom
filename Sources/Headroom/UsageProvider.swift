import Foundation

/// Where usage numbers come from. Replace `SampleUsageProvider` with a real
/// implementation (see README, "Next: real data").
protocol UsageProvider: Sendable {
    /// Subscriptions in display order: the first is the top bar of the menu bar icon.
    func fetch() async throws -> [Subscription]
}

/// Placeholder data matching docs/reference/design-dark.png. NOT live data.
struct SampleUsageProvider: UsageProvider {
    func fetch() async throws -> [Subscription] {
        let now = Date()
        func after(days: Double = 0, hours: Double = 0, minutes: Double = 0) -> Date {
            now.addingTimeInterval(days * 86_400 + hours * 3_600 + minutes * 60)
        }
        return [
            Subscription(id: "claude", name: "Claude", limits: [
                Limit(id: "claude.weekly", name: "Weekly", used: 0.09, resetsAt: after(days: 2, hours: 16, minutes: 30)),
                Limit(id: "claude.fable.weekly", name: "Fable · Weekly", used: 0.15, resetsAt: after(days: 2, hours: 16, minutes: 30)),
            ]),
            Subscription(id: "antigravity", name: "Antigravity", limits: [
                Limit(id: "antigravity.gemini.5h", name: "Gemini · 5-hour", used: 0.15, resetsAt: after(hours: 2, minutes: 30)),
                Limit(id: "antigravity.gemini.weekly", name: "Gemini · Weekly", used: 0.25, resetsAt: after(days: 5, hours: 23, minutes: 30)),
                Limit(id: "antigravity.other.5h", name: "Claude & GPT · 5-hour", used: 0, resetsAt: nil),
                Limit(id: "antigravity.other.weekly", name: "Claude & GPT · Weekly", used: 0, resetsAt: nil),
            ]),
        ]
    }
}
