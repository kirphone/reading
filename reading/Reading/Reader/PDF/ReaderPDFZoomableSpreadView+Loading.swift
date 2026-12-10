import CoreGraphics
import SwiftUI
import UIKit

// MARK: - Single Page Slot View (UIImageView + Placeholder + Spine Shadow)

@MainActor
final class ZoomablePDFPageSlotView: UIView {
    private let placeholderView = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let imageView = ReaderLiveTextImageView()
    private let textSelectionOverlay = ReaderPDFTextSelectionOverlayView()
    private lazy var liveTextController = ReaderPDFLiveTextController(imageView: imageView)
    private let spineShadowContainer = UIView()
    private let spineGradientLayer = CAGradientLayer()
    private let spineHairlineView = UIView()

    private var didInitializeLiveTextController = false
    private var lastReportedHasSelection = false

    var pageIndex: Int?
    var baseImage: UIImage?
    var baseIsFullResolution = false
    var zoomedImage: UIImage?
    var appliedZoomTier: CGFloat = 1.0
    var loadedTransparentPaper = false

    var onTextSelectionChanged: ((Bool) -> Void)?

    var hasActiveTextSelection: Bool {
        textSelectionOverlay.hasActiveSelection
            || (didInitializeLiveTextController && liveTextController.hasActiveSelection)
    }

    var spineEdge: HorizontalEdge? {
        didSet {
            guard spineEdge != oldValue else { return }
            updateSpineStyle()
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        placeholderView.isUserInteractionEnabled = false
        addSubview(placeholderView)

        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        addSubview(spinner)

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = false
        addSubview(imageView)

        textSelectionOverlay.onSelectionStateChanged = { [weak self] _ in
            self?.reportTextSelectionStateIfNeeded()
        }
        addSubview(textSelectionOverlay)

        spineShadowContainer.isUserInteractionEnabled = false
        spineShadowContainer.backgroundColor = .clear
        spineGradientLayer.colors = [
            UIColor.black.withAlphaComponent(0.09).cgColor,
            UIColor.black.withAlphaComponent(0.03).cgColor,
            UIColor.clear.cgColor
        ]
        spineGradientLayer.locations = [0.0, 0.45, 1.0]
        spineShadowContainer.layer.addSublayer(spineGradientLayer)

        spineHairlineView.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        spineHairlineView.isUserInteractionEnabled = false
        spineShadowContainer.addSubview(spineHairlineView)
        addSubview(spineShadowContainer)

        updateSpineStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholderView.frame = bounds
        imageView.frame = bounds
        textSelectionOverlay.frame = bounds
        if didInitializeLiveTextController {
            liveTextController.notifyLayoutChanged()
        }
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)

        guard let spineEdge else {
            spineShadowContainer.isHidden = true
            return
        }
        spineShadowContainer.isHidden = false

        let shadowWidth: CGFloat = 18.5
        let hairlineWidth: CGFloat = 0.5
        let gradientWidth: CGFloat = 18.0
        let containerX: CGFloat = spineEdge == .trailing ? max(0, bounds.width - shadowWidth) : 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spineShadowContainer.frame = CGRect(
            x: containerX,
            y: 0,
            width: shadowWidth,
            height: bounds.height
        )
        switch spineEdge {
        case .trailing:
            spineGradientLayer.frame = CGRect(x: 0, y: 0, width: gradientWidth, height: bounds.height)
            spineHairlineView.frame = CGRect(x: gradientWidth, y: 0, width: hairlineWidth, height: bounds.height)
        case .leading:
            spineHairlineView.frame = CGRect(x: 0, y: 0, width: hairlineWidth, height: bounds.height)
            spineGradientLayer.frame = CGRect(x: hairlineWidth, y: 0, width: gradientWidth, height: bounds.height)
        }
        CATransaction.commit()
    }

    func aspectRatio(default defaultAspectRatio: CGFloat) -> CGFloat {
        if let image = imageView.image, image.size.width > 0, image.size.height > 0 {
            return image.size.width / image.size.height
        }
        return defaultAspectRatio > 0 ? defaultAspectRatio : 0.707
    }

