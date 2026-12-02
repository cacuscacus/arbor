import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Finder-like icon browser backed by AppKit `NSCollectionView` (true virtualization).
struct IconCollectionView<MenuContent: View, EmptyMenu: View>: NSViewRepresentable {
    let entries: [FileEntry]
    @Binding var selection: Set<ItemRef>
    @Binding var renamingItem: ItemRef?
    @Binding var renameDraft: String
    var iconMetrics: IconViewMetrics
    var currentFolder: ItemRef?
    var dragState: FileDragState
    var gitSnapshot: GitRepoSnapshot? = nil
    var isTypeAheadActive: Bool = false
    var scrollToItemRequest: (token: UUID, item: ItemRef)? = nil
    var onOpen: (FileEntry) -> Void
    var onTransfer: ([ItemRef], ItemRef, FileTransferOperation) -> Void
    var onRequestRename: (FileEntry) -> Void
    var onCommitRename: () -> Void
    var onCancelRename: () -> Void
    var onDeleteSelection: (() -> Void)? = nil
    var onQuickLook: (() -> Void)? = nil
    var onTypeAhead: ((String) -> Int?)? = nil
    @ViewBuilder var contextMenu: (FileEntry) -> MenuContent
    @ViewBuilder var emptySpaceMenu: () -> EmptyMenu
    @Environment(\.hasFloatingTabBar) private var hasFloatingTabBar

    func makeCoordinator() -> IconCollectionCoordinator {
        IconCollectionCoordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        coordinator.install(from: self)

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        // Vertical scroller required for Tahoe scroll-edge/underlap on AppKit scroll views.
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        // Keep the scroll view's resting origin at 0 and express the top chrome
        // clearance in the flow layout's sectionInset (avoids late AppKit
        // safe-area inset shifts on mount).
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()

        let collection = IconCollectionNSView()
        collection.eventHandler = coordinator
        collection.extraTopChrome = hasFloatingTabBar ? 42 : 0
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.allowsEmptySelection = true
        collection.backgroundColors = [.clear]
        // Class registration must use the ObjC-visible item type.
        collection.register(IconCollectionItem.self, forItemWithIdentifier: IconCollectionItem.identifier)
        assert(
            NSClassFromString("ArborIconItem") != nil,
            "IconCollectionItem must be visible to ObjC as ArborIconItem"
        )

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        // Start with the standard toolbar chrome gap (52pt + 16pt padding + optional
        // tab bar) so the very first layout/reloadData already places row 0 below
        // the chrome. Starting at 16pt caused fast-loading folders to keep cached
        // frames at y=16 even after `applyTopSpacer()` updated `sectionInset`.
        layout.sectionInset = NSEdgeInsets(
            top: 68 + collection.extraTopChrome,
            left: 16,
            bottom: 16,
            right: 16
        )
        collection.collectionViewLayout = layout
        collection.dataSource = coordinator
        collection.delegate = coordinator

        scroll.documentView = collection
        coordinator.collectionView = collection
        coordinator.applyMetrics()
        coordinator.syncGitSnapshot(gitSnapshot)
        coordinator.reload(entries: entries, preserveSelection: false)
        FileIcon.prefetch(items: entries.map(\.id), size: iconMetrics.iconPoints)
        collection.registerForDraggedTypes([.fileURL, FileDragPayload.arborItemPasteboardType])
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.install(from: self)
        if let collection = scrollView.documentView as? IconCollectionNSView {
            // Defend against SwiftUI recreating the document view without our register call.
            collection.register(IconCollectionItem.self, forItemWithIdentifier: IconCollectionItem.identifier)
            collection.eventHandler = coordinator
            collection.extraTopChrome = hasFloatingTabBar ? 42 : 0
            coordinator.collectionView = collection
        }
        coordinator.applyMetrics()
        coordinator.syncEntries(entries)
        coordinator.syncGitSnapshot(gitSnapshot)
        coordinator.syncSelection(selection)
        coordinator.syncRename(renamingItem: renamingItem, draft: renameDraft)
        if let request = scrollToItemRequest {
            coordinator.scrollToItemIfNeeded(token: request.token, item: request.item)
        }
    }
}

// MARK: - Coordinator

@MainActor
final class IconCollectionCoordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate, IconCollectionEventHandling, IconItemActionHandling {
    weak var collectionView: IconCollectionNSView?

    private var entries: [FileEntry] = []
    private var indexByItem: [ItemRef: Int] = [:]
    private var isApplyingSelection = false
    private var lastMetrics: IconViewMetrics?
    private var lastFolder: ItemRef?
    private var pendingScrollToTop = false
    private var lastHandledScrollToken: UUID?
    private var isTypeAheadActive = false

