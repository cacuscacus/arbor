import AppKit
import SwiftTerm
import SwiftUI

/// UserDefaults keys shared by the terminal pane and View menu commands.
enum TerminalPreferences {
    static let isVisibleKey = "arbor.terminal.isVisible"
    static let followCwdKey = "arbor.terminal.followCwd"
}

/// Bottom/side terminal chrome: header controls + SwiftTerm PTY host (local or SSH).
struct TerminalPaneView: View {
    /// Focused browser pane execution target.
    let context: ExecutionContext
    @Binding var followCwd: Bool
    @Binding var restartToken: UUID

    var body: some View {
        Group {
            if let target = context.target {
                terminalBody(target: target)
            } else {
                ContentUnavailableView(
                    "Terminal Unavailable",
                    systemImage: "terminal",
                    description: Text("This location does not support terminal execution.")
                )
                .overlay(alignment: .topTrailing) {
                    Button("Close") {
                        UserDefaults.standard.set(false, forKey: TerminalPreferences.isVisibleKey)
                    }
                    .padding(8)
                }
            }
        }
        .background(.background)
    }

    private func terminalBody(target: ExecutionTarget) -> some View {
        let bridge = EmbeddedTerminalBridge.shared
        return VStack(spacing: 0) {
            header(target: target)
            Divider()
            EmbeddedTerminalRepresentable(
                target: target,
                followCwd: followCwd,
                commandToken: bridge.enqueueToken,
                consumeCommand: { bridge.consume() }
            )
            // Recreate the PTY on explicit Restart or when switching between
            // Local ↔ SSH or between two different SSH connections.
            .id("\(restartToken.uuidString)-\(target.sessionIdentity)")
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
    }

    private func header(target: ExecutionTarget) -> some View {
        HStack(spacing: 8) {
            Image(systemName: target.remoteHostBadge == nil ? "terminal" : "network")
                .foregroundStyle(target.remoteHostBadge == nil ? Color.secondary : Color.accentColor)
            Text(target.remoteHostBadge == nil ? "Terminal" : "SSH Terminal")
                .font(.headline)

            if let hostBadge = target.remoteHostBadge {
                Text(hostBadge)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .lineLimit(1)
            }

            Text(target.displayPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(target.displayPath)

            Spacer(minLength: 8)

            Toggle("Follow Folder", isOn: $followCwd)
                .toggleStyle(.checkbox)
                .help("When the browser navigates within this host, cd the shell into the new folder")

            Button("Copy Output") {
                _ = EmbeddedTerminalBridge.shared.copyBufferToPasteboard()
            }
            .help("Copy the terminal buffer to the clipboard")

            Button("Restart") {
                restartToken = UUID()
            }
            .help("Recreate the shell in the current folder")

            Button("Close") {
                UserDefaults.standard.set(false, forKey: TerminalPreferences.isVisibleKey)
            }
            .help("Hide the terminal pane")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - SwiftTerm host

private struct EmbeddedTerminalRepresentable: NSViewRepresentable {
    let target: ExecutionTarget
    let followCwd: Bool
    let commandToken: UUID
    let consumeCommand: () -> String?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 200))
        view.autoresizingMask = [.width, .height]
        view.processDelegate = context.coordinator
        context.coordinator.attach(view: view, target: target)
        EmbeddedTerminalBridge.shared.bufferTextProvider = { [weak view] in
            guard let view else { return nil }
            let data = view.getTerminal().getBufferAsData()
            return String(data: data, encoding: .utf8)
        }
        return view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        context.coordinator.followCwd = followCwd
        if followCwd {
            context.coordinator.followDirectoryIfNeeded(view: nsView, target: target)
        }
        context.coordinator.deliverPendingCommandIfNeeded(
            view: nsView,
            token: commandToken,
            consume: consumeCommand
        )
        EmbeddedTerminalBridge.shared.bufferTextProvider = { [weak nsView] in
            guard let nsView else { return nil }
            let data = nsView.getTerminal().getBufferAsData()
            return String(data: data, encoding: .utf8)
        }
    }

    static func dismantleNSView(_ nsView: LocalProcessTerminalView, coordinator: Coordinator) {
        if EmbeddedTerminalBridge.shared.bufferTextProvider != nil {
            EmbeddedTerminalBridge.shared.bufferTextProvider = nil
        }
        nsView.terminate()
        nsView.processDelegate = nil
    }

    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        var followCwd = true
        /// Last directory path the shell was told to use (start or `cd`).
        var shellPath: String?
        private var requestedTarget: ExecutionTarget?
        private var didStart = false
        private var lastCommandToken: UUID?

        func attach(view: LocalProcessTerminalView, target: ExecutionTarget) {
            requestedTarget = target
            // Start after layout so the PTY gets a non-zero size.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                self.startIfNeeded(view: view, target: target)
            }
        }

        func startIfNeeded(view: LocalProcessTerminalView, target: ExecutionTarget) {
            guard !didStart else { return }
            didStart = true
            launch(view: view, target: target)
        }

        func followDirectoryIfNeeded(view: LocalProcessTerminalView, target: ExecutionTarget) {
            requestedTarget = target
            let nextPath = normalizedPath(for: target)
            guard shellPath != nextPath else { return }
            guard view.process.running else {
                startIfNeeded(view: view, target: target)
                return
            }
            sendCd(view: view, to: target)
        }

        func deliverPendingCommandIfNeeded(
            view: LocalProcessTerminalView,
            token: UUID,
            consume: () -> String?
        ) {
            guard lastCommandToken != token else { return }
            lastCommandToken = token
            guard let command = consume() else { return }

            // Wait briefly for a freshly shown PTY / interactive shell to accept input.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak view] in
                guard let self, let view else { return }
                guard let target = self.requestedTarget else { return }
                self.startIfNeeded(view: view, target: target)
                guard let data = command.data(using: .utf8) else { return }
                view.process.send(data: Array(data)[...])
            }
        }

