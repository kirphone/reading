import CoreGraphics
import Foundation
import NaturalLanguage
import PDFKit
import UIKit

// MARK: - Normalized Page Text Layout

nonisolated struct ReaderPDFPageTextLine: Sendable {
    let range: NSRange
    let rect: CGRect
}

nonisolated enum ReaderPDFPageTextAvailability: Sendable {
    case embeddedText(ReaderPDFPageTextLayout)
    case liveTextFallback
}

/// Immutable, thread-safe snapshot of a PDF page's embedded text and normalized `[0, 1] x [0, 1]`
/// top-left character/line geometry matching `PDFRenderWorker`'s exact cropBox & rotation transform.
nonisolated final class ReaderPDFPageTextLayout: Sendable {
    let text: String
    let utf16Length: Int
    let charRects: [CGRect]
    let lines: [ReaderPDFPageTextLine]

    init(
        text: String,
        utf16Length: Int,
        charRects: [CGRect],
        lines: [ReaderPDFPageTextLine]
    ) {
        self.text = text
        self.utf16Length = utf16Length
        self.charRects = charRects
        self.lines = lines
    }

    func substring(in range: NSRange) -> String {
        guard utf16Length > 0 else { return "" }
        let start = max(0, min(range.location, utf16Length))
        let end = max(start, min(range.location + range.length, utf16Length))
        guard end > start else { return "" }
        return (text as NSString).substring(with: NSRange(location: start, length: end - start))
    }

    func isPointNearText(_ point: CGPoint, in size: CGSize, tolerance: CGFloat = 24) -> Bool {
        guard size.width > 0, size.height > 0, !lines.isEmpty else { return false }
        for line in lines {
            let scaled = Self.denormalize(line.rect, in: size).insetBy(dx: -tolerance, dy: -tolerance)
            if scaled.contains(point) {
                return true
            }
        }
        return false
    }

    func closestOffset(to point: CGPoint, in size: CGSize, clampedTo range: NSRange? = nil) -> Int {
        guard utf16Length > 0, size.width > 0, size.height > 0, !lines.isEmpty else {
            return clampOffset(0, to: range)
        }

        let normalizedPoint = CGPoint(
            x: max(0, min(1, point.x / size.width)),
            y: max(0, min(1, point.y / size.height))
        )

        guard let bestLine = nearestLine(to: normalizedPoint, restrictedTo: range) else {
            return clampOffset(0, to: range)
        }

        let lineStart = bestLine.range.location
        let lineEnd = min(utf16Length, bestLine.range.location + bestLine.range.length)
        var firstVisibleIndex: Int?
        var lastVisibleIndex: Int?
        var bestCharIndex: Int?
        var bestHorizontalDistance = CGFloat.greatestFiniteMagnitude

        for index in lineStart..<lineEnd {
            let rect = charRects[index]
            guard rect.width > 0, rect.height > 0 else { continue }
            if firstVisibleIndex == nil {
                firstVisibleIndex = index
            }
            lastVisibleIndex = index

            let distance: CGFloat
            if normalizedPoint.x < rect.minX {
                distance = rect.minX - normalizedPoint.x
            } else if normalizedPoint.x > rect.maxX {
                distance = normalizedPoint.x - rect.maxX
            } else {
                distance = 0
            }

            if distance < bestHorizontalDistance {
                bestHorizontalDistance = distance
                bestCharIndex = index
            }
        }

        guard let firstVisibleIndex, let lastVisibleIndex, let bestCharIndex else {
            return clampOffset(lineStart, to: range)
        }

        let firstRect = charRects[firstVisibleIndex]
        if normalizedPoint.x <= firstRect.minX {
            return clampOffset(firstVisibleIndex, to: range)
        }

        let lastRect = charRects[lastVisibleIndex]
        if normalizedPoint.x >= lastRect.maxX {
            return clampOffset(min(lastVisibleIndex + 1, utf16Length), to: range)
        }

        let charRect = charRects[bestCharIndex]
        let candidate = normalizedPoint.x >= charRect.midX
            ? min(bestCharIndex + 1, utf16Length)
            : bestCharIndex
        return clampOffset(candidate, to: range)
    }

    func characterRange(at point: CGPoint, in size: CGSize) -> NSRange? {
        guard utf16Length > 0, size.width > 0, size.height > 0, !lines.isEmpty else {
            return nil
        }

        let normalizedPoint = CGPoint(
            x: max(0, min(1, point.x / size.width)),
            y: max(0, min(1, point.y / size.height))
        )
        guard let line = nearestLine(to: normalizedPoint, restrictedTo: nil) else {
            return nil
        }

        let lineStart = line.range.location
        let lineEnd = min(utf16Length, line.range.location + line.range.length)
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude

        for index in lineStart..<lineEnd {
            let rect = charRects[index]
            guard rect.width > 0, rect.height > 0 else { continue }
            let dx = max(rect.minX - normalizedPoint.x, 0, normalizedPoint.x - rect.maxX)
            let dy = max(rect.minY - normalizedPoint.y, 0, normalizedPoint.y - rect.maxY)
            let dist = hypot(dx, dy)
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = index
            }
        }

        guard let bestIndex else { return nil }
        return NSRange(location: bestIndex, length: 1)
    }

    func offsetVertically(from offset: Int, lineDelta: Int, in size: CGSize) -> Int? {
        guard !lines.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let clamped = max(0, min(offset, utf16Length))
        guard let currentLineIndex = lineIndex(containing: clamped) else { return nil }
        let targetLineIndex = currentLineIndex + lineDelta
        guard targetLineIndex >= 0, targetLineIndex < lines.count else { return nil }

        let currentCaret = caretRect(at: clamped, in: size)
        let targetLineRect = Self.denormalize(lines[targetLineIndex].rect, in: size)
        let targetPoint = CGPoint(x: currentCaret.midX, y: targetLineRect.midY)
        return closestOffset(to: targetPoint, in: size, clampedTo: lines[targetLineIndex].range)
    }

    func caretRect(at offset: Int, in size: CGSize) -> CGRect {
        guard utf16Length > 0, size.width > 0, size.height > 0, !lines.isEmpty else {
            return .zero
        }
        let clamped = max(0, min(offset, utf16Length))
        let caretWidth: CGFloat = 2

        if clamped < utf16Length {
            let rect = charRects[clamped]
            if rect.width > 0, rect.height > 0 {
                let scaled = Self.denormalize(rect, in: size)
                return CGRect(x: scaled.minX, y: scaled.minY, width: caretWidth, height: max(scaled.height, 12))
            }
        }

        if clamped > 0 {
            let prevRect = charRects[clamped - 1]
            if prevRect.width > 0, prevRect.height > 0 {
                let scaled = Self.denormalize(prevRect, in: size)
                return CGRect(x: scaled.maxX, y: scaled.minY, width: caretWidth, height: max(scaled.height, 12))
            }
        }

        if let lineIdx = lineIndex(containing: clamped) {
            let line = lines[lineIdx]
            let lineStart = line.range.location
            let lineEnd = min(utf16Length, line.range.location + line.range.length)

            if clamped < lineEnd {
                for idx in clamped..<lineEnd where charRects[idx].width > 0 && charRects[idx].height > 0 {
                    let scaled = Self.denormalize(charRects[idx], in: size)
                    return CGRect(x: scaled.minX, y: scaled.minY, width: caretWidth, height: max(scaled.height, 12))
                }
            }

            if clamped > lineStart {
                for idx in stride(from: min(clamped - 1, lineEnd - 1), through: lineStart, by: -1)
                    where charRects[idx].width > 0 && charRects[idx].height > 0
                {
                    let scaled = Self.denormalize(charRects[idx], in: size)
                    return CGRect(x: scaled.maxX, y: scaled.minY, width: caretWidth, height: max(scaled.height, 12))
                }
            }

            let scaledLine = Self.denormalize(line.rect, in: size)
            let x = clamped <= lineStart ? scaledLine.minX : scaledLine.maxX
            return CGRect(x: x, y: scaledLine.minY, width: caretWidth, height: max(scaledLine.height, 12))
        }

        let fallbackLine = Self.denormalize(lines[0].rect, in: size)
        return CGRect(x: fallbackLine.minX, y: fallbackLine.minY, width: caretWidth, height: max(fallbackLine.height, 12))
    }

    func lineRects(for range: NSRange, in size: CGSize) -> [CGRect] {
        guard utf16Length > 0, size.width > 0, size.height > 0, !lines.isEmpty else {
            return []
        }
        let start = max(0, min(range.location, utf16Length))
        let end = max(start, min(range.location + range.length, utf16Length))
        guard end > start else { return [] }

        let targetRange = NSRange(location: start, length: end - start)
        var rects: [CGRect] = []

        for line in lines {
            let intersection = NSIntersectionRange(line.range, targetRange)
            guard intersection.length > 0 else { continue }

            let segStart = intersection.location
            let segEnd = min(utf16Length, intersection.location + intersection.length)
            var minX = CGFloat.greatestFiniteMagnitude
            var maxX: CGFloat = -.greatestFiniteMagnitude
            var hasVisibleChar = false

            for idx in segStart..<segEnd {
                let rect = charRects[idx]
                guard rect.width > 0, rect.height > 0 else { continue }
                minX = min(minX, rect.minX)
                maxX = max(maxX, rect.maxX)
                hasVisibleChar = true
            }

            guard hasVisibleChar, maxX > minX else { continue }
            let normalizedSegment = CGRect(
                x: minX,
                y: line.rect.minY,
                width: maxX - minX,
                height: line.rect.height
            )
            let scaled = Self.denormalize(normalizedSegment, in: size)
            if scaled.width > 0.5, scaled.height > 0.5 {
                rects.append(scaled)
            }
        }

        return rects
    }

    private func clampOffset(_ offset: Int, to range: NSRange?) -> Int {
        let docClamped = max(0, min(offset, utf16Length))
        guard let range else { return docClamped }
        let minOffset = max(0, min(range.location, utf16Length))
        let maxOffset = max(minOffset, min(range.location + range.length, utf16Length))
        return max(minOffset, min(docClamped, maxOffset))
    }

    private func lineIndex(containing offset: Int) -> Int? {
        for (index, line) in lines.enumerated() {
            let lineStart = line.range.location
            let lineEnd = line.range.location + line.range.length
            if offset >= lineStart && offset <= lineEnd {
                return index
            }
        }
        if offset <= (lines.first?.range.location ?? 0) {
            return 0
        }
        return lines.count - 1
    }

    private func nearestLine(to normalizedPoint: CGPoint, restrictedTo range: NSRange?) -> ReaderPDFPageTextLine? {
        var bestContainingY: ReaderPDFPageTextLine?
        var bestContainingXDist = CGFloat.greatestFiniteMagnitude

        var bestOverall: ReaderPDFPageTextLine?
        var bestOverallScore = CGFloat.greatestFiniteMagnitude

        for line in lines {
            if let range {
                let intersection = NSIntersectionRange(line.range, range)
                if intersection.length == 0 && line.range.location != range.location {
                    continue
                }
            }

            let rect = line.rect
            let dx = max(rect.minX - normalizedPoint.x, 0, normalizedPoint.x - rect.maxX)
            let dy = max(rect.minY - normalizedPoint.y, 0, normalizedPoint.y - rect.maxY)

            if dy == 0 {
                if dx < bestContainingXDist {
                    bestContainingXDist = dx
                    bestContainingY = line
                }
            }

            // Weight vertical distance more strongly than horizontal distance so dragging across lines feels natural.
            let score = dy * 4.0 + dx
            if score < bestOverallScore {
                bestOverallScore = score
                bestOverall = line
            }
        }

        return bestContainingY ?? bestOverall
    }

    private static func denormalize(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(
            x: rect.origin.x * size.width,
            y: rect.origin.y * size.height,
            width: rect.size.width * size.width,
            height: rect.size.height * size.height
        )
    }
}

