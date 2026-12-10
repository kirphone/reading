import CoreGraphics
import Foundation
import UIKit

extension ReaderEPUBPagerController {
    // MARK: - Live Page Scrubbing

    func beginScrubbing(target: ReaderEPUBScrubTarget) {
        isScrubbingActive = true
        clearPendingHandoff()
        updatePagingScrollEnabled()
        activeChapterController?.resetZoomIfNeeded(animated: false)
        cacheActiveSpreadSnapshotIfNeeded()
        updateScrubTarget(target)
    }

    func updateScrubTarget(_ target: ReaderEPUBScrubTarget) {
        guard isScrubbingActive else { return }

        // Fast path: scrubbing within the currently active, already-rendered chapter (0 ms, 60-120 fps).
        if let active = activeChapterController,
           active.spineIndex == target.spineIndex,
           active.isDocumentReadyForScrubbing {
            scrubOverlayView?.pauseWork()
            hideScrubOverlayAndRevealPager()
            active.scrubTo(
                localSpreadIndex: target.localSpreadIndex,
                progression: target.progression,
                isChapterExact: target.isChapterExact
            )
            return
        }

        guard let overlay = ensureScrubOverlayView() else { return }
        view.bringSubviewToFront(overlay)
        overlay.scrub(to: target)
        if overlay.hasVisibleContent {
            showScrubOverlayAndHidePager(overlay)
        }
    }

    /// Ends live scrubbing. Returns `true` if the commit was handled synchronously on the active chapter.
    func endScrubbing(commitTarget: ReaderEPUBScrubTarget) -> Bool {
        isScrubbingActive = false

        if let active = activeChapterController,
           active.spineIndex == commitTarget.spineIndex,
           active.isDocumentReadyForScrubbing {
            active.scrubTo(
                localSpreadIndex: commitTarget.localSpreadIndex,
                progression: commitTarget.progression,
                isChapterExact: commitTarget.isChapterExact
            )
            active.commitScrubbedPosition()
            scrubOverlayView?.pauseWork()
            hideScrubOverlayAndRevealPager()
            updatePagingScrollEnabled()
            return true
        }

        // Freeze any in-flight scrub work so the real interactive chapter controller gets 100% of WebKit resources,
        // while keeping the rendered scrub preview visible on top until the destination chapter is ready.
        scrubOverlayView?.pauseWork()

        if let overlay = scrubOverlayView, overlay.hasVisibleContent {
            showScrubOverlayAndHidePager(overlay)
            pendingScrubHandoffSpine = commitTarget.spineIndex
            updatePagingScrollEnabled()
            scrubHandoffTimeoutTask?.cancel()
            scrubHandoffTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled, let self else { return }
                self.finishScrubHandoff()
            }
        } else {
            hideScrubOverlayAndRevealPager()
            updatePagingScrollEnabled()
        }
        return false
    }

    func cancelScrubbing() {
        isScrubbingActive = false
        clearPendingHandoff()
        hideScrubOverlayAndRevealPager()
        scrubOverlayView?.teardown()
        scrubOverlayView?.removeFromSuperview()
        scrubOverlayView = nil
        scrubPreviewCache.removeAll()
        updatePagingScrollEnabled()
    }

    func finishScrubHandoff() {
        clearPendingHandoff()
        if activeChapterController?.isDocumentReadyForScrubbing == true {
            activeChapterController?.ensureVisibleImmediately()
        }
        hideScrubOverlayAndRevealPager()
        updatePagingScrollEnabled(forceDataSourceRefresh: true)
    }

    func handleChapterDocumentReady(spineIndex: Int) {
        if pendingScrubHandoffSpine == spineIndex {
            finishScrubHandoff()
            return
        }
        if activeChapterController?.spineIndex == spineIndex {
            updatePagingScrollEnabled(forceDataSourceRefresh: true)
        }
    }

    private func ensureScrubOverlayView() -> ReaderEPUBScrubOverlayView? {
        guard let geometry = currentValidGeometry else { return nil }
        if let existing = scrubOverlayView {
            existing.frame = view.bounds
            existing.updateConfiguration(
                geometry: geometry,
                fontSize: fontSize,
                isBackgroundVisible: isBackgroundVisible
            )
            return existing
        }

        let overlay = ReaderEPUBScrubOverlayView(
            package: package,
            previewCache: scrubPreviewCache,
            geometry: geometry,
            fontSize: fontSize,
            isBackgroundVisible: isBackgroundVisible
        )
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isHidden = true
        overlay.onContentBecameVisible = { [weak self, weak overlay] in
            guard let self, let overlay else { return }
            guard self.isScrubbingActive || self.pendingScrubHandoffSpine != nil else { return }
            self.showScrubOverlayAndHidePager(overlay)
        }
        overlay.onFragmentColumnsMeasured = { [weak self] spineIndex, columns in
            self?.onFragmentColumnsMeasured?(spineIndex, columns)
        }
        view.addSubview(overlay)
        scrubOverlayView = overlay
        return overlay
    }

    private func showScrubOverlayAndHidePager(_ overlay: ReaderEPUBScrubOverlayView) {
        overlay.isHidden = false
        setPagerContentHidden(true)
    }

    private func hideScrubOverlayAndRevealPager() {
        scrubOverlayView?.isHidden = true
        setPagerContentHidden(false)
    }

    private func setPagerContentHidden(_ hidden: Bool) {
        guard isOverlayCoveringPager != hidden else { return }
        isOverlayCoveringPager = hidden
        for subview in view.subviews where subview !== scrubOverlayView {
            subview.alpha = hidden ? 0 : 1
        }
    }

    private func clearPendingHandoff() {
        pendingScrubHandoffSpine = nil
        scrubHandoffTimeoutTask?.cancel()
        scrubHandoffTimeoutTask = nil
    }

    private func cacheActiveSpreadSnapshotIfNeeded() {
        guard let active = activeChapterController,
              active.isDocumentReadyForScrubbing,
              let geometry = currentValidGeometry else {
            return
        }
        let layoutKey = ReaderEPUBScrubPreviewCache.LayoutKey(
            spreadWidth: geometry.spreadWidth,
            spreadHeight: geometry.spreadHeight,
            pageMode: geometry.pageMode,
            fontSize: fontSize,
            isBackgroundVisible: isBackgroundVisible
        )
        let spineIndex = active.spineIndex
        let localSpread = active.currentLocalSpreadIndex
        let columnCount = active.columnCountInChapter
        guard scrubPreviewCache.entry(
            forSpineIndex: spineIndex,
            localSpreadIndex: localSpread,
            layoutKey: layoutKey
        ) == nil else {
            return
        }

        Task { @MainActor [weak self, weak active] in
            guard let self, let active,
                  let snapshot = await active.snapshotSpreadForPreviewCache() else {
                return
            }
            self.scrubPreviewCache.store(
                image: snapshot,
                columnCount: columnCount,
                spineIndex: spineIndex,
                localSpreadIndex: localSpread,
                layoutKey: layoutKey
            )
        }
    }
}
