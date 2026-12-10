import SwiftUI
import UIKit

struct LibraryView: View {
    let tabID: String

    @Environment(AppBackgroundStore.self) private var backgroundStore: AppBackgroundStore?
    @Environment(ReadingLibraryStore.self) private var environmentLibraryStore: ReadingLibraryStore?
    @State private var fallbackLibraryStore: ReadingLibraryStore?
    @State private var expansionStore: LibraryExpansionStore
    @State private var dragState = LibraryDragState()
    @State private var activeSheet: LibrarySheetRequest?
    @State private var openedBook: OpenedBook?
    @State private var openSwipe: LibraryOpenSwipe?
    @State private var isPreparingShare = false
    @State private var shareErrorMessage: String?

    private let injectedLibraryStore: ReadingLibraryStore?
    private let onAddTab: (() -> Void)?
    private let onOpenSettings: (() -> Void)?

    @MainActor
    init(
        tabID: String,
        libraryStore: ReadingLibraryStore? = nil,
        expansionStore: LibraryExpansionStore? = nil,
        onAddTab: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.tabID = tabID
        self.injectedLibraryStore = libraryStore
        _fallbackLibraryStore = State(initialValue: libraryStore)
        _expansionStore = State(initialValue: expansionStore ?? LibraryExpansionStore())
        self.onAddTab = onAddTab
        self.onOpenSettings = onOpenSettings
    }

    private var libraryStore: ReadingLibraryStore {
        if let injectedLibraryStore {
            return injectedLibraryStore
        }
        if let environmentLibraryStore {
            return environmentLibraryStore
        }
        if let fallbackLibraryStore {
            return fallbackLibraryStore
        }
        return ReadingLibraryStore()
    }

    private var currentTab: ReadingTab? {
        libraryStore.tab(withID: tabID)
    }

    private var tabTitle: String {
        currentTab?.title ?? "Reading"
    }

    private var visibleRows: [VisibleLibraryRow] {
        VisibleLibraryRow.flatten(
            nodes: libraryStore.nodes(forTabID: tabID),
            expansionStore: expansionStore
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if visibleRows.isEmpty {
                    emptyTabContent
                } else {
                    ScrollView {
                        rowsListContent
                    }
                    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                }
            }
            .navigationTitle(tabTitle)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            openSwipe = nil
                            activeSheet = .addFolder(parentID: nil, parentTitle: nil, ancestorIDs: [])
                        } label: {
                            Label("New Folder", systemImage: "folder.badge.plus")
                        }

                        Button {
                            openSwipe = nil
                            activeSheet = .addBook(parentID: nil, parentTitle: nil, ancestorIDs: [])
                        } label: {
                            Label("Add Book", systemImage: "doc.badge.plus")
                        }
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("Add Folder or Book")

                    if let onAddTab {
                        Button(action: onAddTab) {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("New Reading Area")
                    }

                    if let onOpenSettings {
                        Button(action: onOpenSettings) {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
            }
            .sheet(item: $activeSheet) { request in
                sheetContent(for: request)
            }
            .fullScreenCover(item: $openedBook) { openedBook in
                readerCoverContent(for: openedBook)
            }
            .alert(
                "Couldn’t Share Book",
                isPresented: Binding(
                    get: { shareErrorMessage != nil },
                    set: { isPresented in
                        if !isPresented {
                            shareErrorMessage = nil
                        }
                    }
                ),
                actions: {
                    Button("OK", role: .cancel) {
                        shareErrorMessage = nil
                    }
                },
                message: {
                    Text(shareErrorMessage ?? "")
                }
            )
        }
    }

