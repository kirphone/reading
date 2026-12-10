import CoreGraphics
import DjVuKit
import Foundation
import Observation
import PDFKit
import UIKit

@MainActor
@Observable
final class BookShareViewModel {
    var isLoadingAttachments = true
    var bookAttachments: [PendingBookAttachment] = []
    private(set) var bookPreviewThumbnail: UIImage?

    var tabs: [ReadingShareTab] = []
    var selectedTabID: String?
    var folderRows: [ReadingShareFolderRow] = []
    /// `nil` saves directly at the root of the selected tab.
    var selectedFolderID: String?
    var bookTitle = ""

    var isSaving = false
    var savedProgressCount = 0
    var errorMessage: String?

    let libraryBaseDirectoryURL: URL?
    let booksDirectoryURL: URL?
    let libraryFileURL: URL?

    init(extensionItems: [NSExtensionItem]) {
        let baseURL = ReadingShareStorage.baseDirectoryURL()
        self.libraryBaseDirectoryURL = baseURL
        self.booksDirectoryURL = baseURL?.appending(
            path: ReadingShareStorage.booksDirectoryName,
            directoryHint: .isDirectory
        )
        self.libraryFileURL = baseURL?.appending(
            path: ReadingShareStorage.libraryFileName,
            directoryHint: .notDirectory
        )

        if let booksDirectoryURL {
            try? FileManager.default.createDirectory(at: booksDirectoryURL, withIntermediateDirectories: true)
        }

        loadLibraryFromDisk()

        Task {
            await extractAttachments(from: extensionItems)
        }
    }

    var hasSupportedAttachments: Bool {
        !bookAttachments.isEmpty
    }

    var navigationTitle: String {
        guard hasSupportedAttachments else { return "Reading" }
        return bookAttachments.count > 1 ? "Add Books" : "Add Book"
    }

