import CoreGraphics
import Foundation
import UIKit
import WebKit

// MARK: - Single Chapter Spread View Controller

@MainActor
private final class ReaderEPUBChapterRootView: UIView {
    weak var marginSwipeTargetView: UIView?
    var shouldForwardMarginTouches: () -> Bool = { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self, shouldForwardMarginTouches(), let target = marginSwipeTargetView {
            return target
        }
        return hit
    }
}

@MainActor
final class ReaderEPUBChapterViewController: UIViewController {
    enum InitialAlignment: Equatable {
        case start
        case end
        case progression(Double)
        case localSpread(Int)
        case fragment(String)
    }

    let spineIndex: Int
    let package: ReaderEPUBPackage
    var pageMode: ReaderPageMode
    var geometry: ReaderEPUBSpreadGeometry
    var fontSize: Int
    var isBackgroundVisible: Bool
    var pendingAlignment: InitialAlignment

    let onTapPage: () -> Void
    let onStartDragging: () -> Void
    let onSpreadChanged: (Int, Int, Int) -> Void // (spineIndex, localSpreadIndex, columnCount)
    let onFragmentColumnsMeasured: (Int, [String: Int]) -> Void
    let onInternalLink: (EPUBLocation, Int, EPUBLocation) -> Void // (sourceLocation, sourceLocalSpread, targetLocation)
    let onZoomStateChanged: (Bool) -> Void
    let onDocumentReady: (Int) -> Void
    let onScrollActivityChanged: (Int) -> Void

    let paperContainerView = UIView()
    let leftPaperView = UIView()
    let rightPaperView = UIView()
    let spineClipContainer = UIView()
    let spineShadowContainer = UIView()
    let leftSpineGradient = CAGradientLayer()
    let rightSpineGradient = CAGradientLayer()
    let spineHairline = UIView()
    let activityIndicator = UIActivityIndicatorView(style: .medium)

    var webView: WKWebView!
    var hasFinishedWebNavigation = false
    var isDocumentReady = false
    var didFailInitialLoad = false
    var loadRetryCount = 0
    var isWebScrollActive = false
    var isDocumentReadyForScrubbing: Bool { isDocumentReady && activeLayoutTaskID == nil }
    var layoutTask: Task<Void, Never>?
    var activeLayoutTaskID: UUID?
    var currentLocalSpreadIndex: Int = 0
    var spreadCountInChapter: Int = 1
    var columnCountInChapter: Int = 1
    var fragmentColumnIndices: [String: Int] = [:]
    var isApplyingProgrammaticScroll = false
    var baseZoomScale: CGFloat = 1.0
    var isZoomed = false
    var pendingTapTask: Task<Void, Never>?
    var lastDoubleTapTimestamp: TimeInterval = 0
    var webDoubleTapRecognizer: UITapGestureRecognizer?
    var pendingDoubleTapFinalizeTask: Task<Void, Never>?

    var canPageToPreviousChapter: Bool {
        if didFailInitialLoad { return true }
        guard isDocumentReadyForScrubbing, !isZoomed, !isWebScrollActive, geometry.isValid else {
            return false
        }
        if spreadCountInChapter <= 1 { return true }
        guard currentLocalSpreadIndex <= 0, isViewLoaded, let webView else { return false }
        let scrollView = webView.scrollView
        if scrollView.isDragging || scrollView.isDecelerating { return false }
        return scrollView.contentOffset.x <= 2.0
    }

    var canPageToNextChapter: Bool {
        if didFailInitialLoad { return true }
        guard isDocumentReadyForScrubbing, !isZoomed, !isWebScrollActive, geometry.isValid else {
            return false
        }
        if spreadCountInChapter <= 1 { return true }
        let lastSpread = spreadCountInChapter - 1
        guard currentLocalSpreadIndex >= lastSpread, isViewLoaded, let webView else { return false }
        let scrollView = webView.scrollView
        if scrollView.isDragging || scrollView.isDecelerating { return false }
        let expectedLastX = CGFloat(lastSpread) * CGFloat(geometry.spreadWidth)
        return scrollView.contentOffset.x >= expectedLastX - 2.0
    }

