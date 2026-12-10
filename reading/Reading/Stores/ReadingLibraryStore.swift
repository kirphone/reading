import Foundation
import Observation
import SwiftUI
import UIKit

struct StagedBookFile: Hashable, Sendable {
    let temporaryURL: URL
    let originalFileName: String
    let suggestedTitle: String
    let format: BookFormat
}

enum ReadingLibraryError: LocalizedError {
    case unsupportedFormat
    case fileAccessDenied
    case parentFolderNotFound
    case tabNotFound
    case storageUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            "Only PDF, EPUB, and DjVu files are supported."
        case .fileAccessDenied:
            "Couldn’t access the selected file."
        case .parentFolderNotFound:
            "Couldn’t find the selected folder."
        case .tabNotFound:
            "Couldn’t find the selected reading area."
        case .storageUnavailable:
            "App storage is unavailable."
        }
    }
}

@MainActor
@Observable
final class ReadingLibraryStore {
    let libraryFileURL: URL?
    let booksDirectoryURL: URL?
    @ObservationIgnored let coverCache: BookCoverCache
    @ObservationIgnored var bookFileSizeCache: [String: Int64] = [:]
    @ObservationIgnored private var crossProcessObserver: CrossProcessLibraryObserver?
    private(set) var tabs: [ReadingTab]

    init(baseDirectoryURL: URL? = nil) {
        let resolvedBaseURL = baseDirectoryURL ?? ReadingLibrarySharedStorage.defaultBaseDirectoryURL()

        if let resolvedBaseURL {
            let booksURL = resolvedBaseURL.appending(
                path: ReadingLibrarySharedStorage.booksDirectoryName,
                directoryHint: .isDirectory
            )
            let coversURL = resolvedBaseURL.appending(
                path: ReadingLibrarySharedStorage.coversDirectoryName,
                directoryHint: .isDirectory
            )
            let libraryURL = resolvedBaseURL.appending(
                path: ReadingLibrarySharedStorage.libraryFileName,
                directoryHint: .notDirectory
            )

            try? FileManager.default.createDirectory(at: booksURL, withIntermediateDirectories: true)

            self.booksDirectoryURL = booksURL
            self.libraryFileURL = libraryURL
            self.coverCache = BookCoverCache(coversDirectoryURL: coversURL)

            if let loadedTabs = Self.loadTabs(from: libraryURL), !loadedTabs.isEmpty {
                self.tabs = loadedTabs
            } else {
                let welcomeURL = booksURL.appending(
                    path: ReadingCatalog.welcomeBookFileName,
                    directoryHint: .notDirectory
                )
                WelcomeBookGenerator.ensureWelcomePDF(at: welcomeURL)
                self.tabs = ReadingCatalog.makeDefaultTabs()
                if !FileManager.default.fileExists(atPath: libraryURL.path) {
                    persist(notifyCrossProcess: false)
                }
            }

            self.crossProcessObserver = CrossProcessLibraryObserver(
                darwinNotificationName: ReadingLibrarySharedStorage.darwinNotificationName
            ) { [weak self] in
                self?.reloadFromDisk()
            }
        } else {
            self.booksDirectoryURL = nil
            self.libraryFileURL = nil
            self.coverCache = BookCoverCache(coversDirectoryURL: nil)
            self.tabs = ReadingCatalog.makeDefaultTabs()
        }
    }

    /// Creates an in-memory store for previews without touching the filesystem.
    init(previewTabs: [ReadingTab]) {
        self.libraryFileURL = nil
        self.booksDirectoryURL = nil
        self.coverCache = BookCoverCache(coversDirectoryURL: nil)
        self.tabs = previewTabs.isEmpty ? ReadingCatalog.makeDefaultTabs() : previewTabs
    }

    func reloadFromDisk() {
        guard let libraryFileURL,
              let loadedTabs = Self.loadTabs(from: libraryFileURL),
              !loadedTabs.isEmpty else {
            return
        }
        if loadedTabs != tabs {
            tabs = loadedTabs
        }
    }

    // MARK: - Tab Queries & Management

