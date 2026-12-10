import CoreGraphics
import Foundation
import SwiftUI
import UIKit

// MARK: - Shared Book Parts List Overlay

struct ReaderPartsListOverlay: View {
    let parts: [BookPart]
    let activePartID: String?
    let canImportFromTableOfContents: Bool
    var pageNumberForPart: (BookPart) -> Int = { $0.pageIndex + 1 }
    let onSelectPart: (BookPart) -> Void
    let onImportFromTableOfContents: () -> Void
    let onClose: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let maxModalWidth = min(560, max(280, proxy.size.width - max(48, proxy.size.width * 0.11)))
            let modalHeight = max(240, proxy.size.height - max(48, proxy.size.height * 0.11))
            let modalShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
            let showsLabeledImportButton = maxModalWidth >= 380

            ZStack {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onClose()
                    }

                VStack(spacing: 0) {
                    ZStack {
                        Text("Parts")
                            .font(.headline)

                        HStack {
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .accessibilityLabel("Close Parts List")

                            Spacer()

                            if canImportFromTableOfContents {
                                importHeaderButton(showsLabel: showsLabeledImportButton)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    Divider()

                    if parts.isEmpty {
                        emptyPartsView
                    } else {
                        partsListView
                    }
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
    }

    @ViewBuilder
    private func importHeaderButton(showsLabel: Bool) -> some View {
        if showsLabel {
            Button(action: onImportFromTableOfContents) {
                Label("From Contents", systemImage: "text.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .accessibilityLabel("Create Parts from Table of Contents")
        } else {
            Button(action: onImportFromTableOfContents) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Create Parts from Table of Contents")
        }
    }

    private var emptyPartsView: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "No Parts",
                systemImage: "bookmark",
                description: Text(
                    canImportFromTableOfContents
                        ? "Add parts manually or import them from the built-in table of contents."
                        : "Add parts using the “+” button in the top bar."
                )
            )
            .fixedSize(horizontal: false, vertical: true)

            if canImportFromTableOfContents {
                Button(action: onImportFromTableOfContents) {
                    Label("Create Parts from Table of Contents", systemImage: "text.badge.plus")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .controlSize(.large)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var partsListView: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        let isActive = part.id == activePartID
                        let pageNumber = max(1, pageNumberForPart(part))

                        Button {
                            onSelectPart(part)
                        } label: {
                            HStack(spacing: 12) {
                                HStack(spacing: 6) {
                                    Text(part.title)
                                        .font(.body.weight(isActive ? .semibold : .regular))
                                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                                        .multilineTextAlignment(.leading)

                                    if part.isRead {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(.green)
                                            .accessibilityLabel("Read")
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text("\(pageNumber)")
                                    .font(.subheadline)
                                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(isActive ? Color.accentColor.opacity(0.08) : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(part.id)

                        if index < parts.count - 1 {
                            Divider()
                                .padding(.leading, 18)
                        }
                    }
                }
            }
            .onAppear {
                if let activePartID {
                    scrollProxy.scrollTo(activePartID, anchor: .center)
                }
            }
        }
    }
}