    private var getSelection: (() -> Set<ItemRef>) = { [] }
    private var setSelection: ((Set<ItemRef>) -> Void) = { _ in }
    private var getRenameDraft: (() -> String) = { "" }
    private var setRenameDraft: ((String) -> Void) = { _ in }
    private var iconMetrics = IconViewMetrics(iconPoints: IconViewMetrics.default)
    private var dragState: FileDragState?
    private var gitSnapshot: GitRepoSnapshot?
    private var onOpen: ((FileEntry) -> Void)?
    private var onRequestRename: ((FileEntry) -> Void)?
    private var onCommitRename: (() -> Void)?
    private var onCancelRename: (() -> Void)?
    private var onTransfer: (([ItemRef], ItemRef, FileTransferOperation) -> Void)?
    private var onDeleteSelection: (() -> Void)?
    private var onQuickLook: (() -> Void)?
    private var onTypeAhead: ((String) -> Int?)?
    private var currentFolder: ItemRef?
    private var makeItemMenu: ((FileEntry) -> AnyView)?
    private var makeEmptyMenu: (() -> AnyView)?
    private var renamingItem: ItemRef?

    private var selection: Set<ItemRef> { getSelection() }

    func install<MenuContent: View, EmptyMenu: View>(from parent: IconCollectionView<MenuContent, EmptyMenu>) {
        getSelection = { parent.selection }
        setSelection = { parent.selection = $0 }
        getRenameDraft = { parent.renameDraft }
        setRenameDraft = { parent.renameDraft = $0 }
        iconMetrics = parent.iconMetrics
        dragState = parent.dragState
        isTypeAheadActive = parent.isTypeAheadActive
        onOpen = parent.onOpen
        onRequestRename = parent.onRequestRename
        onCommitRename = parent.onCommitRename
        onCancelRename = parent.onCancelRename
        onTransfer = parent.onTransfer
        onDeleteSelection = parent.onDeleteSelection
        onQuickLook = parent.onQuickLook
        onTypeAhead = parent.onTypeAhead
        if currentFolder != parent.currentFolder {
            if lastFolder != nil {
                pendingScrollToTop = true
            }
            lastFolder = parent.currentFolder
        }
        currentFolder = parent.currentFolder
        renamingItem = parent.renamingItem
        makeItemMenu = { AnyView(parent.contextMenu($0)) }
        makeEmptyMenu = { AnyView(parent.emptySpaceMenu()) }
    }

    func applyMetrics() {
        guard let collectionView,
              let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout
        else { return }
        guard lastMetrics != iconMetrics else { return }
        lastMetrics = iconMetrics
        layout.itemSize = NSSize(width: iconMetrics.cellWidth, height: iconMetrics.cellHeight)
        layout.minimumInteritemSpacing = iconMetrics.gridSpacing
        layout.minimumLineSpacing = iconMetrics.gridSpacing
        layout.invalidateLayout()
    }

    func syncEntries(_ next: [FileEntry]) {
        let oldIDs = entries.map(\.id)
        let newIDs = next.map(\.id)
        guard oldIDs != newIDs else {
            if entries != next {
                entries = next
                rebuildIndex()
                refreshVisibleItems()
            }
            return
        }
        reload(entries: next, preserveSelection: true)
        FileIcon.prefetch(items: newIDs, size: iconMetrics.iconPoints)
    }

    func reload(entries next: [FileEntry], preserveSelection: Bool) {
        let previous = preserveSelection ? selection : []
        entries = next
        rebuildIndex()
        collectionView?.reloadData()
        if preserveSelection {
            let valid = previous.intersection(Set(next.map(\.id)))
            if valid != selection {
                setSelection(valid)
            }
            applySelectionIndexPaths(valid)
        }
        if pendingScrollToTop {
            pendingScrollToTop = false
            scrollToTop()
        }
    }

    private func scrollToTop() {
        guard let scroll = collectionView?.enclosingScrollView else { return }
        let topY = scroll.automaticallyAdjustsContentInsets ? -scroll.contentInsets.top : 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: topY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func syncSelection(_ selection: Set<ItemRef>) {
        applySelectionIndexPaths(selection)
    }

    func syncGitSnapshot(_ next: GitRepoSnapshot?) {
        guard gitSnapshot != next else { return }
        gitSnapshot = next
        guard let collectionView else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let item = collectionView.item(at: indexPath) as? IconCollectionItem,
                  entries.indices.contains(indexPath.item)
            else { continue }
            let entry = entries[indexPath.item]
            let status = next?.status(forPath: entry.fullPath, isDirectory: entry.isDirectory)
            item.applyGitStatus(status, entry: entry)
        }
    }

