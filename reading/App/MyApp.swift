import SwiftUI

@main struct MyApp: App {
    @State private var backgroundStore = AppBackgroundStore()
    @State private var libraryStore = ReadingLibraryStore()

    init() {
        // Purge legacy full-res PDF page files and enforce the global preview cache budget.
        ReaderPDFDiskCache.runStartupMaintenance()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(backgroundStore)
                .environment(libraryStore)
        }
    }
}
