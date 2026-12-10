import Foundation
import UniformTypeIdentifiers

extension UTType {
    nonisolated static let djvu = UTType(importedAs: "com.lizardtech.djvu", conformingTo: .data)
}

enum ReadingLibrarySharedStorage {
    nonisolated static let appGroupIdentifier = AppGroupSharedStorage.appGroupIdentifier
    nonisolated static let libraryDirectoryName = "ReadingLibrary"
    nonisolated static let booksDirectoryName = "Books"
    nonisolated static let coversDirectoryName = "Covers"
    nonisolated static let libraryFileName = "library.json"
    nonisolated static let darwinNotificationName = "com.kirphone.reading.libraryDidChange"

    nonisolated static func defaultBaseDirectoryURL() -> URL? {
        AppGroupSharedStorage.defaultDirectoryURL(named: libraryDirectoryName)
    }

    nonisolated static func postCrossProcessLibraryChangedNotification() {
        AppGroupSharedStorage.postDarwinNotification(named: darwinNotificationName)
    }
}

nonisolated enum BookFormat: String, Codable, Hashable, Sendable {
    case pdf
    case epub
    case djvu

    var fileExtension: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .pdf: "PDF"
        case .epub: "EPUB"
        case .djvu: "DjVu"
        }
    }

    var isFixedPageFormat: Bool {
        switch self {
        case .pdf, .djvu: true
        case .epub: false
        }
    }

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.pdf, .epub, .djvu]
        for ext in ["djvu", "djv"] {
            if let extType = UTType(filenameExtension: ext), !types.contains(extType) {
                types.append(extType)
            }
        }
        return types
    }

    init?(fileExtension: String) {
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

    init?(url: URL) {
        if let format = Self(fileExtension: url.pathExtension) {
            self = format
            return
        }

        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            if contentType.conforms(to: .pdf) {
                self = .pdf
                return
            }
            if contentType.conforms(to: .epub) {
                self = .epub
                return
            }
            if contentType.conforms(to: .djvu)
                || contentType.identifier.lowercased().contains("djvu")
                || ["djvu", "djv"].contains(contentType.preferredFilenameExtension?.lowercased() ?? "") {
                self = .djvu
                return
            }
        }

        return nil
    }
}

nonisolated struct EPUBLocation: Codable, Hashable, Sendable, Comparable {
    let spineIndex: Int
    let progression: Double
    let fragment: String?

    init(spineIndex: Int, progression: Double = 0, fragment: String? = nil) {
        self.spineIndex = max(0, spineIndex)
        self.progression = min(max(progression, 0), 1)
        if let fragment, !fragment.isEmpty {
            self.fragment = fragment
        } else {
            self.fragment = nil
        }
    }

    static func < (lhs: EPUBLocation, rhs: EPUBLocation) -> Bool {
        if lhs.spineIndex != rhs.spineIndex {
            return lhs.spineIndex < rhs.spineIndex
        }
        return lhs.progression < rhs.progression - 0.0001
    }
}

struct BookPart: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var pageIndex: Int
    var epubLocation: EPUBLocation?
    var isRead: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case pageIndex
        case epubLocation
        case isRead
    }

    init(
        id: String = "part.\(UUID().uuidString)",
        title: String,
        pageIndex: Int,
        epubLocation: EPUBLocation? = nil,
        isRead: Bool = false
    ) {
        self.id = id
        self.title = title
        self.pageIndex = max(0, pageIndex)
        self.epubLocation = epubLocation
        self.isRead = isRead
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        pageIndex = max(0, try container.decode(Int.self, forKey: .pageIndex))
        epubLocation = try container.decodeIfPresent(EPUBLocation.self, forKey: .epubLocation)
        isRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
    }
}

struct Book: Codable, Hashable, Sendable {
    let fileName: String
    let format: BookFormat
    var lastReadPageIndex: Int?
    var lastReadEPUBLocation: EPUBLocation?
    var tableOfContentsPageIndex: Int?
    var tableOfContentsEPUBLocation: EPUBLocation?
    var notesPageIndex: Int?
    var notesEPUBLocation: EPUBLocation?
    var parts: [BookPart]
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

    init(
        fileName: String,
        format: BookFormat,
        lastReadPageIndex: Int? = nil,
        lastReadEPUBLocation: EPUBLocation? = nil,
        tableOfContentsPageIndex: Int? = nil,
        tableOfContentsEPUBLocation: EPUBLocation? = nil,
        notesPageIndex: Int? = nil,
        notesEPUBLocation: EPUBLocation? = nil,
        parts: [BookPart] = [],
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

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fileName = try container.decode(String.self, forKey: .fileName)
        format = try container.decode(BookFormat.self, forKey: .format)
        lastReadPageIndex = try container.decodeIfPresent(Int.self, forKey: .lastReadPageIndex)
        lastReadEPUBLocation = try container.decodeIfPresent(EPUBLocation.self, forKey: .lastReadEPUBLocation)
        tableOfContentsPageIndex = try container.decodeIfPresent(Int.self, forKey: .tableOfContentsPageIndex)
        tableOfContentsEPUBLocation = try container.decodeIfPresent(EPUBLocation.self, forKey: .tableOfContentsEPUBLocation)
        notesPageIndex = try container.decodeIfPresent(Int.self, forKey: .notesPageIndex)
        notesEPUBLocation = try container.decodeIfPresent(EPUBLocation.self, forKey: .notesEPUBLocation)
        parts = try container.decodeIfPresent([BookPart].self, forKey: .parts) ?? []
        isRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
    }