        private func launch(view: LocalProcessTerminalView, target: ExecutionTarget) {
            switch target {
            case .local(let cwd):
                let directory = cwd.standardizedFileURL
                shellPath = directory.path
                // Login + interactive so ~/.zprofile (Homebrew `brew shellenv`) loads —
                // GUI apps inherit a stripped PATH; non-login `zsh -i` alone often lacks brew.
                view.startProcess(
                    executable: Self.userShell,
                    args: ["-il"],
                    environment: Self.augmentedEnvironment(includeAskpass: false),
                    execName: nil,
                    currentDirectory: directory.path
                )

            case .remote(let profile, let path):
                let normalized = SSHCommandBuilder.normalizedRemotePath(path)
                shellPath = normalized
                let endpointKind: SSHCommandBuilder.EndpointKind
                switch profile.endpoint {
                case .openSSHConfigAlias(let alias):
                    endpointKind = .alias(alias)
                case .direct(let host, let user, let port):
                    endpointKind = .direct(host: host, user: user, port: port)
                }
                let args = SSHCommandBuilder.interactiveSSHArguments(
                    endpoint: endpointKind,
                    identityFile: profile.identityFile,
                    remotePath: normalized
                )
                view.startProcess(
                    executable: "/usr/bin/ssh",
                    args: args,
                    environment: Self.augmentedEnvironment(includeAskpass: true),
                    execName: nil,
                    currentDirectory: FileManager.default.homeDirectoryForCurrentUser.path
                )
            }
        }

        /// Inherit Arbor's environment and ensure common tool prefixes are on PATH.
        private static func augmentedEnvironment(includeAskpass: Bool) -> [String] {
            var env = ProcessInfo.processInfo.environment
            let extras = [
                "/opt/homebrew/bin",
                "/opt/homebrew/sbin",
                "/usr/local/bin",
                NSHomeDirectory() + "/.local/bin",
                NSHomeDirectory() + "/.kimi-code/bin",
            ]
            let current = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            var parts = current.split(separator: ":").map(String.init)
            for prefix in extras.reversed() where !parts.contains(prefix) {
                parts.insert(prefix, at: 0)
            }
            env["PATH"] = parts.joined(separator: ":")
            if includeAskpass {
                // Keep interactive PTY prompts working while still letting
                // SSH_AUTH_SOCK / agent and configured keys authenticate cleanly.
                env["TERM"] = env["TERM"] ?? "xterm-256color"
            }
            return env.map { "\($0.key)=\($0.value)" }
        }

        private func normalizedPath(for target: ExecutionTarget) -> String {
            switch target {
            case .local(let url):
                return url.standardizedFileURL.path
            case .remote(_, let path):
                return SSHCommandBuilder.normalizedRemotePath(path)
            }
        }

        private func sendCd(view: LocalProcessTerminalView, to target: ExecutionTarget) {
            let nextPath = normalizedPath(for: target)
            shellPath = nextPath
            let command: String
            switch target {
            case .local:
                command = "cd \(Self.shellEscape(nextPath))\n"
            case .remote:
                command = SSHCommandBuilder.remoteCdCommand(path: nextPath)
            }
            guard let data = command.data(using: .utf8) else { return }
            view.process.send(data: Array(data)[...])
        }

        static var userShell: String {
            if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty,
               FileManager.default.isExecutableFile(atPath: shell)
            {
                return shell
            }
            return "/bin/zsh"
        }

        /// Single-quote escape safe for `cd '…'`.
        static func shellEscape(_ path: String) -> String {
            SSHCommandBuilder.shellQuote(path)
        }

        // MARK: LocalProcessTerminalViewDelegate

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
            guard let directory else { return }
            if case .local = requestedTarget {
                shellPath = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL.path
            }
        }

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            // Shell exited — leave buffer as-is; user can Restart.
            didStart = false
        }
    }
}
