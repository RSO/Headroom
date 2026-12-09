import Foundation
import Observation

/// Holds the current usage and refreshes it every five minutes.
@MainActor
@Observable
final class UsageStore {
    private(set) var subscriptions: [Subscription] = []
    private(set) var lastUpdated: Date?
    private(set) var lastError: String?
    private(set) var isRefreshing = false

    @ObservationIgnored private let provider: any UsageProvider
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(provider: any UsageProvider = SampleUsageProvider(), interval: Duration = .seconds(300)) {
        self.provider = provider
        self.interval = interval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            subscriptions = try await provider.fetch()
            lastUpdated = Date()
            lastError = nil
        } catch {
            // Keep showing the last good numbers; the footer shows the error.
            lastError = error.localizedDescription
        }
    }
}
