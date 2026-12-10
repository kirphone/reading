import Foundation
import UniformTypeIdentifiers

extension BookShareViewModel {
    func extractAttachments(from extensionItems: [NSExtensionItem]) async {
        let extraEPUBTypes = ["epub"].compactMap { UTType(filenameExtension: $0)?.identifier }
        let extraDjVuTypes = ["djvu", "djv"].compactMap { UTType(filenameExtension: $0)?.identifier }

        var books: [PendingBookAttachment] = []

        for item in extensionItems {
            guard let providers = item.attachments else { continue }
            let fallbackItemTitle = item.attributedTitle?.string
            for provider in providers {
                if let bookAttachment = await Self.classifyBookProvider(
                    provider,
                    fallbackItemTitle: fallbackItemTitle,
                    extraEPUBTypes: extraEPUBTypes,
                    extraDjVuTypes: extraDjVuTypes
                ) {
                    books.append(bookAttachment)
                }
            }
        }

        bookAttachments = books
        if books.count == 1 {
            bookTitle = books[0].suggestedTitle
        }
        isLoadingAttachments = false

        if let firstBook = books.first {
            Task {
                await loadFirstBookPreviewThumbnail(for: firstBook)
            }
        }
    }

    func cleanupStagedBookFiles() {
        let fm = FileManager.default
        for attachment in bookAttachments {
            if let stagedURL = attachment.stagedFileURL {
                try? fm.removeItem(at: stagedURL)
            }
        }
    }

