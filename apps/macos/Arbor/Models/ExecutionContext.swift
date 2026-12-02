import Foundation

/// Resolved execution endpoint for embedded and external terminals.
enum ExecutionTarget: Hashable, Sendable {
    case local(URL)
    case remote(SSHLocationProfile, path: String)

    /// Stable identity for PTY lifetime: navigating within the same local host
    /// or the same SSH connection keeps the live shell; crossing hosts restarts it.
    nonisolated var sessionIdentity: String {
        switch self {
        case .local:
            return "local"
        case .remote(let profile, _):
            return "ssh:\(profile.connectionID.rawValue)"
        }
    }

    nonisolated var displayPath: String {
        switch self {
        case .local(let url):
            return url.standardizedFileURL.path
        case .remote(_, let path):
            return path
        }
    }

    nonisolated var remoteHostBadge: String? {
        switch self {
        case .local:
            return nil
        case .remote(let profile, _):
            return profile.endpoint.displayDestination
        }
    }
}

/// Provider-neutral request context for terminals, agents, and external tools.
struct ExecutionContext: Hashable, Sendable {
    let workingDirectory: ItemRef
    let selection: [ItemRef]

    nonisolated init(workingDirectory: ItemRef, selection: [ItemRef] = []) {
        self.workingDirectory = workingDirectory
        self.selection = selection
    }

    nonisolated var intrinsicLocalDirectoryURL: URL? {
        FileProviderRegistry.shared.intrinsicLocalURL(for: workingDirectory)
    }

    nonisolated var intrinsicLocalSelectionURLs: [URL]? {
        let urls = selection.compactMap {
            FileProviderRegistry.shared.intrinsicLocalURL(for: $0)
        }
        return urls.count == selection.count ? urls : nil
    }

    nonisolated var supportsLocalExecution: Bool {
        intrinsicLocalDirectoryURL != nil && intrinsicLocalSelectionURLs != nil
    }

    /// Resolves either a local folder or a registered SSH location for terminal execution.
    nonisolated var target: ExecutionTarget? {
        if let localURL = intrinsicLocalDirectoryURL {
            return .local(localURL)
        }
        if let sshProvider = (try? FileProviderRegistry.shared.provider(for: workingDirectory)) as? SSHFileProvider {
            return .remote(sshProvider.profile, path: workingDirectory.path)
        }
        return nil
    }

    nonisolated var supportsTerminal: Bool {
        target != nil
    }
}
