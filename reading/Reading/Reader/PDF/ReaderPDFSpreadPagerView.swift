import CoreGraphics
import SwiftUI
import UIKit

struct ReaderPDFSpreadPagerView: View {
    private struct PrefetchKey: Equatable {
        let spreadIndex: Int
        let pageMode: ReaderPageMode
        let slotWidth: Int
        let slotHeight: Int
        let displayScale: CGFloat
        let isScrubbing: Bool
        let isBackgroundVisible: Bool
    }

    let pageCache: ReaderPDFPageCache
    let metadata: ReaderPDFMetadata
    let pageMode: ReaderPageMode
    @Binding var currentSpreadIndex: Int
    @Binding var isChromeVisible: Bool
    let isScrubbing: Bool
    let isBackgroundVisible: Bool
    let onPageTap: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var scrollPosition: ScrollPosition
    @State private var containerSize: CGSize
    @State private var pendingScrollTarget: Int?
    @State private var clearPendingTargetTask: Task<Void, Never>?
    @State private var isCurrentSpreadZoomed = false
    @State private var isCurrentSpreadSelectingText = false
    @State private var textSelectionDismissToken = 0

    private var spreadCount: Int {
        let stride = pageMode.pagesPerSpread
        return max(1, (metadata.pageCount + stride - 1) / stride)
    }

    private var slotSize: CGSize {
        ReaderSpreadMetrics.pageSlotSize(for: containerSize, pageMode: pageMode)
    }

    private var showsScrubbingOverlay: Bool {
        isScrubbing || pendingScrollTarget != nil
    }

    init(
        pageCache: ReaderPDFPageCache,
        metadata: ReaderPDFMetadata,
        pageMode: ReaderPageMode,
        initialSpreadIndex: Int,
        initialContainerSize: CGSize = .zero,
        currentSpreadIndex: Binding<Int>,
        isChromeVisible: Binding<Bool>,
        isScrubbing: Bool,
        isBackgroundVisible: Bool,
        onPageTap: @escaping () -> Void
    ) {
        self.pageCache = pageCache
        self.metadata = metadata
        self.pageMode = pageMode
        self._currentSpreadIndex = currentSpreadIndex
        self._isChromeVisible = isChromeVisible
        self.isScrubbing = isScrubbing
        self.isBackgroundVisible = isBackgroundVisible
        self.onPageTap = onPageTap
        let stride = pageMode.pagesPerSpread
        let maxSpread = max(0, max(1, (metadata.pageCount + stride - 1) / stride) - 1)
        let clampedInitialSpread = min(max(0, initialSpreadIndex), maxSpread)
        self._scrollPosition = State(initialValue: ScrollPosition(id: clampedInitialSpread))
        self._containerSize = State(initialValue: initialContainerSize)
    }

    var body: some View {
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
                            isBackgroundVisible: isBackgroundVisible,
                            isActiveSpread: spreadIndex == currentSpreadIndex,
                            shouldResetZoom: isScrubbing || pendingScrollTarget != nil,
                            isTextSelectionEnabled: true,
                            textSelectionDismissToken: textSelectionDismissToken,
                            onBeginZooming: {
                                if isChromeVisible {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        isChromeVisible = false
                                    }
                                }
                            },
                            onZoomStateChanged: { zoomed in
                                guard spreadIndex == currentSpreadIndex else { return }
                                if isCurrentSpreadZoomed != zoomed {
                                    isCurrentSpreadZoomed = zoomed
                                }
                            },
                            onTextSelectionChanged: { selecting in
                                guard spreadIndex == currentSpreadIndex else { return }
                                if selecting && isChromeVisible {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        isChromeVisible = false
                                    }
                                }
                                if isCurrentSpreadSelectingText != selecting {
                                    isCurrentSpreadSelectingText = selecting
                                }
                            },
                            onPageTap: onPageTap
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(spreadIndex)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .scrollPosition($scrollPosition)
            .scrollDisabled(isCurrentSpreadZoomed)
            .opacity(showsScrubbingOverlay ? 0 : 1)

            if showsScrubbingOverlay {
                ZStack {
                    if !isBackgroundVisible {
                        Color.white
                    }
                    ReaderPDFSpreadView(
                        spreadIndex: currentSpreadIndex,
                        pageCount: metadata.pageCount,
                        pageMode: pageMode,
                        defaultAspectRatio: metadata.defaultAspectRatio,
                        pageCache: pageCache,
                        slotSize: slotSize,
                        displayScale: displayScale,
                        preferPreviewOnly: isScrubbing,
                        isBackgroundVisible: isBackgroundVisible
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    onPageTap()
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            if containerSize != newSize {
                containerSize = newSize
            }
        }
        .onChange(of: scrollPosition.viewID(type: Int.self)) { _, newSpreadID in
            guard !isScrubbing else { return }
            guard let newSpreadID, (0..<spreadCount).contains(newSpreadID) else { return }

            if let target = pendingScrollTarget {
                if newSpreadID == target {
                    clearPendingTarget()
                }
                return
            }

            if currentSpreadIndex != newSpreadID {
                isCurrentSpreadZoomed = false
                isCurrentSpreadSelectingText = false
                currentSpreadIndex = newSpreadID
            }
        }
        .onChange(of: isScrubbing) { wasScrubbing, nowScrubbing in
            if nowScrubbing {
                isCurrentSpreadZoomed = false
                isCurrentSpreadSelectingText = false
            }
            if wasScrubbing && !nowScrubbing {
                jumpScrollView(to: currentSpreadIndex)
            }
        }
        .onChange(of: currentSpreadIndex) { _, newSpreadIndex in
            isCurrentSpreadZoomed = false
            isCurrentSpreadSelectingText = false
            guard !isScrubbing else { return }
            guard (0..<spreadCount).contains(newSpreadIndex) else { return }
            if scrollPosition.viewID(type: Int.self) != newSpreadIndex {
                jumpScrollView(to: newSpreadIndex)
            }
        }
        .onScrollPhaseChange { _, newPhase in
            if newPhase == .interacting {
                clearPendingTarget()
                if isCurrentSpreadSelectingText {
                    isCurrentSpreadSelectingText = false
                    textSelectionDismissToken &+= 1
                }
                if isChromeVisible {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isChromeVisible = false
                    }
                }
            }
        }
        .onDisappear {
            clearPendingTargetTask?.cancel()
            clearPendingTargetTask = nil
        }
        .task(
            id: PrefetchKey(
                spreadIndex: currentSpreadIndex,
                pageMode: pageMode,
                slotWidth: Int(slotSize.width),
                slotHeight: Int(slotSize.height),
                displayScale: displayScale,
                isScrubbing: isScrubbing,
                isBackgroundVisible: isBackgroundVisible
            )
        ) {
            if isScrubbing {
                pageCache.cancelPrefetch()
                return
            }
            pageCache.prefetchAdjacentSpreads(
                around: currentSpreadIndex,
                pageCount: metadata.pageCount,
                slotSize: slotSize,
                scale: displayScale,
                pagesPerSpread: pageMode.pagesPerSpread,
                transparentPaper: isBackgroundVisible
            )
        }
    }

    private func jumpScrollView(to targetSpreadIndex: Int) {
        guard (0..<spreadCount).contains(targetSpreadIndex) else { return }
        if scrollPosition.viewID(type: Int.self) == targetSpreadIndex {
            clearPendingTarget()
            return
        }

        pendingScrollTarget = targetSpreadIndex
        scrollPosition.scrollTo(id: targetSpreadIndex)

        clearPendingTargetTask?.cancel()
        clearPendingTargetTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            pendingScrollTarget = nil
            clearPendingTargetTask = nil
        }
    }

    private func clearPendingTarget() {
        clearPendingTargetTask?.cancel()
        clearPendingTargetTask = nil
        pendingScrollTarget = nil
    }
}