    func updatePlaceholderStyle(isBackgroundVisible: Bool, showsOpaquePlaceholder: Bool) {
        if showsOpaquePlaceholder {
            placeholderView.backgroundColor = isBackgroundVisible ? .clear : .white
            spinner.color = UIColor(white: 0.45, alpha: 1)
        } else {
            placeholderView.backgroundColor = .clear
            spinner.color = UIColor(white: 0.55, alpha: 1)
        }
    }

    func clearPage() {
        deactivateTextSelection()
        pageIndex = nil
        baseImage = nil
        baseIsFullResolution = false
        zoomedImage = nil
        appliedZoomTier = 1.0
        imageView.image = nil
        placeholderView.isHidden = true
        spinner.stopAnimating()
    }

    func setZoomDoubleTapRecognizer(_ recognizer: UITapGestureRecognizer?) {
        textSelectionOverlay.setZoomDoubleTapRecognizer(recognizer)
    }

    func activateEmbeddedTextSelection(layout: ReaderPDFPageTextLayout) {
        if didInitializeLiveTextController {
            liveTextController.deactivate()
        }
        textSelectionOverlay.configure(layout: layout)
        textSelectionOverlay.isSelectionEnabled = true
    }

    func activateLiveTextSelection(
        forPageAt index: Int,
        opaqueImage: UIImage,
        cache: ReaderPDFLiveTextCache
    ) {
        textSelectionOverlay.isSelectionEnabled = false
        textSelectionOverlay.configure(layout: nil)
        let controller = ensureLiveTextController()
        controller.activate(forPageAt: index, opaqueImage: opaqueImage, cache: cache)
    }

    func deactivateTextSelection() {
        textSelectionOverlay.isSelectionEnabled = false
        textSelectionOverlay.configure(layout: nil)
        if didInitializeLiveTextController {
            liveTextController.deactivate()
        }
        reportTextSelectionStateIfNeeded()
    }

    func clearActiveTextSelection() {
        textSelectionOverlay.clearSelection()
        if didInitializeLiveTextController {
            liveTextController.clearSelection()
        }
        reportTextSelectionStateIfNeeded()
    }

    private func ensureLiveTextController() -> ReaderPDFLiveTextController {
        if !didInitializeLiveTextController {
            didInitializeLiveTextController = true
            liveTextController.onSelectionStateChanged = { [weak self] _ in
                self?.reportTextSelectionStateIfNeeded()
            }
        }
        return liveTextController
    }

    private func reportTextSelectionStateIfNeeded() {
        let active = hasActiveTextSelection
        guard active != lastReportedHasSelection else { return }
        lastReportedHasSelection = active
        onTextSelectionChanged?(active)
    }

    func setLoadingState(forPageIndex index: Int, transparentPaper: Bool) {
        pageIndex = index
        baseImage = nil
        baseIsFullResolution = false
        zoomedImage = nil
        appliedZoomTier = 1.0
        loadedTransparentPaper = transparentPaper
        imageView.image = nil
        placeholderView.isHidden = false
        spinner.startAnimating()
    }

    func displayBaseImage(
        _ image: UIImage,
        forPageIndex index: Int,
        isFullResolution: Bool,
        transparentPaper: Bool
    ) {
        pageIndex = index
        baseImage = image
        baseIsFullResolution = isFullResolution
        loadedTransparentPaper = transparentPaper

        if zoomedImage == nil {
            imageView.image = image
            if didInitializeLiveTextController {
                liveTextController.notifyLayoutChanged()
            }
        }
        placeholderView.isHidden = true
        spinner.stopAnimating()
    }

    func displayZoomedImage(_ image: UIImage, zoomTier: CGFloat) {
        zoomedImage = image
        appliedZoomTier = zoomTier
        imageView.image = image
        if didInitializeLiveTextController {
            liveTextController.notifyLayoutChanged()
        }
        placeholderView.isHidden = true
        spinner.stopAnimating()
    }

    func revertToBaseImage() {
        guard zoomedImage != nil || appliedZoomTier > 1.01 else { return }
        zoomedImage = nil
        appliedZoomTier = 1.0
        if let baseImage {
            imageView.image = baseImage
            if didInitializeLiveTextController {
                liveTextController.notifyLayoutChanged()
            }
        }
    }

