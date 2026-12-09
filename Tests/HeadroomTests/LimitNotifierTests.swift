import Foundation
import XCTest
@testable import Headroom

@MainActor
final class LimitNotifierTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_750_000_000)
    private let week: TimeInterval = 7 * 86_400
    private let fiveHours: TimeInterval = 5 * 3_600

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "Headroom.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    func testShouldNotifyWeeklyLimit() {
        func weekly(used: Double, remainingSeconds: TimeInterval?) -> Limit {
            Limit(
                id: "claude.weekly",
                name: "Weekly",
                used: used,
                resetsAt: remainingSeconds.map { now.addingTimeInterval($0) },
                window: week
            )
        }

        // Below 90% never notifies, even with 5 days left.
        XCTAssertFalse(LimitNotifier.shouldNotify(weekly(used: 0.89, remainingSeconds: 5 * 86_400), now: now))

        // At 90% with plenty of the week left -> notify.
        XCTAssertTrue(LimitNotifier.shouldNotify(weekly(used: 0.90, remainingSeconds: 5 * 86_400), now: now))
        XCTAssertTrue(LimitNotifier.shouldNotify(weekly(used: 0.90, remainingSeconds: 24 * 3_600), now: now))
        XCTAssertTrue(LimitNotifier.shouldNotify(weekly(used: 0.90, remainingSeconds: 17 * 3_600), now: now))

        // At 90% when 90% or more of the week has already passed (<= 16h 48m left) -> quiet.
        XCTAssertFalse(LimitNotifier.shouldNotify(weekly(used: 0.90, remainingSeconds: week * 0.1), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(weekly(used: 0.90, remainingSeconds: 3_600), now: now))

        // Hitting 100% early notifies, but hitting 100% right before reset stays quiet.
        XCTAssertTrue(LimitNotifier.shouldNotify(weekly(used: 1.0, remainingSeconds: 5 * 86_400), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(weekly(used: 1.0, remainingSeconds: 3_600), now: now))

        // Missing or past reset date never notifies.
        XCTAssertFalse(LimitNotifier.shouldNotify(weekly(used: 0.95, remainingSeconds: nil), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(weekly(used: 0.95, remainingSeconds: -60), now: now))
    }

    func testShouldNotifyFiveHourLimit() {
        func fiveHour(used: Double, remainingMinutes: Double) -> Limit {
            Limit(
                id: "antigravity.gemini.5h",
                name: "Gemini · 5-hour",
                used: used,
                resetsAt: now.addingTimeInterval(remainingMinutes * 60),
                window: fiveHours
            )
        }

        // 10% of 5 hours is 30 minutes.
        XCTAssertTrue(LimitNotifier.shouldNotify(fiveHour(used: 0.90, remainingMinutes: 240), now: now))
        XCTAssertTrue(LimitNotifier.shouldNotify(fiveHour(used: 0.90, remainingMinutes: 60), now: now))
        XCTAssertTrue(LimitNotifier.shouldNotify(fiveHour(used: 0.90, remainingMinutes: 31), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(fiveHour(used: 0.90, remainingMinutes: 30), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(fiveHour(used: 0.90, remainingMinutes: 15), now: now))
    }

    func testShouldNotifyWithoutKnownWindowUsesFallbackRemainingTime() {
        func unknownWindow(remainingMinutes: Double) -> Limit {
            Limit(
                id: "custom.limit",
                name: "Custom",
                used: 0.92,
                resetsAt: now.addingTimeInterval(remainingMinutes * 60),
                window: nil
            )
        }

        XCTAssertTrue(LimitNotifier.shouldNotify(unknownWindow(remainingMinutes: 120), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(unknownWindow(remainingMinutes: 60), now: now))
        XCTAssertFalse(LimitNotifier.shouldNotify(unknownWindow(remainingMinutes: 30), now: now))
    }

    func testNotificationCopyFollowsShowRemainingSetting() throws {
        let claude = Subscription(id: "claude", name: "Claude", logo: .claude, limits: [])
        let weekly = Limit(
            id: "claude.weekly",
            name: "Weekly",
            used: 0.90,
            resetsAt: now.addingTimeInterval(5 * 86_400 + 2 * 3_600),
            window: week
        )

        let usedNote = try XCTUnwrap(
            LimitNotifier.notification(for: weekly, in: claude, showRemaining: false, now: now)
        )
        XCTAssertEqual(usedNote, LimitNotification(
            id: "limit.claude.weekly",
            title: "Claude",
            subtitle: "Weekly",
            body: "90% used · Resets in 5d 2h"
        ))

        let antigravity = Subscription(id: "antigravity", name: "Antigravity", logo: .antigravity, limits: [])
        let fiveHour = Limit(
            id: "antigravity.gemini.5h",
            name: "Gemini · 5-hour",
            used: 0.90,
            resetsAt: now.addingTimeInterval(2 * 3_600 + 30 * 60),
            window: fiveHours
        )

        let leftNote = try XCTUnwrap(
            LimitNotifier.notification(for: fiveHour, in: antigravity, showRemaining: true, now: now)
        )
        XCTAssertEqual(leftNote, LimitNotification(
            id: "limit.antigravity.gemini.5h",
            title: "Antigravity",
            subtitle: "Gemini · 5-hour",
            body: "10% left · Resets in 2h 30m"
        ))
    }

    func testDeduplicatesPerWindowAcrossJitterHysteresisAndRestarts() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var delivered: [LimitNotification] = []
        let resetsAt = now.addingTimeInterval(5 * 86_400)

        func subscription(used: Double, resetsAt: Date?) -> [Subscription] {
            [Subscription(id: "claude", name: "Claude", logo: .claude, limits: [
                Limit(id: "claude.weekly", name: "Weekly", used: used, resetsAt: resetsAt, window: week),
            ])]
        }

        let notifier = LimitNotifier(defaults: defaults) { delivered.append($0) }

        // First crossing -> notifies once.
        notifier.check(subscriptions: subscription(used: 0.90, resetsAt: resetsAt), now: now)
        XCTAssertEqual(delivered.count, 1)

        // Subsequent poll in same window with 1s server timestamp jitter -> no duplicate.
        notifier.check(
            subscriptions: subscription(used: 0.93, resetsAt: resetsAt.addingTimeInterval(1)),
            now: now.addingTimeInterval(300)
        )
        XCTAssertEqual(delivered.count, 1)

        // Fresh instance after app restart -> persisted state suppresses duplicate.
        let restarted = LimitNotifier(defaults: defaults) { delivered.append($0) }
        restarted.check(
            subscriptions: subscription(used: 0.93, resetsAt: resetsAt),
            now: now.addingTimeInterval(600)
        )
        XCTAssertEqual(delivered.count, 1)

        // Tiny dip just below 90% (within hysteresis) and back above -> no duplicate.
        restarted.check(
            subscriptions: subscription(used: 0.89, resetsAt: resetsAt),
            now: now.addingTimeInterval(900)
        )
        restarted.check(
            subscriptions: subscription(used: 0.91, resetsAt: resetsAt),
            now: now.addingTimeInterval(1_200)
        )
        XCTAssertEqual(delivered.count, 1)

        // Spending a limit reset clears the tracked window; crossing 90% again notifies.
        restarted.check(
            subscriptions: subscription(used: 0, resetsAt: nil),
            now: now.addingTimeInterval(1_500)
        )
        let newWindowReset = now.addingTimeInterval(1_800 + 6 * 86_400)
        restarted.check(
            subscriptions: subscription(used: 0.92, resetsAt: newWindowReset),
            now: now.addingTimeInterval(1_800)
        )
        XCTAssertEqual(delivered.count, 2)

        // Rolling over to the next week's window also allows a new notification.
        let nextWeekNow = newWindowReset.addingTimeInterval(86_400)
        let nextWeekReset = newWindowReset.addingTimeInterval(week)
        restarted.check(
            subscriptions: subscription(used: 0.91, resetsAt: nextWeekReset),
            now: nextWeekNow
        )
        XCTAssertEqual(delivered.count, 3)
    }

    func testRespectsNotifyNearLimitPreference() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: SettingsKey.notifyNearLimit)

        var delivered: [LimitNotification] = []
        let notifier = LimitNotifier(defaults: defaults) { delivered.append($0) }
        let subs = [Subscription(id: "claude", name: "Claude", logo: .claude, limits: [
            Limit(id: "claude.weekly", name: "Weekly", used: 0.92, resetsAt: now.addingTimeInterval(5 * 86_400), window: week),
        ])]

        notifier.check(subscriptions: subs, now: now)
        XCTAssertTrue(delivered.isEmpty)

        // Re-enabling notifies on the next refresh since it wasn't sent while disabled.
        defaults.set(true, forKey: SettingsKey.notifyNearLimit)
        notifier.check(subscriptions: subs, now: now)
        XCTAssertEqual(delivered.count, 1)
    }

    func testUsageStoreNotifiesAfterRefresh() async {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        struct StubProvider: UsageProvider {
            let subscriptions: [Subscription]
            func fetch() async throws -> [Subscription] { subscriptions }
        }

        let futureReset = Date().addingTimeInterval(5 * 86_400)
        let provider = StubProvider(subscriptions: [
            Subscription(id: "claude", name: "Claude", logo: .claude, limits: [
                Limit(id: "claude.weekly", name: "Weekly", used: 0.91, resetsAt: futureReset, window: week),
                Limit(id: "claude.fable.weekly", name: "Fable · Weekly", used: 0.91, resetsAt: Date().addingTimeInterval(3_600), window: week),
            ]),
        ])

        var delivered: [LimitNotification] = []
        let notifier = LimitNotifier(defaults: defaults) { delivered.append($0) }
        let store = UsageStore(provider: provider, startLoop: false, notifier: notifier)

        await store.refresh()
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.subtitle, "Weekly")

        // Second refresh in the same window does not re-notify.
        await store.refresh()
        XCTAssertEqual(delivered.count, 1)
    }
}
