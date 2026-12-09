import AppKit
import Foundation
import OSLog

// Codex OAuth/PAT usage endpoint, auth.json parsing, window normalization, and
// `codex app-server` JSON-RPC fallback adapted from CodexBar
// (https://github.com/steipete/CodexBar), MIT License, Copyright (c) 2026 Peter Steinberger.

/// Fetches live Codex usage limits via ChatGPT's usage endpoint (`wham/usage`)
/// using credentials owned by the Codex CLI / desktop app (`~/.codex/auth.json`),
/// falling back to `codex app-server` JSON-RPC when credentials are missing or stale.
///
/// Returns no subscriptions when neither the Codex CLI nor the Codex desktop app
/// is installed, gating the Codex section on what the user actually has.
struct CodexUsageProvider: UsageProvider {
    enum ProviderError: LocalizedError, Sendable {
        case missingCredentials
        case notSignedIn
        case sessionExpired
        case apiKeyUnsupported
        case rateLimited(retryAfter: Date?)
        case httpError(Int)
        case rpcFailed(String)
        case emptyUsage
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .missingCredentials, .notSignedIn:
                return "Codex not signed in — run `codex login`"
            case .sessionExpired:
                return "Codex session expired — run `codex login`"
            case .apiKeyUnsupported:
                return "Codex API key accounts don’t report usage limits"
            case .rateLimited:
                return "Codex rate limited — try again shortly"
            case let .httpError(code):
                return "Codex returned HTTP \(code)"
            case let .rpcFailed(detail):
                return "Codex CLI failed: \(detail)"
            case .emptyUsage:
                return "Codex returned no usage limits"
            case .invalidResponse:
                return "Couldn’t read Codex usage"
            }
        }
    }

    typealias AppURLResolver = @Sendable (String) -> URL?
    typealias CLIBinaryResolver = @Sendable ([String: String], URL?) -> String?

    static let appBundleIdentifier = "com.openai.codex"

    private static let log = Logger(subsystem: "io.github.rso.headroom", category: "codex")
    private static let defaultChatGPTBaseURL = "https://chatgpt.com/backend-api"
    private static let chatGPTUsagePath = "/wham/usage"
    private static let codexUsagePath = "/api/codex/usage"
    private static let patWhoamiURL = URL(string: "https://auth.openai.com/api/accounts/v1/user-auth-credential/whoami")!
    private static let patOriginator = "codex_cli_rs"
    private static let defaultRateLimitCooldown: TimeInterval = 300
    private static let jwtExpirationRange: ClosedRange<Int64> = -8_334_601_228_800...8_210_266_876_799

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static let state = ProviderState()

    private let environmentProvider: @Sendable () -> [String: String]
    private let appURLResolver: AppURLResolver
    private let systemApplicationsDirectory: String
    private let cliBinaryResolver: CLIBinaryResolver

    init(
        environmentProvider: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
        appURLResolver: @escaping AppURLResolver = { bundleID in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        },
        systemApplicationsDirectory: String = "/Applications",
        cliBinaryResolver: @escaping CLIBinaryResolver = { env, appURL in
            Self.resolveCLIBinary(environment: env, appURL: appURL)
        }
    ) {
        self.environmentProvider = environmentProvider
        self.appURLResolver = appURLResolver
        self.systemApplicationsDirectory = systemApplicationsDirectory
        self.cliBinaryResolver = cliBinaryResolver
    }

    func fetch() async throws -> [Subscription] {
        let environment = environmentProvider()
        let appURL = Self.resolveCodexAppURL(
            environment: environment,
            systemApplicationsDirectory: systemApplicationsDirectory,
            appURLResolver: appURLResolver
        )
        let cliBinary = cliBinaryResolver(environment, appURL)
        guard appURL != nil || cliBinary != nil else {
            return []
        }

        let loadedCredentials: Credentials?
        do {
            loadedCredentials = try await Self.loadCredentialsWithRetry(environment: environment)
        } catch ProviderError.missingCredentials {
            loadedCredentials = nil
        }

        if let credentials = loadedCredentials {
            switch credentials {
            case let .pat(token, _):
                do {
                    let limits = try await Self.fetchUsageWithPAT(
                        token: token,
                        cliBinary: cliBinary,
                        environment: environment
                    )
                    return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
                } catch ProviderError.sessionExpired {
                    if let cliBinary {
                        let limits = try await Self.fetchUsageViaRPC(binary: cliBinary, environment: environment)
                        return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
                    }
                    throw ProviderError.sessionExpired
                }

            case let .oauth(oauth):
                if !oauth.needsRefresh() {
                    do {
                        let limits = try await Self.fetchUsageWithOAuth(
                            credentials: oauth,
                            environment: environment
                        )
                        return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
                    } catch ProviderError.sessionExpired {
                        if let cliBinary {
                            let limits = try await Self.fetchUsageViaRPC(binary: cliBinary, environment: environment)
                            return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
                        }
                        throw ProviderError.sessionExpired
                    }
                }

                // Never consume Codex's shared refresh token directly (which rotates and breaks
                // Codex CLI/app). Ask `codex app-server` to read rate limits and refresh natively.
                Self.log.info("Codex access token needs refresh; delegating to codex app-server")
                if let cliBinary {
                    let limits = try await Self.fetchUsageViaRPC(binary: cliBinary, environment: environment)
                    return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
                }
                throw ProviderError.sessionExpired

            case .apiKey:
                if let cliBinary,
                   let limits = try? await Self.fetchUsageViaRPC(binary: cliBinary, environment: environment)
                {
                    return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
                }
                throw ProviderError.apiKeyUnsupported
            }
        }

        // No auth.json found — Codex may still hold credentials via another store (e.g. Keychain),
        // so try `codex app-server` when a binary is available.
        if let cliBinary {
            let limits = try await Self.fetchUsageViaRPC(binary: cliBinary, environment: environment)
            return [Subscription(id: "codex", name: "Codex", logo: .codex, limits: limits)]
        }

        throw ProviderError.notSignedIn
    }

    // MARK: - Installation detection

    static func isInstalled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        systemApplicationsDirectory: String = "/Applications",
        appURLResolver: AppURLResolver = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> Bool {
        let appURL = resolveCodexAppURL(
            environment: environment,
            fileManager: fileManager,
            systemApplicationsDirectory: systemApplicationsDirectory,
            appURLResolver: appURLResolver
        )
        if appURL != nil { return true }
        return resolveCLIBinary(
            environment: environment,
            fileManager: fileManager,
            appURL: nil
        ) != nil
    }

    static func resolveCodexAppURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        systemApplicationsDirectory: String = "/Applications",
        appURLResolver: AppURLResolver = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> URL? {
        if let appURL = appURLResolver(appBundleIdentifier),
           fileManager.fileExists(atPath: appURL.path)
        {
            return appURL
        }
        let home = environment["HOME"] ?? fileManager.homeDirectoryForCurrentUser.path
        let candidates = [
            URL(fileURLWithPath: home).appendingPathComponent("Applications/Codex.app", isDirectory: true),
            URL(fileURLWithPath: systemApplicationsDirectory).appendingPathComponent("Codex.app", isDirectory: true),
        ]
        for candidate in candidates where fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    static func resolveCLIBinary(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        appURL: URL? = nil,
        appURLResolver: AppURLResolver = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    ) -> String? {
        if let override = nonEmpty(environment["CODEX_CLI_PATH"]),
           fileManager.isExecutableFile(atPath: override)
        {
            return override
        }
        if let fromPath = CLIProcess.resolveBinary(
            named: "codex",
            environment: environment,
            fileManager: fileManager
        ) {
            return fromPath
        }
        let resolvedAppURL = appURL ?? resolveCodexAppURL(
            environment: environment,
            fileManager: fileManager,
            appURLResolver: appURLResolver
        )
        if let resolvedAppURL {
            let bundled = resolvedAppURL.appendingPathComponent("Contents/Resources/codex").path
            if fileManager.isExecutableFile(atPath: bundled) {
                return bundled
            }
        }
        return nil
    }

    // MARK: - Paths & usage URL resolution

    static func codexHomeURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        let home = environment["HOME"] ?? fileManager.homeDirectoryForCurrentUser.path
        if let configured = nonEmpty(environment["CODEX_HOME"]) {
            let expanded: String
            if configured == "~" {
                expanded = home
            } else if configured.hasPrefix("~/") {
                expanded = URL(fileURLWithPath: home, isDirectory: true)
                    .appendingPathComponent(String(configured.dropFirst(2)), isDirectory: true)
                    .path
            } else {
                expanded = configured
            }
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".codex", isDirectory: true)
    }

    static func authFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        codexHomeURL(environment: environment, fileManager: fileManager)
            .appendingPathComponent("auth.json")
    }

    static func legacyAuthFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        let home = environment["HOME"] ?? fileManager.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent(".config/codex/auth.json")
    }

    static func configFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        codexHomeURL(environment: environment, fileManager: fileManager)
            .appendingPathComponent("config.toml")
    }

    static func resolveUsageURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        configContents: String? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let rawConfig = configContents ?? (try? String(
            contentsOf: configFileURL(environment: environment, fileManager: fileManager),
            encoding: .utf8
        ))
        let configuredBase = rawConfig.flatMap(parseChatGPTBaseURL(from:)) ?? defaultChatGPTBaseURL
        let normalized = normalizeChatGPTBaseURL(configuredBase)
        let path = normalized.contains("/backend-api") ? chatGPTUsagePath : codexUsagePath
        return URL(string: normalized + path) ?? URL(string: defaultChatGPTBaseURL + chatGPTUsagePath)!
    }

    private static func normalizeChatGPTBaseURL(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = defaultChatGPTBaseURL
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.hasPrefix("https://chatgpt.com") || trimmed.hasPrefix("https://chat.openai.com"),
           !trimmed.contains("/backend-api")
        {
            trimmed += "/backend-api"
        }
        return trimmed
    }

    private static func parseChatGPTBaseURL(from contents: String) -> String? {
        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
            let trimmed = line?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard key == "chatgpt_base_url" else { continue }
            var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if (value.hasPrefix("\"") && value.hasSuffix("\""))
                || (value.hasPrefix("'") && value.hasSuffix("'"))
            {
                value = String(value.dropFirst().dropLast())
            }
            return nonEmpty(value)
        }
        return nil
    }

    // MARK: - Credentials loading (owned by Codex CLI / Codex app)

    enum CredentialSource: Equatable, Sendable {
        case codexHome
        case legacyCodexHome
    }

    struct OAuthCredentials: Equatable, Sendable {
        let accessToken: String
        let refreshToken: String
        let idToken: String?
        let accountID: String?
        let lastRefresh: Date?
        let expiresAt: Date?
        let source: CredentialSource

        func needsRefresh(now: Date = Date()) -> Bool {
            if let expiresAt {
                let window: TimeInterval = source == .codexHome ? 5 * 60 : 60
                return expiresAt.timeIntervalSince(now) <= window
            }
            guard let lastRefresh else { return true }
            return now.timeIntervalSince(lastRefresh) > 8 * 86_400
        }
    }

    enum Credentials: Equatable, Sendable {
        case pat(token: String, source: CredentialSource)
        case oauth(OAuthCredentials)
        case apiKey(String)
    }

    static func loadCredentials(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) throws -> Credentials {
        let primaryURL = authFileURL(environment: environment, fileManager: fileManager)
        if let data = try? Data(contentsOf: primaryURL) {
            return try parseCredentials(from: data, source: .codexHome)
        }
        // Only fall back to legacy `~/.config/codex/auth.json` when CODEX_HOME is unset
        // and the primary auth file does not exist.
        if nonEmpty(environment["CODEX_HOME"]) == nil {
            let legacyURL = legacyAuthFileURL(environment: environment, fileManager: fileManager)
            if let data = try? Data(contentsOf: legacyURL) {
                return try parseCredentials(from: data, source: .legacyCodexHome)
            }
        }
        throw ProviderError.missingCredentials
    }

    private static func loadCredentialsWithRetry(
        environment: [String: String]
    ) async throws -> Credentials {
        var retriesRemaining = 2
        while true {
            try Task.checkCancellation()
            do {
                let credentials = try loadCredentials(environment: environment)
                if case let .oauth(oauth) = credentials,
                   oauth.source == .codexHome,
                   oauth.needsRefresh(),
                   retriesRemaining > 0
                {
                    retriesRemaining -= 1
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                return credentials
            } catch ProviderError.missingCredentials {
                throw ProviderError.missingCredentials
            } catch {
                guard retriesRemaining > 0 else { throw error }
                retriesRemaining -= 1
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    static func parseCredentials(
        from data: Data,
        source: CredentialSource = .codexHome
    ) throws -> Credentials {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.invalidResponse
        }

        if let pat = nonEmpty(json["personal_access_token"] as? String)
            ?? nonEmpty(json["personalAccessToken"] as? String)
        {
            return .pat(token: pat, source: source)
        }

        if let tokens = json["tokens"] as? [String: Any],
           let accessToken = nonEmpty(stringValue(in: tokens, snakeCase: "access_token", camelCase: "accessToken"))
        {
            let refreshToken = nonEmpty(stringValue(in: tokens, snakeCase: "refresh_token", camelCase: "refreshToken")) ?? ""
            let idToken = nonEmpty(stringValue(in: tokens, snakeCase: "id_token", camelCase: "idToken"))
            let accountID = nonEmpty(stringValue(in: tokens, snakeCase: "account_id", camelCase: "accountId"))
                ?? accountIDFromJWT(idToken: idToken, accessToken: accessToken)
            let lastRefresh = parseLastRefresh(from: json["last_refresh"] ?? json["lastRefresh"])
            let expiresAt = source == .codexHome ? expirationFromJWT(accessToken: accessToken) : nil

            return .oauth(OAuthCredentials(
                accessToken: accessToken,
                refreshToken: refreshToken,
                idToken: idToken,
                accountID: accountID,
                lastRefresh: lastRefresh,
                expiresAt: expiresAt,
                source: source
            ))
        }

        if let apiKey = nonEmpty(json["OPENAI_API_KEY"] as? String) {
            return .apiKey(apiKey)
        }

        throw ProviderError.missingCredentials
    }

    private static func stringValue(
        in dictionary: [String: Any],
        snakeCase: String,
        camelCase: String
    ) -> String? {
        (dictionary[snakeCase] as? String) ?? (dictionary[camelCase] as? String)
    }

    private static func parseLastRefresh(from raw: Any?) -> Date? {
        if let string = raw as? String {
            return ISO8601Timestamp.parse(string)
        }
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            guard value.isFinite, value > 0 else { return nil }
            let seconds = value > 10_000_000_000 ? value / 1000.0 : value
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    private static func decodeJWTPayload(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var encoded = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func accountIDFromJWT(idToken: String?, accessToken: String) -> String? {
        for token in [idToken, accessToken].compactMap({ $0 }) {
            guard let payload = decodeJWTPayload(token) else { continue }
            if let accountID = nonEmpty(payload["chatgpt_account_id"] as? String) {
                return accountID
            }
            if let auth = payload["https://api.openai.com/auth"] as? [String: Any],
               let accountID = nonEmpty(auth["chatgpt_account_id"] as? String)
            {
                return accountID
            }
            if let organizations = payload["organizations"] as? [[String: Any]],
               let accountID = organizations.compactMap({ nonEmpty($0["id"] as? String) }).first
            {
                return accountID
            }
        }
        return nil
    }

    private static func expirationFromJWT(accessToken: String) -> Date? {
        guard let payload = decodeJWTPayload(accessToken) else { return nil }
        let exp: Int64?
        if let value = payload["exp"] as? Int64 {
            exp = value
        } else if let value = payload["exp"] as? Int {
            exp = Int64(value)
        } else if let number = payload["exp"] as? NSNumber {
            let doubleValue = number.doubleValue
            exp = (doubleValue.isFinite && doubleValue.rounded() == doubleValue) ? Int64(doubleValue) : nil
        } else {
            exp = nil
        }
        guard let exp, jwtExpirationRange.contains(exp) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(exp))
    }

    // MARK: - HTTP fetch (OAuth & PAT)

    private static func fetchUsageWithOAuth(
        credentials: OAuthCredentials,
        environment: [String: String]
    ) async throws -> [Limit] {
        try await enforceRateLimitCooldown()

        var request = URLRequest(
            url: resolveUsageURL(environment: environment),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 25
        )
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("Headroom", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountID = nonEmpty(credentials.accountID) {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let data = try await performUsageRequest(request)
        return try parseOAuthLimits(from: data)
    }

    private static func fetchUsageWithPAT(
        token: String,
        cliBinary: String?,
        environment: [String: String]
    ) async throws -> [Limit] {
        try await enforceRateLimitCooldown()

        let userAgent = await patUserAgent(cliBinary: cliBinary)
        let accountID = try await fetchPATAccountID(token: token, userAgent: userAgent)

        var request = URLRequest(
            url: resolveUsageURL(environment: environment),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 25
        )
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(patOriginator, forHTTPHeaderField: "originator")
        if let accountID {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let data = try await performUsageRequest(request)
        return try parseOAuthLimits(from: data)
    }

    private static func fetchPATAccountID(token: String, userAgent: String) async throws -> String? {
        struct WhoamiResponse: Decodable {
            let chatgptAccountId: String?
            enum CodingKeys: String, CodingKey {
                case chatgptAccountId = "chatgpt_account_id"
            }
        }

        var request = URLRequest(
            url: patWhoamiURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 20
        )
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(patOriginator, forHTTPHeaderField: "originator")

        let data = try await performUsageRequest(request)
        guard let decoded = try? JSONDecoder().decode(WhoamiResponse.self, from: data) else {
            return nil
        }
        return nonEmpty(decoded.chatgptAccountId)
    }

    private static func enforceRateLimitCooldown() async throws {
        if !RefreshContext.isUserInitiated,
           let blockedUntil = await state.rateLimitBlockedUntil(now: Date())
        {
            Self.log.info("Skipping Codex fetch while rate-limit cooldown is active until \(blockedUntil)")
            throw ProviderError.rateLimited(retryAfter: blockedUntil)
        }
    }

    private static func performUsageRequest(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.invalidResponse
        }
        switch http.statusCode {
        case 200...299:
            await state.clearRateLimit()
            return data
        case 401:
            throw ProviderError.sessionExpired
        case 429:
            let retryAfter = ClaudeUsageProvider.parseRetryAfter(from: http)
            let blockedUntil = await state.recordRateLimit(
                retryAfter: retryAfter,
                defaultCooldown: defaultRateLimitCooldown
            )
            Self.log.warning("Codex usage rate-limited (HTTP 429) until \(blockedUntil)")
            throw ProviderError.rateLimited(retryAfter: blockedUntil)
        default:
            Self.log.error("Codex usage request failed with HTTP \(http.statusCode)")
            throw ProviderError.httpError(http.statusCode)
        }
    }

    private static func patUserAgent(cliBinary: String?) async -> String {
        let version = await detectCLIVersion(cliBinary: cliBinary)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        if let version {
            return "\(patOriginator)/\(version) (Mac OS \(osString); \(arch))"
        }
        return "\(patOriginator) (Mac OS \(osString); \(arch))"
    }

    private static func detectCLIVersion(cliBinary: String?) async -> String? {
        if let cached = await state.cachedCLIVersion() {
            return cached
        }
        guard let cliBinary else { return nil }
        var detected: String?
        if let output = try? await CLIProcess.run(executable: cliBinary, arguments: ["--version"], timeout: 5),
           output.exitCode == 0,
           let text = String(data: output.stdout, encoding: .utf8)
        {
            let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 2, parts[0].caseInsensitiveCompare("codex-cli") == .orderedSame {
                detected = nonEmpty(parts[1])
            } else {
                detected = nonEmpty(parts.first)
            }
        }
        if let detected {
            await state.setCLIVersion(detected)
        }
        return detected
    }

    // MARK: - Local CLI RPC fallback (`codex app-server`)

    private static func fetchUsageViaRPC(
        binary: String,
        environment: [String: String]
    ) async throws -> [Limit] {
        let resultData = try await CodexRPCClient.fetchRateLimitsResult(
            executable: binary,
            environment: environment
        )
        return try parseRPCLimits(from: resultData)
    }

    // MARK: - Response parsing & window normalization

    struct RawWindow: Equatable, Sendable {
        let usedPercent: Double
        let resetsAt: Date?
        let windowSeconds: Int?
    }

    struct RawAdditionalLimit: Equatable, Sendable {
        let limitName: String?
        let meteredFeature: String?
        let primary: RawWindow?
        let secondary: RawWindow?
    }

    /// Parses OAuth / PAT `wham/usage` JSON into Headroom limits.
    static func parseOAuthLimits(from data: Data) throws -> [Limit] {
        struct WindowSnapshot: Decodable {
            let usedPercent: Double
            let resetAt: Double?
            let limitWindowSeconds: Int?

            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent"
                case resetAt = "reset_at"
                case limitWindowSeconds = "limit_window_seconds"
            }

            var rawWindow: RawWindow? {
                guard usedPercent.isFinite else { return nil }
                let date: Date? = if let resetAt, resetAt.isFinite, resetAt > 0 {
                    Date(timeIntervalSince1970: resetAt)
                } else {
                    nil
                }
                let seconds = limitWindowSeconds.flatMap { $0 > 0 ? $0 : nil }
                return RawWindow(usedPercent: usedPercent, resetsAt: date, windowSeconds: seconds)
            }
        }

        struct RateLimitDetails: Decodable {
            let primaryWindow: Lossy<WindowSnapshot>?
            let secondaryWindow: Lossy<WindowSnapshot>?

            enum CodingKeys: String, CodingKey {
                case primaryWindow = "primary_window"
                case secondaryWindow = "secondary_window"
            }
        }

        struct AdditionalRateLimit: Decodable {
            let limitName: String?
            let meteredFeature: String?
            let rateLimit: Lossy<RateLimitDetails>?

            enum CodingKeys: String, CodingKey {
                case limitName = "limit_name"
                case meteredFeature = "metered_feature"
                case rateLimit = "rate_limit"
            }
        }

        struct UsageResponse: Decodable {
            let rateLimit: RateLimitDetails?
            let additionalRateLimits: Lossy<[Lossy<AdditionalRateLimit>]>?

            enum CodingKeys: String, CodingKey {
                case rateLimit = "rate_limit"
                case additionalRateLimits = "additional_rate_limits"
            }
        }

        let response: UsageResponse
        do {
            response = try JSONDecoder().decode(UsageResponse.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }

        let additional = (response.additionalRateLimits?.value ?? [])
            .compactMap(\.value)
            .map { entry in
                RawAdditionalLimit(
                    limitName: entry.limitName,
                    meteredFeature: entry.meteredFeature,
                    primary: entry.rateLimit?.value?.primaryWindow?.value?.rawWindow,
                    secondary: entry.rateLimit?.value?.secondaryWindow?.value?.rawWindow
                )
            }

        return try buildLimits(
            primary: response.rateLimit?.primaryWindow?.value?.rawWindow,
            secondary: response.rateLimit?.secondaryWindow?.value?.rawWindow,
            additional: additional
        )
    }

    /// Parses the `result` payload of `account/rateLimits/read` from `codex app-server`.
    static func parseRPCLimits(from data: Data) throws -> [Limit] {
        struct RPCWindow: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?

            enum CodingKeys: String, CodingKey {
                case usedPercent
                case usedPercentSnake = "used_percent"
                case windowDurationMins
                case windowDurationMinsSnake = "window_duration_mins"
                case resetsAt
                case resetsAtSnake = "resets_at"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if let value = try? container.decode(Double.self, forKey: .usedPercent) {
                    usedPercent = value
                } else {
                    usedPercent = try container.decode(Double.self, forKey: .usedPercentSnake)
                }
                windowDurationMins = (try? container.decodeIfPresent(Int.self, forKey: .windowDurationMins))
                    ?? (try? container.decodeIfPresent(Int.self, forKey: .windowDurationMinsSnake))
                resetsAt = (try? container.decodeIfPresent(Double.self, forKey: .resetsAt))
                    ?? (try? container.decodeIfPresent(Double.self, forKey: .resetsAtSnake))
            }

            var rawWindow: RawWindow? {
                guard usedPercent.isFinite else { return nil }
                let date: Date? = if let resetsAt, resetsAt.isFinite, resetsAt > 0 {
                    Date(timeIntervalSince1970: resetsAt)
                } else {
                    nil
                }
                let seconds = windowDurationMins.flatMap { $0 > 0 ? $0 * 60 : nil }
                return RawWindow(usedPercent: usedPercent, resetsAt: date, windowSeconds: seconds)
            }
        }

        struct RPCSnapshot: Decodable {
            let limitId: String?
            let limitName: String?
            let primary: Lossy<RPCWindow>?
            let secondary: Lossy<RPCWindow>?

            enum CodingKeys: String, CodingKey {
                case limitId
                case limitIdSnake = "limit_id"
                case limitName
                case limitNameSnake = "limit_name"
                case primary
                case secondary
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                limitId = (try? container.decodeIfPresent(String.self, forKey: .limitId))
                    ?? (try? container.decodeIfPresent(String.self, forKey: .limitIdSnake))
                limitName = (try? container.decodeIfPresent(String.self, forKey: .limitName))
                    ?? (try? container.decodeIfPresent(String.self, forKey: .limitNameSnake))
                primary = try? container.decodeIfPresent(Lossy<RPCWindow>.self, forKey: .primary)
                secondary = try? container.decodeIfPresent(Lossy<RPCWindow>.self, forKey: .secondary)
            }
        }

        struct RPCResponse: Decodable {
            let rateLimits: RPCSnapshot?
            let rateLimitsByLimitId: [String: Lossy<RPCSnapshot>]?

            enum CodingKeys: String, CodingKey {
                case rateLimits
                case rateLimitsSnake = "rate_limits"
                case rateLimitsByLimitId
                case rateLimitsByLimitIdSnake = "rate_limits_by_limit_id"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                rateLimits = (try? container.decodeIfPresent(RPCSnapshot.self, forKey: .rateLimits))
                    ?? (try? container.decodeIfPresent(RPCSnapshot.self, forKey: .rateLimitsSnake))
                rateLimitsByLimitId = (try? container.decodeIfPresent(
                    [String: Lossy<RPCSnapshot>].self,
                    forKey: .rateLimitsByLimitId
                )) ?? (try? container.decodeIfPresent(
                    [String: Lossy<RPCSnapshot>].self,
                    forKey: .rateLimitsByLimitIdSnake
                ))
            }
        }

        let response: RPCResponse
        do {
            response = try JSONDecoder().decode(RPCResponse.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }

        let primaryID = nonEmpty(response.rateLimits?.limitId)?.lowercased() ?? "codex"
        let additional: [RawAdditionalLimit] = (response.rateLimitsByLimitId ?? [:])
            .sorted { $0.key < $1.key }
            .compactMap { key, wrapped in
                guard let snapshot = wrapped.value else { return nil }
                let normalizedKey = (nonEmpty(snapshot.limitId) ?? key).lowercased()
                guard normalizedKey != primaryID, normalizedKey != "codex" else { return nil }
                return RawAdditionalLimit(
                    limitName: snapshot.limitName,
                    meteredFeature: snapshot.limitId ?? key,
                    primary: snapshot.primary?.value?.rawWindow,
                    secondary: snapshot.secondary?.value?.rawWindow
                )
            }

        return try buildLimits(
            primary: response.rateLimits?.primary?.value?.rawWindow,
            secondary: response.rateLimits?.secondary?.value?.rawWindow,
            additional: additional
        )
    }

    private enum WindowRole {
        case session
        case weekly
        case unknown
    }

    private static func windowRole(for window: RawWindow) -> WindowRole {
        guard let seconds = window.windowSeconds, seconds > 0 else { return .unknown }
        let minutes = seconds / 60
        if minutes == 300 || minutes <= 6 * 60 { return .session }
        if minutes == 7 * 24 * 60 || (minutes >= 6 * 24 * 60 && minutes <= 8 * 24 * 60) { return .weekly }
        return .unknown
    }

    /// Mirrors CodexBar's `CodexRateWindowNormalizer` so the shorter session window
    /// always precedes the weekly window even when the API puts a weekly-only window in `primary`.
    private static func normalizePair(
        primary: RawWindow?,
        secondary: RawWindow?
    ) -> (session: RawWindow?, weekly: RawWindow?) {
        switch (primary, secondary) {
        case let (.some(first), .some(second)):
            switch (windowRole(for: first), windowRole(for: second)) {
            case (.session, .weekly), (.session, .unknown), (.unknown, .weekly):
                return (first, second)
            case (.weekly, .session), (.weekly, .unknown):
                return (second, first)
            default:
                return (first, second)
            }
        case let (.some(first), .none):
            switch windowRole(for: first) {
            case .weekly: return (nil, first)
            case .session, .unknown: return (first, nil)
            }
        case let (.none, .some(second)):
            switch windowRole(for: second) {
            case .session, .unknown: return (second, nil)
            case .weekly: return (nil, second)
            }
        case (.none, .none):
            return (nil, nil)
        }
    }

    private static func buildLimits(
        primary: RawWindow?,
        secondary: RawWindow?,
        additional: [RawAdditionalLimit]
    ) throws -> [Limit] {
        var result: [Limit] = []
        var seenIDs = Set<String>()

        let normalized = normalizePair(primary: primary, secondary: secondary)
        if let session = normalized.session {
            let label = windowLabel(for: session, fallback: "5-hour")
            let id = "codex.\(windowIDSegment(for: session, fallback: "5h"))"
            if seenIDs.insert(id).inserted {
                result.append(Limit(
                    id: id,
                    name: label,
                    used: clampFraction(session.usedPercent / 100.0),
                    resetsAt: session.resetsAt,
                    window: session.windowSeconds.map(TimeInterval.init)
                ))
            }
        }

        if let weekly = normalized.weekly {
            let label = windowLabel(for: weekly, fallback: "Weekly")
            let id = "codex.\(windowIDSegment(for: weekly, fallback: "weekly"))"
            if seenIDs.insert(id).inserted {
                result.append(Limit(
                    id: id,
                    name: label,
                    used: clampFraction(weekly.usedPercent / 100.0),
                    resetsAt: weekly.resetsAt,
                    window: weekly.windowSeconds.map(TimeInterval.init)
                ))
            }
        }

        for entry in additional {
            let isSpark = [entry.limitName, entry.meteredFeature]
                .compactMap { $0?.lowercased() }
                .contains { $0.contains("spark") }

            if isSpark {
                let sparkPair = normalizePair(primary: entry.primary, secondary: entry.secondary)
                if let session = sparkPair.session {
                    let id = "codex.spark.5h"
                    if seenIDs.insert(id).inserted {
                        let winName = windowLabel(for: session, fallback: "5-hour")
                        result.append(Limit(
                            id: id,
                            name: "Spark · \(winName)",
                            used: clampFraction(session.usedPercent / 100.0),
                            resetsAt: session.resetsAt,
                            window: session.windowSeconds.map(TimeInterval.init)
                        ))
                    }
                }
                if let weekly = sparkPair.weekly {
                    let id = "codex.spark.weekly"
                    if seenIDs.insert(id).inserted {
                        let winName = windowLabel(for: weekly, fallback: "Weekly")
                        result.append(Limit(
                            id: id,
                            name: "Spark · \(winName)",
                            used: clampFraction(weekly.usedPercent / 100.0),
                            resetsAt: weekly.resetsAt,
                            window: weekly.windowSeconds.map(TimeInterval.init)
                        ))
                    }
                }
                continue
            }

            let pair = normalizePair(primary: entry.primary, secondary: entry.secondary)
            guard pair.session != nil || pair.weekly != nil else { continue }
            guard let rawTitle = nonEmpty(entry.limitName) ?? nonEmpty(entry.meteredFeature) else { continue }
            let slug = makeSlug(nonEmpty(entry.meteredFeature) ?? rawTitle)
            guard !slug.isEmpty else { continue }

            let slots: [(RawWindow?, String, String)] = [
                (pair.session, "5h", "5-hour"),
                (pair.weekly, "weekly", "Weekly"),
            ]
            let hasBoth = pair.session != nil && pair.weekly != nil
            for (window, fallbackSlug, fallbackLabel) in slots {
                guard let window else { continue }
                let segment = windowIDSegment(for: window, fallback: fallbackSlug)
                let id = hasBoth ? "codex.\(slug).\(segment)" : "codex.\(slug)"
                guard seenIDs.insert(id).inserted else { continue }
                let displayName: String
                if let winLabel = explicitWindowLabel(for: window) {
                    displayName = "\(rawTitle) · \(winLabel)"
                } else if hasBoth {
                    displayName = "\(rawTitle) · \(fallbackLabel)"
                } else {
                    displayName = rawTitle
                }
                result.append(Limit(
                    id: id,
                    name: displayName,
                    used: clampFraction(window.usedPercent / 100.0),
                    resetsAt: window.resetsAt,
                    window: window.windowSeconds.map(TimeInterval.init)
                ))
            }
        }

        guard !result.isEmpty else {
            throw ProviderError.emptyUsage
        }
        return result
    }

    private static func explicitWindowLabel(for window: RawWindow) -> String? {
        guard let seconds = window.windowSeconds, seconds > 0 else { return nil }
        let minutes = seconds / 60
        if minutes == 300 { return "5-hour" }
        if minutes == 7 * 24 * 60 { return "Weekly" }
        if minutes >= 28 * 24 * 60 && minutes <= 31 * 24 * 60 { return "Monthly" }
        if minutes == 24 * 60 { return "Daily" }
        if minutes % (24 * 60) == 0 {
            let days = minutes / (24 * 60)
            return "\(days)-day"
        }
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return "\(hours)-hour"
        }
        return nil
    }

    private static func windowLabel(for window: RawWindow, fallback: String) -> String {
        explicitWindowLabel(for: window) ?? fallback
    }

    private static func windowIDSegment(for window: RawWindow, fallback: String) -> String {
        guard let seconds = window.windowSeconds, seconds > 0 else { return fallback }
        let minutes = seconds / 60
        if minutes == 300 { return "5h" }
        if minutes == 7 * 24 * 60 { return "weekly" }
        if minutes >= 28 * 24 * 60 && minutes <= 31 * 24 * 60 { return "monthly" }
        if minutes == 24 * 60 { return "daily" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return fallback
    }

    private static func clampFraction(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    private static func makeSlug(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var slug = ""
        var previousDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                previousDash = false
            } else if !previousDash, !slug.isEmpty {
                slug.append("-")
                previousDash = true
            }
        }
        while slug.last == "-" {
            slug.removeLast()
        }
        return slug
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private actor ProviderState {
        private var rateLimitedUntil: Date?
        private var cliVersion: String?

        func rateLimitBlockedUntil(now: Date) -> Date? {
            guard let until = rateLimitedUntil, until > now else {
                rateLimitedUntil = nil
                return nil
            }
            return until
        }

        func recordRateLimit(retryAfter: Date?, defaultCooldown: TimeInterval) -> Date {
            let now = Date()
            let candidate = retryAfter.map { max($0, now.addingTimeInterval(30)) }
                ?? now.addingTimeInterval(defaultCooldown)
            let capped = min(candidate, now.addingTimeInterval(3600))
            rateLimitedUntil = capped
            return capped
        }

        func clearRateLimit() {
            rateLimitedUntil = nil
        }

        func cachedCLIVersion() -> String? {
            cliVersion
        }

        func setCLIVersion(_ version: String) {
            cliVersion = version
        }
    }
}

// MARK: - Local `codex app-server` JSON-RPC client

private enum CodexRPCClient {
    private static let maxLineBytes = 2 * 1024 * 1024

    static func fetchRateLimitsResult(
        executable: String,
        environment: [String: String],
        initializeTimeout: TimeInterval = 8,
        requestTimeout: TimeInterval = 5
    ) async throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-s", "read-only", "-a", "never", "app-server"]
        process.environment = CLIProcess.augmentedEnvironment(base: environment)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw CodexUsageProvider.ProviderError.rpcFailed(error.localizedDescription)
        }

        final class TeardownBox: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            let process: Process
            let stdinHandle: FileHandle

            init(process: Process, stdinHandle: FileHandle) {
                self.process = process
                self.stdinHandle = stdinHandle
            }

            func shutdown() {
                lock.lock()
                if done {
                    lock.unlock()
                    return
                }
                done = true
                lock.unlock()

                try? stdinHandle.close()
                if process.isRunning {
                    process.terminate()
                    let deadline = Date().addingTimeInterval(0.5)
                    while process.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                    if process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
            }
        }

        let teardown = TeardownBox(process: process, stdinHandle: stdinPipe.fileHandleForWriting)

        // Drain stderr concurrently so pipe buffers never stall the child process.
        DispatchQueue.global(qos: .utility).async {
            _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        }

        let lines = AsyncStream<Data> { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = stdoutPipe.fileHandleForReading
                var buffer = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[..<newlineIndex])
                        buffer.removeSubrange(...newlineIndex)
                        if !line.isEmpty {
                            continuation.yield(line)
                        }
                    }
                    if buffer.count > maxLineBytes {
                        teardown.shutdown()
                        break
                    }
                }
                if !buffer.isEmpty, buffer.count <= maxLineBytes {
                    continuation.yield(buffer)
                }
                continuation.finish()
            }
        }

        return try await withTaskCancellationHandler {
            defer { teardown.shutdown() }
            var iterator = lines.makeAsyncIterator()

            try writePayload(
                [
                    "id": 1,
                    "method": "initialize",
                    "params": ["clientInfo": ["name": "headroom", "version": "1.0"]],
                ],
                to: stdinPipe.fileHandleForWriting
            )
            _ = try await waitForResponse(
                id: 1,
                method: "initialize",
                timeout: initializeTimeout,
                iterator: &iterator,
                onTimeout: { teardown.shutdown() }
            )

            try writePayload(
                ["method": "initialized", "params": [:]],
                to: stdinPipe.fileHandleForWriting
            )

            try writePayload(
                ["id": 2, "method": "account/rateLimits/read", "params": [:]],
                to: stdinPipe.fileHandleForWriting
            )
            let response = try await waitForResponse(
                id: 2,
                method: "account/rateLimits/read",
                timeout: requestTimeout,
                iterator: &iterator,
                onTimeout: { teardown.shutdown() }
            )

            guard let result = response["result"] else {
                throw CodexUsageProvider.ProviderError.invalidResponse
            }
            return try JSONSerialization.data(withJSONObject: result)
        } onCancel: {
            teardown.shutdown()
        }
    }

    private static func writePayload(_ payload: [String: Any], to handle: FileHandle) throws {
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw CodexUsageProvider.ProviderError.rpcFailed("app-server stdin closed")
        }
    }

    private static func waitForResponse(
        id targetID: Int,
        method: String,
        timeout: TimeInterval,
        iterator: inout AsyncStream<Data>.AsyncIterator,
        onTimeout: @escaping @Sendable () -> Void
    ) async throws -> [String: Any] {
        let timeoutTask = Task.detached {
            try? await Task.sleep(for: .seconds(max(0.5, timeout)))
            guard !Task.isCancelled else { return }
            onTimeout()
        }
        defer { timeoutTask.cancel() }

        while let line = await iterator.next() {
            try Task.checkCancellation()
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                continue
            }
            // Skip server notifications (no `id`).
            guard let rawID = json["id"] else { continue }
            let messageID = (rawID as? Int) ?? (rawID as? NSNumber)?.intValue
            guard messageID == targetID else { continue }

            if let error = json["error"] as? [String: Any] {
                let message = (error["message"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "RPC error"
                let lower = message.lowercased()
                if lower.contains("not logged in")
                    || lower.contains("not signed in")
                    || lower.contains("login")
                    || lower.contains("unauthenticated")
                    || lower.contains("unauthorized")
                {
                    throw CodexUsageProvider.ProviderError.notSignedIn
                }
                throw CodexUsageProvider.ProviderError.rpcFailed(String(message.prefix(120)))
            }
            return json
        }

        if Task.isCancelled {
            throw CancellationError()
        }
        throw CodexUsageProvider.ProviderError.rpcFailed("timed out waiting for \(method)")
    }
}
