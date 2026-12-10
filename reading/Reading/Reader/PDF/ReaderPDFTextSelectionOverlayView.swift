import CoreGraphics
import Foundation
import UIKit

// MARK: - UITextInput Position, Range & Selection Rect

private final class PDFTextPosition: UITextPosition {
    let offset: Int

    init(offset: Int) {
        self.offset = offset
    }
}

private final class PDFTextRange: UITextRange {
    let startOffset: Int
    let endOffset: Int

    init(startOffset: Int, endOffset: Int) {
        self.startOffset = min(startOffset, endOffset)
        self.endOffset = max(startOffset, endOffset)
    }

    override var start: UITextPosition {
        PDFTextPosition(offset: startOffset)
    }

    override var end: UITextPosition {
        PDFTextPosition(offset: endOffset)
    }

    override var isEmpty: Bool {
        startOffset >= endOffset
    }

    var nsRange: NSRange {
        NSRange(location: startOffset, length: max(0, endOffset - startOffset))
    }
}

private final class PDFTextSelectionRect: UITextSelectionRect {
    private let rectValue: CGRect
    private let containsStartValue: Bool
    private let containsEndValue: Bool

    init(rect: CGRect, containsStart: Bool, containsEnd: Bool) {
        self.rectValue = rect
        self.containsStartValue = containsStart
        self.containsEndValue = containsEnd
    }

    override var rect: CGRect { rectValue }
    override var writingDirection: NSWritingDirection { .leftToRight }
    override var containsStart: Bool { containsStartValue }
    override var containsEnd: Bool { containsEndValue }
    override var isVertical: Bool { false }
}

// MARK: - Edit Menu Customization (PDF + Live Text)

/// Reorders the iPadOS text-selection Edit Menu using public UIKit APIs so `Select All` moves
/// into the overflow (`>`) group right after `.lookup`, freeing a primary bar slot for `Translate`.
@MainActor
enum ReaderEditMenuCustomizer {
    private static let selectAllOverflowIdentifier = UIMenu.Identifier(
        "com.reading.reader.editMenu.selectAllOverflow"
    )
    private static let selectAllSelector = #selector(UIResponderStandardEditActions.selectAll(_:))

    static func demoteSelectAll(in suggestedActions: [UIMenuElement]) -> UIMenu? {
        var extractedSelectAll: UICommand?
        var remaining = extractSelectAll(from: suggestedActions, extracted: &extractedSelectAll)
        guard let selectAllCommand = extractedSelectAll else {
            return nil
        }

        let selectAllMenu = UIMenu(
            title: "",
            identifier: selectAllOverflowIdentifier,
            options: .displayInline,
            children: [selectAllCommand]
        )

        if let lookupIndex = remaining.firstIndex(where: { ($0 as? UIMenu)?.identifier == .lookup }) {
            remaining.insert(selectAllMenu, at: lookupIndex + 1)
        } else if let shareIndex = remaining.firstIndex(where: { ($0 as? UIMenu)?.identifier == .share }) {
            remaining.insert(selectAllMenu, at: shareIndex)
        } else {
            remaining.append(selectAllMenu)
        }

        return UIMenu(children: remaining)
    }

    static func demoteSelectAll(in builder: any UIMenuBuilder) {
        guard builder.system == .context else { return }
        guard builder.menu(for: selectAllOverflowIdentifier) == nil else { return }

        var extractedSelectAll: UICommand?
        builder.replaceChildren(ofMenu: .standardEdit) { elements in
            extractSelectAll(from: elements, extracted: &extractedSelectAll)
        }
        guard let selectAllCommand = extractedSelectAll else { return }

        let selectAllMenu = UIMenu(
            title: "",
            identifier: selectAllOverflowIdentifier,
            options: .displayInline,
            children: [selectAllCommand]
        )

        if builder.menu(for: .lookup) != nil {
            builder.insertSibling(selectAllMenu, afterMenu: .lookup)
        } else if builder.menu(for: .share) != nil {
            builder.insertSibling(selectAllMenu, beforeMenu: .share)
        } else if builder.menu(for: .standardEdit) != nil {
            builder.insertSibling(selectAllMenu, afterMenu: .standardEdit)
        }
    }

