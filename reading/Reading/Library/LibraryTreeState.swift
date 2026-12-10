import Foundation
import Observation
import SwiftUI

enum LibrarySheetRequest: Identifiable {
    case addFolder(parentID: String?, parentTitle: String?, ancestorIDs: [String])
    case addBook(parentID: String?, parentTitle: String?, ancestorIDs: [String])
    case renameNode(id: String, currentTitle: String, isFolder: Bool)
    case renamePart(bookID: String, partID: String, currentTitle: String)
    case shareBook(requestID: UUID, fileURL: URL)

    var id: String {
        switch self {
        case .addFolder(let parentID, _, _):
            "addFolder.\(parentID ?? "root")"
        case .addBook(let parentID, _, _):
            "addBook.\(parentID ?? "root")"
        case .renameNode(let id, _, _):
            "renameNode.\(id)"
        case .renamePart(let bookID, let partID, _):
            "renamePart.\(bookID).\(partID)"
        case .shareBook(let requestID, _):
            "shareBook.\(requestID.uuidString)"
        }
    }
}

struct OpenedBook: Identifiable {
    let nodeID: String
    let title: String
    let format: BookFormat
    let fileURL: URL?
    let initialPageIndex: Int
    let initialEPUBLocation: EPUBLocation?
    let initialTableOfContentsPageIndex: Int?
    let initialTableOfContentsEPUBLocation: EPUBLocation?
    let initialNotesPageIndex: Int?
    let initialNotesEPUBLocation: EPUBLocation?

    var id: String { nodeID }
}

enum LibrarySwipeEdge: Equatable {
    case leading
    case trailing
}

struct LibraryOpenSwipe: Equatable {
    let rowID: String
    let edge: LibrarySwipeEdge
}

enum VisibleLibraryRowKind {
    case node(LibraryNode, isExpanded: Bool)
    case bookPart(bookNode: LibraryNode, part: BookPart)
}

struct VisibleLibraryRow: Identifiable {
    let kind: VisibleLibraryRowKind
    let depth: Int
    let ancestorIDs: [String]

    var id: String {
        switch kind {
        case .node(let node, _):
            node.id
        case .bookPart(let bookNode, let part):
            "\(bookNode.id).part.\(part.id)"
        }
    }

    static func flatten(
        nodes: [LibraryNode],
        expansionStore: LibraryExpansionStore,
        depth: Int = 0,
        ancestorIDs: [String] = []
    ) -> [VisibleLibraryRow] {
        var result: [VisibleLibraryRow] = []
        for node in nodes {
            if node.isFolder {
                let isExpanded = expansionStore.isExpanded(node.id)
                result.append(
                    VisibleLibraryRow(
                        kind: .node(node, isExpanded: isExpanded),
                        depth: depth,
                        ancestorIDs: ancestorIDs
                    )
                )
                if isExpanded, let children = node.children {
                    result.append(
                        contentsOf: flatten(
                            nodes: children,
                            expansionStore: expansionStore,
                            depth: depth + 1,
                            ancestorIDs: ancestorIDs + [node.id]
                        )
                    )
                }
            } else {
                let sortedParts = node.sortedBookParts
                let isExpanded = !sortedParts.isEmpty && expansionStore.isExpanded(node.id)
                result.append(
                    VisibleLibraryRow(
                        kind: .node(node, isExpanded: isExpanded),
                        depth: depth,
                        ancestorIDs: ancestorIDs
                    )
                )
                if isExpanded {
                    for part in sortedParts {
                        result.append(
                            VisibleLibraryRow(
                                kind: .bookPart(bookNode: node, part: part),
                                depth: depth + 1,
                                ancestorIDs: ancestorIDs + [node.id]
                            )
                        )
                    }
                }
            }
        }
        return result
    }
}

@MainActor
@Observable
final class LibraryDragState {
    static let springLoadDelay: Duration = .milliseconds(900)

    var draggedNodeID: String?
    var activeDropTarget: LibraryDropPlacement?

    @ObservationIgnored
    private var springLoadFolderID: String?

    @ObservationIgnored
    private var springLoadTask: Task<Void, Never>?

    func beginDrag(nodeID: String) {
        cancelSpringLoad()
        activeDropTarget = nil
        draggedNodeID = nodeID
    }

    func updateHover(
        placement: LibraryDropPlacement?,
        shouldSpringLoadFolder folderID: String?,
        ancestorIDs: [String],
        expansionStore: LibraryExpansionStore
    ) {
        if activeDropTarget != placement {
            activeDropTarget = placement
        }

        guard let folderID else {
            cancelSpringLoad()
            return
        }

        if springLoadFolderID == folderID {
            return
        }

        cancelSpringLoad()
        springLoadFolderID = folderID
        springLoadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.springLoadDelay)
            guard !Task.isCancelled, let self else { return }
            guard self.activeDropTarget == .intoFolder(folderID: folderID) else {
                return
            }

            withAnimation(.snappy(duration: 0.25)) {
                expansionStore.setExpanded(true, for: folderID, ancestorIDs: ancestorIDs)
            }
            self.springLoadFolderID = nil
            self.springLoadTask = nil
        }
    }

    func clearHover(for targetNodeID: String) {
        if activeDropTarget?.targetNodeID == targetNodeID {
            activeDropTarget = nil
        }
        if springLoadFolderID == targetNodeID {
            cancelSpringLoad()
        }
    }

    func cancelSpringLoad() {
        springLoadTask?.cancel()
        springLoadTask = nil
        springLoadFolderID = nil
    }

    func endDrag() {
        cancelSpringLoad()
        activeDropTarget = nil
        draggedNodeID = nil
    }
}
