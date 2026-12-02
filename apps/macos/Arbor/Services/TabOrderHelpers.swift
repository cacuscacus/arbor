import Foundation

/// What a drop on the floating tab strip should do.
nonisolated enum TabBarDropDecision: Equatable, Sendable {
    /// Reorder an existing tab that is being dragged.
    case reorderTabs
    /// Open dropped folder(s) as new tabs.
    case openFoldersInNewTabs
    /// Ignore the drop (files that are not folders, empty payload, etc.).
    case ignore
}

/// Routing rule for the tab strip: folder URLs / Arbor folder refs → new tabs
/// (wins over a stale in-process tab-drag flag); otherwise a live tab drag
/// reorders; anything else → ignore.
nonisolated enum TabBarDropRouting {
    static func decision(isDraggingTab: Bool, carriesFolder: Bool) -> TabBarDropDecision {
        if carriesFolder { return .openFoldersInNewTabs }
        if isDraggingTab { return .reorderTabs }
        return .ignore
    }
}

/// Pure reorder helpers for the floating tab strip.
nonisolated enum TabOrderHelpers {
    /// Moves `movingID` so it sits immediately before `beforeID`.
    /// When `beforeID` is `nil`, the tab is appended at the end.
    static func reordered<ID: Equatable>(
        _ ids: [ID],
        moving movingID: ID,
        before beforeID: ID?
    ) -> [ID] {
        guard ids.contains(where: { $0 == movingID }) else { return ids }
        // Dropping a tab onto itself is a no-op (beforeID is gone after removal).
        if let beforeID, beforeID == movingID { return ids }

        var result = ids
        result.removeAll { $0 == movingID }

        if let beforeID, let to = result.firstIndex(of: beforeID) {
            result.insert(movingID, at: to)
        } else {
            result.append(movingID)
        }
        return result
    }

    /// Moves the element at `fromIndex` so it lands at `toIndex` in the final array
    /// (`toIndex` is clamped to `0...count` measured before removal).
    static func moveIndex(from fromIndex: Int, to toIndex: Int, count: Int) -> (from: Int, insertAt: Int)? {
        guard count > 0,
              fromIndex >= 0, fromIndex < count,
              toIndex >= 0, toIndex <= count,
              fromIndex != toIndex,
              !(toIndex == fromIndex + 1) // no-op slide onto own trailing edge
        else { return nil }

        let itemRemoved = fromIndex
        var insertAt = toIndex
        if itemRemoved < toIndex {
            insertAt = toIndex - 1
        }
        guard insertAt != itemRemoved else { return nil }
        return (itemRemoved, insertAt)
    }

    /// Applies `moveIndex` to a copy of `items`.
    static func movingItem<T>(in items: [T], from fromIndex: Int, to toIndex: Int) -> [T] {
        guard let move = moveIndex(from: fromIndex, to: toIndex, count: items.count) else {
            return items
        }
        var result = items
        let item = result.remove(at: move.from)
        result.insert(item, at: move.insertAt)
        return result
    }
}
