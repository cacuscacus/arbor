import Foundation

/// High-level preview strategy for the right-hand Inspector Sidebar.
nonisolated enum InspectorPreviewKind: Equatable, Sendable {
    case folder
    case image
    case pdf
    case markdown
    case code(language: String)
    case plainText
    case generic
}

/// Pure, unit-tested classification of files for instant Inspector previews.
nonisolated enum InspectorPreviewClassifier {
    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "icns", "ico",
    ]

    private static let markdownExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "mdx",
    ]

    private static let plainTextExtensions: Set<String> = [
        "txt", "text", "log", "csv", "tsv", "env", "ini", "cfg", "conf", "properties",
        "gitignore", "gitattributes", "dockerignore", "editorconfig", "npmrc", "nvmrc",
        "rst", "org", "rtf",
    ]

    private static let plainTextFilenames: Set<String> = [
        "readme", "license", "licence", "authors", "contributors", "changelog",
        "notice", "todo", "patents", "copying", "procfile", "brewfile",
    ]

    static func classify(
        fileName: String,
        isDirectory: Bool,
        isPackage: Bool
    ) -> InspectorPreviewKind {
        if isDirectory && !isPackage {
            return .folder
        }
        if isPackage {
            return .generic
        }

        let ext = (fileName as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) {
            return .image
        }
        if ext == "pdf" {
            return .pdf
        }
        if markdownExtensions.contains(ext) {
            return .markdown
        }
        if let lang = SourceLanguage.detect(url: URL(fileURLWithPath: "/\(fileName)")) {
            return .code(language: lang.displayName)
        }
        if plainTextExtensions.contains(ext) || plainTextFilenames.contains(fileName.lowercased()) {
            return .plainText
        }
        return .generic
    }
}

/// Extracted text/code snippet with binary safety and truncation metadata.
nonisolated struct InspectorTextSnippet: Equatable, Sendable {
    let text: String
    let shownLines: Int
    let isTruncated: Bool
    let isBinary: Bool

    static let defaultMaxLines = 60
    static let defaultMaxBytes = 16 * 1024

    /// Decodes a bounded prefix of raw file bytes into a displayable snippet.
    /// Rejects binary payloads (NUL bytes or invalid non-UTF8/non-Latin1 control ratios).
    static func extract(
        from data: Data,
        totalFileSize: UInt64? = nil,
        maxLines: Int = defaultMaxLines,
        maxBytes: Int = defaultMaxBytes
    ) -> InspectorTextSnippet {
        let prefix = data.prefix(maxBytes)
        // Fast NUL-byte check on first 4 KB catches binaries immediately.
        if prefix.prefix(4096).contains(0) {
            return InspectorTextSnippet(text: "", shownLines: 0, isTruncated: false, isBinary: true)
        }

        let decoded: String
        if let utf8 = String(data: prefix, encoding: .utf8) {
            decoded = utf8
        } else if let trimmed = trimIncompleteUTF8Tail(prefix),
                  let utf8 = String(data: trimmed, encoding: .utf8)
        {
            decoded = utf8
        } else {
            return InspectorTextSnippet(text: "", shownLines: 0, isTruncated: false, isBinary: true)
        }

        let normalized = decoded
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let allLines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let clippedByLines = allLines.count > maxLines
        let clippedByBytes = data.count > maxBytes || (totalFileSize.map { $0 > UInt64(maxBytes) } ?? false)

        let keptLines = clippedByLines ? Array(allLines.prefix(maxLines)) : allLines
        let text = keptLines.joined(separator: "\n")
        return InspectorTextSnippet(
            text: text,
            shownLines: keptLines.count,
            isTruncated: clippedByLines || clippedByBytes,
            isBinary: false
        )
    }

    private static func trimIncompleteUTF8Tail(_ data: Data) -> Data? {
        guard data.count > 1 else { return nil }
        // Trim up to 3 trailing bytes in case `maxBytes` cut a multi-byte UTF-8 scalar.
        for drop in 1...min(3, data.count - 1) {
            let candidate = data.dropLast(drop)
            if String(data: candidate, encoding: .utf8) != nil {
                return candidate
            }
        }
        return nil
    }
}

/// Pure formatting helpers for Inspector metadata badges & multi-selection summaries.
nonisolated enum InspectorMetadataFormatter {
    static func pixelDimensions(width: Int, height: Int) -> String? {
        guard width > 0, height > 0 else { return nil }
        return "\(width) × \(height) px"
    }

    static func pageCount(_ pages: Int) -> String? {
        guard pages > 0 else { return nil }
        return pages == 1 ? "1 page" : "\(pages) pages"
    }

    static func selectionBreakdown(fileCount: Int, folderCount: Int) -> String {
        switch (fileCount, folderCount) {
        case (0, 0):
            return "No items"
        case (let files, 0):
            return files == 1 ? "1 file" : "\(files) files"
        case (0, let folders):
            return folders == 1 ? "1 folder" : "\(folders) folders"
        case (let files, let folders):
            let f = files == 1 ? "1 file" : "\(files) files"
            let d = folders == 1 ? "1 folder" : "\(folders) folders"
            return "\(f), \(d)"
        }
    }
}
