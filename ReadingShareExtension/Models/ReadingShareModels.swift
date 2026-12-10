import Foundation
import UniformTypeIdentifiers

// JSON-compatible with reading/Reading/Models/LibraryItem.swift

extension UTType {
    nonisolated static let djvu = UTType(importedAs: "com.lizardtech.djvu", conformingTo: .data)
}

enum ReadingShareBookFormat: String, Codable, Hashable, Sendable {
    case pdf
    case epub
    case djvu

    nonisolated var fileExtension: String {
        rawValue
    }

    nonisolated var displayBadge: String {
        rawValue.uppercased()
    }

    nonisolated init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "pdf":
            self = .pdf
        case "epub":
            self = .epub
        case "djvu", "djv":
            self = .djvu
        default:
            return nil
        }
    }

    nonisolated init?(utType: UTType) {
        if utType.conforms(to: .pdf) {
            self = .pdf
        } else if utType.conforms(to: .epub) {
            self = .epub
        } else if utType.conforms(to: .djvu)
            || utType.identifier.lowercased().contains("djvu")
            || ["djvu", "djv"].contains(utType.preferredFilenameExtension?.lowercased() ?? "") {
            self = .djvu
        } else {
            return nil
        }
    }

    nonisolated init?(url: URL) {
        if let format = Self(fileExtension: url.pathExtension) {
            self = format
            return
        }
        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
           let format = Self(utType: contentType) {
            self = format
            return
        }
        return nil
    }
}

nonisolated struct ReadingShareEPUBLocation: Codable, Hashable, Sendable {
    let spineIndex: Int
    let progression: Double
    let fragment: String?
}

struct ReadingShareBookPart: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var pageIndex: Int
    var epubLocation: ReadingShareEPUBLocation?
    var isRead: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case pageIndex
        case epubLocation
        case isRead
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        pageIndex = max(0, try container.decode(Int.self, forKey: .pageIndex))
        epubLocation = try container.decodeIfPresent(ReadingShareEPUBLocation.self, forKey: .epubLocation)
        isRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
    }
}

struct ReadingShareBook: Codable, Hashable, Sendable {
    let fileName: String
    let format: ReadingShareBookFormat
    var lastReadPageIndex: Int?
    var lastReadEPUBLocation: ReadingShareEPUBLocation?
    var tableOfContentsPageIndex: Int?
    var tableOfContentsEPUBLocation: ReadingShareEPUBLocation?
    var notesPageIndex: Int?
    var notesEPUBLocation: ReadingShareEPUBLocation?
    var parts: [ReadingShareBookPart]
    var isRead: Bool

    private enum CodingKeys: String, CodingKey {
        case fileName
        case format
        case lastReadPageIndex
        case lastReadEPUBLocation
        case tableOfContentsPageIndex
        case tableOfContentsEPUBLocation
        case notesPageIndex
        case notesEPUBLocation
        case parts
        case isRead
    }

    nonisolated init(
        fileName: String,
        format: ReadingShareBookFormat,
        lastReadPageIndex: Int? = nil,
        lastReadEPUBLocation: ReadingShareEPUBLocation? = nil,
        tableOfContentsPageIndex: Int? = nil,
        tableOfContentsEPUBLocation: ReadingShareEPUBLocation? = nil,
        notesPageIndex: Int? = nil,
        notesEPUBLocation: ReadingShareEPUBLocation? = nil,
        parts: [ReadingShareBookPart] = [],
        isRead: Bool = false
    ) {
        self.fileName = fileName
        self.format = format
        self.lastReadPageIndex = lastReadPageIndex
        self.lastReadEPUBLocation = lastReadEPUBLocation
        self.tableOfContentsPageIndex = tableOfContentsPageIndex
        self.tableOfContentsEPUBLocation = tableOfContentsEPUBLocation
        self.notesPageIndex = notesPageIndex
        self.notesEPUBLocation = notesEPUBLocation
        self.parts = parts
        self.isRead = isRead
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fileName = try container.decode(String.self, forKey: .fileName)
        format = try container.decode(ReadingShareBookFormat.self, forKey: .format)
        lastReadPageIndex = try container.decodeIfPresent(Int.self, forKey: .lastReadPageIndex)
        lastReadEPUBLocation = try container.decodeIfPresent(ReadingShareEPUBLocation.self, forKey: .lastReadEPUBLocation)
        tableOfContentsPageIndex = try container.decodeIfPresent(Int.self, forKey: .tableOfContentsPageIndex)
        tableOfContentsEPUBLocation = try container.decodeIfPresent(ReadingShareEPUBLocation.self, forKey: .tableOfContentsEPUBLocation)
        notesPageIndex = try container.decodeIfPresent(Int.self, forKey: .notesPageIndex)
        notesEPUBLocation = try container.decodeIfPresent(ReadingShareEPUBLocation.self, forKey: .notesEPUBLocation)
        parts = try container.decodeIfPresent([ReadingShareBookPart].self, forKey: .parts) ?? []
        isRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
    }
}

struct ReadingShareNode: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var progress: Double
    var children: [ReadingShareNode]?
    var book: ReadingShareBook?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case progress
        case children
        case book
    }

    nonisolated init(
        id: String,
        title: String,
        progress: Double = 0,
        children: [ReadingShareNode]? = nil,
        book: ReadingShareBook? = nil
    ) {
        self.id = id
        self.title = title
        self.progress = progress
        self.children = children
        self.book = book
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        children = try container.decodeIfPresent([ReadingShareNode].self, forKey: .children)
        book = try container.decodeIfPresent(ReadingShareBook.self, forKey: .book)
    }

    nonisolated var isFolder: Bool {
        children != nil
    }

    nonisolated var recursiveBookCount: Int {
        if book != nil {
            return 1
        }
        guard let children else { return 0 }
        return children.reduce(0) { $0 + $1.recursiveBookCount }
    }
}

struct ReadingShareTab: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var systemImage: String
    var nodes: [ReadingShareNode]

    nonisolated init(
        id: String,
        title: String,
        systemImage: String = "book",
        nodes: [ReadingShareNode] = []
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.nodes = nodes
    }

    nonisolated static func defaultFallbackTabs() -> [ReadingShareTab] {
        [
            ReadingShareTab(
                id: "tab.philosophy",
                title: "Philosophy",
                systemImage: "book",
                nodes: [
                    ReadingShareNode(
                        id: "folder.ancient",
                        title: "Ancient",
                        progress: 0,
                        children: []
                    )
                ]
            )
        ]
    }
}

struct ReadingShareLibraryDocument: Codable, Equatable, Sendable {
    var tabs: [ReadingShareTab]

    nonisolated init(tabs: [ReadingShareTab]) {
        self.tabs = tabs
    }
}

struct ReadingShareFolderRow: Identifiable, Hashable {
    let id: String
    let title: String
    let depth: Int
    let bookCount: Int
}