// MARK: - Thread-Safe Serial PDF Text Provider

nonisolated private final class CachedTextAvailabilityBox: NSObject {
    let availability: ReaderPDFPageTextAvailability

    init(_ availability: ReaderPDFPageTextAvailability) {
        self.availability = availability
    }
}

nonisolated private struct FakeOCRSpaceCandidate: Sendable {
    let offset: Int
    let joinedWord: String
}

nonisolated private struct CrossLineHyphenCandidate: Sendable {
    let prevLetterOffset: Int
    let hyphenOffset: Int
    let nextLetterOffset: Int
    let leftWord: String
    let rightWord: String
    let isSoftHyphen: Bool
}

nonisolated private enum CrossLineHyphenResolution: Sendable {
    case joinWord
    case separateWithDash
}

nonisolated private struct ResolvedCrossLineHyphen: Sendable {
    let candidate: CrossLineHyphenCandidate
    let resolution: CrossLineHyphenResolution
}

nonisolated private enum ExtractedPDFPageResult: Sendable {
    case ready(ReaderPDFPageTextAvailability)
    case needsSpellCheck(
        combinedText: String,
        charRects: [CGRect],
        validVisibleChars: Int,
        visualLineBreakOffsets: IndexSet,
        languageCode: String,
        fakeSpaceCandidates: [FakeOCRSpaceCandidate],
        hyphenCandidates: [CrossLineHyphenCandidate]
    )
}

