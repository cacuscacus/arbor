import Foundation

/// Provider-neutral file transfer, shared by the browser's own drops,
/// clipboard paste/move, and drops onto the sidebar's favorite folders.
enum FileTransferService {
    struct ProgressUpdate: Sendable {
        let completedItems: Int
        let totalItems: Int
        let currentItemName: String?
        let completedBytes: Int64?
        let totalBytes: Int64?
    }

    struct Outcome {
        var transferred: [(from: ItemRef, to: ItemRef)] = []
        var failures: [(item: ItemRef, error: Error)] = []
        var wasCancelled: Bool = false

        var isEmpty: Bool { transferred.isEmpty && failures.isEmpty }
    }

    private nonisolated static let chunkedCopyByteThreshold: Int64 = 4 * 1024 * 1024
    private nonisolated static let chunkBufferSize = 1024 * 1024
    private nonisolated static let maxRecursiveDepth = 64

    /// Runs `transfer` wrapped in a cancellable `Task` wired into
    /// `TransferProgressStore.shared` so slow local copies and SFTP jobs display
    /// a floating progress HUD with a Cancel button.
    @MainActor
    static func trackedTransfer(
        _ sources: [ItemRef],
        into destination: ItemRef,
        operation: FileTransferOperation
    ) async -> Outcome {
        let actionable = actionableSources(sources, destination: destination, operation: operation)
        guard !actionable.isEmpty else { return Outcome() }

        let route = dominantRoute(for: actionable, destination: destination)
        let verb = route.progressVerb(isCopy: operation == .copy)
        let title: String
        if actionable.count == 1, let only = actionable.first {
            title = "\(verb) “\(only.name)”"
        } else {
            title = "\(verb) \(actionable.count) items to \(destination.name)"
        }

        let estimatedBytes = estimateProgressBytes(
            for: actionable,
            destination: destination,
            operation: operation,
            route: route
        )
        let box = TransferTaskBox()
        let jobID = TransferProgressStore.shared.beginJob(
            title: title,
            operation: operation,
            totalItems: actionable.count,
            totalBytes: estimatedBytes
        ) {
            box.cancel()
        }

        let task = Task<Outcome, Never> {
            await transfer(
                actionable,
                into: destination,
                operation: operation
            ) { update in
                Task { @MainActor in
                    TransferProgressStore.shared.updateJob(
                        jobID,
                        completedItems: update.completedItems,
                        currentItemName: update.currentItemName,
                        completedBytes: update.completedBytes,
                        totalBytes: update.totalBytes
                    )
                }
            }
        }
        box.set(task)

        let outcome = await task.value
        TransferProgressStore.shared.finishJob(jobID)
        return outcome
    }

