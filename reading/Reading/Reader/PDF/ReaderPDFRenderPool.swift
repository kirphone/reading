import CoreGraphics
import DjVuKit
import Foundation
import os
import PDFKit
import UIKit

// MARK: - Fixed-Page Render Worker Protocol

nonisolated private protocol FixedPageRenderWorker: AnyObject, Sendable {
    var queue: DispatchQueue { get }
    var isInteractive: Bool { get }
    func loadMetadata() -> ReaderPDFMetadata?
    func render(key: ReaderPDFRenderJobKey, abortToken: DjVuAbortToken?) -> UIImage?
}

// MARK: - Parallel CGPDFDocument Worker

/// Owns an independent `CGPDFDocument` on a dedicated serial queue so pages render in parallel safely.
nonisolated private final class PDFRenderWorker: FixedPageRenderWorker, @unchecked Sendable {
    let queue: DispatchQueue
    let isInteractive: Bool

    private let fileURL: URL
    private var document: CGPDFDocument?
    private var didAttemptLoad = false

    init(fileURL: URL, label: String, qos: DispatchQoS, isInteractive: Bool) {
        self.fileURL = fileURL
        self.queue = DispatchQueue(label: label, qos: qos)
        self.isInteractive = isInteractive
    }

    func loadMetadata() -> ReaderPDFMetadata? {
        guard let document = loadDocumentIfNeeded(),
              document.numberOfPages > 0 else {
            return nil
        }

        let defaultAspectRatio: CGFloat
        if let firstPage = document.page(at: 1) {
            let size = Self.visualSize(of: firstPage)
            defaultAspectRatio = (size.width > 0 && size.height > 0)
                ? (size.width / size.height)
                : 0.707
        } else {
            defaultAspectRatio = 0.707
        }

        let tableOfContents = Self.extractTableOfContents(
            from: fileURL,
            pageCount: document.numberOfPages
        )

        return ReaderPDFMetadata(
            pageCount: document.numberOfPages,
            defaultAspectRatio: defaultAspectRatio,
            tableOfContents: tableOfContents
        )
    }

    func render(key: ReaderPDFRenderJobKey, abortToken: DjVuAbortToken?) -> UIImage? {
        guard let document = loadDocumentIfNeeded() else { return nil }
        // CGPDFDocument.page(at:) is 1-based.
        let oneBasedIndex = key.pageIndex + 1
        guard oneBasedIndex >= 1,
              oneBasedIndex <= document.numberOfPages,
              let page = document.page(at: oneBasedIndex) else {
            return nil
        }

        let visualSize = Self.visualSize(of: page)
        guard visualSize.width > 0, visualSize.height > 0 else { return nil }

        let slotSize = key.kind.targetSlotSize
        guard slotSize.width >= 1, slotSize.height >= 1 else { return nil }

        let fitScale = min(slotSize.width / visualSize.width, slotSize.height / visualSize.height)
        let drawSize = CGSize(
            width: max(1, (visualSize.width * fitScale).rounded(.down)),
            height: max(1, (visualSize.height * fitScale).rounded(.down))
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = key.kind.renderScale
        format.opaque = true

        let interpolation: CGInterpolationQuality = switch key.kind {
        case .preview: .medium
        case .full, .zoomed: .high
        }

        let renderer = UIGraphicsImageRenderer(size: drawSize, format: format)
        return renderer.image { rendererContext in
            let cgContext = rendererContext.cgContext
            UIColor.white.setFill()
            rendererContext.fill(CGRect(origin: .zero, size: drawSize))

            cgContext.saveGState()
            // Flip UIKit top-left origin into PDF bottom-left coordinates.
            cgContext.translateBy(x: 0, y: drawSize.height)
            cgContext.scaleBy(
                x: drawSize.width / visualSize.width,
                y: -drawSize.height / visualSize.height
            )

            let visualRect = CGRect(origin: .zero, size: visualSize)
            cgContext.clip(to: visualRect)
            // Target rect matches visualSize (scale = 1.0) so getDrawingTransform handles
            // /Rotate, /CropBox intersection, and non-zero origins without suppressing upscaling.
            let pageTransform = page.getDrawingTransform(
                .cropBox,
                rect: visualRect,
                rotate: 0,
                preserveAspectRatio: true
            )
            cgContext.concatenate(pageTransform)
            cgContext.interpolationQuality = interpolation
            cgContext.drawPDFPage(page)
            cgContext.restoreGState()
        }
    }

    private func loadDocumentIfNeeded() -> CGPDFDocument? {
        if !didAttemptLoad {
            didAttemptLoad = true
            if let opened = CGPDFDocument(fileURL as CFURL) {
                if opened.isEncrypted && !opened.isUnlocked {
                    _ = opened.unlockWithPassword("")
                }
                if !opened.isEncrypted || opened.isUnlocked {
                    document = opened
                }
            }
        }
        return document
    }

    private static func visualSize(of page: CGPDFPage) -> CGSize {
        let mediaBox = page.getBoxRect(.mediaBox)
        let cropBox = page.getBoxRect(.cropBox)
        let intersected = cropBox.isEmpty ? mediaBox : cropBox.intersection(mediaBox)
        let box = intersected.isEmpty ? mediaBox : intersected

        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        if rotation == 90 || rotation == 270 {
            return CGSize(width: abs(box.height), height: abs(box.width))
        }
        return CGSize(width: abs(box.width), height: abs(box.height))
    }

    private static func extractTableOfContents(
        from fileURL: URL,
        pageCount: Int
    ) -> [ReaderOutlineItem] {
        guard pageCount > 0,
              let pdfDocument = PDFDocument(url: fileURL),
              let outlineRoot = pdfDocument.outlineRoot,
              outlineRoot.numberOfChildren > 0 else {
            return []
        }

        var items: [ReaderOutlineItem] = []
        let maxDepth = 12
        let maxItems = 5000

        func walk(_ outline: PDFOutline, level: Int) {
            guard items.count < maxItems, level <= maxDepth else { return }
            for index in 0..<outline.numberOfChildren {
                guard items.count < maxItems else { return }
                guard let child = outline.child(at: index) else { continue }
                let rawTitle = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let destinationPage = child.destination?.page
                    ?? (child.action as? PDFActionGoTo)?.destination.page
                let resolvedPageIndex: Int?
                if let destinationPage {
                    let pageIndex = pdfDocument.index(for: destinationPage)
                    resolvedPageIndex = (pageIndex != NSNotFound && pageIndex >= 0 && pageIndex < pageCount)
                        ? pageIndex
                        : nil
                } else {
                    resolvedPageIndex = nil
                }

                var didAppend = false
                if !rawTitle.isEmpty, let resolvedPageIndex {
                    items.append(
                        ReaderOutlineItem(
                            id: "pdf-toc-\(items.count)",
                            title: rawTitle,
                            level: level,
                            pageIndex: resolvedPageIndex
                        )
                    )
                    didAppend = true
                }

                if child.numberOfChildren > 0 {
                    walk(child, level: didAppend ? level + 1 : level)
                }
            }
        }

        walk(outlineRoot, level: 0)
        return items
    }
}

// MARK: - Parallel DjVuDocument Worker

/// Lazily opens a single shared, thread-safe `DjVuDocument` (memory-mapped file + lazy JB2 dicts).
nonisolated private final class SharedDjVuDocumentLoader: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var didAttemptLoad = false
    private var cachedDocument: DjVuDocument?

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func document() -> DjVuDocument? {
        lock.lock()
        defer { lock.unlock() }
        if !didAttemptLoad {
            didAttemptLoad = true
            cachedDocument = DjVuDocument(fileURL: fileURL)
        }
        return cachedDocument
    }
}

