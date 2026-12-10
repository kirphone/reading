import CoreGraphics
import SwiftUI
import UIKit

struct ReaderPDFPageView: View {
    private struct RenderKey: Equatable {
        let pageIndex: Int
        let slotWidth: Int
        let slotHeight: Int
        let displayScale: CGFloat
        let preferPreviewOnly: Bool
        let isBackgroundVisible: Bool
    }

    let pageIndex: Int
    let defaultAspectRatio: CGFloat
    let slotSize: CGSize
    let displayScale: CGFloat
    let pageCache: ReaderPDFPageCache
    let spineEdge: HorizontalEdge?
    let preferPreviewOnly: Bool
    let isBackgroundVisible: Bool
    var showsOpaquePlaceholder: Bool = true

    @State private var loadedPageIndex: Int?
    @State private var loadedImage: UIImage?
    @State private var loadedIsFullResolution = false
    @State private var loadedIsTransparentPaper = false

    private var displayedImage: UIImage? {
        if let cached = pageCache.cachedBestImage(
            forPageAt: pageIndex,
            fitting: slotSize,
            scale: displayScale,
            transparentPaper: isBackgroundVisible
        ) {
            if loadedPageIndex == pageIndex,
               loadedIsTransparentPaper == isBackgroundVisible,
               loadedIsFullResolution,
               !cached.isFullResolution,
               let loadedImage {
                return loadedImage
            }
            return cached.image
        }

        if loadedPageIndex == pageIndex,
           loadedIsTransparentPaper == isBackgroundVisible {
            return loadedImage
        }
        return nil
    }

    private var placeholderSize: CGSize {
        guard slotSize.width > 0, slotSize.height > 0, defaultAspectRatio > 0 else {
            return .zero
        }
        let widthLimitedHeight = slotSize.width / defaultAspectRatio
        if widthLimitedHeight <= slotSize.height {
            return CGSize(width: slotSize.width, height: widthLimitedHeight)
        }
        return CGSize(width: slotSize.height * defaultAspectRatio, height: slotSize.height)
    }

    var body: some View {
        Group {
            if let image = displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay(alignment: spineEdge == .trailing ? .trailing : .leading) {
                        if let spineEdge {
                            ReaderSpineShadow(spineEdge: spineEdge)
                        }
                    }
            } else if placeholderSize.width > 0, placeholderSize.height > 0 {
                if showsOpaquePlaceholder {
                    Rectangle()
                        .fill(isBackgroundVisible ? Color.clear : Color.white)
                        .frame(width: placeholderSize.width, height: placeholderSize.height)
                        .overlay {
                            ProgressView()
                                .tint(Color(white: 0.45))
                        }
                        .overlay(alignment: spineEdge == .trailing ? .trailing : .leading) {
                            if let spineEdge {
                                ReaderSpineShadow(spineEdge: spineEdge)
                            }
                        }
                } else {
                    ProgressView()
                        .tint(Color(white: 0.55))
                        .frame(width: placeholderSize.width, height: placeholderSize.height)
                }
            }
        }
        .task(
            id: RenderKey(
                pageIndex: pageIndex,
                slotWidth: Int(slotSize.width),
                slotHeight: Int(slotSize.height),
                displayScale: displayScale,
                preferPreviewOnly: preferPreviewOnly,
                isBackgroundVisible: isBackgroundVisible
            )
        ) {
            await loadPageImage()
        }
    }

    private func loadPageImage() async {
        guard slotSize.width >= 20, slotSize.height >= 20 else { return }

        if let cached = pageCache.cachedBestImage(
            forPageAt: pageIndex,
            fitting: slotSize,
            scale: displayScale,
            transparentPaper: isBackgroundVisible
        ) {
            loadedPageIndex = pageIndex
            loadedImage = cached.image
            loadedIsFullResolution = cached.isFullResolution
            loadedIsTransparentPaper = isBackgroundVisible

            if cached.isFullResolution || preferPreviewOnly {
                return
            }
        }

        if preferPreviewOnly {
            if let preview = await pageCache.loadPreview(
                at: pageIndex,
                isVisible: true,
                transparentPaper: isBackgroundVisible
            ), !Task.isCancelled {
                loadedPageIndex = pageIndex
                loadedImage = preview
                loadedIsFullResolution = false
                loadedIsTransparentPaper = isBackgroundVisible
            }
            return
        }

        if !pageCache.hasFullResolutionCachedInRAM(
            forPageAt: pageIndex,
            fitting: slotSize,
            scale: displayScale,
            transparentPaper: isBackgroundVisible
        ), loadedPageIndex != pageIndex || loadedIsTransparentPaper != isBackgroundVisible {
            if let preview = await pageCache.loadPreview(
                at: pageIndex,
                isVisible: true,
                transparentPaper: isBackgroundVisible
            ), !Task.isCancelled {
                loadedPageIndex = pageIndex
                loadedImage = preview
                loadedIsFullResolution = false
                loadedIsTransparentPaper = isBackgroundVisible
            }
        }

        guard !Task.isCancelled else { return }

        if let fullImage = await pageCache.loadFullPage(
            at: pageIndex,
            fitting: slotSize,
            scale: displayScale,
            isVisible: true,
            transparentPaper: isBackgroundVisible
        ), !Task.isCancelled {
            loadedPageIndex = pageIndex
            loadedImage = fullImage
            loadedIsFullResolution = true
            loadedIsTransparentPaper = isBackgroundVisible
        }
    }
}
