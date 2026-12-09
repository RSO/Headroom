import Foundation
import OSLog
import UserNotifications

/// A notification ready to post for a limit that is running low with time left before reset.
struct LimitNotification: Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let body: String
}

/// Posts a macOS notification when a limit reaches 90% used while more than 10% of its
/// reset window still remains (so a limit about to reset soon stays quiet).
///
/// Deduplicates per `(limit.id, resetsAt)` window in `UserDefaults` so repeated background
/// refreshes and restarts do not re-alert for the same window.
@MainActor
final class LimitNotifier {
    /// Usage fraction at or above which a limit can trigger a notification (matches the red bar).
    static let threshold: Double = 0.9
    /// Usage must drop below this within the same window before the alert state clears.
    static let clearThreshold: Double = 0.85
    /// Minimum time remaining before reset when the limit's window length is unknown.
    static let fallbackMinimumRemaining: TimeInterval = 3_600
    /// Server `resetsAt` timestamps can jitter by a few seconds between polls.
    static let sameWindowTolerance: TimeInterval = 120

    private static let log = Logger(subsystem: "io.github.rso.headroom", category: "notifications")
    private static let delegate = NotificationDelegate()

    private let defaults: UserDefaults
    private let deliver: @MainActor (LimitNotification) -> Void

    /// `UNUserNotificationCenter` requires an `.app` bundle; calling it from `swift run` or
    /// `swift test` raises an uncaught Objective-C exception.
    static var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// Reads the "Notify near limit" preference, defaulting to enabled when unset.
    static func isEnabled(in defaults: UserDefaults = DevInstance.defaults) -> Bool {
        defaults.object(forKey: SettingsKey.notifyNearLimit) as? Bool ?? true
    }

    /// Installs the foreground presentation delegate and, if notifications are enabled,
    /// prompts for macOS notification permission when not yet decided.
    static func setUp(defaults: UserDefaults = DevInstance.defaults) {
        guard isSupported else { return }
        UNUserNotificationCenter.current().delegate = delegate
        if isEnabled(in: defaults) {
            requestAuthorizationIfNeeded()
        }
    }

    static func requestAuthorizationIfNeeded() {
        guard isSupported else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                log.warning("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    init(
        defaults: UserDefaults = DevInstance.defaults,
        deliver: @escaping @MainActor (LimitNotification) -> Void = LimitNotifier.deliverToSystem
    ) {
        self.defaults = defaults
        self.deliver = deliver
    }

    /// Evaluates freshly fetched subscriptions and delivers notifications for any limits
    /// that newly meet the alert criteria.
    func check(subscriptions: [Subscription], now: Date = Date()) {
        var notified = loadNotified()
        let original = notified
        let nowTimestamp = now.timeIntervalSince1970

        // Drop windows that have already passed.
        notified = notified.filter { $0.value > nowTimestamp }

        // Clear tracked windows that rolled over, were reset, or dropped meaningfully below threshold.
        for subscription in subscriptions {
            for limit in subscription.limits {
                guard let previous = notified[limit.id] else { continue }
                if let resetsAt = limit.resetsAt,
                   abs(resetsAt.timeIntervalSince1970 - previous) < Self.sameWindowTolerance
                {
                    if limit.used < Self.clearThreshold {
                        notified.removeValue(forKey: limit.id)
                    }
                } else {
                    notified.removeValue(forKey: limit.id)
                }
            }
        }

        if Self.isEnabled(in: defaults) {
            let showRemaining = defaults.bool(forKey: SettingsKey.showRemaining)
            for subscription in subscriptions {
                for limit in subscription.limits {
                    guard notified[limit.id] == nil,
                          Self.shouldNotify(limit, now: now),
                          let resetsAt = limit.resetsAt,
                          let notification = Self.notification(
                              for: limit,
                              in: subscription,
                              showRemaining: showRemaining,
                              now: now
                          )
                    else { continue }

                    notified[limit.id] = resetsAt.timeIntervalSince1970
                    deliver(notification)
                }
            }
        }

        if notified != original {
            saveNotified(notified)
        }
    }

    /// Returns whether `limit` is at or above 90% used with enough of its window remaining
    /// that it is on track to run out well before reset.
    static func shouldNotify(_ limit: Limit, now: Date = Date()) -> Bool {
        guard limit.used >= threshold,
              let resetsAt = limit.resetsAt
        else { return false }

        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return false }

        if let window = limit.window, window > 0 {
            // Reached 90% used before 90% of the window has elapsed (more than 10% of the window left):
            // > 16h 48m on a weekly limit, > 30m on a 5-hour limit.
            let elapsed = (window - remaining) / window
            return elapsed < threshold
        }
        return remaining > fallbackMinimumRemaining
    }

    /// Builds the notification copy for a limit, matching the "Bars show" setting.
    static func notification(
        for limit: Limit,
        in subscription: Subscription,
        showRemaining: Bool,
        now: Date = Date()
    ) -> LimitNotification? {
        guard let resetsAt = limit.resetsAt else { return nil }
        let clampedUsed = min(max(limit.used, 0), 1)
        let shown = showRemaining ? 1 - clampedUsed : clampedUsed
        let percent = Int((shown * 100).rounded())
        let usage = "\(percent)% \(showRemaining ? "left" : "used")"
        let countdown = LimitRow.countdown(to: resetsAt, from: now)
        return LimitNotification(
            id: "limit.\(limit.id)",
            title: subscription.name,
            subtitle: limit.name,
            body: "\(usage) · Resets in \(countdown)"
        )
    }

    // MARK: - Persistence

    private func loadNotified() -> [String: TimeInterval] {
        guard let raw = defaults.dictionary(forKey: SettingsKey.notifiedLimitResets) else {
            return [:]
        }
        var result: [String: TimeInterval] = [:]
        for (key, value) in raw {
            if let timestamp = value as? TimeInterval {
                result[key] = timestamp
            } else if let number = value as? NSNumber {
                result[key] = number.doubleValue
            }
        }
        return result
    }

    private func saveNotified(_ notified: [String: TimeInterval]) {
        if notified.isEmpty {
            defaults.removeObject(forKey: SettingsKey.notifiedLimitResets)
        } else {
            defaults.set(notified, forKey: SettingsKey.notifiedLimitResets)
        }
    }

    // MARK: - System delivery

    private static func deliverToSystem(_ notification: LimitNotification) {
        guard isSupported else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            let allowed: Bool
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                allowed = true
            case .notDetermined:
                allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            default:
                allowed = false
            }
            guard allowed else { return }

            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.subtitle = notification.subtitle
            content.body = notification.body
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: notification.id,
                content: content,
                trigger: nil
            )
            do {
                try await center.add(request)
                log.info("Notified \(notification.title, privacy: .public) / \(notification.subtitle, privacy: .public): \(notification.body, privacy: .public)")
            } catch {
                log.warning("Couldn't post notification \(notification.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// Allows banners to appear even while Headroom's popover or Settings window is open.
private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
