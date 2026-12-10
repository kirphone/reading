import CoreGraphics
import SwiftUI
import UIKit

/// Native UIKit `UIScrollView`-backed zoomable fixed-page (PDF/DjVu) spread view providing
/// 120 Hz pinch-to-point zoom, double-tap zoom, inertial 2D panning, and crisp zoomed re-rendering
/// without SwiftUI re-renders during gestures.
struct ReaderPDFZoomableSpreadView: UIViewRepresentable {
    let spreadIndex: Int
    let pageCount: Int
    let pageMode: ReaderPageMode
    let defaultAspectRatio: CGFloat
    let pageCache: ReaderPDFPageCache
    let displayScale: CGFloat
    let isBackgroundVisible: Bool
    let isActiveSpread: Bool
    let shouldResetZoom: Bool
    var showsOpaquePlaceholder: Bool = true
    var isTextSelectionEnabled: Bool = false
    var textSelectionDismissToken: Int = 0
    let onBeginZooming: () -> Void
    let onZoomStateChanged: (Bool) -> Void
    var onTextSelectionChanged: (Bool) -> Void = { _ in }
    let onPageTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onBeginZooming: onBeginZooming,
            onZoomStateChanged: onZoomStateChanged,
            onTextSelectionChanged: onTextSelectionChanged,
            onPageTap: onPageTap
        )
    }

    func makeUIView(context: Context) -> ZoomablePDFSpreadScrollView {
        let scrollView = ZoomablePDFSpreadScrollView()
        scrollView.delegate = context.coordinator
        scrollView.onBeginZooming = { [weak coordinator = context.coordinator] in
            coordinator?.handleBeginZooming()
        }
        scrollView.onZoomStateChanged = { [weak coordinator = context.coordinator] zoomed in
            coordinator?.reportZoomState(zoomed)
        }
        scrollView.onTextSelectionChanged = { [weak coordinator = context.coordinator] selecting in
            coordinator?.reportTextSelectionState(selecting)
        }
        scrollView.onPageTap = { [weak coordinator = context.coordinator] in
            coordinator?.handlePageTap()
        }
        scrollView.applyConfiguration(
            makeConfiguration(),
            pageCache: pageCache
        )
        return scrollView
    }

    func updateUIView(_ uiView: ZoomablePDFSpreadScrollView, context: Context) {
        context.coordinator.onBeginZooming = onBeginZooming
        context.coordinator.onZoomStateChanged = onZoomStateChanged
        context.coordinator.onTextSelectionChanged = onTextSelectionChanged
        context.coordinator.onPageTap = onPageTap

        uiView.applyConfiguration(
            makeConfiguration(),
            pageCache: pageCache
        )

        if context.coordinator.lastHandledTextSelectionDismissToken != textSelectionDismissToken {
            context.coordinator.lastHandledTextSelectionDismissToken = textSelectionDismissToken
            uiView.clearActiveTextSelection()
        }

        if !isActiveSpread || shouldResetZoom {
            uiView.clearActiveTextSelection()
            uiView.resetZoomIfNeeded(animated: false)
        }
    }

    static func dismantleUIView(_ uiView: ZoomablePDFSpreadScrollView, coordinator: Coordinator) {
        uiView.cancelAllTasks()
        uiView.deactivateTextSelection()
    }

    private func makeConfiguration() -> ZoomablePDFSpreadScrollView.Configuration {
        ZoomablePDFSpreadScrollView.Configuration(
            spreadIndex: spreadIndex,
            pageCount: pageCount,
            pageMode: pageMode,
            defaultAspectRatio: defaultAspectRatio,
            displayScale: displayScale,
            isBackgroundVisible: isBackgroundVisible,
            showsOpaquePlaceholder: showsOpaquePlaceholder,
            isActiveSpread: isActiveSpread,
            isTextSelectionEnabled: isTextSelectionEnabled
        )
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onBeginZooming: () -> Void
        var onZoomStateChanged: (Bool) -> Void
        var onTextSelectionChanged: (Bool) -> Void
        var onPageTap: () -> Void
        private var lastReportedZoomed = false
        private var lastReportedSelecting = false
        var lastHandledTextSelectionDismissToken = 0

        init(
            onBeginZooming: @escaping () -> Void,
            onZoomStateChanged: @escaping (Bool) -> Void,
            onTextSelectionChanged: @escaping (Bool) -> Void,
            onPageTap: @escaping () -> Void
        ) {
            self.onBeginZooming = onBeginZooming
            self.onZoomStateChanged = onZoomStateChanged
            self.onTextSelectionChanged = onTextSelectionChanged
            self.onPageTap = onPageTap
        }

        func handleBeginZooming() {
            onBeginZooming()
        }

        func handlePageTap() {
            onPageTap()
        }

        func reportZoomState(_ zoomed: Bool) {
            guard zoomed != lastReportedZoomed else { return }
            lastReportedZoomed = zoomed
            onZoomStateChanged(zoomed)
        }

        func reportTextSelectionState(_ selecting: Bool) {
            guard selecting != lastReportedSelecting else { return }
            lastReportedSelecting = selecting
            onTextSelectionChanged(selecting)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ZoomablePDFSpreadScrollView)?.spreadContainerView
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            if let spreadScrollView = scrollView as? ZoomablePDFSpreadScrollView {
                spreadScrollView.cancelPendingSingleTapTask()
                spreadScrollView.cancelDoubleTapFinalizeTask()
            }
            scrollView.panGestureRecognizer.isEnabled = true
            handleBeginZooming()
            reportZoomState(true)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let spreadScrollView = scrollView as? ZoomablePDFSpreadScrollView else { return }
            spreadScrollView.centerContent()
            let zoomed = scrollView.zoomScale > scrollView.minimumZoomScale + 0.01
            scrollView.panGestureRecognizer.isEnabled = zoomed
            reportZoomState(zoomed)
        }

        func scrollViewDidEndZooming(
            _ scrollView: UIScrollView,
            with view: UIView?,
            atScale scale: CGFloat
        ) {
            guard let spreadScrollView = scrollView as? ZoomablePDFSpreadScrollView else { return }
            spreadScrollView.cancelDoubleTapFinalizeTask()
            let zoomed = scale > scrollView.minimumZoomScale + 0.01
            scrollView.panGestureRecognizer.isEnabled = zoomed
            if zoomed {
                spreadScrollView.refreshZoomedImagesIfNeeded()
            } else {
                spreadScrollView.centerContent()
                spreadScrollView.clearZoomedImages()
            }
            reportZoomState(zoomed)
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard let spreadScrollView = scrollView as? ZoomablePDFSpreadScrollView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                spreadScrollView.refreshZoomedImagesIfNeeded()
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard !decelerate,
                  let spreadScrollView = scrollView as? ZoomablePDFSpreadScrollView else {
                return
            }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                spreadScrollView.refreshZoomedImagesIfNeeded()
            }
        }
    }
}