    private func updateSpineStyle() {
        guard let spineEdge else {
            spineShadowContainer.isHidden = true
            return
        }
        spineShadowContainer.isHidden = false
        switch spineEdge {
        case .trailing:
            spineGradientLayer.startPoint = CGPoint(x: 1, y: 0.5)
            spineGradientLayer.endPoint = CGPoint(x: 0, y: 0.5)
        case .leading:
            spineGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
            spineGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        }
    }
}

// MARK: - Progressive & Zoomed-HD Page Loading

extension ZoomablePDFSpreadScrollView {
    func cancelAllTasks() {
        cancelPendingSingleTapTask()
        cancelDoubleTapFinalizeTask()
        leftLoadTask?.cancel()
        leftLoadTask = nil
        rightLoadTask?.cancel()
        rightLoadTask = nil
        cancelZoomTasks()
        cancelTextTasks()
    }

    func cancelZoomTasks() {
        leftZoomTask?.cancel()
        leftZoomTask = nil
        rightZoomTask?.cancel()
        rightZoomTask = nil
    }

    func cancelTextTasks() {
        leftTextTask?.cancel()
        leftTextTask = nil
        rightTextTask?.cancel()
        rightTextTask = nil
    }

    func refreshTextSelectionIfNeeded() {
        guard let configuration,
              let pageCache,
              configuration.isTextSelectionEnabled,
              configuration.isActiveSpread else {
            deactivateTextSelection()
            return
        }

        let slotSize = currentSlotSize()
        configureTextSelection(
            for: leftSlotView,
            pageIndex: configuration.leftPageIndex,
            slotSize: slotSize,
            scale: configuration.displayScale,
            pageCache: pageCache,
            taskSlot: \.leftTextTask
        )
        configureTextSelection(
            for: rightSlotView,
            pageIndex: configuration.rightPageIndex,
            slotSize: slotSize,
            scale: configuration.displayScale,
            pageCache: pageCache,
            taskSlot: \.rightTextTask
        )
    }

    private func configureTextSelection(
        for slotView: ZoomablePDFPageSlotView,
        pageIndex: Int?,
        slotSize: CGSize,
        scale: CGFloat,
        pageCache: ReaderPDFPageCache,
        taskSlot: ReferenceWritableKeyPath<ZoomablePDFSpreadScrollView, Task<Void, Never>?>
    ) {
        self[keyPath: taskSlot]?.cancel()
        self[keyPath: taskSlot] = nil

        guard let pageIndex else {
            slotView.deactivateTextSelection()
            return
        }

        if let cachedAvailability = pageCache.textProvider.cachedAvailability(forPageAt: pageIndex) {
            applyTextAvailability(
                cachedAvailability,
                to: slotView,
                pageIndex: pageIndex,
                slotSize: slotSize,
                scale: scale,
                pageCache: pageCache,
                taskSlot: taskSlot
            )
            return
        }

        self[keyPath: taskSlot] = Task { [weak self] in
            let availability = await pageCache.textProvider.loadAvailability(forPageAt: pageIndex)
            guard !Task.isCancelled, let self else { return }
            guard let config = self.configuration,
                  config.isActiveSpread,
                  config.isTextSelectionEnabled else {
                return
            }
            let currentSlotSize = self.currentSlotSize()
            self.applyTextAvailability(
                availability,
                to: slotView,
                pageIndex: pageIndex,
                slotSize: currentSlotSize,
                scale: config.displayScale,
                pageCache: pageCache,
                taskSlot: taskSlot
            )
        }
    }

    private func applyTextAvailability(
        _ availability: ReaderPDFPageTextAvailability,
        to slotView: ZoomablePDFPageSlotView,
        pageIndex: Int,
        slotSize: CGSize,
        scale: CGFloat,
        pageCache: ReaderPDFPageCache,
        taskSlot: ReferenceWritableKeyPath<ZoomablePDFSpreadScrollView, Task<Void, Never>?>
    ) {
        switch availability {
        case .embeddedText(let layout):
            slotView.activateEmbeddedTextSelection(layout: layout)

        case .liveTextFallback:
            guard slotSize.width >= 20, slotSize.height >= 20 else {
                return
            }
            if let opaqueImage = pageCache.cachedOpaqueFullImage(
                forPageAt: pageIndex,
                fitting: slotSize,
                scale: scale
            ) {
                slotView.activateLiveTextSelection(
                    forPageAt: pageIndex,
                    opaqueImage: opaqueImage,
                    cache: pageCache.liveTextCache
                )
                return
            }

            self[keyPath: taskSlot] = Task { [weak self] in
                guard let opaqueImage = await pageCache.loadOpaqueFullImage(
                    forPageAt: pageIndex,
                    fitting: slotSize,
                    scale: scale
                ), !Task.isCancelled, let self else {
                    return
                }
                guard let config = self.configuration,
                      config.isActiveSpread,
                      config.isTextSelectionEnabled else {
                    return
                }
                slotView.activateLiveTextSelection(
                    forPageAt: pageIndex,
                    opaqueImage: opaqueImage,
                    cache: pageCache.liveTextCache
                )
            }
        }
    }