    nonisolated static func loadDirectFileURLIfAvailable(from provider: NSItemProvider) async -> URL? {
        guard provider.canLoadObject(ofClass: URL.self) else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func classifyBookProvider(
        _ provider: NSItemProvider,
        fallbackItemTitle: String?,
        extraEPUBTypes: [String],
        extraDjVuTypes: [String]
    ) async -> PendingBookAttachment? {
        let registeredTypes = provider.registeredTypeIdentifiers

        for typeID in registeredTypes {
            if extraEPUBTypes.contains(typeID) {
                return await makeBookAttachment(
                    provider: provider,
                    format: .epub,
                    matchedTypeIdentifier: typeID,
                    fallbackItemTitle: fallbackItemTitle,
                    resolvedFileURL: nil
                )
            }
            if extraDjVuTypes.contains(typeID) {
                return await makeBookAttachment(
                    provider: provider,
                    format: .djvu,
                    matchedTypeIdentifier: typeID,
                    fallbackItemTitle: fallbackItemTitle,
                    resolvedFileURL: nil
                )
            }
            if let utType = UTType(typeID),
               let bookFormat = ReadingShareBookFormat(utType: utType) {
                return await makeBookAttachment(
                    provider: provider,
                    format: bookFormat,
                    matchedTypeIdentifier: typeID,
                    fallbackItemTitle: fallbackItemTitle,
                    resolvedFileURL: nil
                )
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
            return await makeBookAttachment(
                provider: provider,
                format: .pdf,
                matchedTypeIdentifier: UTType.pdf.identifier,
                fallbackItemTitle: fallbackItemTitle,
                resolvedFileURL: nil
            )
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.epub.identifier) {
            return await makeBookAttachment(
                provider: provider,
                format: .epub,
                matchedTypeIdentifier: UTType.epub.identifier,
                fallbackItemTitle: fallbackItemTitle,
                resolvedFileURL: nil
            )
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.djvu.identifier) {
            return await makeBookAttachment(
                provider: provider,
                format: .djvu,
                matchedTypeIdentifier: UTType.djvu.identifier,
                fallbackItemTitle: fallbackItemTitle,
                resolvedFileURL: nil
            )
        }

        if let suggestedName = provider.suggestedName {
            let ext = URL(fileURLWithPath: suggestedName).pathExtension
            if let bookFormat = ReadingShareBookFormat(fileExtension: ext) {
                let matchedID = bestFileTypeIdentifier(for: provider, preferredBookFormat: bookFormat)
                return await makeBookAttachment(
                    provider: provider,
                    format: bookFormat,
                    matchedTypeIdentifier: matchedID,
                    fallbackItemTitle: fallbackItemTitle,
                    resolvedFileURL: nil
                )
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            || provider.canLoadObject(ofClass: URL.self) {
            if let url = await loadDirectFileURLIfAvailable(from: provider) {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                if let bookFormat = ReadingShareBookFormat(url: url) {
                    let matchedID = bestFileTypeIdentifier(for: provider, preferredBookFormat: bookFormat)
                    return await makeBookAttachment(
                        provider: provider,
                        format: bookFormat,
                        matchedTypeIdentifier: matchedID,
                        fallbackItemTitle: fallbackItemTitle,
                        resolvedFileURL: url
                    )
                }
            }
        }

        return nil
    }

    private nonisolated static func makeBookAttachment(
        provider: NSItemProvider,
        format: ReadingShareBookFormat,
        matchedTypeIdentifier: String,
        fallbackItemTitle: String?,
        resolvedFileURL: URL?
    ) async -> PendingBookAttachment {
        var effectiveURL = resolvedFileURL
        if effectiveURL == nil {
            effectiveURL = await loadDirectFileURLIfAvailable(from: provider)
        }

        var discoveredName: String? = PendingBookAttachment.sanitizedRawName(
            effectiveURL?.lastPathComponent
        ) ?? PendingBookAttachment.sanitizedRawName(
            provider.suggestedName
        ) ?? PendingBookAttachment.sanitizedRawName(
            fallbackItemTitle
        )

        var stagedURL: URL?
        if discoveredName == nil {
            if let staged = await stageBookFileFromRepresentation(
                provider: provider,
                typeIdentifier: matchedTypeIdentifier,
                format: format
            ) {
                stagedURL = staged.stagedURL
                discoveredName = PendingBookAttachment.sanitizedRawName(staged.sourceFileName)
            }
        }

        return PendingBookAttachment(
            provider: provider,
            format: format,
            matchedTypeIdentifier: matchedTypeIdentifier,
            suggestedName: provider.suggestedName ?? fallbackItemTitle,
            discoveredFileName: discoveredName,
            resolvedFileURL: effectiveURL,
            stagedFileURL: stagedURL
        )
    }

    private nonisolated static func stageBookFileFromRepresentation(
        provider: NSItemProvider,
        typeIdentifier: String,
        format: ReadingShareBookFormat
    ) async -> (stagedURL: URL, sourceFileName: String?)? {
        let stagingDir = FileManager.default.temporaryDirectory
            .appending(path: "ReadingShareStaging", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let stagedURL = stagingDir.appending(
            path: "\(UUID().uuidString).\(format.fileExtension)",
            directoryHint: .notDirectory
        )

        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let didAccess = tempURL.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        tempURL.stopAccessingSecurityScopedResource()
                    }
                }
                let sourceFileName = tempURL.lastPathComponent
                do {
                    if FileManager.default.fileExists(atPath: stagedURL.path) {
                        try FileManager.default.removeItem(at: stagedURL)
                    }
                    try FileManager.default.copyItem(at: tempURL, to: stagedURL)
                    continuation.resume(returning: (stagedURL, sourceFileName))
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func bestFileTypeIdentifier(
        for provider: NSItemProvider,
        preferredBookFormat: ReadingShareBookFormat
    ) -> String {
        switch preferredBookFormat {
        case .pdf:
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                return UTType.pdf.identifier
            }
        case .epub:
            if provider.hasItemConformingToTypeIdentifier(UTType.epub.identifier) {
                return UTType.epub.identifier
            }
        case .djvu:
            if provider.hasItemConformingToTypeIdentifier(UTType.djvu.identifier) {
                return UTType.djvu.identifier
            }
            for ext in ["djvu", "djv"] {
                if let extID = UTType(filenameExtension: ext)?.identifier,
                   provider.hasItemConformingToTypeIdentifier(extID) {
                    return extID
                }
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return UTType.fileURL.identifier
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
            return UTType.data.identifier
        }
        return provider.registeredTypeIdentifiers.first ?? UTType.item.identifier
    }
}
