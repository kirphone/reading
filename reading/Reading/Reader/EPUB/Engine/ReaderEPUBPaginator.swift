import CoreGraphics
import Foundation
import WebKit

// MARK: - Weak Script Message Proxy

@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - Background EPUB Paginator

@MainActor
final class ReaderEPUBPaginator: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var navigationContinuation: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var paginationTask: Task<Void, Never>?
    private var isPaused = false
    private var didTerminateWebContent = false

    func setPaused(_ paused: Bool) {
        isPaused = paused
    }

    func cancel() {
        paginationTask?.cancel()
        paginationTask = nil
        finishNavigation(success: false)
        teardownWebView()
    }

    func start(
        package: ReaderEPUBPackage,
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int,
        onChapterMeasured: @escaping @MainActor (Int, Int, [String: Int]) -> Void,
        onComplete: @escaping @MainActor ([Int], [Int: [String: Int]], Bool) -> Void
    ) {
        cancel()
        guard geometry.isValid else { return }
        let clampedFontSize = ReaderEPUBTypography.clamped(fontSize)

        let requiredFragmentsBySpine = Self.fragmentsBySpine(for: package)

        if let cached = ReaderEPUBDiskCache.loadPagination(
            forBookFileName: package.bookFileName,
            viewportWidth: geometry.spreadWidth,
            viewportHeight: geometry.spreadHeight,
            fontSize: clampedFontSize,
            pagesPerSpread: geometry.pagesPerSpread
        ), cached.columnCounts.count == package.spineItems.count,
           Self.cachedFragmentsSatisfyRequirements(
               cached.fragmentColumnsBySpine,
               requiredFragmentsBySpine: requiredFragmentsBySpine
           ) {
            onComplete(cached.columnCounts, cached.fragmentColumnsBySpine, true)
            return
        }

        paginationTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.measureAllChapters(
                package: package,
                geometry: geometry,
                fontSize: clampedFontSize,
                fragmentsBySpine: requiredFragmentsBySpine,
                onChapterMeasured: onChapterMeasured
            )
            guard !Task.isCancelled, let result else {
                self.teardownWebView()
                return
            }
            if result.isExact {
                ReaderEPUBDiskCache.savePagination(
                    result.pagination,
                    forBookFileName: package.bookFileName,
                    viewportWidth: geometry.spreadWidth,
                    viewportHeight: geometry.spreadHeight,
                    fontSize: clampedFontSize,
                    pagesPerSpread: geometry.pagesPerSpread
                )
            }
            self.teardownWebView()
            onComplete(result.pagination.columnCounts, result.pagination.fragmentColumnsBySpine, result.isExact)
        }
    }

    private static func fragmentsBySpine(for package: ReaderEPUBPackage) -> [Int: [String]] {
        var setsBySpine: [Int: Set<String>] = [:]
        for item in package.tableOfContents {
            guard let spineIndex = item.spineIndex,
                  let fragment = item.fragment,
                  !fragment.isEmpty else {
                continue
            }
            setsBySpine[spineIndex, default: []].insert(fragment)
        }
        return setsBySpine.mapValues { Array($0) }
    }

    private static func cachedFragmentsSatisfyRequirements(
        _ cachedFragmentsBySpine: [Int: [String: Int]],
        requiredFragmentsBySpine: [Int: [String]]
    ) -> Bool {
        for (spineIndex, fragments) in requiredFragmentsBySpine where !fragments.isEmpty {
            guard let cachedForSpine = cachedFragmentsBySpine[spineIndex],
                  !cachedForSpine.isEmpty else {
                return false
            }
        }
        return true
    }

    private func makeMeasurementWebView(for geometry: ReaderEPUBSpreadGeometry) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let frame = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(geometry.spreadWidth),
            height: CGFloat(geometry.spreadHeight)
        )
        let webView = WKWebView(frame: frame, configuration: config)
        webView.isOpaque = false
        webView.navigationDelegate = self
        self.webView = webView
        self.didTerminateWebContent = false
        return webView
    }

    private func measureAllChapters(
        package: ReaderEPUBPackage,
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int,
        fragmentsBySpine: [Int: [String]],
        onChapterMeasured: @escaping @MainActor (Int, Int, [String: Int]) -> Void
    ) async -> (pagination: ReaderEPUBCachedPagination, isExact: Bool)? {
        var webView = makeMeasurementWebView(for: geometry)

        var counts = [Int](repeating: 1, count: package.spineItems.count)
        var fragmentColumnsBySpine: [Int: [String: Int]] = [:]
        var allChaptersExact = true

        for spineItem in package.spineItems {
            if Task.isCancelled { return nil }
            while isPaused {
                try? await Task.sleep(for: .milliseconds(80))
                if Task.isCancelled { return nil }
            }

            if didTerminateWebContent {
                teardownWebView()
                webView = makeMeasurementWebView(for: geometry)
            }

            var loaded = await loadChapter(
                fileURL: spineItem.fileURL,
                readAccessURL: package.extractedRootURL,
                in: webView
            )
            if Task.isCancelled { return nil }

            if !loaded {
                teardownWebView()
                webView = makeMeasurementWebView(for: geometry)
                loaded = await loadChapter(
                    fileURL: spineItem.fileURL,
                    readAccessURL: package.extractedRootURL,
                    in: webView
                )
                if Task.isCancelled { return nil }
            }

            guard loaded else {
                allChaptersExact = false
                counts[spineItem.index] = max(1, Int((Double(spineItem.fileSizeBytes) / 2400.0).rounded()))
                continue
            }

            let script = ReaderEPUBWebScript.setupScript(
                geometry: geometry,
                fontSize: fontSize,
                transparentBackground: false
            )
            _ = try? await webView.evaluateJavaScript(script)
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return nil }

            let measured = await evaluateColumnCount(in: webView)
            if Task.isCancelled { return nil }

            let columnCount: Int
            if let measured, measured >= 1 {
                columnCount = measured
            } else {
                allChaptersExact = false
                columnCount = max(1, Int((Double(spineItem.fileSizeBytes) / 2400.0).rounded()))
            }
            counts[spineItem.index] = columnCount

            var fragmentColumns: [String: Int] = [:]
            if let chapterFragments = fragmentsBySpine[spineItem.index], !chapterFragments.isEmpty {
                fragmentColumns = await evaluateFragmentColumns(
                    fragments: chapterFragments,
                    columnCount: columnCount,
                    in: webView
                )
                if !fragmentColumns.isEmpty {
                    fragmentColumnsBySpine[spineItem.index] = fragmentColumns
                }
            }
            if Task.isCancelled { return nil }

            if measured != nil {
                onChapterMeasured(spineItem.index, columnCount, fragmentColumns)
            }
        }

        return (
            pagination: ReaderEPUBCachedPagination(
                columnCounts: counts,
                fragmentColumnsBySpine: fragmentColumnsBySpine
            ),
            isExact: allChaptersExact
        )
    }

    private func loadChapter(
        fileURL: URL,
        readAccessURL: URL,
        in webView: WKWebView
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            self.navigationContinuation = continuation
            self.timeoutTask?.cancel()
            self.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.finishNavigation(success: false)
            }
            webView.loadFileURL(fileURL, allowingReadAccessTo: readAccessURL)
        }
    }

    private func evaluateColumnCount(in webView: WKWebView) async -> Int? {
        guard let result = try? await webView.evaluateJavaScript(
            "window.__readingMeasureLayout ? window.__readingMeasureLayout() : null"
        ) as? [String: Any] else {
            return nil
        }
        return (result["columnCount"] as? NSNumber)?.intValue
    }

    private func evaluateFragmentColumns(
        fragments: [String],
        columnCount: Int,
        in webView: WKWebView
    ) async -> [String: Int] {
        guard !fragments.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: fragments),
              let jsonArray = String(data: data, encoding: .utf8),
              let rawResult = try? await webView.evaluateJavaScript(
                  "window.__readingFragmentColumnIndices ? window.__readingFragmentColumnIndices(\(jsonArray)) : null"
              ) as? [String: Any] else {
            return [:]
        }

        let maxColumn = max(0, columnCount - 1)
        var measured: [String: Int] = [:]
        for (fragment, value) in rawResult {
            if let number = value as? NSNumber {
                measured[fragment] = min(max(0, number.intValue), maxColumn)
            }
        }
        return measured
    }

    private func finishNavigation(success: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let continuation = navigationContinuation else { return }
        navigationContinuation = nil
        continuation.resume(returning: success)
    }

    private func teardownWebView() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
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
        didTerminateWebContent = true
        finishNavigation(success: false)
    }
}