    func clearZoomedImages() {
        cancelZoomTasks()
        leftSlotView.revertToBaseImage()
        rightSlotView.revertToBaseImage()
    }

    func triggerPageLoadsIfNeeded(force: Bool = false) {
        guard let configuration, let pageCache else { return }
        let slotSize = currentSlotSize()
        guard slotSize.width >= 20, slotSize.height >= 20 else { return }

        if !force && hasLoadedSlotSize(slotSize) {
            return
        }
        updateLastLoadedSlotSize(slotSize)

        loadSlot(
            slotView: leftSlotView,
            pageIndex: configuration.leftPageIndex,
            slotSize: slotSize,
            scale: configuration.displayScale,
            transparentPaper: configuration.isBackgroundVisible,
            pageCache: pageCache,
            taskSlot: \.leftLoadTask
        )

        loadSlot(
            slotView: rightSlotView,
            pageIndex: configuration.rightPageIndex,
            slotSize: slotSize,
            scale: configuration.displayScale,
            transparentPaper: configuration.isBackgroundVisible,
            pageCache: pageCache,
            taskSlot: \.rightLoadTask
        )
    }

    func refreshZoomedImagesIfNeeded() {
        guard let configuration, let pageCache else { return }
        guard let targetTier = zoomRenderTier(for: zoomScale) else {
            clearZoomedImages()
            return
        }

        let slotSize = currentSlotSize()
        guard slotSize.width >= 20, slotSize.height >= 20 else { return }

        // Expand visible rect slightly so edges sharpen cleanly during small pans.
        let visibleRect = convert(bounds, to: spreadContainerView).insetBy(dx: -24, dy: -24)

        if let leftIndex = configuration.leftPageIndex,
           !leftSlotView.isHidden,
           visibleRect.intersects(leftSlotView.frame) {
            loadZoomedSlotIfNeeded(
                slotView: leftSlotView,
                pageIndex: leftIndex,
                slotSize: slotSize,
                scale: configuration.displayScale,
                zoomTier: targetTier,
                transparentPaper: configuration.isBackgroundVisible,
                pageCache: pageCache,
                taskSlot: \.leftZoomTask
            )
        } else {
            leftZoomTask?.cancel()
            leftZoomTask = nil
        }

        if let rightIndex = configuration.rightPageIndex,
           !rightSlotView.isHidden,
           visibleRect.intersects(rightSlotView.frame) {
            loadZoomedSlotIfNeeded(
                slotView: rightSlotView,
                pageIndex: rightIndex,
                slotSize: slotSize,
                scale: configuration.displayScale,
                zoomTier: targetTier,
                transparentPaper: configuration.isBackgroundVisible,
                pageCache: pageCache,
                taskSlot: \.rightZoomTask
            )
        } else {
            rightZoomTask?.cancel()
            rightZoomTask = nil
        }
    }

    private func zoomRenderTier(for scale: CGFloat) -> CGFloat? {
        if scale <= 1.25 { return nil }
        if scale <= 2.35 { return 2.0 }
        return 3.0
    }

