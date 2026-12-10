import SwiftUI

struct ShareExtensionRootView: View {
    @Bindable var viewModel: BookShareViewModel
    let onComplete: () -> Void
    let onCancel: () -> Void

    @State private var isNewFolderAlertPresented = false
    @State private var newFolderTitle = ""

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.isLoadingAttachments {
                    loadingStateView
                } else if !viewModel.hasSupportedAttachments {
                    unsupportedStateView
                } else {
                    mainContentView
                }
            }
            .navigationTitle(viewModel.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                    }
                    .disabled(viewModel.isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    if viewModel.isSaving {
                        ProgressView()
                    } else if viewModel.hasSupportedAttachments {
                        Button("Add") {
                            Task {
                                let didSave = await viewModel.saveBooksToSelection()
                                if didSave {
                                    onComplete()
                                }
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(!viewModel.canSubmit)
                    }
                }
            }
            .alert("New Folder", isPresented: $isNewFolderAlertPresented) {
                TextField("Folder Name", text: $newFolderTitle)
                Button("Create") {
                    let title = newFolderTitle
                    newFolderTitle = ""
                    viewModel.createFolder(title: title)
                }
                Button("Cancel", role: .cancel) {
                    newFolderTitle = ""
                }
            } message: {
                if let folderTitle = viewModel.selectedFolderTitle {
                    Text("Will be created inside “\(folderTitle)”.")
                } else if let tabTitle = viewModel.selectedTab?.title {
                    Text("Will be created at the root of “\(tabTitle)”.")
                } else {
                    Text("Will be created at the root of the library.")
                }
            }
        }
    }

    private var loadingStateView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Preparing books…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unsupportedStateView: some View {
        ContentUnavailableView(
            "No Supported Books",
            systemImage: "book.closed",
            description: Text("Share PDF, EPUB, or DjVu files to add them to Reading.")
        )
    }

    private var mainContentView: some View {
        VStack(spacing: 0) {
            if let errorMessage = viewModel.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.red.opacity(0.08))
            }

            if viewModel.isSaving && viewModel.bookAttachments.count > 1 {
                VStack(spacing: 6) {
                    ProgressView(
                        value: Double(viewModel.savedProgressCount),
                        total: Double(max(1, viewModel.bookAttachments.count))
                    )
                    Text("Adding \(viewModel.savedProgressCount) of \(viewModel.bookAttachments.count)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            ShareBooksDestinationSection(
                viewModel: viewModel,
                onRequestNewFolder: {
                    newFolderTitle = ""
                    isNewFolderAlertPresented = true
                }
            )
        }
    }
}
