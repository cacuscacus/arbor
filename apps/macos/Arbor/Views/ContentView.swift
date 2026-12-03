import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Root layout: tab bar + sidebar + file browser (optional horizontal split per tab)
/// and an optional embedded PTY terminal bound to the focused pane’s cwd.
/// Wired to Rust via FFI in a later pass.
struct ContentView: View {
    @State private var tabs: [BrowserTab]
    @State private var selectedTabID: BrowserTab.ID
    @State private var favorites = SidebarFavoritesStore.shared
    @State private var dragState = FileDragState()
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var sessionWindowID = UUID()
    @State private var restoredFrame: CGRect?
    @AppStorage(TerminalPreferences.isVisibleKey) private var isTerminalVisible = false
    @AppStorage(TerminalPreferences.followCwdKey) private var followCwd = true
    @AppStorage(InspectorPreferences.isVisibleKey) private var isInspectorVisible = false
    @State private var terminalRestartToken = UUID()
    @State private var sshPrompt: SSHAskpassService.Prompt?
    @Bindable private var agentRun = AgentRunCoordinator.shared
    @State private var windowSort = WindowBrowserSortStore()
    /// Tab currently being dragged for reorder within the floating strip.
    @State private var draggingTabID: BrowserTab.ID?
    /// True while a folder drag is hovering the tab strip (opens as new tabs on drop).
    @State private var isTabBarFolderTargeted = false

    init(rootDirectory: URL? = nil) {
        if rootDirectory == nil, let snapshot = BrowserSessionStore.shared.dequeuePendingWindow() {
            let material = snapshot.makeBrowserTabs()
            _tabs = State(initialValue: material.tabs)
            _selectedTabID = State(initialValue: material.selectedTabID)
            if let frame = snapshot.frame, frame.isReasonable {
                _restoredFrame = State(initialValue: frame.cgRect)
            } else {
                _restoredFrame = State(initialValue: nil)
            }
            return
        }

        let root = rootDirectory.map(LocalFileLocation.item(for:))
            ?? WindowLaunchCoordinator.dequeueRoot()
        let tab = BrowserTab(root: root)
        _tabs = State(initialValue: [tab])
        _selectedTabID = State(initialValue: tab.id)
        _restoredFrame = State(initialValue: nil)
    }

    private var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    /// Paths + focus + selection — drives debounced session persistence.
    private var sessionFingerprint: String {
        let tabPart = tabs.map { tab in
            let paths = tab.panes.map {
                "\($0.navigation.current.volumeID.rawValue):\($0.navigation.current.path)"
            }.joined(separator: "\u{1e}")
            let focus = tab.panes.firstIndex(where: { $0.id == tab.focusedPaneID }) ?? 0
            return "\(paths)\u{1f}\(focus)"
        }.joined(separator: "\u{1d}")
        let selectedIndex = tabs.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        return "\(tabPart)\u{1c}\(selectedIndex)"
    }

    /// Focused provider-neutral context. Unsupported remotes never fall back to Home.
    private var focusedExecutionContext: ExecutionContext {
        ExecutionContext(
            workingDirectory: selectedTab?.navigation.current
                ?? LocalFileLocation.item(for: FileManager.default.homeDirectoryForCurrentUser)
        )
    }

