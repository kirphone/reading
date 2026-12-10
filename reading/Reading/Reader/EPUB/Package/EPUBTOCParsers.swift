import Foundation

// MARK: - EPUB 3 Navigation Document TOC Parser

nonisolated final class EPUBNavTOCParser: NSObject, XMLParserDelegate {
    private let baseDirectory: String
    private let spineIndexByLowerPath: [String: Int]

    private var insideTocNav = false
    private var navNestingDepth = 0
    private var olDepth = 0
    private var currentHref: String?
    private var currentAnchorText = ""
    private var items: [EPUBTOCItem] = []

    private init(baseDirectory: String, spineIndexByLowerPath: [String: Int]) {
        self.baseDirectory = baseDirectory
        self.spineIndexByLowerPath = spineIndexByLowerPath
    }

    static func parse(
        data: Data,
        baseDirectory: String,
        spineIndexByLowerPath: [String: Int]
    ) -> [EPUBTOCItem] {
        let delegate = EPUBNavTOCParser(
            baseDirectory: baseDirectory,
            spineIndexByLowerPath: spineIndexByLowerPath
        )
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()

        if !delegate.items.isEmpty {
            return delegate.items
        }
        return parseFallbackHTML(
            data: data,
            baseDirectory: baseDirectory,
            spineIndexByLowerPath: spineIndexByLowerPath
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if lower == "nav" {
            if insideTocNav {
                navNestingDepth += 1
            } else {
                let rawType = attributeDict["epub:type"] ?? attributeDict["type"] ?? ""
                let tokens = rawType
                    .lowercased()
                    .split(whereSeparator: \.isWhitespace)
                    .map(String.init)
                if tokens.contains("toc") {
                    insideTocNav = true
                    navNestingDepth = 1
                }
            }
            return
        }

        guard insideTocNav else { return }

        if lower == "ol" || lower == "ul" {
            olDepth += 1
        } else if lower == "a", let href = attributeDict["href"], !href.isEmpty {
            currentHref = href
            currentAnchorText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideTocNav && currentHref != nil {
            currentAnchorText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        guard insideTocNav else { return }

        if lower == "nav" {
            navNestingDepth -= 1
            if navNestingDepth <= 0 {
                insideTocNav = false
                navNestingDepth = 0
                olDepth = 0
            }
            return
        }

        if lower == "ol" || lower == "ul" {
            olDepth = max(0, olDepth - 1)
        } else if lower == "a", let href = currentHref {
            let cleanedTitle = Self.collapseWhitespace(currentAnchorText)
            if !cleanedTitle.isEmpty {
                let (rawPath, fragment) = EPUBPathResolver.splitFragment(from: href)
                let resolvedPath = EPUBPathResolver.resolveRelativePath(rawPath, baseDirectory: baseDirectory)
                let spineIndex = spineIndexByLowerPath[resolvedPath.lowercased()]
                if spineIndex != nil {
                    items.append(
                        EPUBTOCItem(
                            id: "nav.\(items.count)",
                            title: cleanedTitle,
                            resolvedPath: resolvedPath,
                            fragment: fragment,
                            spineIndex: spineIndex,
                            level: max(0, olDepth - 1)
                        )
                    )
                }
            }
            currentHref = nil
            currentAnchorText = ""
        }
    }

    private static func parseFallbackHTML(
        data: Data,
        baseDirectory: String,
        spineIndexByLowerPath: [String: Int]
    ) -> [EPUBTOCItem] {
        guard let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }

        // Extract the <nav ... epub:type="...toc..."> ... </nav> section if present.
        let navPattern = #"(?is)<nav\b[^>]*\b(?:epub:)?type\s*=\s*["'][^"']*\btoc\b[^"']*["'][^>]*>(.*?)</nav>"#
        let scopeHTML: String
        if let navRegex = try? NSRegularExpression(pattern: navPattern),
           let match = navRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let range = Range(match.range(at: 1), in: html) {
            scopeHTML = String(html[range])
        } else {
            scopeHTML = html
        }

        let anchorPattern = #"(?is)<a\b[^>]*\bhref\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#
        guard let anchorRegex = try? NSRegularExpression(pattern: anchorPattern) else {
            return []
        }

        let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#)
        let matches = anchorRegex.matches(in: scopeHTML, range: NSRange(scopeHTML.startIndex..., in: scopeHTML))
        var result: [EPUBTOCItem] = []

        for match in matches {
            guard let hrefRange = Range(match.range(at: 1), in: scopeHTML),
                  let textRange = Range(match.range(at: 2), in: scopeHTML) else {
                continue
            }
            let href = String(scopeHTML[hrefRange])
            var inner = String(scopeHTML[textRange])
            if let tagRegex {
                inner = tagRegex.stringByReplacingMatches(
                    in: inner,
                    range: NSRange(inner.startIndex..., in: inner),
                    withTemplate: " "
                )
            }
            let title = collapseWhitespace(decodeBasicHTMLEntities(inner))
            guard !title.isEmpty else { continue }

            let (rawPath, fragment) = EPUBPathResolver.splitFragment(from: href)
            let resolvedPath = EPUBPathResolver.resolveRelativePath(rawPath, baseDirectory: baseDirectory)
            guard let spineIndex = spineIndexByLowerPath[resolvedPath.lowercased()] else { continue }

            result.append(
                EPUBTOCItem(
                    id: "nav.\(result.count)",
                    title: title,
                    resolvedPath: resolvedPath,
                    fragment: fragment,
                    spineIndex: spineIndex,
                    level: 0
                )
            )
        }
        return result
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func decodeBasicHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}

// MARK: - EPUB 2 NCX TOC Parser

nonisolated final class EPUBNCXTOCParser: NSObject, XMLParserDelegate {
    private struct PendingNavPoint {
        let level: Int
        var title: String = ""
        var src: String?
        var emitted = false
    }

    private let baseDirectory: String
    private let spineIndexByLowerPath: [String: Int]

    private var insideNavMap = false
    private var stack: [PendingNavPoint] = []
    private var insideNavLabel = false
    private var insideText = false
    private var items: [EPUBTOCItem] = []

    private init(baseDirectory: String, spineIndexByLowerPath: [String: Int]) {
        self.baseDirectory = baseDirectory
        self.spineIndexByLowerPath = spineIndexByLowerPath
    }

    static func parse(
        data: Data,
        baseDirectory: String,
        spineIndexByLowerPath: [String: Int]
    ) -> [EPUBTOCItem] {
        let delegate = EPUBNCXTOCParser(
            baseDirectory: baseDirectory,
            spineIndexByLowerPath: spineIndexByLowerPath
        )
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if lower == "navmap" {
            insideNavMap = true
            return
        }
        guard insideNavMap else { return }

        switch lower {
        case "navpoint":
            // Emit parent before descending into nested child navPoints so reading order is preserved.
            emitTopIfReady()
            stack.append(PendingNavPoint(level: stack.count))

        case "navlabel":
            insideNavLabel = true

        case "text":
            if insideNavLabel {
                insideText = true
            }

        case "content":
            if !stack.isEmpty, let src = attributeDict["src"], !src.isEmpty {
                stack[stack.count - 1].src = src
                emitTopIfReady()
            }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideNavMap && insideNavLabel && insideText && !stack.isEmpty {
            stack[stack.count - 1].title.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        if lower == "navmap" {
            insideNavMap = false
            return
        }
        guard insideNavMap else { return }

        switch lower {
        case "text":
            insideText = false
        case "navlabel":
            insideNavLabel = false
            emitTopIfReady()
        case "navpoint":
            emitTopIfReady()
            if !stack.isEmpty {
                stack.removeLast()
            }
        default:
            break
        }
    }

    private func emitTopIfReady() {
        guard !stack.isEmpty else { return }
        let idx = stack.count - 1
        guard !stack[idx].emitted, let src = stack[idx].src else { return }
        let cleanedTitle = stack[idx].title
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !cleanedTitle.isEmpty else { return }

        stack[idx].emitted = true
        let (rawPath, fragment) = EPUBPathResolver.splitFragment(from: src)
        let resolvedPath = EPUBPathResolver.resolveRelativePath(rawPath, baseDirectory: baseDirectory)
        guard let spineIndex = spineIndexByLowerPath[resolvedPath.lowercased()] else { return }

        items.append(
            EPUBTOCItem(
                id: "ncx.\(items.count)",
                title: cleanedTitle,
                resolvedPath: resolvedPath,
                fragment: fragment,
                spineIndex: spineIndex,
                level: stack[idx].level
            )
        )
    }
}