    func syncRename(renamingItem: ItemRef?, draft: String) {
        self.renamingItem = renamingItem
        guard let collectionView else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let item = collectionView.item(at: indexPath) as? IconCollectionItem else { continue }
            let entryID = entries.indices.contains(indexPath.item) ? entries[indexPath.item].id : nil
            item.setRenaming(entryID != nil && entryID == renamingItem, draft: draft)
        }
    }

    private func rebuildIndex() {
        var map: [ItemRef: Int] = [:]
        map.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            map[entry.id] = index
        }
        indexByItem = map
    }

    private func refreshVisibleItems() {
        guard let collectionView else { return }
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let item = collectionView.item(at: indexPath) as? IconCollectionItem,
                  entries.indices.contains(indexPath.item)
            else { continue }
            let entry = entries[indexPath.item]
            item.configure(
                entry: entry,
                metrics: iconMetrics,
                selected: selection.contains(entry.id),
                renaming: renamingItem == entry.id,
                renameDraft: getRenameDraft(),
                gitStatus: gitSnapshot?.status(forPath: entry.fullPath, isDirectory: entry.isDirectory),
                actions: self
            )
        }
    }

    private func applySelectionIndexPaths(_ selection: Set<ItemRef>) {
        guard let collectionView else { return }
        isApplyingSelection = true
        defer { isApplyingSelection = false }

        var paths = Set<IndexPath>()
        for item in selection {
            if let index = indexByItem[item] {
                paths.insert(IndexPath(item: index, section: 0))
            }
        }
        if collectionView.selectionIndexPaths != paths {
            collectionView.selectionIndexPaths = paths
        }
        // Update chrome only — avoid reconfigure/reload icons on every selection tick.
        for indexPath in collectionView.indexPathsForVisibleItems() {
            guard let item = collectionView.item(at: indexPath) as? IconCollectionItem,
                  entries.indices.contains(indexPath.item)
            else { continue }
            item.isSelected = selection.contains(entries[indexPath.item].id)
        }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        entries.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(
            withIdentifier: IconCollectionItem.identifier,
            for: indexPath
        ) as! IconCollectionItem
        let entry = entries[indexPath.item]
        item.configure(
            entry: entry,
            metrics: iconMetrics,
            selected: selection.contains(entry.id),
            renaming: renamingItem == entry.id,
            renameDraft: getRenameDraft(),
            gitStatus: gitSnapshot?.status(forPath: entry.fullPath, isDirectory: entry.isDirectory),
            actions: self
        )
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        publishSelection(from: collectionView)
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        publishSelection(from: collectionView)
    }

    private func publishSelection(from collectionView: NSCollectionView) {
        guard !isApplyingSelection else { return }
        let items = Set(collectionView.selectionIndexPaths.compactMap { path -> ItemRef? in
            entries.indices.contains(path.item) ? entries[path.item].id : nil
        })
        if items != selection {
            setSelection(items)
        }
        // Collection view already updates `isSelected` on items.
    }

    func clearSelection() {
        setSelection([])
        applySelectionIndexPaths([])
    }

    func selectMarquee(indexPaths: Set<IndexPath>, additive: Bool) {
        let items = Set(indexPaths.compactMap { path -> ItemRef? in
            entries.indices.contains(path.item) ? entries[path.item].id : nil
        })
        if additive {
            var next = selection
            next.formUnion(items)
            setSelection(next)
        } else {
            setSelection(items)
        }
        applySelectionIndexPaths(selection)
    }

    func emptyMenu() -> NSMenu {
        if let makeEmptyMenu {
            return NSHostingMenu(rootView: makeEmptyMenu())
        }
        return NSMenu()
    }

    func itemMenu(for entry: FileEntry) -> NSMenu? {
        guard let makeItemMenu else { return nil }
        return NSHostingMenu(rootView: makeItemMenu(entry))
    }

    func open(entry: FileEntry) { onOpen?(entry) }
    func requestRename(entry: FileEntry) { onRequestRename?(entry) }
    func commitRename() { onCommitRename?() }
    func cancelRename() { onCancelRename?() }
    func updateRenameDraft(_ text: String) { setRenameDraft(text) }

    func beginDrag(anchor: FileEntry) -> [ItemRef] {
        guard let dragState else { return [anchor.id] }
        if !selection.contains(anchor.id) {
            setSelection([anchor.id])
            applySelectionIndexPaths([anchor.id])
        }
        return dragState.beginDragging(anchor: anchor.id, selection: selection)
    }

    func endDrag() { dragState?.clear() }

    func dropItems(_ items: [ItemRef], onto entry: FileEntry, copy: Bool) {
        guard entry.isBrowsable else { return }
        onTransfer?(items, entry.id, copy ? .copy : .move)
    }

    func openSelection() {
        let selected = selection.compactMap { url in entries.first { $0.id == url } }
        guard let first = selected.first else { return }
        if selected.count == 1 {
            onOpen?(first)
        } else {
            for entry in selected where !entry.isBrowsable {
                onOpen?(entry)
            }
        }
    }

    func deleteSelection() {
        onDeleteSelection?()
    }

    func quickLookSelection() {
        onQuickLook?()
    }

    func handleTypeAhead(_ characters: String) -> Bool {
        guard isTypeAheadActive, let index = onTypeAhead?(characters) else { return false }
        scrollToIndex(index)
        return true
    }

    func scrollToItemIfNeeded(token: UUID, item: ItemRef) {
        guard lastHandledScrollToken != token else { return }
        guard let index = indexByItem[item] else { return }
        lastHandledScrollToken = token
        scrollToIndex(index)
    }

    private func scrollToIndex(_ index: Int) {
        guard let collectionView, entries.indices.contains(index) else { return }
        let path = IndexPath(item: index, section: 0)
        DispatchQueue.main.async { [weak collectionView] in
            guard let collectionView else { return }
            if let attrs = collectionView.layoutAttributesForItem(at: path) {
                collectionView.scrollToVisible(attrs.frame.insetBy(dx: -8, dy: -8))
            } else {
                collectionView.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            }
        }
    }

    // MARK: Collection drag-and-drop (drop onto folders)

    /// Folder currently under the drag, highlighted so the target is visible.
    private var dropTargetIndex: Int?

    private func setDropTargetIndex(_ index: Int?, in collectionView: NSCollectionView) {
        guard dropTargetIndex != index else { return }
        if let old = dropTargetIndex,
           let item = collectionView.item(at: IndexPath(item: old, section: 0)) as? IconCollectionItem
        {
            item.setDropTargeted(false)
        }
        dropTargetIndex = index
        if let index,
           let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? IconCollectionItem
        {
            item.setDropTargeted(true)
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        validateDrop draggingInfo: NSDraggingInfo,
        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
        // AppKit proposes `.before` when the pointer is over a cell's padding;
        // resolve the cell ourselves so the whole icon+label area accepts drops.
        DragAutoScrollController.shared.noteDropHover(in: collectionView.enclosingScrollView)
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        var index = proposedDropIndexPath.pointee.item
        DragDebugLog.log("icon.validate point=\(point) proposed=\(index) itemAt=\(String(describing: collectionView.indexPathForItem(at: point)?.item)) frame=\(String(describing: collectionView.layoutAttributesForItem(at: IndexPath(item: max(0, index), section: 0))?.frame))")
        if !entries.indices.contains(index) || !entries[index].isBrowsable,
           let hit = collectionView.indexPathForItem(at: point)?.item,
           entries.indices.contains(hit),
           entries[hit].isBrowsable
        {
            index = hit
        }
        guard entries.indices.contains(index), entries[index].isBrowsable else {
            setDropTargetIndex(nil, in: collectionView)
            proposedDropOperation.pointee = .before
            return []
        }
        setDropTargetIndex(index, in: collectionView)
        DragDebugLog.log("icon.validate proposed=\(proposedDropIndexPath.pointee.item) resolved=\(index) name=\(entries[index].name)")
        // Only when AppKit proposed an insertion point: move it onto the item.
        // Overwriting an already-valid `.on` proposal broke the drop.
        if proposedDropOperation.pointee != .on {
            proposedDropIndexPath.pointee = IndexPath(item: index, section: 0) as NSIndexPath
        }
        proposedDropOperation.pointee = .on
        let items = Self.readDraggedItems(from: draggingInfo.draggingPasteboard)
        let target = entries[index].id
        let isCross = items.contains { source in
            CrossLocationTransferRoute.classify(
                sourceIsLocal: source.localURL != nil,
                destinationIsLocal: target.localURL != nil,
                sameVolume: source.volumeID == target.volumeID
            ).isCrossLocation
        }
        let op = FileTransferOperation.forDrag(isCrossLocation: isCross)
        let desired: NSDragOperation = op == .copy ? .copy : .move
        let intersected = draggingInfo.draggingSourceOperationMask.intersection(desired)
        return intersected.isEmpty ? draggingInfo.draggingSourceOperationMask.intersection([.copy, .move]) : intersected
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        draggingExited sender: NSDraggingInfo?
    ) {
        setDropTargetIndex(nil, in: collectionView)
        DragAutoScrollController.shared.noteDropExited()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        draggingEnded sender: NSDraggingInfo
    ) {
        setDropTargetIndex(nil, in: collectionView)
        DragAutoScrollController.shared.endDragSession()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        acceptDrop draggingInfo: NSDraggingInfo,
        indexPath: IndexPath,
        dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
        DragDebugLog.log("icon.accept.enter index=\(indexPath.item) op=\(dropOperation == .on ? "on" : "before") count=\(entries.count)")
        setDropTargetIndex(nil, in: collectionView)
        DragAutoScrollController.shared.endDragSession()
        guard dropOperation == .on,
              entries.indices.contains(indexPath.item),
              entries[indexPath.item].isBrowsable
        else { return false }

        let items = Self.readDraggedItems(from: draggingInfo.draggingPasteboard)
        DragDebugLog.log("icon.accept index=\(indexPath.item) items=\(items.map(\.name))")
        guard !items.isEmpty else { return false }
        let target = entries[indexPath.item]
        let isCross = items.contains { source in
            CrossLocationTransferRoute.classify(
                sourceIsLocal: source.localURL != nil,
                destinationIsLocal: target.id.localURL != nil,
                sameVolume: source.volumeID == target.id.volumeID
            ).isCrossLocation
        }
        let copy = FileTransferOperation.forDrag(isCrossLocation: isCross) == .copy
        dropItems(items, onto: target, copy: copy)
        return true
    }

    private static func readDraggedItems(from pasteboard: NSPasteboard) -> [ItemRef] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.compactMap { item in
            if let data = item.data(forType: FileDragPayload.arborItemPasteboardType),
               let record = ArborDragItemRecord.decode(data)
            {
                return ItemRef(volumeID: VolumeID(rawValue: record.volumeID), path: record.path)
            }
            if let str = item.string(forType: .fileURL), let url = URL(string: str) {
                return LocalFileLocation.item(for: url)
            }
            return nil
        }
    }
}

