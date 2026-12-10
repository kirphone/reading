import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class LibraryExpansionStore {
    private let userDefaults: UserDefaults?
    private let storageKey: String
    private(set) var expandedIDs: Set<String>

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = "reading.expandedFolderIDs"
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        let savedIDs = userDefaults.stringArray(forKey: storageKey) ?? []
        self.expandedIDs = Set(savedIDs)
    }

    /// Creates an in-memory store for previews and tests without touching UserDefaults.
    init(previewExpandedIDs: Set<String>) {
        self.userDefaults = nil
        self.storageKey = ""
        self.expandedIDs = previewExpandedIDs
    }

    func isExpanded(_ id: String) -> Bool {
        expandedIDs.contains(id)
    }

    func setExpanded(_ isExpanded: Bool, for id: String, ancestorIDs: [String] = []) {
        if isExpanded {
            expandedIDs.insert(id)
            for ancestorID in ancestorIDs {
                expandedIDs.insert(ancestorID)
            }
        } else {
            expandedIDs.remove(id)
        }
        persist()
    }

    func binding(for id: String, ancestorIDs: [String] = []) -> Binding<Bool> {
        Binding(
            get: { self.isExpanded(id) },
            set: { self.setExpanded($0, for: id, ancestorIDs: ancestorIDs) }
        )
    }

    private func persist() {
        guard let userDefaults else { return }
        userDefaults.set(Array(expandedIDs).sorted(), forKey: storageKey)
    }
}
