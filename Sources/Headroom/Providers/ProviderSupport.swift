import Foundation

/// Parses ISO-8601 timestamps with or without fractional seconds.
enum ISO8601Timestamp {
    private static let withFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let standard = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = try? withFractional.parse(trimmed) {
            return date
        }
        return try? standard.parse(trimmed)
    }
}

/// Carries whether the current refresh was explicitly triggered by the user.
enum RefreshContext {
    @TaskLocal static var isUserInitiated = false
}

/// Runs local CLI tools asynchronously with bounded timeouts and LaunchServices-safe PATH lookup.
enum CLIProcess {
    struct Output: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    enum Error: LocalizedError, Sendable {
        case executableNotFound(String)
        case launchFailed(String, String)
        case timedOut(String, TimeInterval)

        var errorDescription: String? {
            switch self {
            case let .executableNotFound(name):
                return "\(name) CLI not found"
            case let .launchFailed(name, reason):
                return "Failed to launch \(name): \(reason)"
            case let .timedOut(name, seconds):
                return "\(name) timed out after \(Int(seconds))s"
            }
        }
    }

    /// Standard search directories added on top of PATH so packaged GUI apps launched via
    /// Finder or Login Items can still find user-installed CLIs (`~/.local/bin`, Homebrew, etc.).
    static func searchDirectories(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let pathEntries = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }

        let extra = [
            "\(home)/.local/bin",
            "\(home)/.claude/local",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.antigravity/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.asdf/shims",
            "\(home)/.local/share/mise/shims",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]

        var seen = Set<String>()
        var result: [String] = []
        for dir in pathEntries + extra where seen.insert(dir).inserted {
            result.append(dir)
        }
        return result
    }

    private static func isExecutableRegularFile(atPath path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: path)
    }

    static func resolveBinary(
        named name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String? {
        if name.contains("/") {
            return isExecutableRegularFile(atPath: name, fileManager: fileManager) ? name : nil
        }
        for directory in searchDirectories(environment: environment) {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if isExecutableRegularFile(atPath: candidate, fileManager: fileManager) {
                return candidate
            }
        }
        return nil
    }

    static func augmentedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        env["PATH"] = searchDirectories(environment: base).joined(separator: ":")
        return env
    }

    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 15
    ) async throws -> Output {
        guard let resolved = resolveBinary(named: executable) else {
            throw Error.executableNotFound(executable)
        }

        let displayName = URL(fileURLWithPath: resolved).lastPathComponent
        let env = environment ?? augmentedEnvironment()

        final class ProcessBox: @unchecked Sendable {
            let process = Process()
            private let lock = NSLock()
            private var terminated = false

            func terminateIfRunning() {
                lock.lock()
                defer { lock.unlock() }
                guard !terminated else { return }
                terminated = true
                if process.isRunning {
                    process.terminate()
                }
            }
        }

        let box = ProcessBox()
        let process = box.process
        process.executableURL = URL(fileURLWithPath: resolved)
        process.arguments = arguments
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let queue = DispatchQueue(label: "io.github.rso.headroom.cli.\(displayName)", attributes: .concurrent)
                let group = DispatchGroup()

                final class Locked<T>: @unchecked Sendable {
                    private let lock = NSLock()
                    private var value: T
                    init(_ value: T) { self.value = value }
                    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
                    func set(_ newValue: T) { lock.lock(); defer { lock.unlock() }; value = newValue }
                    func exchange(_ newValue: T) -> T {
                        lock.lock()
                        defer { lock.unlock() }
                        let old = value
                        value = newValue
                        return old
                    }
                }

                let stdoutData = Locked(Data())
                let stderrData = Locked(Data())
                let timedOut = Locked(false)
                let resumed = Locked(false)

                func finish(_ result: Result<Output, Swift.Error>) {
                    guard !resumed.exchange(true) else { return }
                    continuation.resume(with: result)
                }

                do {
                    try process.run()
                } catch {
                    finish(.failure(Error.launchFailed(displayName, error.localizedDescription)))
                    return
                }

                // Drain stdout and stderr concurrently to avoid pipe buffer deadlocks.
                group.enter()
                queue.async {
                    stdoutData.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                group.enter()
                queue.async {
                    stderrData.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }

                let timeoutTask = Task.detached {
                    try? await Task.sleep(for: .seconds(max(0.5, timeout)))
                    guard !Task.isCancelled else { return }
                    guard box.process.isRunning else { return }
                    timedOut.set(true)
                    box.terminateIfRunning()
                    try? await Task.sleep(for: .milliseconds(500))
                    if box.process.isRunning {
                        kill(box.process.processIdentifier, SIGKILL)
                    }
                }

                queue.async {
                    box.process.waitUntilExit()
                    timeoutTask.cancel()
                    group.wait()

                    if Task.isCancelled {
                        finish(.failure(CancellationError()))
                    } else if timedOut.get() {
                        finish(.failure(Error.timedOut(displayName, timeout)))
                    } else {
                        finish(.success(Output(
                            exitCode: box.process.terminationStatus,
                            stdout: stdoutData.get(),
                            stderr: stderrData.get()
                        )))
                    }
                }
            }
        } onCancel: {
            box.terminateIfRunning()
        }
    }
}
