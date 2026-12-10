import SwiftUI
import UIKit

struct AppSharePayload: Identifiable {
    let id = UUID()
    let activityItems: [Any]
}

struct AppActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