    private var emptyTabContent: some View {
        ContentUnavailableView {
            Label("No Books Yet", systemImage: currentTab?.systemImage ?? "book")
        } description: {
            Text("Create a folder or add a PDF, EPUB, or DjVu book to start building your \(tabTitle) library.")
        } actions: {
            HStack(spacing: 12) {
                Button {
                    openSwipe = nil
                    activeSheet = .addFolder(parentID: nil, parentTitle: nil, ancestorIDs: [])
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    openSwipe = nil
                    activeSheet = .addBook(parentID: nil, parentTitle: nil, ancestorIDs: [])
                } label: {
                    Label("Add Book", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private var rowsListContent: some View {
        let rows = visibleRows
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                rowView(for: row)

                if index < rows.count - 1 {
                    Divider()
                        .padding(.leading, 16 + CGFloat(row.depth) * 20)
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func rowView(for row: VisibleLibraryRow) -> some View {
        switch row.kind {
        case .node(let node, let isExpanded):
            LibraryTreeRow(
                node: node,
                depth: row.depth,
                ancestorIDs: row.ancestorIDs,
                isExpanded: isExpanded,
                libraryStore: libraryStore,
                expansionStore: expansionStore,
                dragState: dragState,
                openSwipe: $openSwipe,
                onAddFolder: { targetNode, ancestors in
                    openSwipe = nil
                    activeSheet = .addFolder(
                        parentID: targetNode.id,
                        parentTitle: targetNode.title,
                        ancestorIDs: ancestors
                    )
                },
                onAddBook: { targetNode, ancestors in
                    openSwipe = nil
                    activeSheet = .addBook(
                        parentID: targetNode.id,
                        parentTitle: targetNode.title,
                        ancestorIDs: ancestors
                    )
                },
                onDelete: { targetNode in
                    openSwipe = nil
                    withAnimation(.snappy(duration: 0.25)) {
                        if libraryStore.deleteNode(id: targetNode.id) {
                            expansionStore.setExpanded(false, for: targetNode.id)
                            backgroundStore?.clearAllBackgrounds(forBookID: targetNode.id)
                        }
                    }
                },
                onOpenBook: { targetNode in
                    openBook(for: targetNode, initialPageIndex: nil, initialEPUBLocation: nil)
                },
                onRename: { targetNode in
                    openSwipe = nil
                    activeSheet = .renameNode(
                        id: targetNode.id,
                        currentTitle: targetNode.title,
                        isFolder: targetNode.isFolder
                    )
                },
                onShareBook: { targetNode in
                    shareBook(for: targetNode)
                },
                onToggleRead: { targetNode in
                    withAnimation(.snappy(duration: 0.22)) {
                        openSwipe = nil
                        libraryStore.toggleBookRead(forNodeID: targetNode.id)
                    }
                }
            )

        case .bookPart(let bookNode, let part):
            LibraryBookPartRow(
                rowID: row.id,
                bookNode: bookNode,
                part: part,
                depth: row.depth,
                libraryStore: libraryStore,
                dragState: dragState,
                openSwipe: $openSwipe,
                onOpenPart: { targetBookNode, targetPart in
                    openBook(
                        for: targetBookNode,
                        initialPageIndex: targetPart.pageIndex,
                        initialEPUBLocation: targetPart.epubLocation
                    )
                },
                onTogglePartRead: { targetBookNode, targetPart in
                    withAnimation(.snappy(duration: 0.22)) {
                        openSwipe = nil
                        libraryStore.toggleBookPartRead(
                            partID: targetPart.id,
                            inNodeID: targetBookNode.id
                        )
                    }
                },
                onDeletePart: { targetBookNode, targetPart in
                    openSwipe = nil
                    withAnimation(.snappy(duration: 0.25)) {
                        if libraryStore.deleteBookPart(
                            partID: targetPart.id,
                            fromNodeID: targetBookNode.id
                        ) {
                            backgroundStore?.clearBackground(
                                for: .part(bookID: targetBookNode.id, partID: part.id)
                            )
                            if targetBookNode.sortedBookParts.count <= 1 {
                                expansionStore.setExpanded(false, for: targetBookNode.id)
                            }
                        }
                    }
                },
                onRenamePart: { targetBookNode, targetPart in
                    openSwipe = nil
                    activeSheet = .renamePart(
                        bookID: targetBookNode.id,
                        partID: targetPart.id,
                        currentTitle: targetPart.title
                    )
                }
            )
        }
    }

    @ViewBuilder
    private func sheetContent(for request: LibrarySheetRequest) -> some View {
        switch request {
        case .addFolder(let parentID, let parentTitle, let ancestorIDs):
            AddFolderSheet(parentTitle: parentTitle) { title in
                if libraryStore.addFolder(title: title, toParentID: parentID, inTabID: tabID) != nil,
                   let parentID {
                    expansionStore.setExpanded(true, for: parentID, ancestorIDs: ancestorIDs)
                }
            }

        case .addBook(let parentID, let parentTitle, let ancestorIDs):
            AddBookSheet(parentTitle: parentTitle) { title, stagedFile in
                try libraryStore.addBook(
                    title: title,
                    stagedFile: stagedFile,
                    toParentID: parentID,
                    inTabID: tabID
                )
                if let parentID {
                    expansionStore.setExpanded(true, for: parentID, ancestorIDs: ancestorIDs)
                }
            }

        case .renameNode(let id, let currentTitle, let isFolder):
            RenameSheet(
                navigationTitle: isFolder ? "Rename Folder" : "Rename Book",
                placeholder: isFolder ? "Folder Name" : "Book Title",
                initialTitle: currentTitle
            ) { newTitle in
                libraryStore.renameNode(id: id, to: newTitle)
            }

        case .renamePart(let bookID, let partID, let currentTitle):
            RenameSheet(
                navigationTitle: "Rename Part",
                placeholder: "Part Title",
                initialTitle: currentTitle
            ) { newTitle in
                libraryStore.renameBookPart(partID: partID, inNodeID: bookID, to: newTitle)
            }

        case .shareBook(_, let fileURL):
            AppActivityShareSheet(activityItems: [fileURL])
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func readerCoverContent(for openedBook: OpenedBook) -> some View {
        let liveParts = libraryStore.node(withID: openedBook.nodeID)?.sortedBookParts ?? []
        switch openedBook.format {
        case .pdf, .djvu:
            PDFReaderView(
                bookID: openedBook.nodeID,
                title: openedBook.title,
                format: openedBook.format,
                fileURL: openedBook.fileURL,
                initialPageIndex: openedBook.initialPageIndex,
                initialTableOfContentsPageIndex: openedBook.initialTableOfContentsPageIndex,
                initialNotesPageIndex: openedBook.initialNotesPageIndex,
                bookParts: liveParts,
                onPageChanged: { pageIndex in
                    libraryStore.updateLastReadPage(pageIndex, forNodeID: openedBook.nodeID)
                },
                onTableOfContentsPageChanged: { pageIndex in
                    libraryStore.updateTableOfContentsPage(pageIndex, forNodeID: openedBook.nodeID)
                },
                onClearTableOfContents: {
                    libraryStore.clearTableOfContents(forNodeID: openedBook.nodeID)
                },
                onNotesPageChanged: { pageIndex in
                    libraryStore.updateNotesPage(pageIndex, forNodeID: openedBook.nodeID)
                },
                onAddPart: { title, pageIndex in
                    libraryStore.addBookPart(
                        title: title,
                        pageIndex: pageIndex,
                        toNodeID: openedBook.nodeID
                    )
                },
                onAddParts: { specs in
                    libraryStore.addBookParts(specs, toNodeID: openedBook.nodeID)
                }
            )

        case .epub:
            EPUBReaderView(
                bookID: openedBook.nodeID,
                title: openedBook.title,
                fileURL: openedBook.fileURL,
                initialPageIndex: openedBook.initialPageIndex,
                initialEPUBLocation: openedBook.initialEPUBLocation,
                initialTableOfContentsPageIndex: openedBook.initialTableOfContentsPageIndex,
                initialTableOfContentsEPUBLocation: openedBook.initialTableOfContentsEPUBLocation,
                initialNotesPageIndex: openedBook.initialNotesPageIndex,
                initialNotesEPUBLocation: openedBook.initialNotesEPUBLocation,
                bookParts: liveParts,
                onLocationChanged: { location, pageIndex in
                    libraryStore.updateLastReadEPUBLocation(
                        location,
                        pageIndex: pageIndex,
                        forNodeID: openedBook.nodeID
                    )
                },
                onTableOfContentsLocationChanged: { location, pageIndex in
                    libraryStore.updateTableOfContentsEPUBLocation(
                        location,
                        pageIndex: pageIndex,
                        forNodeID: openedBook.nodeID
                    )
                },
                onClearTableOfContents: {
                    libraryStore.clearTableOfContents(forNodeID: openedBook.nodeID)
                },
                onNotesLocationChanged: { location, pageIndex in
                    libraryStore.updateNotesEPUBLocation(
                        location,
                        pageIndex: pageIndex,
                        forNodeID: openedBook.nodeID
                    )
                },
                onAddPart: { title, pageIndex, location, thumbnailImage in
                    libraryStore.addBookPart(
                        title: title,
                        pageIndex: pageIndex,
                        epubLocation: location,
                        thumbnailImage: thumbnailImage,
                        toNodeID: openedBook.nodeID
                    )
                },
                onAddParts: { specs in
                    libraryStore.addBookParts(specs, toNodeID: openedBook.nodeID)
                }
            )
        }
    }

    private func shareBook(for targetNode: LibraryNode) {
        guard !isPreparingShare, let book = targetNode.book else { return }
        openSwipe = nil
        isPreparingShare = true

        Task {
            let shareURL = await libraryStore.prepareShareableFileURL(
                for: book,
                title: targetNode.title
            )
            isPreparingShare = false

            if let shareURL {
                activeSheet = .shareBook(requestID: UUID(), fileURL: shareURL)
            } else {
                shareErrorMessage = "Book file not found."
            }
        }
    }

    private func openBook(
        for targetNode: LibraryNode,
        initialPageIndex: Int?,
        initialEPUBLocation: EPUBLocation?
    ) {
        guard let book = targetNode.book else { return }
        openSwipe = nil
        openedBook = OpenedBook(
            nodeID: targetNode.id,
            title: targetNode.title,
            format: book.format,
            fileURL: libraryStore.bookFileURL(for: book),
            initialPageIndex: initialPageIndex ?? book.lastReadPageIndex ?? 0,
            initialEPUBLocation: initialEPUBLocation ?? (initialPageIndex == nil ? book.lastReadEPUBLocation : nil),
            initialTableOfContentsPageIndex: book.tableOfContentsPageIndex,
            initialTableOfContentsEPUBLocation: book.tableOfContentsEPUBLocation,
            initialNotesPageIndex: book.notesPageIndex,
            initialNotesEPUBLocation: book.notesEPUBLocation
        )
    }
}

#Preview("Default Philosophy Tab") {
    LibraryView(
        tabID: ReadingCatalog.defaultPhilosophyTabID,
        libraryStore: ReadingLibraryStore(previewTabs: ReadingCatalog.makeDefaultTabs()),
        expansionStore: LibraryExpansionStore(previewExpandedIDs: [ReadingCatalog.defaultAncientFolderID])
    )
}
