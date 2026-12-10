import CoreGraphics
import Foundation
import SwiftUI
import UIKit

struct EPUBReaderView: View {
    enum LoadState {
        case loading
        case loaded(package: ReaderEPUBPackage)
        case failed
    }

    struct LinkReturnTarget: Equatable {
        let location: EPUBLocation
        let localSpreadIndex: Int
        let fontSize: Int
        let pageMode: ReaderPageMode
    }

    enum ActiveOverlay: Equatable {
        case tableOfContents
        case notes
        case partsList
        case importParts
    }

    let bookID: String
    let title: String
    let fileURL: URL?
    let initialPageIndex: Int
    let initialEPUBLocation: EPUBLocation?
    let initialTableOfContentsPageIndex: Int?
    let initialTableOfContentsEPUBLocation: EPUBLocation?
    let initialNotesPageIndex: Int?
    let initialNotesEPUBLocation: EPUBLocation?
    let bookParts: [BookPart]
    let onLocationChanged: (EPUBLocation, Int) -> Void
    let onTableOfContentsLocationChanged: (EPUBLocation, Int) -> Void
    let onClearTableOfContents: () -> Void
    let onNotesLocationChanged: (EPUBLocation, Int) -> Void
    let onAddPart: (String, Int, EPUBLocation, UIImage?) -> Void
    let onAddParts: ([ReadingLibraryStore.BookPartImportSpec]) -> Void

    @Environment(\.dismiss) var dismiss
    @Environment(AppBackgroundStore.self) var backgroundStore: AppBackgroundStore?

    @AppStorage(ReaderEPUBTypography.userDefaultsKey)
    var storedFontSize: Int = ReaderEPUBTypography.defaultFontSize
    @AppStorage(ReaderPreferences.pageModeUserDefaultsKey)
    var storedPageModeRawValue = ReaderPreferences.defaultPageModeRawValue

    @State var loadState: LoadState = .loading
    @State var paginationMap = ReaderEPUBPaginationMap(columnCounts: [], isExact: false)
    @State var currentSpineIndex: Int = 0
    @State var currentLocalSpreadIndex: Int = 0
    @State var currentGlobalSpreadIndex: Int = 0
    @State var navigationCommand = ReaderEPUBNavigationCommand(
        location: EPUBLocation(spineIndex: 0, progression: 0),
        preferredLocalSpread: nil
    )
    @State var savedTableOfContentsLocation: EPUBLocation?
    @State var savedTableOfContentsPageIndex: Int?
    @State var savedNotesLocation: EPUBLocation?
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
    @State var isFontSizeScrubberVisible = false
    @State var isScrubbingFontSize = false
    @State var linkReturnTarget: LinkReturnTarget?
    @State var activeBackgroundPickerScope: BookBackgroundScope?
    @State var readerContainerSize: CGSize = .zero
    @State var topChromeInsets = ReaderTopChromeInsets()
    @State var topBarMetrics = ReaderTopBarMetrics()
    @State var activeGeometry: ReaderEPUBSpreadGeometry?
    @State var lastPaginatedFontSize: Int?
    @State var measuredSpineIndices: Set<Int> = []
    @State var measuredFragmentColumnsBySpine: [Int: [String: Int]] = [:]
    @State var bridge = ReaderEPUBBridge()
    @State var paginator = ReaderEPUBPaginator()

    init(
        bookID: String = "preview.epub",
        title: String,
        fileURL: URL?,
        initialPageIndex: Int = 0,
        initialEPUBLocation: EPUBLocation? = nil,
        initialTableOfContentsPageIndex: Int? = nil,
        initialTableOfContentsEPUBLocation: EPUBLocation? = nil,
        initialNotesPageIndex: Int? = nil,
        initialNotesEPUBLocation: EPUBLocation? = nil,
        bookParts: [BookPart] = [],
        onLocationChanged: @escaping (EPUBLocation, Int) -> Void,
        onTableOfContentsLocationChanged: @escaping (EPUBLocation, Int) -> Void = { _, _ in },
        onClearTableOfContents: @escaping () -> Void = {},
        onNotesLocationChanged: @escaping (EPUBLocation, Int) -> Void = { _, _ in },
        onAddPart: @escaping (String, Int, EPUBLocation, UIImage?) -> Void = { _, _, _, _ in },
        onAddParts: @escaping ([ReadingLibraryStore.BookPartImportSpec]) -> Void = { _ in }
    ) {
        self.bookID = bookID
        self.title = title
        self.fileURL = fileURL
        self.initialPageIndex = initialPageIndex
        self.initialEPUBLocation = initialEPUBLocation
        self.initialTableOfContentsPageIndex = initialTableOfContentsPageIndex
        self.initialTableOfContentsEPUBLocation = initialTableOfContentsEPUBLocation
        self.initialNotesPageIndex = initialNotesPageIndex
        self.initialNotesEPUBLocation = initialNotesEPUBLocation
        self.bookParts = bookParts
        self.onLocationChanged = onLocationChanged
        self.onTableOfContentsLocationChanged = onTableOfContentsLocationChanged
        self.onClearTableOfContents = onClearTableOfContents
        self.onNotesLocationChanged = onNotesLocationChanged
        self.onAddPart = onAddPart
        self.onAddParts = onAddParts
        self._savedTableOfContentsLocation = State(initialValue: initialTableOfContentsEPUBLocation)
        self._savedTableOfContentsPageIndex = State(initialValue: initialTableOfContentsPageIndex)
        self._savedNotesLocation = State(initialValue: initialNotesEPUBLocation)
        self._savedNotesPageIndex = State(initialValue: initialNotesPageIndex)
    }

