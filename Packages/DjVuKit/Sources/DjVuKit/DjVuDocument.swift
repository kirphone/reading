import CDjVuDec
import CoreGraphics
import Darwin
import Foundation
import UIKit

// MARK: - Public Models

public struct DjVuOutlineItem: Hashable, Sendable {
    public let id: String
    public let title: String
    public let level: Int
    public let pageIndex: Int

    public init(id: String, title: String, level: Int, pageIndex: Int) {
        self.id = id
        self.title = title
        self.level = max(0, level)
        self.pageIndex = pageIndex
    }
}

public struct DjVuPageInfo: Equatable, Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let dpi: Int
    public let rotation: Int

    public var aspectRatio: CGFloat {
        guard pixelWidth > 0, pixelHeight > 0 else { return 0.707 }
        return CGFloat(pixelWidth) / CGFloat(pixelHeight)
    }
}

/// Cooperative per-render cancellation token backed by `djvu_abort`.
/// Safe to cancel from any thread while a render using this token is in flight.
public final class DjVuAbortToken: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<djvu_abort>

    public init() {
        storage = UnsafeMutablePointer<djvu_abort>.allocate(capacity: 1)
        storage.initialize(to: djvu_abort(requested: 0))
        djvu_abort_init(storage)
    }

    deinit {
        storage.deinitialize(count: 1)
        storage.deallocate()
    }

    public func cancel() {
        djvu_abort_request(storage)
    }

    fileprivate var rawPointer: UnsafePointer<djvu_abort> {
        UnsafePointer(storage)
    }
}

// MARK: - Recursive Mutex Box for djvudec Lock Hooks

private final class DjVuRecursiveMutexBox {
    private var mutex = pthread_mutex_t()

    init() {
        var attr = pthread_mutexattr_t()
        pthread_mutexattr_init(&attr)
        pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE)
        pthread_mutex_init(&mutex, &attr)
        pthread_mutexattr_destroy(&attr)
    }

    deinit {
        pthread_mutex_destroy(&mutex)
    }

    func lock() {
        pthread_mutex_lock(&mutex)
    }

    func unlock() {
        pthread_mutex_unlock(&mutex)
    }
}

private func djvuLockCallback(_ user: UnsafeMutableRawPointer?, _ ctx: UnsafeMutableRawPointer?) {
    guard let user else { return }
    Unmanaged<DjVuRecursiveMutexBox>.fromOpaque(user).takeUnretainedValue().lock()
}

private func djvuUnlockCallback(_ user: UnsafeMutableRawPointer?, _ ctx: UnsafeMutableRawPointer?) {
    guard let user else { return }
    Unmanaged<DjVuRecursiveMutexBox>.fromOpaque(user).takeUnretainedValue().unlock()
}

// MARK: - Thread-Safe DjVu Document Wrapper

/// Thread-safe DjVu document backed by `kjk/djvudec`.
///
/// After initialization, multiple worker threads may concurrently query page info,
/// extract the outline, and render different pages on the same `DjVuDocument` instance.
public final class DjVuDocument: @unchecked Sendable {
    private static let globalInitOnce: Void = {
        djvu_init()
    }()

    private let mappedData: NSData
    private let lockBox: DjVuRecursiveMutexBox
    private let ctx: OpaquePointer
    private let doc: OpaquePointer

    public let pageCount: Int

    public init?(fileURL: URL) {
        _ = Self.globalInitOnce

        guard let nsData = try? NSData(contentsOf: fileURL, options: .mappedIfSafe),
              nsData.length >= 16 else {
            return nil
        }

        let lockBox = DjVuRecursiveMutexBox()
        let userPtr = Unmanaged.passUnretained(lockBox).toOpaque()
        guard let ctx = djvu_ctx_new(nil, nil, djvuLockCallback, djvuUnlockCallback, nil, userPtr) else {
            return nil
        }

        let basePtr = nsData.bytes.assumingMemoryBound(to: UInt8.self)
        guard let doc = djvu_doc_open(ctx, basePtr, nsData.length) else {
            djvu_ctx_free(ctx)
            return nil
        }

        let count = Int(djvu_doc_page_count(doc))
        guard count > 0 else {
            djvu_doc_close(doc)
            djvu_ctx_free(ctx)
            return nil
        }

        self.mappedData = nsData
        self.lockBox = lockBox
        self.ctx = ctx
        self.doc = doc
        self.pageCount = count
    }