    var sortedParts: [BookPart] {
        parts.sorted { lhs, rhs in
            if format == .epub, let lhsLoc = lhs.epubLocation, let rhsLoc = rhs.epubLocation {
                if lhsLoc.spineIndex != rhsLoc.spineIndex {
                    return lhsLoc.spineIndex < rhsLoc.spineIndex
                }
                if abs(lhsLoc.progression - rhsLoc.progression) > 0.0001 {
                    return lhsLoc.progression < rhsLoc.progression
                }
            }
            if lhs.pageIndex != rhs.pageIndex {
                return lhs.pageIndex < rhs.pageIndex
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// Fraction in `0...1`: ratio of read parts when parts exist, otherwise `1` if marked read.
    var readingProgress: Double {
        if !parts.isEmpty {
            let readCount = parts.reduce(into: 0) { count, part in
                if part.isRead {
                    count += 1
                }
            }
            return Double(readCount) / Double(parts.count)
        }
        return isRead ? 1.0 : 0.0
    }
}

struct LibraryNode: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var progress: Double
    var children: [LibraryNode]?
    var book: Book?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case progress
        case children
        case book
    }

    init(
        id: String,
        title: String,
        progress: Double = 0,
        children: [LibraryNode]? = nil,
        book: Book? = nil
    ) {
        self.id = id
        self.title = title
        self.progress = progress
        self.children = children
        self.book = book
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        progress = try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        children = try container.decodeIfPresent([LibraryNode].self, forKey: .children)
        book = try container.decodeIfPresent(Book.self, forKey: .book)
    }

    var isFolder: Bool {
        children != nil
    }

    var hasBookParts: Bool {
        !(book?.parts.isEmpty ?? true)
    }

    var sortedBookParts: [BookPart] {
        book?.sortedParts ?? []
    }

    /// Dynamic reading progress in `0...1`: for a book, its `readingProgress`;
    /// for a folder, the average `readingProgress` across all books inside it recursively.
    var computedProgress: Double {
        if let book {
            return book.readingProgress
        }
        let stats = bookProgressSummary
        guard stats.count > 0 else { return 0 }
        return stats.totalProgress / Double(stats.count)
    }

    private var bookProgressSummary: (totalProgress: Double, count: Int) {
        if let book {
            return (book.readingProgress, 1)
        }
        guard let children else { return (0, 0) }
        var total: Double = 0
        var count = 0
        for child in children {
            let childStats = child.bookProgressSummary
            total += childStats.totalProgress
            count += childStats.count
        }
        return (total, count)
    }

    var canDelete: Bool {
        guard let children else { return true }
        return children.isEmpty
    }
}

enum LibraryDropPlacement: Equatable, Hashable, Sendable {
    case before(targetID: String)
    case after(targetID: String)
    case intoFolder(folderID: String)

    var targetNodeID: String {
        switch self {
        case .before(let targetID), .after(let targetID):
            targetID
        case .intoFolder(let folderID):
            folderID
        }
    }
}

struct ReadingTab: Identifiable, Hashable, Codable, Sendable {
    let id: String
    var title: String
    var systemImage: String
    var nodes: [LibraryNode]

    init(
        id: String = "tab.\(UUID().uuidString)",
        title: String,
        systemImage: String = "book",
        nodes: [LibraryNode] = []
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.nodes = nodes
    }
}

struct ReadingLibraryDocument: Codable, Equatable, Sendable {
    var tabs: [ReadingTab]

    init(tabs: [ReadingTab]) {
        self.tabs = tabs
    }
}

enum ReadingTabIconCatalog {
    nonisolated static let defaultIcon = "book"

    nonisolated static let icons: [String] = [
        "book",
        "books.vertical",
        "text.book.closed",
        "scroll",
        "atom",
        "brain.head.profile",
        "function",
        "globe.europe.africa",
        "building.columns",
        "lightbulb",
        "graduationcap",
        "laptopcomputer",
        "leaf",
        "music.note",
        "paintpalette",
        "sparkles"
    ]
}

enum ReadingCatalog {
    nonisolated static let defaultPhilosophyTabID = "tab.philosophy"
    nonisolated static let defaultAncientFolderID = "folder.ancient"
    nonisolated static let welcomeBookNodeID = "book.welcome"
    nonisolated static let welcomeBookFileName = "welcome.pdf"

    static func makeDefaultTabs() -> [ReadingTab] {
        [
            ReadingTab(
                id: defaultPhilosophyTabID,
                title: "Philosophy",
                systemImage: "book",
                nodes: [
                    LibraryNode(
                        id: defaultAncientFolderID,
                        title: "Ancient",
                        progress: 0,
                        children: [
                            LibraryNode(
                                id: welcomeBookNodeID,
                                title: "Welcome",
                                progress: 0,
                                children: nil,
                                book: Book(
                                    fileName: welcomeBookFileName,
                                    format: .pdf
                                )
                            )
                        ]
                    )
                ]
            )
        ]
    }
}
