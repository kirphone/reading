import CoreGraphics
import Foundation
import SwiftUI
import UIKit

// MARK: - Shared Import Book Parts from Built-in TOC Overlay

struct ReaderImportPartsOverlay: View {
    let onCreateParts: ([ReadingLibraryStore.BookPartImportSpec]) -> Void
    let onCancel: () -> Void

    @State private var draftItems: [ReaderOutlineItem]
    @State private var renamingItem: ReaderOutlineItem?

    init(
        items: [ReaderOutlineItem],
        onCreateParts: @escaping ([ReadingLibraryStore.BookPartImportSpec]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onCreateParts = onCreateParts
        self.onCancel = onCancel
        let filteredItems = items.filter { item in
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmedTitle.isEmpty && (item.pageIndex != nil || item.epubLocation != nil)
        }
        self._draftItems = State(initialValue: filteredItems)
    }

    var body: some View {
        GeometryReader { proxy in
            let maxModalWidth = min(580, max(300, proxy.size.width - max(40, proxy.size.width * 0.1)))
            let modalHeight = max(280, proxy.size.height - max(48, proxy.size.height * 0.11))
            let modalShape = RoundedRectangle(cornerRadius: 24, style: .continuous)

            ZStack {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onCancel()
                    }

                VStack(spacing: 0) {
                    ZStack {
                        VStack(spacing: 2) {
                            Text("Parts from Contents")
                                .font(.headline)

                            Text("Swipe left to remove unwanted entries")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack {
                            Button(action: onCancel) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .accessibilityLabel("Close")

                            Spacer()

                            if !draftItems.isEmpty {
                                Text("\(draftItems.count)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .padding(.trailing, 4)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    Divider()

                    if draftItems.isEmpty {
                        ContentUnavailableView(
                            "No Parts to Create",
                            systemImage: "list.bullet.rectangle",
                            description: Text("All table of contents entries were removed.")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            ForEach(draftItems) { item in
                                let startPage = item.pageIndex.map { $0 + 1 }
                                let hasNestedItems = nestedRange(forItemID: item.id) != nil

                                HStack(spacing: 12) {
                                    Text(item.title)
                                        .font(item.level == 0 ? .body : .subheadline)
                                        .foregroundStyle(Color.primary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    if let startPage {
                                        Text("\(startPage)")
                                            .font(.subheadline)
                                            .foregroundStyle(Color.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                .contentShape(Rectangle())
                                .listRowBackground(Color.clear)
                                .listRowInsets(
                                    EdgeInsets(
                                        top: 11,
                                        leading: 18 + CGFloat(min(item.level, 4)) * 18,
                                        bottom: 11,
                                        trailing: 18
                                    )
                                )
                                .contextMenu {
                                    Button {
                                        renamingItem = item
                                    } label: {
                                        Label("Rename", systemImage: "pencil")
                                    }
                                }
                                .accessibilityAction(named: "Rename") {
                                    renamingItem = item
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        deleteItemAndNested(id: item.id)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }

                                    if hasNestedItems {
                                        Button {
                                            deleteNestedItems(for: item.id)
                                        } label: {
                                            Label("Delete Subitems", systemImage: "text.badge.minus")
                                        }
                                        .tint(.orange)
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }

                    Divider()

                    HStack(spacing: 12) {
                        Button(action: onCancel) {
                            Text("Cancel")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)

                        Button(action: commitParts) {
                            Text("Create Parts")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .controlSize(.large)
                        .disabled(draftItems.isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .frame(width: maxModalWidth, height: modalHeight)
                .background(Color(uiColor: .systemGroupedBackground))
                .clipShape(modalShape)
                .overlay {
                    modalShape
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.3), radius: 28, x: 0, y: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $renamingItem) { item in
            RenameSheet(
                navigationTitle: "Rename Part",
                placeholder: "Part Title",
                initialTitle: item.title
            ) { newTitle in
                renameItem(id: item.id, to: newTitle)
            }
        }
    }

    private func renameItem(id: String, to newTitle: String) {
        let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let index = draftItems.firstIndex(where: { $0.id == id }) else {
            return
        }
        let existing = draftItems[index]
        draftItems[index] = ReaderOutlineItem(
            id: existing.id,
            title: trimmedTitle,
            level: existing.level,
            pageIndex: existing.pageIndex,
            epubLocation: existing.epubLocation
        )
    }

    private func nestedRange(forItemID id: String) -> Range<Int>? {
        guard let index = draftItems.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let parentLevel = draftItems[index].level
        var endIndex = index + 1
        while endIndex < draftItems.count && draftItems[endIndex].level > parentLevel {
            endIndex += 1
        }
        guard endIndex > index + 1 else { return nil }
        return (index + 1)..<endIndex
    }

    private func deleteItemAndNested(id: String) {
        guard let index = draftItems.firstIndex(where: { $0.id == id }) else {
            return
        }
        let endIndex = nestedRange(forItemID: id)?.upperBound ?? (index + 1)
        withAnimation(.easeInOut(duration: 0.2)) {
            draftItems.removeSubrange(index..<endIndex)
        }
    }

    private func deleteNestedItems(for id: String) {
        guard let range = nestedRange(forItemID: id) else {
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            draftItems.removeSubrange(range)
        }
    }

    private func commitParts() {
        let specs: [ReadingLibraryStore.BookPartImportSpec] = draftItems.compactMap { item in
            let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else { return nil }
            let resolvedPageIndex = max(0, item.pageIndex ?? 0)
            return ReadingLibraryStore.BookPartImportSpec(
                title: trimmedTitle,
                pageIndex: resolvedPageIndex,
                epubLocation: item.epubLocation
            )
        }
        guard !specs.isEmpty else { return }
        onCreateParts(specs)
    }
}
