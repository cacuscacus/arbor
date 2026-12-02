import Foundation

/// Classifies the source→destination pair for file transfer routing and HUD labeling.
nonisolated enum CrossLocationTransferRoute: Equatable, Sendable {
    case sameVolume
    case localToLocalCrossVolume
    case localToRemote
    case remoteToLocal
    case remoteToRemote(sameVolume: Bool)

    static func classify(
        sourceIsLocal: Bool,
        destinationIsLocal: Bool,
        sameVolume: Bool
    ) -> CrossLocationTransferRoute {
        switch (sourceIsLocal, destinationIsLocal) {
        case (true, true):
            return sameVolume ? .sameVolume : .localToLocalCrossVolume
        case (true, false):
            return .localToRemote
        case (false, true):
            return .remoteToLocal
        case (false, false):
            return .remoteToRemote(sameVolume: sameVolume)
        }
    }

    /// True when the transfer crosses a local↔remote or remoteA↔remoteB boundary.
    var isCrossLocation: Bool {
        switch self {
        case .sameVolume, .localToLocalCrossVolume:
            return false
        case .localToRemote, .remoteToLocal:
            return true
        case .remoteToRemote(let sameVolume):
            return !sameVolume
        }
    }

    /// Human-readable gerund for the floating Transfer Progress HUD.
    func progressVerb(isCopy: Bool) -> String {
        switch self {
        case .localToRemote:
            return isCopy ? "Uploading" : "Moving to Remote"
        case .remoteToLocal:
            return isCopy ? "Downloading" : "Moving to Local"
        case .remoteToRemote:
            return isCopy ? "Copying Remotely" : "Moving Remotely"
        case .sameVolume, .localToLocalCrossVolume:
            return isCopy ? "Copying" : "Moving"
        }
    }
}

/// Finder-consistent cross-location drag policy:
/// - Same-location drag defaults to Move (Option = Copy).
/// - Cross-location drag (Local ↔ SSH or SSH A ↔ SSH B) defaults to Copy
///   (Command = Move) so dragging across machines never silently deletes source files.
nonisolated enum CrossLocationOperationPolicy {
    static func shouldCopyOnDrag(
        isCrossLocation: Bool,
        optionPressed: Bool,
        commandPressed: Bool
    ) -> Bool {
        if isCrossLocation {
            return !commandPressed || optionPressed
        }
        return optionPressed
    }
}

/// Pure, Codable payload carried in `cacus.arbor.item-ref` drag pasteboard entries
/// so remote `ItemRef`s can be dragged between split panes, tabs, and sidebar favorites.
nonisolated struct ArborDragItemRecord: Codable, Equatable, Hashable, Sendable {
    let volumeID: String
    let path: String

    static let typeIdentifier = "cacus.arbor.item-ref"

    static func encode(_ record: ArborDragItemRecord) -> Data? {
        try? JSONEncoder().encode(record)
    }

    static func decode(_ data: Data) -> ArborDragItemRecord? {
        try? JSONDecoder().decode(ArborDragItemRecord.self, from: data)
    }
}

/// Pure OpenSSH argument and shell command builder for Phase 6d remote terminals.
nonisolated enum SSHCommandBuilder {
    enum EndpointKind: Equatable, Sendable {
        case alias(String)
        case direct(host: String, user: String?, port: UInt16)
    }

    /// POSIX single-quote escaping safe for any path (including spaces, quotes, `$`, backticks).
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Normalizes a remote POSIX path so empty paths become `/`.
    static func normalizedRemotePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        if trimmed == "/" { return "/" }
        var normalized = trimmed
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Interactive shell `cd` line sent to an already-connected remote terminal
    /// when Follow Folder is enabled.
    static func remoteCdCommand(path: String) -> String {
        "cd -- \(shellQuote(normalizedRemotePath(path)))\n"
    }

    /// Arguments for `/usr/bin/ssh` to open an interactive login shell inside `remotePath`.
    ///
    /// Keeps `StrictHostKeyChecking=yes` so untrusted/changed keys are never
    /// silently accepted, matching `arbor-sftp-helper`.
    static func interactiveSSHArguments(
        endpoint: EndpointKind,
        identityFile: String?,
        remotePath: String
    ) -> [String] {
        var args: [String] = [
            "-tt",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30",
        ]

        let destination: String
        switch endpoint {
        case .alias(let alias):
            destination = alias
        case .direct(let host, let user, let port):
            if let user, !user.isEmpty {
                args += ["-l", user]
            }
            if let identityFile, !identityFile.isEmpty {
                args += ["-i", identityFile, "-o", "IdentitiesOnly=yes"]
            }
            if port != 22 {
                args += ["-p", String(port)]
            }
            destination = host
        }

        let targetDir = normalizedRemotePath(remotePath)
        let remoteCommand = "cd -- \(shellQuote(targetDir)) && exec ${SHELL:-/bin/sh} -l"
        args += [destination, remoteCommand]
        return args
    }

    /// Full shell-quoted command line for launching an external Terminal.app window.
    static func externalTerminalCommand(
        endpoint: EndpointKind,
        identityFile: String?,
        remotePath: String
    ) -> String {
        let args = interactiveSSHArguments(
            endpoint: endpoint,
            identityFile: identityFile,
            remotePath: remotePath
        )
        return (["/usr/bin/ssh"] + args).map(shellQuote).joined(separator: " ")
    }
}
