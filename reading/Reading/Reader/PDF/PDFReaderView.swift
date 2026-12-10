import Foundation
import SwiftUI
import UIKit

struct PDFReaderView: View {
    enum LoadState {
        case loading
        case loaded(pageCache: ReaderPDFPageCache, metadata: ReaderPDFMetadata)
        case failed
    }

    enum ActiveOverlay: Equatable {
        case savedPage(ReaderSavedPageKind)
        case builtInTableOfContents
        case partsList
        case importParts
    }

    let bookID: String
    let title: String
    let format: BookFormat
    let fileURL: URL?
    let initialPageIndex: Int
    let initialTableOfContentsPageIndex: Int?
    let initialNotesPageIndex: Int?
    let bookParts: [BookPart]
    let onPageChanged: (Int) -> Void
    let onTableOfContentsPageChanged: (Int) -> Void
    let onClearTableOfContents: () -> Void
    let onNotesPageChanged: (Int) -> Void
    let onAddPart: (String, Int) -> Void
    let onAddParts: ([ReadingLibraryStore.BookPartImportSpec]) -> Void

    @Environment(\.dismiss) var dismiss
    @Environment(AppBackgroundStore.self) var backgroundStore: AppBackgroundStore?

    @AppStorage(ReaderPreferences.pageModeUserDefaultsKey)
    var storedPageModeRawValue = ReaderPreferences.defaultPageModeRawValue

    @State var loadState: LoadState = .loading
    @State var currentSpreadIndex: Int = 0
    @State var lastAppliedPageMode: ReaderPageMode?
    @State var savedTableOfContentsPageIndex: Int?
    @State var savedNotesPageIndex: Int?
    @State var isChromeVisible = false
    @State var isPageScrubberVisible = false
    @State var isScrubbingPage = false
    @State var isTableOfContentsSavePopoverVisible = false
    @State var isNotesSavePopoverVisible = false
    @State var activeOverlay: ActiveOverlay?
    @State var isAddPartPopoverVisible = false
    @State var isAddPartListPopoverMode = false
    @State var isBackgroundPopoverVisible = false
    @State var isBackgroundOpacityScrubberVisible = false
    @State var activeBackgroundPickerScope: BookBackgroundScope?
    @State var readerContainerSize: CGSize = .zero
    @State var topChromeInsets = ReaderTopChromeInsets()
    @State var topBarMetrics = ReaderTopBarMetrics()

    init(
        bookID: String = "preview.book",
        title: String,
        format: BookFormat = .pdf,
        fileURL: URL?,
        initialPageIndex: Int,
        initialTableOfContentsPageIndex: Int? = nil,
        initialNotesPageIndex: Int? = nil,
        bookParts: [BookPart] = [],
        onPageChanged: @escaping (Int) -> Void,
        onTableOfContentsPageChanged: @escaping (Int) -> Void = { _ in },
        onClearTableOfContents: @escaping () -> Void = {},
        onNotesPageChanged: @escaping (Int) -> Void = { _ in },
        onAddPart: @escaping (String, Int) -> Void = { _, _ in },
        onAddParts: @escaping ([ReadingLibraryStore.BookPartImportSpec]) -> Void = { _ in }
    ) {
        self.bookID = bookID
        self.title = title
        self.format = format
        self.fileURL = fileURL
        self.initialPageIndex = initialPageIndex
        self.initialTableOfContentsPageIndex = initialTableOfContentsPageIndex
        self.initialNotesPageIndex = initialNotesPageIndex
        self.bookParts = bookParts
        self.onPageChanged = onPageChanged
        self.onTableOfContentsPageChanged = onTableOfContentsPageChanged
        self.onClearTableOfContents = onClearTableOfContents
        self.onNotesPageChanged = onNotesPageChanged
        self.onAddPart = onAddPart
        self.onAddParts = onAddParts
        self._savedTableOfContentsPageIndex = State(initialValue: initialTableOfContentsPageIndex)
        self._savedNotesPageIndex = State(initialValue: initialNotesPageIndex)
    }

