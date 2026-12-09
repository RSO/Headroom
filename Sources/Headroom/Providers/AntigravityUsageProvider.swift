import Foundation
import OSLog

// Antigravity CLI usage report parsing inspired by CodexBar
// (https://github.com/steipete/CodexBar), MIT License, Copyright (c) 2026 Peter Steinberger.

/// Fetches live Antigravity usage limits by running `agy usage --json`.
struct AntigravityUsageProvider: UsageProvider {
    enum ProviderError: LocalizedError, Sendable {
        case notSignedIn
        case commandFailed(String)
        case invalidResponse
        case emptyUsage

        var errorDescription: String? {
            switch self {
            case .notSignedIn:
                return "Antigravity not signed in — run `agy`"
            case let .commandFailed(detail):
                return "Antigravity CLI failed: \(detail)"
            case .invalidResponse:
                return "Couldn’t read Antigravity usage"
            case .emptyUsage:
                return "Antigravity returned no usage limits"
            }
        }
    }

    static let cliName = "agy"

    private let resolveCLI: @Sendable () -> String?

    init(resolveCLI: @escaping @Sendable () -> String? = { CLIProcess.resolveBinary(named: Self.cliName) }) {
        self.resolveCLI = resolveCLI
    }

    private static let log = Logger(subsystem: "io.github.rso.headroom", category: "antigravity")

    func fetch() async throws -> [Subscription] {
        guard let cliPath = resolveCLI() else {
            return []
        }

        let output: CLIProcess.Output
        do {
            output = try await CLIProcess.run(
                executable: cliPath,
                arguments: ["usage", "--json"],
                timeout: 15
            )
        } catch CLIProcess.Error.executableNotFound {
            return []
        }

        guard output.exitCode == 0 else {
            let stderr = String(data: output.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let stdout = String(data: output.stdout, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let combined = (stderr.isEmpty ? stdout : stderr).lowercased()
            if combined.contains("not signed in")
                || combined.contains("not logged in")
                || combined.contains("login")
                || combined.contains("unauthenticated")
            {
                throw ProviderError.notSignedIn
            }
            let summary = (stderr.isEmpty ? "exit \(output.exitCode)" : stderr)
                .replacingOccurrences(of: "\n", with: " ")
            Self.log.error("agy usage exited \(output.exitCode): \(summary)")
            throw ProviderError.commandFailed(String(summary.prefix(120)))
        }

        let limits = try Self.parseLimits(from: output.stdout)
        return [Subscription(id: "antigravity", name: "Antigravity", logo: .antigravity, limits: limits)]
    }

    // MARK: - Response parsing

    static func parseLimits(from rawData: Data) throws -> [Limit] {
        let data = extractJSONObject(from: rawData)

        struct CLIReport: Decodable {
            struct Command: Decodable {
                struct QuotaData: Decodable {
                    struct Group: Decodable {
                        struct Bucket: Decodable {
                            let bucketId: String?
                            let id: String?
                            let displayName: String?
                            let name: String?
                            let window: String?
                            let disabled: Bool?
                            let remainingFraction: Double?
                            let resetTime: String?
                        }

                        let displayName: String?
                        let name: String?
                        let buckets: [Bucket]?
                    }

                    let groups: [Group]?
                }

                let name: String
                let data: QuotaData?
            }

            let status: String
            let command: Command?
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let report: CLIReport
        do {
            report = try decoder.decode(CLIReport.self, from: data)
        } catch {
            throw ProviderError.invalidResponse
        }

        guard report.status == "SUCCESS",
              report.command?.name == "usage",
              let groups = report.command?.data?.groups
        else {
            throw ProviderError.invalidResponse
        }

        var result: [Limit] = []

        for group in groups {
            let groupTitle = shortGroupName(group.displayName ?? group.name ?? "")
            let rawBuckets = (group.buckets ?? []).enumerated().filter { _, bucket in
                guard bucket.disabled != true else { return false }
                guard let remaining = bucket.remainingFraction, remaining.isFinite else { return false }
                return true
            }

            // Show shorter window (5-hour) before weekly, matching docs/DESIGN.md.
            let sortedBuckets = rawBuckets.sorted { lhs, rhs in
                let lRank = windowSortRank(window: lhs.element.window, name: lhs.element.displayName ?? lhs.element.name)
                let rRank = windowSortRank(window: rhs.element.window, name: rhs.element.displayName ?? rhs.element.name)
                if lRank != rRank { return lRank < rRank }
                return lhs.offset < rhs.offset
            }

            for (_, bucket) in sortedBuckets {
                guard let remaining = bucket.remainingFraction, remaining.isFinite else { continue }
                let bucketID = (bucket.bucketId ?? bucket.id ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bucketID.isEmpty else { continue }

                let used = min(max(1.0 - remaining, 0), 1)
                let parsedReset = ISO8601Timestamp.parse(bucket.resetTime)
                // `agy` uses Unix epoch (`1970-01-01T00:00:00Z`) when a limit window hasn't started.
                let resetsAt: Date? = if let parsedReset, parsedReset.timeIntervalSince1970 > 1 {
                    parsedReset
                } else {
                    nil
                }

                let windowName = shortWindowName(
                    window: bucket.window,
                    rawName: bucket.displayName ?? bucket.name ?? bucketID
                )
                let displayName = groupTitle.isEmpty ? windowName : "\(groupTitle) · \(windowName)"

                result.append(Limit(
                    id: "antigravity.\(bucketID)",
                    name: displayName,
                    used: used,
                    resetsAt: resetsAt,
                    window: windowLength(windowName)
                ))
            }
        }

        guard !result.isEmpty else {
            throw ProviderError.emptyUsage
        }
        return result
    }

    private static func extractJSONObject(from data: Data) -> Data {
        guard let openBrace = data.firstIndex(of: UInt8(ascii: "{")),
              let closeBrace = data.lastIndex(of: UInt8(ascii: "}")),
              openBrace <= closeBrace
        else {
            return data
        }
        return data[openBrace...closeBrace]
    }

    /// "Gemini Models" -> "Gemini", "Claude and GPT models" -> "Claude & GPT".
    static func shortGroupName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(" models") {
            name = String(name.dropLast(" models".count))
        }
        name = name.replacingOccurrences(
            of: " and ",
            with: " & ",
            options: .caseInsensitive
        )
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func windowSortRank(window: String?, name: String?) -> Int {
        let normalizedWindow = window?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedName = name?.lowercased() ?? ""
        if normalizedWindow == "5h" || normalizedName.contains("five hour") || normalizedName.contains("5-hour") {
            return 0
        }
        if normalizedWindow == "weekly" || normalizedName.contains("weekly") {
            return 1
        }
        return 2
    }

    /// The length of a window named by `shortWindowName`. `nil` for windows it does not know.
    private static func windowLength(_ shortName: String) -> TimeInterval? {
        switch shortName {
        case "5-hour": 5 * 3_600
        case "Weekly": 7 * 86_400
        default: nil
        }
    }

    private static func shortWindowName(window: String?, rawName: String) -> String {
        let normalizedWindow = window?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = normalizedName.lowercased()

        if normalizedWindow == "5h" || lower.contains("five hour") || lower.contains("5-hour") {
            return "5-hour"
        }
        if normalizedWindow == "weekly" || lower.contains("weekly") {
            return "Weekly"
        }
        if lower.hasSuffix(" limit remaining") {
            return String(normalizedName.dropLast(" limit remaining".count))
        }
        return normalizedName
    }
}
