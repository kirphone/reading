import Foundation

extension ReadingLibraryStore {
    private func mutateBook(
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode],
        _ mutate: (inout Book) -> Bool
    ) -> Bool {
        for index in nodes.indices {
            if nodes[index].id == nodeID {
                guard var book = nodes[index].book else { return false }
                guard mutate(&book) else { return false }
                nodes[index].book = book
                return true
            }

            if var children = nodes[index].children,
               mutateBook(forNodeID: nodeID, in: &children, mutate) {
                nodes[index].children = children
                return true
            }
        }
        return false
    }

    func updateBookLastReadPage(
        _ pageIndex: Int,
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            guard book.lastReadPageIndex != pageIndex else { return false }
            book.lastReadPageIndex = pageIndex
            return true
        }
    }

    func updateBookLastReadEPUBLocation(
        _ location: EPUBLocation,
        pageIndex: Int,
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            if book.lastReadEPUBLocation == location && book.lastReadPageIndex == pageIndex {
                return false
            }
            book.lastReadEPUBLocation = location
            book.lastReadPageIndex = pageIndex
            return true
        }
    }

    func updateBookSavedPage(
        _ pageIndex: Int,
        kind: ReaderSavedPageKind,
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            switch kind {
            case .tableOfContents:
                guard book.tableOfContentsPageIndex != pageIndex else { return false }
                book.tableOfContentsPageIndex = pageIndex
            case .notes:
                guard book.notesPageIndex != pageIndex else { return false }
                book.notesPageIndex = pageIndex
            }
            return true
        }
    }

    func updateBookSavedEPUBLocation(
        _ location: EPUBLocation,
        pageIndex: Int,
        kind: ReaderSavedPageKind,
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            switch kind {
            case .tableOfContents:
                if book.tableOfContentsEPUBLocation == location && book.tableOfContentsPageIndex == pageIndex {
                    return false
                }
                book.tableOfContentsEPUBLocation = location
                book.tableOfContentsPageIndex = pageIndex
            case .notes:
                if book.notesEPUBLocation == location && book.notesPageIndex == pageIndex {
                    return false
                }
                book.notesEPUBLocation = location
                book.notesPageIndex = pageIndex
            }
            return true
        }
    }

    func clearBookTableOfContents(
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            guard book.tableOfContentsPageIndex != nil || book.tableOfContentsEPUBLocation != nil else {
                return false
            }
            book.tableOfContentsPageIndex = nil
            book.tableOfContentsEPUBLocation = nil
            return true
        }
    }

    func appendBookPart(
        _ part: BookPart,
        toNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            book.parts.append(part)
            book.parts = book.sortedParts
            return true
        }
    }

    func appendBookParts(
        _ parts: [BookPart],
        toNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            book.parts.append(contentsOf: parts)
            book.parts = book.sortedParts
            return true
        }
    }

    func removeBookPart(
        partID: String,
        fromNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            let previousCount = book.parts.count
            book.parts.removeAll { $0.id == partID }
            return book.parts.count != previousCount
        }
    }

    func toggleBookReadState(
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            book.isRead.toggle()
            return true
        }
    }

    func toggleBookPartReadState(
        partID: String,
        inNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            guard let partIndex = book.parts.firstIndex(where: { $0.id == partID }) else {
                return false
            }
            book.parts[partIndex].isRead.toggle()
            return true
        }
    }

    func applyBookPartTitle(
        _ title: String,
        partID: String,
        inNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        mutateBook(forNodeID: nodeID, in: &nodes) { book in
            guard let partIndex = book.parts.firstIndex(where: { $0.id == partID }),
                  book.parts[partIndex].title != title else {
                return false
            }
            book.parts[partIndex].title = title
            return true
        }
    }

    func applyNodeTitle(
        _ title: String,
        forNodeID nodeID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        for index in nodes.indices {
            if nodes[index].id == nodeID {
                guard nodes[index].title != title else { return false }
                nodes[index].title = title
                return true
            }

            if var children = nodes[index].children,
               applyNodeTitle(title, forNodeID: nodeID, in: &children) {
                nodes[index].children = children
                return true
            }
        }
        return false
    }

    func appendNode(
        _ newNode: LibraryNode,
        toParentID parentID: String,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        for index in nodes.indices {
            if nodes[index].id == parentID {
                guard nodes[index].children != nil else { return false }
                nodes[index].children?.append(newNode)
                return true
            }

            if var children = nodes[index].children,
               appendNode(newNode, toParentID: parentID, in: &children) {
                nodes[index].children = children
                return true
            }
        }
        return false
    }

    func removeDeletableNode(
        id: String,
        from nodes: inout [LibraryNode]
    ) -> LibraryNode? {
        for index in nodes.indices {
            if nodes[index].id == id {
                guard nodes[index].canDelete else { return nil }
                return nodes.remove(at: index)
            }

            if var children = nodes[index].children,
               let removed = removeDeletableNode(id: id, from: &children) {
                nodes[index].children = children
                return removed
            }
        }
        return nil
    }

    func findNode(id: String, in nodes: [LibraryNode]) -> LibraryNode? {
        for node in nodes {
            if node.id == id {
                return node
            }
            if let children = node.children,
               let found = findNode(id: id, in: children) {
                return found
            }
        }
        return nil
    }

    func containsNode(id: String, in node: LibraryNode) -> Bool {
        if node.id == id {
            return true
        }
        guard let children = node.children else { return false }
        return children.contains { containsNode(id: id, in: $0) }
    }

    func extractNode(id: String, from nodes: inout [LibraryNode]) -> LibraryNode? {
        for index in nodes.indices {
            if nodes[index].id == id {
                return nodes.remove(at: index)
            }
            if var children = nodes[index].children,
               let extracted = extractNode(id: id, from: &children) {
                nodes[index].children = children
                return extracted
            }
        }
        return nil
    }

    func insertNode(
        _ node: LibraryNode,
        at placement: LibraryDropPlacement,
        in nodes: inout [LibraryNode]
    ) -> Bool {
        switch placement {
        case .before(let targetID):
            for index in nodes.indices {
                if nodes[index].id == targetID {
                    nodes.insert(node, at: index)
                    return true
                }
                if var children = nodes[index].children,
                   insertNode(node, at: placement, in: &children) {
                    nodes[index].children = children
                    return true
                }
            }
            return false

        case .after(let targetID):
            for index in nodes.indices {
                if nodes[index].id == targetID {
                    nodes.insert(node, at: index + 1)
                    return true
                }
                if var children = nodes[index].children,
                   insertNode(node, at: placement, in: &children) {
                    nodes[index].children = children
                    return true
                }
            }
            return false

        case .intoFolder(let folderID):
            for index in nodes.indices {
                if nodes[index].id == folderID {
                    guard nodes[index].children != nil else { return false }
                    nodes[index].children?.append(node)
                    return true
                }
                if var children = nodes[index].children,
                   insertNode(node, at: placement, in: &children) {
                    nodes[index].children = children
                    return true
                }
            }
            return false
        }
    }
}
