import Foundation
import XCTest
@testable import Headroom

final class DevInstanceTests: XCTestCase {
    func testBranchFromHEAD() {
        XCTAssertEqual(DevInstance.branch(fromHEAD: "ref: refs/heads/main\n"), "main")
        XCTAssertEqual(DevInstance.branch(fromHEAD: "ref: refs/heads/t3/add-provider-logos\n"), "t3/add-provider-logos")
        XCTAssertEqual(DevInstance.branch(fromHEAD: "6186ac8f2b1c4d5e6f708192a3b4c5d6e7f80910\n"), "6186ac8")
        XCTAssertNil(DevInstance.branch(fromHEAD: "\n"))
    }

    func testGitDirectoryFromWorktreePointer() {
        XCTAssertEqual(
            DevInstance.gitDirectory(fromPointer: "gitdir: /repo/.git/worktrees/t3-1234\n"),
            "/repo/.git/worktrees/t3-1234"
        )
        XCTAssertNil(DevInstance.gitDirectory(fromPointer: "not a pointer"))
    }

    func testFindsCheckoutAndBranchOfLinkedWorktree() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("headroom-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: base) }

        let gitDirectory = base.appendingPathComponent("repo/.git/worktrees/feature")
        let checkout = base.appendingPathComponent("worktrees/t3 feature")
        let binDirectory = checkout.appendingPathComponent(".build/arm64-apple-macosx/debug")
        for directory in [gitDirectory, binDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try "ref: refs/heads/t3/feature\n".write(
            to: gitDirectory.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8
        )
        try "gitdir: \(gitDirectory.path)\n".write(
            to: checkout.appendingPathComponent(".git"), atomically: true, encoding: .utf8
        )
        try "".write(to: checkout.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

        let root = try XCTUnwrap(DevInstance.checkoutRoot(containing: binDirectory.appendingPathComponent("Headroom")))
        XCTAssertEqual(root.path, checkout.path)
        XCTAssertEqual(DevInstance.branch(ofCheckout: root), "t3/feature")
        XCTAssertEqual(DevInstance.defaultsSuite(forCheckout: root), "Headroom.dev.t3-feature")
    }

    func testNoCheckoutOutsideAPackage() {
        XCTAssertNil(DevInstance.checkoutRoot(containing: URL(fileURLWithPath: "/usr/bin/true")))
    }
}
