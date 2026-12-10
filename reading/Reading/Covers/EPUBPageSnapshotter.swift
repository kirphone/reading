import CoreGraphics
import Foundation
import UIKit
import WebKit

/// Offscreen `WKWebView` snapshotter used as a fallback for EPUB cover and part thumbnails.
@MainActor
final class EPUBPageSnapshotter: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var navigationContinuation: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?

    static func snapshot(
        xhtmlURL: URL,
        readAccessURL: URL,
        progression: Double,
        fragment: String?,
        pixelSize: CGSize
    ) async -> UIImage? {
        let snapshotter = EPUBPageSnapshotter()
        return await snapshotter.render(
            xhtmlURL: xhtmlURL,
            readAccessURL: readAccessURL,
            progression: progression,
            fragment: fragment,
            pixelSize: pixelSize
        )
    }

    private func render(
        xhtmlURL: URL,
        readAccessURL: URL,
        progression: Double,
        fragment: String?,
        pixelSize: CGSize
    ) async -> UIImage? {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let viewportSize = CGSize(width: 340, height: 480)
        let webView = WKWebView(frame: CGRect(origin: .zero, size: viewportSize), configuration: configuration)
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white
        webView.navigationDelegate = self
        self.webView = webView

        defer {
            timeoutTask?.cancel()
            timeoutTask = nil
            webView.stopLoading()
            webView.navigationDelegate = nil
            self.webView = nil
        }

        let loaded = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            self.navigationContinuation = continuation
            self.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.finishNavigation(success: false)
            }
            webView.loadFileURL(xhtmlURL, allowingReadAccessTo: readAccessURL)
        }

        guard loaded else { return nil }

        if let fragment, !fragment.isEmpty {
            let escaped = fragment
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            _ = try? await webView.evaluateJavaScript("""
                (function() {
                    var el = document.getElementById('\(escaped)');
                    if (el) { el.scrollIntoView({ behavior: 'instant', block: 'start' }); }
                })();
                """)
        } else if progression > 0.001 {
            let clamped = min(max(progression, 0), 1)
            _ = try? await webView.evaluateJavaScript("""
                (function() {
                    var maxY = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
                    window.scrollTo(0, Math.round(maxY * \(clamped)));
                })();
                """)
        }

        try? await Task.sleep(for: .milliseconds(80))

        let snapshotConfig = WKSnapshotConfiguration()
        snapshotConfig.rect = CGRect(origin: .zero, size: viewportSize)
        snapshotConfig.snapshotWidth = NSNumber(value: Double(pixelSize.width))
        snapshotConfig.afterScreenUpdates = true

        return try? await webView.takeSnapshot(configuration: snapshotConfig)
    }

    private func finishNavigation(success: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let continuation = navigationContinuation else { return }
        navigationContinuation = nil
        continuation.resume(returning: success)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishNavigation(success: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishNavigation(success: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishNavigation(success: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishNavigation(success: false)
    }
}
