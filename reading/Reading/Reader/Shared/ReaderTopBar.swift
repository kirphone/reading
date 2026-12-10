import CoreGraphics
import SwiftUI

private struct ReaderTopBarLayout: Layout {
    let horizontalSpacing: CGFloat
    let minimumTitleWidth: CGFloat = 80

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        if subviews.count == 2 {
            let leadingSize = subviews[0].sizeThatFits(.unspecified)
            let trailingSize = subviews[1].sizeThatFits(.unspecified)
            let height = max(leadingSize.height, trailingSize.height)
            if let proposedWidth = proposal.width {
                return CGSize(width: proposedWidth, height: height)
            }
            return CGSize(
                width: leadingSize.width + trailingSize.width + horizontalSpacing,
                height: height
            )
        }

        guard subviews.count == 3 else { return .zero }
        let leadingSize = subviews[0].sizeThatFits(.unspecified)
        let trailingSize = subviews[2].sizeThatFits(.unspecified)

        if let proposedWidth = proposal.width {
            let availableTitleWidth = max(
                0,
                proposedWidth - leadingSize.width - trailingSize.width - horizontalSpacing * 2
            )
            let titleHeight: CGFloat
            if availableTitleWidth >= minimumTitleWidth {
                titleHeight = subviews[1].sizeThatFits(
                    ProposedViewSize(width: availableTitleWidth, height: proposal.height)
                ).height
            } else {
                titleHeight = 0
            }
            return CGSize(
                width: proposedWidth,
                height: max(leadingSize.height, titleHeight, trailingSize.height)
            )
        }

        let titleSize = subviews[1].sizeThatFits(.unspecified)
        return CGSize(
            width: leadingSize.width + titleSize.width + trailingSize.width + horizontalSpacing * 2,
            height: max(leadingSize.height, titleSize.height, trailingSize.height)
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        if subviews.count == 2 {
            let leadingSize = subviews[0].sizeThatFits(.unspecified)
            let trailingSize = subviews[1].sizeThatFits(.unspecified)

            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(leadingSize)
            )

            subviews[1].place(
                at: CGPoint(x: bounds.maxX, y: bounds.midY),
                anchor: .trailing,
                proposal: ProposedViewSize(trailingSize)
            )
            return
        }

        guard subviews.count == 3 else { return }
        let leadingSize = subviews[0].sizeThatFits(.unspecified)
        let trailingSize = subviews[2].sizeThatFits(.unspecified)

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(leadingSize)
        )

        subviews[2].place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY),
            anchor: .trailing,
            proposal: ProposedViewSize(trailingSize)
        )

        let availableMinX = bounds.minX + leadingSize.width + horizontalSpacing
        let availableMaxX = bounds.maxX - trailingSize.width - horizontalSpacing
        let availableWidth = max(0, availableMaxX - availableMinX)

        guard availableWidth >= minimumTitleWidth else {
            subviews[1].place(
                at: CGPoint(x: bounds.midX, y: bounds.midY),
                anchor: .center,
                proposal: ProposedViewSize(width: 0, height: 0)
            )
            return
        }

        let idealTitleWidth = subviews[1].sizeThatFits(.unspecified).width
        let constrainedTitleWidth = min(idealTitleWidth, availableWidth)
        let halfTitleWidth = constrainedTitleWidth / 2
        let canCenterInBar = (bounds.midX - halfTitleWidth) >= availableMinX
            && (bounds.midX + halfTitleWidth) <= availableMaxX
        let titleCenterX = canCenterInBar
            ? bounds.midX
            : (availableMinX + availableMaxX) / 2

        subviews[1].place(
            at: CGPoint(x: titleCenterX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(width: availableWidth, height: bounds.height)
        )
    }
}

struct ReaderTopBar: View {
    private static let coordinateSpaceName = "ReaderTopBarCoordinateSpace"
    private static let compactEffectiveWidthThreshold: CGFloat = 760
    private static let ultraNarrowEffectiveWidthThreshold: CGFloat = 460

