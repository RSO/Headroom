import Foundation
import Observation
import OSLog

/// Holds the current usage and refreshes all configured providers every five minutes.
@MainActor
@Observable
final class UsageStore {
    private(set) var subscriptions: [Subscription] = []
    private(set) var lastUpdated: Date?
    private(set) var lastError: String?
    private(set) var isRefreshing = false

    @ObservationIgnored private let providers: [any UsageProvider]
    @ObservationIgnored private var cachedByProvider: [[Subscription]]
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let notifier: LimitNotifier?
    @ObservationIgnored private var loop: Task<Void, Never>?

    private static let log = Logger(subsystem: "io.github.rso.headroom", category: "store")

    init(
        providers: [any UsageProvider] = [ClaudeUsageProvider(), AntigravityUsageProvider(), CodexUsageProvider()],
        interval: Duration = .seconds(300),
        startLoop: Bool = true,
        notifier: LimitNotifier? = nil
    ) {
        self.providers = providers
        self.cachedByProvider = Array(repeating: [], count: providers.count)
        self.interval = interval
        self.notifier = notifier

        if startLoop {
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh(force: false)
                    guard let interval = self?.interval else { return }
                    try? await Task.sleep(for: interval)
                }
            }
        }
    }

    convenience init(
        provider: any UsageProvider,
        interval: Duration = .seconds(300),
        startLoop: Bool = true,
        notifier: LimitNotifier? = nil
    ) {
        self.init(providers: [provider], interval: interval, startLoop: startLoop, notifier: notifier)
    }

    deinit {
        loop?.cancel()
    }

    /// Refreshes when no data has been loaded yet, an error occurred, or the last update is older than `maxAge`.
    func refreshIfStale(maxAge: TimeInterval = 60) async {
        if lastUpdated == nil || lastError != nil {
            await refresh(force: false)
            return
        }
        if let lastUpdated, Date().timeIntervalSince(lastUpdated) >= maxAge {
            await refresh(force: false)
        }
    }

    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let providers = self.providers
        let results: [(Int, Result<[Subscription], Error>)] = await RefreshContext.$isUserInitiated.withValue(force) {
            await withTaskGroup(of: (Int, Result<[Subscription], Error>).self) { group in
                for (index, provider) in providers.enumerated() {
                    group.addTask {
                        do {
                            let subs = try await provider.fetch()
                            return (index, .success(subs))
                        } catch {
                            return (index, .failure(error))
                        }
                    }
                }
                var collected: [(Int, Result<[Subscription], Error>)] = []
                collected.reserveCapacity(providers.count)
                for await item in group {
                    collected.append(item)
                }
                return collected.sorted { $0.0 < $1.0 }
            }
        }

        var anySucceeded = false
        var anyData = false
        var freshSubscriptions: [Subscription] = []
        var errors: [String] = []

        for (index, result) in results {
            switch result {
            case let .success(subs):
                cachedByProvider[index] = subs
                anySucceeded = true
                if !subs.isEmpty {
                    freshSubscriptions.append(contentsOf: subs)
                    anyData = true
                    let summary = subs.map { sub in
                        let parts = sub.limits.map { "\($0.name)=\(Int(($0.used * 100).rounded()))%" }
                        return "\(sub.name)[\(parts.joined(separator: ", "))]"
                    }.joined(separator: "; ")
                    Self.log.info("Fetched \(summary, privacy: .public)")
                }
            case let .failure(error):
                if error is CancellationError { continue }
                let message = error.localizedDescription
                Self.log.warning("Provider \(index) refresh failed: \(message, privacy: .public)")
                errors.append(message)
            }
        }

        subscriptions = cachedByProvider.flatMap { $0 }
        if anyData || (anySucceeded && errors.isEmpty) {
            lastUpdated = Date()
        }
        if !freshSubscriptions.isEmpty {
            notifier?.check(subscriptions: freshSubscriptions)
        }
        lastError = errors.isEmpty ? nil : errors.joined(separator: " · ")
    }

    /// Spends one reset on the limit through the provider that reported it,
    /// then loads the new numbers. Returns whether the reset was used.
    @discardableResult
    func useReset(on limit: Limit) async -> Bool {
        guard let index = cachedByProvider.firstIndex(where: { subscriptions in
            subscriptions.contains { $0.limits.contains { $0.id == limit.id } }
        }) else { return false }
        do {
            try await providers[index].useReset(on: limit)
        } catch {
            Self.log.warning("Using a reset on \(limit.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
            return false
        }
        Self.log.info("Used a reset on \(limit.id, privacy: .public)")
        // A refresh already under way may have fetched before the reset: let it finish, then fetch again.
        while isRefreshing {
            try? await Task.sleep(for: .milliseconds(50))
        }
        await refresh(force: true)
        return true
    }
}