    var loadedMetadata: ReaderPDFMetadata? {
        if case .loaded(_, let metadata) = loadState {
            return metadata
        }
        return nil
    }

    var pageMode: ReaderPageMode {
        ReaderPageMode.resolved(from: storedPageModeRawValue)
    }

    var spreadCount: Int {
        guard let metadata = loadedMetadata, metadata.pageCount > 0 else {
            return 0
        }
        let stride = pageMode.pagesPerSpread
        return max(1, (metadata.pageCount + stride - 1) / stride)
    }

    var canInteractWithTableOfContents: Bool {
        spreadCount > 0
    }

    var builtInTableOfContents: [ReaderOutlineItem] {
        loadedMetadata?.tableOfContents ?? []
    }

    var hasBuiltInTableOfContents: Bool {
        !builtInTableOfContents.isEmpty
    }

    var hasSavedTableOfContents: Bool {
        savedTableOfContentsPageIndex != nil
    }

    var hasSavedNotes: Bool {
        savedNotesPageIndex != nil
    }

    var currentLeftPageIndex: Int? {
        guard let metadata = loadedMetadata, metadata.pageCount > 0 else {
            return nil
        }
        return min(max(0, currentSpreadIndex * pageMode.pagesPerSpread), metadata.pageCount - 1)
    }

    var currentRightPageIndex: Int? {
        guard pageMode == .twoPage,
              let metadata = loadedMetadata,
              metadata.pageCount > 0 else {
            return nil
        }
        let candidate = currentSpreadIndex * 2 + 1
        return candidate < metadata.pageCount ? candidate : nil
    }

    var sortedBookParts: [BookPart] {
        bookParts.sorted { $0.pageIndex < $1.pageIndex }
    }

    var activePart: BookPart? {
        let currentPage = currentLeftPageIndex ?? min(
            max(0, initialPageIndex),
            max(0, (spreadCount * pageMode.pagesPerSpread) - 1)
        )
        return sortedBookParts.last { $0.pageIndex <= currentPage }
    }

    var activeBuiltInTOCItemID: String? {
        guard let displayedPage = currentRightPageIndex ?? currentLeftPageIndex else {
            return nil
        }
        return builtInTableOfContents.last { item in
            guard let pageIndex = item.pageIndex else { return false }
            return pageIndex <= displayedPage
        }?.id
    }

    var resolvedBackgroundImage: UIImage? {
        return backgroundStore?.resolvedBackgroundImage(forBookID: bookID, activePartID: activePart?.id)
    }

    var hasAnyBackgroundForCurrentSpread: Bool {
        resolvedBackgroundImage != nil
    }

    var hasActivePartSpecificBackground: Bool {
        guard let activePart else { return false }
        return backgroundStore?.hasPartBackground(forBookID: bookID, partID: activePart.id) ?? false
    }

    var hasBookWideBackground: Bool {
        return backgroundStore?.hasBookBackground(forBookID: bookID) ?? false
    }

    var backgroundOpacity: Double {
        backgroundStore?.backgroundOpacity(forBookID: bookID) ?? 1.0
    }

    var isBackgroundVisiblyRendered: Bool {
        resolvedBackgroundImage != nil && backgroundOpacity > 0.001
    }

    var readerAspectRatio: CGFloat {
        guard readerContainerSize.width > 0, readerContainerSize.height > 0 else {
            return 1.333
        }
        return readerContainerSize.width / readerContainerSize.height
    }

    var pageIndicatorText: String? {
        guard let metadata = loadedMetadata,
              let leftPageIndex = currentLeftPageIndex else {
            return nil
        }
        return ReaderPageIndicator.formattedText(
            currentLeftPageIndex: leftPageIndex,
            totalPages: metadata.pageCount
        )
    }