    private func loadSlot(
        slotView: ZoomablePDFPageSlotView,
        pageIndex: Int?,
        slotSize: CGSize,
        scale: CGFloat,
        transparentPaper: Bool,
        pageCache: ReaderPDFPageCache,
        taskSlot: ReferenceWritableKeyPath<ZoomablePDFSpreadScrollView, Task<Void, Never>?>
    ) {
        self[keyPath: taskSlot]?.cancel()
        self[keyPath: taskSlot] = nil

        guard let pageIndex else {
            slotView.clearPage()
            return
        }

        if let cached = pageCache.cachedBestImage(
            forPageAt: pageIndex,
            fitting: slotSize,
            scale: scale,
            transparentPaper: transparentPaper
        ) {
            let keepExistingFull = slotView.pageIndex == pageIndex
                && slotView.loadedTransparentPaper == transparentPaper
                && slotView.baseIsFullResolution
                && !cached.isFullResolution
            if !keepExistingFull {
                slotView.displayBaseImage(
                    cached.image,
                    forPageIndex: pageIndex,
                    isFullResolution: cached.isFullResolution,
                    transparentPaper: transparentPaper
                )
                layoutSpreadContent(resetZoom: false)
            }
            if cached.isFullResolution {
                return
            }
        } else if slotView.pageIndex != pageIndex || slotView.loadedTransparentPaper != transparentPaper {
            slotView.setLoadingState(forPageIndex: pageIndex, transparentPaper: transparentPaper)
        }

        self[keyPath: taskSlot] = Task { [weak self] in
            guard let self else { return }

            if !pageCache.hasFullResolutionCachedInRAM(
                forPageAt: pageIndex,
                fitting: slotSize,
                scale: scale,
                transparentPaper: transparentPaper
            ), slotView.pageIndex != pageIndex || slotView.baseImage == nil || slotView.loadedTransparentPaper != transparentPaper {
                if let preview = await pageCache.loadPreview(
                    at: pageIndex,
                    isVisible: true,
                    transparentPaper: transparentPaper
                ), !Task.isCancelled {
                    guard self.configuration?.isBackgroundVisible == transparentPaper else { return }
                    slotView.displayBaseImage(
                        preview,
                        forPageIndex: pageIndex,
                        isFullResolution: false,
                        transparentPaper: transparentPaper
                    )
                    self.layoutSpreadContent(resetZoom: false)
                }
            }

            guard !Task.isCancelled else { return }

            if let fullImage = await pageCache.loadFullPage(
                at: pageIndex,
                fitting: slotSize,
                scale: scale,
                isVisible: true,
                transparentPaper: transparentPaper
            ), !Task.isCancelled {
                guard self.configuration?.isBackgroundVisible == transparentPaper else { return }
                slotView.displayBaseImage(
                    fullImage,
                    forPageIndex: pageIndex,
                    isFullResolution: true,
                    transparentPaper: transparentPaper
                )
                self.layoutSpreadContent(resetZoom: false)
            }
        }
    }

    private func loadZoomedSlotIfNeeded(
        slotView: ZoomablePDFPageSlotView,
        pageIndex: Int,
        slotSize: CGSize,
        scale: CGFloat,
        zoomTier: CGFloat,
        transparentPaper: Bool,
        pageCache: ReaderPDFPageCache,
        taskSlot: ReferenceWritableKeyPath<ZoomablePDFSpreadScrollView, Task<Void, Never>?>
    ) {
        if slotView.pageIndex == pageIndex,
           slotView.loadedTransparentPaper == transparentPaper,
           slotView.zoomedImage != nil,
           abs(slotView.appliedZoomTier - zoomTier) < 0.05 {
            return
        }

        if let cachedZoomed = pageCache.cachedZoomedImage(
            forPageAt: pageIndex,
            fitting: slotSize,
            scale: scale,
            zoomMultiplier: zoomTier,
            transparentPaper: transparentPaper
        ) {
            self[keyPath: taskSlot]?.cancel()
            self[keyPath: taskSlot] = nil
            slotView.displayZoomedImage(cachedZoomed, zoomTier: zoomTier)
            return
        }

        self[keyPath: taskSlot]?.cancel()
        self[keyPath: taskSlot] = Task { [weak self] in
            guard let self else { return }
            guard let zoomedImage = await pageCache.loadZoomedPage(
                at: pageIndex,
                fitting: slotSize,
                scale: scale,
                zoomMultiplier: zoomTier,
                transparentPaper: transparentPaper
            ), !Task.isCancelled else {
                return
            }

            guard self.zoomScale > self.minimumZoomScale + 0.01,
                  self.configuration?.isBackgroundVisible == transparentPaper,
                  slotView.pageIndex == pageIndex else {
                return
            }
            slotView.displayZoomedImage(zoomedImage, zoomTier: zoomTier)
        }
    }
}
