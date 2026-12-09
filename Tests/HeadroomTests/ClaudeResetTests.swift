import Foundation
import XCTest
@testable import Headroom

/// Reading Claude's limit resets and building the request that spends one.
/// Nothing here may send that request: a spent reset does not come back.
final class ClaudeResetTests: XCTestCase {
    private let now = ISO8601Timestamp.parse("2026-12-09T16:00:00Z")!

    /// Usage with a weekly and a Fable limit, and the given `cedar_ember` block.
    private func usage(resetProgram: String) -> Data {
        Data("""
        {
          "five_hour": null,
          "seven_day": { "utilization": 10.0, "resets_at": "2026-12-12T08:00:00+00:00" },
          "limits": [
            { "kind": "weekly_all", "group": "weekly", "percent": 10,
              "resets_at": "2026-12-12T08:00:00+00:00", "scope": null },
            { "kind": "weekly_scoped", "group": "weekly", "percent": 18,
              "resets_at": "2026-12-12T08:00:00+00:00",
              "scope": { "model": { "id": null, "display_name": "Fable" } } }
          ],
          "cedar_ember": \(resetProgram)
        }
        """.utf8)
    }

    private func grant(
        _ id: String,
        type: String = "weekly",
        left: Int = 1,
        endsAt: String = "\"2026-12-10T22:00:00+00:00\"",
        paused: Bool = false,
        usableNow: Bool = true,
        givesBackWeekly: Bool = false
    ) -> String {
        """
        { "id": "\(id)", "resets_total": 1, "resets_left": \(left), "ends_at": \(endsAt),
          "clears": ["seven_day"], "paused": \(paused), "usable_now": \(usableNow),
          "type": "\(type)", "gives_back_weekly": \(givesBackWeekly) }
        """
    }

    // MARK: - Reading

    func testAttachesWeeklyAndFableResetsToTheirLimits() throws {
        // The shape of a live response: one weekly reset and three Fable resets.
        let program = """
        {
          "eligible": true,
          "grants": [
            \(grant("full-reset-2611")),
            \(grant("launch-2610-fable", type: "full", endsAt: "\"2027-03-09T07:59:00+00:00\"", givesBackWeekly: true)),
            \(grant("launch-2610-fable-12mo", type: "full", endsAt: "\"2027-03-09T07:59:00+00:00\"", givesBackWeekly: true)),
            \(grant("launch-2610-fable-6mo", type: "full", endsAt: "\"2027-03-09T07:59:00+00:00\"", givesBackWeekly: true))
          ],
          "next_grant_id": "full-reset-2611"
        }
        """
        let limits = try ClaudeUsageProvider.parseLimits(from: usage(resetProgram: program), now: now)

        XCTAssertEqual(limits.map(\.id), ["claude.weekly", "claude.weekly.fable"])
        XCTAssertEqual(limits[0].reset, LimitReset(
            id: "full-reset-2611",
            remaining: 1,
            expiresAt: ISO8601Timestamp.parse("2026-12-10T22:00:00Z")
        ))
        XCTAssertEqual(limits[1].reset, LimitReset(
            id: "launch-2610-fable",
            remaining: 3,
            expiresAt: ISO8601Timestamp.parse("2027-03-09T07:59:00Z")
        ))
    }

    func testLeavesOutGrantsThatCannotBeUsedNow() throws {
        let program = """
        {
          "eligible": true,
          "grants": [
            \(grant("paused", paused: true)),
            \(grant("not-usable", usableNow: false)),
            \(grant("expired", endsAt: "\"2026-12-09T15:00:00+00:00\"")),
            \(grant("spent", left: 0)),
            \(grant("good", left: 2, endsAt: "null"))
          ],
          "next_grant_id": "good"
        }
        """
        let limits = try ClaudeUsageProvider.parseLimits(from: usage(resetProgram: program), now: now)
        XCTAssertEqual(limits[0].reset, LimitReset(id: "good", remaining: 2, expiresAt: nil))
        XCTAssertNil(limits[1].reset)
    }

    func testOffersNoResetWhenNotEligibleOrNoNextGrant() throws {
        let ineligible = """
        { "eligible": false, "grants": [\(grant("a"))], "next_grant_id": "a" }
        """
        let noNext = """
        { "eligible": true, "grants": [\(grant("a"))], "next_grant_id": null }
        """
        for program in [ineligible, noNext, "null"] {
            let limits = try ClaudeUsageProvider.parseLimits(from: usage(resetProgram: program), now: now)
            XCTAssertEqual(limits.map(\.reset), [nil, nil])
        }
    }

    func testUnreadableResetBlockDoesNotBreakUsage() throws {
        let program = """
        { "eligible": "maybe", "grants": 3 }
        """
        let limits = try ClaudeUsageProvider.parseLimits(from: usage(resetProgram: program), now: now)
        XCTAssertEqual(limits.map(\.name), ["Weekly", "Fable · Weekly"])
        XCTAssertEqual(limits.map(\.reset), [nil, nil])
    }

    func testFullResetServesFiveHourAndWeeklyLimits() throws {
        let json = """
        {
          "five_hour": { "utilization": 42.0, "resets_at": "2026-12-09T19:00:00Z" },
          "seven_day": { "utilization": 12.0, "resets_at": "2026-12-14T00:00:00Z" },
          "cedar_ember": { "eligible": true, "grants": [\(grant("everything", type: "full"))], "next_grant_id": "everything" }
        }
        """
        let limits = try ClaudeUsageProvider.parseLimits(from: Data(json.utf8), now: now)
        XCTAssertEqual(limits.map(\.reset?.id), ["everything", "everything"])
    }