    var remainingPagesText: ReaderRemainingPagesText? {
        guard let metadata = loadedMetadata,
              metadata.pageCount > 0,
              let leftPageIndex = currentLeftPageIndex else {
            return nil
        }

        let chapterRemaining = ReaderRemainingPages.remainingPages(
            currentLeftPageIndex: leftPageIndex,
            totalPages: metadata.pageCount,
            sectionStartPages: metadata.tableOfContents.compactMap(\.pageIndex)
        )
        let partRemaining = ReaderRemainingPages.remainingPages(
            currentLeftPageIndex: leftPageIndex,
            totalPages: metadata.pageCount,
            sectionStartPages: bookParts.map(\.pageIndex)
        )

        return ReaderRemainingPages.formattedText(
            chapterRemainingPages: chapterRemaining,
            partRemainingPages: partRemaining
        )
    }

    var shouldShowTopBar: Bool {
        if case .failed = loadState {
            return true
        }
        return isChromeVisible
    }

    var body: some View {
        ZStack {
            readerSurface
                .overlay(alignment: .top) {
                    if shouldShowTopBar {
                        topChromeOverlay
                            .ignoresSafeArea(.container, edges: .top)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .allowsHitTesting(activeOverlay == nil)

            activeOverlayView
        }
        .readingTopChromeInsets($topChromeInsets)
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            if readerContainerSize != newSize {
                readerContainerSize = newSize
            }
        }
        .sheet(item: $activeBackgroundPickerScope) { scope in
            backgroundPickerSheet(for: scope)
        }
        .animation(.easeInOut(duration: 0.22), value: shouldShowTopBar)
        .animation(.snappy(duration: 0.22), value: isPageScrubberVisible)
        .animation(.snappy(duration: 0.22), value: isBackgroundOpacityScrubberVisible)
        .animation(.snappy(duration: 0.22), value: activeOverlay)
        .statusBarHidden(!shouldShowTopBar)
        .task(id: fileURL) {
            await loadDocument()
        }
        .onChange(of: isChromeVisible) { _, isVisible in
            if !isVisible {
                dismissTransientControls()
            }
        }
        .onChange(of: currentSpreadIndex) { _, newSpreadIndex in
            if !isScrubbingPage {
                persistPage(for: newSpreadIndex)
            }
        }
        .onChange(of: storedPageModeRawValue) { oldRawValue, newRawValue in
            handleStoredPageModeChange(oldRawValue: oldRawValue, newRawValue: newRawValue)
        }
        .onChange(of: isScrubbingPage) { _, isScrubbing in
            if !isScrubbing {
                persistPage(for: currentSpreadIndex)
            }
        }
        .onDisappear {
            if case .loaded(let pageCache, _) = loadState {
                pageCache.shutdown()
                persistPage(for: currentSpreadIndex)
            }
        }
    }

    private var isFailedLoadState: Bool {
        if case .failed = loadState {
            return true
        }
        return false
    }

    @ViewBuilder
    private var readerSurface: some View {
        ZStack {
            ReaderBackgroundLayer(
                resolvedBackgroundImage: resolvedBackgroundImage,
                backgroundOpacity: backgroundOpacity,
                fallbackColor: isFailedLoadState ? Color(uiColor: .systemGroupedBackground) : .white
            )

            switch loadState {
            case .loading:
                ProgressView()
                    .controlSize(.large)
                    .tint(Color(white: 0.45))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        handlePageTap()
                    }

            case .loaded(let pageCache, let metadata):
                ReaderPDFSpreadPagerView(
                    pageCache: pageCache,
                    metadata: metadata,
                    pageMode: pageMode,
                    initialSpreadIndex: min(max(0, currentSpreadIndex), max(0, spreadCount - 1)),
                    initialContainerSize: readerContainerSize,
                    currentSpreadIndex: $currentSpreadIndex,
                    isChromeVisible: $isChromeVisible,
                    isScrubbing: isScrubbingPage,
                    isBackgroundVisible: isBackgroundVisiblyRendered,
                    onPageTap: handlePageTap
                )
                .id(pageMode)
                .ignoresSafeArea()

            case .failed:
                ContentUnavailableView(
                    "Couldn’t Open Book",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("The \(format.displayName) file is missing or damaged.")
                )
            }
        }
    }

