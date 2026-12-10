import Foundation

struct PendingBookAttachment: Identifiable, @unchecked Sendable {
    let id = UUID()
    let provider: NSItemProvider
    let format: ReadingShareBookFormat
    let matchedTypeIdentifier: String
    let suggestedName: String?
    let discoveredFileName: String?
    let resolvedFileURL: URL?
    let stagedFileURL: URL?

    nonisolated static func sanitizedRawName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("NSIRD_") else { return nil }
        return trimmed
    }

    nonisolated static func stripBookExtension(
        from rawName: String,
        format: ReadingShareBookFormat
    ) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let expectedSuffix = ".\(format.fileExtension)"
        if lower.hasSuffix(expectedSuffix) {
            return String(trimmed.dropLast(expectedSuffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for suffix in [".pdf", ".epub", ".djvu", ".djv"] {
            if lower.hasSuffix(suffix) {
                return String(trimmed.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    nonisolated var suggestedTitle: String {
        let candidates: [String?] = [
            discoveredFileName,
            resolvedFileURL?.lastPathComponent,
            suggestedName
        ]
        for candidate in candidates {
            if let clean = Self.sanitizedRawName(candidate) {
                let stripped = Self.stripBookExtension(from: clean, format: format)
                if !stripped.isEmpty {
                    return stripped
                }
            }
        }
        return "Book"
    }

    nonisolated var displayFileName: String {
        "\(suggestedTitle).\(format.fileExtension)"
    }
}
