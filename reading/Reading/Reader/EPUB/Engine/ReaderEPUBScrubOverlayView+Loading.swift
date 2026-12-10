import CoreGraphics
import Foundation
import UIKit
import WebKit

extension ReaderEPUBScrubOverlayView: WKNavigationDelegate, WKScriptMessageHandler {
    // MARK: - Loading & Coalescing

    func stopInFlightAndResetLoadedState() {
        stallTimeoutTask?.cancel()
        stallTimeoutTask = nil
        nextChapterTask?.cancel()
        nextChapterTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        webView.stopLoading()
        webView.alpha = 0
        loadedSpineIndex = nil
        inFlightSpineIndex = nil
        inFlightTarget = nil
        inFlightStartedAt = nil
        hasPaintedInFlightChapter = false
        hasVisibleContent = false
        previewImageView.isHidden = true
        previewImageView.image = nil
    }

    func startLoading(target: ReaderEPUBScrubTarget) {
        guard package.spineItems.indices.contains(target.spineIndex), geometry.isValid else { return }
        stallTimeoutTask?.cancel()
        nextChapterTask?.cancel()
        nextChapterTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil

        inFlightSpineIndex = target.spineIndex
        inFlightTarget = target
        inFlightStartedAt = .now
        hasPaintedInFlightChapter = false

        let spineIndex = target.spineIndex
        stallTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self else { return }
            guard self.inFlightSpineIndex == spineIndex, !self.hasPaintedInFlightChapter else { return }
            self.webView.stopLoading()
            self.inFlightSpineIndex = nil
            self.inFlightTarget = nil
            self.inFlightStartedAt = nil
            if let next = self.desiredTarget, next.spineIndex != spineIndex {
                self.startLoading(target: next)
            }
        }