    let title: String
    let pageIndicatorText: String?
    var remainingPagesText: ReaderRemainingPagesText? = nil
    var topChromeInsets: ReaderTopChromeInsets = .init()
    let isPageScrubberVisible: Bool
    let hasBuiltInTableOfContents: Bool
    let hasSavedTableOfContents: Bool
    let hasSavedNotes: Bool
    let canAddPart: Bool
    let leftPageIndex: Int?
    let rightPageIndex: Int?
    let activePart: BookPart?
    let hasActiveBackground: Bool
    let hasBookBackground: Bool
    let hasActivePartBackground: Bool
    let isBackgroundOpacityScrubberVisible: Bool
    var isBackgroundEnabled: Bool = true
    var showsFontSizeButton: Bool = false
    var isFontSizeScrubberVisible: Bool = false
    var isAddPartListPopoverMode: Bool = false
    var showsLinkReturnButton: Bool = false
    var pageMode: ReaderPageMode = .twoPage
    var canTogglePageMode: Bool = true
    @Binding var isTableOfContentsSavePopoverVisible: Bool
    @Binding var isNotesSavePopoverVisible: Bool
    @Binding var isAddPartPopoverVisible: Bool
    @Binding var isBackgroundPopoverVisible: Bool
    let onClose: () -> Void
    let onOpenTableOfContents: () -> Void
    let onShowTableOfContentsSavePopover: () -> Void
    let onSaveTableOfContents: () -> Void
    var onClearTableOfContents: () -> Void = {}
    let onOpenNotes: () -> Void
    let onShowNotesSavePopover: () -> Void
    let onSaveNotes: () -> Void
    let onShowAddPartPopover: () -> Void
    var onLongPressAddPartButton: () -> Void = {}
    var onOpenPartsList: () -> Void = {}
    let onAddPart: (String, Int) -> Void
    let onTapBackgroundButton: () -> Void
    let onLongPressBackgroundButton: () -> Void
    let onSelectBookBackground: () -> Void
    let onSelectCurrentPartBackground: () -> Void
    let onResetBackground: () -> Void
    var onToggleFontSizeScrubber: () -> Void = {}
    var onReturnFromLink: () -> Void = {}
    var onTogglePageMode: () -> Void = {}
    let onTogglePageScrubber: () -> Void
    var onMetricsChanged: (ReaderTopBarMetrics) -> Void = { _ in }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var barWidth: CGFloat = 0
    @State private var contentRowHeight: CGFloat = 0
    @State private var backgroundButtonMidX: CGFloat?
    @State private var fontSizeButtonMidX: CGFloat?

    private var effectiveWidth: CGFloat {
        max(0, barWidth - topChromeInsets.windowControlsLeadingOffset)
    }

    private var isCompactLayout: Bool {
        if horizontalSizeClass == .compact {
            return true
        }
        guard barWidth > 0 else { return false }
        return effectiveWidth < Self.compactEffectiveWidthThreshold
    }

    private var isUltraNarrowLayout: Bool {
        guard isCompactLayout, barWidth > 0 else { return false }
        return effectiveWidth < Self.ultraNarrowEffectiveWidthThreshold
    }

    private var isFontSizeButtonDisplayed: Bool {
        showsFontSizeButton && !isCompactLayout
    }

    private var leadingControlSpacing: CGFloat {
        if isUltraNarrowLayout { return 6 }
        return isCompactLayout ? 8 : 12
    }

    private var trailingControlSpacing: CGFloat {
        if isUltraNarrowLayout { return 6 }
        return isCompactLayout ? 8 : 10
    }

    private var layoutHorizontalSpacing: CGFloat {
        isCompactLayout ? 8 : 12
    }

    private var baseLeadingPadding: CGFloat {
        if isUltraNarrowLayout { return 10 }
        return isCompactLayout ? 12 : 20
    }

    private var leadingPadding: CGFloat {
        topChromeInsets.leadingPadding(base: baseLeadingPadding)
    }

    private var trailingPadding: CGFloat {
        if isUltraNarrowLayout { return 10 }
        return isCompactLayout ? 12 : 20
    }

    private var topPadding: CGFloat {
        topChromeInsets.topContentPadding(rowHeight: contentRowHeight)
    }

    private var bottomPadding: CGFloat {
        topChromeInsets.bottomContentPadding()
    }

    private var iconFrameSize: CGFloat {
        isUltraNarrowLayout ? 20 : 24
    }

    private var currentMetrics: ReaderTopBarMetrics {
        ReaderTopBarMetrics(
            isCompact: isCompactLayout,
            barWidth: barWidth,
            trailingPadding: trailingPadding,
            backgroundButtonMidX: isBackgroundEnabled ? backgroundButtonMidX : nil,
            fontSizeButtonMidX: isFontSizeButtonDisplayed ? fontSizeButtonMidX : nil
        )
    }