    private var topChromeOverlay: some View {
        VStack(spacing: 10) {
            ReaderTopBar(
                title: title,
                pageIndicatorText: pageIndicatorText,
                remainingPagesText: remainingPagesText,
                topChromeInsets: topChromeInsets,
                isPageScrubberVisible: isPageScrubberVisible,
                hasBuiltInTableOfContents: hasBuiltInTableOfContents,
                hasSavedTableOfContents: hasSavedTableOfContents,
                hasSavedNotes: hasSavedNotes,
                canAddPart: canInteractWithTableOfContents,
                leftPageIndex: currentLeftPageIndex,
                rightPageIndex: currentRightPageIndex,
                activePart: activePart,
                hasActiveBackground: hasAnyBackgroundForCurrentSpread,
                hasBookBackground: hasBookWideBackground,
                hasActivePartBackground: hasActivePartSpecificBackground,
                isBackgroundOpacityScrubberVisible: isBackgroundOpacityScrubberVisible,
                isBackgroundEnabled: true,
                isAddPartListPopoverMode: isAddPartListPopoverMode,
                pageMode: pageMode,
                canTogglePageMode: canInteractWithTableOfContents,
                isTableOfContentsSavePopoverVisible: $isTableOfContentsSavePopoverVisible,
                isNotesSavePopoverVisible: $isNotesSavePopoverVisible,
                isAddPartPopoverVisible: $isAddPartPopoverVisible,
                isBackgroundPopoverVisible: $isBackgroundPopoverVisible,
                onClose: closeReader,
                onOpenTableOfContents: openTableOfContentsOverlay,
                onShowTableOfContentsSavePopover: { showSavedPageSavePopover(for: .tableOfContents) },
                onSaveTableOfContents: { saveCurrentPage(as: .tableOfContents) },
                onClearTableOfContents: clearSavedTableOfContents,
                onOpenNotes: { openSavedPageOverlay(.notes) },
                onShowNotesSavePopover: { showSavedPageSavePopover(for: .notes) },
                onSaveNotes: { saveCurrentPage(as: .notes) },
                onShowAddPartPopover: showAddPartPopover,
                onLongPressAddPartButton: showPartsListActionPopover,
                onOpenPartsList: openPartsListOverlay,
                onAddPart: addPartForCurrentPage,
                onTapBackgroundButton: handleBackgroundButtonTap,
                onLongPressBackgroundButton: showBackgroundPopover,
                onSelectBookBackground: selectBookBackground,
                onSelectCurrentPartBackground: selectCurrentPartBackground,
                onResetBackground: resetCurrentBackground,
                onTogglePageMode: togglePageMode,
                onTogglePageScrubber: togglePageScrubber,
                onMetricsChanged: { newMetrics in
                    if topBarMetrics != newMetrics {
                        topBarMetrics = newMetrics
                    }
                }
            )

            scrubberRow
        }
    }

