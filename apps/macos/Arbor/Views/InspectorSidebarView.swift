import AppKit
import ImageIO
import PDFKit
import SwiftUI

/// UserDefaults key shared by the Inspector sidebar, View menu (`⌘⇧P`), and toolbar button.
enum InspectorPreferences {
    static let isVisibleKey = "arbor.inspector.isVisible"
}

/// Collapsible right-hand Preview & Inspector Sidebar (Finder `⌘⇧P` parity + developer code/Git insights).
struct InspectorSidebarView: View {
    @Bindable var pane: BrowserPane

    @State private var loadedDetails: FileDetails?
    @State private var previewImage: NSImage?
    @State private var imageDimensions: String?
    @State private var pdfPageCount: String?
    @State private var textSnippet: InspectorTextSnippet?
    @State private var folderSize: FolderSizeSnapshot?
    @State private var multiSelectionSize: FolderSizeSnapshot?
    @State private var isLoadingPreview = false
    @State private var copiedPathFlash = false
    @State private var iconThumbnail: NSImage?
    @State private var iconRequest: FileIcon.Request?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var selectedEntries: [FileEntry] { pane.selectedEntries }
    private var currentDirectory: ItemRef { pane.navigation.current }
    private var gitSnapshot: GitRepoSnapshot? { pane.gitSnapshot }

