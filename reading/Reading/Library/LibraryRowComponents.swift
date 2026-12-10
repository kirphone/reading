import SwiftUI
import UIKit

struct LibrarySwipeableRowContainer<Content: View>: View {
    let rowID: String
    let canToggleRead: Bool
    let isRead: Bool
    let canDelete: Bool
    let isDragActive: Bool
    let readAccessibilityLabel: String
    let deleteAccessibilityLabel: String
    @Binding var openSwipe: LibraryOpenSwipe?
    let onToggleRead: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var swipeDragOffset: CGFloat = 0

    private let swipeActionWidth: CGFloat = 74

    private var openSwipeEdge: LibrarySwipeEdge? {
        guard openSwipe?.rowID == rowID else { return nil }
        switch openSwipe?.edge {
        case .leading:
            return canToggleRead ? .leading : nil
        case .trailing:
            return canDelete ? .trailing : nil
        case nil:
            return nil
        }
    }

    private var effectiveSwipeOffset: CGFloat {
        guard (canDelete || canToggleRead), !isDragActive else { return 0 }
        let base: CGFloat
        switch openSwipeEdge {
        case .leading:
            base = swipeActionWidth
        case .trailing:
            base = -swipeActionWidth
        case nil:
            base = 0
        }
        let minOffset: CGFloat = canDelete ? -swipeActionWidth : 0
        let maxOffset: CGFloat = canToggleRead ? swipeActionWidth : 0
        let combined = base + swipeDragOffset
        return min(maxOffset, max(minOffset, combined))
    }

    var body: some View {
        ZStack {
            if canToggleRead, effectiveSwipeOffset > 1 {
                HStack(spacing: 0) {
                    Button(action: onToggleRead) {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: swipeActionWidth)
                            .frame(maxHeight: .infinity)
                            .background(isRead ? Color(uiColor: .systemGray) : Color.green)
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.selection, trigger: isRead)
                    .accessibilityLabel(readAccessibilityLabel)

                    Spacer(minLength: 0)
                }
            }

            if canDelete, effectiveSwipeOffset < -1 {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)

                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: swipeActionWidth)
                            .frame(maxHeight: .infinity)
                            .background(Color.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(deleteAccessibilityLabel)
                }
            }

            content()
                .offset(x: effectiveSwipeOffset)
                .simultaneousGesture(swipeGesture)
        }
        .clipped()
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .onChanged { value in
                guard (canDelete || canToggleRead), !isDragActive else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.4 else { return }
                swipeDragOffset = dx
            }
            .onEnded { value in
                guard (canDelete || canToggleRead), !isDragActive else {
                    swipeDragOffset = 0
                    return
                }
                let base: CGFloat
                switch openSwipeEdge {
                case .leading:
                    base = swipeActionWidth
                case .trailing:
                    base = -swipeActionWidth
                case nil:
                    base = 0
                }
                let projected = base + value.predictedEndTranslation.width
                withAnimation(.snappy(duration: 0.22)) {
                    swipeDragOffset = 0
                    if canToggleRead, projected > swipeActionWidth * 0.45 {
                        openSwipe = LibraryOpenSwipe(rowID: rowID, edge: .leading)
                    } else if canDelete, projected < -swipeActionWidth * 0.45 {
                        openSwipe = LibraryOpenSwipe(rowID: rowID, edge: .trailing)
                    } else if openSwipeEdge != nil {
                        openSwipe = nil
                    }
                }
            }
    }
}

struct BookCoverView: View {
    private struct CoverLoadKey: Equatable {
        let fileName: String?
        let pageIndex: Int
        let partID: String?
    }

    static let width: CGFloat = 34
    static let height: CGFloat = 48

    let book: Book?
    var pageIndex: Int = 0
    var part: BookPart? = nil
    let libraryStore: ReadingLibraryStore

    @State private var loadedImage: UIImage?

    private var displayedImage: UIImage? {
        if let loadedImage {
            return loadedImage
        }
        guard let book else { return nil }
        if let part {
            return libraryStore.cachedPartThumbnail(for: book, part: part)
        }
        return libraryStore.cachedPageThumbnail(for: book, pageIndex: pageIndex)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)

        ZStack {
            if let image = displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: Self.width, height: Self.height)
                    .clipShape(shape)
            } else {
                placeholder(shape: shape)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .overlay {
            shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)
        .accessibilityHidden(true)
        .task(id: CoverLoadKey(fileName: book?.fileName, pageIndex: pageIndex, partID: part?.id)) {
            guard let book else {
                loadedImage = nil
                return
            }
            if let part {
                if let cached = libraryStore.cachedPartThumbnail(for: book, part: part) {
                    loadedImage = cached
                    return
                }
                loadedImage = nil
                let image = await libraryStore.loadPartThumbnail(for: book, part: part)
                if !Task.isCancelled {
                    loadedImage = image
                }
            } else {
                if let cached = libraryStore.cachedPageThumbnail(for: book, pageIndex: pageIndex) {
                    loadedImage = cached
                    return
                }
                loadedImage = nil
                let image = await libraryStore.loadPageThumbnail(for: book, pageIndex: pageIndex)
                if !Task.isCancelled {
                    loadedImage = image
                }
            }
        }
    }

    @ViewBuilder
    private func placeholder(shape: RoundedRectangle) -> some View {
        shape
            .fill(Color(uiColor: .tertiarySystemFill))
            .overlay {
                VStack(spacing: 2) {
                    Image(systemName: book?.format.isFixedPageFormat == true ? "doc.text" : "book.closed")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)

                    if let format = book?.format {
                        Text(format.displayName.uppercased())
                            .font(.system(size: 7, weight: .semibold, design: .rounded))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
    }
}

struct LibraryDragPreview: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.body)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(.separator, lineWidth: 0.5)
            }
    }
}

struct LibraryFolderLabel: View {
    let node: LibraryNode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(node.title)
            LibraryProgressBar(progress: node.computedProgress)
        }
        .padding(.vertical, 2)
    }
}

struct LibraryProgressBar: View {
    let progress: Double

    private var clampedProgress: Double {
        min(max(progress, 0), 1)
    }

    private var percentageText: String {
        "\(Int((clampedProgress * 100).rounded()))%"
    }

    var body: some View {
        ProgressBarLayout(progress: clampedProgress, barHeight: 6, spacing: 6) {
            Capsule()
                .fill(.green)

            Text(percentageText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .animation(.snappy(duration: 0.25), value: clampedProgress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reading progress: \(percentageText)")
    }
}

private struct ProgressBarLayout: Layout {
    let progress: Double
    let barHeight: CGFloat
    let spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count == 2 else { return .zero }

        let labelSize = subviews[1].sizeThatFits(.unspecified)
        let height = max(barHeight, labelSize.height)
        let minWidth = barHeight + spacing + labelSize.width

        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            return CGSize(width: max(proposedWidth, minWidth), height: height)
        }

        return CGSize(width: minWidth, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count == 2 else { return }

        let labelSize = subviews[1].sizeThatFits(.unspecified)
        let maxBarWidth = max(barHeight, bounds.width - labelSize.width - spacing)
        let barWidth = barHeight + (maxBarWidth - barHeight) * progress

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: barWidth, height: barHeight)
        )

        subviews[1].place(
            at: CGPoint(x: bounds.minX + barWidth + spacing, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(labelSize)
        )
    }
}
