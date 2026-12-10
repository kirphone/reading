import CoreGraphics
import Foundation
import QuartzCore
import UIKit
import WebKit

/// Dedicated lightweight overlay hosting a single reusable WKWebView + RAM preview layer
/// for responsive live page scrubbing across EPUB chapters without thrashing UIPageViewController.
@MainActor
final class ReaderEPUBScrubOverlayView: UIView {
    let package: ReaderEPUBPackage
    let previewCache: ReaderEPUBScrubPreviewCache

    var geometry: ReaderEPUBSpreadGeometry
    var fontSize: Int
    var isBackgroundVisible: Bool

    var onContentBecameVisible: (() -> Void)?
    var onFragmentColumnsMeasured: ((Int, [String: Int]) -> Void)?

    let backgroundMaskView = UIView()
    let paperContainerView = UIView()
    let leftPaperView = UIView()
    let rightPaperView = UIView()
    let previewImageView = UIImageView()
    let spineClipContainer = UIView()
    let spineShadowContainer = UIView()
    let leftSpineGradient = CAGradientLayer()
    let rightSpineGradient = CAGradientLayer()
    let spineHairline = UIView()

    var webView: WKWebView!
    var contentController: WKUserContentController!

    var hasVisibleContent = false
    var loadedSpineIndex: Int?
    var loadedColumnCount: Int = 1
    var loadedSpreadCount: Int = 1
    var displayedLocalSpreadIndex: Int = 0

    var inFlightSpineIndex: Int?
    var inFlightTarget: ReaderEPUBScrubTarget?
    var inFlightStartedAt: ContinuousClock.Instant?
    var hasPaintedInFlightChapter = false
    var desiredTarget: ReaderEPUBScrubTarget?

    var stallTimeoutTask: Task<Void, Never>?
    var nextChapterTask: Task<Void, Never>?
    var snapshotTask: Task<Void, Never>?
    var didReportFragmentsForSpine: Set<Int> = []

    init(
        package: ReaderEPUBPackage,
        previewCache: ReaderEPUBScrubPreviewCache,
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int,
        isBackgroundVisible: Bool
    ) {
        self.package = package
        self.previewCache = previewCache
        self.geometry = geometry
        self.fontSize = ReaderEPUBTypography.clamped(fontSize)
        self.isBackgroundVisible = isBackgroundVisible
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        setupViews()
        reconfigureUserScripts()
        applyBackgroundAppearance()
        layoutSpreadViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundMaskView.frame = bounds
        layoutSpreadViews()
    }

    var currentLayoutKey: ReaderEPUBScrubPreviewCache.LayoutKey {
        ReaderEPUBScrubPreviewCache.LayoutKey(
            spreadWidth: geometry.spreadWidth,
            spreadHeight: geometry.spreadHeight,
            pageMode: geometry.pageMode,
            fontSize: fontSize,
            isBackgroundVisible: isBackgroundVisible
        )
    }

    func updateConfiguration(
        geometry newGeometry: ReaderEPUBSpreadGeometry,
        fontSize newFontSize: Int,
        isBackgroundVisible newBackgroundVisible: Bool
    ) {
        let clampedFont = ReaderEPUBTypography.clamped(newFontSize)
        let layoutChanged = (newGeometry.isValid && newGeometry != geometry) || clampedFont != fontSize
        let backgroundChanged = newBackgroundVisible != isBackgroundVisible
        guard layoutChanged || backgroundChanged else { return }

        if newGeometry.isValid {
            geometry = newGeometry
        }
        fontSize = clampedFont
        isBackgroundVisible = newBackgroundVisible
        previewCache.invalidateIfLayoutChanged(currentLayoutKey)
        reconfigureUserScripts()
        applyBackgroundAppearance()
        layoutSpreadViews()

        if layoutChanged {
            stopInFlightAndResetLoadedState()
            didReportFragmentsForSpine.removeAll()
        } else if backgroundChanged {
            if loadedSpineIndex != nil {
                let js = "window.__readingSetTransparentBackground && window.__readingSetTransparentBackground(\(isBackgroundVisible ? "true" : "false"));"
                webView.evaluateJavaScript(js, completionHandler: nil)
                updatePaperAndSpine(columnCount: loadedColumnCount, localSpreadIndex: displayedLocalSpreadIndex)
            }
            if !previewImageView.isHidden {
                previewImageView.isHidden = true
                previewImageView.image = nil
            }
        }
    }