    /// Stable task identity so rapid selection changes cancel previous work cleanly.
    private var inspectionIdentity: String {
        if selectedEntries.isEmpty {
            return "dir:\(currentDirectory.volumeID.rawValue):\(currentDirectory.path)"
        }
        if selectedEntries.count == 1, let only = selectedEntries.first {
            return "item:\(only.id.volumeID.rawValue):\(only.id.path)"
        }
        let ids = selectedEntries.prefix(20).map { "\($0.id.volumeID.rawValue):\($0.id.path)" }
        return "multi:\(selectedEntries.count):\(ids.joined(separator: "|"))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if selectedEntries.isEmpty {
                    currentFolderInspector
                } else if selectedEntries.count == 1, let entry = selectedEntries.first {
                    singleItemInspector(entry)
                } else {
                    multiSelectionInspector(selectedEntries)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 240, idealWidth: 280, maxWidth: 420)
        .background(.background.opacity(0.6))
        .task(id: inspectionIdentity) {
            await loadInspection()
        }
        .onDisappear {
            iconRequest?.cancel()
            iconRequest = nil
        }
    }

    // MARK: - 1. Single Item Inspector

    @ViewBuilder
    private func singleItemInspector(_ entry: FileEntry) -> some View {
        let previewKind = InspectorPreviewClassifier.classify(
            fileName: entry.name,
            isDirectory: entry.isDirectory,
            isPackage: entry.isPackage
        )
        let gitStatus = gitSnapshot?.status(forPath: entry.fullPath, isDirectory: entry.isDirectory)

        previewPlate(for: entry, kind: previewKind)

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(entry.name)
                    .font(.headline)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if let gitStatus, gitStatus != .ignored {
                    Text(gitStatus.label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(gitStatus.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(gitStatus.swiftUIColor.opacity(0.14), in: Capsule())
                }
            }

            Text(loadedDetails?.kind ?? entry.kind)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        singleItemActionBar(entry)

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            Text("Information")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            if entry.isDirectory && !entry.isPackage && entry.localURL != nil {
                infoRow("Size") {
                    HStack(spacing: 5) {
                        if folderSize == nil || folderSize?.isComplete == false {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(folderSize?.formattedSummary ?? "Calculating…")
                            .monospacedDigit()
                            .help(exactBytesTooltip(folderSize?.totalBytes))
                    }
                }
            } else if !entry.isDirectory || entry.isPackage {
                let bytes = loadedDetails?.size ?? entry.size
                infoRow("Size") {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                        .monospacedDigit()
                        .help(exactBytesTooltip(bytes))
                }
            }

            if let imageDimensions {
                infoRow("Dimensions", value: imageDimensions)
            }
            if let pdfPageCount {
                infoRow("Pages", value: pdfPageCount)
            }
            if case .code(let language) = previewKind {
                infoRow("Language", value: language)
            }
            if let snippet = textSnippet, !snippet.isBinary, snippet.shownLines > 0 {
                infoRow("Preview", value: snippet.isTruncated ? "\(snippet.shownLines)+ lines" : "\(snippet.shownLines) lines")
            }

            if let created = loadedDetails?.created ?? entry.created {
                infoRow("Created", value: Self.dateFormatter.string(from: created))
            }
            if let modified = loadedDetails?.modified ?? entry.modified {
                infoRow("Modified", value: Self.dateFormatter.string(from: modified))
            }
            if let details = loadedDetails {
                infoRow("Permissions", value: details.permissionsDescription)
            }

            pathRow(entry.fullPath)
        }
    }

    @ViewBuilder
    private func previewPlate(for entry: FileEntry, kind: InspectorPreviewKind) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }

            if let previewImage {
                Image(nsImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(8)
                    .frame(maxHeight: 200)
            } else if let snippet = textSnippet, !snippet.isBinary {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if case .code(let language) = kind {
                            Text(language)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        } else if kind == .markdown {
                            Text("Markdown")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Text")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if snippet.isTruncated {
                            Text("Truncated")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    ScrollView([.vertical, .horizontal]) {
                        Text(snippet.text.isEmpty ? "(Empty file)" : snippet.text)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(snippet.text.isEmpty ? .tertiary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 164)
                }
                .padding(10)
            } else if let iconThumbnail {
                Image(nsImage: iconThumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                    .padding(.vertical, 22)
            } else {
                Image(systemName: entry.symbolName)
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(entry.isBrowsable ? Color.accentColor : Color.secondary)
                    .padding(.vertical, 32)
            }

            if isLoadingPreview && previewImage == nil && textSnippet == nil {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 136)
    }

    @ViewBuilder
    private func singleItemActionBar(_ entry: FileEntry) -> some View {
        let canDiffHead: Bool = {
            guard !entry.isBrowsable, let url = entry.localURL, let gitSnapshot else { return false }
            return gitSnapshot.canDiffAgainstHead(path: url.path)
        }()

        HStack(spacing: 6) {
            if entry.localURL != nil {
                Button {
                    pane.sendChrome(.quickLook)
                } label: {
                    Label("Preview", systemImage: "eye")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Quick Look / Full Preview (Space)")
            }

            if canDiffHead {
                Button {
                    pane.sendChrome(.quickDiff)
                } label: {
                    Label("Diff HEAD", systemImage: "arrow.left.arrow.right")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Diff working tree against HEAD (⌘D)")
            }

            Button {
                WorkspaceActions.copyPaths([entry.id])
                flashCopied()
            } label: {
                Label(copiedPathFlash ? "Copied" : "Path", systemImage: copiedPathFlash ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Copy full path to clipboard")
        }
    }

    // MARK: - 2. Multi-Selection Inspector

    @ViewBuilder
    private func multiSelectionInspector(_ items: [FileEntry]) -> some View {
        let folderCount = items.filter(\.isBrowsable).count
        let fileCount = items.count - folderCount
        let canQuickDiffTwo = items.count == 2 && items.allSatisfy { !$0.isBrowsable && $0.localURL != nil }
        let localURLs = items.compactMap(\.localURL)
        let hasLocalFolders = items.contains { $0.isDirectory && $0.localURL != nil }
        let immediateFileBytes = items.reduce(UInt64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }

        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }

            VStack(spacing: 8) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Color.accentColor)
                Text("\(items.count) Items Selected")
                    .font(.headline)
                Text(InspectorMetadataFormatter.selectionBreakdown(fileCount: fileCount, folderCount: folderCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 24)
        }
        .frame(maxWidth: .infinity)

        HStack(spacing: 6) {
            if canQuickDiffTwo {
                Button {
                    pane.sendChrome(.quickDiff)
                } label: {
                    Label("Quick Diff", systemImage: "arrow.left.arrow.right")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Compare both selected files (⌘D)")
            }

            Button {
                WorkspaceActions.copyPaths(items.map(\.id))
                flashCopied()
            } label: {
                Label(copiedPathFlash ? "Copied" : "Copy Paths", systemImage: copiedPathFlash ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            Text("Summary")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            infoRow("Items", value: "\(items.count)")
            infoRow("Total Size") {
                if hasLocalFolders && localURLs.count == items.count {
                    HStack(spacing: 5) {
                        if multiSelectionSize == nil || multiSelectionSize?.isComplete == false {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(multiSelectionSize?.formattedSummary ?? "Calculating…")
                            .monospacedDigit()
                            .help(exactBytesTooltip(multiSelectionSize?.totalBytes))
                    }
                } else {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(immediateFileBytes), countStyle: .file))
                        .monospacedDigit()
                        .help(exactBytesTooltip(immediateFileBytes))
                }
            }
        }
    }

    // MARK: - 3. Current Folder Inspector (Empty Selection)

    @ViewBuilder
    private var currentFolderInspector: some View {
        let context = ExecutionContext(workingDirectory: currentDirectory)

        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }

            VStack(spacing: 8) {
                Image(systemName: currentDirectory.localURL == nil ? "network" : "folder.fill")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(Color.accentColor)
                Text(pane.folderDisplayName)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("\(pane.listingItemCount) \(pane.listingItemCount == 1 ? "item" : "items")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 22)
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)

        HStack(spacing: 6) {
            if context.supportsTerminal {
                Button {
                    WorkspaceActions.openTerminal(context: context)
                } label: {
                    Label(context.supportsLocalExecution ? "Terminal" : "SSH Terminal", systemImage: "terminal")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                WorkspaceActions.copyPaths([currentDirectory])
                flashCopied()
            } label: {
                Label(copiedPathFlash ? "Copied" : "Copy Path", systemImage: copiedPathFlash ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
            Text("Folder")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            if currentDirectory.localURL != nil {
                infoRow("Size") {
                    HStack(spacing: 5) {
                        if folderSize == nil || folderSize?.isComplete == false {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(folderSize?.formattedSummary ?? "Calculating…")
                            .monospacedDigit()
                            .help(exactBytesTooltip(folderSize?.totalBytes))
                    }
                }
            }

            if let gitSnapshot {
                infoRow("Git Branch") {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10))
                            .foregroundStyle(gitSnapshot.isDirty ? Color.orange : Color.secondary)
                        Text(gitSnapshot.branchName)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                    }
                }
                infoRow("Git Status", value: gitSnapshot.isDirty ? "\(gitSnapshot.modifiedCount) modified, \(gitSnapshot.untrackedCount) untracked" : "Clean")
            }

            if let host = context.target?.remoteHostBadge {
                infoRow("SSH Host", value: host)
            }

            pathRow(currentDirectory.path)
        }
    }

    // MARK: - Shared UI rows

    private func infoRow(_ label: String, value: String) -> some View {
        infoRow(label) {
            Text(value)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func infoRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            content()
                .font(.caption)
        }
    }

    private func pathRow(_ path: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Path")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .lineLimit(4)
                .truncationMode(.middle)
        }
        .padding(.top, 2)
    }

    private func exactBytesTooltip(_ bytes: UInt64?) -> String {
        guard let bytes else { return "" }
        let formatted = NumberFormatter.localizedString(from: NSNumber(value: bytes), number: .decimal)
        return "\(formatted) bytes"
    }

    private func flashCopied() {
        copiedPathFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            copiedPathFlash = false
        }
    }

    // MARK: - Async inspection loader (debounced + cancelable)

    private func loadInspection() async {
        iconRequest?.cancel()
        iconRequest = nil
        loadedDetails = nil
        previewImage = nil
        imageDimensions = nil
        pdfPageCount = nil
        textSnippet = nil
        folderSize = nil
        multiSelectionSize = nil
        iconThumbnail = nil
        isLoadingPreview = false

        // 80ms debounce so holding Up/Down arrow keys through big folders stays 60fps.
        try? await Task.sleep(for: .milliseconds(80))
        guard !Task.isCancelled else { return }

        if selectedEntries.isEmpty {
            guard let localURL = currentDirectory.localURL else { return }
            let final = await FolderSizeCalculator.calculate(url: localURL) { snapshot in
                Task { @MainActor in
                    self.folderSize = snapshot
                }
            }
            if !Task.isCancelled {
                folderSize = final
            }
            return
        }

        if selectedEntries.count > 1 {
            let localURLs = selectedEntries.compactMap(\.localURL)
            guard localURLs.count == selectedEntries.count,
                  selectedEntries.contains(where: { $0.isDirectory })
            else { return }
            let fileBytes = selectedEntries.reduce(UInt64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
            let fileItems = selectedEntries.filter { !$0.isDirectory }.count
            let folderURLs = selectedEntries.compactMap { $0.isDirectory ? $0.localURL : nil }
            var accBytes = fileBytes
            var accItems = fileItems
            for url in folderURLs {
                if Task.isCancelled { return }
                let baseBytes = accBytes
                let baseItems = accItems
                let final = await FolderSizeCalculator.calculate(url: url) { snapshot in
                    Task { @MainActor in
                        self.multiSelectionSize = FolderSizeSnapshot(
                            totalBytes: baseBytes + snapshot.totalBytes,
                            itemCount: baseItems + snapshot.itemCount,
                            isComplete: false
                        )
                    }
                }
                accBytes += final.totalBytes
                accItems += final.itemCount
            }
            if !Task.isCancelled {
                multiSelectionSize = FolderSizeSnapshot(
                    totalBytes: accBytes,
                    itemCount: accItems,
                    isComplete: true
                )
            }
            return
        }

        guard let entry = selectedEntries.first else { return }
        let item = entry.id

        // Start Quick Look / system icon load immediately for non-text/image fallback.
        iconRequest = FileIcon.load(for: item, size: 128) { display in
            self.iconThumbnail = display.image
        }

        // Load full provider details asynchronously.
        async let detailsLoad: FileDetails? = {
            guard let provider = try? FileProviderRegistry.shared.provider(for: item),
                  let providerDetails = try? await provider.details(for: item)
            else { return nil }
            return FileDetails(providerDetails: providerDetails)
        }()

        // Load rich local preview (image / PDF / code / text) off-MainActor.
        if let localURL = entry.localURL {
            let previewKind = InspectorPreviewClassifier.classify(
                fileName: entry.name,
                isDirectory: entry.isDirectory,
                isPackage: entry.isPackage
            )
            isLoadingPreview = true
            switch previewKind {
            case .image:
                let loaded = await Self.loadImagePreview(url: localURL)
                if !Task.isCancelled {
                    previewImage = loaded.image
                    imageDimensions = loaded.dimensions
                }
            case .pdf:
                let loaded = await Self.loadPDFPreview(url: localURL)
                if !Task.isCancelled {
                    previewImage = loaded.image
                    pdfPageCount = loaded.pageCount
                }
            case .markdown, .code, .plainText:
                let snippet = await Self.loadTextSnippet(url: localURL, fileSize: entry.size)
                if !Task.isCancelled {
                    textSnippet = snippet
                }
            case .folder:
                let final = await FolderSizeCalculator.calculate(url: localURL) { snapshot in
                    Task { @MainActor in
                        self.folderSize = snapshot
                    }
                }
                if !Task.isCancelled {
                    folderSize = final
                }
            case .generic:
                break
            }
            if !Task.isCancelled {
                isLoadingPreview = false
            }
        }

        let details = await detailsLoad
        if !Task.isCancelled {
            loadedDetails = details
        }
    }

    private nonisolated static func loadImagePreview(url: URL) async -> (image: NSImage?, dimensions: String?) {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return (nil, nil)
            }
            var dims: String?
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int
            {
                dims = InspectorMetadataFormatter.pixelDimensions(width: w, height: h)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return (NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)), dims)
            }
            return (NSImage(contentsOf: url), dims)
        }.value
    }

    private nonisolated static func loadPDFPreview(url: URL) async -> (image: NSImage?, pageCount: String?) {
        await Task.detached(priority: .utility) {
            guard let doc = PDFDocument(url: url) else {
                return (nil, nil)
            }
            let pages = InspectorMetadataFormatter.pageCount(doc.pageCount)
            let thumb = doc.page(at: 0)?.thumbnail(of: NSSize(width: 480, height: 640), for: .cropBox)
            return (thumb, pages)
        }.value
    }

    private nonisolated static func loadTextSnippet(url: URL, fileSize: UInt64) async -> InspectorTextSnippet? {
        await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: InspectorTextSnippet.defaultMaxBytes + 1) else {
                return nil
            }
            return InspectorTextSnippet.extract(
                from: data,
                totalFileSize: fileSize > 0 ? fileSize : nil
            )
        }.value
    }
}
