import Foundation
import XCTest
@testable import Headroom

final class CodexUsageProviderTests: XCTestCase {
    private let fiveHours: TimeInterval = 5 * 3_600
    private let week: TimeInterval = 7 * 86_400

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-codex-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeExecutable(at url: URL, contents: String = "#!/bin/sh\nexit 0\n") throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func makeJWT(payload: [String: Any]) throws -> String {
        func base64URL(_ object: [String: Any]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: object)
            return data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = try base64URL(["alg": "none", "typ": "JWT"])
        let body = try base64URL(payload)
        return "\(header).\(body).sig"
    }

    // MARK: - Installation gating

    func testFetchReturnsEmptyWhenNeitherCodexCLINorAppIsInstalled() async throws {
        let dir = try makeTempDirectory()
        let emptyApps = dir.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyApps, withIntermediateDirectories: true)

        let provider = CodexUsageProvider(
            environmentProvider: { ["HOME": dir.path, "PATH": ""] },
            appURLResolver: { _ in nil },
            systemApplicationsDirectory: emptyApps.path,
            cliBinaryResolver: { _, _ in nil }
        )

        let subscriptions = try await provider.fetch()
        XCTAssertTrue(subscriptions.isEmpty)
    }

    func testDetectsCodexAppInApplicationsOrViaBundleLookup() throws {
        let dir = try makeTempDirectory()
        let appsDir = dir.appendingPathComponent("SystemApps", isDirectory: true)
        let appURL = appsDir.appendingPathComponent("Codex.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)

        let resolved = CodexUsageProvider.resolveCodexAppURL(
            environment: ["HOME": dir.path],
            systemApplicationsDirectory: appsDir.path,
            appURLResolver: { _ in nil }
        )
        XCTAssertEqual(resolved?.path, appURL.path)

        let customApp = dir.appendingPathComponent("Custom/Codex.app", isDirectory: true)
        try FileManager.default.createDirectory(at: customApp, withIntermediateDirectories: true)
        let viaBundleID = CodexUsageProvider.resolveCodexAppURL(
            environment: ["HOME": dir.path],
            systemApplicationsDirectory: dir.appendingPathComponent("Missing").path,
            appURLResolver: { id in
                id == CodexUsageProvider.appBundleIdentifier ? customApp : nil
            }
        )
        XCTAssertEqual(viaBundleID?.path, customApp.path)
    }

    func testResolvesCodexCLIByOverrideAndBundledAppBinary() throws {
        let dir = try makeTempDirectory()
        let overrideBinary = dir.appendingPathComponent("bin/codex")
        try makeExecutable(at: overrideBinary)

        let resolvedOverride = CodexUsageProvider.resolveCLIBinary(
            environment: ["HOME": dir.path, "CODEX_CLI_PATH": overrideBinary.path],
            appURL: nil,
            appURLResolver: { _ in nil }
        )
        XCTAssertEqual(resolvedOverride, overrideBinary.path)

        let appURL = dir.appendingPathComponent("Codex.app", isDirectory: true)
        let bundled = appURL.appendingPathComponent("Contents/Resources/codex")
        try makeExecutable(at: bundled)

        let resolvedBundled = CodexUsageProvider.resolveCLIBinary(
            environment: ["HOME": dir.path, "PATH": ""],
            appURL: appURL,
            appURLResolver: { _ in appURL }
        )
        XCTAssertEqual(resolvedBundled, bundled.path)
    }

    // MARK: - Credentials & config URL resolution

    func testParsesOAuthCredentialsWithSnakeAndCamelCaseAndJWTClaims() throws {
        let exp: Int = 1_900_000_000
        let accessJWT = try makeJWT(payload: ["exp": exp])
        let idJWT = try makeJWT(payload: [
            "https://api.openai.com/auth": ["chatgpt_account_id": "acct-from-jwt"],
        ])

        let json = """
        {
          "OPENAI_API_KEY": "sk-ignored-when-oauth-present",
          "tokens": {
            "accessToken": "\(accessJWT)",
            "refreshToken": "refresh-tok",
            "idToken": "\(idJWT)"
          },
          "last_refresh": "2026-12-09T12:00:00Z"
        }
        """

        let creds = try CodexUsageProvider.parseCredentials(from: Data(json.utf8))
        guard case let .oauth(oauth) = creds else {
            return XCTFail("Expected OAuth credentials, got \(creds)")
        }
        XCTAssertEqual(oauth.accessToken, accessJWT)
        XCTAssertEqual(oauth.refreshToken, "refresh-tok")
        XCTAssertEqual(oauth.accountID, "acct-from-jwt")
        XCTAssertEqual(oauth.expiresAt?.timeIntervalSince1970 ?? 0, Double(exp), accuracy: 0.01)
        XCTAssertFalse(oauth.needsRefresh(now: Date(timeIntervalSince1970: Double(exp - 600))))
        XCTAssertTrue(oauth.needsRefresh(now: Date(timeIntervalSince1970: Double(exp - 120))))
    }

    func testParsesPATAndAPIKeyCredentials() throws {
        let patJSON = #"{"personal_access_token": "pat-123"}"#
        let pat = try CodexUsageProvider.parseCredentials(from: Data(patJSON.utf8))
        XCTAssertEqual(pat, .pat(token: "pat-123", source: .codexHome))

        let apiKeyJSON = #"{"OPENAI_API_KEY": "sk-only"}"#
        let apiKey = try CodexUsageProvider.parseCredentials(from: Data(apiKeyJSON.utf8))
        XCTAssertEqual(apiKey, .apiKey("sk-only"))
    }

    func testLoadsCredentialsFromCodexHomeAndLegacyFallback() throws {
        let dir = try makeTempDirectory()
        let legacyURL = dir.appendingPathComponent(".config/codex/auth.json")
        try FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"tokens":{"access_token":"legacy-tok","refresh_token":"r"}}"#.utf8).write(to: legacyURL)

        let legacy = try CodexUsageProvider.loadCredentials(environment: ["HOME": dir.path])
        guard case let .oauth(legacyOAuth) = legacy else {
            return XCTFail("Expected legacy OAuth credentials")
        }
        XCTAssertEqual(legacyOAuth.accessToken, "legacy-tok")
        XCTAssertEqual(legacyOAuth.source, .legacyCodexHome)

        let customHome = dir.appendingPathComponent("custom-codex")
        let customAuth = customHome.appendingPathComponent("auth.json")
        try FileManager.default.createDirectory(at: customHome, withIntermediateDirectories: true)
        try Data(#"{"tokens":{"access_token":"scoped-tok","refresh_token":"r"}}"#.utf8).write(to: customAuth)

        let scoped = try CodexUsageProvider.loadCredentials(
            environment: ["HOME": dir.path, "CODEX_HOME": customHome.path]
        )
        guard case let .oauth(scopedOAuth) = scoped else {
            return XCTFail("Expected scoped OAuth credentials")
        }
        XCTAssertEqual(scopedOAuth.accessToken, "scoped-tok")
        XCTAssertEqual(scopedOAuth.source, .codexHome)
    }

    func testResolvesUsageURLFromConfigToml() {
        let defaultURL = CodexUsageProvider.resolveUsageURL(environment: [:], configContents: "")
        XCTAssertEqual(defaultURL.absoluteString, "https://chatgpt.com/backend-api/wham/usage")

        let normalizedURL = CodexUsageProvider.resolveUsageURL(
            environment: [:],
            configContents: """
            # comment
            chatgpt_base_url = "https://chatgpt.com/" # trailing comment
            """
        )
        XCTAssertEqual(normalizedURL.absoluteString, "https://chatgpt.com/backend-api/wham/usage")

        let customURL = CodexUsageProvider.resolveUsageURL(
            environment: [:],
            configContents: "chatgpt_base_url = 'https://proxy.example.com/v1/'"
        )
        XCTAssertEqual(customURL.absoluteString, "https://proxy.example.com/v1/api/codex/usage")
    }

    // MARK: - OAuth & RPC response parsing

    func testParsesOAuthPrimaryWeeklyAndSparkLimits() throws {
        let json = """
        {
          "plan_type": "pro",
          "rate_limit": {
            "primary_window": {
              "used_percent": 18,
              "reset_at": 1766948068,
              "limit_window_seconds": 18000
            },
            "secondary_window": {
              "used_percent": 42,
              "reset_at": 1767500000,
              "limit_window_seconds": 604800
            }
          },
          "additional_rate_limits": [
            {
              "limit_name": "GPT-5.3-Codex-Spark",
              "metered_feature": "codex_bengalfox",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 7,
                  "reset_at": 1766948068,
                  "limit_window_seconds": 18000
                },
                "secondary_window": {
                  "used_percent": 25,
                  "reset_at": 1767500000,
                  "limit_window_seconds": 604800
                }
              }
            },
            "malformed-entry-should-not-break-parsing"
          ]
        }
        """

        let limits = try CodexUsageProvider.parseOAuthLimits(from: Data(json.utf8))
        XCTAssertEqual(limits.map(\.id), [
            "codex.5h",
            "codex.weekly",
            "codex.spark.5h",
            "codex.spark.weekly",
        ])
        XCTAssertEqual(limits.map(\.name), [
            "5-hour",
            "Weekly",
            "Spark · 5-hour",
            "Spark · Weekly",
        ])
        XCTAssertEqual(limits[0].used, 0.18, accuracy: 0.0001)
        XCTAssertEqual(limits[1].used, 0.42, accuracy: 0.0001)
        XCTAssertEqual(limits[2].used, 0.07, accuracy: 0.0001)
        XCTAssertEqual(limits[3].used, 0.25, accuracy: 0.0001)
        XCTAssertEqual(limits.map(\.window), [fiveHours, week, fiveHours, week])
    }

    func testNormalizesWeeklyOnlyPrimaryWindow() throws {
        let json = """
        {
          "rate_limit": {
            "primary_window": {
              "used_percent": 30,
              "reset_at": 1767500000,
              "limit_window_seconds": 604800
            }
          }
        }
        """

        let limits = try CodexUsageProvider.parseOAuthLimits(from: Data(json.utf8))
        XCTAssertEqual(limits.count, 1)
        XCTAssertEqual(limits[0].id, "codex.weekly")
        XCTAssertEqual(limits[0].name, "Weekly")
        XCTAssertEqual(limits[0].used, 0.30, accuracy: 0.0001)
        XCTAssertEqual(limits[0].window, week)
    }

    func testParsesRPCLimitsAndAdditionalRateLimits() throws {
        let json = """
        {
          "rateLimits": {
            "limitId": "codex",
            "primary": {
              "usedPercent": 65,
              "windowDurationMins": 10080,
              "resetsAt": 1767500000
            },
            "secondary": {
              "usedPercent": 12,
              "windowDurationMins": 300,
              "resetsAt": 1766948068
            }
          },
          "rateLimitsByLimitId": {
            "codex": {
              "limitId": "codex",
              "primary": { "usedPercent": 65, "windowDurationMins": 10080, "resetsAt": 1767500000 }
            },
            "codex_bengalfox": {
              "limitId": "codex_bengalfox",
              "limitName": "GPT-5.3-Codex-Spark",
              "primary": { "usedPercent": 0, "windowDurationMins": 300, "resetsAt": 0 }
            }
          }
        }
        """

        let limits = try CodexUsageProvider.parseRPCLimits(from: Data(json.utf8))
        // Session (5-hour) is normalized ahead of Weekly even when swapped in RPC payload.
        XCTAssertEqual(limits.map(\.id), ["codex.5h", "codex.weekly", "codex.spark.5h"])
        XCTAssertEqual(limits.map(\.name), ["5-hour", "Weekly", "Spark · 5-hour"])
        XCTAssertEqual(limits[0].used, 0.12, accuracy: 0.0001)
        XCTAssertEqual(limits[1].used, 0.65, accuracy: 0.0001)
        XCTAssertEqual(limits[2].used, 0.0, accuracy: 0.0001)
        XCTAssertNil(limits[2].resetsAt)
    }

    func testFetchFallsBackToCodexAppServerRPCWhenAuthMissing() async throws {
        let dir = try makeTempDirectory()
        let fakeCodex = dir.appendingPathComponent("codex")
        let script = """
        #!/usr/bin/env python3
        import json, sys

        for line in sys.stdin:
            msg = json.loads(line)
            method = msg.get("method")
            if method == "initialize":
                print(json.dumps({"method": "notification/ignored"}), flush=True)
                print(json.dumps({"id": msg["id"], "result": {"serverInfo": {"name": "fake-codex"}}}), flush=True)
            elif method == "account/rateLimits/read":
                print(json.dumps({
                    "id": msg["id"],
                    "result": {
                        "rateLimits": {
                            "limitId": "codex",
                            "primary": {"usedPercent": 24, "windowDurationMins": 300, "resetsAt": 1766948068},
                            "secondary": {"usedPercent": 51, "windowDurationMins": 10080, "resetsAt": 1767500000}
                        }
                    }
                }), flush=True)
        """
        try makeExecutable(at: fakeCodex, contents: script)

        let provider = CodexUsageProvider(
            environmentProvider: { ["HOME": dir.path, "CODEX_CLI_PATH": fakeCodex.path] },
            appURLResolver: { _ in nil },
            systemApplicationsDirectory: dir.appendingPathComponent("NoApps").path,
            cliBinaryResolver: { _, _ in fakeCodex.path }
        )

        let subscriptions = try await provider.fetch()
        XCTAssertEqual(subscriptions.count, 1)
        XCTAssertEqual(subscriptions[0].id, "codex")
        XCTAssertEqual(subscriptions[0].name, "Codex")
        XCTAssertEqual(subscriptions[0].logo, .codex)
        XCTAssertEqual(subscriptions[0].limits.map(\.name), ["5-hour", "Weekly"])
        XCTAssertEqual(subscriptions[0].limits[0].used, 0.24, accuracy: 0.0001)
        XCTAssertEqual(subscriptions[0].limits[1].used, 0.51, accuracy: 0.0001)
    }

    // MARK: - UsageStore gating behavior

    @MainActor
    func testUsageStoreOmitsUninstalledProviderWithoutError() async {
        struct GatedProvider: UsageProvider {
            func fetch() async throws -> [Subscription] { [] }
        }
        struct ActiveProvider: UsageProvider {
            let subscription: Subscription
            func fetch() async throws -> [Subscription] { [subscription] }
        }

        let claude = Subscription(
            id: "claude",
            name: "Claude",
            logo: .claude,
            limits: [Limit(id: "claude.weekly", name: "Weekly", used: 0.1, resetsAt: nil)]
        )
        let store = UsageStore(
            providers: [ActiveProvider(subscription: claude), GatedProvider()],
            startLoop: false
        )

        await store.refresh(force: true)

        XCTAssertEqual(store.subscriptions, [claude])
        XCTAssertNotNil(store.lastUpdated)
        XCTAssertNil(store.lastError)
    }

    @MainActor
    func testUsageStoreDoesNotMarkUpdatedWhenOnlyGatedProviderSucceedsAndSiblingFails() async {
        struct GatedProvider: UsageProvider {
            func fetch() async throws -> [Subscription] { [] }
        }
        struct FailingProvider: UsageProvider {
            struct FakeError: LocalizedError { var errorDescription: String? { "Auth failed" } }
            func fetch() async throws -> [Subscription] { throw FakeError() }
        }

        let store = UsageStore(
            providers: [FailingProvider(), GatedProvider()],
            startLoop: false
        )

        await store.refresh(force: true)

        XCTAssertTrue(store.subscriptions.isEmpty)
        XCTAssertNil(store.lastUpdated)
        XCTAssertEqual(store.lastError, "Auth failed")
    }
}
