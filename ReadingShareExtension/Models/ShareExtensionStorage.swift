import CoreFoundation
import Foundation

enum ReadingShareStorage {
    static let appGroupIdentifier = "group.com.kirphone.reading"
    static let libraryDirectoryName = "ReadingLibrary"
    static let booksDirectoryName = "Books"
    static let coversDirectoryName = "Covers"
    static let libraryFileName = "library.json"
    static let darwinNotificationName = "com.kirphone.reading.libraryDidChange"
    static let lastSelectedTabKey = "reading.share.lastSelectedTabID"
    static let lastSelectedFolderKey = "reading.share.lastSelectedFolderID"

    static func baseDirectoryURL() -> URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        )?.appending(path: libraryDirectoryName, directoryHint: .isDirectory)
    }

    static func sharedDefaults() -> UserDefaults? {
        UserDefaults(suiteName: appGroupIdentifier)
    }

    static func postLibraryChangedNotification() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(darwinNotificationName as CFString),
            nil,
            nil,
            true
        )
    }
}
