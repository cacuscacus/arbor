import AppKit
import UniformTypeIdentifiers

/// Builds the drag payload for files.
///
/// SwiftUI's `TableRow.itemProvider` / `onDrag` asks each row for its own
/// provider and turns every returned provider into one `NSDraggingItem`, so a
/// provider must describe **exactly one file**. Registering several URLs on a
/// single provider silently keeps only one (`NSItemProvider` stores one object
/// per type) — the bug that made multi-file drags deliver the same file over
/// and over.
///
/// `suggestedName` is what browsers use to name dropped files; without it
/// WebKit invents a generic name.
nonisolated enum FileDragPayload {
    static let arborItemPasteboardType = NSPasteboard.PasteboardType(ArborDragItemRecord.typeIdentifier)
    static let arborItemUTType = UTType(ArborDragItemRecord.typeIdentifier)
        ?? UTType(exportedAs: ArborDragItemRecord.typeIdentifier, conformingTo: .data)

    /// One provider describing `url` as a file, with its name attached.
    ///
    /// Deliberately registers the URL only (like Finder): offering the file's
    /// *contents* as an extra representation makes WebKit drop handlers build
    /// a `File` from that data and lose the name.
    static func provider(for url: URL) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.lastPathComponent
        return provider
    }

    /// One provider for a remote (non-local) Arbor `ItemRef` so dragging across
    /// split panes, tabs, and sidebar folders works without fabricating a file URL.
    static func provider(forRemoteRecord record: ArborDragItemRecord, name: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        if let encoded = ArborDragItemRecord.encode(record) {
            provider.registerDataRepresentation(
                forTypeIdentifier: ArborDragItemRecord.typeIdentifier,
                visibility: .ownProcess
            ) { completion in
                completion(encoded, nil)
                return nil
            }
        }
        return provider
    }

    /// Provider per URL, preserving order. `providers(for:) == []` for no URLs.
    static func providers(for urls: [URL]) -> [NSItemProvider] {
        urls.map(provider(for:))
    }

    /// Pasteboard payload for one file: the file URL plus the legacy
    /// filename list older drop targets still read.
    static func pasteboardItem(for url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setPropertyList(
            [url.path],
            forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")
        )
        return item
    }

    /// Pasteboard payload for one remote Arbor item (in-process cross-pane/tab drops).
    static func pasteboardItem(forRemoteRecord record: ArborDragItemRecord) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let encoded = ArborDragItemRecord.encode(record) {
            item.setData(encoded, forType: arborItemPasteboardType)
        }
        return item
    }

    /// Pasteboard items for an AppKit dragging session (icon view): one per
    /// file, never one item carrying a list.
    static func draggingItems(
        for urls: [URL],
        frame: NSRect,
        contents: NSImage?
    ) -> [NSDraggingItem] {
        urls.map { url in
            let item = NSDraggingItem(pasteboardWriter: pasteboardItem(for: url))
            item.setDraggingFrame(frame, contents: contents)
            return item
        }
    }

    /// Pasteboard items for an AppKit dragging session of remote Arbor items.
    static func draggingItems(
        forRemoteRecords records: [ArborDragItemRecord],
        frame: NSRect,
        contents: NSImage?
    ) -> [NSDraggingItem] {
        records.map { record in
            let item = NSDraggingItem(pasteboardWriter: pasteboardItem(forRemoteRecord: record))
            item.setDraggingFrame(frame, contents: contents)
            return item
        }
    }
}
