import AppKit
import Foundation
import SwiftUI

/// Ambient Git status & HEAD content service (always runs off the MainActor with
/// `--no-optional-locks` and strict timeouts so Git operations never stall browsing).
nonisolated enum GitStatusService {
    private static let gitExecutable = "/usr/bin/git"
    private static let statusTimeoutSeconds: Double = 3.0
    private static let showTimeoutSeconds: Double = 5.0

    /// Fast in-process ancestor check for `.git` (directory or worktree file).
    /// Returns `nil` in microseconds when outside any Git repository, avoiding subprocesses.
    static func nearestGitMarkerDirectory(for directory: URL) -> URL? {
        let fm = FileManager.default
        var current = directory.standardizedFileURL
        var depth = 0
        while depth < 64 {
            let dotGit = current.appendingPathComponent(".git").path
            if fm.fileExists(atPath: dotGit) {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            current = parent
            depth += 1
        }
        return nil
    }

    /// Loads the ambient `GitRepoSnapshot` for `directory`, or `nil` if not inside a Git repo.
    static func loadStatus(for directory: URL) async -> GitRepoSnapshot? {
        let standardized = directory.standardizedFileURL
        guard nearestGitMarkerDirectory(for: standardized) != nil else { return nil }
        guard FileManager.default.isExecutableFile(atPath: gitExecutable) else { return nil }

        return await Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return nil }

            guard let rootResult = runGit(
                arguments: ["-C", standardized.path, "rev-parse", "--show-toplevel"],
                timeoutSeconds: statusTimeoutSeconds
            ), rootResult.status == 0 else {
                return nil
            }
            let repoRoot = String(decoding: rootResult.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !repoRoot.isEmpty, !Task.isCancelled else { return nil }

            guard let statusResult = runGit(
                arguments: [
                    "-C", repoRoot,
                    "--no-optional-locks",
                    "status",
                    "--porcelain=v2",
                    "--branch",
                    "-z",
                    "--ignored=matching",
                ],
                timeoutSeconds: statusTimeoutSeconds
            ), statusResult.status == 0 else {
                return nil
            }

            guard !Task.isCancelled else { return nil }
            return GitStatusParser.parsePorcelainV2Z(statusResult.stdout, repoRootPath: repoRoot)
        }.value
    }

    /// Reads the committed `HEAD` contents of `fileURL` inside `repoRoot` for Diff against HEAD.
    static func headFileContents(for fileURL: URL, repoRoot: URL) async throws -> Data {
        let normalizedRoot = GitRepoSnapshot.normalizePath(repoRoot.standardizedFileURL.path)
        let normalizedFile = GitRepoSnapshot.normalizePath(fileURL.standardizedFileURL.path)
        let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
        guard normalizedFile.hasPrefix(prefix) else {
            throw QuickDiffError.unreadable("HEAD:\(fileURL.lastPathComponent)")
        }
        let relPath = String(normalizedFile.dropFirst(prefix.count))

        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard let result = runGit(
                arguments: [
                    "-C", normalizedRoot,
                    "--no-optional-locks",
                    "show",
                    "HEAD:\(relPath)",
                ],
                timeoutSeconds: showTimeoutSeconds
            ) else {
                throw QuickDiffError.unreadable("HEAD:\(relPath)")
            }
            if result.status != 0 {
                throw QuickDiffError.unreadable("HEAD:\(relPath)")
            }
            return result.stdout
        }.value
    }

    private struct GitRunResult {
        let status: Int32
        let stdout: Data
    }

    private static func runGit(arguments: [String], timeoutSeconds: Double) -> GitRunResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitExecutable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // Never block waiting for terminal prompts or SSH passphrases during ambient status checks.
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return nil
        }

        let timedOut = LockedFlag()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler {
            if process.isRunning {
                timedOut.set()
                process.terminate()
            }
        }
        timer.resume()

        // Drain stdout before waitUntilExit to avoid pipe deadlocks on large repos.
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()

        guard !timedOut.isSet else { return nil }
        return GitRunResult(status: process.terminationStatus, stdout: stdoutData)
    }
}

