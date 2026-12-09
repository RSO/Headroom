import CryptoKit
import Foundation
import OSLog

// Claude OAuth usage endpoint and scoped weekly limit parsing adapted from CodexBar
// (https://github.com/steipete/CodexBar), MIT License, Copyright (c) 2026 Peter Steinberger.

/// Fetches live Claude usage limits via Anthropic's OAuth usage endpoint using
/// credentials managed by the local Claude Code CLI (`claude`).
struct ClaudeUsageProvider: UsageProvider {
    enum ProviderError: LocalizedError, Sendable {
        case missingCredentials
        case mcpOnlyCredentials
        case notSignedIn
        case sessionExpired
        case rateLimited(retryAfter: Date?)
        case httpError(Int)
        case emptyUsage
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .missingCredentials:
                return "Claude credentials not found — run `claude`"
            case .mcpOnlyCredentials:
                return "Claude keychain has MCP auth only — run `claude`"
            case .notSignedIn:
                return "Claude not signed in — run `claude auth login`"
            case .sessionExpired:
                return "Claude session expired — run `claude`"
            case .rateLimited:
                return "Claude rate limited — try again shortly"
            case let .httpError(code):
                return "Claude returned HTTP \(code)"
            case .emptyUsage:
                return "Claude returned no usage limits"
            case .invalidResponse:
                return "Couldn’t read Claude usage"
            }
        }
    }

    private static let log = Logger(subsystem: "com.headroom.app", category: "claude")
    private static let baseURL = "https://api.anthropic.com"
    private static let usagePath = "/api/oauth/usage"
    private static let betaHeader = "oauth-2025-04-20"
    private static let fallbackCLIVersion = "2.1.0"
    private static let defaultRateLimitCooldown: TimeInterval = 300
    private static let authTouchCooldown: TimeInterval = 60

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static let state = ProviderState()

    func fetch() async throws -> [Subscription] {
        var credentials = try await Self.loadCredentials()

        if credentials.isExpired {
            Self.log.info("Claude access token expired; checking claude CLI auth")
            if let refreshed = try await Self.delegateRefreshIfNeeded(previousToken: credentials.accessToken) {
                credentials = refreshed
            } else {
                throw ProviderError.sessionExpired
            }
        }

        do {
            let limits = try await Self.fetchUsage(accessToken: credentials.accessToken)
            return [Subscription(id: "claude", name: "Claude", logo: .claude, limits: limits)]
        } catch ProviderError.sessionExpired {
            // One retry after asking claude CLI to touch its auth state.
            if let refreshed = try await Self.delegateRefreshIfNeeded(previousToken: credentials.accessToken),
               refreshed.accessToken != credentials.accessToken
            {
                let limits = try await Self.fetchUsage(accessToken: refreshed.accessToken)
                return [Subscription(id: "claude", name: "Claude", logo: .claude, limits: limits)]
            }
            throw ProviderError.sessionExpired
        }
    }

    // MARK: - HTTP fetch

    private static func fetchUsage(accessToken: String) async throws -> [Limit] {
        if !RefreshContext.isUserInitiated,
           let blockedUntil = await state.rateLimitBlockedUntil(now: Date())
        {
            Self.log.info("Skipping Claude fetch while rate-limit cooldown is active until \(blockedUntil)")
            throw ProviderError.rateLimited(retryAfter: blockedUntil)
        }

        let version = await detectCLIVersion()
        let primaryUA = "claude-cli/\(version) (external, cli)"
        let fallbackUA = "claude-code/\(version)"

        guard let primaryURL = URL(string: baseURL + usagePath + "?cedar_ember=1"),
              let fallbackURL = URL(string: baseURL + usagePath)
        else {
            throw ProviderError.invalidResponse
        }

        var (data, http) = try await performUsageRequest(
            url: primaryURL,
            accessToken: accessToken,
            userAgent: primaryUA
        )

        if http.statusCode == 400
            || (http.statusCode == 403 && !(String(data: data, encoding: .utf8)?.contains("user:profile") ?? false))
        {
            try Task.checkCancellation()
            (data, http) = try await performUsageRequest(
                url: fallbackURL,
                accessToken: accessToken,
                userAgent: fallbackUA
            )
        }

        switch http.statusCode {
        case 200:
            await state.clearRateLimit()
            return try parseLimits(from: data)
        case 401:
            throw ProviderError.sessionExpired
        case 429:
            let retryAfter = parseRetryAfter(from: http)
            let blockedUntil = await state.recordRateLimit(
                retryAfter: retryAfter,
                defaultCooldown: defaultRateLimitCooldown
            )
            Self.log.warning("Claude OAuth usage rate-limited (HTTP 429) until \(blockedUntil)")
            throw ProviderError.rateLimited(retryAfter: blockedUntil)
        default:
            Self.log.error("Claude OAuth usage failed with HTTP \(http.statusCode)")
            throw ProviderError.httpError(http.statusCode)
        }
    }

    private static func performUsageRequest(
        url: URL,
        accessToken: String,
        userAgent: String
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.invalidResponse
        }
        return (data, http)
    }

    static func parseRetryAfter(from response: HTTPURLResponse, now: Date = Date()) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: raw)
    }

    private static func detectCLIVersion() async -> String {
        if let cached = await state.cachedCLIVersion() {
            return cached
        }
        var detected = fallbackCLIVersion
        if let output = try? await CLIProcess.run(executable: "claude", arguments: ["--version"], timeout: 5),
           output.exitCode == 0,
           let text = String(data: output.stdout, encoding: .utf8),
           let firstToken = text.split(whereSeparator: \.isWhitespace).first,
           !firstToken.isEmpty
        {
            detected = String(firstToken)
        }
        await state.setCLIVersion(detected)
        return detected
    }

    // MARK: - Credentials loading (owned by Claude Code CLI)

    struct Credentials: Sendable, Equatable {
        let accessToken: String
        let expiresAt: Date?

        var isExpired: Bool {
            guard let expiresAt else { return false }
            return Date() >= expiresAt
        }
    }

    static func keychainServiceName(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let base = "Claude Code-credentials"
        let configDir = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let configDir, !configDir.isEmpty else { return base }
        let digest = SHA256.hash(data: Data(configDir.precomposedStringWithCanonicalMapping.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(base)-\(hex.prefix(8))"
    }

    static func credentialsFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let configDir = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configDir, !configDir.isEmpty {
            return URL(fileURLWithPath: configDir).appendingPathComponent(".credentials.json")
        }
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home).appendingPathComponent(".claude/.credentials.json")
    }

    private static func loadCredentials(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> Credentials {
        let service = keychainServiceName(environment: environment)

        // Read through `/usr/bin/security` so ad-hoc signed builds avoid Keychain ACL prompts.
        if let output = try? await CLIProcess.run(
            executable: "/usr/bin/security",
            arguments: ["find-generic-password", "-s", service, "-w"],
            timeout: 5
        ), output.exitCode == 0 {
            let decoded = decodeSecurityOutput(output.stdout)
            if !decoded.isEmpty {
                do {
                    return try parseCredentials(from: decoded)
                } catch ProviderError.mcpOnlyCredentials {
                    // Fall through to file check before giving up.
                    if let fileCreds = try? loadCredentialsFromFile(environment: environment) {
                        return fileCreds
                    }
                    throw ProviderError.mcpOnlyCredentials
                } catch {
                    Self.log.warning("Failed to parse Claude keychain payload: \(error.localizedDescription)")
                }
            }
        }

        if let fileCreds = try loadCredentialsFromFile(environment: environment) {
            return fileCreds
        }
        throw ProviderError.missingCredentials
    }

    private static func loadCredentialsFromFile(
        environment: [String: String]
    ) throws -> Credentials? {
        let url = credentialsFileURL(environment: environment)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try parseCredentials(from: data)
    }

    /// Trims trailing newlines and decodes hex if `/usr/bin/security -w` returned hex bytes.
    static func decodeSecurityOutput(_ raw: Data) -> Data {
        var trimmed = raw
        while let last = trimmed.last, last == 0x0A || last == 0x0D || last == 0x20 || last == 0x09 {
            trimmed.removeLast()
        }
        while let first = trimmed.first, first == 0x20 || first == 0x09 {
            trimmed.removeFirst()
        }
        if trimmed.first == UInt8(ascii: "{") {
            return trimmed
        }
        if let text = String(data: trimmed, encoding: .utf8),
           let hexData = decodeHex(text),
           hexData.first == UInt8(ascii: "{")
        {
            return hexData
        }
        return trimmed
    }

    private static func decodeHex(_ text: String) -> Data? {
        guard text.count >= 2, text.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    static func parseCredentials(from data: Data) throws -> Credentials {
        struct Payload: Decodable {
            struct OAuth: Decodable {
                let accessToken: String?
                let expiresAt: Double?
            }
            let claudeAiOauth: OAuth?
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["claudeAiOauth"] == nil, json["mcpOAuth"] != nil
        {
            throw ProviderError.mcpOnlyCredentials
        }

        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let oauth = payload.claudeAiOauth,
              let token = oauth.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else {
            throw ProviderError.missingCredentials
        }

        let expiresAt = oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000.0) }
        return Credentials(accessToken: token, expiresAt: expiresAt)
    }

    /// Never consumes Claude CLI's refresh token directly (which rotates and breaks `claude`).
    /// Instead, asks `claude auth status --json` to verify/touch auth, then re-reads Keychain.
    private static func delegateRefreshIfNeeded(previousToken: String) async throws -> Credentials? {
        guard await state.shouldAttemptAuthTouch(cooldown: authTouchCooldown) else {
            return nil
        }

        if let output = try? await CLIProcess.run(
            executable: "claude",
            arguments: ["auth", "status", "--json"],
            timeout: 8
        ) {
            struct AuthStatus: Decodable { let loggedIn: Bool? }
            if let status = try? JSONDecoder().decode(AuthStatus.self, from: output.stdout),
               status.loggedIn == false
            {
                throw ProviderError.notSignedIn
            }
        }

        guard let reloaded = try? await loadCredentials() else { return nil }
        if !reloaded.isExpired || reloaded.accessToken != previousToken {
            return reloaded
        }
        return nil
    }

    // MARK: - Response parsing

    static func parseLimits(from data: Data) throws -> [Limit] {
        struct UsageWindow: Decodable {
            let utilization: Double?
            let utilizationPrecise: Double?
            let resetsAt: String?

            enum CodingKeys: String, CodingKey {
                case utilization
                case utilizationPrecise = "utilization_precise"
                case resetsAt = "resets_at"
            }

            var effectivePercent: Double? {
                if let precise = utilizationPrecise, precise.isFinite { return precise }
                if let util = utilization, util.isFinite { return util }
                return nil
            }
        }

        struct ScopedLimitEntry: Decodable {
            struct Scope: Decodable {
                struct Model: Decodable {
                    let id: String?
                    let displayName: String?

                    enum CodingKeys: String, CodingKey {
                        case id
                        case displayName = "display_name"
                    }
                }
                let model: Model?
            }

            let kind: String?
            let group: String?
            let percent: Double?
            let percentPrecise: Double?
            let resetsAt: String?
            let scope: Scope?

            enum CodingKeys: String, CodingKey {
                case kind
                case group
                case percent
                case percentPrecise = "percent_precise"
                case resetsAt = "resets_at"
                case scope
            }

            var effectivePercent: Double? {
                if let precise = percentPrecise, precise.isFinite { return precise }
                if let pct = percent, pct.isFinite { return pct }
                return nil
            }
        }

        struct UsageResponse: Decodable {
            let fiveHour: UsageWindow?
            let sevenDay: UsageWindow?
            let sevenDayOAuthApps: UsageWindow?
            let sevenDaySonnet: UsageWindow?
            let sevenDayOpus: UsageWindow?
            let limits: [ScopedLimitEntry]?

            enum CodingKeys: String, CodingKey {
                case fiveHour = "five_hour"
                case sevenDay = "seven_day"
                case sevenDayOAuthApps = "seven_day_oauth_apps"
                case sevenDaySonnet = "seven_day_sonnet"
                case sevenDayOpus = "seven_day_opus"
                case limits
            }
        }

        let response: UsageResponse
        do {
            response = try JSONDecoder().decode(UsageResponse.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }

        var result: [Limit] = []

        // 1. 5-hour session limit (present on plans that enforce a rolling 5-hour cap).
        if let fiveHour = response.fiveHour, let pct = fiveHour.effectivePercent {
            result.append(Limit(
                id: "claude.5h",
                name: "5-hour",
                used: clampFraction(pct / 100.0),
                resetsAt: ISO8601Timestamp.parse(fiveHour.resetsAt),
                window: fiveHours
            ))
        }

        // 2. Overall weekly limit.
        if let weekly = response.sevenDay ?? response.sevenDayOAuthApps,
           let pct = weekly.effectivePercent
        {
            result.append(Limit(
                id: "claude.weekly",
                name: "Weekly",
                used: clampFraction(pct / 100.0),
                resetsAt: ISO8601Timestamp.parse(weekly.resetsAt),
                window: week
            ))
        } else if let weeklyAll = response.limits?.first(where: { $0.group == "weekly" && $0.kind == "weekly_all" }),
                  let pct = weeklyAll.effectivePercent
        {
            result.append(Limit(
                id: "claude.weekly",
                name: "Weekly",
                used: clampFraction(pct / 100.0),
                resetsAt: ISO8601Timestamp.parse(weeklyAll.resetsAt),
                window: week
            ))
        }

        // 3. Model-scoped weekly limits (e.g. "Fable · Weekly").
        var seenScopedIDs = Set<String>()
        var addedScopedLimits = false
        for entry in response.limits ?? [] {
            guard entry.group == "weekly", entry.kind == "weekly_scoped" else { continue }
            guard let pct = entry.effectivePercent else { continue }
            guard let rawName = entry.scope?.model?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty
            else { continue }
            let modelID = entry.scope?.model?.id?.trimmingCharacters(in: .whitespacesAndNewlines)
            if isAllModelsScope(modelID: modelID, modelName: rawName) { continue }

            let slug = makeSlug((modelID?.isEmpty == false ? modelID : nil) ?? rawName)
            guard !slug.isEmpty else { continue }
            let id = "claude.weekly.\(slug)"
            guard seenScopedIDs.insert(id).inserted else { continue }

            result.append(Limit(
                id: id,
                name: "\(rawName) · Weekly",
                used: clampFraction(pct / 100.0),
                resetsAt: ISO8601Timestamp.parse(entry.resetsAt),
                window: week
            ))
            addedScopedLimits = true
        }

        // 4. Legacy flat model-specific weekly windows (for older accounts without `limits`).
        if !addedScopedLimits {
            if let sonnet = response.sevenDaySonnet, let pct = sonnet.effectivePercent {
                result.append(Limit(
                    id: "claude.weekly.sonnet",
                    name: "Sonnet · Weekly",
                    used: clampFraction(pct / 100.0),
                    resetsAt: ISO8601Timestamp.parse(sonnet.resetsAt),
                window: week
                ))
            }
            if let opus = response.sevenDayOpus, let pct = opus.effectivePercent {
                result.append(Limit(
                    id: "claude.weekly.opus",
                    name: "Opus · Weekly",
                    used: clampFraction(pct / 100.0),
                    resetsAt: ISO8601Timestamp.parse(opus.resetsAt),
                window: week
                ))
            }
        }

        guard !result.isEmpty else {
            throw ProviderError.emptyUsage
        }
        return result
    }

    private static let fiveHours: TimeInterval = 5 * 3_600
    private static let week: TimeInterval = 7 * 86_400

    private static func clampFraction(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private static func makeSlug(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }

    private static func isAllModelsScope(modelID: String?, modelName: String) -> Bool {
        if makeSlug(modelName) == "all-models" { return true }
        guard let modelID, !modelID.isEmpty else { return false }
        let slug = makeSlug(modelID)
        return slug == "all-models" || slug.hasSuffix("-all-models")
    }
}

private actor ProviderState {
    private var cliVersion: String?
    private var blockedUntil: Date?
    private var lastAuthTouchAt: Date?

    func cachedCLIVersion() -> String? { cliVersion }
    func setCLIVersion(_ version: String) { cliVersion = version }

    func rateLimitBlockedUntil(now: Date) -> Date? {
        guard let blockedUntil else { return nil }
        if now >= blockedUntil {
            self.blockedUntil = nil
            return nil
        }
        return blockedUntil
    }

    func recordRateLimit(retryAfter: Date?, defaultCooldown: TimeInterval, now: Date = Date()) -> Date {
        let candidate = if let retryAfter, retryAfter > now {
            retryAfter
        } else {
            now.addingTimeInterval(defaultCooldown)
        }
        let updated = max(blockedUntil ?? candidate, candidate)
        blockedUntil = updated
        return updated
    }

    func clearRateLimit() {
        blockedUntil = nil
    }

    func shouldAttemptAuthTouch(cooldown: TimeInterval, now: Date = Date()) -> Bool {
        if let lastAuthTouchAt, now.timeIntervalSince(lastAuthTouchAt) < cooldown {
            return false
        }
        lastAuthTouchAt = now
        return true
    }
}