nonisolated private final class DjVuRenderWorker: FixedPageRenderWorker, @unchecked Sendable {
    let queue: DispatchQueue
    let isInteractive: Bool

    private let documentLoader: SharedDjVuDocumentLoader

    init(
        documentLoader: SharedDjVuDocumentLoader,
        label: String,
        qos: DispatchQoS,
        isInteractive: Bool
    ) {
        self.documentLoader = documentLoader
        self.queue = DispatchQueue(label: label, qos: qos)
        self.isInteractive = isInteractive
    }

    func loadMetadata() -> ReaderPDFMetadata? {
        guard let document = documentLoader.document(),
              document.pageCount > 0 else {
            return nil
        }

        let outline = document.extractOutline().map { item in
            ReaderOutlineItem(
                id: item.id,
                title: item.title,
                level: item.level,
                pageIndex: item.pageIndex
            )
        }

        return ReaderPDFMetadata(
            pageCount: document.pageCount,
            defaultAspectRatio: document.defaultAspectRatio(),
            tableOfContents: outline
        )
    }

    func render(key: ReaderPDFRenderJobKey, abortToken: DjVuAbortToken?) -> UIImage? {
        guard let document = documentLoader.document() else { return nil }
        let highQuality: Bool = switch key.kind {
        case .preview: false
        case .full, .zoomed: true
        }
        return document.renderPage(
            at: key.pageIndex,
            targetSlotSize: key.kind.targetSlotSize,
            renderScale: key.kind.renderScale,
            highQuality: highQuality,
            abortToken: abortToken
        )
    }
}