    var body: some View {
        Group {
            if isTerminalVisible {
                VSplitView {
                    browserSplit
                    TerminalPaneView(
                        context: focusedExecutionContext,
                        followCwd: $followCwd,
                        restartToken: $terminalRestartToken
                    )
                    .frame(minHeight: 120)
                    .layoutPriority(-1)
                }
            } else {
                browserSplit
            }
        }
        .background(WindowChromeConfigurator())
        .background(
            SessionWindowFrameTracker(
                windowID: sessionWindowID,
                initialFrame: restoredFrame
            )
        )
        .focusEffectDisabled()
        .environment(windowSort)
        .focusedSceneValue(\.activeBrowserTab, selectedTab)
        .focusedSceneValue(\.windowBrowserSort, windowSort)
        .background {
            tabShortcuts
        }
        .sheet(item: $agentRun.request) { request in
            RunAgentSheet(
                context: request.context
            )
        }
        .sheet(item: $sshPrompt) { prompt in
            SSHAskpassPromptSheet(prompt: prompt)
        }
        .onAppear {
            DragAutoScrollController.shared.install()
            SSHAskpassService.shared.onPromptChange = {
                Task { @MainActor in
                    presentNextSSHPrompt()
                }
            }
        }
        .alert(
            "Could not run agent",
            isPresented: Binding(
                get: { agentRun.launchError != nil },
                set: { if !$0 { agentRun.launchError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { agentRun.launchError = nil }
        } message: {
            Text(agentRun.launchError ?? "")
        }
        .onChange(of: sessionFingerprint, initial: true) { _, _ in
            publishSession()
        }
        .onDisappear {
            BrowserSessionStore.shared.removeWindow(id: sessionWindowID)
            BrowserSessionStore.shared.saveNow()
        }
    }

    /// Sidebar + detail; tab strip lives only in the detail column (Finder-style).
    private var browserSplit: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            if let tab = selectedTab {
                SidebarView(
                    navigation: tab.navigation,
                    favorites: favorites,
                    dragState: dragState,
                    onOpenInSplit: { url in
                        tab.openInSplit(folder: url)
                    },
                    onOpenInNewTab: { item in
                        openInNewTab(item)
                    },
                    onTransferFiles: { items, destination, operation in
                        await transferIntoFavorite(
                            items,
                            destination: destination,
                            operation: operation,
                            tab: tab
                        )
                    }
                )
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
            }
        } detail: {
            // Keep every tab's browser mounted so @State (selection, view mode, …)
            // survives tab switches; only the active tab receives hits / focus values.
            // Within a tab, both split panes stay mounted for the same reason.
            ZStack {
                ForEach(tabs) { tab in
                    let active = tab.id == selectedTabID
                    TabDetailView(
                        tab: tab,
                        favorites: favorites,
                        dragState: dragState,
                        isActive: active,
                        onOpenSearchInTab: { sourcePane in
                            promoteSearchToTab(from: sourcePane)
                        },
                        onOpenInNewTab: { item in
                            openInNewTab(item)
                        }
                    )
                    .opacity(active ? 1 : 0)
                    .allowsHitTesting(active)
                    .accessibilityHidden(!active)
                    .zIndex(active ? 1 : 0)
                }
            }
            .environment(\.hasFloatingTabBar, tabs.count > 1)
            // When 2+ tabs are open, reserve the tab bar via safe-area inset so
            // table headers rest cleanly below the glass pill while scrolled rows
            // still pass underneath. With 1 tab only the trailing `+` floats, so
            // the listing starts right below the toolbar with zero wasted gap.
            .safeAreaInset(edge: .top, spacing: 0) {
                if tabs.count > 1 {
                    detailTabChrome
                }
            }
            .overlay(alignment: .top) {
                if tabs.count == 1 {
                    detailTabChrome
                }
            }
            .overlay(alignment: .bottomTrailing) {
                TransferProgressOverlay()
            }
            .inspector(isPresented: $isInspectorVisible) {
                if let tab = selectedTab {
                    InspectorSidebarView(pane: tab.focusedPane)
                        .inspectorColumnWidth(min: 240, ideal: 280, max: 420)
                }
            }
        }
        // Automatic style picks up Liquid Glass sidebar on Tahoe.
        .navigationSplitViewStyle(.automatic)
        // Focusing the PTY can collapse the sidebar; keep it while the terminal is open.
        .onChange(of: columnVisibility) { _, newValue in
            if isTerminalVisible, newValue == .detailOnly {
                columnVisibility = .all
            }
        }
    }

    /// Floating glass island of pills (+ trailing). Pills hide when only one tab remains;
    /// a small floating **+** stays so new tabs are still discoverable without ⌘T.
    @ViewBuilder
    private var detailTabChrome: some View {
        if tabs.count > 1 {
            HStack(spacing: 2) {
                ForEach(tabs) { tab in
                    TabBarItem(
                        tab: tab,
                        isSelected: tab.id == selectedTabID,
                        isLifted: draggingTabID == tab.id,
                        isFolderDropTargeted: isTabBarFolderTargeted && draggingTabID == nil,
                        onSelect: { selectedTabID = tab.id },
                        onClose: { closeTab(id: tab.id) },
                        onDuplicate: { duplicateTab(id: tab.id) },
                        onDragProvider: {
                            draggingTabID = tab.id
                            return TabDragPayload.provider(for: tab.id)
                        },
                        dropDelegate: TabBarItemDropDelegate(
                            tabID: tab.id,
                            draggingTabID: Binding(
                                get: { draggingTabID },
                                set: { draggingTabID = $0 }
                            ),
                            isFolderTargeted: Binding(
                                get: { isTabBarFolderTargeted },
                                set: { isTabBarFolderTargeted = $0 }
                            ),
                            onReorder: { movingID in
                                reorderTab(moving: movingID, before: tab.id)
                            },
                            onOpenFolders: { items in
                                openFoldersInNewTabs(items)
                            }
                        )
                    )
                    .frame(maxWidth: .infinity)
                }

                newTabButton
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            // Capsule → true horizontal pill (Finder tab strip), not a rounded rect.
            .glassEffect(.regular, in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
            // Whole island accepts folder drops (and tab→end reorder via trailing zone).
            .onDrop(
                of: [TabDragPayload.utType, .text, .fileURL, FileDragPayload.arborItemUTType],
                delegate: TabBarStripDropDelegate(
                    draggingTabID: Binding(
                        get: { draggingTabID },
                        set: { draggingTabID = $0 }
                    ),
                    isFolderTargeted: Binding(
                        get: { isTabBarFolderTargeted },
                        set: { isTabBarFolderTargeted = $0 }
                    ),
                    onReorderToEnd: { movingID in
                        reorderTab(moving: movingID, before: nil)
                    },
                    onOpenFolders: { items in
                        openFoldersInNewTabs(items)
                    }
                )
            )
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        isTabBarFolderTargeted && draggingTabID == nil
                            ? Color.accentColor.opacity(0.7)
                            : Color.clear,
                        lineWidth: 1.5
                    )
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 2)
            .animation(.snappy(duration: 0.15), value: isTabBarFolderTargeted)
        } else {
            HStack {
                Spacer(minLength: 0)
                newTabButton
                    .glassEffect(.regular, in: Circle())
                    .contentShape(Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(
                                isTabBarFolderTargeted
                                    ? Color.accentColor.opacity(0.7)
                                    : Color.clear,
                                lineWidth: 1.5
                            )
                    }
                    .onDrop(
                        of: [.fileURL, FileDragPayload.arborItemUTType],
                        delegate: TabBarStripDropDelegate(
                            draggingTabID: Binding(
                                get: { draggingTabID },
                                set: { draggingTabID = $0 }
                            ),
                            isFolderTargeted: Binding(
                                get: { isTabBarFolderTargeted },
                                set: { isTabBarFolderTargeted = $0 }
                            ),
                            onReorderToEnd: { _ in },
                            onOpenFolders: { items in
                                openFoldersInNewTabs(items)
                            }
                        )
                    )
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
        }
    }

    private var newTabButton: some View {
        Button(action: openNewTab) {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .help("New Tab")
    }

    private var tabShortcuts: some View {
        Group {
            Button("") { openNewTab() }
                .keyboardShortcut("t", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)

            Button("") { closeSelectedTab() }
                .keyboardShortcut("w", modifiers: .command)
                .opacity(0)
                .allowsHitTesting(false)

            Button("") { openSearchTab() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .opacity(0)
                .allowsHitTesting(false)
        }
    }

    /// Shows the next queued SSH askpass prompt, one sheet at a time.
    private func presentNextSSHPrompt() {
        sshPrompt = SSHAskpassService.shared.currentPrompts.first
    }

    private func openNewTab() {
        let root = selectedTab?.navigation.current
            ?? LocalFileLocation.item(for: FileManager.default.homeDirectoryForCurrentUser)
        openInNewTab(root)
    }

    /// Opens `folder` in a brand-new tab and selects it.
    private func openInNewTab(_ folder: ItemRef) {
        let tab = BrowserTab(root: folder)
        tabs.append(tab)
        selectedTabID = tab.id
    }

    /// Opens each browsable folder as its own tab (used by tab-bar drops).
    private func openFoldersInNewTabs(_ folders: [ItemRef]) {
        guard !folders.isEmpty else { return }
        var lastID: BrowserTab.ID?
        for folder in folders {
            let tab = BrowserTab(root: folder)
            tabs.append(tab)
            lastID = tab.id
        }
        if let lastID {
            selectedTabID = lastID
        }
    }

    /// Clones pane roots / focus of `id` into a new tab inserted just after it.
    private func duplicateTab(id: BrowserTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let source = tabs[index]
        let roots = source.panes.map(\.navigation.current)
        let focusedIndex = source.panes.firstIndex(where: { $0.id == source.focusedPaneID }) ?? 0
        let tab = BrowserTab(paneRoots: roots, focusedPaneIndex: focusedIndex)
        tab.isDedicatedSearchTab = source.isDedicatedSearchTab
        tabs.insert(tab, at: index + 1)
        selectedTabID = tab.id
    }

    private func reorderTab(moving movingID: BrowserTab.ID, before beforeID: BrowserTab.ID?) {
        let ids = tabs.map(\.id)
        let next = TabOrderHelpers.reordered(ids, moving: movingID, before: beforeID)
        guard next != ids else { return }
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        withAnimation(.snappy(duration: 0.2)) {
            tabs = next.compactMap { byID[$0] }
        }
    }

    /// ⌘⇧F: Focus an existing empty dedicated Search Tab, or open a new Global Search Tab
    /// so long searches can run in the background while browsing other tabs.
    private func openSearchTab() {
        if let reusable = tabs.first(where: { $0.isDedicatedSearchTab && !$0.focusedPane.search.isActive }) {
            selectedTabID = reusable.id
            reusable.focusedPane.search.requestFocus()
            return
        }
        let root = selectedTab?.navigation.current
            ?? LocalFileLocation.item(for: FileManager.default.homeDirectoryForCurrentUser)
        let tab = BrowserTab(root: root)
        tab.isDedicatedSearchTab = true
        tab.focusedPane.search.scope = .global
        tab.focusedPane.search.requestFocus()
        tabs.append(tab)
        selectedTabID = tab.id
    }

    /// Promotes an inline pane search into its own dedicated tab and restores the source pane to browsing.
    private func promoteSearchToTab(from sourcePane: BrowserPane) {
        let wasSearching = sourcePane.search.isSearching
        let tab = BrowserTab(root: sourcePane.navigation.current)
        tab.isDedicatedSearchTab = true
        tab.focusedPane.search.adopt(from: sourcePane.search)
        tab.focusedPane.search.needsResumeAfterAdopt = wasSearching
        sourcePane.search.clear()
        sourcePane.search.isPresented = false
        tabs.append(tab)
        selectedTabID = tab.id
    }

    private func closeSelectedTab() {
        closeTab(id: selectedTabID)
    }

    /// Sidebar drops: move/copy files into a favorite folder and record it in
    /// the focused pane's undo stack so ⌘Z reverses it there.
    private func transferIntoFavorite(
        _ items: [ItemRef],
        destination: ItemRef,
        operation: FileTransferOperation,
        tab: BrowserTab
    ) async -> String? {
        let pane = tab.panes.first { $0.id == tab.focusedPaneID } ?? tab.panes[0]
        let outcome = await FileTransferService.trackedTransfer(
            items,
            into: destination,
            operation: operation
        )
        if !outcome.transferred.isEmpty {
            switch operation {
            case .move:
                pane.undoStack.register(.move(outcome.transferred))
            case .copy:
                pane.undoStack.register(.copy(outcome.transferred))
            }
        }
        BrowserListingDidChange.post(
            folders: FileTransferService.affectedFolders(
                for: outcome,
                destination: destination,
                operation: operation
            )
        )
        return FileTransferService.failureMessage(for: outcome, operation: operation)
    }

    private func closeTab(id: BrowserTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }

        tabs[index].cancelActiveSearches()

        if tabs.count == 1 {
            NSApp.keyWindow?.close()
            return
        }

        tabs.remove(at: index)
        if selectedTabID == id {
            let nextIndex = min(index, tabs.count - 1)
            selectedTabID = tabs[nextIndex].id
        }
    }

    private func publishSession() {
        let selectedIndex = tabs.firstIndex(where: { $0.id == selectedTabID }) ?? 0
        let tabSnaps = tabs.map { tab in
            BrowserTabSnapshot(
                paneItems: tab.panes.map(\.navigation.current),
                focusedPaneIndex: tab.panes.firstIndex(where: { $0.id == tab.focusedPaneID }) ?? 0
            )
        }
        BrowserSessionStore.shared.updateWindow(
            id: sessionWindowID,
            snapshot: BrowserWindowSnapshot(
                frame: nil,
                selectedTabIndex: selectedIndex,
                tabs: tabSnaps
            )
        )
    }
}

/// Applies a restored `NSWindow` frame once and reports move/resize for session save.
private struct SessionWindowFrameTracker: NSViewRepresentable {
    let windowID: UUID
    let initialFrame: CGRect?

    func makeCoordinator() -> Coordinator {
        Coordinator(windowID: windowID)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view, initialFrame: initialFrame)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Coordinator {
        let windowID: UUID
        private var observers: [NSObjectProtocol] = []
        private var didApplyInitial = false
        private weak var observedWindow: NSWindow?

        init(windowID: UUID) {
            self.windowID = windowID
        }

        deinit {
            let center = NotificationCenter.default
            observers.forEach { center.removeObserver($0) }
        }

        func attach(to view: NSView, initialFrame: CGRect?) {
            DispatchQueue.main.async { [weak self] in
                self?.install(on: view, initialFrame: initialFrame, attemptsLeft: 20)
            }
        }

        private func install(on view: NSView, initialFrame: CGRect?, attemptsLeft: Int) {
            guard let window = view.window else {
                guard attemptsLeft > 0 else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.install(on: view, initialFrame: initialFrame, attemptsLeft: attemptsLeft - 1)
                }
                return
            }

            if observedWindow !== window {
                let center = NotificationCenter.default
                observers.forEach { center.removeObserver($0) }
                observers.removeAll()
                observedWindow = window
                ArborBrowserWindow.prepare(window)

                for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                    let token = center.addObserver(forName: name, object: window, queue: .main) {
                        [weak self] notification in
                        guard let self,
                              let win = notification.object as? NSWindow
                        else { return }
                        // The queue is `.main`, but the closure is Sendable;
                        // hop instead of calling the MainActor store directly.
                        Task { @MainActor in
                            BrowserSessionStore.shared.updateFrame(id: self.windowID, frame: win.frame)
                        }
                    }
                    observers.append(token)
                }
            }

            if !didApplyInitial, let initialFrame, BrowserWindowFrame(initialFrame).isReasonable {
                window.setFrame(initialFrame, display: true)
                didApplyInitial = true
            }

            BrowserSessionStore.shared.updateFrame(id: windowID, frame: window.frame)
        }
    }
}

/// Detail column for one tab: single browser or horizontal dual-pane split.
///
/// Window toolbar/title attach here (outside `HSplitView`) so Liquid Glass samples
/// the full detail width. Putting `.toolbar` on a single pane child made the other
/// half go opaque and drew a hard horizontal title separator (cases 3–4).
private struct TabDetailView: View {
    @Bindable var tab: BrowserTab
    @Bindable var favorites: SidebarFavoritesStore
    var dragState: FileDragState
    var isActive: Bool
    var onOpenSearchInTab: ((BrowserPane) -> Void)? = nil
    var onOpenInNewTab: ((ItemRef) -> Void)? = nil

