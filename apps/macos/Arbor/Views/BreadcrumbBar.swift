import SwiftUI
import UniformTypeIdentifiers

/// Finder-style path breadcrumbs shown under the file listing.
///
/// Each crumb navigates on click and accepts file drops (via
/// `FolderDropDelegate`). The drop target covers the crumb *and* the chevron
/// leading up to it, so the gaps in the bar are not dead zones — dropping on a
/// separator moves into the folder on its right, like Finder.
struct BreadcrumbBar: View {
    let directory: ItemRef
    var dragState: FileDragState = FileDragState()
    var statusSummary: String? = nil
    var gitSnapshot: GitRepoSnapshot? = nil
    var onNavigate: (ItemRef) -> Void
    var onTransfer: (([ItemRef], ItemRef, FileTransferOperation) -> Void)? = nil
    var onRefreshGit: (() -> Void)? = nil

    @State private var targetedIndex: Int?
    @State private var copiedBranchFlash = false

    private var crumbs: [(name: String, item: ItemRef)] {
        var result: [(String, ItemRef)] = []
        var current = directory
        let location = FileProviderRegistry.shared.location(containing: directory)

        while true {
            let name: String
            if current == location?.root {
                name = location?.displayName ?? current.name
            } else if current.path == "/" {
                name = current.volumeID.rawValue.hasPrefix("local:") ? "Macintosh HD" : "/"
            } else {
                name = current.name
            }
            result.append((name, current))
            if current == location?.root { break }
            guard let parent = current.parent else { break }
            current = parent
        }
        return result.reversed()
    }

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                        HStack(spacing: 4) {
                            Button {
                                onNavigate(crumb.item)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(nsImage: FileIcon.image(for: crumb.item, size: 14))
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 14, height: 14)
                                    Text(crumb.name)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(index == crumbs.count - 1 ? .primary : .secondary)
                            .help(crumb.item.path)

                            // The separator belongs to the crumb on its left: dropping
                            // on it moves up into that ancestor, which is what the
                            // gesture means when you drag from a deep folder.
                            if index < crumbs.count - 1 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 3)
                        .frame(height: 22)
                        .contentShape(Rectangle())
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(
                                    targetedIndex == index
                                        ? Color.accentColor.opacity(0.2)
                                        : Color.clear
                                )
                        }
                        .onDrop(
                            of: [.fileURL, FileDragPayload.arborItemUTType],
                            delegate: crumbDropDelegate(crumb: crumb, index: index)
                        )
                    }
                }
                .padding(.leading, 8)
                .padding(.vertical, 3)
            }

            if let gitSnapshot {
                gitBranchPill(gitSnapshot)
            }

            if let statusSummary, !statusSummary.isEmpty {
                Text(statusSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .focusEffectDisabled()
        .onChange(of: dragState.items) { _, items in
            if items.isEmpty { targetedIndex = nil }
        }
    }

    private func gitBranchPill(_ snapshot: GitRepoSnapshot) -> some View {
        Button {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(snapshot.branchName, forType: .string)
            copiedBranchFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                copiedBranchFlash = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(snapshot.isDirty ? Color.orange : Color.secondary)

                Text(copiedBranchFlash ? "Copied" : snapshot.branchName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !copiedBranchFlash {
                    if snapshot.isDirty {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 5, height: 5)
                    }
                    if snapshot.ahead > 0 {
                        Text("↑\(snapshot.ahead)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if snapshot.behind > 0 {
                        Text("↓\(snapshot.behind)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            }
        }
        .buttonStyle(.plain)
        .help("\(snapshot.summaryTooltip) — Click to copy branch name")
        .contextMenu {
            Button("Copy Branch Name") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(snapshot.branchName, forType: .string)
            }
            if let onRefreshGit {
                Button("Refresh Git Status", action: onRefreshGit)
            }
        }
    }

    private func crumbDropDelegate(
        crumb: (name: String, item: ItemRef),
        index: Int
    ) -> FolderDropDelegate {
        FolderDropDelegate(
            destination: crumb.item,
            dragState: dragState,
            isTargeted: Binding(
                get: { targetedIndex == index },
                set: { isTargeted in
                    if isTargeted {
                        targetedIndex = index
                    } else if targetedIndex == index {
                        targetedIndex = nil
                    }
                }
            ),
            onTransfer: { items, destination, operation in
                onTransfer?(items, destination, operation)
            }
        )
    }
}