private nonisolated final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

// MARK: - Ambient Visual Styling

extension GitFileStatus {
    var swiftUIColor: Color {
        switch self {
        case .modified: return .orange
        case .added: return .green
        case .untracked: return .mint
        case .deleted, .conflicted: return .red
        case .renamed: return .blue
        case .ignored: return .secondary
        }
    }

    var nsColor: NSColor {
        switch self {
        case .modified: return .systemOrange
        case .added: return .systemGreen
        case .untracked: return .systemTeal
        case .deleted, .conflicted: return .systemRed
        case .renamed: return .systemBlue
        case .ignored: return .secondaryLabelColor
        }
    }
}

// MARK: - Installed IDE Discovery ("Open in IDE")

struct InstalledIDE: Identifiable, Hashable {
    let id: String
    let name: String
    let appURL: URL

    var icon: NSImage {
        let img = NSWorkspace.shared.icon(forFile: appURL.path)
        let copy = (img.copy() as? NSImage) ?? img
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

@MainActor
enum IDEApplicationCatalog {
    private struct Candidate {
        let name: String
        let bundleIDs: [String]
        let appNames: [String]
    }

    private static let candidates: [Candidate] = [
        Candidate(name: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"], appNames: ["Cursor"]),
        Candidate(name: "Visual Studio Code", bundleIDs: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"], appNames: ["Visual Studio Code", "Visual Studio Code - Insiders"]),
        Candidate(name: "Zed", bundleIDs: ["dev.zed.Zed", "dev.zed.Zed-Preview"], appNames: ["Zed", "Zed Preview"]),
        Candidate(name: "Xcode", bundleIDs: ["com.apple.dt.Xcode"], appNames: ["Xcode"]),
        Candidate(name: "Windsurf", bundleIDs: ["com.exafunction.windsurf"], appNames: ["Windsurf"]),
        Candidate(name: "IntelliJ IDEA", bundleIDs: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"], appNames: ["IntelliJ IDEA", "IntelliJ IDEA CE"]),
        Candidate(name: "WebStorm", bundleIDs: ["com.jetbrains.WebStorm"], appNames: ["WebStorm"]),
        Candidate(name: "PyCharm", bundleIDs: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"], appNames: ["PyCharm", "PyCharm CE"]),
        Candidate(name: "GoLand", bundleIDs: ["com.jetbrains.goland"], appNames: ["GoLand"]),
        Candidate(name: "Sublime Text", bundleIDs: ["com.sublimetext.4", "com.sublimetext.3"], appNames: ["Sublime Text"]),
        Candidate(name: "Nova", bundleIDs: ["com.panic.Nova"], appNames: ["Nova"]),
    ]

    private static var cached: [InstalledIDE]?

    static func installedIDEs() -> [InstalledIDE] {
        if let cached { return cached }
        let workspace = NSWorkspace.shared
        let fm = FileManager.default
        var found: [InstalledIDE] = []

        for candidate in candidates {
            var resolvedURL: URL?
            for bundleID in candidate.bundleIDs {
                if let url = workspace.urlForApplication(withBundleIdentifier: bundleID) {
                    resolvedURL = url
                    break
                }
            }
            if resolvedURL == nil {
                for appName in candidate.appNames {
                    let appPath = "/Applications/\(appName).app"
                    if fm.fileExists(atPath: appPath) {
                        resolvedURL = URL(fileURLWithPath: appPath)
                        break
                    }
                }
            }
            if let appURL = resolvedURL {
                found.append(InstalledIDE(id: candidate.name, name: candidate.name, appURL: appURL))
            }
        }
        cached = found
        return found
    }

    static func open(_ targetURLs: [URL], in ide: InstalledIDE) {
        guard !targetURLs.isEmpty else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(targetURLs, withApplicationAt: ide.appURL, configuration: config)
    }
}