    private static func extractSelectAll(
        from elements: [UIMenuElement],
        extracted: inout UICommand?
    ) -> [UIMenuElement] {
        var result: [UIMenuElement] = []
        result.reserveCapacity(elements.count)

        for element in elements {
            if let command = element as? UICommand, command.action == selectAllSelector {
                if extracted == nil {
                    extracted = command
                }
                continue
            }
            if let menu = element as? UIMenu {
                if menu.identifier == selectAllOverflowIdentifier {
                    result.append(menu)
                    continue
                }
                let updatedChildren = extractSelectAll(from: menu.children, extracted: &extracted)
                if updatedChildren.count != menu.children.count {
                    if !updatedChildren.isEmpty {
                        result.append(menu.replacingChildren(updatedChildren))
                    }
                    continue
                }
            }
            result.append(element)
        }
        return result
    }
}

// MARK: - Native PDF Text Selection Overlay (UITextInput + UITextInteraction)

/// Transparent read-only `UITextInput` overlay that attaches UIKit's `UITextInteraction(for: .nonEditable)`
/// on top of a rendered PDF page image, providing native iPadOS selection handles, magnifier loupe,
/// and system Edit Menu actions (Copy, Look Up, Translate, Share) backed by exact PDF text geometry.
@MainActor
final class ReaderPDFTextSelectionOverlayView: UIView, UITextInput, UITextInteractionDelegate {
    private static let disallowedEditActions: Set<Selector> = [
        #selector(UIResponderStandardEditActions.cut(_:)),
        #selector(UIResponderStandardEditActions.paste(_:)),
        #selector(UIResponderStandardEditActions.pasteAndMatchStyle(_:)),
        #selector(UIResponderStandardEditActions.pasteAndGo(_:)),
        #selector(UIResponderStandardEditActions.pasteAndSearch(_:)),
        #selector(UIResponderStandardEditActions.delete(_:)),
        #selector(UIResponderStandardEditActions.toggleBoldface(_:)),
        #selector(UIResponderStandardEditActions.toggleItalics(_:)),
        #selector(UIResponderStandardEditActions.toggleUnderline(_:)),
        #selector(UIResponderStandardEditActions.increaseSize(_:)),
        #selector(UIResponderStandardEditActions.decreaseSize(_:)),
        #selector(UIResponderStandardEditActions.makeTextWritingDirectionLeftToRight(_:)),
        #selector(UIResponderStandardEditActions.makeTextWritingDirectionRightToLeft(_:)),
        NSSelectorFromString("makeTextWritingDirectionNatural:"),
        #selector(UIResponder.captureTextFromCamera(_:))
    ]

    private let textInteraction: UITextInteraction
    private lazy var stringTokenizer = UITextInputStringTokenizer(textInput: self)

    private var layout: ReaderPDFPageTextLayout?
    private var currentRange: PDFTextRange?
    private var lastReportedHasSelection = false
    private var lastLayoutSize: CGSize = .zero
    private weak var zoomDoubleTapRecognizer: UITapGestureRecognizer?

    var onSelectionStateChanged: ((Bool) -> Void)?

    var isSelectionEnabled = false {
        didSet {
            guard isSelectionEnabled != oldValue else { return }
            if !isSelectionEnabled {
                clearSelection()
            }
            updateInteractivity()
        }
    }

    var hasActiveSelection: Bool {
        guard let currentRange else { return false }
        return !currentRange.isEmpty
    }

    var textInteractionGestures: [UIGestureRecognizer] {
        textInteraction.gesturesForFailureRequirements
    }

    // MARK: - UITextInput Stored Properties

    weak var inputDelegate: (any UITextInputDelegate)?
    var markedTextStyle: [NSAttributedString.Key: Any]?