    var body: some View {
        Group {
            if tab.isSplit {
                HSplitView {
                    ForEach(tab.panes) { pane in
                        PaneBrowserHost(
                            tab: tab,
                            pane: pane,
                            favorites: favorites,
                            dragState: dragState,
                            isActive: isActive && tab.focusedPaneID == pane.id,
                            isVisible: isActive,
                            onOpenSearchInTab: onOpenSearchInTab,
                            onOpenInNewTab: onOpenInNewTab
                        )
                    }
                }
            } else if let pane = tab.panes.first {
                PaneBrowserHost(
                    tab: tab,
                    pane: pane,
                    favorites: favorites,
                    dragState: dragState,
                    isActive: isActive,
                    isVisible: isActive,
                    onOpenSearchInTab: onOpenSearchInTab,
                    onOpenInNewTab: onOpenInNewTab
                )
            }
        }
        .modifier(FocusedPaneWindowChromeModifier(isEnabled: isActive, tab: tab))
    }
}

private struct PaneBrowserHost: View {
    @Bindable var tab: BrowserTab
    @Bindable var pane: BrowserPane
    @Bindable var favorites: SidebarFavoritesStore
    var dragState: FileDragState
    var isActive: Bool
    /// Selected tab (true for both split panes when the tab is showing).
    var isVisible: Bool
    var onOpenSearchInTab: ((BrowserPane) -> Void)? = nil
    var onOpenInNewTab: ((ItemRef) -> Void)? = nil

