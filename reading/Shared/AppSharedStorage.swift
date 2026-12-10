import Foundation
import UIKit

enum AppGroupSharedStorage {
    nonisolated static let appGroupIdentifier = "group.com.kirphone.reading"

    nonisolated static func defaultDirectoryURL(named directoryName: String) -> URL? {
        if let groupContainerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) {
            return groupContainerURL.appending(path: directoryName, directoryHint: .isDirectory)
        }
        if let appSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            return appSupportURL.appending(path: directoryName, directoryHint: .isDirectory)
        }
        return nil
    }

    nonisolated static func postDarwinNotification(named notificationName: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(notificationName as CFString),
            nil,
            nil,
            true
        )
    }
}

/// Observes a cross-process Darwin notification and app foreground transitions,
/// invoking `onChange` on the main actor whenever an external process may have updated disk storage.
@MainActor
final class CrossProcessLibraryObserver {
    private var darwinObserverToken: UnsafeMutableRawPointer?
    private var foregroundTask: Task<Void, Never>?
    private let onChange: @MainActor () -> Void

    init(darwinNotificationName: String, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange

        let pointer = Unmanaged.passUnretained(self).toOpaque()
        darwinObserverToken = pointer
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            pointer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let instance = Unmanaged<CrossProcessLibraryObserver>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    instance.onChange()
                }
            },
            darwinNotificationName as CFString,
            nil,
            .deliverImmediately
        )

        foregroundTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.willEnterForegroundNotification
            ) {
                guard !Task.isCancelled, let self else { break }
                self.onChange()
            }
        }
    }

    deinit {
        if let token = darwinObserverToken {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterRemoveEveryObserver(center, token)
        }
        foregroundTask?.cancel()
    }
}