    deinit {
        djvu_doc_close(doc)
        djvu_ctx_free(ctx)
    }

    public func pageInfo(at pageIndex: Int) -> DjVuPageInfo? {
        guard pageIndex >= 0, pageIndex < pageCount else { return nil }

        var rawInfo = djvu_page_info()
        guard djvu_doc_page_info(doc, Int32(pageIndex), &rawInfo) == 0 else {
            return nil
        }

        var renderInfo = djvu_render_info()
        let pixelWidth: Int
        let pixelHeight: Int
        if djvu_page_render_info(doc, Int32(pageIndex), 1, &renderInfo) == 0,
           renderInfo.width > 0,
           renderInfo.height > 0 {
            pixelWidth = Int(renderInfo.width)
            pixelHeight = Int(renderInfo.height)
        } else {
            let normalizedRotation = ((Int(rawInfo.rotation) % 360) + 360) % 360
            if normalizedRotation == 90 || normalizedRotation == 270 {
                pixelWidth = Int(rawInfo.height)
                pixelHeight = Int(rawInfo.width)
            } else {
                pixelWidth = Int(rawInfo.width)
                pixelHeight = Int(rawInfo.height)
            }
        }

        return DjVuPageInfo(
            pixelWidth: max(1, pixelWidth),
            pixelHeight: max(1, pixelHeight),
            dpi: Int(rawInfo.dpi),
            rotation: Int(rawInfo.rotation)
        )
    }

    public func defaultAspectRatio() -> CGFloat {
        pageInfo(at: 0)?.aspectRatio ?? 0.707
    }