// MARK: - Zoomable Spread Scroll View

@MainActor
final class ZoomablePDFSpreadScrollView: UIScrollView, UIGestureRecognizerDelegate {
    struct Configuration: Equatable {
        let spreadIndex: Int
        let pageCount: Int
        let pageMode: ReaderPageMode
        let defaultAspectRatio: CGFloat
        let displayScale: CGFloat
        let isBackgroundVisible: Bool
        let showsOpaquePlaceholder: Bool
        let isActiveSpread: Bool
        let isTextSelectionEnabled: Bool

        var leftPageIndex: Int? {
            let index = spreadIndex * pageMode.pagesPerSpread
            return index < pageCount ? index : nil
        }

        var rightPageIndex: Int? {
            guard pageMode == .twoPage else { return nil }
            let candidate = spreadIndex * 2 + 1
            return candidate < pageCount ? candidate : nil
        }
    }

    let spreadContainerView = UIView()
    let leftSlotView = ZoomablePDFPageSlotView()
    let rightSlotView = ZoomablePDFPageSlotView()

    var onBeginZooming: (() -> Void)?
    var onZoomStateChanged: ((Bool) -> Void)?
    var onTextSelectionChanged: ((Bool) -> Void)?
    var onPageTap: (() -> Void)?

    var configuration: Configuration?
    var pageCache: ReaderPDFPageCache?