    var loadedPackage: ReaderEPUBPackage? {
        if case .loaded(let package) = loadState {
            return package
        }
        return nil
    }

    var currentFontSize: Int {
        ReaderEPUBTypography.clamped(storedFontSize)
    }

    var pageMode: ReaderPageMode {
        ReaderPageMode.resolved(from: storedPageModeRawValue)
    }

    var spreadCount: Int {
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else { return 0 }
        return paginationMap.totalSpreads
    }

    var totalPages: Int {
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else { return 0 }
        return paginationMap.totalPages
    }

    var hasBuiltInTableOfContents: Bool {
        loadedPackage?.hasTableOfContents ?? false
    }

    var hasSavedTableOfContents: Bool {
        savedTableOfContentsLocation != nil || savedTableOfContentsPageIndex != nil
    }

    var hasSavedNotes: Bool {
        savedNotesLocation != nil || savedNotesPageIndex != nil
    }

    var canInteractWithDocument: Bool {
        spreadCount > 0
    }

    var sortedBookParts: [BookPart] {
        bookParts.sorted { lhs, rhs in
            if let l = lhs.epubLocation, let r = rhs.epubLocation {
                if l.spineIndex != r.spineIndex {
                    return l.spineIndex < r.spineIndex
                }
                if abs(l.progression - r.progression) > 0.0001 {
                    return l.progression < r.progression
                }
            }
            return lhs.pageIndex < rhs.pageIndex
        }
    }

    var activePart: BookPart? {
        let loc = displayedLocation
        let page = currentLeftPageIndex ?? initialPageIndex
        return sortedBookParts.last { part in
            if let partLoc = part.epubLocation {
                if partLoc.spineIndex != loc.spineIndex {
                    return partLoc.spineIndex < loc.spineIndex
                }
                return partLoc.progression <= loc.progression + 0.005
            }
            return part.pageIndex <= page
        }
    }

    var epubOutlineItems: [ReaderOutlineItem] {
        guard let package = loadedPackage else { return [] }
        return package.tableOfContents.map { item in
            let globalPage = paginationMap.globalPageIndex(
                for: item,
                fragmentColumnsBySpine: measuredFragmentColumnsBySpine
            )
            let location = item.spineIndex.map { spineIndex in
                EPUBLocation(
                    spineIndex: spineIndex,
                    progression: 0,
                    fragment: item.fragment
                )
            }
            return ReaderOutlineItem(
                id: item.id,
                title: item.title,
                level: item.level,
                pageIndex: globalPage,
                epubLocation: location
            )
        }
    }

