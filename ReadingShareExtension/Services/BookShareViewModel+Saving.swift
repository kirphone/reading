import Foundation

extension BookShareViewModel {
    @discardableResult
    func createFolder(title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let libraryFileURL, let targetTabID = selectedTabID else {
            errorMessage = "App storage is unavailable."
            return false
        }

        errorMessage = nil

        var currentTabs = Self.readCurrentTabs(from: libraryFileURL)
        guard let tabIndex = currentTabs.firstIndex(where: { $0.id == targetTabID }) else {
            errorMessage = "Selected reading area not found."
            return false
        }

        let newFolder = ReadingShareNode(
            id: "folder.\(UUID().uuidString)",
            title: trimmed,
            progress: 0,
            children: [],
            book: nil
        )

        if let parentID = selectedFolderID,
           Self.appendNode(newFolder, toParentID: parentID, in: &currentTabs[tabIndex].nodes) {
            // Appended inside selected folder.
        } else {
            currentTabs[tabIndex].nodes.append(newFolder)
        }

        do {
            try Self.writeTabs(currentTabs, to: libraryFileURL)
            ReadingShareStorage.postLibraryChangedNotification()
            tabs = currentTabs
            folderRows = Self.flattenFolders(in: currentTabs[tabIndex].nodes, depth: 0)
            selectedFolderID = newFolder.id
            ReadingShareStorage.sharedDefaults()?.set(
                targetTabID,
                forKey: ReadingShareStorage.lastSelectedTabKey
            )
            ReadingShareStorage.sharedDefaults()?.set(
                newFolder.id,
                forKey: ReadingShareStorage.lastSelectedFolderKey
            )
            return true
        } catch {
            errorMessage = "Couldn’t create folder."
            return false
        }
    }

    func saveBooksToSelection() async -> Bool {
        guard let targetTabID = selectedTabID,
              let libraryFileURL,
              let booksDirectoryURL else {
            errorMessage = "App storage is unavailable."
            return false
        }

        let pendingBooks = bookAttachments
        guard !pendingBooks.isEmpty else {
            errorMessage = "No books found."
            return false
        }

        isSaving = true
        savedProgressCount = 0
        errorMessage = nil

        let customSingleTitle = pendingBooks.count == 1 ? trimmedBookTitle : nil
        var preparedNodes: [ReadingShareNode] = []
        preparedNodes.reserveCapacity(pendingBooks.count)

        for (index, attachment) in pendingBooks.enumerated() {
            if let node = await Self.copyBookAttachment(
                attachment,
                index: index + 1,
                customTitle: customSingleTitle,
                booksDirectoryURL: booksDirectoryURL
            ) {
                preparedNodes.append(node)
            }
            savedProgressCount = index + 1
        }

        guard !preparedNodes.isEmpty else {
            isSaving = false
            errorMessage = "Couldn’t copy the selected book files."
            return false
        }

        var currentTabs = Self.readCurrentTabs(from: libraryFileURL)
        guard let tabIndex = currentTabs.firstIndex(where: { $0.id == targetTabID }) else {
            Self.cleanupPreparedBooks(preparedNodes, booksDirectoryURL: booksDirectoryURL)
            isSaving = false
            errorMessage = "Selected reading area not found."
            return false
        }

        if let targetFolderID = selectedFolderID {
            var didAppendAll = true
            for bookNode in preparedNodes {
                if !Self.appendNode(bookNode, toParentID: targetFolderID, in: &currentTabs[tabIndex].nodes) {
                    didAppendAll = false
                    break
                }
            }
            guard didAppendAll else {
                Self.cleanupPreparedBooks(preparedNodes, booksDirectoryURL: booksDirectoryURL)
                isSaving = false
                errorMessage = "Selected folder not found."
                return false
            }
        } else {
            currentTabs[tabIndex].nodes.append(contentsOf: preparedNodes)
        }

        do {
            try Self.writeTabs(currentTabs, to: libraryFileURL)
            ReadingShareStorage.sharedDefaults()?.set(
                targetTabID,
                forKey: ReadingShareStorage.lastSelectedTabKey
            )
            if let targetFolderID = selectedFolderID {
                ReadingShareStorage.sharedDefaults()?.set(
                    targetFolderID,
                    forKey: ReadingShareStorage.lastSelectedFolderKey
                )
            } else {
                ReadingShareStorage.sharedDefaults()?.removeObject(
                    forKey: ReadingShareStorage.lastSelectedFolderKey
                )
            }
            ReadingShareStorage.postLibraryChangedNotification()
            isSaving = false
            return true
        } catch {
            Self.cleanupPreparedBooks(preparedNodes, booksDirectoryURL: booksDirectoryURL)
            isSaving = false
            errorMessage = "Couldn’t save changes."
            return false
        }
    }

    private nonisolated static func writeTabs(
        _ tabs: [ReadingShareTab],
        to libraryFileURL: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: libraryFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let updatedData = try encoder.encode(ReadingShareLibraryDocument(tabs: tabs))
        try updatedData.write(to: libraryFileURL, options: .atomic)
    }