    private var scrubberRow: some View {
        HStack(alignment: .top) {
            if isBackgroundOpacityScrubberVisible, hasAnyBackgroundForCurrentSpread {
                ReaderBackgroundOpacityScrubberView(
                    opacity: Binding(
                        get: { backgroundOpacity },
                        set: { newValue in
                            backgroundStore?.setBackgroundOpacity(newValue, forBookID: bookID)
                        }
                    )
                )
                .padding(
                    .leading,
                    topBarMetrics.scrubberLeadingPadding(
                        forButtonMidX: topBarMetrics.backgroundButtonMidX,
                        fallback: 128
                    )
                )
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.92, anchor: .top).combined(with: .opacity),
                        removal: .scale(scale: 0.94, anchor: .top).combined(with: .opacity)
                    )
                )
            }

            Spacer(minLength: 0)

            if isPageScrubberVisible, spreadCount > 0 {
                ReaderPageScrubberView(
                    currentSpreadIndex: $currentSpreadIndex,
                    isScrubbing: $isScrubbingPage,
                    spreadCount: spreadCount
                )
                .padding(.trailing, topBarMetrics.trailingPadding)
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.92, anchor: .top).combined(with: .opacity),
                        removal: .scale(scale: 0.94, anchor: .top).combined(with: .opacity)
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var activeOverlayView: some View {
        if let activeOverlay, case .loaded(let pageCache, let metadata) = loadState {
            switch activeOverlay {
            case .savedPage(let kind):
                let savedPageIndex: Int? = switch kind {
                case .tableOfContents: savedTableOfContentsPageIndex
                case .notes: savedNotesPageIndex
                }
                if let savedPageIndex {
                    ReaderPDFTableOfContentsOverlay(
                        kind: kind,
                        pageCache: pageCache,
                        metadata: metadata,
                        pageMode: pageMode,
                        initialPageIndex: savedPageIndex,
                        onClose: closeActiveOverlay,
                        onSaveCurrentPage: { newPageIndex in
                            savePage(newPageIndex, as: kind)
                        }
                    )
                    .id(kind)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(1)
                }

            case .builtInTableOfContents:
                if metadata.hasTableOfContents {
                    ReaderBuiltInTOCOverlay(
                        items: metadata.tableOfContents,
                        activeItemID: activeBuiltInTOCItemID,
                        onSelectItem: { item in
                            closeActiveOverlay()
                            if let pageIndex = item.pageIndex {
                                jumpToPage(pageIndex)
                            }
                        },
                        onClose: closeActiveOverlay
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(1)
                }

            case .partsList:
                ReaderPartsListOverlay(
                    parts: sortedBookParts,
                    activePartID: activePart?.id,
                    canImportFromTableOfContents: metadata.hasTableOfContents,
                    onSelectPart: { part in
                        closeActiveOverlay()
                        jumpToPage(part.pageIndex)
                    },
                    onImportFromTableOfContents: openImportPartsOverlay,
                    onClose: closeActiveOverlay
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(1)

            case .importParts:
                if metadata.hasTableOfContents {
                    ReaderImportPartsOverlay(
                        items: metadata.tableOfContents,
                        onCreateParts: { specs in
                            onAddParts(specs)
                            closeActiveOverlay()
                        },
                        onCancel: closeActiveOverlay
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(2)
                }
            }
        }
    }

    @ViewBuilder
    private func backgroundPickerSheet(for scope: BookBackgroundScope) -> some View {
        if let backgroundStore {
            BookBackgroundPickerSheet(
                scope: scope,
                partTitle: activePart?.title,
                targetAspectRatio: readerAspectRatio,
                backgroundStore: backgroundStore
            )
        } else {
            ContentUnavailableView(
                "Background storage is unavailable",
                systemImage: "photo.on.rectangle.angled"
            )
        }
    }
}

#Preview("PDF Reader") {
    let previewURL = FileManager.default.temporaryDirectory
        .appending(path: "PDFReaderPreview.pdf", directoryHint: .notDirectory)

    if !FileManager.default.fileExists(atPath: previewURL.path) {
        let pageBounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: pageBounds)
        try? renderer.writePDF(to: previewURL) { context in
            for pageNumber in 1...6 {
                context.beginPage()
                let title = "Page \(pageNumber)"
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 36, weight: .semibold),
                    .foregroundColor: UIColor.label
                ]
                title.draw(at: CGPoint(x: 64, y: 80), withAttributes: attributes)

                let body = "Sample page \(pageNumber) for previewing a two-page book spread."
                let bodyAttributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 20),
                    .foregroundColor: UIColor.secondaryLabel
                ]
                body.draw(
                    in: CGRect(x: 64, y: 150, width: pageBounds.width - 128, height: 500),
                    withAttributes: bodyAttributes
                )
            }
        }
    }

    return PDFReaderView(
        title: "Republic",
        fileURL: previewURL,
        initialPageIndex: 0,
        initialTableOfContentsPageIndex: nil,
        onPageChanged: { _ in },
        onTableOfContentsPageChanged: { _ in }
    )
    .environment(AppBackgroundStore(previewBookImage: nil))
}