        let item = package.spineItems[spineIndex]
        webView.loadFileURL(item.fileURL, allowingReadAccessTo: package.extractedRootURL)
    }

    func resolveSpreadIndex(
        for target: ReaderEPUBScrubTarget,
        spreadCount: Int
    ) -> Int {
        let clampedCount = max(1, spreadCount)
        if target.isChapterExact {
            return min(max(0, target.localSpreadIndex), clampedCount - 1)
        }
        guard clampedCount > 1 else { return 0 }
        let clampedProgression = min(max(target.progression, 0), 1)
        return min(clampedCount - 1, Int((clampedProgression * Double(clampedCount - 1)).rounded()))
    }

    func applyLoadedChapterScroll(localSpreadIndex: Int, useJSSync: Bool) {
        displayedLocalSpreadIndex = localSpreadIndex
        let targetX = CGFloat(localSpreadIndex) * CGFloat(geometry.spreadWidth)
        webView.scrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
        if useJSSync {
            webView.evaluateJavaScript("window.scrollTo(\(Int(targetX)), 0);", completionHandler: nil)
        }
    }

    func completeChapterMetrics(
        spineIndex: Int,
        columnCount: Int,
        spreadCount: Int,
        actualScrollWidth: CGFloat?
    ) {
        guard inFlightSpineIndex == spineIndex else { return }

        let safeCols = max(1, columnCount)
        let safeSpreads = max(1, spreadCount)
        loadedSpineIndex = spineIndex
        loadedColumnCount = safeCols
        loadedSpreadCount = safeSpreads
        hasPaintedInFlightChapter = true

        let spreadW = CGFloat(geometry.spreadWidth)
        let targetContentWidth = CGFloat(safeSpreads) * spreadW
        let effectiveScrollWidth = actualScrollWidth ?? max(spreadW, webView.scrollView.contentSize.width)
        let trailingInset: CGFloat = safeSpreads > 1
            ? min(spreadW, max(0, targetContentWidth - effectiveScrollWidth))
            : 0
        webView.scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: trailingInset)

        let activeTarget: ReaderEPUBScrubTarget
        if let desired = desiredTarget, desired.spineIndex == spineIndex {
            activeTarget = desired
        } else if let inFlight = inFlightTarget {
            activeTarget = inFlight
        } else {
            activeTarget = ReaderEPUBScrubTarget(
                spineIndex: spineIndex,
                localSpreadIndex: 0,
                progression: 0,
                isChapterExact: true
            )
        }

        let targetSpread = resolveSpreadIndex(for: activeTarget, spreadCount: safeSpreads)
        applyLoadedChapterScroll(localSpreadIndex: targetSpread, useJSSync: true)
        previewImageView.isHidden = true
        webView.alpha = 1
        updatePaperAndSpine(columnCount: safeCols, localSpreadIndex: targetSpread)
        markContentVisibleIfNeeded()

        measureFragmentsIfNeeded(forSpineIndex: spineIndex, columnCount: safeCols)

        stallTimeoutTask?.cancel()
        stallTimeoutTask = nil
        inFlightSpineIndex = nil
        inFlightTarget = nil
        inFlightStartedAt = nil

        if let desired = desiredTarget, desired.spineIndex != spineIndex {
            // Yield 1 display frame (~16ms) so CoreAnimation commits the rendered chapter before loading the next.
            nextChapterTask?.cancel()
            nextChapterTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self else { return }
                self.nextChapterTask = nil
                guard self.inFlightSpineIndex == nil,
                      let latest = self.desiredTarget,
                      latest.spineIndex != self.loadedSpineIndex else {
                    return
                }
                self.startLoading(target: latest)
            }
        } else {
            scheduleOpportunisticSnapshot(
                spineIndex: spineIndex,
                localSpreadIndex: targetSpread,
                columnCount: safeCols
            )
        }
    }

    func markContentVisibleIfNeeded() {
        guard !hasVisibleContent else { return }
        hasVisibleContent = true
        onContentBecameVisible?()
    }

    func scheduleOpportunisticSnapshot(
        spineIndex: Int,
        localSpreadIndex: Int,
        columnCount: Int
    ) {
        let layoutKey = currentLayoutKey
        guard previewCache.entry(
            forSpineIndex: spineIndex,
            localSpreadIndex: localSpreadIndex,
            layoutKey: layoutKey
        ) == nil else {
            return
        }

        snapshotTask?.cancel()
        snapshotTask = Task { @MainActor [weak self] in
            // Wait briefly so WebKit commits tiles and we never snapshot mid-sweep.
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled, let self else { return }
            guard self.inFlightSpineIndex == nil,
                  self.loadedSpineIndex == spineIndex,
                  self.displayedLocalSpreadIndex == localSpreadIndex,
                  self.currentLayoutKey == layoutKey,
                  self.geometry.isValid else {
                return
            }

            let spreadW = CGFloat(self.geometry.spreadWidth)
            let spreadH = CGFloat(self.geometry.spreadHeight)
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: spreadW, height: spreadH)
            config.snapshotWidth = NSNumber(value: Double(min(spreadW, 480)))
            config.afterScreenUpdates = false

            guard let snapshot = try? await self.webView.takeSnapshot(configuration: config),
                  !Task.isCancelled,
                  self.inFlightSpineIndex == nil,
                  self.loadedSpineIndex == spineIndex,
                  self.displayedLocalSpreadIndex == localSpreadIndex,
                  self.currentLayoutKey == layoutKey else {
                return
            }

            self.previewCache.store(
                image: snapshot,
                columnCount: columnCount,
                spineIndex: spineIndex,
                localSpreadIndex: localSpreadIndex,
                layoutKey: layoutKey
            )
        }
    }

    private func measureFragmentsIfNeeded(forSpineIndex spineIndex: Int, columnCount: Int) {
        guard !didReportFragmentsForSpine.contains(spineIndex) else { return }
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
            didReportFragmentsForSpine.insert(spineIndex)
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: uniqueFragments),
              let jsonArray = String(data: data, encoding: .utf8) else {
            return
        }
        didReportFragmentsForSpine.insert(spineIndex)
        let js = "window.__readingFragmentColumnIndices ? window.__readingFragmentColumnIndices(\(jsonArray)) : null"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let rawResult = result as? [String: Any] else { return }
            let maxCol = max(0, columnCount - 1)
            var measured: [String: Int] = [:]
            for (fragment, value) in rawResult {
                if let number = value as? NSNumber {
                    measured[fragment] = min(max(0, number.intValue), maxCol)
                }
            }
            if !measured.isEmpty {
                self.onFragmentColumnsMeasured?(spineIndex, measured)
            }
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == ReaderEPUBWebScript.scrubMessageHandlerName,
              let body = message.body as? [String: Any],
              (body["type"] as? String) == "ready",
              let loadingSpine = inFlightSpineIndex,
              package.spineItems.indices.contains(loadingSpine) else {
            return
        }

        let expectedURL = package.spineItems[loadingSpine].fileURL.standardizedFileURL
        if let currentURL = webView.url?.standardizedFileURL, currentURL != expectedURL {
            return
        }

        let cols = (body["columnCount"] as? NSNumber)?.intValue ?? 1
        let spreads = (body["spreadCount"] as? NSNumber)?.intValue ?? 1
        let scrollW = (body["actualScrollWidth"] as? NSNumber).map { CGFloat($0.doubleValue) }

        completeChapterMetrics(
            spineIndex: loadingSpine,
            columnCount: cols,
            spreadCount: spreads,
            actualScrollWidth: scrollW
        )
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Fallback if DOMContentLoaded script message did not fire.
        if let loadingSpine = inFlightSpineIndex, !hasPaintedInFlightChapter {
            let script = ReaderEPUBWebScript.setupScript(
                geometry: geometry,
                fontSize: fontSize,
                transparentBackground: isBackgroundVisible
            )
            webView.evaluateJavaScript(script) { [weak self] _, _ in
                guard let self, self.inFlightSpineIndex == loadingSpine, !self.hasPaintedInFlightChapter else { return }
                webView.evaluateJavaScript(
                    "window.__readingMeasureLayout ? window.__readingMeasureLayout() : null"
                ) { [weak self] result, _ in
                    guard let self, self.inFlightSpineIndex == loadingSpine, !self.hasPaintedInFlightChapter else { return }
                    let metrics = result as? [String: Any]
                    let cols = (metrics?["columnCount"] as? NSNumber)?.intValue ?? 1
                    let spreads = (metrics?["spreadCount"] as? NSNumber)?.intValue ?? 1
                    let scrollW = (metrics?["actualScrollWidth"] as? NSNumber).map { CGFloat($0.doubleValue) }
                    self.completeChapterMetrics(
                        spineIndex: loadingSpine,
                        columnCount: cols,
                        spreadCount: spreads,
                        actualScrollWidth: scrollW
                    )
                }
            }
            return
        }

        // Re-sync scrollView contentOffset once full subresources (e.g., images) finish loading
        // in case UIKit clamped contentOffset before WebKit updated contentSize.
        if inFlightSpineIndex == nil,
           let loadedSpine = loadedSpineIndex,
           package.spineItems.indices.contains(loadedSpine),
           webView.url?.standardizedFileURL == package.spineItems[loadedSpine].fileURL.standardizedFileURL {
            let expectedX = CGFloat(displayedLocalSpreadIndex) * CGFloat(geometry.spreadWidth)
            if abs(webView.scrollView.contentOffset.x - expectedX) > 1 {
                webView.scrollView.setContentOffset(CGPoint(x: expectedX, y: 0), animated: false)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recoverAfterFailedLoad()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recoverAfterFailedLoad()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadedSpineIndex = nil
        recoverAfterFailedLoad()
    }

    private func recoverAfterFailedLoad() {
        guard let failedSpine = inFlightSpineIndex else { return }
        stallTimeoutTask?.cancel()
        stallTimeoutTask = nil
        inFlightSpineIndex = nil
        inFlightTarget = nil
        inFlightStartedAt = nil
        hasPaintedInFlightChapter = false
        if let desired = desiredTarget, desired.spineIndex != failedSpine {
            startLoading(target: desired)
        }
    }
}
