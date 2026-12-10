import SwiftUI
import UIKit

struct LibraryTreeRow: View {
    let node: LibraryNode
    let depth: Int
    let ancestorIDs: [String]
    let isExpanded: Bool
    let libraryStore: ReadingLibraryStore
    let expansionStore: LibraryExpansionStore
    let dragState: LibraryDragState
    @Binding var openSwipe: LibraryOpenSwipe?
    let onAddFolder: (LibraryNode, [String]) -> Void
    let onAddBook: (LibraryNode, [String]) -> Void
    let onDelete: (LibraryNode) -> Void
    let onOpenBook: (LibraryNode) -> Void
    let onRename: (LibraryNode) -> Void
    let onShareBook: (LibraryNode) -> Void
    let onToggleRead: (LibraryNode) -> Void

    @State private var rowHeight: CGFloat = 0

    private var canToggleRead: Bool {
        !node.isFolder && node.book != nil
    }

    private var isBookRead: Bool {
        node.book?.isRead ?? false
    }

    private var bookContextMenuHeader: String? {
        guard let book = node.book else { return nil }
        if let sizeText = libraryStore.formattedBookFileSize(for: book) {
            return "\(book.format.displayName) • \(sizeText)"
        }
        return book.format.displayName
    }

    private var isBeingDragged: Bool {
        dragState.draggedNodeID == node.id
    }

    private var isBeforeDropTarget: Bool {
        dragState.activeDropTarget == .before(targetID: node.id)
    }

    private var isAfterDropTarget: Bool {
        dragState.activeDropTarget == .after(targetID: node.id)
    }

    private var isIntoFolderDropTarget: Bool {
        dragState.activeDropTarget == .intoFolder(folderID: node.id)
    }

    private var rowBackground: Color {
        if isIntoFolderDropTarget {
            return Color.accentColor.opacity(0.14)
        }
        return Color(uiColor: .secondarySystemGroupedBackground)
    }

