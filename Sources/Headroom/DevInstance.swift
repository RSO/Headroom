import AppKit
import SwiftUI

/// Identifies a development build, so builds from several checkouts (git
/// worktrees) can run side by side: each has its own settings, shows its
/// branch in the popover, and only replaces its own predecessor.
/// `current` is `nil` in the released app.
struct DevInstance: Equatable {
    /// The branch the build came from, for example `t3/add-provider-logos`.
    let name: String
    /// The checkout the executable was built in. `nil` for a packaged app.
    let root: URL?

    /// Info.plist key that `Scripts/package_app.sh` sets in a linked worktree.
    static let infoKey = "HeadroomDevInstance"

    static let current: DevInstance? = detect()

    /// Where `@AppStorage` reads and writes. A packaged build already has its
    /// own bundle id, so only unbundled runs (`swift run`) need a suite.
    static let defaults: UserDefaults = {
        guard let root = current?.root else { return .standard }
        return UserDefaults(suiteName: defaultsSuite(forCheckout: root)) ?? .standard
    }()

    /// Quits other instances built in the same checkout, so running a new build
    /// replaces the old one and leaves other checkouts' instances alone.
    func replaceOlderInstances() {
        guard let root else { return }
        let buildDirectory = root.appendingPathComponent(".build").path + "/"
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != ownPID {
            guard let path = app.executableURL?.resolvingSymlinksInPath().path,
                  path.hasPrefix(buildDirectory)
            else { continue }
            app.terminate()
        }
    }

    // MARK: - Detection

    private static func detect(bundle: Bundle = .main) -> DevInstance? {
        if bundle.bundleIdentifier != nil {
            guard let name = bundle.object(forInfoDictionaryKey: infoKey) as? String, !name.isEmpty else {
                return nil
            }
            return DevInstance(name: name, root: nil)
        }
        // Unbundled: the executable is in `<checkout>/.build/…`.
        guard let executable = bundle.executableURL?.resolvingSymlinksInPath(),
              let root = checkoutRoot(containing: executable)
        else { return nil }
        return DevInstance(name: branch(ofCheckout: root) ?? root.lastPathComponent, root: root)
    }

    static func checkoutRoot(containing file: URL, fileManager: FileManager = .default) -> URL? {
        var directory = file.deletingLastPathComponent()
        while directory.path != "/" {
            if fileManager.fileExists(atPath: directory.appendingPathComponent("Package.swift").path) {
                return directory
            }
            directory = directory.deletingLastPathComponent()
        }
        return nil
    }

    static func branch(ofCheckout root: URL) -> String? {
        let dotGit = root.appendingPathComponent(".git")
        var directory = dotGit
        // In a linked worktree `.git` is a file that points at the real directory.
        if let pointer = try? String(contentsOf: dotGit, encoding: .utf8) {
            guard let path = gitDirectory(fromPointer: pointer) else { return nil }
            directory = URL(fileURLWithPath: path, relativeTo: root)
        }
        guard let head = try? String(contentsOf: directory.appendingPathComponent("HEAD"), encoding: .utf8) else {
            return nil
        }
        return branch(fromHEAD: head)
    }

    static func gitDirectory(fromPointer pointer: String) -> String? {
        let prefix = "gitdir:"
        let line = pointer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix(prefix) else { return nil }
        let path = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : path
    }

    /// The branch name, or a short commit hash when HEAD is detached.
    static func branch(fromHEAD head: String) -> String? {
        let prefix = "ref: refs/heads/"
        let head = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix(prefix) {
            return String(head.dropFirst(prefix.count))
        }
        return head.isEmpty ? nil : String(head.prefix(7))
    }

    static func defaultsSuite(forCheckout root: URL) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let slug = String(root.lastPathComponent.map { allowed.contains($0) ? $0 : "-" })
        return "Headroom.dev.\(slug)"
    }
}

/// Names the checkout in the popover footer. Empty in the released app.
struct DevInstanceLabel: View {
    var body: some View {
        if let instance = DevInstance.current {
            Label(instance.name, systemImage: "arrow.triangle.branch")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Development build from \(instance.name)")
                .padding(.horizontal, 9)
                .frame(height: 24)
        }
    }
}