// MARK: - Collection view

protocol IconCollectionEventHandling: AnyObject {
    func clearSelection()
    func selectMarquee(indexPaths: Set<IndexPath>, additive: Bool)
    func emptyMenu() -> NSMenu
    func openSelection()
    func deleteSelection()
    func quickLookSelection()
    func handleTypeAhead(_ characters: String) -> Bool
}

final class IconCollectionNSView: NSCollectionView {
    weak var eventHandler: IconCollectionEventHandling?

    /// Extra top clearance when the floating multi-tab pill bar is visible.
    var extraTopChrome: CGFloat = 0 {
        didSet {
            if abs(extraTopChrome - oldValue) > 0.5 {
                applyTopSpacer()
            }
        }
    }

    private var marqueeStart: CGPoint?
    private var marqueeLayer: CAShapeLayer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        registerForDraggedTypes([.fileURL, FileDragPayload.arborItemPasteboardType])
        applyTopSpacer()
    }

    override func layout() {
        applyTopSpacer()
        super.layout()
    }

    /// Flows the grid below the window's floating chrome by adding its height to
    /// the flow layout's top section inset (keeping origin at 0 and avoiding late
    /// AppKit safe-area shifts on mount).
    private func applyTopSpacer() {
        guard let window,
              let layout = collectionViewLayout as? NSCollectionViewFlowLayout
        else { return }
        let measuredChrome = window.contentView.map {
            max(0, $0.bounds.height - window.contentLayoutRect.height)
        } ?? 52
        // Ignore transient 0 measurements while the window is still mounting.
        let chrome = measuredChrome > 1 ? measuredChrome : 52
        let top = 16 + min(chrome, 80) + extraTopChrome
        if abs(layout.sectionInset.top - top) > 0.5 {
            layout.sectionInset = NSEdgeInsets(
                top: top,
                left: layout.sectionInset.left,
                bottom: layout.sectionInset.bottom,
                right: layout.sectionInset.right
            )
            layout.invalidateLayout()
            needsLayout = true
            DragDebugLog.log("spacer.top=\(top) origin=\(enclosingScrollView?.contentView.bounds.origin ?? .zero)")
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        eventHandler?.emptyMenu()
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        // When AppKit owns first responder, SwiftUI onKeyPress may not fire.
        switch event.keyCode {
        case 36, 76: // Return / keypad Enter
            eventHandler?.openSelection()
        case 51, 117: // Delete / Forward Delete — require ⌘ (Finder-style)
            if event.modifierFlags.contains(.command) {
                eventHandler?.deleteSelection()
            } else {
                super.keyDown(with: event)
            }
        case 49: // Space -> Quick Look (Finder)
            eventHandler?.quickLookSelection()
        default:
            let shortcutModifiers = event.modifierFlags.intersection([.command, .option, .control])
            if shortcutModifiers.isEmpty,
               let printable = TypeAheadMatcher.printableInput(from: event.characters),
               eventHandler?.handleTypeAhead(printable) == true
            {
                return
            }
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        DragDebugLog.log("collection.mouseDown point=\(point) origin=\(enclosingScrollView?.contentView.bounds.origin ?? .zero) indexPath=\(indexPathForItem(at: point)?.item ?? -1)")
        // Layout cell frames are larger than Finder hit targets. Only treat icon/label
        // as “on item”; padding starts marquee (precise collision like before).
        if let indexPath = indexPathForItem(at: point),
           let item = item(at: indexPath) as? IconCollectionItem
        {
            let local = item.view.convert(point, from: self)
            if item.interactiveContains(local) {
                window?.makeFirstResponder(self)
                marqueeStart = nil
                super.mouseDown(with: event)
                return
            }
        }

        window?.makeFirstResponder(self)
        if !event.modifierFlags.contains(.command) {
            eventHandler?.clearSelection()
        }
        marqueeStart = point
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = marqueeStart else {
            super.mouseDragged(with: event)
            return
        }
        let current = convert(event.locationInWindow, from: nil)
        let rect = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        updateMarquee(rect)
        eventHandler?.selectMarquee(
            indexPaths: indexPathsForItems(in: rect),
            additive: event.modifierFlags.contains(.command)
        )
    }

    override func mouseUp(with event: NSEvent) {
        marqueeStart = nil
        clearMarquee()
        super.mouseUp(with: event)
    }

    private func updateMarquee(_ rect: CGRect) {
        wantsLayer = true
        if marqueeLayer == nil {
            let layer = CAShapeLayer()
            layer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            layer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            layer.lineWidth = 1
            self.layer?.addSublayer(layer)
            marqueeLayer = layer
        }
        marqueeLayer?.path = CGPath(rect: rect, transform: nil)
        marqueeLayer?.isHidden = false
    }

    private func clearMarquee() {
        marqueeLayer?.isHidden = true
        marqueeLayer?.path = nil
    }

    private func indexPathsForItems(in rect: CGRect) -> Set<IndexPath> {
        var hits = Set<IndexPath>()
        for indexPath in indexPathsForVisibleItems() {
            guard let item = item(at: indexPath) as? IconCollectionItem else { continue }
            // Marquee must use icon/label rects, not the oversized layout cell.
            if item.interactiveFrames(in: self).contains(where: { $0.intersects(rect) }) {
                hits.insert(indexPath)
            }
        }
        return hits
    }
}

// MARK: - Item

protocol IconItemActionHandling: AnyObject {
    func open(entry: FileEntry)
    func requestRename(entry: FileEntry)
    func beginDrag(anchor: FileEntry) -> [ItemRef]
    func endDrag()
    func commitRename()
    func cancelRename()
    func updateRenameDraft(_ text: String)
    func dropItems(_ items: [ItemRef], onto entry: FileEntry, copy: Bool)
    /// Built per right-click: cell-time menus freeze the selection they were made with.
    func itemMenu(for entry: FileEntry) -> NSMenu?
}

/// Programmatic collection item. `@objc` name is required so AppKit’s ObjC
/// `initWithNibName:bundle:` hits our override (otherwise it loads a missing nib
/// named after the reuse identifier and crashes).
@objc(ArborIconItem)
class IconCollectionItem: NSCollectionViewItem, NSTextFieldDelegate, NSDraggingSource {
    static let identifier = NSUserInterfaceItemIdentifier("arbor.iconItem")

    fileprivate let iconView = NSImageView()
    fileprivate let label = NSTextField(labelWithString: "")
    private let renameField = NSTextField(string: "")
    private let selectionBackground = NSView()
    private let gitBadgeContainer = NonInteractiveBadgeView()
    private let gitBadgeLabel = NSTextField(labelWithString: "")
    private var gitBadgeWidthConstraint: NSLayoutConstraint?
    private var gitBadgeHeightConstraint: NSLayoutConstraint?
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var didBuildView = false
    private var iconMaxPoints: CGFloat = 64
    private var iconRequest: FileIcon.Request?

    private var entry: FileEntry?
    private var isDropTargeted = false
    private var loadToken = UUID()
    private weak var actions: IconItemActionHandling?

    @objc
    override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        // Always nil — AppKit often passes the reuse id as the nib name.
        super.init(nibName: nil, bundle: nil)
        buildViewIfNeeded()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        buildViewIfNeeded()
    }

    override func loadView() {
        buildViewIfNeeded()
    }

    private func buildViewIfNeeded() {
        guard !didBuildView else { return }
        didBuildView = true

        let root = IconItemRootView()
        root.item = self
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        view = root

        selectionBackground.wantsLayer = true
        selectionBackground.layer?.cornerRadius = 6
        selectionBackground.translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        iconView.animates = false
        iconView.wantsLayer = true
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 3
        label.drawsBackground = false
        label.isBezeled = false
        label.isEditable = false
        label.translatesAutoresizingMaskIntoConstraints = false

        renameField.isHidden = true
        renameField.alignment = .center
        renameField.delegate = self
        renameField.font = .systemFont(ofSize: 11)
        renameField.translatesAutoresizingMaskIntoConstraints = false
        renameField.target = self
        renameField.action = #selector(renameSubmitted)

        view.addSubview(selectionBackground)
        view.addSubview(iconView)
        view.addSubview(gitBadgeContainer)
        view.addSubview(label)
        view.addSubview(renameField)

        gitBadgeContainer.wantsLayer = true
        gitBadgeContainer.isHidden = true
        gitBadgeContainer.translatesAutoresizingMaskIntoConstraints = false

        gitBadgeLabel.alignment = .center
        gitBadgeLabel.font = .monospacedSystemFont(ofSize: 9, weight: .bold)
        gitBadgeLabel.drawsBackground = false
        gitBadgeLabel.isBezeled = false
        gitBadgeLabel.isEditable = false
        gitBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        gitBadgeContainer.addSubview(gitBadgeLabel)

        let badgeW = gitBadgeContainer.widthAnchor.constraint(equalToConstant: 16)
        let badgeH = gitBadgeContainer.heightAnchor.constraint(equalToConstant: 15)
        gitBadgeWidthConstraint = badgeW
        gitBadgeHeightConstraint = badgeH

        let width = iconView.widthAnchor.constraint(equalToConstant: 64)
        let height = iconView.heightAnchor.constraint(equalToConstant: 64)
        iconWidthConstraint = width
        iconHeightConstraint = height

        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            // Finder-like: selection plate hugs the icon, not the whole grid cell.
            selectionBackground.leadingAnchor.constraint(equalTo: iconView.leadingAnchor, constant: -4),
            selectionBackground.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            selectionBackground.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -4),
            selectionBackground.bottomAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),

            iconView.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            iconView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            width,
            height,

            gitBadgeContainer.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -2),
            gitBadgeContainer.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 3),
            badgeW,
            badgeH,
            gitBadgeLabel.centerXAnchor.constraint(equalTo: gitBadgeContainer.centerXAnchor),
            gitBadgeLabel.centerYAnchor.constraint(equalTo: gitBadgeContainer.centerYAnchor),

            label.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),

            renameField.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            renameField.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            renameField.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -8),
        ])
    }

    func configure(
        entry: FileEntry,
        metrics: IconViewMetrics,
        selected: Bool,
        renaming: Bool,
        renameDraft: String,
        gitStatus: GitFileStatus?,
        actions: IconItemActionHandling
    ) {
        buildViewIfNeeded()
        self.entry = entry
        self.actions = actions

        let token = UUID()
        loadToken = token
        iconMaxPoints = metrics.iconPoints
        iconRequest?.cancel()

        applyGitStatus(gitStatus, entry: entry)
        label.stringValue = entry.name
        label.font = .systemFont(ofSize: metrics.labelFontSize)
        label.maximumNumberOfLines = metrics.lineLimit
        label.preferredMaxLayoutWidth = metrics.labelWidth
        label.invalidateIntrinsicContentSize()

        if let cached = FileIcon.cachedDisplay(for: entry.id, size: metrics.iconPoints) {
            applyDisplayedIcon(cached)
        } else {
            applyDisplayedIcon(
                FileIcon.Display(
                    image: NSImage(systemSymbolName: entry.symbolName, accessibilityDescription: nil)
                        ?? NSImage(),
                    isContentPreview: false
                )
            )
        }

        iconRequest = FileIcon.load(for: entry.id, size: metrics.iconPoints) { [weak self] display in
            guard let self, self.loadToken == token else { return }
            self.applyDisplayedIcon(display)
        }

        applySelectionChrome(selected: selected)
        if isDropTargeted, !selected {
            selectionBackground.layer?.backgroundColor =
                NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
        }
        setRenaming(renaming, draft: renameDraft)
    }

    func applyGitStatus(_ status: GitFileStatus?, entry: FileEntry) {
        let opacity = status == .ignored ? min(entry.listingOpacity, 0.55) : entry.listingOpacity
        iconView.alphaValue = CGFloat(opacity)
        label.alphaValue = CGFloat(opacity)

        guard let status, status != .ignored else {
            gitBadgeContainer.isHidden = true
            return
        }

        gitBadgeContainer.isHidden = false
        let accent = status.nsColor
        if entry.isBrowsable {
            gitBadgeLabel.isHidden = true
            gitBadgeWidthConstraint?.constant = 9
            gitBadgeHeightConstraint?.constant = 9
            gitBadgeContainer.layer?.cornerRadius = 4.5
            gitBadgeContainer.layer?.backgroundColor = accent.cgColor
            gitBadgeContainer.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
            gitBadgeContainer.layer?.borderWidth = 1.25
        } else {
            gitBadgeLabel.isHidden = false
            gitBadgeLabel.stringValue = status.shortCode
            gitBadgeLabel.textColor = .white
            gitBadgeWidthConstraint?.constant = 16
            gitBadgeHeightConstraint?.constant = 15
            gitBadgeContainer.layer?.cornerRadius = 4.5
            gitBadgeContainer.layer?.backgroundColor = accent.withAlphaComponent(0.92).cgColor
            gitBadgeContainer.layer?.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
            gitBadgeContainer.layer?.borderWidth = 1
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        iconRequest?.cancel()
        iconRequest = nil
        loadToken = UUID()
        iconView.image = nil
        gitBadgeContainer.isHidden = true
    }

    private func applyDisplayedIcon(_ display: FileIcon.Display) {
        iconView.image = display.image
        // NSImageView registers itself as a drag destination when an image is
        // set; being the deepest view under the cursor, it swallowed file drops
        // over the icon while the label (no registration) worked.
        iconView.unregisterDraggedTypes()
        iconView.layer?.cornerRadius = display.isContentPreview ? 3 : 0
        iconView.layer?.masksToBounds = display.isContentPreview
        let fitted = Self.aspectFit(display.image.size, max: iconMaxPoints)
        iconWidthConstraint?.constant = fitted.width
        iconHeightConstraint?.constant = fitted.height
    }

    private static func aspectFit(_ size: NSSize, max maxPoints: CGFloat) -> NSSize {
        guard size.width > 0, size.height > 0 else {
            return NSSize(width: maxPoints, height: maxPoints)
        }
        let scale = min(maxPoints / size.width, maxPoints / size.height)
        return NSSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
    }

    func setRenaming(_ active: Bool, draft: String) {
        renameField.isHidden = !active
        label.isHidden = active
        if active {
            renameField.stringValue = draft
            let isDir = entry?.isDirectory == true && entry?.isPackage == false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.view.window?.makeFirstResponder(self.renameField)
                RenameTextField.selectName(in: self.renameField, isDirectory: isDir)
            }
        }
    }

    private func applySelectionChrome(selected: Bool) {
        if selected {
            // Subtle plate behind the icon only (Finder-like), accent chip on the name.
            selectionBackground.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            label.drawsBackground = true
            label.backgroundColor = .controlAccentColor
            label.textColor = .white
            label.wantsLayer = true
            label.layer?.cornerRadius = 4
            label.layer?.masksToBounds = true
        } else {
            selectionBackground.layer?.backgroundColor = NSColor.clear.cgColor
            label.drawsBackground = false
            label.backgroundColor = .clear
            label.textColor = .labelColor
            label.layer?.cornerRadius = 0
        }
    }

    override var isSelected: Bool {
        didSet {
            view.layer?.backgroundColor = NSColor.clear.cgColor
            applySelectionChrome(selected: isSelected)
            if let entry {
                label.alphaValue = CGFloat(entry.listingOpacity)
                iconView.alphaValue = CGFloat(entry.listingOpacity)
            }
        }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet {
            view.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    /// Accent plate shown while a file drag hovers this folder.
    func setDropTargeted(_ targeted: Bool) {
        guard isDropTargeted != targeted else { return }
        isDropTargeted = targeted
        guard !isSelected else { return }
        selectionBackground.layer?.backgroundColor = targeted
            ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
            : NSColor.clear.cgColor
    }

    @objc private func renameSubmitted() {
        actions?.updateRenameDraft(renameField.stringValue)
        actions?.commitRename()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !renameField.isHidden else { return }
        actions?.updateRenameDraft(renameField.stringValue)
        actions?.commitRename()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            actions?.cancelRename()
            return true
        }
        return false
    }

    func handleDoubleClick() {
        guard let entry else { return }
        actions?.open(entry: entry)
    }

    func handleNameClick() {
        guard let entry else { return }
        actions?.requestRename(entry: entry)
    }

    func currentContextMenu() -> NSMenu? {
        guard let entry else { return nil }
        return actions?.itemMenu(for: entry)
    }

    func beginFileDrag() {
        guard let entry, let actions, let event = NSApp.currentEvent else {
            DragDebugLog.log("icon.dragStart aborted (no entry/actions/event)")
            return
        }
        let items = actions.beginDrag(anchor: entry)
        let urls = items.compactMap { FileProviderRegistry.shared.intrinsicLocalURL(for: $0) }
        let draggingItems: [NSDraggingItem]
        if urls.count == items.count, !urls.isEmpty {
            DragDebugLog.log("icon.dragStart local entry=\(entry.name) urls=\(urls.map(\.lastPathComponent))")
            draggingItems = FileDragPayload.draggingItems(
                for: urls,
                frame: iconView.frame,
                contents: iconView.image
            )
        } else if !items.isEmpty {
            let records = items.map {
                ArborDragItemRecord(volumeID: $0.volumeID.rawValue, path: $0.path)
            }
            DragDebugLog.log("icon.dragStart remote entry=\(entry.name) count=\(records.count)")
            draggingItems = FileDragPayload.draggingItems(
                forRemoteRecords: records,
                frame: iconView.frame,
                contents: iconView.image
            )
        } else {
            return
        }
        DragAutoScrollController.shared.beginDragSession(in: collectionView?.enclosingScrollView)
        view.beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        DragAutoScrollController.shared.endDragSession()
        actions?.endDrag()
    }

    func labelContains(_ point: NSPoint) -> Bool {
        label.frame.insetBy(dx: -2, dy: -2).contains(point)
    }

    func iconContains(_ point: NSPoint) -> Bool {
        iconView.frame.insetBy(dx: -2, dy: -2).contains(point)
    }

    /// Icon / label / rename field only — cell padding is “empty space” for marquee.
    func interactiveContains(_ point: NSPoint) -> Bool {
        if !renameField.isHidden, renameField.frame.insetBy(dx: -2, dy: -2).contains(point) {
            return true
        }
        return iconContains(point) || labelContains(point)
    }

    /// Icon + label frames in the collection view’s coordinate space (marquee hits).
    func interactiveFrames(in collectionView: NSView) -> [NSRect] {
        let icon = view.convert(iconView.frame.insetBy(dx: -2, dy: -2), to: collectionView)
        let name = view.convert(label.frame.insetBy(dx: -2, dy: -2), to: collectionView)
        return [icon, name]
    }
}

