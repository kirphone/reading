import Foundation
import SwiftUI
import UIKit

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let extensionItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let viewModel = BookShareViewModel(extensionItems: extensionItems)

        let rootView = ShareExtensionRootView(
            viewModel: viewModel,
            onComplete: { [weak self] in
                viewModel.cleanupStagedBookFiles()
                self?.extensionContext?.completeRequest(returningItems: nil)
            },
            onCancel: { [weak self] in
                viewModel.cleanupStagedBookFiles()
                let cancelError = NSError(
                    domain: NSCocoaErrorDomain,
                    code: NSUserCancelledError
                )
                self?.extensionContext?.cancelRequest(withError: cancelError)
            }
        )

        let hostingController = UIHostingController(rootView: rootView)
        addChild(hostingController)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        hostingController.didMove(toParent: self)
    }
}
