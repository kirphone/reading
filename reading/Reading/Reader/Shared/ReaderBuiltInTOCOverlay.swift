import CoreGraphics
import Foundation
import SwiftUI
import UIKit

nonisolated struct ReaderOutlineItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let level: Int
    let pageIndex: Int?
    let epubLocation: EPUBLocation?

    init(
        id: String,
        title: String,
        level: Int,
        pageIndex: Int?,
        epubLocation: EPUBLocation? = nil
    ) {
        self.id = id
        self.title = title
        self.level = max(0, level)
        self.pageIndex = pageIndex
        self.epubLocation = epubLocation
    }
}

// MARK: - Shared Built-in Interactive Table of Contents Overlay

struct ReaderBuiltInTOCOverlay: View {
    let items: [ReaderOutlineItem]
    let activeItemID: String?
    let onSelectItem: (ReaderOutlineItem) -> Void
    let onClose: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let maxModalWidth = min(560, max(280, proxy.size.width - max(48, proxy.size.width * 0.11)))
            let modalHeight = max(240, proxy.size.height - max(48, proxy.size.height * 0.11))
            let modalShape = RoundedRectangle(cornerRadius: 24, style: .continuous)

            ZStack {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onClose()
                    }

                VStack(spacing: 0) {
                    ZStack {
                        Text("Contents")
                            .font(.headline)

                        HStack {
                            Button(action: onClose) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .accessibilityLabel("Close Table of Contents")

                            Spacer()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    Divider()

                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    let isActive = item.id == activeItemID
                                    let startPage = item.pageIndex.map { $0 + 1 }

                                    Button {
                                        onSelectItem(item)
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(item.title)
                                                .font(
                                                    item.level == 0
                                                        ? .body.weight(isActive ? .semibold : .regular)
                                                        : .subheadline.weight(isActive ? .semibold : .regular)
                                                )
                                                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)

                                            if let startPage {
                                                Text("\(startPage)")
                                                    .font(.subheadline)
                                                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                                    .monospacedDigit()
                                            }
                                        }
                                        .padding(.leading, 18 + CGFloat(min(item.level, 4)) * 18)
                                        .padding(.trailing, 18)
                                        .padding(.vertical, 12)
                                        .background(isActive ? Color.accentColor.opacity(0.08) : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)

                                    if index < items.count - 1 {
                                        Divider()
                                            .padding(.leading, 18 + CGFloat(min(item.level, 4)) * 18)
                                    }
                                }
                            }
                        }
                        .onAppear {
                            if let activeItemID {
                                scrollProxy.scrollTo(activeItemID, anchor: .center)
                            }
                        }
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
}