    init(
        package: ReaderEPUBPackage,
        spineIndex: Int,
        pageMode: ReaderPageMode,
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int,
        isBackgroundVisible: Bool,
        initialAlignment: InitialAlignment,
        onTapPage: @escaping () -> Void,
        onStartDragging: @escaping () -> Void,
        onSpreadChanged: @escaping (Int, Int, Int) -> Void,
        onFragmentColumnsMeasured: @escaping (Int, [String: Int]) -> Void = { _, _ in },
        onInternalLink: @escaping (EPUBLocation, Int, EPUBLocation) -> Void,
        onZoomStateChanged: @escaping (Bool) -> Void = { _ in },
        onDocumentReady: @escaping (Int) -> Void = { _ in },
        onScrollActivityChanged: @escaping (Int) -> Void = { _ in }
    ) {
        self.package = package
        self.spineIndex = spineIndex
        self.pageMode = pageMode
        self.geometry = geometry
        self.fontSize = ReaderEPUBTypography.clamped(fontSize)
        self.isBackgroundVisible = isBackgroundVisible
        self.pendingAlignment = initialAlignment
        self.onTapPage = onTapPage
        self.onStartDragging = onStartDragging
        self.onSpreadChanged = onSpreadChanged
        self.onFragmentColumnsMeasured = onFragmentColumnsMeasured
        self.onInternalLink = onInternalLink
        self.onZoomStateChanged = onZoomStateChanged
        self.onDocumentReady = onDocumentReady
        self.onScrollActivityChanged = onScrollActivityChanged
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let rootView = ReaderEPUBChapterRootView()
        rootView.shouldForwardMarginTouches = { [weak self] in
            guard let self else { return false }
            return self.spreadCountInChapter > 1 || self.isZoomed
        }
        view = rootView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        setupOuterTapRecognizer()
        setupPaperLayers()
        setupWebView()
        (view as? ReaderEPUBChapterRootView)?.marginSwipeTargetView = webView.scrollView
        setupSpineShadow()
        setupActivityIndicator()
        applyPaperAppearance()
        layoutSpreadViews()
        loadChapter()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reconcileScrollOffsetIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reconcileScrollOffsetIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelPendingTap()
        pendingDoubleTapFinalizeTask?.cancel()
        pendingDoubleTapFinalizeTask = nil
        setWebScrollActive(false)
    }

    func cancelPendingTap() {
        pendingTapTask?.cancel()
        pendingTapTask = nil
    }

    func setWebScrollActive(_ active: Bool) {
        guard isWebScrollActive != active else { return }
        isWebScrollActive = active
        onScrollActivityChanged(spineIndex)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let updatedGeometry = ReaderEPUBSpreadGeometry(
            containerSize: view.bounds.size,
            pageMode: pageMode
        )
        guard updatedGeometry.isValid else { return }

        let sizeChanged = updatedGeometry != geometry
        geometry = updatedGeometry
        layoutSpreadViews()

        if sizeChanged && isDocumentReady {
            resetZoomIfNeeded(animated: false)
            if activeLayoutTaskID == nil {
                let savedProgression = currentProgression
                pendingAlignment = .progression(savedProgression)
            }
            scheduleLayoutAndPosition()
        } else if hasFinishedWebNavigation && !isDocumentReady && activeLayoutTaskID == nil {
            scheduleLayoutAndPosition()
        }
    }

    var currentProgression: Double {
        guard spreadCountInChapter > 1 else { return 0 }
        return min(max(Double(currentLocalSpreadIndex) / Double(spreadCountInChapter - 1), 0), 1)
    }

    func progression(forRightPage: Bool) -> Double {
        let localCol: Int
        if geometry.pageMode == .twoPage {
            localCol = forRightPage
                ? min(currentLocalSpreadIndex * 2 + 1, max(0, columnCountInChapter - 1))
                : min(currentLocalSpreadIndex * 2, max(0, columnCountInChapter - 1))
        } else {
            localCol = min(currentLocalSpreadIndex, max(0, columnCountInChapter - 1))
        }
        guard columnCountInChapter > 1 else { return 0 }
        return min(max(Double(localCol) / Double(columnCountInChapter - 1), 0), 1)
    }