// MARK: - Priority-Scheduled Fixed-Page Render Pool

/// Priority-scheduled, truly cancellable render pool with 2 interactive workers + 1 background worker.
/// Supports both PDF (`CGPDFDocument`) and DjVu (`DjVuDocument` with cooperative abort).
nonisolated final class ReaderPDFRenderPool: @unchecked Sendable {
    private final class WaiterToken: @unchecked Sendable {
        var isAttached = false
        var isCancelled = false
        var isResumed = false
        var continuation: CheckedContinuation<UIImage?, Never>?
    }

    private struct ActiveJob {
        let key: ReaderPDFRenderJobKey
        var priority: ReaderPDFRenderPriority
        var sequence: UInt64
        var waiters: [ObjectIdentifier: WaiterToken]
        var isCancelled: Bool = false
        var abortToken: DjVuAbortToken?
    }

    private struct PoolState {
        var pendingJobs: [ReaderPDFRenderJobKey: ActiveJob] = [:]
        var runningJobs: [ReaderPDFRenderJobKey: ActiveJob] = [:]
        var idleInteractiveWorkers: [any FixedPageRenderWorker] = []
        var idleBackgroundWorkers: [any FixedPageRenderWorker] = []
        var nextSequence: UInt64 = 0
        var isShutdown = false
    }

    private let state: OSAllocatedUnfairLock<PoolState>
    private let metadataWorker: any FixedPageRenderWorker
    private let supportsCooperativeAbort: Bool

    init(fileURL: URL, format: BookFormat = .pdf) {
        let worker1: any FixedPageRenderWorker
        let worker2: any FixedPageRenderWorker
        let backgroundWorker: any FixedPageRenderWorker

        switch format {
        case .djvu:
            let sharedLoader = SharedDjVuDocumentLoader(fileURL: fileURL)
            worker1 = DjVuRenderWorker(
                documentLoader: sharedLoader,
                label: "reading.djvu.render.interactive.1",
                qos: .userInitiated,
                isInteractive: true
            )
            worker2 = DjVuRenderWorker(
                documentLoader: sharedLoader,
                label: "reading.djvu.render.interactive.2",
                qos: .userInitiated,
                isInteractive: true
            )
            backgroundWorker = DjVuRenderWorker(
                documentLoader: sharedLoader,
                label: "reading.djvu.render.background",
                qos: .utility,
                isInteractive: false
            )
            self.supportsCooperativeAbort = true

        case .pdf, .epub:
            worker1 = PDFRenderWorker(
                fileURL: fileURL,
                label: "reading.pdf.render.interactive.1",
                qos: .userInitiated,
                isInteractive: true
            )
            worker2 = PDFRenderWorker(
                fileURL: fileURL,
                label: "reading.pdf.render.interactive.2",
                qos: .userInitiated,
                isInteractive: true
            )
            backgroundWorker = PDFRenderWorker(
                fileURL: fileURL,
                label: "reading.pdf.render.background",
                qos: .utility,
                isInteractive: false
            )
            self.supportsCooperativeAbort = false
        }

        self.metadataWorker = worker1
        var initialState = PoolState()
        initialState.idleInteractiveWorkers = [worker1, worker2]
        initialState.idleBackgroundWorkers = [backgroundWorker]
        self.state = OSAllocatedUnfairLock(initialState: initialState)
    }

    func loadMetadata() async -> ReaderPDFMetadata? {
        await withCheckedContinuation { continuation in
            metadataWorker.queue.async { [metadataWorker] in
                let metadata = metadataWorker.loadMetadata()
                continuation.resume(returning: metadata)
            }
        }
    }

    func hasInteractiveWork() -> Bool {
        state.withLock { pool in
            pool.pendingJobs.values.contains { $0.priority.usesInteractiveWorker }
                || pool.runningJobs.values.contains { $0.priority.usesInteractiveWorker }
        }
    }

    func render(key: ReaderPDFRenderJobKey, priority: ReaderPDFRenderPriority) async -> UIImage? {
        let token = WaiterToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueueOrAttach(
                    token: token,
                    key: key,
                    priority: priority,
                    continuation: continuation
                )
            }
        } onCancel: {
            cancel(token: token, key: key)
        }
    }

    func shutdown() {
        let (waitersToCancel, abortTokens): ([CheckedContinuation<UIImage?, Never>], [DjVuAbortToken]) =
            state.withLock { pool in
                pool.isShutdown = true
                var continuations: [CheckedContinuation<UIImage?, Never>] = []
                var tokensToAbort: [DjVuAbortToken] = []

                for job in pool.pendingJobs.values {
                    for token in job.waiters.values where !token.isResumed {
                        token.isResumed = true
                        if let cont = token.continuation {
                            token.continuation = nil
                            continuations.append(cont)
                        }
                    }
                }
                pool.pendingJobs.removeAll()

                for key in pool.runningJobs.keys {
                    pool.runningJobs[key]?.isCancelled = true
                    if let abortToken = pool.runningJobs[key]?.abortToken {
                        tokensToAbort.append(abortToken)
                    }
                    if let job = pool.runningJobs[key] {
                        for token in job.waiters.values where !token.isResumed {
                            token.isResumed = true
                            if let cont = token.continuation {
                                token.continuation = nil
                                continuations.append(cont)
                            }
                        }
                    }
                }
                return (continuations, tokensToAbort)
            }

        for abortToken in abortTokens {
            abortToken.cancel()
        }
        for continuation in waitersToCancel {
            continuation.resume(returning: nil)
        }
    }

    private func enqueueOrAttach(
        token: WaiterToken,
        key: ReaderPDFRenderJobKey,
        priority: ReaderPDFRenderPriority,
        continuation: CheckedContinuation<UIImage?, Never>
    ) {
        enum Action {
            case immediateNil
            case dispatch(worker: any FixedPageRenderWorker, key: ReaderPDFRenderJobKey)
            case none
        }

        let action: Action = state.withLock { pool in
            token.isAttached = true
            if token.isCancelled || pool.isShutdown {
                token.isResumed = true
                return .immediateNil
            }

            token.continuation = continuation
            let tokenID = ObjectIdentifier(token)
            pool.nextSequence &+= 1
            let sequence = pool.nextSequence

            if var running = pool.runningJobs[key], !running.isCancelled {
                running.waiters[tokenID] = token
                if priority > running.priority {
                    running.priority = priority
                }
                pool.runningJobs[key] = running
                return .none
            }

            if var pending = pool.pendingJobs[key] {
                pending.waiters[tokenID] = token
                if priority >= pending.priority {
                    pending.priority = priority
                    pending.sequence = sequence
                }
                pool.pendingJobs[key] = pending
            } else {
                pool.pendingJobs[key] = ActiveJob(
                    key: key,
                    priority: priority,
                    sequence: sequence,
                    waiters: [tokenID: token]
                )
            }

            if let assignment = assignNextJobLocked(&pool) {
                return .dispatch(worker: assignment.worker, key: assignment.key)
            }
            return .none
        }

        switch action {
        case .immediateNil:
            continuation.resume(returning: nil)
        case .dispatch(let worker, let dispatchedKey):
            run(key: dispatchedKey, on: worker)
        case .none:
            break
        }
    }

    private func cancel(token: WaiterToken, key: ReaderPDFRenderJobKey) {
        let (continuationToCancel, abortTokenToCancel): (CheckedContinuation<UIImage?, Never>?, DjVuAbortToken?) =
            state.withLock { pool in
                token.isCancelled = true
                guard token.isAttached, !token.isResumed else {
                    return (nil, nil)
                }

                let tokenID = ObjectIdentifier(token)
                var abortToTrigger: DjVuAbortToken?

                if var pending = pool.pendingJobs[key] {
                    pending.waiters.removeValue(forKey: tokenID)
                    if pending.waiters.isEmpty {
                        pool.pendingJobs.removeValue(forKey: key)
                    } else {
                        pool.pendingJobs[key] = pending
                    }
                } else if var running = pool.runningJobs[key] {
                    running.waiters.removeValue(forKey: tokenID)
                    if running.waiters.isEmpty {
                        running.isCancelled = true
                        abortToTrigger = running.abortToken
                    }
                    pool.runningJobs[key] = running
                }

                token.isResumed = true
                let cont = token.continuation
                token.continuation = nil
                return (cont, abortToTrigger)
            }

        abortTokenToCancel?.cancel()
        continuationToCancel?.resume(returning: nil)
    }

    private func run(key: ReaderPDFRenderJobKey, on worker: any FixedPageRenderWorker) {
        worker.queue.async { [weak self, worker] in
            guard let self else { return }

            let abortToken: DjVuAbortToken? = self.supportsCooperativeAbort ? DjVuAbortToken() : nil
            let shouldSkip = self.state.withLock { pool -> Bool in
                guard !pool.isShutdown,
                      var running = pool.runningJobs[key],
                      !running.isCancelled else {
                    return true
                }
                running.abortToken = abortToken
                pool.runningJobs[key] = running
                return false
            }

            let renderedImage = shouldSkip ? nil : worker.render(key: key, abortToken: abortToken)
            self.finish(key: key, image: renderedImage, on: worker)
        }
    }

    private func finish(key: ReaderPDFRenderJobKey, image: UIImage?, on worker: any FixedPageRenderWorker) {
        let (waiters, nextAssignment): ([CheckedContinuation<UIImage?, Never>], (any FixedPageRenderWorker, ReaderPDFRenderJobKey)?) =
            state.withLock { pool in
                var continuations: [CheckedContinuation<UIImage?, Never>] = []
                if let finishedJob = pool.runningJobs.removeValue(forKey: key) {
                    for token in finishedJob.waiters.values where !token.isResumed {
                        token.isResumed = true
                        if let cont = token.continuation {
                            token.continuation = nil
                            continuations.append(cont)
                        }
                    }
                }

                if worker.isInteractive {
                    pool.idleInteractiveWorkers.append(worker)
                } else {
                    pool.idleBackgroundWorkers.append(worker)
                }

                let next = pool.isShutdown ? nil : assignNextJobLocked(&pool)
                return (continuations, next)
            }

        for continuation in waiters {
            continuation.resume(returning: image)
        }

        if let (nextWorker, nextKey) = nextAssignment {
            run(key: nextKey, on: nextWorker)
        }
    }

    private func assignNextJobLocked(
        _ pool: inout PoolState
    ) -> (worker: any FixedPageRenderWorker, key: ReaderPDFRenderJobKey)? {
        guard !pool.pendingJobs.isEmpty else { return nil }

        // Prefer interactive workers for high-priority visible/adjacent jobs.
        if !pool.idleInteractiveWorkers.isEmpty,
           let bestInteractive = bestPendingJob(in: pool.pendingJobs, interactiveOnly: true) {
            let worker = pool.idleInteractiveWorkers.removeLast()
            pool.pendingJobs.removeValue(forKey: bestInteractive.key)
            pool.runningJobs[bestInteractive.key] = bestInteractive
            return (worker, bestInteractive.key)
        }

        // Background worker picks the highest-priority remaining job (including background prewarm).
        if !pool.idleBackgroundWorkers.isEmpty,
           let bestAny = bestPendingJob(in: pool.pendingJobs, interactiveOnly: false) {
            let worker = pool.idleBackgroundWorkers.removeLast()
            pool.pendingJobs.removeValue(forKey: bestAny.key)
            pool.runningJobs[bestAny.key] = bestAny
            return (worker, bestAny.key)
        }

        return nil
    }

    private func bestPendingJob(
        in pendingJobs: [ReaderPDFRenderJobKey: ActiveJob],
        interactiveOnly: Bool
    ) -> ActiveJob? {
        var best: ActiveJob?
        for job in pendingJobs.values {
            if interactiveOnly && !job.priority.usesInteractiveWorker {
                continue
            }
            guard let currentBest = best else {
                best = job
                continue
            }
            if job.priority > currentBest.priority {
                best = job
            } else if job.priority == currentBest.priority && job.sequence > currentBest.sequence {
                // LIFO within the same priority so the latest user scroll/scrub target always wins.
                best = job
            }
        }
        return best
    }
}