    // MARK: - The claim request (built, never sent)

    func testClaimRequestMatchesWhatTheCLISends() throws {
        let request = try ClaudeUsageProvider.resetRequest(
            organization: "0f0e0d0c-1111-2222-3333-444455556666",
            grantID: "full-reset-2611",
            requestID: "9d2f3c1a-0000-4000-8000-000000000001",
            accessToken: "sk-ant-test",
            userAgent: "claude-cli/2.1.340 (external, cli)"
        )

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://api.anthropic.com/api/organizations/0f0e0d0c-1111-2222-3333-444455556666/reset_rate_limits"
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-ant-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), "oauth-2025-04-20")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "claude-cli/2.1.340 (external, cli)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let body = try XCTUnwrap(request.httpBody)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(fields, [
            "program": "cedar_ember",
            "grant_id": "full-reset-2611",
            "request_id": "9d2f3c1a-0000-4000-8000-000000000001",
        ])
    }

    func testClaimRequestRefusesMalformedIDs() {
        for (grantID, requestID) in [("Has Spaces", "ok"), ("", "ok"), ("ok", "not/ok"), ("ok", "")] {
            XCTAssertThrowsError(try ClaudeUsageProvider.resetRequest(
                organization: "org",
                grantID: grantID,
                requestID: requestID,
                accessToken: "t",
                userAgent: "ua"
            ))
        }
    }

    func testParsesClaimResults() throws {
        func result(_ raw: String) throws -> ClaudeUsageProvider.ClaimResult {
            try ClaudeUsageProvider.parseClaimResult(from: Data(#"{"result":"\#(raw)"}"#.utf8))
        }
        XCTAssertEqual(try result("reset"), .reset)
        XCTAssertEqual(try result("already_used"), .alreadyUsed)
        XCTAssertEqual(try result("not_limited"), .notLimited)
        XCTAssertEqual(try result("cooldown"), .cooldown)
        XCTAssertEqual(try result("ineligible"), .ineligible)
        XCTAssertEqual(try result("unavailable"), .unavailable)
        XCTAssertThrowsError(try result("something_new"))
        XCTAssertThrowsError(try ClaudeUsageProvider.parseClaimResult(from: Data("{}".utf8)))
    }

    // MARK: - Organization

    func testReadsOrganizationFromCredentialsAndAccountConfig() throws {
        let credentials = try ClaudeUsageProvider.parseCredentials(from: Data(
            #"{"claudeAiOauth":{"accessToken":"sk-ant-test","organizationUuid":" org-1 "}}"#.utf8
        ))
        XCTAssertEqual(credentials.organizationID, "org-1")

        let older = try ClaudeUsageProvider.parseCredentials(from: Data(
            #"{"claudeAiOauth":{"accessToken":"sk-ant-test"}}"#.utf8
        ))
        XCTAssertNil(older.organizationID)

        XCTAssertEqual(
            ClaudeUsageProvider.parseOrganizationID(
                fromAccountConfig: Data(#"{"oauthAccount":{"organizationUuid":"org-2"}}"#.utf8)
            ),
            "org-2"
        )
        XCTAssertNil(ClaudeUsageProvider.parseOrganizationID(fromAccountConfig: Data("{}".utf8)))
        XCTAssertEqual(
            ClaudeUsageProvider.accountConfigURL(environment: ["CLAUDE_CONFIG_DIR": "/tmp/cfg"]).path,
            "/tmp/cfg/.claude.json"
        )
    }

    // MARK: - Store

    @MainActor
    func testStoreSendsTheResetToTheProviderThatReportedTheLimit() async {
        actor Recorder {
            private(set) var used: [String] = []
            func record(_ id: String) { used.append(id) }
        }
        struct FakeProvider: UsageProvider {
            let limitID: String
            let recorder: Recorder
            func fetch() async throws -> [Subscription] {
                let cleared = await recorder.used.contains(limitID)
                return [Subscription(id: limitID, name: limitID, limits: [
                    Limit(id: limitID, name: limitID, used: cleared ? 0 : 0.5, resetsAt: nil,
                          reset: cleared ? nil : LimitReset(id: "grant", remaining: 1)),
                ])]
            }
            func useReset(on limit: Limit) async throws {
                await recorder.record(limit.id)
            }
        }
        struct ReadOnlyProvider: UsageProvider {
            func fetch() async throws -> [Subscription] {
                [Subscription(id: "plain", name: "Plain", limits: [Limit(id: "plain.weekly", name: "Weekly", used: 0.3, resetsAt: nil)])]
            }
        }

        let first = Recorder(), second = Recorder()
        let store = UsageStore(
            providers: [
                FakeProvider(limitID: "a", recorder: first),
                ReadOnlyProvider(),
                FakeProvider(limitID: "b", recorder: second),
            ],
            startLoop: false
        )
        await store.refresh(force: true)
        let limit = store.subscriptions[2].limits[0]

        let used = await store.useReset(on: limit)

        XCTAssertTrue(used)
        let firstUsed = await first.used, secondUsed = await second.used
        XCTAssertEqual(firstUsed, [])
        XCTAssertEqual(secondUsed, ["b"])
        // The store fetched again and shows the cleared limit.
        XCTAssertEqual(store.subscriptions[2].limits[0].used, 0)
        XCTAssertNil(store.subscriptions[2].limits[0].reset)

        // A provider without resets reports the failure and nothing is spent.
        let refused = await store.useReset(on: store.subscriptions[1].limits[0])
        XCTAssertFalse(refused)
        XCTAssertEqual(store.lastError, UsageError.resetsUnsupported.errorDescription)
    }
}
