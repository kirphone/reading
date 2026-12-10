import SwiftUI
import UniformTypeIdentifiers

struct AddFolderSheet: View {
    let parentTitle: String?
    let onAdd: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var folderTitle = ""
    @FocusState private var isTitleFocused: Bool

    private var trimmedTitle: String {
        folderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                TextField("Folder Name", text: $folderTitle)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        submitIfValid()
                    }

                HStack(spacing: 12) {
                    Button {
                        submitIfValid()
                    } label: {
                        Text("Add")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(trimmedTitle.isEmpty)

                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle("New Folder")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                isTitleFocused = true
            }
        }
        .presentationDetents([.height(220)])
    }

    private func submitIfValid() {
        guard !trimmedTitle.isEmpty else { return }
        onAdd(trimmedTitle)
        dismiss()
    }
}

struct RenameSheet: View {
    let navigationTitle: String
    let placeholder: String
    let initialTitle: String
    let onRename: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @FocusState private var isTitleFocused: Bool

    init(
        navigationTitle: String,
        placeholder: String,
        initialTitle: String,
        onRename: @escaping (String) -> Void
    ) {
        self.navigationTitle = navigationTitle
        self.placeholder = placeholder
        self.initialTitle = initialTitle
        self.onRename = onRename
        _title = State(initialValue: initialTitle)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedTitle.isEmpty && trimmedTitle != initialTitle
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                TextField(placeholder, text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        submitIfValid()
                    }

                HStack(spacing: 12) {
                    Button {
                        submitIfValid()
                    } label: {
                        Text("Save")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(!canSave)

                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                isTitleFocused = true
            }
        }
        .presentationDetents([.height(220)])
    }

    private func submitIfValid() {
        guard canSave else { return }
        onRename(trimmedTitle)
        dismiss()
    }
}

struct AddBookSheet: View {
    let parentTitle: String?
    let onAdd: (String, StagedBookFile) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var bookTitle = ""
    @State private var stagedFile: StagedBookFile?
    @State private var isFileImporterPresented = false
    @State private var isStagingFile = false
    @State private var errorMessage: String?
    @State private var didSaveBook = false

    private var trimmedTitle: String {
        bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canAddBook: Bool {
        stagedFile != nil && !trimmedTitle.isEmpty && !isStagingFile
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                TextField("Book Title", text: $bookTitle)
                    .textFieldStyle(.roundedBorder)

                VStack(spacing: 8) {
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        if isStagingFile {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Choose File")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isStagingFile)

                    if let stagedFile {
                        Text(stagedFile.originalFileName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 12) {
                    Button {
                        addBook()
                    } label: {
                        Text("Add Book")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(!canAddBook)

                    Button {
                        cancel()
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle("Add Book")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: BookFormat.allowedContentTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileImportResult(result)
            }
            .onDisappear {
                if !didSaveBook {
                    ReadingLibraryStore.removeStagedFile(stagedFile)
                }
            }
        }
        .presentationDetents([.height(290)])
    }

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        errorMessage = nil

        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            isStagingFile = true

            Task {
                do {
                    let newlyStagedFile = try await ReadingLibraryStore.stagePickedFile(from: url)
                    ReadingLibraryStore.removeStagedFile(stagedFile)
                    stagedFile = newlyStagedFile
                    bookTitle = newlyStagedFile.suggestedTitle
                } catch {
                    errorMessage = error.localizedDescription
                }
                isStagingFile = false
            }

        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func addBook() {
        guard let stagedFile, !trimmedTitle.isEmpty else { return }
        errorMessage = nil

        do {
            try onAdd(trimmedTitle, stagedFile)
            didSaveBook = true
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cancel() {
        ReadingLibraryStore.removeStagedFile(stagedFile)
        stagedFile = nil
        dismiss()
    }
}

struct TabEditorSheet: View {
    let navigationTitle: String
    let confirmTitle: String
    let initialTitle: String
    let initialIcon: String
    let onSave: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var selectedIcon: String
    @FocusState private var isTitleFocused: Bool

    init(
        navigationTitle: String,
        confirmTitle: String,
        initialTitle: String = "",
        initialIcon: String = ReadingTabIconCatalog.defaultIcon,
        onSave: @escaping (String, String) -> Void
    ) {
        self.navigationTitle = navigationTitle
        self.confirmTitle = confirmTitle
        self.initialTitle = initialTitle
        self.initialIcon = initialIcon
        self.onSave = onSave
        _title = State(initialValue: initialTitle)
        _selectedIcon = State(initialValue: initialIcon)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !trimmedTitle.isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                TextField("Area Name (e.g. Physics, Psychology)", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTitleFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        submitIfValid()
                    }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Icon")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 46, maximum: 56), spacing: 10)],
                        spacing: 10
                    ) {
                        ForEach(ReadingTabIconCatalog.icons, id: \.self) { iconName in
                            let isSelected = iconName == selectedIcon
                            Button {
                                selectedIcon = iconName
                            } label: {
                                Image(systemName: iconName)
                                    .font(.system(size: 18, weight: .medium))
                                    .frame(width: 44, height: 44)
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(isSelected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(iconName)
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        submitIfValid()
                    } label: {
                        Text(confirmTitle)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .disabled(!canSubmit)

                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                isTitleFocused = true
            }
        }
        .presentationDetents([.height(380)])
    }

    private func submitIfValid() {
        guard canSubmit else { return }
        onSave(trimmedTitle, selectedIcon)
        dismiss()
    }
}

#Preview("Add Folder") {
    AddFolderSheet(parentTitle: nil) { _ in }
}

#Preview("Add Book") {
    AddBookSheet(parentTitle: nil) { _, _ in }
}

#Preview("New Reading Area") {
    TabEditorSheet(navigationTitle: "New Reading Area", confirmTitle: "Create") { _, _ in }
}