    var activeEPUBTOCItemID: String? {
        guard let package = loadedPackage else { return nil }
        let items = package.tableOfContents
        if let currentDisplayedPageIndex = currentRightPageIndex ?? currentLeftPageIndex {
            let matchingByPage = items.last { item in
                guard let spine = item.spineIndex else { return false }
                if spine < currentSpineIndex {
                    return true
                }
                if spine > currentSpineIndex {
                    return false
                }
                guard let itemPage = paginationMap.globalPageIndex(
                    for: item,
                    fragmentColumnsBySpine: measuredFragmentColumnsBySpine
                ) else {
                    return true
                }
                return itemPage <= currentDisplayedPageIndex
            }
            if let matchingByPage {
                return matchingByPage.id
            }
        }
        return items.last { item in
            guard let spine = item.spineIndex else { return false }
            return spine <= currentSpineIndex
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
        guard let pair = displayedPagePair else { return nil }
        return ReaderPageIndicator.formattedText(
            currentLeftPageIndex: pair.left,
            totalPages: totalPages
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
        .onChange(of: topBarMetrics.isCompact) { _, isCompact in
            if isCompact && isFontSizeScrubberVisible {
                isFontSizeScrubberVisible = false
                isScrubbingFontSize = false
            }
        }
        .sheet(item: $activeBackgroundPickerScope) { scope in
            backgroundPickerSheet(for: scope)
        }
        .animation(.easeInOut(duration: 0.22), value: shouldShowTopBar)
        .animation(.snappy(duration: 0.22), value: isPageScrubberVisible)
        .animation(.snappy(duration: 0.22), value: isBackgroundOpacityScrubberVisible)
        .animation(.snappy(duration: 0.22), value: isFontSizeScrubberVisible)
        .animation(.snappy(duration: 0.22), value: activeOverlay)
        .animation(.snappy(duration: 0.22), value: linkReturnTarget != nil)
        .statusBarHidden(!shouldShowTopBar)
        .task(id: fileURL) {
            await loadDocument()
        }
        .onChange(of: isChromeVisible) { _, isVisible in
            if !isVisible {
                dismissTransientControls()
            }
        }
        .onChange(of: isScrubbingPage) { wasScrubbing, nowScrubbing in
            if !wasScrubbing && nowScrubbing {
                beginLiveScrubbing()
            } else if wasScrubbing && !nowScrubbing {
                commitScrubberPosition()
            }
        }
        .onChange(of: currentGlobalSpreadIndex) { _, newGlobalSpreadIndex in
            if isScrubbingPage {
                updateLiveScrubbing(forGlobalSpreadIndex: newGlobalSpreadIndex)
            }
        }
        .onChange(of: isScrubbingFontSize) { wasScrubbing, nowScrubbing in
            if wasScrubbing && !nowScrubbing {
                repaginateForCurrentFontSizeIfNeeded()
            }
        }
        .onChange(of: storedFontSize) { _, _ in
            if !isScrubbingFontSize {
                repaginateForCurrentFontSizeIfNeeded()
            }
        }
        .onDisappear {
            bridge.cancelScrubbing()
            paginator.setPaused(false)
            paginator.cancel()
            persistCurrentPosition()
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

            case .loaded(let package):
                ReaderEPUBPagerRepresentable(
                    package: package,
                    navigationCommand: navigationCommand,
                    pageMode: pageMode,
                    fontSize: currentFontSize,
                    isBackgroundVisible: isBackgroundVisiblyRendered,
                    bridge: bridge,
                    onTapPage: handlePageTap,
                    onStartDragging: handleStartDragging,
                    onPositionChanged: handlePositionChanged,
                    onFragmentColumnsMeasured: handleFragmentColumnsMeasured,
                    onGeometryChanged: { newGeometry in
                        handleGeometryChanged(newGeometry, package: package)
                    },
                    onInternalLinkActivated: { sourceLocation, sourceLocalSpread, targetLocation in
                        handleInternalLinkActivated(
                            sourceLocation: sourceLocation,
                            sourceLocalSpread: sourceLocalSpread,
                            targetLocation: targetLocation
                        )
                    }
                )
                .ignoresSafeArea()

            case .failed:
                ContentUnavailableView(
                    "Couldn’t Open Book",
                    systemImage: "book.closed",
                    description: Text("The EPUB file is missing or damaged.")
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
                canAddPart: canInteractWithDocument,
                leftPageIndex: currentLeftPageIndex,
                rightPageIndex: currentRightPageIndex,
                activePart: activePart,
                hasActiveBackground: hasAnyBackgroundForCurrentSpread,
                hasBookBackground: hasBookWideBackground,
                hasActivePartBackground: hasActivePartSpecificBackground,
                isBackgroundOpacityScrubberVisible: isBackgroundOpacityScrubberVisible,
                isBackgroundEnabled: true,
                showsFontSizeButton: true,
                isFontSizeScrubberVisible: isFontSizeScrubberVisible,
                isAddPartListPopoverMode: isAddPartListPopoverMode,
                showsLinkReturnButton: linkReturnTarget != nil,
                pageMode: pageMode,
                canTogglePageMode: canInteractWithDocument,
                isTableOfContentsSavePopoverVisible: $isTableOfContentsSavePopoverVisible,
                isNotesSavePopoverVisible: $isNotesSavePopoverVisible,
                isAddPartPopoverVisible: $isAddPartPopoverVisible,
                isBackgroundPopoverVisible: $isBackgroundPopoverVisible,
                onClose: closeReader,
                onOpenTableOfContents: openTableOfContentsOverlay,
                onShowTableOfContentsSavePopover: { showSavedPageSavePopover(for: .tableOfContents) },
                onSaveTableOfContents: { saveCurrentPage(as: .tableOfContents) },
                onClearTableOfContents: clearSavedTableOfContents,
                onOpenNotes: openNotesOverlay,
                onShowNotesSavePopover: { showSavedPageSavePopover(for: .notes) },
                onSaveNotes: { saveCurrentPage(as: .notes) },
                onShowAddPartPopover: showAddPartPopover,
                onLongPressAddPartButton: showPartsListActionPopover,
                onOpenPartsList: openPartsListOverlay,
                onAddPart: addPartForCurrentSpread,
                onTapBackgroundButton: handleBackgroundButtonTap,
                onLongPressBackgroundButton: showBackgroundPopover,
                onSelectBookBackground: selectBookBackground,
                onSelectCurrentPartBackground: selectCurrentPartBackground,
                onResetBackground: resetCurrentBackground,
                onToggleFontSizeScrubber: toggleFontSizeScrubber,
                onReturnFromLink: returnToLinkOrigin,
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
                .transition(scrubberTransition)
            } else if isFontSizeScrubberVisible && !topBarMetrics.isCompact {
                ReaderFontSizeScrubberView(
                    fontSize: Binding(
                        get: { currentFontSize },
                        set: { newValue in
                            storedFontSize = ReaderEPUBTypography.clamped(newValue)
                        }
                    ),
                    isScrubbing: $isScrubbingFontSize,
                    minFontSize: ReaderEPUBTypography.minFontSize,
                    maxFontSize: ReaderEPUBTypography.maxFontSize
                )
                .padding(
                    .leading,
                    topBarMetrics.scrubberLeadingPadding(
                        forButtonMidX: topBarMetrics.fontSizeButtonMidX,
                        fallback: 178
                    )
                )
                .transition(scrubberTransition)
            }

            Spacer(minLength: 0)

            if isPageScrubberVisible, spreadCount > 0 {
                ReaderPageScrubberView(
                    currentSpreadIndex: $currentGlobalSpreadIndex,
                    isScrubbing: $isScrubbingPage,
                    spreadCount: spreadCount
                )
                .padding(.trailing, topBarMetrics.trailingPadding)
                .transition(scrubberTransition)
            }
        }
    }

    private var scrubberTransition: AnyTransition {
        .asymmetric(
            insertion: .scale(scale: 0.92, anchor: .top).combined(with: .opacity),
            removal: .scale(scale: 0.94, anchor: .top).combined(with: .opacity)
        )
    }

    @ViewBuilder
    private var activeOverlayView: some View {
        if let activeOverlay, let package = loadedPackage {
            switch activeOverlay {
            case .tableOfContents:
                if hasSavedTableOfContents {
                    savedSpreadOverlay(kind: .tableOfContents, package: package)
                } else if package.hasTableOfContents {
                    ReaderBuiltInTOCOverlay(
                        items: epubOutlineItems,
                        activeItemID: activeEPUBTOCItemID,
                        onSelectItem: { item in
                            closeActiveOverlay()
                            if let location = item.epubLocation {
                                jumpToLocation(location, preferredLocalSpread: location.fragment == nil ? 0 : nil)
                            }
                        },
                        onClose: closeActiveOverlay
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(1)
                }

            case .notes:
                savedSpreadOverlay(kind: .notes, package: package)

            case .partsList:
                ReaderPartsListOverlay(
                    parts: sortedBookParts,
                    activePartID: activePart?.id,
                    canImportFromTableOfContents: package.hasTableOfContents,
                    pageNumberForPart: { part in
                        resolvedGlobalPageIndex(for: part) + 1
                    },
                    onSelectPart: { part in
                        closeActiveOverlay()
                        if let location = part.epubLocation {
                            let preferredSpread: Int? = (location.progression == 0 && location.fragment == nil) ? 0 : nil
                            jumpToLocation(location, preferredLocalSpread: preferredSpread)
                        } else if paginationMap.chapterCount > 0 {
                            let location = paginationMap.location(forGlobalPageIndex: part.pageIndex)
                            jumpToLocation(location, preferredLocalSpread: nil)
                        }
                    },
                    onImportFromTableOfContents: openImportPartsOverlay,
                    onClose: closeActiveOverlay
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(1)

            case .importParts:
                if package.hasTableOfContents {
                    ReaderImportPartsOverlay(
                        items: epubOutlineItems,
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
    private func savedSpreadOverlay(
        kind: ReaderSavedPageKind,
        package: ReaderEPUBPackage
    ) -> some View {
        if let savedLocation = resolvedSavedLocation(for: kind) {
            ReaderEPUBSavedTOCOverlay(
                kind: kind,
                package: package,
                initialLocation: savedLocation,
                pageMode: pageMode,
                fontSize: currentFontSize,
                onClose: closeActiveOverlay,
                onSaveCurrentLocation: { newLocation in
                    saveLocation(newLocation, as: kind)
                }
            )
            .id(kind)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            .zIndex(1)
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