@MainActor
private enum PDFTextSpellChecker {
    private static let shared = UITextChecker()

    static func confirmedWordOffsets(
        for candidates: [FakeOCRSpaceCandidate],
        languageCode: String
    ) -> IndexSet {
        guard !candidates.isEmpty, let language = resolveLanguage(for: languageCode) else {
            return IndexSet()
        }
        var confirmed = IndexSet()
        for candidate in candidates {
            guard (candidate.joinedWord as NSString).length >= 2,
                  isValidWord(candidate.joinedWord, language: language) else {
                continue
            }
            confirmed.insert(candidate.offset)
        }
        return confirmed
    }

    static func resolveCrossLineHyphens(
        _ candidates: [CrossLineHyphenCandidate],
        languageCode: String
    ) -> [ResolvedCrossLineHyphen] {
        guard !candidates.isEmpty else { return [] }
        let resolvedLanguage = resolveLanguage(for: languageCode)
        return candidates.map { candidate in
            if candidate.isSoftHyphen {
                return ResolvedCrossLineHyphen(candidate: candidate, resolution: .joinWord)
            }
            guard let language = resolvedLanguage else {
                return ResolvedCrossLineHyphen(candidate: candidate, resolution: .joinWord)
            }
            let joined = candidate.leftWord + candidate.rightWord
            if isValidWord(joined, language: language) {
                return ResolvedCrossLineHyphen(candidate: candidate, resolution: .joinWord)
            }
            if isValidWord(candidate.leftWord, language: language)
                && isValidWord(candidate.rightWord, language: language) {
                return ResolvedCrossLineHyphen(candidate: candidate, resolution: .separateWithDash)
            }
            return ResolvedCrossLineHyphen(candidate: candidate, resolution: .joinWord)
        }
    }

    private static func isValidWord(_ word: String, language: String) -> Bool {
        let length = (word as NSString).length
        guard length >= 1 else { return false }
        let misspelled = shared.rangeOfMisspelledWord(
            in: word,
            range: NSRange(location: 0, length: length),
            startingAt: 0,
            wrap: false,
            language: language
        )
        return misspelled.location == NSNotFound
    }

    private static func resolveLanguage(for code: String) -> String? {
        let available = UITextChecker.availableLanguages
        if available.contains(code) {
            return code
        }
        let underscorePrefix = code + "_"
        let dashPrefix = code + "-"
        for preferred in Locale.preferredLanguages {
            let normalized = preferred.replacingOccurrences(of: "-", with: "_")
            if (normalized == code || normalized.hasPrefix(underscorePrefix)),
               available.contains(normalized) {
                return normalized
            }
        }
        return available.first { $0.hasPrefix(underscorePrefix) || $0.hasPrefix(dashPrefix) }
    }
}

