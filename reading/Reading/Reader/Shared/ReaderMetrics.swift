import CoreGraphics
import Foundation
import SwiftUI
import UIKit

nonisolated enum ReaderPageMode: String, CaseIterable, Codable, Hashable, Sendable {
    case twoPage
    case singlePage

    var pagesPerSpread: Int {
        switch self {
        case .twoPage: 2
        case .singlePage: 1
        }
    }

    var toggled: ReaderPageMode {
        switch self {
        case .twoPage: .singlePage
        case .singlePage: .twoPage
        }
    }

    var systemImageName: String {
        switch self {
        case .twoPage: "rectangle.split.2x1"
        case .singlePage: "rectangle.portrait"
        }
    }

    var accessibilityValueText: String {
        switch self {
        case .twoPage: "Two Pages"
        case .singlePage: "Single Page"
        }
    }

    var accessibilityHintText: String {
        switch self {
        case .twoPage: "Switch to single page"
        case .singlePage: "Switch to two-page spread"
        }
    }

    @MainActor
    static func resolved(from rawValue: String) -> ReaderPageMode {
        ReaderPageMode(rawValue: rawValue) ?? ReaderPreferences.defaultPageMode
    }
}

nonisolated enum ReaderPreferences {
    static let pageModeUserDefaultsKey = "reading.reader.pageMode"

    @MainActor
    static var defaultPageMode: ReaderPageMode {
        UIDevice.current.userInterfaceIdiom == .phone ? .singlePage : .twoPage
    }

    @MainActor
    static var defaultPageModeRawValue: String {
        defaultPageMode.rawValue
    }
}

nonisolated enum ReaderSpreadMetrics {
    static let horizontalPadding: CGFloat = 24
    static let verticalPadding: CGFloat = 20

    static func pageSlotSize(
        for containerSize: CGSize,
        pageMode: ReaderPageMode = .twoPage
    ) -> CGSize {
        let availableWidth = max(0, containerSize.width - horizontalPadding * 2)
        let availableHeight = max(0, containerSize.height - verticalPadding * 2)
        let slotWidth: CGFloat = switch pageMode {
        case .twoPage:
            floor(availableWidth / 2)
        case .singlePage:
            floor(availableWidth)
        }
        return CGSize(
            width: slotWidth,
            height: floor(availableHeight)
        )
    }
}

struct ReaderBackgroundLayer: View {
    let resolvedBackgroundImage: UIImage?
    let backgroundOpacity: Double
    var fallbackColor: Color = Color(uiColor: .systemGroupedBackground)

