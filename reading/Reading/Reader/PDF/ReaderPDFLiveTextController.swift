import CoreGraphics
import Foundation
import UIKit
import VisionKit

// MARK: - Per-Book Live Text Analysis Cache

/// Shares a single app-wide `ImageAnalyzer` (per VisionKit best practices) while keeping
/// a compact per-book in-memory cache of recent `ImageAnalysis` results for scanned PDF / DjVu pages.
@MainActor
final class ReaderPDFLiveTextCache {
    private static let sharedAnalyzer: ImageAnalyzer? = {
        guard ImageAnalyzer.isSupported else { return nil }
        return ImageAnalyzer()
    }()

    private let maxEntries = 12
    private var entries: [Int: ImageAnalysis] = [:]
    private var accessOrder: [Int] = []
    private var inFlightTasks: [Int: Task<ImageAnalysis?, Never>] = [:]

    var isSupported: Bool {
        Self.sharedAnalyzer != nil
    }

    func cachedAnalysis(forPageAt pageIndex: Int) -> ImageAnalysis? {
        guard let existing = entries[pageIndex] else { return nil }
        touch(pageIndex)
        return existing
    }

    func analyze(image: UIImage, forPageAt pageIndex: Int) async -> ImageAnalysis? {
        if let cached = cachedAnalysis(forPageAt: pageIndex) {
            return cached
        }
        guard let analyzer = Self.sharedAnalyzer else {
            return nil
        }

        if let existingTask = inFlightTasks[pageIndex] {
            return await existingTask.value
        }

        let task = Task<ImageAnalysis?, Never> {
            let configuration = ImageAnalyzer.Configuration([.text])
            do {
                let analysis = try await analyzer.analyze(image, configuration: configuration)
                guard !Task.isCancelled else { return nil }
                return analysis
            } catch {
                return nil
            }
        }
        inFlightTasks[pageIndex] = task

        let result = await task.value
        inFlightTasks.removeValue(forKey: pageIndex)

        if let result, !Task.isCancelled {
            store(result, forPageAt: pageIndex)
        }
        return result
    }

    func clear() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        entries.removeAll()
        accessOrder.removeAll()
    }

    private func store(_ analysis: ImageAnalysis, forPageAt pageIndex: Int) {
        entries[pageIndex] = analysis
        touch(pageIndex)
        while accessOrder.count > maxEntries {
            let oldest = accessOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    private func touch(_ pageIndex: Int) {
        if let idx = accessOrder.firstIndex(of: pageIndex) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(pageIndex)
    }
}

// MARK: - Live Text Image View

/// `UIImageView` subclass hosting VisionKit `ImageAnalysisInteraction` that demotes `Select All`
/// into the overflow (`>`) group so `Translate` appears on the primary edit menu bar.
@MainActor
final class ReaderLiveTextImageView: UIImageView {
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        ReaderEditMenuCustomizer.demoteSelectAll(in: builder)
    }
}

// MARK: - Slot Live Text Interaction Controller

/// Manages VisionKit `ImageAnalysisInteraction` on a page slot's `UIImageView` as an automatic
/// fallback for scanned/image-only PDF pages and DjVu books.
@MainActor
final class ReaderPDFLiveTextController: NSObject, ImageAnalysisInteractionDelegate {
    private weak var imageView: UIImageView?
    private let interaction: ImageAnalysisInteraction

    private var isEnabled = false
    private var activePageIndex: Int?
    private var analysisTask: Task<Void, Never>?
    private var lastReportedHasSelection = false

    var onSelectionStateChanged: ((Bool) -> Void)?

    var hasActiveSelection: Bool {
        interaction.hasActiveTextSelection
    }

    init(imageView: UIImageView) {
        self.imageView = imageView
        self.interaction = ImageAnalysisInteraction()
        super.init()

        interaction.preferredInteractionTypes = .textSelection
        interaction.isSupplementaryInterfaceHidden = true
        interaction.delegate = self
        imageView.addInteraction(interaction)
    }

    func activate(
        forPageAt pageIndex: Int,
        opaqueImage: UIImage,
        cache: ReaderPDFLiveTextCache
    ) {
        guard cache.isSupported else {
            deactivate()
            return
        }

        if isEnabled, activePageIndex == pageIndex, interaction.analysis != nil {
            imageView?.isUserInteractionEnabled = true
            interaction.setContentsRectNeedsUpdate()
            return
        }

        analysisTask?.cancel()
        analysisTask = nil
        isEnabled = true
        activePageIndex = pageIndex

        if let cached = cache.cachedAnalysis(forPageAt: pageIndex) {
            applyAnalysis(cached, forPageAt: pageIndex)
            return
        }

        interaction.resetTextSelection()
        interaction.analysis = nil
        imageView?.isUserInteractionEnabled = false
        reportSelectionStateIfNeeded()

        analysisTask = Task { [weak self] in
            let analysis = await cache.analyze(image: opaqueImage, forPageAt: pageIndex)
            guard !Task.isCancelled, let self else { return }
            guard self.isEnabled, self.activePageIndex == pageIndex else { return }
            if let analysis {
                self.applyAnalysis(analysis, forPageAt: pageIndex)
            }
        }
    }

    func deactivate() {
        analysisTask?.cancel()
        analysisTask = nil
        isEnabled = false
        activePageIndex = nil

        if interaction.hasActiveTextSelection {
            interaction.resetTextSelection()
        }
        interaction.analysis = nil
        imageView?.isUserInteractionEnabled = false
        reportSelectionStateIfNeeded()
    }

    func clearSelection() {
        if interaction.hasActiveTextSelection {
            interaction.resetTextSelection()
        }
        reportSelectionStateIfNeeded()
    }

    func notifyLayoutChanged() {
        guard isEnabled, interaction.analysis != nil else { return }
        interaction.setContentsRectNeedsUpdate()
    }

    // MARK: - ImageAnalysisInteractionDelegate

    func interaction(
        _ interaction: ImageAnalysisInteraction,
        shouldBeginAt point: CGPoint,
        for interactionType: ImageAnalysisInteraction.InteractionTypes
    ) -> Bool {
        isEnabled && interaction.analysis != nil
    }

    func textSelectionDidChange(_ interaction: ImageAnalysisInteraction) {
        reportSelectionStateIfNeeded()
    }

    // MARK: - Private Helpers

    private func applyAnalysis(_ analysis: ImageAnalysis, forPageAt pageIndex: Int) {
        guard isEnabled, activePageIndex == pageIndex else { return }
        interaction.analysis = analysis
        interaction.preferredInteractionTypes = .textSelection
        interaction.setSupplementaryInterfaceHidden(true, animated: false)
        imageView?.isUserInteractionEnabled = true
        interaction.setContentsRectNeedsUpdate()
        reportSelectionStateIfNeeded()
    }

    private func reportSelectionStateIfNeeded() {
        let active = interaction.hasActiveTextSelection
        guard active != lastReportedHasSelection else { return }
        lastReportedHasSelection = active
        onSelectionStateChanged?(active)
    }
}