    var body: some View {
        ReaderTopBarLayout(horizontalSpacing: layoutHorizontalSpacing) {
            leadingControls
            if !isCompactLayout {
                titleLabel
            }
            trailingControls
        }
        .controlSize(isUltraNarrowLayout ? .small : .regular)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            if abs(contentRowHeight - newHeight) > 0.5 {
                contentRowHeight = newHeight
            }
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, trailingPadding)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity)
        .coordinateSpace(name: Self.coordinateSpaceName)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(barWidth - newWidth) > 0.5 {
                barWidth = newWidth
            }
        }
        .background(.ultraThinMaterial, ignoresSafeAreaEdges: .top)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .onAppear {
            onMetricsChanged(currentMetrics)
        }
        .onChange(of: currentMetrics) { _, newMetrics in
            onMetricsChanged(newMetrics)
        }
    }

    private var leadingControls: some View {
        HStack(spacing: leadingControlSpacing) {
            Button(action: onClose) {
                circularIcon("xmark", size: 16)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")

            tableOfContentsButton
            notesButton
            addPartButton
            if isBackgroundEnabled {
                backgroundButton
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named(Self.coordinateSpaceName)).midX
                    } action: { newMidX in
                        if abs((backgroundButtonMidX ?? -1) - newMidX) > 0.5 {
                            backgroundButtonMidX = newMidX
                        }
                    }
            }

            if isFontSizeButtonDisplayed {
                Button(action: onToggleFontSizeScrubber) {
                    circularIcon("textformat.size", size: 15)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Font Size")
                .accessibilityValue(isFontSizeScrubberVisible ? "Open" : "Closed")
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .named(Self.coordinateSpaceName)).midX
                } action: { newMidX in
                    if abs((fontSizeButtonMidX ?? -1) - newMidX) > 0.5 {
                        fontSizeButtonMidX = newMidX
                    }
                }
            }

            Button(action: onTogglePageMode) {
                circularIcon(pageMode.systemImageName, size: 15)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .disabled(!canTogglePageMode)
            .accessibilityLabel("Page Layout Mode")
            .accessibilityValue(pageMode.accessibilityValueText)
            .accessibilityHint(pageMode.accessibilityHintText)
        }
    }

    private var titleLabel: some View {
        Text(title)
            .font(.headline)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var trailingControls: some View {
        HStack(spacing: trailingControlSpacing) {
            if showsLinkReturnButton {
                Button(action: onReturnFromLink) {
                    circularIcon("arrow.uturn.backward", size: 15)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Return to Previous Location")
            }

            if let remainingPagesText {
                let displayedRemainingText = isCompactLayout
                    ? remainingPagesText.compact
                    : remainingPagesText.full

                Text(displayedRemainingText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel(remainingPagesText.accessibilityLabel)
            }

            if let pageIndicatorText {
                Button(action: onTogglePageScrubber) {
                    Text(pageIndicatorText)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .padding(.horizontal, isUltraNarrowLayout ? 4 : 6)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .accessibilityLabel("Page selector: \(pageIndicatorText)")
                .accessibilityValue(isPageScrubberVisible ? "Open" : "Closed")
            }
        }
    }

    private var backgroundButton: some View {
        Button {
            guard !isBackgroundPopoverVisible else { return }
            onTapBackgroundButton()
        } label: {
            circularIcon("photo.artframe", size: 15)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .overlay {
            activeBorderRing(isVisible: hasActiveBackground)
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in onLongPressBackgroundButton() }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: isBackgroundPopoverVisible) { _, isVisible in
            isVisible
        }
        .popover(
            isPresented: $isBackgroundPopoverVisible,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            ReaderBackgroundScopePopover(
                activePart: activePart,
                hasBookBackground: hasBookBackground,
                hasActivePartBackground: hasActivePartBackground,
                onSelectBook: onSelectBookBackground,
                onSelectCurrentPart: onSelectCurrentPartBackground,
                onResetBackground: onResetBackground
            )
            .presentationCompactAdaptation(.popover)
        }
        .accessibilityLabel("Book Background")
        .accessibilityValue(
            isBackgroundOpacityScrubberVisible
                ? "Adjust Opacity"
                : (hasActiveBackground ? "Set" : "Not Set")
        )
        .accessibilityHint("Tap to adjust background opacity, press and hold to choose an image")
    }

    private var addPartButton: some View {
        Button {
            guard !isAddPartPopoverVisible else { return }
            onShowAddPartPopover()
        } label: {
            circularIcon("plus", size: 16)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(!canAddPart)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard canAddPart else { return }
                    onLongPressAddPartButton()
                }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: isAddPartPopoverVisible) { _, isVisible in
            isVisible && isAddPartListPopoverMode
        }
        .popover(
            isPresented: $isAddPartPopoverVisible,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            if isAddPartListPopoverMode {
                popoverActionButton(title: "Open Parts List", action: onOpenPartsList)
            } else {
                ReaderAddPartPopover(
                    leftPageIndex: leftPageIndex ?? 0,
                    rightPageIndex: rightPageIndex,
                    onAdd: onAddPart,
                    onCancel: { isAddPartPopoverVisible = false }
                )
                .presentationCompactAdaptation(.popover)
            }
        }
        .accessibilityLabel("Add Part")
        .accessibilityHint("Tap to add a part, press and hold to open the parts list")
    }

    private var tableOfContentsButton: some View {
        let accessibilityValue: String = if hasSavedTableOfContents {
            "Saved"
        } else if hasBuiltInTableOfContents {
            "Built-in"
        } else {
            "Not Saved"
        }

        return savedPageActionButton(
            systemImage: "list.bullet",
            iconSize: 16,
            showsActiveRing: hasSavedTableOfContents || hasBuiltInTableOfContents,
            isSavePopoverVisible: $isTableOfContentsSavePopoverVisible,
            savePopoverTitle: "Save Contents Page",
            clearPopoverTitle: hasSavedTableOfContents ? "Clear Table of Contents" : nil,
            accessibilityLabel: "Contents",
            accessibilityValue: accessibilityValue,
            accessibilityHint: "Tap to view table of contents, press and hold to save the current page",
            onOpen: onOpenTableOfContents,
            onShowSavePopover: onShowTableOfContentsSavePopover,
            onSave: onSaveTableOfContents,
            onClear: hasSavedTableOfContents ? onClearTableOfContents : nil
        )
    }

    private var notesButton: some View {
        savedPageActionButton(
            systemImage: "note.text",
            iconSize: 15,
            showsActiveRing: hasSavedNotes,
            isSavePopoverVisible: $isNotesSavePopoverVisible,
            savePopoverTitle: "Save Notes Page",
            clearPopoverTitle: nil,
            accessibilityLabel: "Notes",
            accessibilityValue: hasSavedNotes ? "Saved" : "Not Saved",
            accessibilityHint: "Tap to view notes, press and hold to save the current page",
            onOpen: onOpenNotes,
            onShowSavePopover: onShowNotesSavePopover,
            onSave: onSaveNotes,
            onClear: nil
        )
    }

    private func savedPageActionButton(
        systemImage: String,
        iconSize: CGFloat,
        showsActiveRing: Bool,
        isSavePopoverVisible: Binding<Bool>,
        savePopoverTitle: String,
        clearPopoverTitle: String?,
        accessibilityLabel: String,
        accessibilityValue: String,
        accessibilityHint: String,
        onOpen: @escaping () -> Void,
        onShowSavePopover: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onClear: (() -> Void)?
    ) -> some View {
        Button {
            guard !isSavePopoverVisible.wrappedValue else { return }
            onOpen()
        } label: {
            circularIcon(systemImage, size: iconSize)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .overlay {
            activeBorderRing(isVisible: showsActiveRing)
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in onShowSavePopover() }
        )
        .sensoryFeedback(.impact(weight: .light), trigger: isSavePopoverVisible.wrappedValue) { _, isVisible in
            isVisible
        }
        .popover(
            isPresented: isSavePopoverVisible,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            ReaderSavedPageActionPopover(
                saveTitle: savePopoverTitle,
                clearTitle: clearPopoverTitle,
                onSave: onSave,
                onClear: onClear
            )
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
    }

    private func circularIcon(_ systemName: String, size: CGFloat) -> some View {
        let resolvedSize = isUltraNarrowLayout ? max(13, size - 1) : size
        return Image(systemName: systemName)
            .font(.system(size: resolvedSize, weight: .semibold))
            .frame(width: iconFrameSize, height: iconFrameSize)
    }

    @ViewBuilder
    private func activeBorderRing(isVisible: Bool) -> some View {
        if isVisible {
            Circle()
                .strokeBorder(Color.green.opacity(0.85), lineWidth: 1.75)
                .allowsHitTesting(false)
        }
    }

    private func popoverActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .presentationCompactAdaptation(.popover)
    }
}