    /// Moves/copies `sources` into `destination`, skipping no-ops.
    ///
    /// Same-folder moves and moves onto themselves are skipped rather than
    /// reported as failures; everything else surfaces per item so callers can
    /// list what worked and what did not. Respects `Task.isCancelled`.
    static func transfer(
        _ sources: [ItemRef],
        into destination: ItemRef,
        operation: FileTransferOperation,
        onProgress: (@Sendable (ProgressUpdate) -> Void)? = nil
    ) async -> Outcome {
        var outcome = Outcome()
        let actionable = actionableSources(sources, destination: destination, operation: operation)
        guard !actionable.isEmpty else { return outcome }

        let destinationProvider: FileProvider
        do {
            destinationProvider = try FileProviderRegistry.shared.provider(for: destination)
        } catch {
            outcome.failures = actionable.map { ($0, error) }
            return outcome
        }

        let totalItems = actionable.count
        let route = dominantRoute(for: actionable, destination: destination)
        let totalBytes = estimateProgressBytes(
            for: actionable,
            destination: destination,
            operation: operation,
            route: route
        )
        var completedBytes: Int64 = 0

        for (index, source) in actionable.enumerated() {
            if Task.isCancelled {
                outcome.wasCancelled = true
                break
            }

            onProgress?(ProgressUpdate(
                completedItems: index,
                totalItems: totalItems,
                currentItemName: source.name,
                completedBytes: totalBytes != nil ? completedBytes : nil,
                totalBytes: totalBytes
            ))

            do {
                let sourceProvider = try FileProviderRegistry.shared.provider(for: source)
                let itemRoute = CrossLocationTransferRoute.classify(
                    sourceIsLocal: sourceProvider.kind == .local,
                    destinationIsLocal: destinationProvider.kind == .local,
                    sameVolume: source.volumeID == destination.volumeID
                )

                let receipt: FileProviderTransferReceipt
                switch itemRoute {
                case .localToRemote:
                    guard let sshDest = destinationProvider as? SSHFileProvider else {
                        throw FileProviderError.unsupportedCapability("remote upload")
                    }
                    let uploaded = try await uploadLocalItem(
                        source,
                        into: destination,
                        destinationProvider: sshDest,
                        sourceProvider: sourceProvider,
                        operation: operation,
                        baseBytes: completedBytes,
                        totalBytes: totalBytes,
                        itemIndex: index,
                        totalItems: totalItems,
                        onProgress: onProgress
                    )
                    receipt = uploaded.receipt
                    completedBytes += uploaded.bytes

                case .remoteToLocal:
                    guard let sshSource = sourceProvider as? SSHFileProvider else {
                        throw FileProviderError.unsupportedCapability("remote download")
                    }
                    let downloaded = try await downloadRemoteItem(
                        source,
                        from: sshSource,
                        intoLocalDirectory: destination,
                        operation: operation,
                        baseBytes: completedBytes,
                        totalBytes: totalBytes,
                        itemIndex: index,
                        totalItems: totalItems,
                        onProgress: onProgress
                    )
                    receipt = downloaded.receipt
                    completedBytes += downloaded.bytes

                case .remoteToRemote(let sameVolume):
                    if sameVolume && operation == .move {
                        receipt = try await destinationProvider.transfer(
                            source,
                            into: destination,
                            operation: .move
                        )
                    } else {
                        guard let sshSource = sourceProvider as? SSHFileProvider,
                              let sshDest = destinationProvider as? SSHFileProvider
                        else {
                            throw FileProviderError.unsupportedCapability("remote relay transfer")
                        }
                        let relayed = try await relayRemoteItem(
                            source,
                            from: sshSource,
                            into: destination,
                            destinationProvider: sshDest,
                            operation: operation,
                            itemIndex: index,
                            totalItems: totalItems,
                            onProgress: onProgress
                        )
                        receipt = relayed.receipt
                        completedBytes += relayed.bytes
                    }

                case .sameVolume, .localToLocalCrossVolume:
                    if let chunked = try await tryCrossVolumeChunkedCopy(
                        source: source,
                        destination: destination,
                        operation: operation,
                        baseBytes: completedBytes,
                        totalBytes: totalBytes,
                        itemIndex: index,
                        totalItems: totalItems,
                        onProgress: onProgress
                    ) {
                        receipt = chunked.receipt
                        completedBytes += chunked.copiedBytes
                    } else {
                        receipt = try await destinationProvider.transfer(
                            source,
                            into: destination,
                            operation: operation.providerOperation
                        )
                        if totalBytes != nil,
                           let url = source.localURL,
                           let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                           values.isRegularFile == true,
                           let size = values.fileSize
                        {
                            completedBytes += Int64(size)
                        }
                    }
                }
                outcome.transferred.append((receipt.from, receipt.to))
            } catch is CancellationError {
                outcome.wasCancelled = true
                break
            } catch {
                if Task.isCancelled {
                    outcome.wasCancelled = true
                    break
                }
                outcome.failures.append((source, error))
            }

            onProgress?(ProgressUpdate(
                completedItems: index + 1,
                totalItems: totalItems,
                currentItemName: source.name,
                completedBytes: totalBytes != nil ? completedBytes : nil,
                totalBytes: totalBytes
            ))
        }
        return outcome
    }

    private static func dominantRoute(
        for sources: [ItemRef],
        destination: ItemRef
    ) -> CrossLocationTransferRoute {
        let destLocal = destination.localURL != nil
        guard let first = sources.first else {
            return .sameVolume
        }
        return CrossLocationTransferRoute.classify(
            sourceIsLocal: first.localURL != nil,
            destinationIsLocal: destLocal,
            sameVolume: first.volumeID == destination.volumeID
        )
    }

    /// Estimates total byte size for progress reporting:
    /// - Local→Local cross-volume large regular files
    /// - Local→Remote uploads of regular files
    private static func estimateProgressBytes(
        for sources: [ItemRef],
        destination: ItemRef,
        operation: FileTransferOperation,
        route: CrossLocationTransferRoute
    ) -> Int64? {
        if route == .localToRemote {
            var total: Int64 = 0
            for source in sources {
                guard let url = source.localURL,
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      let size = values.fileSize
                else { return nil }
                total += Int64(size)
            }
            return total > 0 ? total : nil
        }
        return estimateLocalRegularBytes(for: sources, destination: destination, operation: operation)
    }