/// Lazily extracts and caches embedded PDF text layouts on a dedicated serial queue.
/// Returns `.liveTextFallback` for DjVu documents or scanned/image-only PDF pages.
nonisolated final class ReaderPDFTextProvider: @unchecked Sendable {
    private let fileURL: URL
    private let format: BookFormat
    private let queue = DispatchQueue(label: "reading.pdf.text.provider", qos: .userInitiated)
    private let cache = NSCache<NSNumber, CachedTextAvailabilityBox>()

    private var document: PDFDocument?
    private var didAttemptLoad = false
    private var isShutdown = false

    init(fileURL: URL, format: BookFormat) {
        self.fileURL = fileURL
        self.format = format
        self.cache.countLimit = 24
    }

    func cachedAvailability(forPageAt index: Int) -> ReaderPDFPageTextAvailability? {
        if format != .pdf {
            return .liveTextFallback
        }
        return cache.object(forKey: NSNumber(value: index))?.availability
    }

    func loadAvailability(forPageAt index: Int) async -> ReaderPDFPageTextAvailability {
        if format != .pdf {
            return .liveTextFallback
        }
        if let cached = cache.object(forKey: NSNumber(value: index)) {
            return cached.availability
        }
        guard !Task.isCancelled else { return .liveTextFallback }

        let extracted: ExtractedPDFPageResult = await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, !self.isShutdown else {
                    continuation.resume(returning: .ready(.liveTextFallback))
                    return
                }
                if let cached = self.cache.object(forKey: NSNumber(value: index)) {
                    continuation.resume(returning: .ready(cached.availability))
                    return
                }
                let result = self.extractPageOnQueue(forPageAt: index)
                if case .ready(let availability) = result {
                    self.cache.setObject(CachedTextAvailabilityBox(availability), forKey: NSNumber(value: index))
                }
                continuation.resume(returning: result)
            }
        }

        switch extracted {
        case .ready(let availability):
            return availability
        case .needsSpellCheck(
            var combinedText,
            var charRects,
            let validVisibleChars,
            var visualLineBreakOffsets,
            let languageCode,
            let fakeSpaceCandidates,
            let hyphenCandidates
        ):
            let (confirmedSpaces, resolvedHyphens) = await MainActor.run {
                (
                    PDFTextSpellChecker.confirmedWordOffsets(
                        for: fakeSpaceCandidates,
                        languageCode: languageCode
                    ),
                    PDFTextSpellChecker.resolveCrossLineHyphens(
                        hyphenCandidates,
                        languageCode: languageCode
                    )
                )
            }
            if !confirmedSpaces.isEmpty || !resolvedHyphens.isEmpty {
                Self.applyTextRepairs(
                    removingOffsets: confirmedSpaces,
                    resolvedHyphens: resolvedHyphens,
                    combinedText: &combinedText,
                    charRects: &charRects,
                    visualLineBreakOffsets: &visualLineBreakOffsets
                )
            }
            let availability = Self.finalizeAvailability(
                combinedText: combinedText,
                charRects: charRects,
                validVisibleChars: validVisibleChars,
                visualLineBreakOffsets: visualLineBreakOffsets
            )
            if !Task.isCancelled {
                cache.setObject(CachedTextAvailabilityBox(availability), forKey: NSNumber(value: index))
            }
            return availability
        }
    }

    func shutdown() {
        cache.removeAllObjects()
        queue.async { [weak self] in
            self?.isShutdown = true
            self?.document = nil
        }
    }

    private func loadDocumentOnQueue() -> PDFDocument? {
        if !didAttemptLoad {
            didAttemptLoad = true
            if let opened = PDFDocument(url: fileURL) {
                if opened.isLocked {
                    _ = opened.unlock(withPassword: "")
                }
                if !opened.isLocked {
                    document = opened
                }
            }
        }
        return document
    }

    private func extractPageOnQueue(forPageAt index: Int) -> ExtractedPDFPageResult {
        guard let document = loadDocumentOnQueue(),
              index >= 0,
              index < document.pageCount,
              let page = document.page(at: index),
              let cgPage = page.pageRef else {
            return .ready(.liveTextFallback)
        }

        let totalCharCount = page.numberOfCharacters
        guard totalCharCount >= 2 else {
            return .ready(.liveTextFallback)
        }

        guard let pageToNormalized = Self.pageToNormalizedTransform(for: cgPage) else {
            return .ready(.liveTextFallback)
        }

        // Build text and character bounds in lockstep from PDFKit's own PDFSelection objects so
        // UTF-16 string offsets can NEVER drift from character bounding boxes (even when PDFKit
        // inserts synthetic spaces/newlines, expands ligatures, or parses OCR text layers).
        let fullRange = NSRange(location: 0, length: totalCharCount)
        let lineSelections: [PDFSelection]
        if let fullSelection = page.selection(for: fullRange) {
            let byLine = fullSelection.selectionsByLine()
            lineSelections = byLine.isEmpty ? [fullSelection] : byLine
        } else {
            return .ready(.liveTextFallback)
        }

        let unitBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let validBoundsCheck = CGRect(x: -0.05, y: -0.05, width: 1.1, height: 1.1)
        let rotation = ((Int(cgPage.rotationAngle) % 360) + 360) % 360
        let swapsSelectionAxes = rotation == 90 || rotation == 270

        var combinedText = ""
        combinedText.reserveCapacity(totalCharCount + lineSelections.count)
        var charRects: [CGRect] = []
        charRects.reserveCapacity(totalCharCount + lineSelections.count)
        var validVisibleChars = 0
        var consumedIndices = IndexSet()
        var visualLineBreakOffsets = IndexSet()
        var candidateFakeSpaceOffsets: [Int] = []
        let pageNS = (page.string ?? "") as NSString
        let pageNSLength = pageNS.length
        var previousLineEndIndex: Int?

        for lineSelection in lineSelections {
            var charIndices: [Int] = []
            let rangeCount = lineSelection.numberOfTextRanges(on: page)
            for rangeIndex in 0..<rangeCount {
                let range = lineSelection.range(at: rangeIndex, on: page)
                guard range.location != NSNotFound,
                      range.length > 0,
                      range.location >= 0,
                      range.location + range.length <= totalCharCount else {
                    continue
                }
                charIndices.append(contentsOf: range.location..<(range.location + range.length))
            }
            guard !charIndices.isEmpty else { continue }

            let firstCharIdx = charIndices[0]
            let lastCharEndIdx = charIndices[charIndices.count - 1] + 1
            let isDehyphenatedContinuation = Self.isDehyphenatedWordContinuation(
                previousLineEndIndex: previousLineEndIndex,
                nextLineStartIndex: firstCharIdx,
                pageNS: pageNS,
                pageNSLength: pageNSLength,
                combinedText: combinedText
            )

            let lineBounds = lineSelection.bounds(for: page)
            let rawLineString = (lineSelection.string ?? "")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let trimmedLineString = rawLineString.trimmingCharacters(in: .newlines)
            let lineNS = trimmedLineString as NSString
            let lineNSLength = lineNS.length
            var lineCursor = 0

            var lineAppendedAny = false
            var lineSpaceEntries: [(offset: Int, width: CGFloat, height: CGFloat)] = []

            for charIdx in charIndices {
                guard !consumedIndices.contains(charIdx) else { continue }
                guard let charSelection = page.selection(for: NSRange(location: charIdx, length: 1)) else {
                    consumedIndices.insert(charIdx)
                    continue
                }

                // PDFKit expands 1-code-unit requests to full atomic glyph/ligature/OCR runs
                // (or trailing char + synthetic newline). Mark all covered indices consumed so
                // multi-character selections are never emitted multiple times.
                let coveredRangeCount = charSelection.numberOfTextRanges(on: page)
                var coveredRanges: [NSRange] = []
                coveredRanges.reserveCapacity(coveredRangeCount)
                var overlapsConsumed = false
                for coveredIdx in 0..<coveredRangeCount {
                    let covered = charSelection.range(at: coveredIdx, on: page)
                    guard covered.location != NSNotFound,
                          covered.length > 0,
                          covered.location >= 0 else {
                        continue
                    }
                    let coveredEnd = min(totalCharCount, covered.location + covered.length)
                    guard coveredEnd > covered.location else { continue }
                    let clampedRange = NSRange(location: covered.location, length: coveredEnd - covered.location)
                    coveredRanges.append(clampedRange)
                    if consumedIndices.intersects(integersIn: covered.location..<coveredEnd) {
                        overlapsConsumed = true
                    }
                }
                if coveredRanges.isEmpty {
                    consumedIndices.insert(charIdx)
                } else {
                    for covered in coveredRanges {
                        consumedIndices.insert(integersIn: covered.location..<(covered.location + covered.length))
                    }
                }
                if overlapsConsumed { continue }

                guard let rawPiece = charSelection.string, !rawPiece.isEmpty else {
                    continue
                }

                let piece = rawPiece
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .newlines)
                    .replacingOccurrences(of: "\n", with: " ")
                guard !piece.isEmpty else { continue }

                let pieceNS = piece as NSString
                let pieceLen = pieceNS.length
                let pieceStartsWithWhitespace = Self.isWhitespace(pieceNS.character(at: 0))

                // Preserve synthetic spaces (and in-line newlines) that PDFKit's lineSelection.string
                // places between words (e.g. LaTeX/OCR PDFs without explicit space glyphs).
                if !pieceStartsWithWhitespace, lineCursor < lineNSLength {
                    var skippedSpace = false
                    while lineCursor < lineNSLength {
                        let codeUnit = lineNS.character(at: lineCursor)
                        if Self.isWhitespace(codeUnit) || Self.isNewline(codeUnit) {
                            lineCursor += 1
                            skippedSpace = true
                        } else {
                            break
                        }
                    }
                    if skippedSpace && lineAppendedAny {
                        if !combinedText.hasSuffix(" ") {
                            combinedText.append(" ")
                            charRects.append(.zero)
                        }
                    }
                }

                // Advance lineCursor to stay aligned with trimmedLineString.
                if lineCursor + pieceLen <= lineNSLength {
                    let slice = lineNS.substring(with: NSRange(location: lineCursor, length: pieceLen))
                    if slice == piece {
                        lineCursor += pieceLen
                    } else {
                        let searchEnd = min(lineNSLength, lineCursor + pieceLen + 6)
                        let searchRange = NSRange(location: lineCursor, length: searchEnd - lineCursor)
                        let found = lineNS.range(of: piece, options: [], range: searchRange)
                        if found.location != NSNotFound {
                            lineCursor = found.location + found.length
                        }
                    }
                }

                if !lineAppendedAny && !combinedText.isEmpty && !combinedText.hasSuffix("\n") {
                    if isDehyphenatedContinuation {
                        // PDFKit already dehyphenated this word across the line break: keep the
                        // text contiguous ("account") while preserving the visual line boundary.
                        visualLineBreakOffsets.insert(charRects.count)
                    } else {
                        combinedText.append("\n")
                        charRects.append(.zero)
                    }
                }

                let rawSelectionBounds = charSelection.bounds(for: page)
                let rawBounds: CGRect
                if !rawSelectionBounds.isNull && !rawSelectionBounds.isInfinite
                    && rawSelectionBounds.width > 0.01 && rawSelectionBounds.height > 0.01 {
                    rawBounds = rawSelectionBounds
                } else if !pieceStartsWithWhitespace {
                    let fallbackBounds = page.characterBounds(at: charIdx)
                    rawBounds = Self.isPlausibleFallbackBounds(fallbackBounds, withinLineBounds: lineBounds)
                        ? fallbackBounds
                        : .zero
                } else {
                    rawBounds = .zero
                }

                let normalizedRect = Self.normalizeRect(
                    rawBounds,
                    transform: pageToNormalized,
                    validCheck: validBoundsCheck,
                    unitBounds: unitBounds
                )

                if pieceLen == 1 {
                    if piece == " ",
                       !rawSelectionBounds.isNull,
                       !rawSelectionBounds.isInfinite {
                        let spaceWidth = swapsSelectionAxes ? rawSelectionBounds.height : rawSelectionBounds.width
                        let spaceHeight = swapsSelectionAxes ? rawSelectionBounds.width : rawSelectionBounds.height
                        if spaceWidth.isFinite, spaceHeight.isFinite, spaceHeight > 0.1 {
                            lineSpaceEntries.append((offset: charRects.count, width: spaceWidth, height: spaceHeight))
                        }
                    }
                    combinedText.append(piece)
                    charRects.append(normalizedRect)
                    if normalizedRect.width > 0 && !pieceStartsWithWhitespace {
                        validVisibleChars += 1
                    }
                } else if pieceLen == 2 && !pieceStartsWithWhitespace && Self.isWhitespace(pieceNS.character(at: 1)) {
                    combinedText.append(piece)
                    charRects.append(normalizedRect)
                    charRects.append(.zero)
                    if normalizedRect.width > 0 {
                        validVisibleChars += 1
                    }
                } else {
                    combinedText.append(piece)
                    if normalizedRect.width > 0 && normalizedRect.height > 0 {
                        let sliceWidth = normalizedRect.width / CGFloat(pieceLen)
                        for part in 0..<pieceLen {
                            charRects.append(
                                CGRect(
                                    x: normalizedRect.minX + CGFloat(part) * sliceWidth,
                                    y: normalizedRect.minY,
                                    width: sliceWidth,
                                    height: normalizedRect.height
                                )
                            )
                        }
                        if !pieceStartsWithWhitespace {
                            validVisibleChars += 1
                        }
                    } else {
                        for _ in 0..<pieceLen {
                            charRects.append(.zero)
                        }
                    }
                }

                lineAppendedAny = true
            }

            if lineSpaceEntries.count >= 3 {
                let sortedWidths = lineSpaceEntries.map(\.width).sorted()
                let medianWidth = sortedWidths[sortedWidths.count / 2]
                if medianWidth > 1.0 {
                    for entry in lineSpaceEntries {
                        if entry.width > entry.height * 0.005,
                           entry.width < entry.height * 0.08,
                           entry.width < medianWidth * 0.30 {
                            candidateFakeSpaceOffsets.append(entry.offset)
                        }
                    }
                }
            }

            if lineAppendedAny {
                previousLineEndIndex = lastCharEndIdx
            }
        }

        let fakeSpaceCandidates = candidateFakeSpaceOffsets.isEmpty
            ? []
            : Self.collectFakeOCRSpaceCandidates(
                at: candidateFakeSpaceOffsets,
                in: combinedText,
                charRectCount: charRects.count
            )
        let hyphenCandidates = Self.collectCrossLineHyphenCandidates(
            in: combinedText,
            charRects: charRects,
            visualLineBreakOffsets: visualLineBreakOffsets
        )

        if !fakeSpaceCandidates.isEmpty || !hyphenCandidates.isEmpty {
            if let languageCode = Self.dominantLanguageCode(for: combinedText) {
                return .needsSpellCheck(
                    combinedText: combinedText,
                    charRects: charRects,
                    validVisibleChars: validVisibleChars,
                    visualLineBreakOffsets: visualLineBreakOffsets,
                    languageCode: languageCode,
                    fakeSpaceCandidates: fakeSpaceCandidates,
                    hyphenCandidates: hyphenCandidates
                )
            }
            if !hyphenCandidates.isEmpty {
                let fallbackResolved = hyphenCandidates.map {
                    ResolvedCrossLineHyphen(candidate: $0, resolution: .joinWord)
                }
                Self.applyTextRepairs(
                    removingOffsets: IndexSet(),
                    resolvedHyphens: fallbackResolved,
                    combinedText: &combinedText,
                    charRects: &charRects,
                    visualLineBreakOffsets: &visualLineBreakOffsets
                )
            }
        }

        return .ready(
            Self.finalizeAvailability(
                combinedText: combinedText,
                charRects: charRects,
                validVisibleChars: validVisibleChars,
                visualLineBreakOffsets: visualLineBreakOffsets
            )
        )
    }

    private static func finalizeAvailability(
        combinedText: String,
        charRects: [CGRect],
        validVisibleChars: Int,
        visualLineBreakOffsets: IndexSet
    ) -> ReaderPDFPageTextAvailability {
        let nsText = combinedText as NSString
        let utf16Length = min(nsText.length, charRects.count)
        guard utf16Length >= 2, validVisibleChars >= 2 else {
            return .liveTextFallback
        }

        let lines = buildVisualLines(
            nsText: nsText,
            utf16Length: utf16Length,
            charRects: charRects,
            forcedLineBreakOffsets: visualLineBreakOffsets
        )
        guard !lines.isEmpty else {
            return .liveTextFallback
        }

        let layout = ReaderPDFPageTextLayout(
            text: combinedText,
            utf16Length: utf16Length,
            charRects: Array(charRects.prefix(utf16Length)),
            lines: lines
        )
        return .embeddedText(layout)
    }

    /// Collects anomalously narrow intra-word OCR space candidates (e.g. ClearScan kerning splits
    /// like `"fo und"` or `"fo rm"`) paired with the joined word to verify via `UITextChecker`.
    private static func collectFakeOCRSpaceCandidates(
        at candidateOffsets: [Int],
        in combinedText: String,
        charRectCount: Int
    ) -> [FakeOCRSpaceCandidate] {
        let nsText = combinedText as NSString
        let utf16Length = min(nsText.length, charRectCount)
        guard utf16Length >= 3 else { return [] }

        var candidates: [FakeOCRSpaceCandidate] = []
        candidates.reserveCapacity(candidateOffsets.count)

        for offset in candidateOffsets {
            guard offset > 0,
                  offset + 1 < utf16Length,
                  nsText.character(at: offset) == 0x0020 else {
                continue
            }
            guard let prevScalar = UnicodeScalar(nsText.character(at: offset - 1)),
                  let nextScalar = UnicodeScalar(nsText.character(at: offset + 1)),
                  CharacterSet.letters.contains(prevScalar),
                  CharacterSet.letters.contains(nextScalar) else {
                continue
            }
            let isValidWordCase = CharacterSet.lowercaseLetters.contains(nextScalar)
                || (CharacterSet.uppercaseLetters.contains(prevScalar)
                    && CharacterSet.uppercaseLetters.contains(nextScalar))
            guard isValidWordCase else { continue }

            var leftStart = offset - 1
            while leftStart > 0,
                  let scalar = UnicodeScalar(nsText.character(at: leftStart - 1)),
                  CharacterSet.letters.contains(scalar) {
                leftStart -= 1
            }

            var rightEnd = offset + 1
            while rightEnd + 1 < utf16Length,
                  let scalar = UnicodeScalar(nsText.character(at: rightEnd + 1)),
                  CharacterSet.letters.contains(scalar) {
                rightEnd += 1
            }

            let leftWord = nsText.substring(with: NSRange(location: leftStart, length: offset - leftStart))
            let rightWord = nsText.substring(with: NSRange(location: offset + 1, length: rightEnd - offset))
            let joined = leftWord + rightWord
            if (joined as NSString).length >= 2 {
                candidates.append(FakeOCRSpaceCandidate(offset: offset, joinedWord: joined))
            }
        }
        return candidates
    }

    /// Collects cross-line hyphenation candidates (`"expla-\nnations"`, `"form-\nthe"`) whose two
    /// lines are visually consecutive in the same column, ready for `UITextChecker` disambiguation.
    private static func collectCrossLineHyphenCandidates(
        in combinedText: String,
        charRects: [CGRect],
        visualLineBreakOffsets: IndexSet
    ) -> [CrossLineHyphenCandidate] {
        let nsText = combinedText as NSString
        let utf16Length = min(nsText.length, charRects.count)
        guard utf16Length >= 4 else { return [] }

        var candidates: [CrossLineHyphenCandidate] = []

        for newlineOffset in 1..<(utf16Length - 1) where isNewline(nsText.character(at: newlineOffset)) {
            var hyphenOffset = newlineOffset - 1
            while hyphenOffset > 0 && isWhitespace(nsText.character(at: hyphenOffset)) {
                hyphenOffset -= 1
            }
            guard hyphenOffset > 0 else { continue }
            let hyphenUnit = nsText.character(at: hyphenOffset)
            guard isLineBreakHyphen(hyphenUnit) else { continue }

            let prevLetterOffset = hyphenOffset - 1
            var prevBaseOffset = prevLetterOffset
            while prevBaseOffset > 0,
                  let scalar = UnicodeScalar(nsText.character(at: prevBaseOffset)),
                  CharacterSet.nonBaseCharacters.contains(scalar) {
                prevBaseOffset -= 1
            }
            guard let prevScalar = UnicodeScalar(nsText.character(at: prevBaseOffset)),
                  CharacterSet.letters.contains(prevScalar) else {
                continue
            }

            var nextLetterOffset = newlineOffset + 1
            while nextLetterOffset < utf16Length && isWhitespace(nsText.character(at: nextLetterOffset)) {
                nextLetterOffset += 1
            }
            guard nextLetterOffset < utf16Length,
                  let nextScalar = UnicodeScalar(nsText.character(at: nextLetterOffset)),
                  CharacterSet.letters.contains(nextScalar) else {
                continue
            }

            let isValidWordCase = CharacterSet.lowercaseLetters.contains(nextScalar)
                || (CharacterSet.uppercaseLetters.contains(prevScalar)
                    && CharacterSet.uppercaseLetters.contains(nextScalar))
            guard isValidWordCase else { continue }

            let prevLineRect = visualLineBounds(
                endingAt: hyphenOffset,
                nsText: nsText,
                charRects: charRects,
                visualLineBreakOffsets: visualLineBreakOffsets
            )
            let nextLineRect = visualLineBounds(
                startingAt: nextLetterOffset,
                nsText: nsText,
                utf16Length: utf16Length,
                charRects: charRects,
                visualLineBreakOffsets: visualLineBreakOffsets
            )
            guard !prevLineRect.isNull, !nextLineRect.isNull,
                  prevLineRect.width > 0, prevLineRect.height > 0,
                  nextLineRect.width > 0, nextLineRect.height > 0 else {
                continue
            }

            let lineHeight = max(prevLineRect.height, nextLineRect.height)
            let verticalGap = nextLineRect.minY - prevLineRect.maxY
            let isConsecutiveLine = nextLineRect.midY > prevLineRect.midY
                && verticalGap >= -lineHeight * 0.5
                && verticalGap <= lineHeight * 1.5
                && nextLineRect.minX <= prevLineRect.minX + max(lineHeight * 2.5, prevLineRect.width * 0.15)
            guard isConsecutiveLine else { continue }

            var leftStart = prevLetterOffset
            while leftStart > 0,
                  let scalar = UnicodeScalar(nsText.character(at: leftStart - 1)),
                  CharacterSet.letters.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) {
                leftStart -= 1
            }

            var rightEnd = nextLetterOffset
            while rightEnd + 1 < utf16Length,
                  let scalar = UnicodeScalar(nsText.character(at: rightEnd + 1)),
                  CharacterSet.letters.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) {
                rightEnd += 1
            }

            let leftWord = nsText.substring(with: NSRange(location: leftStart, length: hyphenOffset - leftStart))
            let rightWord = nsText.substring(with: NSRange(location: nextLetterOffset, length: (rightEnd - nextLetterOffset) + 1))
            let isSoftHyphen = hyphenUnit == 0x00AD
            if !isSoftHyphen,
               (leftWord as NSString).length == 1,
               (rightWord as NSString).length == 1,
               CharacterSet.uppercaseLetters.contains(prevScalar) {
                continue
            }

            candidates.append(
                CrossLineHyphenCandidate(
                    prevLetterOffset: prevLetterOffset,
                    hyphenOffset: hyphenOffset,
                    nextLetterOffset: nextLetterOffset,
                    leftWord: leftWord,
                    rightWord: rightWord,
                    isSoftHyphen: isSoftHyphen
                )
            )
        }

        return candidates
    }

    private static func visualLineBounds(
        endingAt endOffset: Int,
        nsText: NSString,
        charRects: [CGRect],
        visualLineBreakOffsets: IndexSet
    ) -> CGRect {
        var lineStart = endOffset
        while lineStart > 0 {
            if visualLineBreakOffsets.contains(lineStart) {
                break
            }
            if isNewline(nsText.character(at: lineStart - 1)) {
                break
            }
            lineStart -= 1
        }
        var rect: CGRect = .null
        for idx in lineStart...endOffset {
            let charRect = charRects[idx]
            guard charRect.width > 0, charRect.height > 0 else { continue }
            rect = rect.isNull ? charRect : rect.union(charRect)
        }
        return rect
    }

    private static func visualLineBounds(
        startingAt startOffset: Int,
        nsText: NSString,
        utf16Length: Int,
        charRects: [CGRect],
        visualLineBreakOffsets: IndexSet
    ) -> CGRect {
        var rect: CGRect = .null
        for idx in startOffset..<utf16Length {
            if idx > startOffset && visualLineBreakOffsets.contains(idx) {
                break
            }
            if isNewline(nsText.character(at: idx)) {
                break
            }
            let charRect = charRects[idx]
            guard charRect.width > 0, charRect.height > 0 else { continue }
            rect = rect.isNull ? charRect : rect.union(charRect)
        }
        return rect
    }

    private static func applyTextRepairs(
        removingOffsets: IndexSet,
        resolvedHyphens: [ResolvedCrossLineHyphen],
        combinedText: inout String,
        charRects: inout [CGRect],
        visualLineBreakOffsets: inout IndexSet
    ) {
        let nsText = combinedText as NSString
        let utf16Length = min(nsText.length, charRects.count)
        guard utf16Length > 0, !removingOffsets.isEmpty || !resolvedHyphens.isEmpty else { return }

        var offsetsToRemove = removingOffsets
        var dashSeparatorOffsets = IndexSet()

        for resolved in resolvedHyphens {
            let candidate = resolved.candidate
            guard candidate.prevLetterOffset >= 0,
                  candidate.prevLetterOffset < candidate.hyphenOffset,
                  candidate.hyphenOffset < candidate.nextLetterOffset,
                  candidate.nextLetterOffset < utf16Length else {
                continue
            }

            visualLineBreakOffsets.insert(candidate.nextLetterOffset)

            switch resolved.resolution {
            case .joinWord:
                let prevRect = charRects[candidate.prevLetterOffset]
                let hyphenRect = charRects[candidate.hyphenOffset]
                if prevRect.width > 0, prevRect.height > 0,
                   hyphenRect.width > 0, hyphenRect.height > 0,
                   abs(hyphenRect.midY - prevRect.midY) <= max(prevRect.height, hyphenRect.height) * 0.65,
                   hyphenRect.minX >= prevRect.minX - 0.01,
                   hyphenRect.minX - prevRect.maxX <= 0.03 {
                    charRects[candidate.prevLetterOffset] = prevRect.union(hyphenRect)
                }
                offsetsToRemove.insert(integersIn: candidate.hyphenOffset..<candidate.nextLetterOffset)

            case .separateWithDash:
                dashSeparatorOffsets.insert(candidate.hyphenOffset)
                if candidate.hyphenOffset + 1 < candidate.nextLetterOffset {
                    offsetsToRemove.insert(integersIn: (candidate.hyphenOffset + 1)..<candidate.nextLetterOffset)
                }
            }
        }

        let newCapacity = max(0, utf16Length + dashSeparatorOffsets.count * 2 - offsetsToRemove.count)
        let rebuiltText = NSMutableString(capacity: newCapacity)
        var rebuiltRects: [CGRect] = []
        rebuiltRects.reserveCapacity(newCapacity)
        var rebuiltBreakOffsets = IndexSet()
        var runStart = 0

        for oldIdx in 0..<utf16Length {
            if visualLineBreakOffsets.contains(oldIdx) {
                rebuiltBreakOffsets.insert(rebuiltRects.count + (oldIdx - runStart))
            }
            if dashSeparatorOffsets.contains(oldIdx) {
                if oldIdx > runStart {
                    rebuiltText.append(nsText.substring(with: NSRange(location: runStart, length: oldIdx - runStart)))
                    rebuiltRects.append(contentsOf: charRects[runStart..<oldIdx])
                }
                rebuiltText.append(" ")
                rebuiltRects.append(.zero)
                rebuiltText.append(nsText.substring(with: NSRange(location: oldIdx, length: 1)))
                rebuiltRects.append(charRects[oldIdx])
                rebuiltText.append(" ")
                rebuiltRects.append(.zero)
                runStart = oldIdx + 1
            } else if offsetsToRemove.contains(oldIdx) {
                if oldIdx > runStart {
                    rebuiltText.append(nsText.substring(with: NSRange(location: runStart, length: oldIdx - runStart)))
                    rebuiltRects.append(contentsOf: charRects[runStart..<oldIdx])
                }
                runStart = oldIdx + 1
            }
        }
        if runStart < utf16Length {
            rebuiltText.append(nsText.substring(with: NSRange(location: runStart, length: utf16Length - runStart)))
            rebuiltRects.append(contentsOf: charRects[runStart..<utf16Length])
        }

        combinedText = rebuiltText as String
        charRects = rebuiltRects
        visualLineBreakOffsets = rebuiltBreakOffsets
    }

    private static func dominantLanguageCode(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1200)))
        return recognizer.dominantLanguage?.rawValue
    }

    private static func isDehyphenatedWordContinuation(
        previousLineEndIndex: Int?,
        nextLineStartIndex: Int,
        pageNS: NSString,
        pageNSLength: Int,
        combinedText: String
    ) -> Bool {
        guard let previousLineEndIndex,
              previousLineEndIndex == nextLineStartIndex,
              nextLineStartIndex > 0,
              nextLineStartIndex < pageNSLength,
              let lastCombinedScalar = combinedText.unicodeScalars.last,
              CharacterSet.letters.contains(lastCombinedScalar) else {
            return false
        }
        let prevUnit = pageNS.character(at: nextLineStartIndex - 1)
        let nextUnit = pageNS.character(at: nextLineStartIndex)
        guard !isWhitespace(prevUnit), !isNewline(prevUnit),
              !isWhitespace(nextUnit), !isNewline(nextUnit),
              let prevScalar = UnicodeScalar(prevUnit),
              let nextScalar = UnicodeScalar(nextUnit),
              CharacterSet.letters.contains(prevScalar),
              CharacterSet.letters.contains(nextScalar) else {
            return false
        }
        if CharacterSet.lowercaseLetters.contains(nextScalar) {
            return true
        }
        return CharacterSet.uppercaseLetters.contains(prevScalar)
            && CharacterSet.uppercaseLetters.contains(nextScalar)
    }

    private static func isPlausibleFallbackBounds(
        _ bounds: CGRect,
        withinLineBounds lineBounds: CGRect
    ) -> Bool {
        guard !bounds.isNull,
              !bounds.isInfinite,
              bounds.width > 0.01,
              bounds.height > 0.01 else {
            return false
        }
        guard !lineBounds.isNull,
              !lineBounds.isInfinite,
              lineBounds.width > 0.01,
              lineBounds.height > 0.01 else {
            return true
        }
        let verticalTolerance = max(lineBounds.height * 0.5, 4)
        let horizontalTolerance = max(lineBounds.height, 8)
        let expandedLine = lineBounds.insetBy(dx: -horizontalTolerance, dy: -verticalTolerance)
        return expandedLine.intersects(bounds)
    }

    private static func normalizeRect(
        _ rawBounds: CGRect,
        transform: CGAffineTransform,
        validCheck: CGRect,
        unitBounds: CGRect
    ) -> CGRect {
        guard !rawBounds.isNull,
              !rawBounds.isInfinite,
              rawBounds.width > 0.01,
              rawBounds.height > 0.01 else {
            return .zero
        }
        let normalized = rawBounds.applying(transform)
        guard normalized.width.isFinite,
              normalized.height.isFinite,
              normalized.origin.x.isFinite,
              normalized.origin.y.isFinite,
              normalized.width > 0.0001,
              normalized.height > 0.0001,
              normalized.intersects(validCheck) else {
            return .zero
        }
        let clamped = normalized.intersection(unitBounds)
        guard !clamped.isNull, clamped.width > 0.0001, clamped.height > 0.0001 else {
            return .zero
        }
        return clamped
    }

    private static func pageToNormalizedTransform(for cgPage: CGPDFPage) -> CGAffineTransform? {
        let mediaBox = cgPage.getBoxRect(.mediaBox)
        let cropBox = cgPage.getBoxRect(.cropBox)
        let intersected = cropBox.isEmpty ? mediaBox : cropBox.intersection(mediaBox)
        let box = intersected.isEmpty ? mediaBox : intersected

        let rotation = ((Int(cgPage.rotationAngle) % 360) + 360) % 360
        let visualSize: CGSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: abs(box.height), height: abs(box.width))
            : CGSize(width: abs(box.width), height: abs(box.height))

        guard visualSize.width > 0, visualSize.height > 0 else {
            return nil
        }

        let visualRect = CGRect(origin: .zero, size: visualSize)
        let pageToVisualBottomLeft = cgPage.getDrawingTransform(
            .cropBox,
            rect: visualRect,
            rotate: 0,
            preserveAspectRatio: true
        )
        let visualToNormalizedTopLeft = CGAffineTransform(translationX: 0, y: 1)
            .scaledBy(x: 1.0 / visualSize.width, y: -1.0 / visualSize.height)
        return pageToVisualBottomLeft.concatenating(visualToNormalizedTopLeft)
    }

    private static func buildVisualLines(
        nsText: NSString,
        utf16Length: Int,
        charRects: [CGRect],
        forcedLineBreakOffsets: IndexSet
    ) -> [ReaderPDFPageTextLine] {
        var lines: [ReaderPDFPageTextLine] = []
        var lineStart: Int?
        var lastVisibleIndex: Int?
        var lineRect: CGRect = .null

        func flushCurrentLine() {
            guard let start = lineStart,
                  let end = lastVisibleIndex,
                  !lineRect.isNull,
                  lineRect.width > 0,
                  lineRect.height > 0 else {
                lineStart = nil
                lastVisibleIndex = nil
                lineRect = .null
                return
            }
            lines.append(
                ReaderPDFPageTextLine(
                    range: NSRange(location: start, length: (end - start) + 1),
                    rect: lineRect
                )
            )
            lineStart = nil
            lastVisibleIndex = nil
            lineRect = .null
        }

        for idx in 0..<utf16Length {
            if forcedLineBreakOffsets.contains(idx) {
                flushCurrentLine()
            }
            let codeUnit = nsText.character(at: idx)
            if isNewline(codeUnit) {
                flushCurrentLine()
                continue
            }

            let rect = charRects[idx]
            guard rect.width > 0, rect.height > 0 else { continue }

            if lineStart == nil {
                lineStart = idx
                lastVisibleIndex = idx
                lineRect = rect
                continue
            }

            let maxHeight = max(lineRect.height, rect.height)
            let sameVerticalBand = abs(rect.midY - lineRect.midY) <= maxHeight * 0.65
            let horizontalGap = rect.minX - lineRect.maxX
            let reasonableHorizontalStep = rect.minX >= lineRect.minX - 0.025 && horizontalGap <= 0.14

            if sameVerticalBand && reasonableHorizontalStep {
                lastVisibleIndex = idx
                lineRect = lineRect.union(rect)
            } else {
                flushCurrentLine()
                lineStart = idx
                lastVisibleIndex = idx
                lineRect = rect
            }
        }

        flushCurrentLine()
        return lines
    }

    private static func isNewline(_ codeUnit: unichar) -> Bool {
        codeUnit == 0x000A || codeUnit == 0x000D || codeUnit == 0x2028 || codeUnit == 0x2029
    }

    private static func isWhitespace(_ codeUnit: unichar) -> Bool {
        codeUnit == 0x0020 || codeUnit == 0x0009 || codeUnit == 0x00A0
    }

    private static func isLineBreakHyphen(_ codeUnit: unichar) -> Bool {
        codeUnit == 0x002D || codeUnit == 0x00AD || codeUnit == 0x2010 || codeUnit == 0x2011
    }
}
