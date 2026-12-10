import CoreGraphics
import Foundation
import QuartzCore
import UIKit
import WebKit

extension ReaderEPUBChapterViewController {
    func scheduleLayoutAndPosition() {
        layoutTask?.cancel()
        let taskID = UUID()
        activeLayoutTaskID = taskID
        updateSinglePagePaperCardPositions()
        layoutTask = Task { @MainActor [weak self] in
            await self?.applyLayoutAndPosition(taskID: taskID)
        }
    }

    // MARK: - Setup

    func setupOuterTapRecognizer() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleOuterTap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    @objc func handleOuterTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: view)
        if !paperContainerView.frame.contains(point) {
            cancelPendingTap()
            onTapPage()
        }
    }

    @objc func handleWebDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard isDocumentReadyForScrubbing, geometry.isValid, let webView else { return }
        cancelPendingTap()
        pendingDoubleTapFinalizeTask?.cancel()
        pendingDoubleTapFinalizeTask = nil
        lastDoubleTapTimestamp = CACurrentMediaTime()

        let scrollView = webView.scrollView
        let baseline = max(baseZoomScale, 0.001)
        let currentRelativeZoom = relativeZoomScale(for: scrollView)
        let spreadW = CGFloat(geometry.spreadWidth)
        let spreadH = CGFloat(geometry.spreadHeight)
        guard spreadW > 0, spreadH > 0 else { return }

        if currentRelativeZoom > 1.05 {
            // Smoothly zoom out and align directly to the active spread in a single animation.
            let visibleCenterDocX = (scrollView.contentOffset.x + spreadW * 0.5) / currentRelativeZoom
            let rawSpread = Int(floor(visibleCenterDocX / spreadW))
            let targetSpread = min(max(0, rawSpread), max(0, spreadCountInChapter - 1))
            let targetRect = CGRect(
                x: (CGFloat(targetSpread) * spreadW) / baseline,
                y: 0,
                width: spreadW / baseline,
                height: spreadH / baseline
            )
            scrollView.zoom(to: targetRect, animated: true)

            pendingDoubleTapFinalizeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(360))
                guard !Task.isCancelled, let self, let webView = self.webView else { return }
                self.pendingDoubleTapFinalizeTask = nil
                self.finalizeZoomStateAfterAnimation(for: webView.scrollView)
            }
            return
        }

        let maxRelative = max(1.0, scrollView.maximumZoomScale / baseline)
        let targetRelative: CGFloat
        if maxRelative > 1.05 {
            targetRelative = min(maxRelative, 2.25)
        } else {
            scrollView.maximumZoomScale = baseline * 3.0
            targetRelative = 2.25
        }
        let targetZoomScale = baseline * targetRelative

        setWebScrollActive(false)
        onStartDragging()
        scrollView.isPagingEnabled = false
        scrollView.isScrollEnabled = true
        setZoomedState(true)

        let tapInWebView = recognizer.location(in: webView)
        let currentZoomScale = max(scrollView.zoomScale, 0.001)
        let tapInZoomView = CGPoint(
            x: (scrollView.contentOffset.x + tapInWebView.x) / currentZoomScale,
            y: (scrollView.contentOffset.y + tapInWebView.y) / currentZoomScale
        )
        let zoomWidth = webView.bounds.width / targetZoomScale
        let zoomHeight = webView.bounds.height / targetZoomScale

        let totalContentWidth = max(spreadW * CGFloat(spreadCountInChapter), webView.bounds.width) / baseline
        let totalContentHeight = spreadH / baseline
        let clampedOriginX = min(
            max(0, tapInZoomView.x - zoomWidth * 0.5),
            max(0, totalContentWidth - zoomWidth)
        )
        let clampedOriginY = min(
            max(0, tapInZoomView.y - zoomHeight * 0.5),
            max(0, totalContentHeight - zoomHeight)
        )
        let zoomRect = CGRect(
            x: clampedOriginX,
            y: clampedOriginY,
            width: zoomWidth,
            height: zoomHeight
        )
        scrollView.zoom(to: zoomRect, animated: true)

        pendingDoubleTapFinalizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, let self, let webView = self.webView else { return }
            self.pendingDoubleTapFinalizeTask = nil
            self.finalizeZoomStateAfterAnimation(for: webView.scrollView)
        }
    }

    func setupPaperLayers() {
        paperContainerView.backgroundColor = .clear
        view.addSubview(paperContainerView)

        ReaderEPUBPaperStyle.configurePaperView(leftPaperView)
        ReaderEPUBPaperStyle.configurePaperView(rightPaperView)

        paperContainerView.addSubview(leftPaperView)
        paperContainerView.addSubview(rightPaperView)
    }

    func setupWebView() {
        let contentController = WKUserContentController()
        let proxy = WeakScriptMessageHandler(target: self)
        contentController.add(proxy, name: ReaderEPUBWebScript.messageHandlerName)
        contentController.addUserScript(
            WKUserScript(
                source: ReaderEPUBWebScript.plainTextCopyScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isPagingEnabled = true
        webView.scrollView.bounces = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.delegate = self
        webView.navigationDelegate = self
        webView.alpha = 0

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleWebDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delaysTouchesBegan = false
        doubleTap.delaysTouchesEnded = false
        doubleTap.delegate = self
        webView.addGestureRecognizer(doubleTap)
        webDoubleTapRecognizer = doubleTap

        paperContainerView.addSubview(webView)
    }

    func setupSpineShadow() {
        ReaderEPUBPaperStyle.configureSpineShadow(
            clipContainer: spineClipContainer,
            shadowContainer: spineShadowContainer,
            leftGradient: leftSpineGradient,
            rightGradient: rightSpineGradient,
            hairline: spineHairline,
            in: paperContainerView
        )
    }

    func setupActivityIndicator() {
        activityIndicator.hidesWhenStopped = true
        activityIndicator.color = UIColor(white: 0.45, alpha: 1)
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        paperContainerView.addSubview(activityIndicator)
        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: paperContainerView.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: paperContainerView.centerYAnchor)
        ])
    }

    // MARK: - Paper & Spine Layout

    func applyPaperAppearance() {
        switch geometry.pageMode {
        case .singlePage:
            let cardColor: UIColor = isBackgroundVisible ? .clear : .white
            leftPaperView.backgroundColor = cardColor
            rightPaperView.backgroundColor = cardColor
            updateSinglePagePaperCardPositions()

        case .twoPage:
            let showsRightPage = (currentLocalSpreadIndex * 2 + 1) < columnCountInChapter || !isDocumentReady
            ReaderEPUBPaperStyle.applyTwoPageAppearance(
                leftPaperView: leftPaperView,
                rightPaperView: rightPaperView,
                isBackgroundVisible: isBackgroundVisible,
                showRightPaper: showsRightPage || isZoomed
            )
        }
        updateSpineShadowPosition()
    }

    func layoutSpreadViews() {
        guard geometry.isValid else { return }

        let spreadW = CGFloat(geometry.spreadWidth)
        let spreadH = CGFloat(geometry.spreadHeight)
        let originX = floor((view.bounds.width - spreadW) * 0.5)
        let originY = floor((view.bounds.height - spreadH) * 0.5)

        paperContainerView.frame = CGRect(x: originX, y: originY, width: spreadW, height: spreadH)

        switch geometry.pageMode {
        case .twoPage:
            let pageW = CGFloat(geometry.pageWidth)
            leftPaperView.frame = CGRect(x: 0, y: 0, width: pageW, height: spreadH)
            rightPaperView.frame = CGRect(x: pageW, y: 0, width: pageW, height: spreadH)
            leftPaperView.isHidden = false
            rightPaperView.isHidden = false

        case .singlePage:
            updateSinglePagePaperCardPositions()
        }

        webView.frame = CGRect(x: 0, y: 0, width: spreadW, height: spreadH)
        spineClipContainer.frame = CGRect(x: 0, y: 0, width: spreadW, height: spreadH)

        updateSpineShadowPosition()
    }

    /// Positions up to two single-page paper cards in document space so each page's paper
    /// slides smoothly across the entire screen together with its text during horizontal paging
    /// and matches inter-chapter UIPageViewController transitions seamlessly.
    func updateSinglePagePaperCardPositions() {
        guard geometry.isValid, geometry.pageMode == .singlePage else { return }

        let spreadW = CGFloat(geometry.spreadWidth)
        let spreadH = CGFloat(geometry.spreadHeight)
        let paperW = CGFloat(geometry.paperWidth)
        let paperOriginX = CGFloat(geometry.paperOriginX)
        guard spreadW > 0, spreadH > 0, paperW > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if !isDocumentReady || webView == nil || activeLayoutTaskID != nil {
            let centeredFrame = CGRect(x: paperOriginX, y: 0, width: paperW, height: spreadH)
            if leftPaperView.frame != centeredFrame {
                leftPaperView.frame = centeredFrame
            }
            leftPaperView.isHidden = false
            rightPaperView.isHidden = true
            CATransaction.commit()
            return
        }

        let scrollView = webView.scrollView
        let relativeZoom = relativeZoomScale(for: scrollView)
        let offset = scrollView.contentOffset

        let leftmostDocX = offset.x / relativeZoom
        let firstPage = Int(floor(leftmostDocX / spreadW))
        let secondPage = firstPage + 1

        let scaledPaperW = paperW * relativeZoom
        let cardTop = max(0, -offset.y)
        let cardBottom = min(spreadH, -offset.y + spreadH * relativeZoom)
        let cardHeight = max(0, cardBottom - cardTop)

        func configureCard(_ cardView: UIView, forPageIndex pageIndex: Int) {
            guard cardHeight > 0, (0..<spreadCountInChapter).contains(pageIndex) else {
                cardView.isHidden = true
                return
            }
            let docX = CGFloat(pageIndex) * spreadW + paperOriginX
            let screenX = docX * relativeZoom - offset.x
            let frame = CGRect(x: screenX, y: cardTop, width: scaledPaperW, height: cardHeight)
            if frame.maxX < -24 || frame.minX > spreadW + 24 {
                cardView.isHidden = true
                return
            }
            cardView.isHidden = false
            if cardView.frame != frame {
                cardView.frame = frame
            }
        }

        configureCard(leftPaperView, forPageIndex: firstPage)
        configureCard(rightPaperView, forPageIndex: secondPage)

        CATransaction.commit()
    }

    func relativeZoomScale(for scrollView: UIScrollView) -> CGFloat {
        let baseline = max(baseZoomScale, 0.001)
        return max(0.01, scrollView.zoomScale / baseline)
    }

    func setZoomedState(_ zoomed: Bool) {
        guard isZoomed != zoomed else { return }
        isZoomed = zoomed
        onZoomStateChanged(zoomed)
        applyPaperAppearance()
    }

    /// Positions the book-binding spine shadow in document space so it moves and scales
    /// naturally with the spread seam when zooming or panning instead of sticking to screen center.
    func updateSpineShadowPosition() {
        guard geometry.isValid, let webView else { return }
        guard geometry.pageMode == .twoPage else {
            spineShadowContainer.isHidden = true
            return
        }

        let spreadW = CGFloat(geometry.spreadWidth)
        let pageW = CGFloat(geometry.pageWidth)
        let spreadH = CGFloat(geometry.spreadHeight)
        guard spreadW > 0, spreadH > 0 else { return }

        let scrollView = webView.scrollView
        let relativeZoom = relativeZoomScale(for: scrollView)
        let offset = scrollView.contentOffset

        let visibleCenterDocX = (offset.x + spreadW * 0.5) / relativeZoom
        let rawSpread = Int(floor(visibleCenterDocX / spreadW))
        let spreadIndex = min(max(0, rawSpread), max(0, spreadCountInChapter - 1))

        let spreadHasRightPage = (spreadIndex * 2 + 1) < columnCountInChapter || !isDocumentReady
        guard spreadHasRightPage else {
            spineShadowContainer.isHidden = true
            return
        }

        let spineDocX = CGFloat(spreadIndex) * spreadW + pageW
        let spineScreenX = spineDocX * relativeZoom - offset.x
        let gradientWidth = 18 * relativeZoom
        let hairlineWidth = max(0.5, 0.5 * relativeZoom)

        if spineScreenX + gradientWidth < -1 || spineScreenX - gradientWidth > spreadW + 1 {
            spineShadowContainer.isHidden = true
            return
        }

        spineShadowContainer.isHidden = false
        let spineHeight = spreadH * relativeZoom
        let spineOriginY = -offset.y

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spineShadowContainer.frame = CGRect(
            x: spineScreenX - gradientWidth,
            y: spineOriginY,
            width: gradientWidth * 2,
            height: spineHeight
        )
        leftSpineGradient.frame = CGRect(x: 0, y: 0, width: gradientWidth, height: spineHeight)
        rightSpineGradient.frame = CGRect(x: gradientWidth, y: 0, width: gradientWidth, height: spineHeight)
        spineHairline.frame = CGRect(
            x: gradientWidth - hairlineWidth * 0.5,
            y: 0,
            width: hairlineWidth,
            height: spineHeight
        )
        CATransaction.commit()
    }

    // MARK: - Loading & Async Alignment

    func loadChapter() {
        guard package.spineItems.indices.contains(spineIndex) else { return }
        layoutTask?.cancel()
        layoutTask = nil
        activeLayoutTaskID = nil
        didFailInitialLoad = false
        hasFinishedWebNavigation = false
        isDocumentReady = false
        activityIndicator.startAnimating()
        let item = package.spineItems[spineIndex]
        webView.loadFileURL(item.fileURL, allowingReadAccessTo: package.extractedRootURL)
    }

    func applyLayoutAndPosition(taskID: UUID) async {
        guard geometry.isValid else {
            if activeLayoutTaskID == taskID {
                activeLayoutTaskID = nil
                layoutTask = nil
            }
            return
        }
        let setupJS = ReaderEPUBWebScript.setupScript(
            geometry: geometry,
            fontSize: fontSize,
            transparentBackground: isBackgroundVisible
        )
        _ = try? await webView.evaluateJavaScript(setupJS)

        // Allow WebKit one frame to reflow multi-column geometry before measuring.
        try? await Task.sleep(for: .milliseconds(30))
        guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }

        var measuredScrollWidth: CGFloat?
        if let metrics = try? await webView.evaluateJavaScript(
            "window.__readingMeasureLayout ? window.__readingMeasureLayout() : null"
        ) as? [String: Any] {
            let cols = (metrics["columnCount"] as? NSNumber)?.intValue ?? 1
            let spreads = (metrics["spreadCount"] as? NSNumber)?.intValue ?? 1
            let reportedScrollW = (metrics["actualScrollWidth"] as? NSNumber)?.doubleValue
            columnCountInChapter = max(1, cols)
            spreadCountInChapter = max(1, spreads)
            if let reportedScrollW, reportedScrollW > 0 {
                measuredScrollWidth = CGFloat(reportedScrollW)
            }
        } else {
            columnCountInChapter = 1
            spreadCountInChapter = 1
        }
        guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }

        let spreadW = CGFloat(geometry.spreadWidth)
        let targetContentWidth = CGFloat(spreadCountInChapter) * spreadW
        // Use the freshly measured DOM scrollWidth rather than scrollView.contentSize.width
        // (which may still reflect the previous font size/layout and under-compute trailingInset).
        let effectiveScrollWidth = measuredScrollWidth ?? max(spreadW, webView.scrollView.contentSize.width)
        let trailingInset: CGFloat = spreadCountInChapter > 1
            ? min(spreadW, max(0, targetContentWidth - effectiveScrollWidth))
            : 0

        isApplyingProgrammaticScroll = true
        webView.scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: trailingInset)
        webView.scrollView.isPagingEnabled = true
        webView.scrollView.isScrollEnabled = spreadCountInChapter > 1
        baseZoomScale = max(webView.scrollView.zoomScale, 0.001)
        setZoomedState(false)
        isApplyingProgrammaticScroll = false

        await measureTOCFragmentColumns()
        guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }

        let initialTargetSpread = await resolvePendingAlignmentSpreadIndex()
        guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }

        let initialTargetX = CGFloat(initialTargetSpread) * spreadW
        _ = try? await webView.evaluateJavaScript("window.scrollTo(\(Int(initialTargetX.rounded())), 0);")
        guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }

        // Wait briefly for WebContent IPC to sync scrollView.contentSize so UIKit does not clamp
        // the initial offset back to 0 on the very first touch/swipe in a multi-page chapter.
        if spreadCountInChapter > 1 {
            let minExpectedContentWidth = max(spreadW, CGFloat(spreadCountInChapter - 1) * spreadW + 1)
            for _ in 0..<10 {
                if webView.scrollView.contentSize.width >= minExpectedContentWidth {
                    break
                }
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }
            }
            let actualContentWidth = webView.scrollView.contentSize.width
            if actualContentWidth >= minExpectedContentWidth {
                let syncedTrailingInset = min(spreadW, max(0, targetContentWidth - actualContentWidth))
                if abs(webView.scrollView.contentInset.right - syncedTrailingInset) > 0.5 {
                    isApplyingProgrammaticScroll = true
                    webView.scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: syncedTrailingInset)
                    isApplyingProgrammaticScroll = false
                }
            }
        }

        // Re-check pendingAlignment in case scrollTo(...) updated it while awaiting WebKit JS.
        let finalTargetSpread = resolvedNonFragmentSpreadIndex(for: pendingAlignment) ?? initialTargetSpread
        let finalTargetOffset = CGPoint(x: CGFloat(finalTargetSpread) * spreadW, y: 0)
        if finalTargetSpread != initialTargetSpread {
            _ = try? await webView.evaluateJavaScript("window.scrollTo(\(Int(finalTargetOffset.x.rounded())), 0);")
            guard !Task.isCancelled, activeLayoutTaskID == taskID else { return }
        }

        currentLocalSpreadIndex = finalTargetSpread
        isWebScrollActive = false
        isApplyingProgrammaticScroll = true
        webView.scrollView.setContentOffset(finalTargetOffset, animated: false)
        isApplyingProgrammaticScroll = false

        didFailInitialLoad = false
        isDocumentReady = true
        activeLayoutTaskID = nil
        layoutTask = nil
        applyPaperAppearance()

        activityIndicator.stopAnimating()
        if webView.alpha < 1 {
            UIView.animate(withDuration: 0.14) {
                self.webView.alpha = 1
            }
        }
        onSpreadChanged(spineIndex, currentLocalSpreadIndex, columnCountInChapter)
        onDocumentReady(spineIndex)
    }

    func measureTOCFragmentColumns() async {
        let uniqueFragments = Array(
            Set(
                package.tableOfContents.compactMap { item -> String? in
                    guard item.spineIndex == spineIndex,
                          let fragment = item.fragment,
                          !fragment.isEmpty else {
                        return nil
                    }
                    return fragment
                }
            )
        )
        guard !uniqueFragments.isEmpty else {
            if !fragmentColumnIndices.isEmpty {
                fragmentColumnIndices = [:]
                onFragmentColumnsMeasured(spineIndex, [:])
            }
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: uniqueFragments),
              let jsonArray = String(data: data, encoding: .utf8) else {
            return
        }
        guard let rawResult = try? await webView.evaluateJavaScript(
            "window.__readingFragmentColumnIndices ? window.__readingFragmentColumnIndices(\(jsonArray)) : null"
        ) as? [String: Any] else {
            return
        }

        let maxColumn = max(0, columnCountInChapter - 1)
        var measured: [String: Int] = [:]
        for (fragment, value) in rawResult {
            if let number = value as? NSNumber {
                measured[fragment] = min(max(0, number.intValue), maxColumn)
            }
        }
        fragmentColumnIndices = measured
        onFragmentColumnsMeasured(spineIndex, measured)
    }

    func applyNonFragmentAlignmentSynchronously(
        _ alignment: InitialAlignment,
        animated: Bool
    ) {
        guard let targetSpread = resolvedNonFragmentSpreadIndex(for: alignment) else {
            return
        }
        applyTargetSpread(targetSpread, animated: animated)
    }

    func applyPendingAlignment(animated: Bool) async {
        let targetSpread = await resolvePendingAlignmentSpreadIndex()
        applyTargetSpread(targetSpread, animated: animated)
    }

    private func resolvePendingAlignmentSpreadIndex() async -> Int {
        if let resolved = resolvedNonFragmentSpreadIndex(for: pendingAlignment) {
            return resolved
        } else if case .fragment(let fragmentId) = pendingAlignment {
            let escaped = fragmentId
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            if let num = try? await webView.evaluateJavaScript(
                "window.__readingFragmentSpreadIndex ? window.__readingFragmentSpreadIndex('\(escaped)') : null"
            ) as? NSNumber {
                return min(max(0, num.intValue), max(0, spreadCountInChapter - 1))
            }
            return 0
        }
        return 0
    }

    private func resolvedNonFragmentSpreadIndex(for alignment: InitialAlignment) -> Int? {
        switch alignment {
        case .start:
            return 0
        case .end:
            return max(0, spreadCountInChapter - 1)
        case .progression(let value):
            let clamped = min(max(value, 0), 1)
            return spreadCountInChapter > 1
                ? min(spreadCountInChapter - 1, Int((clamped * Double(spreadCountInChapter - 1)).rounded()))
                : 0
        case .localSpread(let index):
            return min(max(0, index), max(0, spreadCountInChapter - 1))
        case .fragment:
            return nil
        }
    }

    func positionScrollViewReliably(to targetOffset: CGPoint, animated: Bool) {
        guard isViewLoaded, let webView else { return }
        if !animated {
            setWebScrollActive(false)
        }
        isApplyingProgrammaticScroll = true
        webView.scrollView.setContentOffset(targetOffset, animated: animated)
        isApplyingProgrammaticScroll = false
        if !animated {
            let targetX = Int(targetOffset.x.rounded())
            webView.evaluateJavaScript("window.scrollTo(\(targetX), 0);", completionHandler: nil)
        }
        updateSinglePagePaperCardPositions()
        updateSpineShadowPosition()
    }

    func reconcileScrollOffsetIfNeeded() {
        guard isViewLoaded,
              isDocumentReadyForScrubbing,
              !isZoomed,
              !isWebScrollActive,
              geometry.isValid,
              let webView,
              !webView.scrollView.isDragging,
              !webView.scrollView.isDecelerating else {
            return
        }
        let expectedX = CGFloat(currentLocalSpreadIndex) * CGFloat(geometry.spreadWidth)
        let currentOffset = webView.scrollView.contentOffset
        if abs(currentOffset.x - expectedX) > 1.0 || abs(currentOffset.y) > 1.0 {
            positionScrollViewReliably(to: CGPoint(x: expectedX, y: 0), animated: false)
            applyPaperAppearance()
        }
    }

    private func applyTargetSpread(_ targetSpread: Int, animated: Bool) {
        currentLocalSpreadIndex = targetSpread
        let targetOffset = CGPoint(x: CGFloat(targetSpread) * CGFloat(geometry.spreadWidth), y: 0)
        positionScrollViewReliably(to: targetOffset, animated: animated)
        applyPaperAppearance()
        onSpreadChanged(spineIndex, currentLocalSpreadIndex, columnCountInChapter)
    }
}