struct ReaderPDFSpreadView: View {
    let spreadIndex: Int
    let pageCount: Int
    let pageMode: ReaderPageMode
    let defaultAspectRatio: CGFloat
    let pageCache: ReaderPDFPageCache
    let slotSize: CGSize
    let displayScale: CGFloat
    let preferPreviewOnly: Bool
    let isBackgroundVisible: Bool
    var showsOpaquePlaceholder: Bool = true

    private var leftPageIndex: Int {
        spreadIndex * pageMode.pagesPerSpread
    }

    private var rightPageIndex: Int? {
        guard pageMode == .twoPage else { return nil }
        let candidate = spreadIndex * 2 + 1
        return candidate < pageCount ? candidate : nil
    }

    var body: some View {
        Group {
            switch pageMode {
            case .twoPage:
                HStack(spacing: 0) {
                    ZStack(alignment: .trailing) {
                        Color.clear
                        if leftPageIndex < pageCount {
                            ReaderPDFPageView(
                                pageIndex: leftPageIndex,
                                defaultAspectRatio: defaultAspectRatio,
                                slotSize: slotSize,
                                displayScale: displayScale,
                                pageCache: pageCache,
                                spineEdge: .trailing,
                                preferPreviewOnly: preferPreviewOnly,
                                isBackgroundVisible: isBackgroundVisible,
                                showsOpaquePlaceholder: showsOpaquePlaceholder
                            )
                        }
                    }
                    .frame(width: slotSize.width, height: slotSize.height, alignment: .trailing)

                    ZStack(alignment: .leading) {
                        Color.clear
                        if let rightPageIndex {
                            ReaderPDFPageView(
                                pageIndex: rightPageIndex,
                                defaultAspectRatio: defaultAspectRatio,
                                slotSize: slotSize,
                                displayScale: displayScale,
                                pageCache: pageCache,
                                spineEdge: .leading,
                                preferPreviewOnly: preferPreviewOnly,
                                isBackgroundVisible: isBackgroundVisible,
                                showsOpaquePlaceholder: showsOpaquePlaceholder
                            )
                        }
                    }
                    .frame(width: slotSize.width, height: slotSize.height, alignment: .leading)
                }

            case .singlePage:
                ZStack {
                    Color.clear
                    if leftPageIndex < pageCount {
                        ReaderPDFPageView(
                            pageIndex: leftPageIndex,
                            defaultAspectRatio: defaultAspectRatio,
                            slotSize: slotSize,
                            displayScale: displayScale,
                            pageCache: pageCache,
                            spineEdge: nil,
                            preferPreviewOnly: preferPreviewOnly,
                            isBackgroundVisible: isBackgroundVisible,
                            showsOpaquePlaceholder: showsOpaquePlaceholder
                        )
                    }
                }
                .frame(width: slotSize.width, height: slotSize.height, alignment: .center)
            }
        }
        .padding(.horizontal, ReaderSpreadMetrics.horizontalPadding)
        .padding(.vertical, ReaderSpreadMetrics.verticalPadding)
    }
}