    var body: some View {
        if let bgImage = resolvedBackgroundImage, backgroundOpacity > 0.001 {
            GeometryReader { proxy in
                ZStack {
                    Color.white
                    Image(uiImage: bgImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .opacity(backgroundOpacity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        } else {
            fallbackColor
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

struct ReaderSpineShadow: View {
    let spineEdge: HorizontalEdge

    var body: some View {
        HStack(spacing: 0) {
            if spineEdge == .leading {
                Rectangle()
                    .fill(Color.black.opacity(0.12))
                    .frame(width: 0.5)
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0.09),
                    Color.black.opacity(0.03),
                    Color.clear
                ],
                startPoint: spineEdge == .trailing ? .trailing : .leading,
                endPoint: spineEdge == .trailing ? .leading : .trailing
            )
            .frame(width: 18)

            if spineEdge == .trailing {
                Rectangle()
                    .fill(Color.black.opacity(0.12))
                    .frame(width: 0.5)
            }
        }
        .allowsHitTesting(false)
    }
}

nonisolated struct ReaderRemainingPagesText: Equatable, Sendable {
    let full: String
    let compact: String
    let accessibilityLabel: String
}

nonisolated enum ReaderPageIndicator {
    /// Formats the reader page indicator as `current/total`, always using the first (left) page.
    static func formattedText(
        currentLeftPageIndex: Int,
        totalPages: Int
    ) -> String? {
        guard totalPages > 0 else { return nil }
        let clampedLeft = min(max(0, currentLeftPageIndex), totalPages - 1)
        return "\(clampedLeft + 1)/\(totalPages)"
    }
}

nonisolated enum ReaderRemainingPages {
    /// Returns the number of pages remaining until the next section starts,
    /// counting the current (left) page inclusively and excluding the page
    /// where the next section begins.
    ///
    /// Before the first section, counts pages remaining until that first section starts.
    /// After the last section starts, counts pages remaining until the end of the book.
    /// In two-page mode, if a new section starts on the right page
    /// (`nextStartPage == clampedLeft + 1`), this returns `1` (the left page).
    static func remainingPages(
        currentLeftPageIndex: Int,
        totalPages: Int,
        sectionStartPages: [Int]
    ) -> Int? {
        guard totalPages > 0, !sectionStartPages.isEmpty else { return nil }
        let clampedLeft = min(max(0, currentLeftPageIndex), totalPages - 1)

        let sortedStarts = Array(
            Set(sectionStartPages.map { min(max(0, $0), totalPages - 1) })
        ).sorted()

        let nextStartPage = sortedStarts.first { $0 > clampedLeft }
        return (nextStartPage ?? totalPages) - clampedLeft
    }

    static func formattedText(
        chapterRemainingPages: Int?,
        partRemainingPages: Int?
    ) -> ReaderRemainingPagesText? {
        let clampedChapter = chapterRemainingPages.map { max(0, $0) }
        let clampedPart = partRemainingPages.map { max(0, $0) }
        guard clampedChapter != nil || clampedPart != nil else {
            return nil
        }

        let leftText = clampedChapter.map(String.init) ?? "—"
        let rightText = clampedPart.map(String.init) ?? "—"
        let compact = "\(leftText) | \(rightText)"

        var accessibilityParts: [String] = []
        if let clampedChapter {
            accessibilityParts.append("Left in chapter: \(clampedChapter) p.")
        }
        if let clampedPart {
            let prefix = accessibilityParts.isEmpty ? "Left in part" : "left in part"
            accessibilityParts.append("\(prefix): \(clampedPart) p.")
        }

        return ReaderRemainingPagesText(
            full: "Remaining: \(compact)",
            compact: compact,
            accessibilityLabel: accessibilityParts.joined(separator: ", ")
        )
    }
}

/// Top-edge container geometry used to avoid iPadOS window controls (close/minimize/fullscreen)
/// in windowed multitasking modes while keeping full-screen placement unchanged.
nonisolated struct ReaderTopChromeInsets: Equatable, Sendable {
    var windowTopLeadingInset: CGSize = .zero
    var windowTopTrailingInset: CGSize = .zero
    var safeAreaTop: CGFloat = 0

    /// True when iPadOS shows leading window controls that extend further horizontally
    /// than a symmetric window corner radius.
    var hasWindowControls: Bool {
        windowTopLeadingInset.width > max(windowTopTrailingInset.width + 16, 40)
    }

    /// Horizontal offset occupied by iPadOS window controls at the top-leading corner.
    var windowControlsLeadingOffset: CGFloat {
        guard hasWindowControls else { return 0 }
        return ceil(windowTopLeadingInset.width) + 8
    }

    func leadingPadding(base: CGFloat) -> CGFloat {
        guard hasWindowControls else { return base }
        return max(base, windowControlsLeadingOffset)
    }

    /// Top padding measured from the very top edge of the window (ignoring top safe area)
    /// so the button row matches full-screen spacing normally and aligns vertically with
    /// iPadOS window controls when present.
    func topContentPadding(rowHeight: CGFloat, baseTopPadding: CGFloat = 12) -> CGFloat {
        guard hasWindowControls else {
            return safeAreaTop + baseTopPadding
        }

        let resolvedRowHeight = rowHeight > 0 ? rowHeight : 38
        let controlsBottomY = windowTopLeadingInset.height
        guard controlsBottomY > 0 else {
            return max(6, safeAreaTop)
        }

        let controlsTopY: CGFloat = controlsBottomY > safeAreaTop + 36 ? safeAreaTop : 0
        let controlsMidY = (controlsTopY + controlsBottomY) / 2
        let centeredTop = floor(controlsMidY - resolvedRowHeight / 2)
        return max(6, centeredTop)
    }

    func bottomContentPadding(baseBottomPadding: CGFloat = 12) -> CGFloat {
        hasWindowControls ? 10 : baseBottomPadding
    }
}

nonisolated struct ReaderTopBarMetrics: Equatable, Sendable {
    static let scrubberWidth: CGFloat = 68

    var isCompact: Bool = false
    var barWidth: CGFloat = 0
    var trailingPadding: CGFloat = 20
    var backgroundButtonMidX: CGFloat? = nil
    var fontSizeButtonMidX: CGFloat? = nil

    func scrubberLeadingPadding(forButtonMidX midX: CGFloat?, fallback: CGFloat) -> CGFloat {
        guard let midX else { return fallback }
        let idealLeading = midX - Self.scrubberWidth / 2
        let maxLeading = barWidth > 0
            ? max(12, barWidth - Self.scrubberWidth - 12)
            : idealLeading
        return min(max(12, idealLeading), maxLeading)
    }
}

private struct ReaderTopChromeInsetsModifier: ViewModifier {
    @Binding var insets: ReaderTopChromeInsets

    nonisolated private struct CornerPair: Equatable, Sendable {
        let topLeading: CGSize
        let topTrailing: CGSize
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.safeAreaInsets.top
            } action: { newSafeAreaTop in
                if abs(insets.safeAreaTop - newSafeAreaTop) > 0.5 {
                    insets.safeAreaTop = newSafeAreaTop
                }
            }
            .background {
                Color.clear
                    .ignoresSafeArea(.container, edges: [.top, .horizontal])
                    .onGeometryChange(for: CornerPair.self) { proxy in
                        CornerPair(
                            topLeading: proxy.containerCornerInsets.topLeading,
                            topTrailing: proxy.containerCornerInsets.topTrailing
                        )
                    } action: { newPair in
                        if abs(insets.windowTopLeadingInset.width - newPair.topLeading.width) > 0.5
                            || abs(insets.windowTopLeadingInset.height - newPair.topLeading.height) > 0.5
                            || abs(insets.windowTopTrailingInset.width - newPair.topTrailing.width) > 0.5
                            || abs(insets.windowTopTrailingInset.height - newPair.topTrailing.height) > 0.5 {
                            insets.windowTopLeadingInset = newPair.topLeading
                            insets.windowTopTrailingInset = newPair.topTrailing
                        }
                    }
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func readingTopChromeInsets(_ insets: Binding<ReaderTopChromeInsets>) -> some View {
        modifier(ReaderTopChromeInsetsModifier(insets: insets))
    }
}

nonisolated enum ReaderSavedPageKind: Equatable, Hashable, Sendable {
    case tableOfContents
    case notes

    var closeAccessibilityLabel: String {
        switch self {
        case .tableOfContents: "Close Table of Contents"
        case .notes: "Close Notes"
        }
    }

    var saveCurrentPageAccessibilityLabel: String {
        switch self {
        case .tableOfContents: "Save this page as table of contents"
        case .notes: "Save this page as notes"
        }
    }
}

/// Shared modal shell for viewing saved book spreads (table of contents or notes)
/// with top-leading close and top-trailing overwrite-saved-page controls.
struct ReaderSavedPageModal<Content: View>: View {
    let kind: ReaderSavedPageKind
    let isCurrentPageSaved: Bool
    let onClose: () -> Void
    let onSaveCurrentPage: () -> Void
    @ViewBuilder let content: (CGSize) -> Content

    @State private var saveFeedbackCount = 0

    init(
        kind: ReaderSavedPageKind,
        isCurrentPageSaved: Bool,
        onClose: @escaping () -> Void,
        onSaveCurrentPage: @escaping () -> Void,
        @ViewBuilder content: @escaping (CGSize) -> Content
    ) {
        self.kind = kind
        self.isCurrentPageSaved = isCurrentPageSaved
        self.onClose = onClose
        self.onSaveCurrentPage = onSaveCurrentPage
        self.content = content
    }

    init(
        kind: ReaderSavedPageKind,
        isCurrentPageSaved: Bool,
        onClose: @escaping () -> Void,
        onSaveCurrentPage: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            kind: kind,
            isCurrentPageSaved: isCurrentPageSaved,
            onClose: onClose,
            onSaveCurrentPage: onSaveCurrentPage,
            content: { _ in content() }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let horizontalInset = ceil(max(24, proxy.size.width * 0.055))
            let verticalInset = ceil(max(24, proxy.size.height * 0.055))
            let modalSize = CGSize(
                width: floor(max(0, proxy.size.width - horizontalInset * 2)),
                height: floor(max(0, proxy.size.height - verticalInset * 2))
            )
            let modalShape = RoundedRectangle(cornerRadius: 24, style: .continuous)

            ZStack {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { }

                content(modalSize)
                    .frame(width: modalSize.width, height: modalSize.height)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .clipShape(modalShape)
                    .overlay {
                        modalShape
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .topLeading) {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .accessibilityLabel(kind.closeAccessibilityLabel)
                        .padding(.top, 16)
                        .padding(.leading, 16)
                    }
                    .overlay(alignment: .topTrailing) {
                        Button {
                            onSaveCurrentPage()
                            saveFeedbackCount += 1
                        } label: {
                            Image(systemName: isCurrentPageSaved ? "bookmark.fill" : "bookmark")
                                .font(.system(size: 15, weight: .semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .overlay {
                            if isCurrentPageSaved {
                                Circle()
                                    .strokeBorder(Color.green.opacity(0.85), lineWidth: 1.75)
                                    .allowsHitTesting(false)
                            }
                        }
                        .sensoryFeedback(.impact(weight: .light), trigger: saveFeedbackCount)
                        .accessibilityLabel(kind.saveCurrentPageAccessibilityLabel)
                        .accessibilityValue(isCurrentPageSaved ? "Saved" : "Not Saved")
                        .padding(.top, 16)
                        .padding(.trailing, 16)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 28, x: 0, y: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
