import CoreGraphics
import Foundation
import UIKit

enum WelcomeBookGenerator {
    /// Ensures the starter Welcome PDF exists at `fileURL`, generating it once if missing.
    static func ensureWelcomePDF(at fileURL: URL) {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: fileURL.path) {
            return
        }

        let directory = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        do {
            try renderer.writePDF(to: fileURL) { context in
                drawCoverAndOverviewPage(in: context, pageRect: pageRect)
                drawFeaturesPage(in: context, pageRect: pageRect)
            }
        } catch {
            // Non-fatal: the app remains fully usable even if generating the starter PDF fails.
        }
    }

    private static func drawCoverAndOverviewPage(
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) {
        context.beginPage()

        let margin: CGFloat = 64
        let contentWidth = pageRect.width - margin * 2
        var cursorY: CGFloat = 92

        // Subtle top accent bar
        let accentColor = UIColor(red: 0.16, green: 0.38, blue: 0.68, alpha: 1.0)
        accentColor.setFill()
        UIBezierPath(roundedRect: CGRect(x: margin, y: cursorY, width: 56, height: 5), cornerRadius: 2.5).fill()
        cursorY += 28

        // Title
        cursorY = drawText(
            "Welcome to Reading",
            font: .systemFont(ofSize: 34, weight: .bold),
            color: .black,
            in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 100),
            lineSpacing: 4
        )
        cursorY += 12

        // Subtitle
        cursorY = drawText(
            "A focused library and book reader designed for deep study across PDF, EPUB, and DjVu books.",
            font: .systemFont(ofSize: 17, weight: .regular),
            color: UIColor(white: 0.28, alpha: 1.0),
            in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 120),
            lineSpacing: 6
        )
        cursorY += 28

        // Hairline divider
        UIColor(white: 0.85, alpha: 1.0).setFill()
        UIRectFill(CGRect(x: margin, y: cursorY, width: contentWidth, height: 1))
        cursorY += 30

        let sections: [(String, String)] = [
            (
                "Reading Areas (Tabs)",
                "Each tab represents an area of reading or study — starting with Philosophy. Tap the + button next to Settings in the top bar to create new tabs such as Physics, Psychology, History, or Literature, and manage or reorder them anytime in Settings."
            ),
            (
                "Nested Folders & Books",
                "Organize every reading area into folders and subfolders. Swipe a folder to add nested folders or import books from Files, or use the top-bar menu to add items directly at the root of a tab. Drag and drop rows to reorganize your library."
            ),
            (
                "Supported Book Formats",
                "Reading natively supports PDF, EPUB, and DjVu books with crisp two-page spreads, single-page mode, smooth pinch-to-zoom, automatic reading-progress tracking, and fast page scrubbing."
            )
        ]

        for (heading, body) in sections {
            cursorY = drawText(
                heading,
                font: .systemFont(ofSize: 18, weight: .semibold),
                color: accentColor,
                in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 40),
                lineSpacing: 3
            )
            cursorY += 6
            cursorY = drawText(
                body,
                font: .systemFont(ofSize: 14.5, weight: .regular),
                color: UIColor(white: 0.16, alpha: 1.0),
                in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 160),
                lineSpacing: 5
            )
            cursorY += 24
        }

        drawPageFooter("1", pageRect: pageRect, margin: margin)
    }

    private static func drawFeaturesPage(
        in context: UIGraphicsPDFRendererContext,
        pageRect: CGRect
    ) {
        context.beginPage()

        let margin: CGFloat = 64
        let contentWidth = pageRect.width - margin * 2
        var cursorY: CGFloat = 88
        let accentColor = UIColor(red: 0.16, green: 0.38, blue: 0.68, alpha: 1.0)

        cursorY = drawText(
            "Reader Tools & Tips",
            font: .systemFont(ofSize: 26, weight: .bold),
            color: .black,
            in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 60),
            lineSpacing: 4
        )
        cursorY += 24

        let sections: [(String, String)] = [
            (
                "Parts & Progress Tracking",
                "Break long books into chapters or study sections using Parts. Tap the + button in the reader toolbar to bookmark the current page as a Part, or press and hold it to view all Parts and import chapters from a book’s built-in table of contents. Swipe books or parts in the library to mark them as read."
            ),
            (
                "Table of Contents & Notes Pages",
                "Press and hold the Contents or Notes buttons in the reader toolbar to pin any spread (such as an index, bibliography, or endnotes) for instant reference without losing your place."
            ),
            (
                "Text Selection & Live Text",
                "Select, copy, look up, and translate text directly on PDF and EPUB pages. For scanned PDFs and DjVu books, VisionKit Live Text automatically recognizes text on the page."
            ),
            (
                "Custom Book Backgrounds",
                "Press and hold the Background button in the reader toolbar to choose a photo from your Photo Library and crop it for an entire book or a specific part, then tap the button to adjust opacity."
            ),
            (
                "Import from Any App",
                "Use the iOS Share Sheet from Files, Safari, or Mail and choose Reading to save PDF, EPUB, and DjVu books straight into any reading tab and folder."
            )
        ]

        for (heading, body) in sections {
            cursorY = drawText(
                heading,
                font: .systemFont(ofSize: 16.5, weight: .semibold),
                color: accentColor,
                in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 36),
                lineSpacing: 3
            )
            cursorY += 5
            cursorY = drawText(
                body,
                font: .systemFont(ofSize: 14, weight: .regular),
                color: UIColor(white: 0.16, alpha: 1.0),
                in: CGRect(x: margin, y: cursorY, width: contentWidth, height: 150),
                lineSpacing: 5
            )
            cursorY += 20
        }

        drawPageFooter("2", pageRect: pageRect, margin: margin)
    }

    @discardableResult
    private static func drawText(
        _ text: String,
        font: UIFont,
        color: UIColor,
        in rect: CGRect,
        lineSpacing: CGFloat
    ) -> CGFloat {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let bounding = attributed.boundingRect(
            with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let drawRect = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: rect.width,
            height: ceil(bounding.height)
        )
        attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return drawRect.maxY
    }

    private static func drawPageFooter(_ label: String, pageRect: CGRect, margin: CGFloat) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: UIColor(white: 0.48, alpha: 1.0),
            .paragraphStyle: paragraphStyle
        ]
        let footerRect = CGRect(
            x: margin,
            y: pageRect.height - 46,
            width: pageRect.width - margin * 2,
            height: 20
        )
        NSString(string: label).draw(in: footerRect, withAttributes: attributes)
    }
}
