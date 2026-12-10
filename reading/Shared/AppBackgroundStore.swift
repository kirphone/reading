import Foundation
import Observation
import UIKit

enum BookBackgroundScope: Hashable, Identifiable, Sendable {
    case book(bookID: String)
    case part(bookID: String, partID: String)

    var id: String {
        switch self {
        case .book(let bookID):
            return "book:\(bookID)"
        case .part(let bookID, let partID):
            return "part:\(bookID):\(partID)"
        }
    }
}

nonisolated struct AppBackgroundEntry: Codable, Equatable, Sendable {
    let sourceItemID: String
    let fileName: String
}

nonisolated struct AppBackgroundMetadata: Codable, Equatable, Sendable {
    var bookBackgrounds: [String: AppBackgroundEntry]
    var partBackgrounds: [String: [String: AppBackgroundEntry]]
    var bookOpacities: [String: Double]

    private enum CodingKeys: String, CodingKey {
        case bookBackgrounds
        case partBackgrounds
        case bookOpacities
    }

    init(
        bookBackgrounds: [String: AppBackgroundEntry] = [:],
        partBackgrounds: [String: [String: AppBackgroundEntry]] = [:],
        bookOpacities: [String: Double] = [:]
    ) {
        self.bookBackgrounds = bookBackgrounds
        self.partBackgrounds = partBackgrounds
        self.bookOpacities = bookOpacities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bookBackgrounds = try container.decodeIfPresent([String: AppBackgroundEntry].self, forKey: .bookBackgrounds) ?? [:]
        partBackgrounds = try container.decodeIfPresent([String: [String: AppBackgroundEntry]].self, forKey: .partBackgrounds) ?? [:]
        bookOpacities = try container.decodeIfPresent([String: Double].self, forKey: .bookOpacities) ?? [:]
    }
}

@MainActor
@Observable
final class AppBackgroundStore {
    private let directoryURL: URL?
    private let metadataFileURL: URL?

    private var metadata: AppBackgroundMetadata
    private(set) var bookBackgroundImages: [String: UIImage] = [:]
    private(set) var partBackgroundImages: [String: [String: UIImage]] = [:]
    private(set) var bookOpacities: [String: Double] = [:]

    @ObservationIgnored private var diskTask: Task<Void, Never>?

    init(baseDirectoryURL: URL? = nil) {
        let resolvedDirectoryURL: URL?
        if let baseDirectoryURL {
            resolvedDirectoryURL = baseDirectoryURL
        } else if let appSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            resolvedDirectoryURL = appSupportURL.appending(path: "AppBackgrounds", directoryHint: .isDirectory)
        } else {
            resolvedDirectoryURL = nil
        }

        self.directoryURL = resolvedDirectoryURL
        self.metadataFileURL = resolvedDirectoryURL?.appending(path: "metadata.json", directoryHint: .notDirectory)

