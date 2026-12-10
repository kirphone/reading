import Foundation

// MARK: - EPUB Container & OPF XML Parsers

nonisolated final class EPUBContainerParser: NSObject, XMLParserDelegate {
    private var rootFilePath: String?

    static func parseRootFilePath(from data: Data) -> String? {
        let delegate = EPUBContainerParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.rootFilePath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard rootFilePath == nil else { return }
        if elementName.lowercased() == "rootfile",
           let fullPath = attributeDict["full-path"],
           !fullPath.isEmpty {
            rootFilePath = fullPath
        }
    }
}

nonisolated struct EPUBOPFDocument: Sendable {
    struct ManifestItem: Sendable {
        let id: String
        let href: String
        let mediaType: String
        let properties: Set<String>

        var isImage: Bool {
            mediaType.lowercased().hasPrefix("image/") && !mediaType.lowercased().contains("svg")
        }

        var isHTMLDocument: Bool {
            let lower = mediaType.lowercased()
            return lower.contains("html") || lower.contains("xml")
        }
    }

    struct SpineRef: Sendable {
        let idref: String
        let isLinear: Bool
    }

    let manifestByID: [String: ManifestItem]
    let manifestItems: [ManifestItem]
    let metaCoverIDs: [String]
    let spineRefs: [SpineRef]
    let spineTocID: String?
    let guideCoverHrefs: [String]

    var spineIDRefs: [String] {
        spineRefs.map(\.idref)
    }

    var navManifestItem: ManifestItem? {
        manifestItems.first { $0.properties.contains("nav") }
    }

    var ncxManifestItem: ManifestItem? {
        if let spineTocID, let item = manifestByID[spineTocID] {
            return item
        }
        return manifestItems.first {
            $0.mediaType.lowercased().contains("dtbncx")
                || $0.href.lowercased().hasSuffix(".ncx")
        }
    }

    func coverImageHrefs() -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendIfNew(_ href: String) {
            if seen.insert(href).inserted {
                result.append(href)
            }
        }

        for item in manifestItems where item.properties.contains("cover-image") && item.isImage {
            appendIfNew(item.href)
        }

        for coverID in metaCoverIDs {
            if let item = manifestByID[coverID], item.isImage {
                appendIfNew(item.href)
            } else if coverID.contains(".") {
                appendIfNew(coverID)
            }
        }

        for href in guideCoverHrefs {
            let ext = (href as NSString).pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "webp", "gif"].contains(ext) {
                appendIfNew(href)
            }
        }

        for item in manifestItems where item.isImage {
            let idLower = item.id.lowercased()
            let hrefLower = item.href.lowercased()
            if idLower.contains("cover") || hrefLower.contains("cover") {
                appendIfNew(item.href)
            }
        }

        return result
    }

    func coverDocumentHrefs() -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendIfNew(_ href: String) {
            if seen.insert(href).inserted {
                result.append(href)
            }
        }

        for href in guideCoverHrefs {
            appendIfNew(href)
        }

        for coverID in metaCoverIDs {
            if let item = manifestByID[coverID], item.isHTMLDocument {
                appendIfNew(item.href)
            }
        }

        return result
    }

    func firstSpineHrefs(limit: Int) -> [String] {
        var result: [String] = []
        for idref in spineIDRefs {
            if let item = manifestByID[idref] {
                result.append(item.href)
                if result.count >= limit {
                    break
                }
            }
        }
        return result
    }
}

nonisolated final class EPUBOPFParser: NSObject, XMLParserDelegate {
    private var manifestByID: [String: EPUBOPFDocument.ManifestItem] = [:]
    private var manifestItems: [EPUBOPFDocument.ManifestItem] = []
    private var metaCoverIDs: [String] = []
    private var spineRefs: [EPUBOPFDocument.SpineRef] = []
    private var spineTocID: String?
    private var guideCoverHrefs: [String] = []

    static func parse(data: Data) -> EPUBOPFDocument? {
        let delegate = EPUBOPFParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()

        guard !delegate.manifestItems.isEmpty else { return nil }
        return EPUBOPFDocument(
            manifestByID: delegate.manifestByID,
            manifestItems: delegate.manifestItems,
            metaCoverIDs: delegate.metaCoverIDs,
            spineRefs: delegate.spineRefs,
            spineTocID: delegate.spineTocID,
            guideCoverHrefs: delegate.guideCoverHrefs
        )
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lowerName = elementName.lowercased()
        switch lowerName {
        case "meta":
            let name = attributeDict["name"]?.lowercased()
            if name == "cover", let content = attributeDict["content"], !content.isEmpty {
                metaCoverIDs.append(content)
            }

        case "item":
            guard let id = attributeDict["id"],
                  let href = attributeDict["href"],
                  !id.isEmpty,
                  !href.isEmpty else {
                return
            }
            let mediaType = attributeDict["media-type"] ?? ""
            let rawProperties = attributeDict["properties"] ?? ""
            let properties = Set(
                rawProperties
                    .split(whereSeparator: \.isWhitespace)
                    .map { String($0).lowercased() }
            )
            let item = EPUBOPFDocument.ManifestItem(
                id: id,
                href: href,
                mediaType: mediaType,
                properties: properties
            )
            manifestByID[id] = item
            manifestItems.append(item)

        case "spine":
            if let toc = attributeDict["toc"], !toc.isEmpty {
                spineTocID = toc
            }

        case "itemref":
            if let idref = attributeDict["idref"], !idref.isEmpty {
                let linearAttr = attributeDict["linear"]?.lowercased()
                let isLinear = linearAttr != "no"
                spineRefs.append(EPUBOPFDocument.SpineRef(idref: idref, isLinear: isLinear))
            }

        case "reference":
            let type = attributeDict["type"]?.lowercased()
            if type == "cover", let href = attributeDict["href"], !href.isEmpty {
                guideCoverHrefs.append(href)
            }

        default:
            break
        }
    }
}
