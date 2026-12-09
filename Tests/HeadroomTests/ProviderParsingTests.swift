import Foundation
import XCTest
@testable import Headroom

final class ProviderParsingTests: XCTestCase {
    private let fiveHours: TimeInterval = 5 * 3_600
    private let week: TimeInterval = 7 * 86_400

    // MARK: - Claude parsing

    func testClaudeParsesWeeklyAndScopedFableLimits() throws {
        let json = """
        {
          "five_hour": null,
          "seven_day": {
            "utilization": 9.0,
            "utilization_precise": 8.6,
            "resets_at": "2026-12-12T08:00:00.782165+00:00"
          },
          "limits": [
            {
              "kind": "weekly_all",
              "group": "weekly",
              "percent": 9,
              "percent_precise": 8.6,
              "resets_at": "2026-12-12T08:00:00.782165+00:00",
              "scope": null
            },
            {
              "kind": "weekly_scoped",
              "group": "weekly",
              "percent": 16,
              "percent_precise": 15.1,
              "resets_at": "2026-12-12T08:00:00.782390+00:00",
              "scope": {
                "model": {
                  "id": null,
                  "display_name": "Fable"
                }
              }
            }
          ]
        }
        """

        let limits = try ClaudeUsageProvider.parseLimits(from: Data(json.utf8))
        XCTAssertEqual(limits.count, 2)

        XCTAssertEqual(limits[0].id, "claude.weekly")
        XCTAssertEqual(limits[0].name, "Weekly")
        XCTAssertEqual(limits[0].used, 0.086, accuracy: 0.0001)
        XCTAssertNotNil(limits[0].resetsAt)

        XCTAssertEqual(limits[1].id, "claude.weekly.fable")
        XCTAssertEqual(limits[1].name, "Fable · Weekly")
        XCTAssertEqual(limits[1].used, 0.151, accuracy: 0.0001)
        XCTAssertNotNil(limits[1].resetsAt)

        XCTAssertEqual(limits.map(\.window), [week, week])
    }

    func testClaudeParsesFiveHourAndLegacySonnetWindows() throws {
        let json = """
        {
          "five_hour": {
            "utilization": 42.0,
            "resets_at": "2026-12-09T19:00:00Z"
          },
          "seven_day": {
            "utilization": 12.0,
            "resets_at": "2026-12-14T00:00:00Z"
          },
          "seven_day_sonnet": {
            "utilization": 25.0,
            "resets_at": "2026-12-14T00:00:00Z"
          }
        }
        """

        let limits = try ClaudeUsageProvider.parseLimits(from: Data(json.utf8))
        XCTAssertEqual(limits.map(\.name), ["5-hour", "Weekly", "Sonnet · Weekly"])
        XCTAssertEqual(limits[0].used, 0.42, accuracy: 0.0001)
        XCTAssertEqual(limits[1].used, 0.12, accuracy: 0.0001)
        XCTAssertEqual(limits[2].used, 0.25, accuracy: 0.0001)
        XCTAssertEqual(limits.map(\.window), [fiveHours, week, week])
    }

    func testClaudeSkipsAllModelsScopeInLimitsArray() throws {
        let json = """
        {
          "limits": [
            {
              "kind": "weekly_all",
              "group": "weekly",
              "percent": 10,
              "resets_at": "2026-12-14T00:00:00Z"
            },
            {
              "kind": "weekly_scoped",
              "group": "weekly",
              "percent": 10,
              "resets_at": "2026-12-14T00:00:00Z",
              "scope": { "model": { "id": "all-models", "display_name": "All Models" } }
            }
          ]
        }
        """

        let limits = try ClaudeUsageProvider.parseLimits(from: Data(json.utf8))
        XCTAssertEqual(limits.map(\.name), ["Weekly"])
    }

    func testClaudeDecodesHexSecurityOutputAndCredentials() throws {
        let rawJSON = #"{"claudeAiOauth":{"accessToken":"sk-ant-test","expiresAt":1800000000000}}"#
        let hex = Data(rawJSON.utf8).map { String(format: "%02x", $0) }.joined() + "\n"
        let decoded = ClaudeUsageProvider.decodeSecurityOutput(Data(hex.utf8))
        let creds = try ClaudeUsageProvider.parseCredentials(from: decoded)
        XCTAssertEqual(creds.accessToken, "sk-ant-test")
        XCTAssertEqual(creds.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_000_000, accuracy: 0.01)
    }

    func testClaudeDetectsMCPOnlyKeychainPayload() {
        let json = #"{"mcpOAuth":{"someServer":{"accessToken":"abc"}}}"#
        XCTAssertThrowsError(try ClaudeUsageProvider.parseCredentials(from: Data(json.utf8))) { error in
            guard case ClaudeUsageProvider.ProviderError.mcpOnlyCredentials = error else {
                XCTFail("Expected mcpOnlyCredentials, got \(error)")
                return
            }
        }
    }

    // MARK: - Antigravity parsing

    func testAntigravityParsesAndOrdersLiveCLIReport() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.75,
                      "reset_time": "2026-12-15T15:18:50Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.85,
                      "reset_time": "2026-12-09T17:53:11Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 1,
                      "reset_time": "1970-01-01T00:00:00Z"
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 1,
                      "reset_time": "1970-01-01T00:00:00Z"
                    },
                    {
                      "id": "3p-disabled",
                      "name": "Disabled Limit",
                      "window": "weekly",
                      "disabled": true,
                      "remaining_fraction": 0.5,
                      "reset_time": "2026-12-15T00:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let limits = try AntigravityUsageProvider.parseLimits(from: Data(json.utf8))
        XCTAssertEqual(limits.map(\.name), [
            "Gemini · 5-hour",
            "Gemini · Weekly",
            "Claude & GPT · 5-hour",
            "Claude & GPT · Weekly",
        ])

        XCTAssertEqual(limits[0].used, 0.15, accuracy: 0.0001)
        XCTAssertNotNil(limits[0].resetsAt)

        XCTAssertEqual(limits[1].used, 0.25, accuracy: 0.0001)
        XCTAssertNotNil(limits[1].resetsAt)

        XCTAssertEqual(limits[2].used, 0, accuracy: 0.0001)
        XCTAssertNil(limits[2].resetsAt)

        XCTAssertEqual(limits[3].used, 0, accuracy: 0.0001)
        XCTAssertNil(limits[3].resetsAt)

        XCTAssertEqual(limits.map(\.window), [fiveHours, week, fiveHours, week])
    }

    // MARK: - UsageStore partial failure resilience

    @MainActor
    func testUsageStoreKeepsWorkingProviderWhenSiblingFails() async {
        struct WorkingProvider: UsageProvider {
            let subscription: Subscription
            func fetch() async throws -> [Subscription] { [subscription] }
        }
        struct FailingProvider: UsageProvider {
            struct FakeError: LocalizedError { var errorDescription: String? { "Rate limited" } }
            func fetch() async throws -> [Subscription] { throw FakeError() }
        }

        let antigravity = Subscription(
            id: "antigravity",
            name: "Antigravity",
            limits: [Limit(id: "ag.5h", name: "Gemini · 5-hour", used: 0.2, resetsAt: nil)]
        )
        let store = UsageStore(
            providers: [FailingProvider(), WorkingProvider(subscription: antigravity)],
            startLoop: false
        )

        await store.refresh(force: true)

        XCTAssertEqual(store.subscriptions, [antigravity])
        XCTAssertNotNil(store.lastUpdated)
        XCTAssertEqual(store.lastError, "Rate limited")
    }
}