    func scrub(to target: ReaderEPUBScrubTarget) {
        guard geometry.isValid, package.spineItems.indices.contains(target.spineIndex) else { return }
        desiredTarget = target
        previewCache.invalidateIfLayoutChanged(currentLayoutKey)

        // Fast path: chapter is already loaded in our reusable WKWebView -> 0 ms synchronous scroll.
        if loadedSpineIndex == target.spineIndex && inFlightSpineIndex == nil {
            nextChapterTask?.cancel()
            nextChapterTask = nil
            let resolvedSpread = resolveSpreadIndex(
                for: target,
                spreadCount: loadedSpreadCount
            )
            applyLoadedChapterScroll(localSpreadIndex: resolvedSpread, useJSSync: false)
            previewImageView.isHidden = true
            webView.alpha = 1
            updatePaperAndSpine(columnCount: loadedColumnCount, localSpreadIndex: resolvedSpread)
            markContentVisibleIfNeeded()
            scheduleOpportunisticSnapshot(
                spineIndex: target.spineIndex,
                localSpreadIndex: resolvedSpread,
                columnCount: loadedColumnCount
            )
            return
        }

        // Cross-chapter path: show RAM-cached preview instantaneously if available while live WebView loads.
        snapshotTask?.cancel()
        snapshotTask = nil
        if let cached = previewCache.entry(
            forSpineIndex: target.spineIndex,
            localSpreadIndex: target.localSpreadIndex,
            layoutKey: currentLayoutKey
        ) {
            previewImageView.image = cached.image
            previewImageView.isHidden = false
            webView.alpha = 0
            updatePaperAndSpine(columnCount: cached.columnCount, localSpreadIndex: target.localSpreadIndex)
            markContentVisibleIfNeeded()
        }

        if let currentLoadingSpine = inFlightSpineIndex {
            if currentLoadingSpine == target.spineIndex {
                // Already loading this chapter; update target spread so it lands on the latest page.
                inFlightTarget = target
                return
            }
            // Non-preemptive latest-wins: let fast loads (~20-45ms) paint so live frames stream
            // continuously while dragging; only preempt if the in-flight load stalled.
            if let startedAt = inFlightStartedAt,
               ContinuousClock.now - startedAt > .milliseconds(240) {
                startLoading(target: target)
            }
            return
        }

        nextChapterTask?.cancel()
        nextChapterTask = nil
        startLoading(target: target)
    }

    func pauseWork() {
        stallTimeoutTask?.cancel()
        stallTimeoutTask = nil
        nextChapterTask?.cancel()
        nextChapterTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        desiredTarget = nil
        if inFlightSpineIndex != nil {
            webView.stopLoading()
            inFlightSpineIndex = nil
            inFlightTarget = nil
            inFlightStartedAt = nil
            hasPaintedInFlightChapter = false
        }
    }

    func resetVisibilityState() {
        hasVisibleContent = false
        previewImageView.isHidden = true
        previewImageView.image = nil
    }

    func teardown() {
        pauseWork()
        loadedSpineIndex = nil
        hasVisibleContent = false
        previewImageView.image = nil
        previewImageView.isHidden = true
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        contentController?.removeScriptMessageHandler(forName: ReaderEPUBWebScript.scrubMessageHandlerName)
        contentController?.removeAllUserScripts()
    }

    // MARK: - Setup & Layout

    private func setupViews() {
        backgroundMaskView.isUserInteractionEnabled = false
        addSubview(backgroundMaskView)

        paperContainerView.backgroundColor = .clear
        paperContainerView.isUserInteractionEnabled = false
        addSubview(paperContainerView)

        ReaderEPUBPaperStyle.configurePaperView(leftPaperView)
        ReaderEPUBPaperStyle.configurePaperView(rightPaperView)

        paperContainerView.addSubview(leftPaperView)
        paperContainerView.addSubview(rightPaperView)

        let controller = WKUserContentController()
        let proxy = WeakScriptMessageHandler(target: self)
        controller.add(proxy, name: ReaderEPUBWebScript.scrubMessageHandlerName)
        self.contentController = controller

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isUserInteractionEnabled = false
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.isPagingEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = self
        webView.alpha = 0
        paperContainerView.addSubview(webView)

        previewImageView.contentMode = .scaleAspectFit
        previewImageView.backgroundColor = .clear
        previewImageView.isHidden = true
        paperContainerView.addSubview(previewImageView)

        ReaderEPUBPaperStyle.configureSpineShadow(
            clipContainer: spineClipContainer,
            shadowContainer: spineShadowContainer,
            leftGradient: leftSpineGradient,
            rightGradient: rightSpineGradient,
            hairline: spineHairline,
            in: paperContainerView
        )
    }

