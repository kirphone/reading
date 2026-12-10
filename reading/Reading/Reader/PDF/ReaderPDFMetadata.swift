import CoreGraphics
import Foundation
import UIKit

nonisolated struct ReaderPDFMetadata: Equatable, Sendable {
    let pageCount: Int
    let defaultAspectRatio: CGFloat
    let tableOfContents: [ReaderOutlineItem]

    var hasTableOfContents: Bool {
        !tableOfContents.isEmpty
    }

    init(
        pageCount: Int,
        defaultAspectRatio: CGFloat,
        tableOfContents: [ReaderOutlineItem] = []
    ) {
        self.pageCount = pageCount
        self.defaultAspectRatio = defaultAspectRatio
        self.tableOfContents = tableOfContents
    }
}

nonisolated enum ReaderPDFRenderPriority: Int, Comparable, Sendable {
    case backgroundPrewarm = 100
    case adjacentPreview = 200
    case adjacentFull = 300
    case visibleFull = 400
    case visiblePreview = 500

    static func < (lhs: ReaderPDFRenderPriority, rhs: ReaderPDFRenderPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var usesInteractiveWorker: Bool {
        self >= .adjacentFull
    }
}

nonisolated enum ReaderPDFRenderKind: Hashable, Sendable {
    case preview
    case full(slotWidth: Int, slotHeight: Int, scaleKey: Int)
    case zoomed(slotWidth: Int, slotHeight: Int, scaleKey: Int)

    var maxPreviewDimension: CGFloat { 420 }

    var renderScale: CGFloat {
        switch self {
        case .preview:
            return 1
        case .full(_, _, let scaleKey), .zoomed(_, _, let scaleKey):
            return CGFloat(scaleKey) / 10.0
        }
    }

    var targetSlotSize: CGSize {
        switch self {
        case .preview:
            return CGSize(width: maxPreviewDimension, height: maxPreviewDimension)
        case .full(let width, let height, _), .zoomed(let width, let height, _):
            return CGSize(width: width, height: height)
        }
    }

    var cacheKeySuffix: String {
        switch self {
        case .preview:
            return "p"
        case .full(let width, let height, let scaleKey):
            return "f_\(width)x\(height)_\(scaleKey)"
        case .zoomed(let width, let height, let scaleKey):
            return "z_\(width)x\(height)_\(scaleKey)"
        }
    }
}

nonisolated struct ReaderPDFRenderJobKey: Hashable, Sendable {
    let pageIndex: Int
    let kind: ReaderPDFRenderKind
}

// MARK: - Paper-to-Alpha Conversion

nonisolated enum ReaderPDFTransparentPageConverter {
    /// Converts a white-paper rendered PDF page into an image with a transparent background
    /// so that any custom background photo shines directly through the page paper while
    /// keeping black text and illustrations crisp and opaque.
    static func makeTransparentPaperImage(from sourceImage: UIImage) -> UIImage {
        guard let cgImage = sourceImage.cgImage else { return sourceImage }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return sourceImage }

        let bytesPerRow = width * 4
        let totalBytes = height * bytesPerRow
        var pixels = [UInt8](repeating: 0, count: totalBytes)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let rendered: CGImage? = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }

            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            let pixelCount = width * height

            // Pure white paper (255, 255, 255) -> alpha 0.
            // Near-white JPEG artifacts (>= 250) smoothly fade to 0.
            // Dark text / colored illustrations retain their color with premultiplied alpha = 255 - min(r, g, b).
            for i in 0..<pixelCount {
                let offset = i &* 4
                let r = Int(ptr[offset])
                let g = Int(ptr[offset &+ 1])
                let b = Int(ptr[offset &+ 2])
                let minChannel = min(r, min(g, b))

                if minChannel >= 252 {
                    ptr[offset] = 0
                    ptr[offset &+ 1] = 0
                    ptr[offset &+ 2] = 0
                    ptr[offset &+ 3] = 0
                } else {
                    // Stretch [0...252] slightly so anti-aliased paper edges cleanly reach 0 at 252
                    let rawAlpha = 255 - ((minChannel &* 255) / 252)
                    let a = min(255, max(0, rawAlpha))
                    // Premultiplied RGB: out = c - minChannel
                    let outR = max(0, min(a, r - minChannel))
                    let outG = max(0, min(a, g - minChannel))
                    let outB = max(0, min(a, b - minChannel))
                    ptr[offset] = UInt8(outR)
                    ptr[offset &+ 1] = UInt8(outG)
                    ptr[offset &+ 2] = UInt8(outB)
                    ptr[offset &+ 3] = UInt8(a)
                }
            }

            return context.makeImage()
        }

        guard let outputCGImage = rendered else { return sourceImage }
        return UIImage(
            cgImage: outputCGImage,
            scale: sourceImage.scale,
            orientation: sourceImage.imageOrientation
        )
    }
}