        if let resolvedDirectoryURL,
           let metadataURL = self.metadataFileURL {
            try? FileManager.default.createDirectory(at: resolvedDirectoryURL, withIntermediateDirectories: true)
            var loadedMetadata = Self.loadMetadata(from: metadataURL)

            var loadedBookImages: [String: UIImage] = [:]
            var validBookEntries: [String: AppBackgroundEntry] = [:]
            for (bookID, entry) in loadedMetadata.bookBackgrounds {
                let imageURL = resolvedDirectoryURL.appending(path: entry.fileName, directoryHint: .notDirectory)
                if let image = UIImage(contentsOfFile: imageURL.path) {
                    loadedBookImages[bookID] = image
                    validBookEntries[bookID] = entry
                }
            }
            loadedMetadata.bookBackgrounds = validBookEntries

            var loadedPartImages: [String: [String: UIImage]] = [:]
            var validPartEntries: [String: [String: AppBackgroundEntry]] = [:]
            for (bookID, partsMap) in loadedMetadata.partBackgrounds {
                var bookPartImages: [String: UIImage] = [:]
                var bookPartEntries: [String: AppBackgroundEntry] = [:]
                for (partID, entry) in partsMap {
                    let imageURL = resolvedDirectoryURL.appending(path: entry.fileName, directoryHint: .notDirectory)
                    if let image = UIImage(contentsOfFile: imageURL.path) {
                        bookPartImages[partID] = image
                        bookPartEntries[partID] = entry
                    }
                }
                if !bookPartEntries.isEmpty {
                    loadedPartImages[bookID] = bookPartImages
                    validPartEntries[bookID] = bookPartEntries
                }
            }
            loadedMetadata.partBackgrounds = validPartEntries

            self.metadata = loadedMetadata
            self.bookBackgroundImages = loadedBookImages
            self.partBackgroundImages = loadedPartImages
            self.bookOpacities = loadedMetadata.bookOpacities
        } else {
            self.metadata = AppBackgroundMetadata()
        }
    }

    /// Creates an in-memory store for SwiftUI previews without touching disk.
    init(
        previewBookImage: UIImage? = nil,
        previewBookImages: [String: UIImage] = [:],
        previewPartImages: [String: [String: UIImage]] = [:],
        previewBookOpacities: [String: Double] = [:]
    ) {
        self.directoryURL = nil
        self.metadataFileURL = nil
        self.metadata = AppBackgroundMetadata(bookOpacities: previewBookOpacities)
        var initialBookImages = previewBookImages
        if let previewBookImage, initialBookImages.isEmpty {
            initialBookImages["preview.book"] = previewBookImage
        }
        self.bookBackgroundImages = initialBookImages
        self.partBackgroundImages = previewPartImages
        self.bookOpacities = previewBookOpacities
    }

    func resolvedBackgroundImage(forBookID bookID: String, activePartID: String? = nil) -> UIImage? {
        if let activePartID, let partImage = partBackgroundImages[bookID]?[activePartID] {
            return partImage
        }
        return bookBackgroundImages[bookID]
    }

    func hasBookBackground(forBookID bookID: String) -> Bool {
        bookBackgroundImages[bookID] != nil
    }

    func hasPartBackground(forBookID bookID: String, partID: String) -> Bool {
        partBackgroundImages[bookID]?[partID] != nil
    }

    func hasAnyActiveBackground(forBookID bookID: String, activePartID: String? = nil) -> Bool {
        resolvedBackgroundImage(forBookID: bookID, activePartID: activePartID) != nil
    }

    func activeBackgroundToken(forBookID bookID: String, activePartID: String? = nil) -> String {
        if let activePartID, let partEntry = metadata.partBackgrounds[bookID]?[activePartID] {
            return "part:\(bookID):\(activePartID):\(partEntry.fileName)"
        }
        if let bookEntry = metadata.bookBackgrounds[bookID] {
            return "book:\(bookID):\(bookEntry.fileName)"
        }
        return "default"
    }

    /// Returns background opacity in `0.0...1.0` (defaults to `1.0` = 100%).
    func backgroundOpacity(forBookID bookID: String) -> Double {
        if let stored = bookOpacities[bookID] {
            return min(max(stored, 0), 1)
        }
        return 1.0
    }

    func setBackgroundOpacity(_ opacity: Double, forBookID bookID: String) {
        let clamped = min(max(opacity, 0), 1)
        bookOpacities[bookID] = clamped
        metadata.bookOpacities[bookID] = clamped

        let updatedMetadata = metadata
        let metadataFileURL = self.metadataFileURL

        enqueueDiskOperation {
            guard let metadataFileURL else { return }
            Self.persistMetadata(updatedMetadata, to: metadataFileURL)
        }
    }

    func setBackground(
        image: UIImage,
        sourceItemID: String = "",
        for scope: BookBackgroundScope
    ) {
        var filesToDelete: [String] = []
        let newFileName: String

        switch scope {
        case .book(let bookID):
            newFileName = "book_\(UUID().uuidString).jpg"
            if let previous = metadata.bookBackgrounds[bookID] {
                filesToDelete.append(previous.fileName)
            }
            metadata.bookBackgrounds[bookID] = AppBackgroundEntry(
                sourceItemID: sourceItemID,
                fileName: newFileName
            )
            bookBackgroundImages[bookID] = image
            if bookOpacities[bookID] == nil {
                bookOpacities[bookID] = 1.0
                metadata.bookOpacities[bookID] = 1.0
            }

        case .part(let bookID, let partID):
            newFileName = "part_\(UUID().uuidString).jpg"
            var bookParts = metadata.partBackgrounds[bookID] ?? [:]
            if let previous = bookParts[partID] {
                filesToDelete.append(previous.fileName)
            }
            bookParts[partID] = AppBackgroundEntry(
                sourceItemID: sourceItemID,
                fileName: newFileName
            )
            metadata.partBackgrounds[bookID] = bookParts

            var bookImages = partBackgroundImages[bookID] ?? [:]
            bookImages[partID] = image
            partBackgroundImages[bookID] = bookImages
            if bookOpacities[bookID] == nil {
                bookOpacities[bookID] = 1.0
                metadata.bookOpacities[bookID] = 1.0
            }
        }

        let updatedMetadata = metadata
        let obsoleteFileNames = filesToDelete
        let directoryURL = self.directoryURL
        let metadataFileURL = self.metadataFileURL

        enqueueDiskOperation {
            guard let directoryURL, let metadataFileURL else { return }
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

            let destinationURL = directoryURL.appending(path: newFileName, directoryHint: .notDirectory)
            if let jpegData = Self.encodeBackgroundJPEG(image) {
                try? jpegData.write(to: destinationURL, options: .atomic)
            }

            Self.persistMetadata(updatedMetadata, to: metadataFileURL)
            Self.removeFiles(named: obsoleteFileNames, in: directoryURL)
        }
    }

    func clearBackground(for scope: BookBackgroundScope) {
        var filesToDelete: [String] = []

        switch scope {
        case .book(let bookID):
            if let removed = metadata.bookBackgrounds.removeValue(forKey: bookID) {
                filesToDelete.append(removed.fileName)
            }
            bookBackgroundImages.removeValue(forKey: bookID)

        case .part(let bookID, let partID):
            if var bookParts = metadata.partBackgrounds[bookID],
               let removed = bookParts.removeValue(forKey: partID) {
                filesToDelete.append(removed.fileName)
                if bookParts.isEmpty {
                    metadata.partBackgrounds.removeValue(forKey: bookID)
                } else {
                    metadata.partBackgrounds[bookID] = bookParts
                }
            }
            if var bookImages = partBackgroundImages[bookID] {
                bookImages.removeValue(forKey: partID)
                if bookImages.isEmpty {
                    partBackgroundImages.removeValue(forKey: bookID)
                } else {
                    partBackgroundImages[bookID] = bookImages
                }
            }
        }

        guard !filesToDelete.isEmpty else { return }
        persistMetadataAndRemoveFiles(filesToDelete)
    }

    func clearAllBackgrounds(forBookID bookID: String) {
        var filesToDelete: [String] = []

        if let removedBook = metadata.bookBackgrounds.removeValue(forKey: bookID) {
            filesToDelete.append(removedBook.fileName)
        }
        bookBackgroundImages.removeValue(forKey: bookID)

        if let removedParts = metadata.partBackgrounds.removeValue(forKey: bookID) {
            for entry in removedParts.values {
                filesToDelete.append(entry.fileName)
            }
        }
        partBackgroundImages.removeValue(forKey: bookID)
        bookOpacities.removeValue(forKey: bookID)
        metadata.bookOpacities.removeValue(forKey: bookID)

        guard !filesToDelete.isEmpty else { return }
        persistMetadataAndRemoveFiles(filesToDelete)
    }

    private func persistMetadataAndRemoveFiles(_ obsoleteFileNames: [String]) {
        let updatedMetadata = metadata
        let directoryURL = self.directoryURL
        let metadataFileURL = self.metadataFileURL

        enqueueDiskOperation {
            guard let directoryURL, let metadataFileURL else { return }
            Self.persistMetadata(updatedMetadata, to: metadataFileURL)
            Self.removeFiles(named: obsoleteFileNames, in: directoryURL)
        }
    }

    private func enqueueDiskOperation(_ operation: @escaping @Sendable () -> Void) {
        let previous = diskTask
        diskTask = Task.detached(priority: .utility) {
            _ = await previous?.value
            operation()
        }
    }
}