    // MARK: - Cross-location SFTP transfers (Local <-> SSH, SSH <-> SSH)

    /// Uploads a local file or recursive directory tree into `destination` on an SSH host.
    /// For `.move`, verifies the remote destination before deleting the local source.
    private static func uploadLocalItem(
        _ source: ItemRef,
        into destination: ItemRef,
        destinationProvider: SSHFileProvider,
        sourceProvider: FileProvider,
        operation: FileTransferOperation,
        baseBytes: Int64,
        totalBytes: Int64?,
        itemIndex: Int,
        totalItems: Int,
        onProgress: (@Sendable (ProgressUpdate) -> Void)?
    ) async throws -> (receipt: FileProviderTransferReceipt, bytes: Int64) {
        guard let localURL = source.localURL else {
            throw FileProviderError.unsupportedCapability("local source path")
        }
        let targetItem = try await destinationProvider.uniqueDestination(
            in: destination,
            preferredName: source.name
        )

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localURL.path, isDirectory: &isDir) else {
            throw FileProviderError.itemNotFound(source)
        }

        let uploadedBytes: Int64
        if isDir.boolValue {
            uploadedBytes = try await uploadLocalDirectory(
                localURL,
                to: targetItem,
                destinationProvider: destinationProvider,
                depth: 0,
                baseBytes: baseBytes,
                totalBytes: totalBytes,
                itemIndex: itemIndex,
                totalItems: totalItems,
                onProgress: onProgress
            )
            // Verify destination directory exists before deleting source on Move.
            _ = try await destinationProvider.entry(at: targetItem)
        } else {
            let expectedSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            let permissions = localPOSIXMode(at: localURL)
            let bytes = try await destinationProvider.uploadFile(
                fromLocalURL: localURL,
                to: targetItem,
                permissions: permissions
            )
            uploadedBytes = Int64(bytes)

            if operation == .move {
                let remoteEntry = try await destinationProvider.entry(at: targetItem)
                if let expectedSize, Int64(remoteEntry.size) != expectedSize {
                    throw FileProviderError.operationFailed(
                        item: targetItem,
                        message: "Uploaded size verification failed (\(remoteEntry.size) vs \(expectedSize) bytes); source kept intact."
                    )
                }
            }
        }

        if operation == .move {
            try Task.checkCancellation()
            try await sourceProvider.remove(source)
        }

