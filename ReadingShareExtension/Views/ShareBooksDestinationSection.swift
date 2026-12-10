import SwiftUI

struct ShareBooksDestinationSection: View {
    @Bindable var viewModel: BookShareViewModel
    let onRequestNewFolder: () -> Void

    var body: some View {
        List {
            Section {
                bookHeaderCard
                if viewModel.bookAttachments.count == 1 {
                    TextField("Book Title", text: $viewModel.bookTitle)
                        .textInputAutocapitalization(.sentences)
                }
            } header: {
                Text(viewModel.bookAttachments.count > 1 ? "Books" : "Book")
            }

            if viewModel.tabs.count > 1 {
                Section("Reading Area") {
                    ForEach(viewModel.tabs) { tab in
                        Button {
                            viewModel.selectTab(tab.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: tab.systemImage)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 22)
                                Text(tab.title)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if viewModel.selectedTabID == tab.id {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section {
                Button {
                    viewModel.selectedFolderID = nil
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: viewModel.selectedTab?.systemImage ?? "book")
                            .foregroundStyle(.secondary)
                        Text("Root of \(viewModel.selectedTab?.title ?? "Reading")")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if viewModel.selectedFolderID == nil {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ForEach(viewModel.folderRows) { row in
                    Button {
                        viewModel.selectedFolderID = row.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.tint)
                            Text(row.title)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if row.bookCount > 0 {
                                Text("\(row.bookCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if viewModel.selectedFolderID == row.id {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.leading, CGFloat(row.depth) * 16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    onRequestNewFolder()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
            } header: {
                Text("Folder")
            }
        }
        .listStyle(.insetGrouped)
    }

    private var bookHeaderCard: some View {
        HStack(spacing: 14) {
            Group {
                if let preview = viewModel.bookPreviewThumbnail {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                        Image(systemName: "book.closed.fill")
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .frame(width: 44, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.bookAttachmentsSummary)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)

                if let firstFormat = viewModel.bookAttachments.first?.format,
                   viewModel.bookAttachments.count == 1 {
                    Text(firstFormat.displayBadge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}