    private nonisolated static func appendNode(
        _ newNode: ReadingShareNode,
        toParentID parentID: String,
        in nodes: inout [ReadingShareNode]
    ) -> Bool {
        for index in nodes.indices {
            if nodes[index].id == parentID {
                guard nodes[index].children != nil else { return false }
                nodes[index].children?.append(newNode)
                return true
            }
            if nodes[index].children != nil,
               appendNode(newNode, toParentID: parentID, in: &nodes[index].children!) {
                return true
            }
        }
        return false
    }

    private nonisolated static func cleanupPreparedBooks(
        _ nodes: [ReadingShareNode],
        booksDirectoryURL: URL
    ) {
        let fm = FileManager.default
        for node in nodes {
            if let fileName = node.book?.fileName, !fileName.isEmpty {
                let url = booksDirectoryURL.appending(path: fileName, directoryHint: .notDirectory)
                try? fm.removeItem(at: url)
            }
        }
    }

    private nonisolated static func copyBookAttachment(
        _ attachment: PendingBookAttachment,
        index: Int,
        customTitle: String?,
        booksDirectoryURL: URL
    ) async -> ReadingShareNode? {
        try? FileManager.default.createDirectory(at: booksDirectoryURL, withIntermediateDirectories: true)

        let bookUUID = UUID().uuidString
        let format = attachment.format
        let storedFileName = "\(bookUUID).\(format.fileExtension)"
        let destinationURL = booksDirectoryURL.appending(path: storedFileName, directoryHint: .notDirectory)

        guard let discoveredFileName = await copyProviderBookFile(
            attachment: attachment,
            destinationURL: destinationURL
        ) else {
            return nil
        }

        let resolvedTitle: String = {
            if let customTitle {
                let trimmed = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
            if let clean = PendingBookAttachment.sanitizedRawName(discoveredFileName) {
                let stripped = PendingBookAttachment.stripBookExtension(from: clean, format: format)
                if !stripped.isEmpty {
                    return stripped
                }
            }
            let suggested = attachment.suggestedTitle
            if !suggested.isEmpty && suggested != "Book" {
                return suggested
            }
            return "Book \(index)"
        }()

        return ReadingShareNode(
            id: "book.\(bookUUID)",
            title: resolvedTitle,
            progress: 0,
            children: nil,
            book: ReadingShareBook(
                fileName: storedFileName,
                format: format
            )
        )
    }

    private nonisolated static func copyProviderBookFile(
        attachment: PendingBookAttachment,
        destinationURL: URL
    ) async -> String? {
        if let stagedURL = attachment.stagedFileURL,
           FileManager.default.fileExists(atPath: stagedURL.path) {
            do {
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }
                try FileManager.default.copyItem(at: stagedURL, to: destinationURL)
                try? FileManager.default.removeItem(at: stagedURL)
                return attachment.discoveredFileName ?? attachment.displayFileName
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let provider = attachment.provider
        let typeIdentifier = attachment.matchedTypeIdentifier

        let fileRepResult: (copied: Bool, sourceName: String?) = await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: (false, nil))
                    return
                }
                let didAccess = tempURL.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        tempURL.stopAccessingSecurityScopedResource()
                    }
                }
                let sourceName = tempURL.lastPathComponent
                do {
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        try FileManager.default.removeItem(at: destinationURL)
                    }
                    try FileManager.default.copyItem(at: tempURL, to: destinationURL)
                    continuation.resume(returning: (true, sourceName))
                } catch {
                    try? FileManager.default.removeItem(at: destinationURL)
                    continuation.resume(returning: (false, nil))
                }
            }
        }

        if fileRepResult.copied {
            return fileRepResult.sourceName ?? attachment.displayFileName
        }

        let directURL: URL?
        if let resolved = attachment.resolvedFileURL {
            directURL = resolved
        } else {
            directURL = await loadDirectFileURLIfAvailable(from: provider)
        }
        if let directURL {
            let didAccess = directURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess {
                    directURL.stopAccessingSecurityScopedResource()
                }
            }
            var coordinatorError: NSError?
            var copyError: Error?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: directURL, options: [], error: &coordinatorError) { coordinatedURL in
                do {
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        try FileManager.default.removeItem(at: destinationURL)
                    }
                    try FileManager.default.copyItem(at: coordinatedURL, to: destinationURL)
                } catch {
                    copyError = error
                }
            }
            if coordinatorError == nil && copyError == nil {
                return directURL.lastPathComponent
            }
            try? FileManager.default.removeItem(at: destinationURL)
        }

        let dataCopied: Bool = await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                guard let data, !data.isEmpty else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try data.write(to: destinationURL, options: .atomic)
                    continuation.resume(returning: true)
                } catch {
                    try? FileManager.default.removeItem(at: destinationURL)
                    continuation.resume(returning: false)
                }
            }
        }
        return dataCopied ? attachment.displayFileName : nil
    }
}