        return (FileProviderTransferReceipt(from: source, to: targetItem), uploadedBytes)
    }

    private static func uploadLocalDirectory(
        _ localDir: URL,
        to remoteDir: ItemRef,
        destinationProvider: SSHFileProvider,
        depth: Int,
        baseBytes: Int64,
        totalBytes: Int64?,
        itemIndex: Int,
        totalItems: Int,
        onProgress: (@Sendable (ProgressUpdate) -> Void)?
    ) async throws -> Int64 {
        guard depth <= maxRecursiveDepth else {
            throw FileProviderError.operationFailed(
                item: remoteDir,
                message: "Directory nesting exceeds \(maxRecursiveDepth) levels."
            )
        }
        try Task.checkCancellation()
        _ = try await destinationProvider.createDirectory(at: remoteDir, createParentDirectories: false)

        let children = try FileManager.default.contentsOfDirectory(
            at: localDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        )

        var transferred: Int64 = 0
        for childURL in children {
            try Task.checkCancellation()
            let values = try childURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                // Skip symlinks during recursive uploads to avoid loops / escaping local tree.
                continue
            }
            let childRemote = remoteDir.appending(component: childURL.lastPathComponent)
            onProgress?(ProgressUpdate(
                completedItems: itemIndex,
                totalItems: totalItems,
                currentItemName: childURL.lastPathComponent,
                completedBytes: totalBytes != nil ? baseBytes + transferred : nil,
                totalBytes: totalBytes
            ))

            if values.isDirectory == true {
                transferred += try await uploadLocalDirectory(
                    childURL,
                    to: childRemote,
                    destinationProvider: destinationProvider,
                    depth: depth + 1,
                    baseBytes: baseBytes + transferred,
                    totalBytes: totalBytes,
                    itemIndex: itemIndex,
                    totalItems: totalItems,
                    onProgress: onProgress
                )
            } else {
                let bytes = try await destinationProvider.uploadFile(
                    fromLocalURL: childURL,
                    to: childRemote,
                    permissions: localPOSIXMode(at: childURL)
                )
                transferred += Int64(bytes)
            }
        }
        return transferred
    }

    /// Downloads a remote SSH file or recursive directory tree into a local directory.
    /// For `.move`, verifies the local destination before deleting the remote source.
    private static func downloadRemoteItem(
        _ source: ItemRef,
        from sourceProvider: SSHFileProvider,
        intoLocalDirectory destination: ItemRef,
        operation: FileTransferOperation,
        baseBytes: Int64,
        totalBytes: Int64?,
        itemIndex: Int,
        totalItems: Int,
        onProgress: (@Sendable (ProgressUpdate) -> Void)?
    ) async throws -> (receipt: FileProviderTransferReceipt, bytes: Int64) {
        guard let localDestDir = destination.localURL else {
            throw FileProviderError.unsupportedCapability("local destination path")
        }
        let sourceEntry = try await sourceProvider.entry(at: source)
        let targetURL = uniqueLocalDestination(in: localDestDir, preferredName: source.name)
        let targetItem = LocalFileLocation.item(for: targetURL)

        let downloadedBytes: Int64
        if sourceEntry.isDirectory {
            downloadedBytes = try await downloadRemoteDirectory(
                source,
                from: sourceProvider,
                toLocalURL: targetURL,
                depth: 0,
                baseBytes: baseBytes,
                totalBytes: totalBytes,
                itemIndex: itemIndex,
                totalItems: totalItems,
                onProgress: onProgress
            )
            guard FileManager.default.fileExists(atPath: targetURL.path) else {
                throw FileProviderError.operationFailed(
                    item: targetItem,
                    message: "Downloaded folder verification failed; remote source kept intact."
                )
            }
        } else {
            let bytes = try await sourceProvider.downloadFile(
                from: source,
                toLocalURL: targetURL
            )
            downloadedBytes = Int64(bytes)

            if operation == .move {
                let attrs = try FileManager.default.attributesOfItem(atPath: targetURL.path)
                let localSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                if sourceEntry.size > 0 && localSize != sourceEntry.size {
                    throw FileProviderError.operationFailed(
                        item: targetItem,
                        message: "Downloaded size verification failed (\(localSize) vs \(sourceEntry.size) bytes); remote source kept intact."
                    )
                }
            }
        }

        if operation == .move {
            try Task.checkCancellation()
            try await sourceProvider.remove(source)
        }

        return (FileProviderTransferReceipt(from: source, to: targetItem), downloadedBytes)
    }

    private static func downloadRemoteDirectory(
        _ remoteDir: ItemRef,
        from sourceProvider: SSHFileProvider,
        toLocalURL localDir: URL,
        depth: Int,
        baseBytes: Int64,
        totalBytes: Int64?,
        itemIndex: Int,
        totalItems: Int,
        onProgress: (@Sendable (ProgressUpdate) -> Void)?
    ) async throws -> Int64 {
        guard depth <= maxRecursiveDepth else {
            throw FileProviderError.operationFailed(
                item: remoteDir,
                message: "Directory nesting exceeds \(maxRecursiveDepth) levels."
            )
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        let children = try await sourceProvider.list(
            directory: remoteDir,
            options: FileProviderListingOptions(showHiddenFiles: true)
        )

        var transferred: Int64 = 0
        for child in children {
            try Task.checkCancellation()
            if child.kind == "Symbolic Link" {
                continue
            }
            let childLocalURL = localDir.appendingPathComponent(child.name)
            onProgress?(ProgressUpdate(
                completedItems: itemIndex,
                totalItems: totalItems,
                currentItemName: child.name,
                completedBytes: totalBytes != nil ? baseBytes + transferred : nil,
                totalBytes: totalBytes
            ))

            if child.isDirectory {
                transferred += try await downloadRemoteDirectory(
                    child.id,
                    from: sourceProvider,
                    toLocalURL: childLocalURL,
                    depth: depth + 1,
                    baseBytes: baseBytes + transferred,
                    totalBytes: totalBytes,
                    itemIndex: itemIndex,
                    totalItems: totalItems,
                    onProgress: onProgress
                )
            } else {
                let bytes = try await sourceProvider.downloadFile(
                    from: child.id,
                    toLocalURL: childLocalURL
                )
                transferred += Int64(bytes)
            }
        }
        return transferred
    }

    /// Relays an SSH item to another SSH destination (cross-host copy/move or same-host copy)
    /// through an isolated `0700` temporary staging folder that is always cleaned up on exit.
    private static func relayRemoteItem(
        _ source: ItemRef,
        from sourceProvider: SSHFileProvider,
        into destination: ItemRef,
        destinationProvider: SSHFileProvider,
        operation: FileTransferOperation,
        itemIndex: Int,
        totalItems: Int,
        onProgress: (@Sendable (ProgressUpdate) -> Void)?
    ) async throws -> (receipt: FileProviderTransferReceipt, bytes: Int64) {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("arbor-relay-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(
            at: stagingDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? fm.removeItem(at: stagingDir) }

        let stagingRef = LocalFileLocation.item(for: stagingDir)
        let downloaded = try await downloadRemoteItem(
            source,
            from: sourceProvider,
            intoLocalDirectory: stagingRef,
            operation: .copy,
            baseBytes: 0,
            totalBytes: nil,
            itemIndex: itemIndex,
            totalItems: totalItems,
            onProgress: onProgress
        )

        let localStagingProvider = LocalFileProvider()
        let uploaded = try await uploadLocalItem(
            downloaded.receipt.to,
            into: destination,
            destinationProvider: destinationProvider,
            sourceProvider: localStagingProvider,
            operation: .copy,
            baseBytes: 0,
            totalBytes: nil,
            itemIndex: itemIndex,
            totalItems: totalItems,
            onProgress: onProgress
        )

        if operation == .move {
            try Task.checkCancellation()
            _ = try await destinationProvider.entry(at: uploaded.receipt.to)
            try await sourceProvider.remove(source)
        }

        return (FileProviderTransferReceipt(from: source, to: uploaded.receipt.to), uploaded.bytes)
    }

    private static func localPOSIXMode(at url: URL) -> UInt32? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mode = attrs[.posixPermissions] as? NSNumber
        else { return nil }
        return mode.uint32Value
    }

    private static func uniqueLocalDestination(in directory: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let initial = directory.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: initial.path) {
            return initial
        }
        let ns = preferredName as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? preferredName : ns.deletingPathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private static func actionableSources(
        _ sources: [ItemRef],
        destination: ItemRef,
        operation: FileTransferOperation
    ) -> [ItemRef] {
        sources.filter { source in
            if source == destination { return false }
            if operation == .move, source.parent == destination { return false }
            return true
        }
    }

    /// Estimates total byte size only when copying regular local files across
    /// volumes (same-volume APFS copies use near-instant copy-on-write clones).
    private static func estimateLocalRegularBytes(
        for sources: [ItemRef],
        destination: ItemRef,
        operation: FileTransferOperation
    ) -> Int64? {
        guard operation == .copy, let destURL = destination.localURL else { return nil }
        let destVolume = (try? destURL.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        var total: Int64 = 0
        var hasLargeCrossVolume = false
        for source in sources {
            guard let url = source.localURL,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .volumeIdentifierKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { return nil }
            total += Int64(size)
            let srcVolume = values.volumeIdentifier as? NSObject
            if let destVolume, let srcVolume, !destVolume.isEqual(srcVolume), Int64(size) >= chunkedCopyByteThreshold {
                hasLargeCrossVolume = true
            }
        }
        return hasLargeCrossVolume ? total : nil
    }

    /// Streams cross-volume copies of large regular local files (>= 4 MB) in
    /// 1 MB chunks so progress updates live and Cancel aborts immediately with
    /// partial-file cleanup. Same-volume copies stay on `FileManager.copyItem`
    /// to preserve instant APFS copy-on-write cloning.
    private static func tryCrossVolumeChunkedCopy(
        source: ItemRef,
        destination: ItemRef,
        operation: FileTransferOperation,
        baseBytes: Int64,
        totalBytes: Int64?,
        itemIndex: Int,
        totalItems: Int,
        onProgress: (@Sendable (ProgressUpdate) -> Void)?
    ) async throws -> (receipt: FileProviderTransferReceipt, copiedBytes: Int64)? {
        guard operation == .copy,
              let sourceURL = source.localURL,
              let destDirURL = destination.localURL
        else { return nil }

        let srcValues = try? sourceURL.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .volumeIdentifierKey,
        ])
        guard srcValues?.isRegularFile == true,
              srcValues?.isSymbolicLink != true,
              let fileSize = srcValues?.fileSize,
              Int64(fileSize) >= chunkedCopyByteThreshold
        else { return nil }

        let destValues = try? destDirURL.resourceValues(forKeys: [.volumeIdentifierKey])
        if let sVol = srcValues?.volumeIdentifier as? NSObject,
           let dVol = destValues?.volumeIdentifier as? NSObject,
           sVol.isEqual(dVol)
        {
            // Same APFS volume: let FileManager.copyItem perform an instant clone.
            return nil
        }

        let targetURL = uniqueCopyDestination(in: destDirURL, sourceURL: sourceURL)
        let targetItem = ItemRef(volumeID: destination.volumeID, path: targetURL.path)

        let copiedBytes: Int64 = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let reader = try FileHandle(forReadingFrom: sourceURL)
            defer { try? reader.close() }

            guard fm.createFile(atPath: targetURL.path, contents: nil, attributes: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }

            do {
                let writer = try FileHandle(forWritingTo: targetURL)
                defer { try? writer.close() }

                var written: Int64 = 0
                var lastEmit = Date.distantPast
                while true {
                    try Task.checkCancellation()
                    guard let chunk = try reader.read(upToCount: chunkBufferSize), !chunk.isEmpty else {
                        break
                    }
                    try writer.write(contentsOf: chunk)
                    written += Int64(chunk.count)

                    let now = Date()
                    if let onProgress, now.timeIntervalSince(lastEmit) >= 0.08 {
                        lastEmit = now
                        onProgress(ProgressUpdate(
                            completedItems: itemIndex,
                            totalItems: totalItems,
                            currentItemName: source.name,
                            completedBytes: baseBytes + written,
                            totalBytes: totalBytes
                        ))
                    }
                }

                // Preserve POSIX permissions and modification date.
                if let attrs = try? fm.attributesOfItem(atPath: sourceURL.path) {
                    var preserved: [FileAttributeKey: Any] = [:]
                    if let perms = attrs[.posixPermissions] { preserved[.posixPermissions] = perms }
                    if let mod = attrs[.modificationDate] { preserved[.modificationDate] = mod }
                    if let created = attrs[.creationDate] { preserved[.creationDate] = created }
                    if !preserved.isEmpty {
                        try? fm.setAttributes(preserved, ofItemAtPath: targetURL.path)
                    }
                }
                return written
            } catch {
                // Remove partial target file on cancellation or write failure.
                try? fm.removeItem(at: targetURL)
                throw error
            }
        }.value

        return (FileProviderTransferReceipt(from: source, to: targetItem), copiedBytes)
    }

    private static func uniqueCopyDestination(in directory: URL, sourceURL: URL) -> URL {
        let fm = FileManager.default
        let name = sourceURL.lastPathComponent
        let initial = directory.appendingPathComponent(name)
        if !fm.fileExists(atPath: initial.path) {
            return initial
        }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    /// Folders whose listings can be stale after `outcome`.
    static func affectedFolders(
        for outcome: Outcome,
        destination: ItemRef,
        operation: FileTransferOperation
    ) -> [ItemRef] {
        var folders = [destination]
        if operation == .move {
            folders.append(contentsOf: outcome.transferred.compactMap(\.from.parent))
        }
        return Array(Set(folders))
    }

    /// Human-readable failure summary, or nil when everything succeeded.
    static func failureMessage(for outcome: Outcome, operation: FileTransferOperation) -> String? {
        guard !outcome.failures.isEmpty else { return nil }
        let names = outcome.failures.map(\.item.name).joined(separator: ", ")
        let verb = operation == .move ? "move" : "copy"
        let verbPast = operation == .move ? "moved" : "copied"
        return outcome.transferred.isEmpty
            ? "Could not \(verb): \(names)"
            : "Some items could not be \(verbPast): \(names)"
    }
}

@MainActor
private final class TransferTaskBox {
    private var task: Task<FileTransferService.Outcome, Never>?
    private var cancelledEarly = false

    func set(_ task: Task<FileTransferService.Outcome, Never>) {
        self.task = task
        if cancelledEarly {
            task.cancel()
        }
    }

    func cancel() {
        cancelledEarly = true
        task?.cancel()
    }
}
