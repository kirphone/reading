import SwiftUI

struct ContentView: View {
    @Environment(ReadingLibraryStore.self) private var libraryStore
    @AppStorage("reading.selectedTabID") private var selectedTabID: String = ReadingCatalog.defaultPhilosophyTabID
    @State private var isAddTabPresented = false
    @State private var isSettingsPresented = false

    var body: some View {
        TabView(selection: $selectedTabID) {
            ForEach(libraryStore.tabs) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab.id) {
                    LibraryView(
                        tabID: tab.id,
                        onAddTab: {
                            isAddTabPresented = true
                        },
                        onOpenSettings: {
                            isSettingsPresented = true
                        }
                    )
                }
            }
        }
        .onAppear {
            syncSelectedTabIfNeeded()
        }
        .onChange(of: libraryStore.tabs.map(\.id)) { _, _ in
            syncSelectedTabIfNeeded()
        }
        .sheet(isPresented: $isAddTabPresented) {
            TabEditorSheet(
                navigationTitle: "New Reading Area",
                confirmTitle: "Create"
            ) { title, iconName in
                if let createdTab = libraryStore.addTab(title: title, systemImage: iconName) {
                    selectedTabID = createdTab.id
                }
            }
        }
        .sheet(isPresented: $isSettingsPresented) {
            AppSettingsSheet()
        }
    }

    private func syncSelectedTabIfNeeded() {
        if !libraryStore.tabs.contains(where: { $0.id == selectedTabID }),
           let firstTabID = libraryStore.tabs.first?.id {
            selectedTabID = firstTabID
        }
    }
}

#Preview {
    ContentView()
        .environment(AppBackgroundStore(previewBookImage: nil))
        .environment(ReadingLibraryStore(previewTabs: ReadingCatalog.makeDefaultTabs()))
}