    var leftLoadTask: Task<Void, Never>?
    var rightLoadTask: Task<Void, Never>?
    var leftZoomTask: Task<Void, Never>?
    var rightZoomTask: Task<Void, Never>?
    var leftTextTask: Task<Void, Never>?
    var rightTextTask: Task<Void, Never>?
    var pendingSingleTapTask: Task<Void, Never>?
    var pendingDoubleTapFinalizeTask: Task<Void, Never>?

    private var singleTapRecognizer: UITapGestureRecognizer!
    private var doubleTapRecognizer: UITapGestureRecognizer!
    private var lastLayoutSize: CGSize = .zero
    private var lastLoadedSlotSize: CGSize = .zero
    private var lastReportedTextSelectionActive = false
    private var lastSelectionDismissedTimestamp: CFTimeInterval = 0
    private var lastDoubleTapTimestamp: CFTimeInterval = 0

    var hasAnyActiveTextSelection: Bool {
        leftSlotView.hasActiveTextSelection || rightSlotView.hasActiveTextSelection
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        bounces = true
        bouncesZoom = true
        alwaysBounceHorizontal = false
        alwaysBounceVertical = false
        minimumZoomScale = 1.0
        maximumZoomScale = 5.0
        panGestureRecognizer.isEnabled = false

        spreadContainerView.backgroundColor = .clear
        spreadContainerView.isUserInteractionEnabled = true
        addSubview(spreadContainerView)

        spreadContainerView.addSubview(leftSlotView)
        spreadContainerView.addSubview(rightSlotView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        doubleTapRecognizer = doubleTap

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.delaysTouchesBegan = false
        singleTap.delaysTouchesEnded = false
        singleTap.delegate = self
        singleTapRecognizer = singleTap

        addGestureRecognizer(doubleTap)
        addGestureRecognizer(singleTap)

        leftSlotView.setZoomDoubleTapRecognizer(doubleTap)
        rightSlotView.setZoomDoubleTapRecognizer(doubleTap)

        leftSlotView.onTextSelectionChanged = { [weak self] active in
            guard let self else { return }
            if active {
                self.rightSlotView.clearActiveTextSelection()
            }
            self.updateSpreadTextSelectionState()
        }
        rightSlotView.onTextSelectionChanged = { [weak self] active in
            guard let self else { return }
            if active {
                self.leftSlotView.clearActiveTextSelection()
            }
            self.updateSpreadTextSelectionState()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != .zero && bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            layoutSpreadContent(resetZoom: true)
            triggerPageLoadsIfNeeded()
            refreshTextSelectionIfNeeded()
        }
    }

    func applyConfiguration(_ newConfig: Configuration, pageCache: ReaderPDFPageCache) {
        let oldConfig = self.configuration
        let cacheChanged = self.pageCache !== pageCache
        self.pageCache = pageCache

        let spreadChanged = oldConfig?.spreadIndex != newConfig.spreadIndex
            || oldConfig?.pageMode != newConfig.pageMode
            || oldConfig?.pageCount != newConfig.pageCount
            || cacheChanged
        let renderInputsChanged = spreadChanged
            || oldConfig?.isBackgroundVisible != newConfig.isBackgroundVisible
            || oldConfig?.displayScale != newConfig.displayScale
        let textEligibilityChanged = spreadChanged
            || oldConfig?.isActiveSpread != newConfig.isActiveSpread
            || oldConfig?.isTextSelectionEnabled != newConfig.isTextSelectionEnabled

        self.configuration = newConfig

        leftSlotView.updatePlaceholderStyle(
            isBackgroundVisible: newConfig.isBackgroundVisible,
            showsOpaquePlaceholder: newConfig.showsOpaquePlaceholder
        )
        rightSlotView.updatePlaceholderStyle(
            isBackgroundVisible: newConfig.isBackgroundVisible,
            showsOpaquePlaceholder: newConfig.showsOpaquePlaceholder
        )

        switch newConfig.pageMode {
        case .twoPage:
            leftSlotView.spineEdge = newConfig.leftPageIndex != nil ? .trailing : nil
            rightSlotView.spineEdge = newConfig.rightPageIndex != nil ? .leading : nil
        case .singlePage:
            leftSlotView.spineEdge = nil
            rightSlotView.spineEdge = nil
        }

        if spreadChanged {
            cancelAllTasks()
            leftSlotView.clearPage()
            rightSlotView.clearPage()
            layoutSpreadContent(resetZoom: true)
            triggerPageLoadsIfNeeded(force: true)
            refreshTextSelectionIfNeeded()
        } else if renderInputsChanged {
            cancelZoomTasks()
            leftSlotView.revertToBaseImage()
            rightSlotView.revertToBaseImage()
            triggerPageLoadsIfNeeded(force: true)
            if zoomScale > minimumZoomScale + 0.01 {
                refreshZoomedImagesIfNeeded()
            }
            if textEligibilityChanged {
                refreshTextSelectionIfNeeded()
            }
        } else if textEligibilityChanged {
            refreshTextSelectionIfNeeded()
        }
    }

    func clearActiveTextSelection() {
        leftSlotView.clearActiveTextSelection()
        rightSlotView.clearActiveTextSelection()
        updateSpreadTextSelectionState()
    }

    func deactivateTextSelection() {
        cancelTextTasks()
        leftSlotView.deactivateTextSelection()
        rightSlotView.deactivateTextSelection()
        updateSpreadTextSelectionState()
    }

    private func updateSpreadTextSelectionState() {
        let anyActive = hasAnyActiveTextSelection
        if anyActive {
            cancelPendingSingleTapTask()
        }
        if lastReportedTextSelectionActive && !anyActive {
            lastSelectionDismissedTimestamp = CACurrentMediaTime()
        }
        if anyActive != lastReportedTextSelectionActive {
            lastReportedTextSelectionActive = anyActive
            onTextSelectionChanged?(anyActive)
        }
    }

    func cancelPendingSingleTapTask() {
        pendingSingleTapTask?.cancel()
        pendingSingleTapTask = nil
    }

    func cancelDoubleTapFinalizeTask() {
        pendingDoubleTapFinalizeTask?.cancel()
        pendingDoubleTapFinalizeTask = nil
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === singleTapRecognizer || gestureRecognizer === doubleTapRecognizer else {
            return true
        }
        return !Self.isTouchInInteractiveMenuOrControl(touch.view, stoppingAt: self)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === singleTapRecognizer else {
            return false
        }
        if otherGestureRecognizer === doubleTapRecognizer {
            return true
        }
        // While text is actively selected, never compete with or run alongside
        // UITextInteraction / Live Text / bridged edit-menu gestures.
        guard !hasAnyActiveTextSelection else {
            return false
        }
        // Allow our single tap to fire alongside UITextInteraction / Live Text tap
        // recognizers on subviews so tapping over text reliably toggles the top bar.
        guard otherGestureRecognizer.view?.isDescendant(of: spreadContainerView) == true else {
            return false
        }
        if otherGestureRecognizer is UIPanGestureRecognizer
            || otherGestureRecognizer is UIPinchGestureRecognizer
            || otherGestureRecognizer is UISwipeGestureRecognizer
            || otherGestureRecognizer is UILongPressGestureRecognizer {
            return false
        }
        return true
    }

    private static func isTouchInInteractiveMenuOrControl(_ view: UIView?, stoppingAt root: UIView) -> Bool {
        var current = view
        while let candidate = current, candidate !== root {
            if candidate is UIControl {
                return true
            }
            let className = NSStringFromClass(type(of: candidate))
            if className.contains("EditMenu")
                || className.contains("ContextMenu")
                || className.contains("Callout")
                || className.contains("SelectionGrabber")
                || className.contains("SelectionHandle") {
                return true
            }
            current = candidate.superview
        }
        return false
    }

    func resetZoomIfNeeded(animated: Bool) {
        cancelDoubleTapFinalizeTask()
        cancelZoomTasks()
        leftSlotView.revertToBaseImage()
        rightSlotView.revertToBaseImage()

        guard zoomScale > minimumZoomScale + 0.001 else {
            panGestureRecognizer.isEnabled = false
            return
        }

        setZoomScale(minimumZoomScale, animated: animated)
        if !animated {
            centerContent()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            panGestureRecognizer.isEnabled = false
            onZoomStateChanged?(false)
        }
    }

    func centerContent() {
        let horizontalInset = max(0, (bounds.width - spreadContainerView.frame.width) * 0.5)
        let verticalInset = max(0, (bounds.height - spreadContainerView.frame.height) * 0.5)
        let targetInsets = UIEdgeInsets(
            top: verticalInset,
            left: horizontalInset,
            bottom: verticalInset,
            right: horizontalInset
        )
        if contentInset != targetInsets {
            contentInset = targetInsets
        }
    }

    func currentSlotSize() -> CGSize {
        guard let configuration, bounds.width >= 20, bounds.height >= 20 else {
            return .zero
        }
        return ReaderSpreadMetrics.pageSlotSize(
            for: bounds.size,
            pageMode: configuration.pageMode
        )
    }

    func layoutSpreadContent(resetZoom: Bool) {
        guard let configuration, bounds.width >= 20, bounds.height >= 20 else { return }

        let slotSize = currentSlotSize()
        guard slotSize.width >= 20, slotSize.height >= 20 else { return }

        let leftIndex = configuration.leftPageIndex
        let rightIndex = configuration.rightPageIndex

        let leftSize = leftIndex != nil
            ? Self.fittedSize(
                aspectRatio: leftSlotView.aspectRatio(default: configuration.defaultAspectRatio),
                in: slotSize
            )
            : .zero
        let rightSize = rightIndex != nil
            ? Self.fittedSize(
                aspectRatio: rightSlotView.aspectRatio(default: configuration.defaultAspectRatio),
                in: slotSize
            )
            : .zero

        let spreadContentSize: CGSize
        let leftFrame: CGRect
        let rightFrame: CGRect

        switch configuration.pageMode {
        case .twoPage:
            let halfWidth = max(leftSize.width, rightSize.width)
            let totalHeight = max(leftSize.height, rightSize.height)
            spreadContentSize = CGSize(width: halfWidth * 2, height: totalHeight)
            leftFrame = CGRect(
                x: halfWidth - leftSize.width,
                y: (totalHeight - leftSize.height) * 0.5,
                width: leftSize.width,
                height: leftSize.height
            )
            rightFrame = CGRect(
                x: halfWidth,
                y: (totalHeight - rightSize.height) * 0.5,
                width: rightSize.width,
                height: rightSize.height
            )

        case .singlePage:
            spreadContentSize = leftSize
            leftFrame = CGRect(origin: .zero, size: leftSize)
            rightFrame = .zero
        }

        // Preserve active zoom when an image finishes loading with the same aspect ratio.
        if !resetZoom && zoomScale > minimumZoomScale + 0.01 {
            let sameContainerSize = abs(spreadContainerView.bounds.width - spreadContentSize.width) < 2
                && abs(spreadContainerView.bounds.height - spreadContentSize.height) < 2
            if sameContainerSize {
                return
            }
        }

        if resetZoom {
            cancelDoubleTapFinalizeTask()
            cancelZoomTasks()
            leftSlotView.revertToBaseImage()
            rightSlotView.revertToBaseImage()
            setZoomScale(minimumZoomScale, animated: false)
            spreadContainerView.transform = .identity
            panGestureRecognizer.isEnabled = false
            onZoomStateChanged?(false)
        }

        spreadContainerView.frame = CGRect(origin: .zero, size: spreadContentSize)
        leftSlotView.isHidden = leftIndex == nil || leftFrame.width <= 0 || leftFrame.height <= 0
        rightSlotView.isHidden = rightIndex == nil || rightFrame.width <= 0 || rightFrame.height <= 0
        leftSlotView.frame = leftFrame
        rightSlotView.frame = rightFrame

        contentSize = spreadContentSize
        centerContent()
        contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
    }

    func updateLastLoadedSlotSize(_ size: CGSize) {
        lastLoadedSlotSize = size
    }

    func hasLoadedSlotSize(_ size: CGSize) -> Bool {
        Int(lastLoadedSlotSize.width) == Int(size.width)
            && Int(lastLoadedSlotSize.height) == Int(size.height)
    }

    private static func fittedSize(aspectRatio: CGFloat, in slotSize: CGSize) -> CGSize {
        guard slotSize.width > 0, slotSize.height > 0, aspectRatio > 0 else {
            return .zero
        }
        let widthLimitedHeight = slotSize.width / aspectRatio
        if widthLimitedHeight <= slotSize.height {
            return CGSize(width: slotSize.width, height: widthLimitedHeight)
        }
        return CGSize(width: slotSize.height * aspectRatio, height: slotSize.height)
    }

    @objc private func handleSingleTap() {
        let hadSelectionAtTap = hasAnyActiveTextSelection
        if !hadSelectionAtTap {
            let now = CACurrentMediaTime()
            if now - lastSelectionDismissedTimestamp < 0.35
                || now - lastDoubleTapTimestamp < 0.35 {
                cancelPendingSingleTapTask()
                return
            }
        }
        if pendingSingleTapTask != nil {
            cancelPendingSingleTapTask()
            return
        }
        pendingSingleTapTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(190))
            guard !Task.isCancelled, let self else { return }
            self.pendingSingleTapTask = nil
            if self.hasAnyActiveTextSelection {
                self.clearActiveTextSelection()
                return
            }
            guard !hadSelectionAtTap else { return }
            let current = CACurrentMediaTime()
            guard current - self.lastSelectionDismissedTimestamp >= 0.35,
                  current - self.lastDoubleTapTimestamp >= 0.35 else {
                return
            }
            self.onPageTap?()
        }
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        cancelPendingSingleTapTask()
        lastDoubleTapTimestamp = CACurrentMediaTime()
        guard spreadContainerView.bounds.width > 0, spreadContainerView.bounds.height > 0 else {
            return
        }