    func tab(withID tabID: String) -> ReadingTab? {
        tabs.first(where: { $0.id == tabID })
    }

    func nodes(forTabID tabID: String) -> [LibraryNode] {
        tab(withID: tabID)?.nodes ?? []
    }

    @discardableResult
    func addTab(title: String, systemImage: String = ReadingTabIconCatalog.defaultIcon) -> ReadingTab? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let resolvedIcon = systemImage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ReadingTabIconCatalog.defaultIcon
            : systemImage

        let newTab = ReadingTab(
            id: "tab.\(UUID().uuidString)",
            title: trimmedTitle,
            systemImage: resolvedIcon,
            nodes: []
        )
        tabs.append(newTab)
        persist()
        return newTab
    }

    @discardableResult
    func updateTab(id: String, title: String, systemImage: String? = nil) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let index = tabs.firstIndex(where: { $0.id == id }) else {
            return false
        }

        let resolvedIcon = systemImage ?? tabs[index].systemImage
        if tabs[index].title == trimmedTitle && tabs[index].systemImage == resolvedIcon {
            return false
        }

        tabs[index].title = trimmedTitle
        tabs[index].systemImage = resolvedIcon
        persist()
        return true
    }

    func moveTabs(fromOffsets source: IndexSet, toOffset destination: Int) {
        tabs.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    /// Deletes a reading area tab and all stored assets inside it.
    /// Returns the IDs of all removed book nodes so callers can clean up custom backgrounds.
    /// Refuses to delete the last remaining tab.
    @discardableResult
    func deleteTab(id: String) -> [String] {
        guard tabs.count > 1,
              let index = tabs.firstIndex(where: { $0.id == id }) else {
            return []
        }

        let removedTab = tabs.remove(at: index)
        var removedBookIDs: [String] = []
        collectAndRemoveAssets(in: removedTab.nodes, bookNodeIDs: &removedBookIDs)
        persist()
        return removedBookIDs
    }

    private func collectAndRemoveAssets(in nodes: [LibraryNode], bookNodeIDs: inout [String]) {
        for node in nodes {
            if let book = node.book {
                bookNodeIDs.append(node.id)
                removeStoredAssets(for: book)
            }
            if let children = node.children {
                collectAndRemoveAssets(in: children, bookNodeIDs: &bookNodeIDs)
            }
        }
    }

    // MARK: - Node Lookup & Mutations

    func node(withID id: String) -> LibraryNode? {
        for tab in tabs {
            if let found = findNode(id: id, in: tab.nodes) {
                return found
            }
        }
        return nil
    }

    private func mutateMatchingTab(_ mutate: (inout [LibraryNode]) -> Bool) -> Bool {
        for index in tabs.indices {
            if mutate(&tabs[index].nodes) {
                return true
            }
        }
        return false
    }

    @discardableResult
    func addFolder(
        title: String,
        toParentID parentID: String?,
        inTabID tabID: String
    ) -> LibraryNode? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
            return nil
        }

        let newFolder = LibraryNode(
            id: "folder.\(UUID().uuidString)",
            title: trimmedTitle,
            progress: 0,
            children: []
        )

        if let parentID {
            guard appendNode(newFolder, toParentID: parentID, in: &tabs[tabIndex].nodes) else {
                return nil
            }
        } else {
            tabs[tabIndex].nodes.append(newFolder)
        }

        persist()
        return newFolder
    }

    @discardableResult
    func addBook(
        title: String,
        stagedFile: StagedBookFile,
        toParentID parentID: String?,
        inTabID tabID: String
    ) throws -> LibraryNode {
        guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else {
            throw ReadingLibraryError.tabNotFound
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty ? stagedFile.suggestedTitle : trimmedTitle
        let bookID = UUID().uuidString
        let storedFileName = "\(bookID).\(stagedFile.format.fileExtension)"

        try storeBookFile(stagedFile, as: storedFileName)

        let bookNode = LibraryNode(
            id: "book.\(bookID)",
            title: resolvedTitle,
            progress: 0,
            children: nil,
            book: Book(
                fileName: storedFileName,
                format: stagedFile.format
            )
        )

        if let parentID {
            guard appendNode(bookNode, toParentID: parentID, in: &tabs[tabIndex].nodes) else {
                removeStoredBookFile(named: storedFileName)
                throw ReadingLibraryError.parentFolderNotFound
            }
        } else {
            tabs[tabIndex].nodes.append(bookNode)
        }

        persist()
        if let book = bookNode.book {
            Task {
                _ = await self.loadCover(for: book)
            }
        }
        return bookNode
    }

    func updateLastReadPage(_ pageIndex: Int, forNodeID nodeID: String) {
        let sanitizedPageIndex = max(0, pageIndex)
        guard mutateMatchingTab({ updateBookLastReadPage(sanitizedPageIndex, forNodeID: nodeID, in: &$0) }) else {
            return
        }
        persist()
    }

    func updateLastReadEPUBLocation(
        _ location: EPUBLocation,
        pageIndex: Int,
        forNodeID nodeID: String
    ) {
        let sanitizedPageIndex = max(0, pageIndex)
        guard mutateMatchingTab({
            updateBookLastReadEPUBLocation(location, pageIndex: sanitizedPageIndex, forNodeID: nodeID, in: &$0)
        }) else {
            return
        }
        persist()
    }

    func updateTableOfContentsPage(_ pageIndex: Int, forNodeID nodeID: String) {
        updateSavedPage(pageIndex, kind: .tableOfContents, forNodeID: nodeID)
    }

    func updateTableOfContentsEPUBLocation(
        _ location: EPUBLocation,
        pageIndex: Int,
        forNodeID nodeID: String
    ) {
        updateSavedEPUBLocation(location, pageIndex: pageIndex, kind: .tableOfContents, forNodeID: nodeID)
    }

    func clearTableOfContents(forNodeID nodeID: String) {
        guard mutateMatchingTab({ clearBookTableOfContents(forNodeID: nodeID, in: &$0) }) else {
            return
        }
        persist()
    }

    func updateNotesPage(_ pageIndex: Int, forNodeID nodeID: String) {
        updateSavedPage(pageIndex, kind: .notes, forNodeID: nodeID)
    }

    func updateNotesEPUBLocation(
        _ location: EPUBLocation,
        pageIndex: Int,
        forNodeID nodeID: String
    ) {
        updateSavedEPUBLocation(location, pageIndex: pageIndex, kind: .notes, forNodeID: nodeID)
    }

    private func updateSavedPage(
        _ pageIndex: Int,
        kind: ReaderSavedPageKind,
        forNodeID nodeID: String
    ) {
        let sanitizedPageIndex = max(0, pageIndex)
        guard mutateMatchingTab({
            updateBookSavedPage(sanitizedPageIndex, kind: kind, forNodeID: nodeID, in: &$0)
        }) else {
            return
        }
        persist()
    }

    private func updateSavedEPUBLocation(
        _ location: EPUBLocation,
        pageIndex: Int,
        kind: ReaderSavedPageKind,
        forNodeID nodeID: String
    ) {
        let sanitizedPageIndex = max(0, pageIndex)
        guard mutateMatchingTab({
            updateBookSavedEPUBLocation(location, pageIndex: sanitizedPageIndex, kind: kind, forNodeID: nodeID, in: &$0)
        }) else {
            return
        }
        persist()
    }

    @discardableResult
    func addBookPart(
        title: String,
        pageIndex: Int,
        epubLocation: EPUBLocation? = nil,
        thumbnailImage: UIImage? = nil,
        toNodeID nodeID: String
    ) -> BookPart? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        let newPart = BookPart(
            title: trimmedTitle,
            pageIndex: max(0, pageIndex),
            epubLocation: epubLocation
        )
        guard mutateMatchingTab({ appendBookPart(newPart, toNodeID: nodeID, in: &$0) }) else {
            return nil
        }

        persist()
        if let book = node(withID: nodeID)?.book {
            if book.format == .epub, let thumbnailImage {
                coverCache.storePartThumbnail(thumbnailImage, for: book.fileName, partID: newPart.id)
            } else {
                Task {
                    _ = await self.loadPartThumbnail(for: book, part: newPart)
                }
            }
        }
        return newPart
    }

    struct BookPartImportSpec: Sendable {
        let title: String
        let pageIndex: Int
        let epubLocation: EPUBLocation?
    }

    @discardableResult
    func addBookParts(
        _ specs: [BookPartImportSpec],
        toNodeID nodeID: String
    ) -> [BookPart] {
        let newParts: [BookPart] = specs.compactMap { spec in
            let trimmedTitle = spec.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else { return nil }
            return BookPart(
                title: trimmedTitle,
                pageIndex: max(0, spec.pageIndex),
                epubLocation: spec.epubLocation
            )
        }
        guard !newParts.isEmpty else { return [] }
        guard mutateMatchingTab({ appendBookParts(newParts, toNodeID: nodeID, in: &$0) }) else {
            return []
        }

        persist()
        return newParts
    }

    @discardableResult
    func deleteBookPart(partID: String, fromNodeID nodeID: String) -> Bool {
        let bookFileName = node(withID: nodeID)?.book?.fileName
        guard mutateMatchingTab({ removeBookPart(partID: partID, fromNodeID: nodeID, in: &$0) }) else {
            return false
        }

        if let bookFileName {
            coverCache.removePartThumbnail(for: bookFileName, partID: partID)
        }
        persist()
        return true
    }

    func toggleBookRead(forNodeID nodeID: String) {
        guard mutateMatchingTab({ toggleBookReadState(forNodeID: nodeID, in: &$0) }) else {
            return
        }
        persist()
    }

    func toggleBookPartRead(partID: String, inNodeID nodeID: String) {
        guard mutateMatchingTab({ toggleBookPartReadState(partID: partID, inNodeID: nodeID, in: &$0) }) else {
            return
        }
        persist()
    }

    /// Renames a folder or a book. Returns `false` if the title is empty, unchanged or the node is missing.
    @discardableResult
    func renameNode(id: String, to title: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        guard mutateMatchingTab({ applyNodeTitle(trimmedTitle, forNodeID: id, in: &$0) }) else {
            return false
        }
        persist()
        return true
    }

    /// Renames a part of a book. Returns `false` if the title is empty, unchanged or the part is missing.
    @discardableResult
    func renameBookPart(partID: String, inNodeID nodeID: String, to title: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        guard mutateMatchingTab({ applyBookPartTitle(trimmedTitle, partID: partID, inNodeID: nodeID, in: &$0) }) else {
            return false
        }
        persist()
        return true
    }

    @discardableResult
    func deleteNode(id: String) -> Bool {
        var removedNode: LibraryNode?
        for index in tabs.indices {
            if let removed = removeDeletableNode(id: id, from: &tabs[index].nodes) {
                removedNode = removed
                break
            }
        }
        guard let removedNode else { return false }

        if let book = removedNode.book {
            removeStoredAssets(for: book)
        }

        persist()
        return true
    }

    func canMoveNode(sourceID: String, to placement: LibraryDropPlacement) -> Bool {
        let targetID = placement.targetNodeID
        guard sourceID != targetID else { return false }

        for tab in tabs {
            guard let sourceNode = findNode(id: sourceID, in: tab.nodes) else { continue }
            guard !containsNode(id: targetID, in: sourceNode) else { return false }
            guard let targetNode = findNode(id: targetID, in: tab.nodes) else { return false }

            if case .intoFolder = placement, !targetNode.isFolder {
                return false
            }
            return true
        }
        return false
    }

    @discardableResult
    func moveNode(sourceID: String, to placement: LibraryDropPlacement) -> Bool {
        guard canMoveNode(sourceID: sourceID, to: placement) else {
            return false
        }

        for index in tabs.indices {
            guard findNode(id: sourceID, in: tabs[index].nodes) != nil else { continue }
            var updatedNodes = tabs[index].nodes
            guard let movedNode = extractNode(id: sourceID, from: &updatedNodes) else {
                return false
            }
            guard insertNode(movedNode, at: placement, in: &updatedNodes) else {
                return false
            }
            tabs[index].nodes = updatedNodes
            persist()
            return true
        }
        return false
    }
}
