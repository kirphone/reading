import CoreGraphics
import SwiftUI
import UIKit

struct ReaderPDFTableOfContentsOverlay: View {
    private struct PrefetchKey: Equatable {
        let spreadIndex: Int
        let pageMode: ReaderPageMode
        let slotWidth: Int
        let slotHeight: Int
        let displayScale: CGFloat
    }

    let kind: ReaderSavedPageKind
    let pageCache: ReaderPDFPageCache
    let metadata: ReaderPDFMetadata
    let pageMode: ReaderPageMode
    let initialSpreadIndex: Int
    let onClose: () -> Void
    let onSaveCurrentPage: (Int) -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var currentSpreadIndex: Int
    @State private var savedSpreadIndex: Int
    @State private var scrollPosition: ScrollPosition
    @State private var isPagerReady = false
    @State private var scrollVisibleMinX: CGFloat = 0
    @State private var isCurrentSpreadZoomed = false
    @State private var isCurrentSpreadSelectingText = false
    @State private var textSelectionDismissToken = 0

    private var spreadCount: Int {
        let stride = pageMode.pagesPerSpread
        return max(1, (metadata.pageCount + stride - 1) / stride)
    }

    private var currentLeftPageIndex: Int {
        min(max(0, currentSpreadIndex * pageMode.pagesPerSpread), max(0, metadata.pageCount - 1))
    }

    init(
        kind: ReaderSavedPageKind = .tableOfContents,
        pageCache: ReaderPDFPageCache,
        metadata: ReaderPDFMetadata,
        pageMode: ReaderPageMode,
        initialPageIndex: Int,
        onClose: @escaping () -> Void,
        onSaveCurrentPage: @escaping (Int) -> Void
    ) {
        self.kind = kind
        self.pageCache = pageCache
        self.metadata = metadata
        self.pageMode = pageMode
        self.onClose = onClose
        self.onSaveCurrentPage = onSaveCurrentPage

        let clampedPage = min(max(0, initialPageIndex), max(0, metadata.pageCount - 1))
        let initialSpread = clampedPage / pageMode.pagesPerSpread
        self.initialSpreadIndex = initialSpread
        self._currentSpreadIndex = State(initialValue: initialSpread)
        self._savedSpreadIndex = State(initialValue: initialSpread)
        self._scrollPosition = State(initialValue: ScrollPosition(id: initialSpread))
    }

