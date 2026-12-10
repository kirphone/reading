import CoreGraphics
import Foundation
import QuartzCore
import UIKit
import WebKit

extension ReaderEPUBChapterViewController: WKNavigationDelegate, WKScriptMessageHandler, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadRetryCount = 0
        hasFinishedWebNavigation = true
        guard geometry.isValid else { return }
        scheduleLayoutAndPosition()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleWebNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleWebNavigationFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if isDocumentReady {
            pendingAlignment = .localSpread(currentLocalSpreadIndex)
        }
        loadChapter()
    }

    private func handleWebNavigationFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if loadRetryCount < 1 {
            loadRetryCount += 1
            loadChapter()
            return
        }
        didFailInitialLoad = true
        activityIndicator.stopAnimating()
        onDocumentReady(spineIndex)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.navigationType == .linkActivated,
              let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if url.isFileURL {
            let rootPath = package.extractedRootURL.resolvingSymlinksInPath().standardizedFileURL.path
            let targetPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            let decodedFragment = url.fragment?.removingPercentEncoding ?? url.fragment
            let sourceLocation = EPUBLocation(
                spineIndex: spineIndex,
                progression: currentProgression
            )
            if targetPath.hasPrefix(rootPath + "/") {
                let relative = String(targetPath.dropFirst(rootPath.count + 1))
                if let targetSpine = package.spineIndex(forResolvedPath: relative) {
                    let location = EPUBLocation(
                        spineIndex: targetSpine,
                        progression: 0,
                        fragment: decodedFragment
                    )
                    onInternalLink(sourceLocation, currentLocalSpreadIndex, location)
                    decisionHandler(.cancel)
                    return
                }
            }
            if let fragment = decodedFragment, !fragment.isEmpty {
                let location = EPUBLocation(
                    spineIndex: spineIndex,
                    progression: 0,
                    fragment: fragment
                )
                onInternalLink(sourceLocation, currentLocalSpreadIndex, location)
                decisionHandler(.cancel)
                return
            }
        }

        decisionHandler(.cancel)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == ReaderEPUBWebScript.messageHandlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }
        if type == "tap" {
            scheduleDeferredSingleTap()
        } else if type == "copy", let text = body["text"] as? String, !text.isEmpty {
            cancelPendingTap()
            UIPasteboard.general.string = text
        } else if type == "link", let href = body["href"] as? String {
            cancelPendingTap()
            guard let targetLocation = package.resolveInternalLink(
                href: href,
                relativeToSpineIndex: spineIndex
            ) else {
                return
            }
            let sourceLocation = EPUBLocation(
                spineIndex: spineIndex,
                progression: currentProgression
            )
            onInternalLink(sourceLocation, currentLocalSpreadIndex, targetLocation)
        }
    }

    private func scheduleDeferredSingleTap() {
        // Ignore tap events fired right after a double-tap zoom gesture.
        if CACurrentMediaTime() - lastDoubleTapTimestamp < 0.35 {
            cancelPendingTap()
            return
        }
        if pendingTapTask != nil {
            cancelPendingTap()
            return
        }
        pendingTapTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(190))
            guard !Task.isCancelled, let self else { return }
            self.pendingTapTask = nil
            self.onTapPage()
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === webDoubleTapRecognizer else {
            return false
        }
        // Do not run simultaneously with WebKit's own built-in 2-tap smart-zoom recognizer.
        if let otherTap = otherGestureRecognizer as? UITapGestureRecognizer,
           otherTap.numberOfTapsRequired == 2,
           otherTap.numberOfTouchesRequired == 1,
           otherTap.view?.isDescendant(of: webView) == true {
            return false
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === webDoubleTapRecognizer,
           let otherTap = otherGestureRecognizer as? UITapGestureRecognizer,
           otherTap.numberOfTapsRequired == 2,
           otherTap.numberOfTouchesRequired == 1,
           otherTap.view?.isDescendant(of: webView) == true {
            return true
        }
        return false
    }

    // MARK: - UIScrollViewDelegate

    func clearActiveTextSelection() {
        webView?.evaluateJavaScript(
            "window.getSelection && window.getSelection().removeAllRanges();",
            completionHandler: nil
        )
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        cancelPendingTap()
        if relativeZoomScale(for: scrollView) <= 1.01 {
            clearActiveTextSelection()
        }
        setWebScrollActive(true)
        onStartDragging()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        cancelPendingTap()
        pendingDoubleTapFinalizeTask?.cancel()
        pendingDoubleTapFinalizeTask = nil
        setWebScrollActive(false)
        onStartDragging()
        scrollView.isPagingEnabled = false
        scrollView.isScrollEnabled = true
        setZoomedState(true)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let zoomed = relativeZoomScale(for: scrollView) > 1.01
        if zoomed {
            scrollView.isPagingEnabled = false
            scrollView.isScrollEnabled = true
        }
        setZoomedState(zoomed)
        updateSinglePagePaperCardPositions()
        updateSpineShadowPosition()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        pendingDoubleTapFinalizeTask?.cancel()
        pendingDoubleTapFinalizeTask = nil
        finalizeZoomStateAfterAnimation(for: scrollView)
    }

    func finalizeZoomStateAfterAnimation(for scrollView: UIScrollView) {
        let relativeZoom = relativeZoomScale(for: scrollView)
        if relativeZoom <= 1.01 {
            scrollView.isPagingEnabled = true
            scrollView.isScrollEnabled = spreadCountInChapter > 1
            setZoomedState(false)

            let spreadW = CGFloat(geometry.spreadWidth)
            if spreadW > 0 {
                let rawSpread = Int((scrollView.contentOffset.x / spreadW).rounded())
                let clamped = min(max(0, rawSpread), max(0, spreadCountInChapter - 1))
                let snappedOffset = CGPoint(x: CGFloat(clamped) * spreadW, y: 0)
                if abs(scrollView.contentOffset.x - snappedOffset.x) > 0.5 || abs(scrollView.contentOffset.y) > 0.5 {
                    isApplyingProgrammaticScroll = true
                    scrollView.setContentOffset(snappedOffset, animated: true)
                    isApplyingProgrammaticScroll = false
                }
                if currentLocalSpreadIndex != clamped {
                    currentLocalSpreadIndex = clamped
                    onSpreadChanged(spineIndex, clamped, columnCountInChapter)
                }
            }
            applyPaperAppearance()
        } else {
            scrollView.isPagingEnabled = false
            scrollView.isScrollEnabled = true
            setZoomedState(true)
            syncSpreadIndexFromScrollView(scrollView)
            updateSinglePagePaperCardPositions()
            updateSpineShadowPosition()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Lock vertical offset to zero only while unzoomed; allow free vertical panning when zoomed.
        if relativeZoomScale(for: scrollView) <= 1.01 && abs(scrollView.contentOffset.y) > 0.5 {
            scrollView.contentOffset.y = 0
        }
        updateSinglePagePaperCardPositions()
        updateSpineShadowPosition()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        syncSpreadIndexFromScrollView(scrollView)
        setWebScrollActive(false)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        syncSpreadIndexFromScrollView(scrollView)
        setWebScrollActive(false)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            syncSpreadIndexFromScrollView(scrollView)
            setWebScrollActive(false)
        }
    }

    private func syncSpreadIndexFromScrollView(_ scrollView: UIScrollView) {
        guard isDocumentReadyForScrubbing, !isApplyingProgrammaticScroll, geometry.spreadWidth > 0 else { return }
        let spreadW = CGFloat(geometry.spreadWidth)
        let relativeZoom = relativeZoomScale(for: scrollView)
        let rawIndex: Int
        if relativeZoom > 1.01 {
            let visibleCenterDocX = (scrollView.contentOffset.x + spreadW * 0.5) / relativeZoom
            rawIndex = Int(floor(visibleCenterDocX / spreadW))
        } else {
            rawIndex = Int((scrollView.contentOffset.x / spreadW).rounded())
        }
        let clamped = min(max(0, rawIndex), max(0, spreadCountInChapter - 1))
        if currentLocalSpreadIndex != clamped {
            currentLocalSpreadIndex = clamped
            applyPaperAppearance()
            onSpreadChanged(spineIndex, clamped, columnCountInChapter)
        } else {
            updateSinglePagePaperCardPositions()
            updateSpineShadowPosition()
        }
    }
}
