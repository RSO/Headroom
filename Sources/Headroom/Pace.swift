import Foundation

/// Where a limit is heading if usage continues at its average rate so far.
struct Pace: Equatable {
    /// Fraction of the window that has passed, 0...1. This is also the usage
    /// an even pace would have reached by now.
    let elapsed: Double
    /// Usage at the reset if the current rate holds. Can be above 1.
    /// `nil` in the first 2% of the window, when the rate says too little.
    let projected: Double?
    /// When the limit runs out at the current rate, if that is before the reset.
    let runsOutAt: Date?

    /// `nil` when the window has not started or its length is unknown.
    init?(limit: Limit, now: Date = Date()) {
        guard let resetsAt = limit.resetsAt, let window = limit.window, window > 0 else { return nil }
        let elapsedSeconds = min(max(window - resetsAt.timeIntervalSince(now), 0), window)
        elapsed = elapsedSeconds / window

        guard elapsed >= 0.02 else {
            projected = nil
            runsOutAt = nil
            return
        }
        let projected = limit.used / elapsed
        self.projected = projected
        if projected > 1, limit.used > 0, limit.used < 1 {
            runsOutAt = now.addingTimeInterval(elapsedSeconds * (1 - limit.used) / limit.used)
        } else {
            runsOutAt = nil
        }
    }
}
