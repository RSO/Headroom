import Foundation
import XCTest
@testable import Headroom

final class LimitVisibilityTests: XCTestCase {
    func testLimitIsUsedOnlyWhenUsageIsAboveZero() {
        let future = Date().addingTimeInterval(3_600)

        XCTAssertFalse(Limit(id: "zero.nil", name: "Unused", used: 0, resetsAt: nil).isUsed)
        XCTAssertFalse(Limit(id: "zero.date", name: "Unused with date", used: 0, resetsAt: future).isUsed)
        XCTAssertFalse(Limit(id: "neg", name: "Negative", used: -0.1, resetsAt: nil).isUsed)
        XCTAssertTrue(Limit(id: "tiny", name: "Tiny", used: 0.001, resetsAt: future).isUsed)
        XCTAssertTrue(Limit(id: "full", name: "Full", used: 1.0, resetsAt: future).isUsed)
    }

    func testHidingUnusedLimitsKeepsOnlyUsedLimitsInOrder() {
        let future = Date().addingTimeInterval(3_600)
        let subscription = Subscription(
            id: "antigravity",
            name: "Antigravity",
            logo: .antigravity,
            limits: [
                Limit(id: "ag.gemini.5h", name: "Gemini · 5-hour", used: 0.15, resetsAt: future),
                Limit(id: "ag.gemini.weekly", name: "Gemini · Weekly", used: 0.25, resetsAt: future),
                Limit(id: "ag.other.5h", name: "Claude & GPT · 5-hour", used: 0, resetsAt: nil),
                Limit(id: "ag.other.weekly", name: "Claude & GPT · Weekly", used: 0, resetsAt: nil),
            ]
        )

        let visible = subscription.hidingUnusedLimits()
        XCTAssertEqual(visible?.id, "antigravity")
        XCTAssertEqual(visible?.name, "Antigravity")
        XCTAssertEqual(visible?.logo, .antigravity)
        XCTAssertEqual(visible?.limits.map(\.id), ["ag.gemini.5h", "ag.gemini.weekly"])
    }

    func testHidingUnusedLimitsReturnsNilWhenNoLimitsHaveUsage() {
        let subscription = Subscription(
            id: "claude",
            name: "Claude",
            logo: .claude,
            limits: [
                Limit(id: "claude.weekly", name: "Weekly", used: 0, resetsAt: nil),
                Limit(id: "claude.fable", name: "Fable · Weekly", used: 0, resetsAt: Date().addingTimeInterval(3_600)),
            ]
        )

        XCTAssertNil(subscription.hidingUnusedLimits())
    }

    func testSampleDataHidesUnusedClaudeAndGPTLimits() async throws {
        let provider = SampleUsageProvider()
        let subscriptions = try await provider.fetch()
        let visible = subscriptions.compactMap { $0.hidingUnusedLimits() }

        XCTAssertEqual(visible.map(\.id), ["claude", "antigravity", "codex"])
        XCTAssertEqual(visible[0].limits.map(\.name), ["Weekly", "Fable · Weekly"])
        XCTAssertEqual(visible[1].limits.map(\.name), ["Gemini · 5-hour", "Gemini · Weekly"])
        XCTAssertEqual(visible[2].limits.map(\.name), ["5-hour", "Weekly"])
    }
}
