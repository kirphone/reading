import CoreGraphics
import SwiftUI
import UIKit

// MARK: - Saved EPUB Spread Overlay (Fallback TOC & Notes)

struct ReaderEPUBSavedTOCOverlay: View {
    private struct SpreadMarker: Equatable {
        let spineIndex: Int
        let localSpreadIndex: Int
    }

    let kind: ReaderSavedPageKind
    let package: ReaderEPUBPackage
    let pageMode: ReaderPageMode
    let fontSize: Int
    let onClose: () -> Void
    let onSaveCurrentLocation: (EPUBLocation) -> Void

    @State private var navigationCommand: ReaderEPUBNavigationCommand
    @State private var bridge = ReaderEPUBBridge()
    @State private var currentLocation: EPUBLocation
    @State private var currentSpreadMarker: SpreadMarker?
    @State private var savedSpreadMarker: SpreadMarker?

    private var isCurrentPageSaved: Bool {
        guard let savedSpreadMarker else { return true }
        return currentSpreadMarker == savedSpreadMarker
    }

    init(
        kind: ReaderSavedPageKind = .tableOfContents,
        package: ReaderEPUBPackage,
        initialLocation: EPUBLocation,
        pageMode: ReaderPageMode,
        fontSize: Int,
        onClose: @escaping () -> Void,
        onSaveCurrentLocation: @escaping (EPUBLocation) -> Void
    ) {
        self.kind = kind
        self.package = package
        self.pageMode = pageMode
        self.fontSize = fontSize
        self.onClose = onClose
        self.onSaveCurrentLocation = onSaveCurrentLocation
        self._navigationCommand = State(
            initialValue: ReaderEPUBNavigationCommand(
                location: initialLocation,
                preferredLocalSpread: nil
            )
        )
        self._currentLocation = State(initialValue: initialLocation)
    }

    var body: some View {
        ReaderSavedPageModal(
            kind: kind,
            isCurrentPageSaved: isCurrentPageSaved,
            onClose: onClose,
            onSaveCurrentPage: {
                savedSpreadMarker = currentSpreadMarker
                onSaveCurrentLocation(currentLocation)
            }
        ) {
            ReaderEPUBPagerRepresentable(
                package: package,
                navigationCommand: navigationCommand,
                pageMode: pageMode,
                fontSize: fontSize,
                isBackgroundVisible: false,
                bridge: bridge,
                onTapPage: { },
                onStartDragging: { },
                onPositionChanged: { spineIndex, localSpreadIndex, columnCount in
                    let spreadsInChapter = max(
                        1,
                        (max(1, columnCount) + pageMode.pagesPerSpread - 1) / pageMode.pagesPerSpread
                    )
                    let progression = spreadsInChapter > 1
                        ? min(max(Double(localSpreadIndex) / Double(spreadsInChapter - 1), 0), 1)
                        : 0
                    let marker = SpreadMarker(
                        spineIndex: spineIndex,
                        localSpreadIndex: localSpreadIndex
                    )
                    currentSpreadMarker = marker
                    currentLocation = EPUBLocation(
                        spineIndex: spineIndex,
                        progression: progression
                    )
                    if savedSpreadMarker == nil {
                        savedSpreadMarker = marker
                    }
                },
                onGeometryChanged: { _ in }
            )
        }
    }
}
