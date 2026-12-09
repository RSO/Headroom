import Foundation
import XCTest
@testable import Headroom

final class CLIGatingTests: XCTestCase {
    // MARK: - Binary lookup

    func testResolveBinaryFindsExecutableAndSymlinkAndSkipsDirectories() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-cli-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: base) }

        let bin = base.appendingPathComponent("bin")
        let targets = base.appendingPathComponent("targets")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targets, withIntermediateDirectories: true)

        // A directory sharing the CLI name must not count as an executable.
        try FileManager.default.createDirectory(at: bin.appendingPathComponent("dirtool"), withIntermediateDirectories: true)

        // A non-executable file must not count.
        let nonExec = bin.appendingPathComponent("noexec")
        try "#!/bin/sh\n".write(to: nonExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)

        // A regular executable file.
        let regularExec = bin.appendingPathComponent("realtool")
        try "#!/bin/sh\n".write(to: regularExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: regularExec.path)

        // A symlink pointing to an executable file (like `~/.local/bin/claude`).
        let symlinkTarget = targets.appendingPathComponent("versioned-tool")
        try "#!/bin/sh\n".write(to: symlinkTarget, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: symlinkTarget.path)
        let symlink = bin.appendingPathComponent("linkedtool")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: symlinkTarget)

        let env = ["HOME": base.path, "PATH": bin.path]

        XCTAssertNil(CLIProcess.resolveBinary(named: "dirtool", environment: env))
        XCTAssertNil(CLIProcess.resolveBinary(named: "noexec", environment: env))
        XCTAssertNil(CLIProcess.resolveBinary(named: "missingtool", environment: env))
        XCTAssertEqual(CLIProcess.resolveBinary(named: "realtool", environment: env), regularExec.path)
        XCTAssertEqual(CLIProcess.resolveBinary(named: "linkedtool", environment: env), symlink.path)

        // Direct path lookups obey the same directory/executable rules.
        XCTAssertNil(CLIProcess.resolveBinary(named: bin.appendingPathComponent("dirtool").path, environment: env))
        XCTAssertEqual(CLIProcess.resolveBinary(named: regularExec.path, environment: env), regularExec.path)
    }

    // MARK: - Provider gating

    func testClaudeProviderReturnsEmptyWhenCLINotFound() async throws {
        let provider = ClaudeUsageProvider(resolveCLI: { nil })
        let subscriptions = try await provider.fetch()
        XCTAssertEqual(subscriptions, [])
    }

    func testAntigravityProviderReturnsEmptyWhenCLINotFound() async throws {
        let provider = AntigravityUsageProvider(resolveCLI: { nil })
        let subscriptions = try await provider.fetch()
        XCTAssertEqual(subscriptions, [])
    }

    func testAntigravityProviderReturnsEmptyWhenExecutableDisappearsBeforeRun() async throws {
        let missingPath = "/nonexistent-\(UUID().uuidString)/agy"
        let provider = AntigravityUsageProvider(resolveCLI: { missingPath })
        let subscriptions = try await provider.fetch()
        XCTAssertEqual(subscriptions, [])
    }

    // MARK: - Store behavior

    @MainActor
    func testUsageStoreHidesMissingProviderSectionWithoutError() async {
        struct WorkingProvider: UsageProvider {
            let subscription: Subscription
            func fetch() async throws -> [Subscription] { [subscription] }
        }

        let claude = Subscription(
            id: "claude",
            name: "Claude",
            logo: .claude,
            limits: [Limit(id: "claude.weekly", name: "Weekly", used: 0.2, resetsAt: nil)]
        )
        let store = UsageStore(
            providers: [
                WorkingProvider(subscription: claude),
                AntigravityUsageProvider(resolveCLI: { nil }),
            ],
            startLoop: false
        )

        await store.refresh(force: true)

        XCTAssertEqual(store.subscriptions, [claude])
        XCTAssertNotNil(store.lastUpdated)
        XCTAssertNil(store.lastError)
    }

    @MainActor
    func testUsageStoreRemovesSectionWhenCLIIsUninstalled() async {
        actor Toggle {
            var installed = true
            func set(_ value: Bool) { installed = value }
        }
        struct ToggleProvider: UsageProvider {
            let toggle: Toggle
            let subscription: Subscription
            func fetch() async throws -> [Subscription] {
                await toggle.installed ? [subscription] : []
            }
        }

        let toggle = Toggle()
        let claude = Subscription(
            id: "claude",
            name: "Claude",
            logo: .claude,
            limits: [Limit(id: "claude.weekly", name: "Weekly", used: 0.2, resetsAt: nil)]
        )
        let antigravity = Subscription(
            id: "antigravity",
            name: "Antigravity",
            logo: .antigravity,
            limits: [Limit(id: "ag.5h", name: "Gemini · 5-hour", used: 0.1, resetsAt: nil)]
        )

        let store = UsageStore(
            providers: [
                ToggleProvider(toggle: toggle, subscription: claude),
                ToggleProvider(toggle: Toggle(), subscription: antigravity),
            ],
            startLoop: false
        )

        await store.refresh(force: true)
        XCTAssertEqual(store.subscriptions, [claude, antigravity])

        await toggle.set(false)
        await store.refresh(force: true)
        XCTAssertEqual(store.subscriptions, [antigravity])
        XCTAssertNil(store.lastError)
    }

    @MainActor
    func testUsageStoreMarksUpdatedWithoutErrorWhenNoCLIsAreInstalled() async {
        let store = UsageStore(
            providers: [
                ClaudeUsageProvider(resolveCLI: { nil }),
                AntigravityUsageProvider(resolveCLI: { nil }),
            ],
            startLoop: false
        )

        await store.refresh(force: true)

        XCTAssertEqual(store.subscriptions, [])
        XCTAssertNotNil(store.lastUpdated)
        XCTAssertNil(store.lastError)
    }

    @MainActor
    func testUsageStoreDoesNotMarkUpdatedWhenOnlyInstalledProviderFails() async {
        struct FailingProvider: UsageProvider {
            struct FakeError: LocalizedError { var errorDescription: String? { "Claude not signed in" } }
            func fetch() async throws -> [Subscription] { throw FakeError() }
        }

        let store = UsageStore(
            providers: [
                FailingProvider(),
                AntigravityUsageProvider(resolveCLI: { nil }),
            ],
            startLoop: false
        )

        await store.refresh(force: true)

        XCTAssertEqual(store.subscriptions, [])
        XCTAssertNil(store.lastUpdated)
        XCTAssertEqual(store.lastError, "Claude not signed in")
    }
}
