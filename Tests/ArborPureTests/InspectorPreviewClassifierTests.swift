import Foundation
import Testing
@testable import ArborPure

@Suite("InspectorPreviewClassifier & Snippet Extraction")
struct InspectorPreviewClassifierTests {
    @Test("Classifies folders, packages, images, PDFs, Markdown, source code, text, and binaries")
    func classifiesCommonFileTypes() {
        #expect(InspectorPreviewClassifier.classify(fileName: "src", isDirectory: true, isPackage: false) == .folder)
        #expect(InspectorPreviewClassifier.classify(fileName: "Arbor.app", isDirectory: true, isPackage: true) == .generic)
        #expect(InspectorPreviewClassifier.classify(fileName: "Hero.HEIC", isDirectory: false, isPackage: false) == .image)
        #expect(InspectorPreviewClassifier.classify(fileName: "spec.pdf", isDirectory: false, isPackage: false) == .pdf)
        #expect(InspectorPreviewClassifier.classify(fileName: "README.md", isDirectory: false, isPackage: false) == .markdown)
        #expect(InspectorPreviewClassifier.classify(fileName: "Main.swift", isDirectory: false, isPackage: false) == .code(language: "Swift"))
        #expect(InspectorPreviewClassifier.classify(fileName: "Cargo.toml", isDirectory: false, isPackage: false) == .code(language: "TOML"))
        #expect(InspectorPreviewClassifier.classify(fileName: "LICENSE", isDirectory: false, isPackage: false) == .plainText)
        #expect(InspectorPreviewClassifier.classify(fileName: "app.log", isDirectory: false, isPackage: false) == .plainText)
        #expect(InspectorPreviewClassifier.classify(fileName: "archive.zip", isDirectory: false, isPackage: false) == .generic)
    }

    @Test("Extracts bounded text snippets, handles CRLF and multi-byte UTF-8 truncation, and rejects binaries")
    func extractsSnippetsSafely() {
        let crlf = Data("line 1\r\nline 2\r\nline 3\r\nline 4".utf8)
        let clipped = InspectorTextSnippet.extract(from: crlf, maxLines: 2, maxBytes: 1024)
        #expect(!clipped.isBinary)
        #expect(clipped.isTruncated)
        #expect(clipped.shownLines == 2)
        #expect(clipped.text == "line 1\nline 2")

        // Multi-byte UTF-8 emoji cut right in the middle by maxBytes
        let unicode = Data("Hello 🌍🌍🌍🌍".utf8)
        let cut = InspectorTextSnippet.extract(from: unicode, maxLines: 10, maxBytes: 8)
        #expect(!cut.isBinary)
        #expect(cut.isTruncated)
        #expect(cut.text == "Hello ")

        // Binary payload with NUL byte is rejected cleanly
        let binary = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02])
        let rejected = InspectorTextSnippet.extract(from: binary)
        #expect(rejected.isBinary)
        #expect(rejected.text.isEmpty)
    }

    @Test("Formats pixel dimensions, page counts, and multi-selection breakdowns")
    func formatsMetadata() {
        #expect(InspectorMetadataFormatter.pixelDimensions(width: 1920, height: 1080) == "1920 × 1080 px")
        #expect(InspectorMetadataFormatter.pixelDimensions(width: 0, height: 100) == nil)
        #expect(InspectorMetadataFormatter.pageCount(1) == "1 page")
        #expect(InspectorMetadataFormatter.pageCount(12) == "12 pages")
        #expect(InspectorMetadataFormatter.pageCount(0) == nil)

        #expect(InspectorMetadataFormatter.selectionBreakdown(fileCount: 3, folderCount: 0) == "3 files")
        #expect(InspectorMetadataFormatter.selectionBreakdown(fileCount: 0, folderCount: 1) == "1 folder")
        #expect(InspectorMetadataFormatter.selectionBreakdown(fileCount: 2, folderCount: 1) == "2 files, 1 folder")
    }
}