    var body: some View {
        LibrarySwipeableRowContainer(
            rowID: node.id,
            canToggleRead: canToggleRead,
            isRead: isBookRead,
            canDelete: node.canDelete,
            isDragActive: dragState.draggedNodeID != nil,
            readAccessibilityLabel: isBookRead
                ? "Mark \(node.title) as unread"
                : "Mark \(node.title) as read",
            deleteAccessibilityLabel: "Delete \(node.title)",
            openSwipe: $openSwipe,
            onToggleRead: { onToggleRead(node) },
            onDelete: { onDelete(node) }
        ) {
            rowBody
                .padding(.leading, 16 + CGFloat(depth) * 20)
                .padding(.trailing, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(rowBackground)
                .contentShape(Rectangle())
        }
        .opacity(isBeingDragged ? 0.45 : 1)
        .overlay {
            if isIntoFolderDropTarget {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if isBeforeDropTarget {
                dropLineIndicator
            }
        }
        .overlay(alignment: .bottom) {
            if isAfterDropTarget {
                dropLineIndicator
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            rowHeight = newHeight
        }
        .contextMenu {
            if let bookInfoHeader = bookContextMenuHeader {
                Section(bookInfoHeader) {
                    Button {
                        onRename(node)
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }

                    Button {
                        onShareBook(node)
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
            } else {
                Button {
                    onRename(node)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
            }
        }
        .accessibilityActions {
            Button("Rename") {
                onRename(node)
            }
            if node.book != nil {
                Button("Share") {
                    onShareBook(node)
                }
            }
        }
        .draggable(node.id) {
            LibraryDragPreview(title: node.title)
        }
        .dragConfiguration(DragConfiguration(allowMove: true))
        .onDragSessionUpdated { session in
            switch session.phase {
            case .initial, .active:
                openSwipe = nil
                if dragState.draggedNodeID != node.id {
                    dragState.beginDrag(nodeID: node.id)
                }
            case .ended, .dataTransferCompleted:
                if dragState.draggedNodeID == node.id {
                    dragState.endDrag()
                }
            default:
                break
            }
        }
        .dropDestination(for: String.self) { droppedIDs, session in
            dragState.cancelSpringLoad()
            let placement = placement(for: session.location)
            if let sourceID = droppedIDs.first ?? dragState.draggedNodeID {
                if libraryStore.canMoveNode(sourceID: sourceID, to: placement) {
                    _ = withAnimation(.snappy(duration: 0.25)) {
                        libraryStore.moveNode(sourceID: sourceID, to: placement)
                    }
                }
            }
            dragState.endDrag()
        }
        .dropConfiguration { session in
            let candidate = placement(for: session.location)
            if let sourceID = dragState.draggedNodeID {
                return libraryStore.canMoveNode(sourceID: sourceID, to: candidate)
                    ? DropConfiguration(operation: .move)
                    : DropConfiguration(operation: .forbidden)
            }
            return session.localSession != nil
                ? DropConfiguration(operation: .move)
                : DropConfiguration(operation: .forbidden)
        }
        .onDropSessionUpdated { session in
            switch session.phase {
            case .entering, .active:
                handleHover(at: session.location)
            case .exiting, .ended, .dataTransferCompleted:
                dragState.clearHover(for: node.id)
            @unknown default:
                dragState.clearHover(for: node.id)
            }
        }
    }

    private var dropLineIndicator: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(height: 3)
            .padding(.horizontal, 12)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var rowBody: some View {
        if node.isFolder {
            folderRowBody
        } else {
            bookRowBody
        }
    }

    private var folderRowBody: some View {
        HStack(spacing: 12) {
            LibraryFolderLabel(node: node)
                .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                Button("Add Folder") {
                    onAddFolder(node, ancestorIDs)
                }

                Button("Add Book") {
                    onAddBook(node, ancestorIDs)
                }
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Add to folder \(node.title)")

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .animation(.snappy(duration: 0.25), value: isExpanded)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !closeOpenSwipeIfNeeded() else { return }
            withAnimation(.snappy(duration: 0.25)) {
                expansionStore.setExpanded(
                    !isExpanded,
                    for: node.id,
                    ancestorIDs: ancestorIDs
                )
            }
        }
    }

    private var bookRowBody: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                BookCoverView(
                    book: node.book,
                    libraryStore: libraryStore
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(node.title)

                        if isBookRead {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.green)
                                .accessibilityLabel("Read")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if node.hasBookParts {
                        LibraryProgressBar(progress: node.computedProgress)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !closeOpenSwipeIfNeeded() else { return }
                onOpenBook(node)
            }

            if node.hasBookParts {
                Button {
                    guard !closeOpenSwipeIfNeeded() else { return }
                    withAnimation(.snappy(duration: 0.25)) {
                        expansionStore.setExpanded(
                            !isExpanded,
                            for: node.id,
                            ancestorIDs: ancestorIDs
                        )
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(.snappy(duration: 0.25), value: isExpanded)
                        .frame(width: 32, height: 36, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    isExpanded
                        ? "Collapse parts of \(node.title)"
                        : "Expand parts of \(node.title)"
                )
            }
        }
    }

    private func closeOpenSwipeIfNeeded() -> Bool {
        guard openSwipe != nil else { return false }
        withAnimation(.snappy(duration: 0.2)) {
            openSwipe = nil
        }
        return true
    }

    private func handleHover(at location: CGPoint) {
        let candidate = placement(for: location)
        if let sourceID = dragState.draggedNodeID,
           !libraryStore.canMoveNode(sourceID: sourceID, to: candidate) {
            dragState.clearHover(for: node.id)
            return
        }

        let springLoadFolderID: String?
        if case .intoFolder(let folderID) = candidate,
           node.isFolder,
           !expansionStore.isExpanded(folderID) {
            springLoadFolderID = folderID
        } else {
            springLoadFolderID = nil
        }

        dragState.updateHover(
            placement: candidate,
            shouldSpringLoadFolder: springLoadFolderID,
            ancestorIDs: ancestorIDs,
            expansionStore: expansionStore
        )
    }

    private func placement(for location: CGPoint) -> LibraryDropPlacement {
        let height = rowHeight
        if node.isFolder {
            guard height > 0 else {
                return .intoFolder(folderID: node.id)
            }
            let relativeY = location.y / height
            if relativeY < 0.25 {
                return .before(targetID: node.id)
            } else if relativeY > 0.75 {
                return .after(targetID: node.id)
            } else {
                return .intoFolder(folderID: node.id)
            }
        } else {
            guard height > 0 else {
                return .after(targetID: node.id)
            }
            return location.y < height * 0.5
                ? .before(targetID: node.id)
                : .after(targetID: node.id)
        }
    }
}