    var trimmedBookTitle: String {
        bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var selectedTab: ReadingShareTab? {
        guard let selectedTabID else { return tabs.first }
        return tabs.first(where: { $0.id == selectedTabID }) ?? tabs.first
    }

    var selectedFolderTitle: String? {
        guard let selectedFolderID else { return nil }
        return folderRows.first(where: { $0.id == selectedFolderID })?.title
    }

    var bookAttachmentsSummary: String {
        guard !bookAttachments.isEmpty else {
            return "No supported books found"
        }
        if bookAttachments.count == 1 {
            return bookAttachments[0].displayFileName
        }
        let pdfCount = bookAttachments.filter { $0.format == .pdf }.count
        let epubCount = bookAttachments.filter { $0.format == .epub }.count
        let djvuCount = bookAttachments.filter { $0.format == .djvu }.count
        var parts: [String] = []
        if pdfCount > 0 { parts.append("PDF: \(pdfCount)") }
        if epubCount > 0 { parts.append("EPUB: \(epubCount)") }
        if djvuCount > 0 { parts.append("DjVu: \(djvuCount)") }
        return "Selected books: \(bookAttachments.count) (\(parts.joined(separator: ", ")))"
    }

    var canSubmit: Bool {
        guard !isLoadingAttachments, !isSaving, !bookAttachments.isEmpty, selectedTabID != nil else {
            return false
        }
        if bookAttachments.count == 1 {
            return !trimmedBookTitle.isEmpty
        }
        return true
    }

    func selectTab(_ tabID: String) {
        guard selectedTabID != tabID,
              let tab = tabs.first(where: { $0.id == tabID }) else { return }
        selectedTabID = tabID
        folderRows = Self.flattenFolders(in: tab.nodes, depth: 0)
        selectedFolderID = folderRows.first?.id
    }

    // MARK: - Library Loading

    private func loadLibraryFromDisk() {
        let loadedTabs = Self.readCurrentTabs(from: libraryFileURL)
        tabs = loadedTabs

        let defaults = ReadingShareStorage.sharedDefaults()
        let lastTabID = defaults?.string(forKey: ReadingShareStorage.lastSelectedTabKey)
        if let lastTabID, loadedTabs.contains(where: { $0.id == lastTabID }) {
            selectedTabID = lastTabID
        } else {
            selectedTabID = loadedTabs.first?.id
        }

        if let activeTab = selectedTab {
            folderRows = Self.flattenFolders(in: activeTab.nodes, depth: 0)
        } else {
            folderRows = []
        }

        let lastFolderID = defaults?.string(forKey: ReadingShareStorage.lastSelectedFolderKey)
        if let lastFolderID, folderRows.contains(where: { $0.id == lastFolderID }) {
            selectedFolderID = lastFolderID
        } else {
            selectedFolderID = folderRows.first?.id
        }
    }

    nonisolated static func readCurrentTabs(from libraryFileURL: URL?) -> [ReadingShareTab] {
        if let libraryFileURL,
           let data = try? Data(contentsOf: libraryFileURL) {
            if let document = try? JSONDecoder().decode(ReadingShareLibraryDocument.self, from: data),
               !document.tabs.isEmpty {
                return document.tabs
            }
            if let legacyNodes = try? JSONDecoder().decode([ReadingShareNode].self, from: data),
               !legacyNodes.isEmpty {
                return [
                    ReadingShareTab(
                        id: "tab.philosophy",
                        title: "Philosophy",
                        systemImage: "book",
                        nodes: legacyNodes
                    )
                ]
            }
        }
        return ReadingShareTab.defaultFallbackTabs()
    }

    static func flattenFolders(
        in nodes: [ReadingShareNode],
        depth: Int
    ) -> [ReadingShareFolderRow] {
        var rows: [ReadingShareFolderRow] = []
        for node in nodes where node.isFolder {
            rows.append(
                ReadingShareFolderRow(
                    id: node.id,
                    title: node.title,
                    depth: depth,
                    bookCount: node.recursiveBookCount
                )
            )
            if let children = node.children {
                rows.append(contentsOf: flattenFolders(in: children, depth: depth + 1))
            }
        }
        return rows
    }

    // MARK: - Preview Thumbnail

    func loadFirstBookPreviewThumbnail(for attachment: PendingBookAttachment) async {
        if let previewImage = try? await Self.loadPreviewImage(from: attachment.provider) {
            bookPreviewThumbnail = previewImage
            return
        }
        guard attachment.format == .pdf || attachment.format == .djvu,
              let fileURL = attachment.stagedFileURL ?? attachment.resolvedFileURL else {
            return
        }
        let format = attachment.format
        let rendered = await Task.detached(priority: .utility) { () -> UIImage? in
            let didAccess = fileURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    fileURL.stopAccessingSecurityScopedResource()
                }
            }
            switch format {
            case .pdf:
                guard let document = PDFDocument(url: fileURL),
                      let firstPage = document.page(at: 0) else {
                    return nil
                }
                return firstPage.thumbnail(of: CGSize(width: 140, height: 196), for: .mediaBox)
            case .djvu:
                guard let document = DjVuDocument(fileURL: fileURL) else {
                    return nil
                }
                return document.renderPage(
                    at: 0,
                    targetSlotSize: CGSize(width: 140, height: 196),
                    renderScale: 1,
                    highQuality: true
                )
            case .epub:
                return nil
            }
        }.value
        if let rendered {
            bookPreviewThumbnail = rendered
        }
    }

    private nonisolated static func loadPreviewImage(from provider: NSItemProvider) async throws -> UIImage? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadPreviewImage(options: nil) { item, _ in
                if let image = item as? UIImage {
                    continuation.resume(returning: image)
                } else if let url = item as? URL, let image = UIImage(contentsOfFile: url.path) {
                    continuation.resume(returning: image)
                } else if let data = item as? Data, let image = UIImage(data: data) {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
