import CoreGraphics
import Foundation
import UIKit

// MARK: - Seamless Multi-Chapter Pager Controller

@MainActor
final class ReaderEPUBPagerController: UIPageViewController,
    UIPageViewControllerDataSource,
    UIPageViewControllerDelegate
{
    let package: ReaderEPUBPackage
    var pageMode: ReaderPageMode
    var fontSize: Int
    var isBackgroundVisible: Bool
    var cachedControllers: [Int: ReaderEPUBChapterViewController] = [:]

    var onTapPage: () -> Void = {}
    var onStartDragging: () -> Void = {}
    var onPositionChanged: (Int, Int, Int) -> Void = { _, _, _ in } // (spineIndex, localSpreadIndex, columnCount)
    var onFragmentColumnsMeasured: ((Int, [String: Int]) -> Void)?
    var onGeometryChanged: (ReaderEPUBSpreadGeometry) -> Void = { _ in }
    var onInternalLinkActivated: ((EPUBLocation, Int, EPUBLocation) -> Void)?

    var lastReportedGeometry: ReaderEPUBSpreadGeometry?
    private(set) var activeSpineIndex: Int = 0
    private var lastAppliedNavigationToken: UUID?

    let scrubPreviewCache = ReaderEPUBScrubPreviewCache()
    var scrubOverlayView: ReaderEPUBScrubOverlayView?
    var isScrubbingActive = false
    var pendingScrubHandoffSpine: Int?
    var scrubHandoffTimeoutTask: Task<Void, Never>?
    var isOverlayCoveringPager = false
    var isTransitioningPages = false
    var needsDataSourceRefresh = false
    private var deferredDataSourceRefreshTask: Task<Void, Never>?

    private struct PagingEdgeState: Equatable {
        let canPageBackward: Bool
        let canPageForward: Bool
    }
    private var lastAppliedDataSourceSpineIndex: Int?
    private var lastAppliedDataSourceEdgeState: PagingEdgeState?

    init(
        package: ReaderEPUBPackage,
        initialLocation: EPUBLocation,
        pageMode: ReaderPageMode,
        fontSize: Int,
        isBackgroundVisible: Bool
    ) {
        self.package = package
        self.pageMode = pageMode
        self.fontSize = ReaderEPUBTypography.clamped(fontSize)
        self.isBackgroundVisible = isBackgroundVisible
        self.activeSpineIndex = min(max(0, initialLocation.spineIndex), max(0, package.spineItems.count - 1))
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dataSource = self
        delegate = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrubOverlayView?.frame = view.bounds
        let geometry = ReaderEPUBSpreadGeometry(
            containerSize: view.bounds.size,
            pageMode: pageMode
        )
        guard geometry.isValid else { return }
        scrubOverlayView?.updateConfiguration(
            geometry: geometry,
            fontSize: fontSize,
            isBackgroundVisible: isBackgroundVisible
        )
        if lastReportedGeometry != geometry {
            lastReportedGeometry = geometry
            onGeometryChanged(geometry)
        }
    }

    var activeChapterController: ReaderEPUBChapterViewController? {
        viewControllers?.first as? ReaderEPUBChapterViewController
    }

    var currentValidGeometry: ReaderEPUBSpreadGeometry? {
        if let lastReportedGeometry, lastReportedGeometry.isValid {
            return lastReportedGeometry
        }
        let computed = ReaderEPUBSpreadGeometry(containerSize: view.bounds.size, pageMode: pageMode)
        return computed.isValid ? computed : nil
    }

    func updatePageMode(_ newPageMode: ReaderPageMode) {
        guard pageMode != newPageMode else { return }
        pageMode = newPageMode
        let containerSize = view.bounds.size
        let updatedGeometry = ReaderEPUBSpreadGeometry(
            containerSize: containerSize,
            pageMode: newPageMode
        )
        if updatedGeometry.isValid {
            scrubOverlayView?.updateConfiguration(
                geometry: updatedGeometry,
                fontSize: fontSize,
                isBackgroundVisible: isBackgroundVisible
            )
            if lastReportedGeometry != updatedGeometry {
                lastReportedGeometry = updatedGeometry
                Task { @MainActor [weak self] in
                    guard let self, self.lastReportedGeometry == updatedGeometry else { return }
                    self.onGeometryChanged(updatedGeometry)
                }
            }
        }
        for controller in cachedControllers.values {
            controller.updatePageMode(newPageMode, fallbackContainerSize: containerSize)
        }
        activeChapterController?.updatePageMode(newPageMode, fallbackContainerSize: containerSize)
        updatePagingScrollEnabled()
    }

    func updateBackgroundVisibility(_ visible: Bool) {
        guard isBackgroundVisible != visible else { return }
        isBackgroundVisible = visible
        if let geometry = currentValidGeometry {
            scrubOverlayView?.updateConfiguration(
                geometry: geometry,
                fontSize: fontSize,
                isBackgroundVisible: visible
            )
        }
        for controller in cachedControllers.values {
            controller.updateBackgroundVisibility(visible)
        }
        activeChapterController?.updateBackgroundVisibility(visible)
    }

    func updateFontSize(_ newFontSize: Int) {
        let clamped = ReaderEPUBTypography.clamped(newFontSize)
        guard fontSize != clamped else { return }
        fontSize = clamped
        if let geometry = currentValidGeometry {
            scrubOverlayView?.updateConfiguration(
                geometry: geometry,
                fontSize: clamped,
                isBackgroundVisible: isBackgroundVisible
            )
        }
        for controller in cachedControllers.values {
            controller.updateFontSize(clamped)
        }
        activeChapterController?.updateFontSize(clamped)
        updatePagingScrollEnabled()
    }

    func navigate(
        to location: EPUBLocation,
        preferredLocalSpread: Int? = nil,
        token: UUID,
        animated: Bool = false
    ) {
        guard lastAppliedNavigationToken != token else { return }
        lastAppliedNavigationToken = token
        isTransitioningPages = false
        needsDataSourceRefresh = false
        deferredDataSourceRefreshTask?.cancel()
        deferredDataSourceRefreshTask = nil

        let targetSpine = min(max(0, location.spineIndex), max(0, package.spineItems.count - 1))
        let alignment: ReaderEPUBChapterViewController.InitialAlignment
        if let fragment = location.fragment, !fragment.isEmpty {
            alignment = .fragment(fragment)
        } else if let preferredLocalSpread {
            alignment = .localSpread(preferredLocalSpread)
        } else {
            alignment = .progression(location.progression)
        }

        if let current = activeChapterController, current.spineIndex == targetSpine {
            current.scrollTo(alignment: alignment, animated: animated)
            if pendingScrubHandoffSpine == targetSpine && current.isDocumentReadyForScrubbing {
                finishScrubHandoff()
            }
            updatePagingScrollEnabled()
            return
        }

        activeChapterController?.resetZoomIfNeeded(animated: false)

        let direction: UIPageViewController.NavigationDirection = targetSpine >= activeSpineIndex ? .forward : .reverse
        let targetVC = makeOrReuseController(for: targetSpine, alignment: alignment)
        activeSpineIndex = targetSpine
        lastAppliedDataSourceSpineIndex = nil
        lastAppliedDataSourceEdgeState = nil
        setViewControllers([targetVC], direction: direction, animated: animated)
        pruneCache(around: targetSpine)
        if pendingScrubHandoffSpine == targetSpine && targetVC.isDocumentReadyForScrubbing {
            finishScrubHandoff()
        }
        if targetVC.isDocumentReadyForScrubbing {
            if !targetVC.fragmentColumnIndices.isEmpty {
                onFragmentColumnsMeasured?(targetSpine, targetVC.fragmentColumnIndices)
            }
            onPositionChanged(targetSpine, targetVC.currentLocalSpreadIndex, targetVC.columnCountInChapter)
        }
        updatePagingScrollEnabled()
    }

    func snapshotActiveHalfPage(isRightPage: Bool) async -> UIImage? {
        await activeChapterController?.snapshotHalfPage(isRightPage: isRightPage)
    }

    func currentPartLocation(isRightPage: Bool) -> EPUBLocation {
        guard let active = activeChapterController else {
            return EPUBLocation(spineIndex: activeSpineIndex, progression: 0)
        }
        return EPUBLocation(
            spineIndex: active.spineIndex,
            progression: active.progression(forRightPage: isRightPage)
        )
    }

    private func currentPagingEdgeState() -> PagingEdgeState {
        guard !isScrubbingActive,
              pendingScrubHandoffSpine == nil,
              !isOverlayCoveringPager,
              let active = activeChapterController else {
            return PagingEdgeState(canPageBackward: false, canPageForward: false)
        }
        let canBack = active.spineIndex > 0 && active.canPageToPreviousChapter
        let canForward = active.spineIndex + 1 < package.spineItems.count && active.canPageToNextChapter
        return PagingEdgeState(canPageBackward: canBack, canPageForward: canForward)
    }

    private var isPagingScrollViewActive: Bool {
        for subview in view.subviews {
            if let scrollView = subview as? UIScrollView,
               scrollView.isDragging || scrollView.isDecelerating {
                return true
            }
        }
        return false
    }

    func updatePagingScrollEnabled(forceDataSourceRefresh: Bool = false) {
        let edgeState = currentPagingEdgeState()
        let shouldEnable = edgeState.canPageBackward || edgeState.canPageForward
        setPagingScrollEnabled(shouldEnable)

        let activeSpine = activeChapterController?.spineIndex
        let edgeStateChanged = activeSpine != lastAppliedDataSourceSpineIndex
            || edgeState != lastAppliedDataSourceEdgeState

        if shouldEnable && (forceDataSourceRefresh || edgeStateChanged || needsDataSourceRefresh) {
            refreshPagerDataSourceIfNeeded(
                expectedSpineIndex: activeSpine,
                expectedEdgeState: edgeState
            )
        } else if forceDataSourceRefresh {
            // Mark dirty so when the user reaches an edge or finishes loading, UIKit flushes stale neighbors.
            needsDataSourceRefresh = true
        }
    }

    private func refreshPagerDataSourceIfNeeded(
        expectedSpineIndex: Int?,
        expectedEdgeState: PagingEdgeState
    ) {
        guard !isTransitioningPages else {
            needsDataSourceRefresh = true
            return
        }
        if isPagingScrollViewActive {
            needsDataSourceRefresh = true
            deferredDataSourceRefreshTask?.cancel()
            deferredDataSourceRefreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self else { return }
                self.deferredDataSourceRefreshTask = nil
                self.updatePagingScrollEnabled(forceDataSourceRefresh: self.needsDataSourceRefresh)
            }
            return
        }
        deferredDataSourceRefreshTask?.cancel()
        deferredDataSourceRefreshTask = nil
        needsDataSourceRefresh = false
        guard dataSource != nil else { return }
        dataSource = nil
        dataSource = self
        lastAppliedDataSourceSpineIndex = expectedSpineIndex
        lastAppliedDataSourceEdgeState = expectedEdgeState
    }

    private func setPagingScrollEnabled(_ enabled: Bool) {
        for subview in view.subviews {
            if let scrollView = subview as? UIScrollView {
                scrollView.isScrollEnabled = enabled
            }
        }
    }

    private func makeOrReuseController(
        for spineIndex: Int,
        alignment: ReaderEPUBChapterViewController.InitialAlignment
    ) -> ReaderEPUBChapterViewController {
        if let existing = cachedControllers[spineIndex] {
            existing.updatePageMode(pageMode, fallbackContainerSize: view.bounds.size)
            existing.updateBackgroundVisibility(isBackgroundVisible)
            existing.updateFontSize(fontSize)
            existing.scrollTo(alignment: alignment, animated: false)
            return existing
        }

        let geometry = lastReportedGeometry ?? ReaderEPUBSpreadGeometry(
            containerSize: view.bounds.size,
            pageMode: pageMode
        )
        let controller = ReaderEPUBChapterViewController(
            package: package,
            spineIndex: spineIndex,
            pageMode: pageMode,
            geometry: geometry,
            fontSize: fontSize,
            isBackgroundVisible: isBackgroundVisible,
            initialAlignment: alignment,
            onTapPage: { [weak self] in
                self?.onTapPage()
            },
            onStartDragging: { [weak self] in
                self?.onStartDragging()
            },
            onSpreadChanged: { [weak self] reportedSpine, localSpread, colCount in
                guard let self, self.activeChapterController?.spineIndex == reportedSpine else { return }
                self.onPositionChanged(reportedSpine, localSpread, colCount)
                self.updatePagingScrollEnabled()
            },
            onFragmentColumnsMeasured: { [weak self] reportedSpine, columns in
                self?.onFragmentColumnsMeasured?(reportedSpine, columns)
            },
            onInternalLink: { [weak self] sourceLocation, sourceLocalSpread, targetLocation in
                guard let self else { return }
                if let handler = self.onInternalLinkActivated {
                    handler(sourceLocation, sourceLocalSpread, targetLocation)
                } else {
                    self.navigate(to: targetLocation, token: UUID(), animated: false)
                }
            },
            onZoomStateChanged: { [weak self] _ in
                guard let self, self.activeChapterController?.spineIndex == spineIndex else { return }
                self.updatePagingScrollEnabled()
            },
            onDocumentReady: { [weak self] readySpine in
                self?.handleChapterDocumentReady(spineIndex: readySpine)
            },
            onScrollActivityChanged: { [weak self] reportedSpine in
                guard let self, self.activeChapterController?.spineIndex == reportedSpine else { return }
                self.updatePagingScrollEnabled()
            }
        )
        cachedControllers[spineIndex] = controller
        return controller
    }

    private func pruneCache(around spineIndex: Int) {
        let allowed = Set([spineIndex - 1, spineIndex, spineIndex + 1])
        cachedControllers = cachedControllers.filter { allowed.contains($0.key) }
    }

    // MARK: - UIPageViewControllerDataSource

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard !isScrubbingActive,
              !isOverlayCoveringPager,
              pendingScrubHandoffSpine == nil,
              let current = viewController as? ReaderEPUBChapterViewController,
              current.canPageToPreviousChapter else {
            return nil
        }
        let prevIndex = current.spineIndex - 1
        guard prevIndex >= 0 else { return nil }
        return makeOrReuseController(for: prevIndex, alignment: .end)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard !isScrubbingActive,
              !isOverlayCoveringPager,
              pendingScrubHandoffSpine == nil,
              let current = viewController as? ReaderEPUBChapterViewController,
              current.canPageToNextChapter else {
            return nil
        }
        let nextIndex = current.spineIndex + 1
        guard nextIndex < package.spineItems.count else { return nil }
        return makeOrReuseController(for: nextIndex, alignment: .start)
    }

    // MARK: - UIPageViewControllerDelegate

    func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        activeChapterController?.clearActiveTextSelection()
        isTransitioningPages = true
        onStartDragging()
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isTransitioningPages = false
        if completed, let current = activeChapterController {
            activeSpineIndex = current.spineIndex
            pruneCache(around: current.spineIndex)
            if current.isDocumentReadyForScrubbing {
                current.reconcileScrollOffsetIfNeeded()
                if !current.fragmentColumnIndices.isEmpty {
                    onFragmentColumnsMeasured?(current.spineIndex, current.fragmentColumnIndices)
                }
                onPositionChanged(current.spineIndex, current.currentLocalSpreadIndex, current.columnCountInChapter)
            }
        }
        updatePagingScrollEnabled(forceDataSourceRefresh: completed || needsDataSourceRefresh)
    }
}