    override init(frame: CGRect) {
        self.textInteraction = UITextInteraction(for: .nonEditable)
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        textInteraction.textInput = self
        textInteraction.delegate = self
        addInteraction(textInteraction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool {
        isSelectionEnabled && layout != nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyDoubleTapFailureRequirement()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let currentSize = bounds.size
        guard currentSize != lastLayoutSize else { return }
        let hadValidPreviousSize = lastLayoutSize.width > 0 && lastLayoutSize.height > 0
        lastLayoutSize = currentSize
        if hadValidPreviousSize && hasActiveSelection {
            inputDelegate?.selectionWillChange(self)
            inputDelegate?.selectionDidChange(self)
        }
    }

    // MARK: - Public API

    func configure(layout newLayout: ReaderPDFPageTextLayout?) {
        if layout === newLayout {
            updateInteractivity()
            return
        }
        clearSelection()
        layout = newLayout
        updateInteractivity()
        applyDoubleTapFailureRequirement()
    }

    func setZoomDoubleTapRecognizer(_ recognizer: UITapGestureRecognizer?) {
        zoomDoubleTapRecognizer = recognizer
        applyDoubleTapFailureRequirement()
    }

    func clearSelection() {
        let hadSelection = currentRange != nil
        if hadSelection {
            inputDelegate?.selectionWillChange(self)
            currentRange = nil
            inputDelegate?.selectionDidChange(self)
        }
        if isFirstResponder {
            resignFirstResponder()
        }
        reportSelectionStateIfNeeded()
    }

    // MARK: - Standard Read-Only Edit Actions

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if Self.disallowedEditActions.contains(action) {
            return false
        }
        if action == #selector(copy(_:)) {
            return hasActiveSelection
        }
        if action == #selector(selectAll(_:)) {
            guard let layout, layout.utf16Length > 0 else { return false }
            if let currentRange, currentRange.startOffset == 0, currentRange.endOffset == layout.utf16Length {
                return false
            }
            return true
        }
        guard hasActiveSelection else {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        guard let currentRange, !currentRange.isEmpty,
              let selectedText = text(in: currentRange),
              !selectedText.isEmpty else {
            return
        }
        let copiedText = Self.formattedForCopy(selectedText)
        guard !copiedText.isEmpty else { return }
        UIPasteboard.general.string = copiedText
    }

    override func selectAll(_ sender: Any?) {
        guard let layout, layout.utf16Length > 0 else { return }
        if !isFirstResponder {
            _ = becomeFirstResponder()
        }
        inputDelegate?.selectionWillChange(self)
        currentRange = PDFTextRange(startOffset: 0, endOffset: layout.utf16Length)
        inputDelegate?.selectionDidChange(self)
        reportSelectionStateIfNeeded()
    }

    // MARK: - UITextInteractionDelegate

    func interactionShouldBegin(_ interaction: UITextInteraction, at point: CGPoint) -> Bool {
        guard isSelectionEnabled, let layout else { return false }
        if hasActiveSelection {
            return true
        }
        return layout.isPointNearText(point, in: bounds.size, tolerance: 24)
    }

    func interactionWillBegin(_ interaction: UITextInteraction) {
        if !isFirstResponder, canBecomeFirstResponder {
            _ = becomeFirstResponder()
        }
    }

    func interactionDidEnd(_ interaction: UITextInteraction) {
        reportSelectionStateIfNeeded()
    }

    // MARK: - UIKeyInput

    var hasText: Bool {
        (layout?.utf16Length ?? 0) > 0
    }

    func insertText(_ text: String) {
        // Read-only PDF text overlay.
    }

    func deleteBackward() {
        // Read-only PDF text overlay.
    }

    // MARK: - UITextInput

    var selectedTextRange: UITextRange? {
        get { currentRange }
        set {
            if let pdfRange = newValue as? PDFTextRange {
                let maxLength = layout?.utf16Length ?? 0
                let clampedStart = max(0, min(pdfRange.startOffset, maxLength))
                let clampedEnd = max(clampedStart, min(pdfRange.endOffset, maxLength))
                currentRange = clampedEnd > clampedStart
                    ? PDFTextRange(startOffset: clampedStart, endOffset: clampedEnd)
                    : nil
            } else {
                currentRange = nil
            }
            reportSelectionStateIfNeeded()
        }
    }

    var markedTextRange: UITextRange? { nil }

    var beginningOfDocument: UITextPosition {
        PDFTextPosition(offset: 0)
    }

    var endOfDocument: UITextPosition {
        PDFTextPosition(offset: layout?.utf16Length ?? 0)
    }