        cancelDoubleTapFinalizeTask()

        if zoomScale > minimumZoomScale + 0.05 {
            cancelZoomTasks()
            setZoomScale(minimumZoomScale, animated: true)
            scheduleDoubleTapFinalize()
            return
        }

        onBeginZooming?()
        panGestureRecognizer.isEnabled = true
        onZoomStateChanged?(true)

        let pointInSpread = recognizer.location(in: spreadContainerView)
        let targetScale = min(maximumZoomScale, 2.5)
        let zoomWidth = bounds.width / targetScale
        let zoomHeight = bounds.height / targetScale
        let originX = pointInSpread.x - zoomWidth * 0.5
        let originY = pointInSpread.y - zoomHeight * 0.5
        let zoomRect = CGRect(x: originX, y: originY, width: zoomWidth, height: zoomHeight)
        zoom(to: zoomRect, animated: true)
        scheduleDoubleTapFinalize()
    }

    private func scheduleDoubleTapFinalize() {
        pendingDoubleTapFinalizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, let self else { return }
            self.pendingDoubleTapFinalizeTask = nil
            let zoomed = self.zoomScale > self.minimumZoomScale + 0.01
            self.panGestureRecognizer.isEnabled = zoomed
            if zoomed {
                self.refreshZoomedImagesIfNeeded()
            } else {
                self.centerContent()
                self.clearZoomedImages()
            }
            self.onZoomStateChanged?(zoomed)
        }
    }
}