    public func extractOutline() -> [DjVuOutlineItem] {
        guard let root = djvu_doc_outline(doc) else {
            return []
        }
        defer {
            djvu_outline_destroy(ctx, root)
        }

        var items: [DjVuOutlineItem] = []
        let maxDepth = 12
        let maxItems = 5000

        func walk(_ nodePtr: UnsafePointer<djvu_outline_item>, level: Int, isSyntheticRoot: Bool) {
            guard items.count < maxItems, level <= maxDepth else { return }
            let node = nodePtr.pointee

            var nextLevel = level
            if !isSyntheticRoot {
                let rawTitle = node.title.map { String(cString: $0) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let resolvedPageIndex = resolvePageIndex(for: node)
                if !rawTitle.isEmpty, let resolvedPageIndex {
                    items.append(
                        DjVuOutlineItem(
                            id: "djvu-toc-\(items.count)",
                            title: rawTitle,
                            level: level,
                            pageIndex: resolvedPageIndex
                        )
                    )
                    nextLevel = level + 1
                }
            }

            guard let children = node.children, node.nchildren > 0 else { return }
            let childCount = Int(node.nchildren)
            for idx in 0..<childCount {
                guard items.count < maxItems else { return }
                walk(children.advanced(by: idx), level: nextLevel, isSyntheticRoot: false)
            }
        }

        walk(root, level: 0, isSyntheticRoot: true)
        return items
    }

    private func resolvePageIndex(for node: djvu_outline_item) -> Int? {
        let direct = Int(node.page_no)
        if direct >= 0 && direct < pageCount {
            return direct
        }
        if let urlPtr = node.url {
            let resolved = Int(djvu_doc_page_by_name(doc, urlPtr))
            if resolved >= 0 && resolved < pageCount {
                return resolved
            }
        }
        return nil
    }

    public func renderPage(
        at pageIndex: Int,
        targetSlotSize: CGSize,
        renderScale: CGFloat,
        highQuality: Bool,
        abortToken: DjVuAbortToken? = nil
    ) -> UIImage? {
        guard pageIndex >= 0,
              pageIndex < pageCount,
              targetSlotSize.width >= 1,
              targetSlotSize.height >= 1,
              renderScale > 0 else {
            return nil
        }

        guard let info = pageInfo(at: pageIndex) else { return nil }
        let fullSize = CGSize(width: CGFloat(info.pixelWidth), height: CGFloat(info.pixelHeight))
        guard fullSize.width > 0, fullSize.height > 0 else { return nil }

        let fitScale = min(targetSlotSize.width / fullSize.width, targetSlotSize.height / fullSize.height)
        let drawSize = CGSize(
            width: max(1, (fullSize.width * fitScale).rounded(.down)),
            height: max(1, (fullSize.height * fitScale).rounded(.down))
        )

        let nativeScaleX = fullSize.width / max(1, drawSize.width)
        let nativeScaleY = fullSize.height / max(1, drawSize.height)
        let maxUsefulScale = max(nativeScaleX, nativeScaleY)
        // Avoid allocating upscaled bitmaps beyond the DjVu scan's native pixels when zoomed.
        let effectiveRenderScale = renderScale > 2.0
            ? max(2.0, min(renderScale, maxUsefulScale))
            : renderScale

        let targetPixelsW = max(1, drawSize.width * effectiveRenderScale)
        let targetPixelsH = max(1, drawSize.height * effectiveRenderScale)
        let rawSubsample = Int(floor(min(fullSize.width / targetPixelsW, fullSize.height / targetPixelsH)))
        let subsample = Int32(max(1, min(12, rawSubsample)))

        guard let imgPtr = djvu_page_render_abortable(
            doc,
            Int32(pageIndex),
            subsample,
            abortToken?.rawPointer
        ) else {
            return nil
        }

        let renderedImage = Self.makeUIImage(
            from: imgPtr.pointee,
            drawSize: drawSize,
            renderScale: effectiveRenderScale,
            highQuality: highQuality
        )
        djvu_image_destroy(ctx, imgPtr)
        return renderedImage
    }

    private static func makeUIImage(
        from image: djvu_image,
        drawSize: CGSize,
        renderScale: CGFloat,
        highQuality: Bool
    ) -> UIImage? {
        let width = Int(image.width)
        let height = Int(image.height)
        let stride = Int(image.stride)
        guard width > 0, height > 0, stride > 0, let dataPtr = image.data else {
            return nil
        }

        let bitsPerPixel: Int
        let colorSpace: CGColorSpace
        switch image.format {
        case DJVU_FORMAT_GRAY8:
            bitsPerPixel = 8
            colorSpace = CGColorSpaceCreateDeviceGray()
        case DJVU_FORMAT_RGB24:
            bitsPerPixel = 24
            colorSpace = CGColorSpaceCreateDeviceRGB()
        default:
            return nil
        }

        let totalBytes = stride * height
        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: dataPtr,
            size: totalBytes,
            releaseData: { _, _, _ in }
        ) else {
            return nil
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: bitsPerPixel,
            bytesPerRow: stride,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }

        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = renderScale
        rendererFormat.opaque = true

        let renderer = UIGraphicsImageRenderer(size: drawSize, format: rendererFormat)
        return renderer.image { rendererContext in
            let cgContext = rendererContext.cgContext
            UIColor.white.setFill()
            rendererContext.fill(CGRect(origin: .zero, size: drawSize))
            cgContext.interpolationQuality = highQuality ? .high : .medium

            // UIImage(cgImage:) draws right-side up inside UIGraphicsImageRenderer coordinates.
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: drawSize))
        }
    }
}