    func updatePageMode(_ newPageMode: ReaderPageMode, fallbackContainerSize: CGSize? = nil) {
        guard pageMode != newPageMode else { return }
        let savedProgression = currentProgression
        pageMode = newPageMode

        let targetSize: CGSize
        if isViewLoaded, view.bounds.width > 0, view.bounds.height > 0 {
            targetSize = view.bounds.size
        } else if let fallbackContainerSize, fallbackContainerSize.width > 0, fallbackContainerSize.height > 0 {
            targetSize = fallbackContainerSize
        } else {
            targetSize = .zero
        }

        let updatedGeometry = ReaderEPUBSpreadGeometry(
            containerSize: targetSize,
            pageMode: newPageMode
        )
        if updatedGeometry.isValid {
            geometry = updatedGeometry
        }

        guard isViewLoaded else { return }
        resetZoomIfNeeded(animated: false)
        layoutSpreadViews()
        applyPaperAppearance()

        if isDocumentReady {
            if activeLayoutTaskID == nil {
                pendingAlignment = .progression(savedProgression)
            }
            scheduleLayoutAndPosition()
        } else if hasFinishedWebNavigation && geometry.isValid && activeLayoutTaskID == nil {
            scheduleLayoutAndPosition()
        }
    }

    func updateBackgroundVisibility(_ visible: Bool) {
        guard isBackgroundVisible != visible else { return }
        isBackgroundVisible = visible
        applyPaperAppearance()
        if isDocumentReady {
            let js = "window.__readingSetTransparentBackground && window.__readingSetTransparentBackground(\(visible ? "true" : "false"));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func updateFontSize(_ newFontSize: Int) {
        let clamped = ReaderEPUBTypography.clamped(newFontSize)
        guard fontSize != clamped else { return }
        fontSize = clamped
        guard isDocumentReady else { return }
        resetZoomIfNeeded(animated: false)
        // Preserve the original anchor progression across rapid slider updates to avoid rounding drift.
        if layoutTask == nil {
            pendingAlignment = .progression(currentProgression)
        }
        scheduleLayoutAndPosition()
    }

    func resetZoomIfNeeded(animated: Bool = false) {
        guard isViewLoaded, let webView else { return }
        let scrollView = webView.scrollView
        if !animated {
            setWebScrollActive(false)
        }
        let baseline = max(baseZoomScale, 0.001)
        if scrollView.zoomScale > baseline + 0.01 {
            scrollView.setZoomScale(baseline, animated: animated)
        }
        scrollView.isPagingEnabled = true
        scrollView.isScrollEnabled = spreadCountInChapter > 1
        setZoomedState(false)
        updateSinglePagePaperCardPositions()
        updateSpineShadowPosition()
    }

    func scrollTo(alignment: InitialAlignment, animated: Bool = false) {
        pendingAlignment = alignment
        guard isDocumentReady, activeLayoutTaskID == nil else { return }
        resetZoomIfNeeded(animated: false)
        switch alignment {
        case .start, .end, .progression, .localSpread:
            applyNonFragmentAlignmentSynchronously(alignment, animated: animated)
        case .fragment:
            Task { @MainActor [weak self] in
                await self?.applyPendingAlignment(animated: animated)
            }
        }
    }

    func ensureVisibleImmediately() {
        guard isViewLoaded, isDocumentReadyForScrubbing, let webView else { return }
        webView.layer.removeAllAnimations()
        webView.alpha = 1
        activityIndicator.stopAnimating()
    }

    /// Synchronously scrolls the loaded chapter during live page scrubbing (0 ms, no persistence churn).
    func scrubTo(localSpreadIndex: Int, progression: Double, isChapterExact: Bool) {
        guard isDocumentReadyForScrubbing, geometry.isValid, let webView else { return }
        resetZoomIfNeeded(animated: false)
        let targetSpread: Int
        if isChapterExact {
            targetSpread = min(max(0, localSpreadIndex), max(0, spreadCountInChapter - 1))
        } else {
            let clamped = min(max(progression, 0), 1)
            targetSpread = spreadCountInChapter > 1
                ? min(spreadCountInChapter - 1, Int((clamped * Double(spreadCountInChapter - 1)).rounded()))
                : 0
        }
        currentLocalSpreadIndex = targetSpread
        setWebScrollActive(false)
        let targetOffset = CGPoint(x: CGFloat(targetSpread) * CGFloat(geometry.spreadWidth), y: 0)
        isApplyingProgrammaticScroll = true
        webView.scrollView.setContentOffset(targetOffset, animated: false)
        isApplyingProgrammaticScroll = false
        applyPaperAppearance()
        updateSinglePagePaperCardPositions()
        updateSpineShadowPosition()
    }

    func commitScrubbedPosition() {
        guard isDocumentReadyForScrubbing, geometry.isValid, let webView else { return }
        setWebScrollActive(false)
        let targetX = CGFloat(currentLocalSpreadIndex) * CGFloat(geometry.spreadWidth)
        let targetOffset = CGPoint(x: targetX, y: 0)
        if abs(webView.scrollView.contentOffset.x - targetX) > 0.5 || abs(webView.scrollView.contentOffset.y) > 0.5 {
            isApplyingProgrammaticScroll = true
            webView.scrollView.setContentOffset(targetOffset, animated: false)
            isApplyingProgrammaticScroll = false
        }
        webView.evaluateJavaScript("window.scrollTo(\(Int(targetX.rounded())), 0);", completionHandler: nil)
        applyPaperAppearance()
        updateSinglePagePaperCardPositions()
        updateSpineShadowPosition()
        onSpreadChanged(spineIndex, currentLocalSpreadIndex, columnCountInChapter)
    }

    func snapshotSpreadForPreviewCache(maxWidth: CGFloat = 480) async -> UIImage? {
        guard isDocumentReady, geometry.isValid, let webView else { return nil }
        let spreadW = CGFloat(geometry.spreadWidth)
        let spreadH = CGFloat(geometry.spreadHeight)
        guard spreadW > 0, spreadH > 0 else { return nil }
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: spreadW, height: spreadH)
        config.snapshotWidth = NSNumber(value: Double(min(spreadW, maxWidth)))
        config.afterScreenUpdates = false
        return try? await webView.takeSnapshot(configuration: config)
    }

