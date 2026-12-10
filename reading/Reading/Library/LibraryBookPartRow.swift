import SwiftUI
import UIKit

struct LibraryBookPartRow: View {
    let rowID: String
    let bookNode: LibraryNode
    let part: BookPart
    let depth: Int
    let libraryStore: ReadingLibraryStore
    let dragState: LibraryDragState
    @Binding var openSwipe: LibraryOpenSwipe?
    let onOpenPart: (LibraryNode, BookPart) -> Void
    let onTogglePartRead: (LibraryNode, BookPart) -> Void
    let onDeletePart: (LibraryNode, BookPart) -> Void
    let onRenamePart: (LibraryNode, BookPart) -> Void

    var body: some View {
        LibrarySwipeableRowContainer(
            rowID: rowID,
            canToggleRead: true,
            isRead: part.isRead,
            canDelete: true,
            isDragActive: dragState.draggedNodeID != nil,
            readAccessibilityLabel: part.isRead
                ? "Mark \(part.title) as unread"
                : "Mark \(part.title) as read",
            deleteAccessibilityLabel: "Delete part \(part.title)",
            openSwipe: $openSwipe,
            onToggleRead: { onTogglePartRead(bookNode, part) },
            onDelete: { onDeletePart(bookNode, part) }
        ) {
            partRowContent
                .padding(.leading, 16 + CGFloat(depth) * 20)
                .padding(.trailing, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .contentShape(Rectangle())
                .onTapGesture {
                    if openSwipe != nil {
                        withAnimation(.snappy(duration: 0.2)) {
                            openSwipe = nil
                        }
                        return
                    }
                    onOpenPart(bookNode, part)
                }
        }
        .contextMenu {
            Button {
                onRenamePart(bookNode, part)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
        }
        .accessibilityAction(named: "Rename") {
            onRenamePart(bookNode, part)
        }
    }

    private var partRowContent: some View {
        HStack(spacing: 12) {
            BookCoverView(
                book: bookNode.book,
                pageIndex: part.pageIndex,
                part: part,
                libraryStore: libraryStore
            )

            HStack(spacing: 6) {
                Text(part.title)
                    .foregroundStyle(.primary)

                if part.isRead {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                        .accessibilityLabel("Read")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(part.pageIndex + 1)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}
