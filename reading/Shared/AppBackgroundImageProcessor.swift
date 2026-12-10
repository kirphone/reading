import CoreGraphics
import Foundation
import UIKit

extension AppBackgroundStore {
    /// Crops `image` to the given normalized rectangle (`0...1` in both axes) while preserving visual orientation.
    nonisolated static func cropImage(_ image: UIImage, normalizedRect: CGRect) -> UIImage {
        let clampedX = min(max(normalizedRect.minX, 0), 1)
        let clampedY = min(max(normalizedRect.minY, 0), 1)
        let clampedWidth = min(max(normalizedRect.width, 0.01), 1 - clampedX)
        let clampedHeight = min(max(normalizedRect.height, 0.01), 1 - clampedY)

        if clampedX <= 0.001 && clampedY <= 0.001 && clampedWidth >= 0.998 && clampedHeight >= 0.998 {
            return image
        }

        if image.imageOrientation == .up, let cgImage = image.cgImage {
            let pixelWidth = CGFloat(cgImage.width)
            let pixelHeight = CGFloat(cgImage.height)
            let rawCropRect = CGRect(
                x: (clampedX * pixelWidth).rounded(),
                y: (clampedY * pixelHeight).rounded(),
                width: max(1, (clampedWidth * pixelWidth).rounded()),
                height: max(1, (clampedHeight * pixelHeight).rounded())
            )
            let boundedCropRect = rawCropRect.intersection(
                CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
            )
            if !boundedCropRect.isEmpty, let croppedCG = cgImage.cropping(to: boundedCropRect) {
                return UIImage(cgImage: croppedCG, scale: image.scale, orientation: .up)
            }
        }

        let fullPixelWidth = image.size.width * image.scale
        let fullPixelHeight = image.size.height * image.scale
        guard fullPixelWidth > 0, fullPixelHeight > 0 else { return image }

        let rawOutputWidth = max(1, clampedWidth * fullPixelWidth)
        let rawOutputHeight = max(1, clampedHeight * fullPixelHeight)
        let maxDimension: CGFloat = 2800
        let scaleDown = min(1, maxDimension / max(rawOutputWidth, rawOutputHeight))

        let outputSize = CGSize(
            width: max(1, (rawOutputWidth * scaleDown).rounded()),
            height: max(1, (rawOutputHeight * scaleDown).rounded())
        )
        let drawFullWidth = fullPixelWidth * scaleDown
        let drawFullHeight = fullPixelHeight * scaleDown

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        return renderer.image { _ in
            image.draw(
                in: CGRect(
                    x: -clampedX * drawFullWidth,
                    y: -clampedY * drawFullHeight,
                    width: drawFullWidth,
                    height: drawFullHeight
                )
            )
        }
    }

    nonisolated static func encodeBackgroundJPEG(_ image: UIImage) -> Data? {
        let maxDimension: CGFloat = 2800
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longestSide = max(pixelWidth, pixelHeight)

        if longestSide > maxDimension, longestSide > 0 {
            let scaleFactor = maxDimension / longestSide
            let targetSize = CGSize(
                width: (pixelWidth * scaleFactor).rounded(),
                height: (pixelHeight * scaleFactor).rounded()
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            return resized.jpegData(compressionQuality: 0.90)
        }

        return image.jpegData(compressionQuality: 0.90)
    }

    nonisolated static func removeFiles(named fileNames: [String], in directoryURL: URL) {
        for fileName in fileNames {
            let fileURL = directoryURL.appending(path: fileName, directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    nonisolated static func loadMetadata(from url: URL) -> AppBackgroundMetadata {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppBackgroundMetadata.self, from: data) else {
            return AppBackgroundMetadata()
        }
        return decoded
    }

    nonisolated static func persistMetadata(_ metadata: AppBackgroundMetadata, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(metadata)
            try data.write(to: url, options: .atomic)
        } catch {
            assertionFailure("Failed to persist app background metadata: \(error)")
        }
    }
}