    func snapshotHalfPage(isRightPage: Bool) async -> UIImage? {
        guard isDocumentReady, geometry.isValid else { return nil }
        let spreadH = CGFloat(geometry.spreadHeight)
        let targetRect: CGRect
        switch geometry.pageMode {
        case .twoPage:
            let pageW = CGFloat(geometry.pageWidth)
            targetRect = CGRect(
                x: isRightPage ? pageW : 0,
                y: 0,
                width: pageW,
                height: spreadH
            )
        case .singlePage:
            targetRect = CGRect(
                x: CGFloat(geometry.paperOriginX),
                y: 0,
                width: CGFloat(geometry.paperWidth),
                height: spreadH
            )
        }
        let config = WKSnapshotConfiguration()
        config.rect = targetRect
        config.snapshotWidth = NSNumber(value: Double(BookCoverGenerator.defaultPixelSize.width * 2))
        config.afterScreenUpdates = false
        guard let snapshot = try? await webView.takeSnapshot(configuration: config) else {
            return nil
        }
        guard geometry.pageMode == .singlePage else {
            return snapshot
        }
        // In single-page mode html/body are transparent so the paper card shows through;
        // composite onto white paper for crisp opaque cover thumbnails.
        let format = UIGraphicsImageRendererFormat()
        format.scale = snapshot.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: snapshot.size, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: snapshot.size))
            snapshot.draw(at: .zero)
        }
    }
}