private final class IconItemRootView: NSView {
    weak var item: IconCollectionItem?
    private var downAt: NSPoint?
    private var moved = false
    private var lastClickAt: Date?

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        item?.currentContextMenu()
    }

    /// Pass events through cell padding so the collection view can marquee / clear.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let item, !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        guard item.interactiveContains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func mouseDown(with event: NSEvent) {
        downAt = convert(event.locationInWindow, from: nil)
        moved = false
        superview?.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downAt, let item else {
            superview?.mouseDragged(with: event)
            return
        }
        // Only start a file drag when the press began on icon/label.
        guard item.interactiveContains(downAt) else {
            superview?.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - downAt.x, point.y - downAt.y) > 4 {
            moved = true
            item.beginFileDrag()
            self.downAt = nil
            return
        }
        superview?.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            downAt = nil
            superview?.mouseUp(with: event)
        }
        guard !moved, let item else { return }
        let point = convert(event.locationInWindow, from: nil)

        if event.clickCount >= 2 {
            item.handleDoubleClick()
            return
        }

        if item.isSelected,
           item.labelContains(point),
           let lastClickAt,
           Date().timeIntervalSince(lastClickAt) < 0.9
        {
            item.handleNameClick()
            self.lastClickAt = nil
            return
        }

        if item.iconContains(point) || item.labelContains(point) {
            lastClickAt = Date()
        }
    }
}

private final class NonInteractiveBadgeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
