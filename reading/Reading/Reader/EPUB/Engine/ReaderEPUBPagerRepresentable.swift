import Foundation
import SwiftUI
import UIKit

// MARK: - SwiftUI Bridge

struct ReaderEPUBNavigationCommand: Equatable {
    let id = UUID()
    let location: EPUBLocation
    let preferredLocalSpread: Int?
}

@MainActor
final class ReaderEPUBBridge {
    weak var pagerController: ReaderEPUBPagerController?

    func snapshotHalfPage(isRightPage: Bool) async -> UIImage? {
        await pagerController?.snapshotActiveHalfPage(isRightPage: isRightPage)
    }

    func currentPartLocation(isRightPage: Bool) -> EPUBLocation? {
        pagerController?.currentPartLocation(isRightPage: isRightPage)
    }

    func beginScrubbing(target: ReaderEPUBScrubTarget) {
        pagerController?.beginScrubbing(target: target)
    }

    func updateScrubTarget(_ target: ReaderEPUBScrubTarget) {
        pagerController?.updateScrubTarget(target)
    }

    func endScrubbing(commitTarget: ReaderEPUBScrubTarget) -> Bool {
        pagerController?.endScrubbing(commitTarget: commitTarget) ?? false
    }

    func cancelScrubbing() {
        pagerController?.cancelScrubbing()
    }
}

struct ReaderEPUBPagerRepresentable: UIViewControllerRepresentable {
    let package: ReaderEPUBPackage
    let navigationCommand: ReaderEPUBNavigationCommand
    var pageMode: ReaderPageMode = .twoPage
    let fontSize: Int
    let isBackgroundVisible: Bool
    let bridge: ReaderEPUBBridge
    let onTapPage: () -> Void
    let onStartDragging: () -> Void
    let onPositionChanged: (Int, Int, Int) -> Void
    var onFragmentColumnsMeasured: ((Int, [String: Int]) -> Void)? = nil
    let onGeometryChanged: (ReaderEPUBSpreadGeometry) -> Void
    var onInternalLinkActivated: ((EPUBLocation, Int, EPUBLocation) -> Void)? = nil

    func makeUIViewController(context: Context) -> ReaderEPUBPagerController {
        let controller = ReaderEPUBPagerController(
            package: package,
            initialLocation: navigationCommand.location,
            pageMode: pageMode,
            fontSize: fontSize,
            isBackgroundVisible: isBackgroundVisible
        )
        controller.onTapPage = onTapPage
        controller.onStartDragging = onStartDragging
        controller.onPositionChanged = onPositionChanged
        controller.onFragmentColumnsMeasured = onFragmentColumnsMeasured
        controller.onGeometryChanged = onGeometryChanged
        controller.onInternalLinkActivated = onInternalLinkActivated
        bridge.pagerController = controller
        controller.navigate(
            to: navigationCommand.location,
            preferredLocalSpread: navigationCommand.preferredLocalSpread,
            token: navigationCommand.id,
            animated: false
        )
        return controller
    }

    func updateUIViewController(_ uiViewController: ReaderEPUBPagerController, context: Context) {
        uiViewController.onTapPage = onTapPage
        uiViewController.onStartDragging = onStartDragging
        uiViewController.onPositionChanged = onPositionChanged
        uiViewController.onFragmentColumnsMeasured = onFragmentColumnsMeasured
        uiViewController.onGeometryChanged = onGeometryChanged
        uiViewController.onInternalLinkActivated = onInternalLinkActivated
        bridge.pagerController = uiViewController

        uiViewController.updatePageMode(pageMode)
        uiViewController.updateFontSize(fontSize)
        uiViewController.updateBackgroundVisibility(isBackgroundVisible)
        uiViewController.navigate(
            to: navigationCommand.location,
            preferredLocalSpread: navigationCommand.preferredLocalSpread,
            token: navigationCommand.id,
            animated: false
        )
    }
}