    var body: some View {
        FileBrowserView(
            pane: pane,
            favorites: favorites,
            dragState: dragState,
            isActive: isActive,
            isVisible: isVisible,
            isDedicatedSearchTab: tab.isDedicatedSearchTab,
            onOpenInSplit: { url in
                tab.openInSplit(folder: url)
            },
            onOpenInNewTab: onOpenInNewTab,
            onOpenSearchInTab: onOpenSearchInTab
        )
        .simultaneousGesture(
            TapGesture().onEnded {
                tab.focusPane(pane.id)
            }
        )
    }
}

/// Stable, full-width window chrome driven by the focused pane.
private struct FocusedPaneWindowChromeModifier: ViewModifier {
    var isEnabled: Bool
    @Bindable var tab: BrowserTab
    @Environment(WindowBrowserSortStore.self) private var windowSort
    @AppStorage(InspectorPreferences.isVisibleKey) private var isInspectorVisible = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            chromeBody(content: content)
        } else {
            content
        }
    }

    @ViewBuilder
    private func chromeBody(content: Content) -> some View {
        @Bindable var pane = tab.focusedPane
        let navigation = pane.navigation

        content
            // Keep a plain window title for Mission Control / the Window menu, but hide
            // the system toolbar title string (it can't italicize/emphasize one side).
            .navigationTitle(tab.title)
            .toolbar(removing: .title)
            // Do not set `.toolbarBackground(...)` — custom materials flatten Liquid Glass.
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    HStack(spacing: 2) {
                        Button {
                            pane.sendChrome(.back)
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .disabled(!navigation.canGoBack)
                        .help("Back")

                        Button {
                            pane.sendChrome(.forward)
                        } label: {
                            Image(systemName: "chevron.forward")
                        }
                        .disabled(!navigation.canGoForward)
                        .help("Forward")
                    }
                }

                ToolbarSpacer(.fixed)

                ToolbarItemGroup(placement: .navigation) {
                    HStack(spacing: 2) {
                        Button {
                            pane.sendChrome(.undo)
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .disabled(!pane.undoStack.canUndo)
                        .help(pane.undoStack.undoActionName)

                        Button {
                            pane.sendChrome(.redo)
                        } label: {
                            Image(systemName: "arrow.uturn.forward")
                        }
                        .disabled(!pane.undoStack.canRedo)
                        .help(pane.undoStack.redoActionName)
                    }
                }

                // Sit next to chrome buttons (not `.principal` — that floated a center pill).
                ToolbarItem(placement: .navigation) {
                    SplitFolderTitleLabel(tab: tab, style: .toolbar)
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarSpacer(.flexible)

                ToolbarItemGroup(placement: .primaryAction) {
                    Picker("View", selection: $pane.displaySettings.viewMode) {
                        ForEach(BrowserViewMode.allCases) { mode in
                            Image(systemName: mode.systemImage)
                                .tag(mode)
                                .help(mode.title)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 72)
                    .help("List or icon view")

                    Menu {
                        BrowserSortMenuContent(store: windowSort)
                    } label: {
                        Label("Sort By", systemImage: "arrow.up.arrow.down")
                    }
                    .help("Sort By")

                    Button {
                        pane.sendChrome(.toggleSearch)
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .help("Search")

                    Button {
                        isInspectorVisible.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .help(isInspectorVisible ? "Hide Inspector (⌘⇧P)" : "Show Inspector (⌘⇧P)")
                }
            }
    }
}

/// Folder title for toolbar / tabs — split shows `left | right` with focus emphasis.
private struct SplitFolderTitleLabel: View {
    @Bindable var tab: BrowserTab
    var style: Style = .toolbar
    /// When false (unselected tab), avoid competing emphasis and don't steal clicks for pane focus.
    var allowsPaneFocusClicks: Bool = true

    enum Style {
        case toolbar
        case tab

        var font: Font {
            switch self {
            case .toolbar: return .headline
            case .tab: return .subheadline
            }
        }
    }

    var body: some View {
        if tab.isSplit, tab.panes.count >= 2 {
            HStack(spacing: style == .tab ? 4 : 6) {
                paneName(tab.panes[0])
                Text("|")
                    .font(style.font.weight(.regular))
                    .foregroundStyle(.tertiary)
                paneName(tab.panes[1])
            }
            .lineLimit(1)
            .help(tab.title)
        } else {
            Text(tab.focusedPane.folderDisplayName)
                .font(style.font.weight(style == .toolbar ? .semibold : .regular))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .help(tab.focusedPane.navigation.current.path)
        }
    }

    @ViewBuilder
    private func paneName(_ pane: BrowserPane) -> some View {
        let focused = pane.id == tab.focusedPaneID
        // Focused: semibold primary. Unfocused: italic + secondary (readable focus cue).
        let label = Text(pane.folderDisplayName)
            .font(focused ? style.font.weight(.semibold) : style.font.weight(.regular).italic())
            .foregroundStyle(focused ? Color.primary : Color.secondary)
            .lineLimit(1)

        if allowsPaneFocusClicks, tab.isSplit {
            Button {
                tab.focusPane(pane.id)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .help(focused ? pane.navigation.current.path : "Focus \(pane.folderDisplayName)")
        } else {
            label
                .help(pane.navigation.current.path)
        }
    }
}

/// One tab inside the floating island — selected state is a Finder-like inner pill.
///
/// Uses `Button` + `.onDrag` (same pattern as sidebar favorites). A bare
/// `.onTapGesture` above `.onDrag` steals the mouse-down and prevents reorder.
private struct TabBarItem: View {
    @Bindable var tab: BrowserTab
    var isSelected: Bool
    var isLifted: Bool
    var isFolderDropTargeted: Bool
    var onSelect: () -> Void
    var onClose: () -> Void
    var onDuplicate: () -> Void
    var onDragProvider: () -> NSItemProvider
    var dropDelegate: TabBarItemDropDelegate

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onSelect) {
                tabTitle
                    .opacity(isSelected ? 1 : 0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .opacity(isHovering || isSelected ? 0.9 : 0)
            .help("Close Tab")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            Capsule(style: .continuous)
                .fill(
                    isFolderDropTargeted
                        ? Color.accentColor.opacity(0.16)
                        : (isSelected ? Color.primary.opacity(0.14) : (isHovering ? Color.primary.opacity(0.07) : .clear))
                )
        }
        .contentShape(Capsule(style: .continuous))
        .opacity(isLifted ? 0.55 : 1)
        .onHover { isHovering = $0 }
        .help(tab.title)
        .contextMenu {
            Button("Duplicate Tab", action: onDuplicate)
            Divider()
            Button("Close Tab", role: .destructive, action: onClose)
        }
        // Drag is on the chrome (not under an onTapGesture) so reorder can start.
        .onDrag {
            onDragProvider()
        } preview: {
            Text(tab.title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule(style: .continuous))
        }
        .onDrop(
            of: [TabDragPayload.utType, .text, .fileURL, FileDragPayload.arborItemUTType],
            delegate: dropDelegate
        )
        .animation(.snappy(duration: 0.15), value: isSelected)
        .animation(.snappy(duration: 0.12), value: isHovering)
        .animation(.snappy(duration: 0.15), value: isLifted)
        .animation(.snappy(duration: 0.15), value: tab.focusedPaneID)
    }

    @ViewBuilder
    private var tabTitle: some View {
        if let search = tab.activeSearch, search.isActive || search.isSearching {
            HStack(spacing: 5) {
                if search.isSearching {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: search.mode == .content ? "doc.text.magnifyingglass" : "magnifyingglass")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(search.isActive ? search.trimmedQuery : "Search")
                    .font(.subheadline.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let badge = search.badgeLabel {
                    Text(badge)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary.opacity(0.8), in: Capsule())
                }
            }
        } else if tab.isDedicatedSearchTab, tab.focusedPane.search.isPresented {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Search")
                    .font(.subheadline.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        } else {
            // Never allow pane-focus clicks inside the tab pill — they steal the drag.
            SplitFolderTitleLabel(
                tab: tab,
                style: .tab,
                allowsPaneFocusClicks: false
            )
        }
    }
}

// MARK: - Tab bar drop delegates

private enum TabBarDropInfo {
    static func carriesTabID(_ info: DropInfo, draggingTabID: BrowserTab.ID?) -> Bool {
        draggingTabID != nil
            || info.hasItemsConforming(to: [TabDragPayload.utType])
    }

    static func carriesFilePayload(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL, FileDragPayload.arborItemUTType])
    }

    static func decision(info: DropInfo, draggingTabID: BrowserTab.ID?) -> TabBarDropDecision {
        TabBarDropRouting.decision(
            carriesTabID: carriesTabID(info, draggingTabID: draggingTabID),
            carriesFilePayload: carriesFilePayload(info)
        )
    }
}

/// Drop onto a tab pill: reorder another tab before this one, or open folders as new tabs.
private struct TabBarItemDropDelegate: DropDelegate {
    let tabID: BrowserTab.ID
    var draggingTabID: Binding<BrowserTab.ID?>
    var isFolderTargeted: Binding<Bool>
    let onReorder: (BrowserTab.ID) -> Void
    let onOpenFolders: ([ItemRef]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue) != .ignore
    }

    func dropEntered(info: DropInfo) {
        isFolderTargeted.wrappedValue =
            TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue) == .openFoldersInNewTabs
    }

    func dropExited(info: DropInfo) {
        isFolderTargeted.wrappedValue = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let decision = TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue)
        isFolderTargeted.wrappedValue = decision == .openFoldersInNewTabs
        switch decision {
        case .reorderTabs:
            return DropProposal(operation: .move)
        case .openFoldersInNewTabs:
            return DropProposal(operation: .copy)
        case .ignore:
            return DropProposal(operation: .forbidden)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        isFolderTargeted.wrappedValue = false
        let decision = TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue)
        switch decision {
        case .openFoldersInNewTabs:
            draggingTabID.wrappedValue = nil
            TabBarFolderDropLoader.loadFolders(from: info) { folders in
                onOpenFolders(folders)
            }
            return true
        case .reorderTabs:
            if let moving = draggingTabID.wrappedValue {
                draggingTabID.wrappedValue = nil
                if moving != tabID {
                    onReorder(moving)
                }
                return true
            }
            TabBarFolderDropLoader.loadTabID(from: info) { moving in
                draggingTabID.wrappedValue = nil
                guard let moving, moving != tabID else { return }
                onReorder(moving)
            }
            return true
        case .ignore:
            draggingTabID.wrappedValue = nil
            return false
        }
    }
}

