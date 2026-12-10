import SwiftUI

private struct AppSettingsPresentationSizing: PresentationSizing {
    func proposedSize(
        for root: PresentationSizingRoot,
        context: PresentationSizingContext
    ) -> ProposedViewSize {
        ProposedViewSize(width: 480, height: 520)
    }
}

struct AppSettingsSheet: View {
    @Environment(ReadingLibraryStore.self) private var libraryStore
    @Environment(AppBackgroundStore.self) private var backgroundStore
    @Environment(\.dismiss) private var dismiss

    @State private var editingTab: ReadingTab?
    @State private var isAddTabPresented = false
    @State private var pendingDeleteTab: ReadingTab?
    @State private var isClearingCaches = false
    @State private var didClearCaches = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(libraryStore.tabs) { tab in
                        HStack(spacing: 12) {
                            Image(systemName: tab.systemImage)
                                .font(.body)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)

                            Text(tab.title)
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            Button {
                                editingTab = tab
                            } label: {
                                Image(systemName: "pencil")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Edit \(tab.title)")
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if libraryStore.tabs.count > 1 {
                                Button(role: .destructive) {
                                    pendingDeleteTab = tab
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .onMove { offsets, destination in
                        libraryStore.moveTabs(fromOffsets: offsets, toOffset: destination)
                    }

                    Button {
                        isAddTabPresented = true
                    } label: {
                        Label("New Reading Area", systemImage: "plus")
                    }
                } header: {
                    Text("Reading Areas")
                } footer: {
                    Text("Drag to reorder tabs. Deleting a reading area removes all folders and books inside it.")
                }

                Section {
                    Button(role: .destructive) {
                        clearCaches()
                    } label: {
                        HStack {
                            Text("Clear Reader Cache")
                            Spacer()
                            if isClearingCaches {
                                ProgressView()
                                    .controlSize(.small)
                            } else if didClearCaches {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .disabled(isClearingCaches)
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Clears rendered PDF, DjVu, and EPUB page caches. Your books and reading progress are kept intact.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }
            }
            .sheet(item: $editingTab) { tab in
                TabEditorSheet(
                    navigationTitle: "Edit Reading Area",
                    confirmTitle: "Save",
                    initialTitle: tab.title,
                    initialIcon: tab.systemImage
                ) { updatedTitle, updatedIcon in
                    libraryStore.updateTab(id: tab.id, title: updatedTitle, systemImage: updatedIcon)
                }
            }
            .sheet(isPresented: $isAddTabPresented) {
                TabEditorSheet(
                    navigationTitle: "New Reading Area",
                    confirmTitle: "Create"
                ) { title, iconName in
                    libraryStore.addTab(title: title, systemImage: iconName)
                }
            }
            .alert(
                "Delete Reading Area?",
                isPresented: Binding(
                    get: { pendingDeleteTab != nil },
                    set: { isPresented in
                        if !isPresented {
                            pendingDeleteTab = nil
                        }
                    }
                ),
                presenting: pendingDeleteTab
            ) { tab in
                Button("Delete", role: .destructive) {
                    let removedBookIDs = libraryStore.deleteTab(id: tab.id)
                    for bookID in removedBookIDs {
                        backgroundStore.clearAllBackgrounds(forBookID: bookID)
                    }
                    pendingDeleteTab = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteTab = nil
                }
            } message: { tab in
                Text("This will permanently delete “\(tab.title)” and all folders and books inside it.")
            }
        }
        .presentationSizing(AppSettingsPresentationSizing())
    }

    private func clearCaches() {
        guard !isClearingCaches else { return }
        isClearingCaches = true
        didClearCaches = false
        Task {
            await ReadingLibraryStore.clearReaderDiskCaches()
            isClearingCaches = false
            didClearCaches = true
        }
    }
}

#Preview {
    AppSettingsSheet()
        .environment(AppBackgroundStore(previewBookImage: nil))
        .environment(ReadingLibraryStore(previewTabs: ReadingCatalog.makeDefaultTabs()))
}