    var tokenizer: any UITextInputTokenizer {
        stringTokenizer
    }

    var textInputView: UIView {
        self
    }

    func text(in range: UITextRange) -> String? {
        guard let layout, let pdfRange = range as? PDFTextRange else { return nil }
        return layout.substring(in: pdfRange.nsRange)
    }

    func replace(_ range: UITextRange, withText text: String) {
        // Read-only PDF text overlay.
    }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        // Read-only PDF text overlay.
    }

    func unmarkText() {
        // Read-only PDF text overlay.
    }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let from = fromPosition as? PDFTextPosition,
              let to = toPosition as? PDFTextPosition else {
            return nil
        }
        let maxLength = layout?.utf16Length ?? 0
        let start = max(0, min(from.offset, maxLength))
        let end = max(0, min(to.offset, maxLength))
        return PDFTextRange(startOffset: start, endOffset: end)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let pdfPosition = position as? PDFTextPosition else { return nil }
        let maxLength = layout?.utf16Length ?? 0
        let target = pdfPosition.offset + offset
        guard target >= 0, target <= maxLength else { return nil }
        return PDFTextPosition(offset: target)
    }

    func position(
        from position: UITextPosition,
        in direction: UITextLayoutDirection,
        offset: Int
    ) -> UITextPosition? {
        guard let pdfPosition = position as? PDFTextPosition, let layout else { return nil }
        switch direction {
        case .right:
            return self.position(from: pdfPosition, offset: offset)
        case .left:
            return self.position(from: pdfPosition, offset: -offset)
        case .down:
            guard let target = layout.offsetVertically(
                from: pdfPosition.offset,
                lineDelta: offset,
                in: bounds.size
            ) else {
                return nil
            }
            return PDFTextPosition(offset: target)
        case .up:
            guard let target = layout.offsetVertically(
                from: pdfPosition.offset,
                lineDelta: -offset,
                in: bounds.size
            ) else {
                return nil
            }
            return PDFTextPosition(offset: target)
        @unknown default:
            return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        guard let lhs = position as? PDFTextPosition,
              let rhs = other as? PDFTextPosition else {
            return .orderedSame
        }
        if lhs.offset < rhs.offset { return .orderedAscending }
        if lhs.offset > rhs.offset { return .orderedDescending }
        return .orderedSame
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        guard let start = from as? PDFTextPosition,
              let end = toPosition as? PDFTextPosition else {
            return 0
        }
        return end.offset - start.offset
    }

    func position(
        within range: UITextRange,
        farthestIn direction: UITextLayoutDirection
    ) -> UITextPosition? {
        guard let pdfRange = range as? PDFTextRange else { return nil }
        switch direction {
        case .left, .up:
            return PDFTextPosition(offset: pdfRange.startOffset)
        case .right, .down:
            return PDFTextPosition(offset: pdfRange.endOffset)
        @unknown default:
            return PDFTextPosition(offset: pdfRange.startOffset)
        }
    }

    func characterRange(
        byExtending position: UITextPosition,
        in direction: UITextLayoutDirection
    ) -> UITextRange? {
        guard let pdfPosition = position as? PDFTextPosition else { return nil }
        let maxLength = layout?.utf16Length ?? 0
        switch direction {
        case .left, .up:
            return PDFTextRange(startOffset: 0, endOffset: pdfPosition.offset)
        case .right, .down:
            return PDFTextRange(startOffset: pdfPosition.offset, endOffset: maxLength)
        @unknown default:
            return PDFTextRange(startOffset: pdfPosition.offset, endOffset: pdfPosition.offset)
        }
    }

    func baseWritingDirection(
        for position: UITextPosition,
        in direction: UITextStorageDirection
    ) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {
        // Read-only PDF text overlay.
    }

    func firstRect(for range: UITextRange) -> CGRect {
        guard let layout, let pdfRange = range as? PDFTextRange else { return .zero }
        if let first = layout.lineRects(for: pdfRange.nsRange, in: bounds.size).first {
            return first
        }
        return layout.caretRect(at: pdfRange.startOffset, in: bounds.size)
    }

    func caretRect(for position: UITextPosition) -> CGRect {
        guard let layout, let pdfPosition = position as? PDFTextPosition else { return .zero }
        return layout.caretRect(at: pdfPosition.offset, in: bounds.size)
    }

    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let layout, let pdfRange = range as? PDFTextRange, !pdfRange.isEmpty else {
            return []
        }
        let rects = layout.lineRects(for: pdfRange.nsRange, in: bounds.size)
        guard !rects.isEmpty else { return [] }
        return rects.enumerated().map { index, rect in
            PDFTextSelectionRect(
                rect: rect,
                containsStart: index == 0,
                containsEnd: index == rects.count - 1
            )
        }
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        guard let layout else { return nil }
        let offset = layout.closestOffset(to: point, in: bounds.size)
        return PDFTextPosition(offset: offset)
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let layout, let pdfRange = range as? PDFTextRange else { return nil }
        let offset = layout.closestOffset(to: point, in: bounds.size, clampedTo: pdfRange.nsRange)
        return PDFTextPosition(offset: offset)
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        guard let layout,
              let nsRange = layout.characterRange(at: point, in: bounds.size) else {
            return nil
        }
        return PDFTextRange(
            startOffset: nsRange.location,
            endOffset: nsRange.location + nsRange.length
        )
    }

    func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        ReaderEditMenuCustomizer.demoteSelectAll(in: suggestedActions)
    }

    // MARK: - Private Helpers

    private func updateInteractivity() {
        let shouldInteract = isSelectionEnabled && layout != nil
        isUserInteractionEnabled = shouldInteract
        isHidden = !shouldInteract
    }

    private func applyDoubleTapFailureRequirement() {
        guard let zoomDoubleTapRecognizer else { return }
        for gesture in textInteraction.gesturesForFailureRequirements {
            if let tapGesture = gesture as? UITapGestureRecognizer,
               tapGesture.numberOfTapsRequired == 2 {
                tapGesture.require(toFail: zoomDoubleTapRecognizer)
            }
        }
    }

    private func reportSelectionStateIfNeeded() {
        let active = hasActiveSelection
        guard active != lastReportedHasSelection else { return }
        lastReportedHasSelection = active
        onSelectionStateChanged?(active)
    }

    private static let lineBreakHyphens: Set<Unicode.Scalar> = [
        "-",        // U+002D HYPHEN-MINUS
        "\u{00AD}", // U+00AD SOFT HYPHEN
        "\u{2010}", // U+2010 HYPHEN
        "\u{2011}"  // U+2011 NON-BREAKING HYPHEN
    ]

    private static func formattedForCopy(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return "" }

        var scalars: [Unicode.Scalar] = []
        scalars.reserveCapacity(trimmed.unicodeScalars.count)
        var pendingNewline = false

        for scalar in trimmed.unicodeScalars {
            if CharacterSet.newlines.contains(scalar) {
                while let last = scalars.last, last == " " || last == "\t" {
                    scalars.removeLast()
                }
                pendingNewline = true
            } else if pendingNewline && (scalar == " " || scalar == "\t") {
                continue
            } else {
                if pendingNewline {
                    if shouldJoinHyphenatedWord(endingWith: scalars, nextScalar: scalar) {
                        scalars.removeLast()
                    } else {
                        scalars.append(" ")
                    }
                    pendingNewline = false
                }
                scalars.append(scalar)
            }
        }

        return String(String.UnicodeScalarView(scalars))
    }

    private static func shouldJoinHyphenatedWord(
        endingWith scalars: [Unicode.Scalar],
        nextScalar: Unicode.Scalar
    ) -> Bool {
        guard scalars.count >= 2,
              let last = scalars.last,
              lineBreakHyphens.contains(last) else {
            return false
        }
        let beforeHyphen = scalars[scalars.count - 2]
        guard CharacterSet.letters.contains(beforeHyphen),
              CharacterSet.letters.contains(nextScalar) else {
            return false
        }
        if CharacterSet.lowercaseLetters.contains(nextScalar) {
            return true
        }
        return CharacterSet.uppercaseLetters.contains(beforeHyphen)
            && CharacterSet.uppercaseLetters.contains(nextScalar)
    }
}
