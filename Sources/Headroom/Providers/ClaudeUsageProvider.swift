import CryptoKit
import Foundation
import OSLog

// Claude OAuth usage endpoint and scoped weekly limit parsing adapted from CodexBar
// (https://github.com/steipete/CodexBar), MIT License, Copyright (c) 2026 Peter Steinberger.
// Limit resets (the `cedar_ember` block and the claim request) follow what T3 Code
// and the Claude Code CLI's `/limit-reset` send.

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
        case noReset
        case nothingToReset
        case resetCoolingDown
        case resetUnconfirmed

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
            case .noReset:
                return "Claude has no reset for this limit"
            case .nothingToReset:
                return "Claude had nothing to reset"
            case .resetCoolingDown:
                return "Claude resets are cooling down — try again later"
            case .resetUnconfirmed:
                return "Claude couldn’t confirm the reset — check again in a moment"
            }
        }
    }

    private static let log = Logger(subsystem: "io.github.rso.headroom", category: "claude")
    private static let baseURL = "https://api.anthropic.com"
    private static let usagePath = "/api/oauth/usage"
    private static let betaHeader = "oauth-2025-04-20"
    /// The server's name for the limit reset program.
    private static let resetProgram = "cedar_ember"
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

    static let cliName = "claude"

    private let resolveCLI: @Sendable () -> String?

    init(resolveCLI: @escaping @Sendable () -> String? = { CLIProcess.resolveBinary(named: Self.cliName) }) {
        self.resolveCLI = resolveCLI
    }

    private static let state = ProviderState()

    func fetch() async throws -> [Subscription] {
        guard let cliPath = resolveCLI() else {
            await Self.state.clearCLIVersion()
            return []
        }

        var credentials = try await Self.loadCredentials()

        if credentials.isExpired {
            Self.log.info("Claude access token expired; checking claude CLI auth")
            if let refreshed = try await Self.delegateRefreshIfNeeded(previousToken: credentials.accessToken, executable: cliPath) {
                credentials = refreshed
            } else {
                throw ProviderError.sessionExpired
            }
        }

        do {
            let limits = try await Self.fetchUsage(accessToken: credentials.accessToken, executable: cliPath)
            return [Subscription(id: "claude", name: "Claude", logo: .claude, limits: limits)]
        } catch ProviderError.sessionExpired {
            // One retry after asking claude CLI to touch its auth state.
            if let refreshed = try await Self.delegateRefreshIfNeeded(previousToken: credentials.accessToken, executable: cliPath),
               refreshed.accessToken != credentials.accessToken
            {
                let limits = try await Self.fetchUsage(accessToken: refreshed.accessToken, executable: cliPath)
                return [Subscription(id: "claude", name: "Claude", logo: .claude, limits: limits)]
            }
            throw ProviderError.sessionExpired
        }
    }

    // MARK: - Using a reset

    /// Spends the limit's reset. This cannot be undone: nothing but the
    /// "Confirm" button in the hover detail may lead here, and tests must not.
    func useReset(on limit: Limit) async throws {
        guard let grantID = limit.reset?.id else { throw ProviderError.noReset }
        let cliPath = resolveCLI() ?? Self.cliName

        var credentials = try await Self.loadCredentials()
        if credentials.isExpired {
            guard let refreshed = try await Self.delegateRefreshIfNeeded(previousToken: credentials.accessToken, executable: cliPath) else {
                throw ProviderError.sessionExpired
            }
            credentials = refreshed
        }
        guard let organization = credentials.organizationID ?? Self.loadOrganizationID() else {
            throw ProviderError.notSignedIn
        }

        // The request id is the claim's idempotency key. It is kept until the
        // claim has a definite answer, so that trying again after a lost
        // response cannot spend a second reset.
        let requestID = await Self.state.claimRequestID(for: grantID)
        let version = await Self.detectCLIVersion(executable: cliPath)
        let request = try Self.resetRequest(
            organization: organization,
            grantID: grantID,
            requestID: requestID,
            accessToken: credentials.accessToken,
            userAgent: "claude-cli/\(version) (external, cli)"
        )

        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            break
        case 401, 403:
            await Self.state.settleClaim(for: grantID)
            throw ProviderError.sessionExpired
        case 429:
            await Self.state.settleClaim(for: grantID)
            throw ProviderError.rateLimited(retryAfter: Self.parseRetryAfter(from: http))
        default:
            Self.log.error("Claude reset claim failed with HTTP \(http.statusCode)")
            throw ProviderError.httpError(http.statusCode)
        }

        let result = try Self.parseClaimResult(from: data)
        Self.log.info("Claude reset claim for \(grantID, privacy: .public): \(result.rawValue, privacy: .public)")
        if result != .unavailable {
            await Self.state.settleClaim(for: grantID)
        }
        switch result {
        case .reset, .alreadyUsed: return
        case .notLimited: throw ProviderError.nothingToReset
        case .ineligible: throw ProviderError.noReset
        case .cooldown: throw ProviderError.resetCoolingDown
        case .unavailable: throw ProviderError.resetUnconfirmed
        }
    }

    /// The server's answer to a claim.
    enum ClaimResult: String, Decodable, Sendable {
        case reset
        case alreadyUsed = "already_used"
        case notLimited = "not_limited"
        case cooldown
        case ineligible
        case unavailable
    }

    static func parseClaimResult(from data: Data) throws -> ClaimResult {
        struct ClaimResponse: Decodable { let result: ClaimResult }
        guard let response = try? JSONDecoder().decode(ClaimResponse.self, from: data) else {
            throw ProviderError.invalidResponse
        }
        return response.result
    }

    /// Builds the claim request. Sending it spends a reset.
    static func resetRequest(
        organization: String,
        grantID: String,
        requestID: String,
        accessToken: String,
        userAgent: String
    ) throws -> URLRequest {
        guard grantID.wholeMatch(of: #/[a-z0-9_-]{1,40}/#) != nil,
              requestID.wholeMatch(of: #/[A-Za-z0-9_-]{1,64}/#) != nil
        else {
            throw ProviderError.noReset
        }
        guard let encoded = organization.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_"))),
              !encoded.isEmpty,
              let url = URL(string: "\(baseURL)/api/organizations/\(encoded)/reset_rate_limits")
        else {
            throw ProviderError.notSignedIn
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "program": resetProgram,
            "grant_id": grantID,
            "request_id": requestID,
        ], options: [.sortedKeys])
        return request
    }

    /// The Claude Code CLI keeps the account next to its settings.
    static func accountConfigURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let configDir = environment["CLAUDE_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configDir, !configDir.isEmpty {
            return URL(fileURLWithPath: configDir).appendingPathComponent(".claude.json")
        }
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home).appendingPathComponent(".claude.json")
    }

    static func parseOrganizationID(fromAccountConfig data: Data) -> String? {
        struct Config: Decodable {
            struct Account: Decodable { let organizationUuid: String? }
            let oauthAccount: Account?
        }
        let id = (try? JSONDecoder().decode(Config.self, from: data))?.oauthAccount?.organizationUuid?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return id?.isEmpty == false ? id : nil
    }

    private static func loadOrganizationID() -> String? {
        guard let data = try? Data(contentsOf: accountConfigURL()) else { return nil }
        return parseOrganizationID(fromAccountConfig: data)
    }

    // MARK: - HTTP fetch

    private static func fetchUsage(accessToken: String, executable: String = cliName) async throws -> [Limit] {
        if !RefreshContext.isUserInitiated,
           let blockedUntil = await state.rateLimitBlockedUntil(now: Date())
        {
            Self.log.info("Skipping Claude fetch while rate-limit cooldown is active until \(blockedUntil)")
            throw ProviderError.rateLimited(retryAfter: blockedUntil)
        }

        let version = await detectCLIVersion(executable: executable)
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

    private static func detectCLIVersion(executable: String = cliName) async -> String {
        if let cached = await state.cachedCLIVersion() {
            return cached
        }
        var detected = fallbackCLIVersion
        if let output = try? await CLIProcess.run(executable: executable, arguments: ["--version"], timeout: 5),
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
        /// Needed to use a reset. Older credentials do not have it.
        var organizationID: String? = nil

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
            arguments: ["find-generic-password", "-s", service, "-a", NSUserName(), "-w"],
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
                let organizationUuid: String?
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
        let organization = oauth.organizationUuid?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Credentials(
            accessToken: token,
            expiresAt: expiresAt,
            organizationID: organization?.isEmpty == false ? organization : nil
        )
    }

    /// Never consumes Claude CLI's refresh token directly (which rotates and breaks `claude`).
    /// Instead, asks `claude auth status --json` to verify/touch auth, then re-reads Keychain.
    private static func delegateRefreshIfNeeded(previousToken: String, executable: String = cliName) async throws -> Credentials? {
        guard await state.shouldAttemptAuthTouch(cooldown: authTouchCooldown) else {
            return nil
        }

        if let output = try? await CLIProcess.run(
            executable: executable,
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

    static func parseLimits(from data: Data, now: Date = Date()) throws -> [Limit] {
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
            let resetProgram: Lossy<ResetProgram>?

            enum CodingKeys: String, CodingKey {
                case fiveHour = "five_hour"
                case sevenDay = "seven_day"
                case sevenDayOAuthApps = "seven_day_oauth_apps"
                case sevenDaySonnet = "seven_day_sonnet"
                case sevenDayOpus = "seven_day_opus"
                case limits
                case resetProgram = "cedar_ember"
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

        // 5. Resets that can be spent on these limits.
        let resets = parseResets(response.resetProgram?.value, now: now)
        return result.map { limit in
            var limit = limit
            switch limit.id {
            case "claude.5h": limit.reset = resets[.session] ?? resets[.full]
            case "claude.weekly": limit.reset = resets[.weekly] ?? resets[.full]
            case "claude.weekly.fable": limit.reset = resets[.fable]
            default: break
            }
            return limit
        }
    }

    // MARK: - Reset parsing

    /// What a reset refills. The names are T3 Code's.
    enum ResetKind: Sendable {
        /// The 5-hour limit.
        case session
        /// The weekly limit.
        case weekly
        /// The Fable allowance, and what Fable used of the weekly limit.
        case fable
        /// The 5-hour and the weekly limit.
        case full
    }

    struct ResetGrant: Decodable {
        let id: String
        let resetsLeft: Int
        let endsAt: String?
        let paused: Bool?
        let usableNow: Bool?
        let clears: [String]?
        let type: String?
        let givesBackWeekly: Bool?

        enum CodingKeys: String, CodingKey {
            case id
            case resetsLeft = "resets_left"
            case endsAt = "ends_at"
            case paused
            case usableNow = "usable_now"
            case clears
            case type
            case givesBackWeekly = "gives_back_weekly"
        }

        var kind: ResetKind {
            if givesBackWeekly == true { return .fable }
            switch type {
            case "session": return .session
            case "weekly": return .weekly
            case "full": return .full
            default: break
            }
            let clears = clears ?? []
            let session = clears.contains("five_hour")
            let other = clears.contains { $0 != "five_hour" }
            if session, !other { return .session }
            if other, !session { return .weekly }
            return .full
        }
    }

    struct ResetProgram: Decodable {
        let eligible: Bool
        let grants: [Lossy<ResetGrant>]?
        let nextGrantID: String?

        enum CodingKeys: String, CodingKey {
            case eligible
            case grants
            case nextGrantID = "next_grant_id"
        }
    }

    /// Decodes to `nil` instead of failing, so that a change in the reset
    /// block cannot take the usage numbers down with it.
    struct Lossy<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    /// The resets on offer per kind: the first grant of a kind is the one
    /// "Use" spends, and the count adds up all grants of that kind.
    static func parseResets(_ program: ResetProgram?, now: Date) -> [ResetKind: LimitReset] {
        guard let program, program.eligible else { return [:] }
        let live = (program.grants ?? []).compactMap(\.value).filter { grant in
            guard grant.paused != true, grant.usableNow == true else { return false }
            guard let endsAt = grant.endsAt else { return true }
            guard let end = ISO8601Timestamp.parse(endsAt) else { return false }
            return end > now
        }
        // Nothing is on offer unless the server names a next grant among them.
        guard let next = program.nextGrantID, live.contains(where: { $0.id == next }) else { return [:] }

        var resets: [ResetKind: LimitReset] = [:]
        for grant in live where grant.resetsLeft > 0 {
            if resets[grant.kind] != nil {
                resets[grant.kind]?.remaining += grant.resetsLeft
            } else {
                resets[grant.kind] = LimitReset(
                    id: grant.id,
                    remaining: grant.resetsLeft,
                    expiresAt: ISO8601Timestamp.parse(grant.endsAt)
                )
            }
        }
        return resets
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
    private var claimRequestIDs: [String: String] = [:]

    /// The request id of the claim on this grant that has no definite answer yet, or a new one.
    func claimRequestID(for grantID: String) -> String {
        if let pending = claimRequestIDs[grantID] { return pending }
        let id = UUID().uuidString.lowercased()
        claimRequestIDs[grantID] = id
        return id
    }

    func settleClaim(for grantID: String) {
        claimRequestIDs[grantID] = nil
    }

    func cachedCLIVersion() -> String? { cliVersion }
    func setCLIVersion(_ version: String) { cliVersion = version }
    func clearCLIVersion() { cliVersion = nil }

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