/// Drop on the strip / trailing `+` / single-tab chrome: append a dragged tab, or open folders.
private struct TabBarStripDropDelegate: DropDelegate {
    var draggingTabID: Binding<BrowserTab.ID?>
    var isFolderTargeted: Binding<Bool>
    let onReorderToEnd: (BrowserTab.ID) -> Void
    let onOpenFolders: ([ItemRef]) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue) != .ignore
    }

    func dropEntered(info: DropInfo) {
        isFolderTargeted.wrappedValue =
            TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue) == .openFoldersInNewTabs
    }

    func dropExited(info: DropInfo) {
        isFolderTargeted.wrappedValue = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let decision = TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue)
        isFolderTargeted.wrappedValue = decision == .openFoldersInNewTabs
        switch decision {
        case .reorderTabs:
            return DropProposal(operation: .move)
        case .openFoldersInNewTabs:
            return DropProposal(operation: .copy)
        case .ignore:
            return DropProposal(operation: .forbidden)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        isFolderTargeted.wrappedValue = false
        let decision = TabBarDropInfo.decision(info: info, draggingTabID: draggingTabID.wrappedValue)
        switch decision {
        case .openFoldersInNewTabs:
            draggingTabID.wrappedValue = nil
            TabBarFolderDropLoader.loadFolders(from: info) { folders in
                onOpenFolders(folders)
            }
            return true
        case .reorderTabs:
            if let moving = draggingTabID.wrappedValue {
                draggingTabID.wrappedValue = nil
                onReorderToEnd(moving)
                return true
            }
            TabBarFolderDropLoader.loadTabID(from: info) { moving in
                draggingTabID.wrappedValue = nil
                guard let moving else { return }
                onReorderToEnd(moving)
            }
            return true
        case .ignore:
            draggingTabID.wrappedValue = nil
            return false
        }
    }
}

