import Compression
import Foundation

// MARK: - Minimal EPUB ZIP Archive Reader

nonisolated final class EPUBZipArchive {
    private struct Entry {
        let path: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    private static let eocdSignature: UInt32 = 0x0605_4b50
    private static let centralDirectorySignature: UInt32 = 0x0201_4b50
    private static let localHeaderSignature: UInt32 = 0x0403_4b50
    private static let maxEntrySize: UInt64 = 48 * 1024 * 1024

    private let fileURL: URL
    private let entriesByPath: [String: Entry]
    private let lowercasePathMap: [String: String]
    let allPaths: [String]

    init?(url: URL) {
        self.fileURL = url

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(), fileSize >= 22 else {
            return nil
        }

        let maxTailSize: UInt64 = min(fileSize, 65_557)
        let tailOffset = fileSize - maxTailSize
        guard (try? handle.seek(toOffset: tailOffset)) != nil,
              let tailData = try? handle.read(upToCount: Int(maxTailSize)),
              tailData.count >= 22 else {
            return nil
        }

        guard let eocdLocalOffset = Self.findEOCDOffset(in: tailData) else {
            return nil
        }

        let centralDirectorySize = UInt64(tailData.readUInt32LE(at: eocdLocalOffset + 12))
        let centralDirectoryOffset = UInt64(tailData.readUInt32LE(at: eocdLocalOffset + 16))
        guard centralDirectoryOffset + centralDirectorySize <= fileSize,
              centralDirectorySize <= 32 * 1024 * 1024 else {
            return nil
        }

        guard (try? handle.seek(toOffset: centralDirectoryOffset)) != nil,
              let centralData = try? handle.read(upToCount: Int(centralDirectorySize)),
              centralData.count == Int(centralDirectorySize) else {
            return nil
        }

        var entries: [String: Entry] = [:]
        var lowercaseMap: [String: String] = [:]
        var orderedPaths: [String] = []

        var cursor = 0
        while cursor + 46 <= centralData.count {
            guard centralData.readUInt32LE(at: cursor) == Self.centralDirectorySignature else {
                break
            }

            let compressionMethod = centralData.readUInt16LE(at: cursor + 10)
            let compressedSize = UInt64(centralData.readUInt32LE(at: cursor + 20))
            let uncompressedSize = UInt64(centralData.readUInt32LE(at: cursor + 24))
            let fileNameLength = Int(centralData.readUInt16LE(at: cursor + 28))
            let extraLength = Int(centralData.readUInt16LE(at: cursor + 30))
            let commentLength = Int(centralData.readUInt16LE(at: cursor + 32))
            let localHeaderOffset = UInt64(centralData.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let nextCursor = nameStart + fileNameLength + extraLength + commentLength
            guard nextCursor <= centralData.count else { break }

            let nameData = centralData[nameStart..<(nameStart + fileNameLength)]
            let rawName = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            let normalizedName = Self.normalizePath(rawName)

            if !normalizedName.isEmpty {
                let entry = Entry(
                    path: normalizedName,
                    compressionMethod: compressionMethod,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localHeaderOffset
                )
                entries[normalizedName] = entry
                lowercaseMap[normalizedName.lowercased()] = normalizedName
                orderedPaths.append(normalizedName)
            }

            cursor = nextCursor
        }

        guard !entries.isEmpty else { return nil }
        self.entriesByPath = entries
        self.lowercasePathMap = lowercaseMap
        self.allPaths = orderedPaths
    }

    func contains(path: String) -> Bool {
        resolveEntry(forPath: path) != nil
    }

    func readData(forPath path: String) -> Data? {
        guard let entry = resolveEntry(forPath: path) else { return nil }
        guard entry.compressedSize <= Self.maxEntrySize,
              entry.uncompressedSize <= Self.maxEntrySize else {
            return nil
        }

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return nil
        }
        defer { try? handle.close() }

        guard (try? handle.seek(toOffset: entry.localHeaderOffset)) != nil,
              let localHeader = try? handle.read(upToCount: 30),
              localHeader.count == 30,
              localHeader.readUInt32LE(at: 0) == Self.localHeaderSignature else {
            return nil
        }

        let localNameLength = UInt64(localHeader.readUInt16LE(at: 26))
        let localExtraLength = UInt64(localHeader.readUInt16LE(at: 28))
        let payloadOffset = entry.localHeaderOffset + 30 + localNameLength + localExtraLength

        guard (try? handle.seek(toOffset: payloadOffset)) != nil else {
            return nil
        }

        let payloadData: Data
        if entry.compressedSize == 0 {
            payloadData = Data()
        } else {
            guard let read = try? handle.read(upToCount: Int(entry.compressedSize)),
                  read.count == Int(entry.compressedSize) else {
                return nil
            }
            payloadData = read
        }

        switch entry.compressionMethod {
        case 0:
            return payloadData
        case 8:
            return Self.inflateRawDeflate(payloadData)
        default:
            return nil
        }
    }

    private func resolveEntry(forPath path: String) -> Entry? {
        let normalized = Self.normalizePath(path)
        if let direct = entriesByPath[normalized] {
            return direct
        }
        if let mapped = lowercasePathMap[normalized.lowercased()] {
            return entriesByPath[mapped]
        }
        return nil
    }

    private static func normalizePath(_ path: String) -> String {
        var result = path.replacingOccurrences(of: "\\", with: "/")
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        return result
    }

    private static func findEOCDOffset(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        for offset in stride(from: data.count - 22, through: 0, by: -1) {
            if data.readUInt32LE(at: offset) == eocdSignature {
                let commentLength = Int(data.readUInt16LE(at: offset + 20))
                if offset + 22 + commentLength == data.count {
                    return offset
                }
            }
        }
        return nil
    }

    private static func inflateRawDeflate(_ compressedData: Data) -> Data? {
        if compressedData.isEmpty {
            return Data()
        }

        var output = Data()
        var exceededLimit = false

        do {
            let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
                guard let chunk else { return }
                if output.count + chunk.count > Int(Self.maxEntrySize) {
                    exceededLimit = true
                    return
                }
                output.append(chunk)
            }

            let chunkSize = 64 * 1024
            var offset = compressedData.startIndex
            while offset < compressedData.endIndex {
                let end = min(offset + chunkSize, compressedData.endIndex)
                try filter.write(compressedData[offset..<end])
                if exceededLimit {
                    return nil
                }
                offset = end
            }
            try filter.finalize()
        } catch {
            return nil
        }

        return exceededLimit ? nil : output
    }
}

nonisolated private extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        let base = startIndex + offset
        let b0 = UInt16(self[base])
        let b1 = UInt16(self[base + 1]) << 8
        return b0 | b1
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        let b0 = UInt32(self[base])
        let b1 = UInt32(self[base + 1]) << 8
        let b2 = UInt32(self[base + 2]) << 16
        let b3 = UInt32(self[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