    var body: some View {
        ReaderSavedPageModal(
            kind: kind,
            isCurrentPageSaved: currentSpreadIndex == savedSpreadIndex,
            onClose: onClose,
            onSaveCurrentPage: {
                savedSpreadIndex = currentSpreadIndex
                onSaveCurrentPage(currentLeftPageIndex)
            }
        ) { modalSize in
            let slotSize = ReaderSpreadMetrics.pageSlotSize(
                for: modalSize,
                pageMode: pageMode
            )
            let expectedOffsetX = CGFloat(initialSpreadIndex) * modalSize.width

            ZStack {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(0..<spreadCount, id: \.self) { spreadIndex in
                            ReaderPDFZoomableSpreadView(
                                spreadIndex: spreadIndex,
                                pageCount: metadata.pageCount,
                                pageMode: pageMode,
                                defaultAspectRatio: metadata.defaultAspectRatio,
                                pageCache: pageCache,
                                displayScale: displayScale,
                                isBackgroundVisible: false,
                                isActiveSpread: spreadIndex == currentSpreadIndex,
                                shouldResetZoom: !isPagerReady,
                                showsOpaquePlaceholder: false,
                                isTextSelectionEnabled: isPagerReady,
                                textSelectionDismissToken: textSelectionDismissToken,
                                onBeginZooming: { },
                                onZoomStateChanged: { zoomed in
                                    guard spreadIndex == currentSpreadIndex else { return }
                                    if isCurrentSpreadZoomed != zoomed {
                                        isCurrentSpreadZoomed = zoomed
                                    }
                                },
                                onTextSelectionChanged: { selecting in
                                    guard spreadIndex == currentSpreadIndex else { return }
                                    if isCurrentSpreadSelectingText != selecting {
                                        isCurrentSpreadSelectingText = selecting
                                    }
                                },
                                onPageTap: { }
                            )
                            .frame(width: modalSize.width, height: modalSize.height)
                            .id(spreadIndex)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.paging)
                .scrollPosition($scrollPosition)
                .scrollDisabled(isCurrentSpreadZoomed)
                .opacity(isPagerReady ? 1 : 0)
                .allowsHitTesting(isPagerReady)
                // Prevent the modal's snappy insertion animation from animating initial ScrollView offset settlement.
                .transaction { transaction in
                    if !isPagerReady {
                        transaction.animation = nil
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.visibleRect.minX
                } action: { _, newMinX in
                    scrollVisibleMinX = newMinX
                }
                .onScrollPhaseChange { _, newPhase in
                    if newPhase == .interacting, isCurrentSpreadSelectingText {
                        isCurrentSpreadSelectingText = false
                        textSelectionDismissToken &+= 1
                    }
                }
                .onChange(of: scrollPosition.viewID(type: Int.self)) { _, newSpreadID in
                    guard isPagerReady,
                          let newSpreadID,
                          (0..<spreadCount).contains(newSpreadID) else {
                        return
                    }
                    if currentSpreadIndex != newSpreadID {
                        isCurrentSpreadZoomed = false
                        isCurrentSpreadSelectingText = false
                        currentSpreadIndex = newSpreadID
                    }
                }

                if !isPagerReady {
                    ReaderPDFSpreadView(
                        spreadIndex: initialSpreadIndex,
                        pageCount: metadata.pageCount,
                        pageMode: pageMode,
                        defaultAspectRatio: metadata.defaultAspectRatio,
                        pageCache: pageCache,
                        slotSize: slotSize,
                        displayScale: displayScale,
                        preferPreviewOnly: false,
                        isBackgroundVisible: false,
                        showsOpaquePlaceholder: false
                    )
                    .frame(width: modalSize.width, height: modalSize.height)
                }
            }
            .task(id: modalSize) {
                guard !isPagerReady, modalSize.width > 0, modalSize.height > 0 else { return }

                // Give LazyHStack an initial pass to position at initialSpreadIndex while hidden.
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }

                if abs(scrollVisibleMinX - expectedOffsetX) > 1 {
                    var snapTransaction = Transaction()
                    snapTransaction.animation = nil
                    withTransaction(snapTransaction) {
                        scrollPosition.scrollTo(id: initialSpreadIndex)
                    }
                }

                // Wait for the modal open transition (~220ms) to finish before revealing the live pager.
                try? await Task.sleep(for: .milliseconds(190))
                guard !Task.isCancelled else { return }

                if abs(scrollVisibleMinX - expectedOffsetX) > 1 {
                    var snapTransaction = Transaction()
                    snapTransaction.animation = nil
                    withTransaction(snapTransaction) {
                        scrollPosition.scrollTo(id: initialSpreadIndex)
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled else { return }
                }

                var revealTransaction = Transaction()
                revealTransaction.animation = nil
                withTransaction(revealTransaction) {
                    isPagerReady = true
                }
            }
            .task(
                id: PrefetchKey(
                    spreadIndex: currentSpreadIndex,
                    pageMode: pageMode,
                    slotWidth: Int(slotSize.width),
                    slotHeight: Int(slotSize.height),
                    displayScale: displayScale
                )
            ) {
                pageCache.prefetchAdjacentSpreads(
                    around: currentSpreadIndex,
                    pageCount: metadata.pageCount,
                    slotSize: slotSize,
                    scale: displayScale,
                    pagesPerSpread: pageMode.pagesPerSpread
                )
            }
        }
    }
}