    private func reconfigureUserScripts() {
        guard geometry.isValid else { return }
        contentController.removeAllUserScripts()
        let source = ReaderEPUBWebScript.scrubBootstrapScript(
            geometry: geometry,
            fontSize: fontSize,
            transparentBackground: isBackgroundVisible
        )
        let script = WKUserScript(
            source: source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        contentController.addUserScript(script)
    }

    private func applyBackgroundAppearance() {
        backgroundMaskView.backgroundColor = isBackgroundVisible ? .clear : .white
        updatePaperAndSpine(columnCount: loadedColumnCount, localSpreadIndex: displayedLocalSpreadIndex)
    }

    private func layoutSpreadViews() {
        guard geometry.isValid else { return }
        let spreadW = CGFloat(geometry.spreadWidth)
        let spreadH = CGFloat(geometry.spreadHeight)
        let originX = floor((bounds.width - spreadW) * 0.5)
        let originY = floor((bounds.height - spreadH) * 0.5)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        paperContainerView.frame = CGRect(x: originX, y: originY, width: spreadW, height: spreadH)

        switch geometry.pageMode {
        case .twoPage:
            let pageW = CGFloat(geometry.pageWidth)
            leftPaperView.frame = CGRect(x: 0, y: 0, width: pageW, height: spreadH)
            rightPaperView.frame = CGRect(x: pageW, y: 0, width: pageW, height: spreadH)
            leftPaperView.isHidden = false
            rightPaperView.isHidden = false

        case .singlePage:
            let paperFrame = CGRect(
                x: CGFloat(geometry.paperOriginX),
                y: 0,
                width: CGFloat(geometry.paperWidth),
                height: spreadH
            )
            leftPaperView.frame = paperFrame
            leftPaperView.isHidden = false
            rightPaperView.isHidden = true
        }

        let contentBounds = CGRect(x: 0, y: 0, width: spreadW, height: spreadH)
        webView.frame = contentBounds
        previewImageView.frame = contentBounds
        spineClipContainer.frame = contentBounds

        if geometry.pageMode == .twoPage {
            let pageW = CGFloat(geometry.pageWidth)
            let gradientWidth: CGFloat = 18
            let hairlineWidth: CGFloat = 0.5
            spineShadowContainer.frame = CGRect(
                x: pageW - gradientWidth,
                y: 0,
                width: gradientWidth * 2,
                height: spreadH
            )
            leftSpineGradient.frame = CGRect(x: 0, y: 0, width: gradientWidth, height: spreadH)
            rightSpineGradient.frame = CGRect(x: gradientWidth, y: 0, width: gradientWidth, height: spreadH)
            spineHairline.frame = CGRect(
                x: gradientWidth - hairlineWidth * 0.5,
                y: 0,
                width: hairlineWidth,
                height: spreadH
            )
        }

        CATransaction.commit()
    }

    func updatePaperAndSpine(columnCount: Int, localSpreadIndex: Int) {
        switch geometry.pageMode {
        case .singlePage:
            let cardColor: UIColor = isBackgroundVisible ? .clear : .white
            leftPaperView.backgroundColor = cardColor
            leftPaperView.isHidden = false
            rightPaperView.isHidden = true
            spineShadowContainer.isHidden = true

        case .twoPage:
            let showsRightPage = (localSpreadIndex * 2 + 1) < max(1, columnCount)
            ReaderEPUBPaperStyle.applyTwoPageAppearance(
                leftPaperView: leftPaperView,
                rightPaperView: rightPaperView,
                isBackgroundVisible: isBackgroundVisible,
                showRightPaper: showsRightPage
            )
            spineShadowContainer.isHidden = !showsRightPage
        }
    }
}