/// Loads dropped local directories + Arbor item refs for “open as new tabs”,
/// and tab UUIDs for reorder.
private enum TabBarFolderDropLoader {
    static func loadTabID(from info: DropInfo, completion: @escaping (UUID?) -> Void) {
        let tabProviders = info.itemProviders(for: [TabDragPayload.utType])
        if let provider = tabProviders.first {
            provider.loadDataRepresentation(forTypeIdentifier: TabDragPayload.typeIdentifier) { data, _ in
                let id = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap(UUID.init(uuidString:))
                DispatchQueue.main.async { completion(id) }
            }
            return
        }

        let textProviders = info.itemProviders(for: [.text])
        guard let provider = textProviders.first else {
            completion(nil)
            return
        }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            let id = (object as? String).flatMap(UUID.init(uuidString:))
                ?? (object as? NSString).map(String.init).flatMap(UUID.init(uuidString:))
            DispatchQueue.main.async { completion(id) }
        }
    }

    static func loadFolders(from info: DropInfo, completion: @escaping ([ItemRef]) -> Void) {
        let arborProviders = info.itemProviders(for: [FileDragPayload.arborItemUTType])
        let fileProviders = info.itemProviders(for: [.fileURL])
        guard !arborProviders.isEmpty || !fileProviders.isEmpty else {
            completion([])
            return
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var loaded: [ItemRef] = []

        for provider in arborProviders {
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier: ArborDragItemRecord.typeIdentifier) { data, _ in
                defer { group.leave() }
                guard let data, let record = ArborDragItemRecord.decode(data) else { return }
                let ref = ItemRef(volumeID: VolumeID(rawValue: record.volumeID), path: record.path)
                lock.lock()
                loaded.append(ref)
                lock.unlock()
            }
        }

        for provider in fileProviders {
            group.enter()
            provider.loadObject(ofClass: NSURL.self) { object, _ in
                defer { group.leave() }
                guard let url = object as? URL else { return }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      isDirectory.boolValue
                else { return }
                lock.lock()
                loaded.append(LocalFileLocation.item(for: url))
                lock.unlock()
            }
        }

        group.notify(queue: .main) {
            completion(loaded)
        }
    }
}

#Preview {
    ContentView(rootDirectory: FileManager.default.homeDirectoryForCurrentUser)
}

private struct HasFloatingTabBarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var hasFloatingTabBar: Bool {
        get { self[HasFloatingTabBarKey.self] }
        set { self[HasFloatingTabBarKey.self] = newValue }
    }
}
