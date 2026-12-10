import CoreGraphics
import SwiftUI

struct BookBackgroundCropMaskView: View {
    let previewSize: CGSize
    let normalizedCropRect: CGRect

    var body: some View {
        let cropRect = CGRect(
            x: normalizedCropRect.minX * previewSize.width,
            y: normalizedCropRect.minY * previewSize.height,
            width: normalizedCropRect.width * previewSize.width,
            height: normalizedCropRect.height * previewSize.height
        )

        Canvas { context, size in
            var path = Path()
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(cropRect)
            context.fill(path, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
        }
        .frame(width: previewSize.width, height: previewSize.height)
    }
}

struct BookBackgroundCropOverlay: View {
    private enum Corner: CaseIterable {
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    let previewSize: CGSize
    let targetAspectRatio: CGFloat
    @Binding var normalizedCropRect: CGRect

    @State private var moveStartRect: CGRect?
    @State private var cornerStartRect: CGRect?
    @State private var pinchStartRect: CGRect?

    private let coordinateSpaceName = "bookBackgroundCropSpace"

    static func initialNormalizedCropRect(
        imageAspectRatio: CGFloat,
        targetAspectRatio: CGFloat
    ) -> CGRect {
        guard imageAspectRatio > 0, targetAspectRatio > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let normWidth: CGFloat
        let normHeight: CGFloat
        if imageAspectRatio > targetAspectRatio {
            normHeight = 1.0
            normWidth = min(1.0, targetAspectRatio / imageAspectRatio)
        } else {
            normWidth = 1.0
            normHeight = min(1.0, imageAspectRatio / targetAspectRatio)
        }
        return CGRect(
            x: (1.0 - normWidth) * 0.5,
            y: (1.0 - normHeight) * 0.5,
            width: normWidth,
            height: normHeight
        )
    }

    private var cropRect: CGRect {
        CGRect(
            x: normalizedCropRect.minX * previewSize.width,
            y: normalizedCropRect.minY * previewSize.height,
            width: normalizedCropRect.width * previewSize.width,
            height: normalizedCropRect.height * previewSize.height
        )
    }

    private var maxCropSize: CGSize {
        guard previewSize.width > 0, previewSize.height > 0, targetAspectRatio > 0 else {
            return previewSize
        }
        if previewSize.width / previewSize.height > targetAspectRatio {
            return CGSize(width: previewSize.height * targetAspectRatio, height: previewSize.height)
        }
        return CGSize(width: previewSize.width, height: previewSize.width / targetAspectRatio)
    }

    private var minCropSize: CGSize {
        let maxSide = maxCropSize
        let shorterMax = max(1, min(maxSide.width, maxSide.height))
        let minScale = max(0.22, min(1.0, 56.0 / shorterMax))
        return CGSize(width: maxSide.width * minScale, height: maxSide.height * minScale)
    }

    var body: some View {
        let rect = cropRect

        ZStack(alignment: .topLeading) {
            ZStack {
                cropGrid(size: rect.size)

                Rectangle()
                    .stroke(.white, lineWidth: 1.5)
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .position(x: rect.midX, y: rect.midY)
            .gesture(moveGesture)
            .simultaneousGesture(pinchGesture)

            ForEach(Corner.allCases, id: \.self) { corner in
                cornerHandle(for: corner, cropRect: rect)
            }
        }
        .frame(width: previewSize.width, height: previewSize.height)
        .coordinateSpace(name: coordinateSpaceName)
    }

    private func cropGrid(size: CGSize) -> some View {
        Path { path in
            let thirdW = size.width / 3
            let thirdH = size.height / 3
            for i in 1...2 {
                let x = thirdW * CGFloat(i)
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))

                let y = thirdH * CGFloat(i)
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(.white.opacity(0.35), lineWidth: 0.5)
        .allowsHitTesting(false)
    }

    private func cornerHandle(for corner: Corner, cropRect: CGRect) -> some View {
        let point: CGPoint = switch corner {
        case .topLeft:
            CGPoint(x: cropRect.minX, y: cropRect.minY)
        case .topRight:
            CGPoint(x: cropRect.maxX, y: cropRect.minY)
        case .bottomLeft:
            CGPoint(x: cropRect.minX, y: cropRect.maxY)
        case .bottomRight:
            CGPoint(x: cropRect.maxX, y: cropRect.maxY)
        }

        let armLength: CGFloat = min(18, min(cropRect.width, cropRect.height) * 0.35)

        return ZStack {
            cornerBracketPath(for: corner, armLength: armLength)
                .stroke(.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .position(point)
        .gesture(cornerResizeGesture(for: corner))
    }

    private func cornerBracketPath(for corner: Corner, armLength: CGFloat) -> Path {
        let center: CGFloat = 22
        return Path { path in
            switch corner {
            case .topLeft:
                path.move(to: CGPoint(x: center, y: center + armLength))
                path.addLine(to: CGPoint(x: center, y: center))
                path.addLine(to: CGPoint(x: center + armLength, y: center))
            case .topRight:
                path.move(to: CGPoint(x: center - armLength, y: center))
                path.addLine(to: CGPoint(x: center, y: center))
                path.addLine(to: CGPoint(x: center, y: center + armLength))
            case .bottomLeft:
                path.move(to: CGPoint(x: center, y: center - armLength))
                path.addLine(to: CGPoint(x: center, y: center))
                path.addLine(to: CGPoint(x: center + armLength, y: center))
            case .bottomRight:
                path.move(to: CGPoint(x: center - armLength, y: center))
                path.addLine(to: CGPoint(x: center, y: center))
                path.addLine(to: CGPoint(x: center, y: center - armLength))
            }
        }
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                let start = moveStartRect ?? cropRect
                if moveStartRect == nil {
                    moveStartRect = start
                }

                let maxX = max(0, previewSize.width - start.width)
                let maxY = max(0, previewSize.height - start.height)
                let newX = min(max(0, start.minX + value.translation.width), maxX)
                let newY = min(max(0, start.minY + value.translation.height), maxY)

                let movedRect = CGRect(x: newX, y: newY, width: start.width, height: start.height)
                normalizedCropRect = normalize(movedRect)
            }
            .onEnded { _ in
                moveStartRect = nil
            }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = pinchStartRect ?? cropRect
                if pinchStartRect == nil {
                    pinchStartRect = start
                }

                let clampedWidth = min(
                    max(start.width * value.magnification, minCropSize.width),
                    maxCropSize.width
                )
                let clampedHeight = clampedWidth / targetAspectRatio

                let rawX = start.midX - clampedWidth * 0.5
                let rawY = start.midY - clampedHeight * 0.5
                let clampedX = min(max(0, rawX), max(0, previewSize.width - clampedWidth))
                let clampedY = min(max(0, rawY), max(0, previewSize.height - clampedHeight))

                let scaledRect = CGRect(
                    x: clampedX,
                    y: clampedY,
                    width: clampedWidth,
                    height: clampedHeight
                )
                normalizedCropRect = normalize(scaledRect)
            }
            .onEnded { _ in
                pinchStartRect = nil
            }
    }

    private func cornerResizeGesture(for corner: Corner) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                let start = cornerStartRect ?? cropRect
                if cornerStartRect == nil {
                    cornerStartRect = start
                }

                let dx = value.translation.width
                let dy = value.translation.height
                let aspect = targetAspectRatio

                let anchorX: CGFloat
                let anchorY: CGFloat
                let availableW: CGFloat
                let availableH: CGFloat
                let proposedW: CGFloat
                let proposedH: CGFloat

                switch corner {
                case .topLeft:
                    anchorX = start.maxX
                    anchorY = start.maxY
                    availableW = anchorX
                    availableH = anchorY
                    proposedW = anchorX - (start.minX + dx)
                    proposedH = anchorY - (start.minY + dy)

                case .topRight:
                    anchorX = start.minX
                    anchorY = start.maxY
                    availableW = previewSize.width - anchorX
                    availableH = anchorY
                    proposedW = (start.maxX + dx) - anchorX
                    proposedH = anchorY - (start.minY + dy)

                case .bottomLeft:
                    anchorX = start.maxX
                    anchorY = start.minY
                    availableW = anchorX
                    availableH = previewSize.height - anchorY
                    proposedW = anchorX - (start.minX + dx)
                    proposedH = (start.maxY + dy) - anchorY

                case .bottomRight:
                    anchorX = start.minX
                    anchorY = start.minY
                    availableW = previewSize.width - anchorX
                    availableH = previewSize.height - anchorY
                    proposedW = (start.maxX + dx) - anchorX
                    proposedH = (start.maxY + dy) - anchorY
                }

                let maxAllowedW = min(availableW, availableH * aspect, maxCropSize.width)
                let minAllowedW = min(minCropSize.width, maxAllowedW)

                // Project drag onto the aspect-ratio diagonal so horizontal, vertical, and diagonal drags all feel smooth.
                let projectedH = (proposedW * aspect + proposedH) / (aspect * aspect + 1)
                let projectedW = projectedH * aspect
                let finalW = min(max(projectedW, minAllowedW), maxAllowedW)
                let finalH = finalW / aspect

                let resizedRect: CGRect = switch corner {
                case .topLeft:
                    CGRect(x: anchorX - finalW, y: anchorY - finalH, width: finalW, height: finalH)
                case .topRight:
                    CGRect(x: anchorX, y: anchorY - finalH, width: finalW, height: finalH)
                case .bottomLeft:
                    CGRect(x: anchorX - finalW, y: anchorY, width: finalW, height: finalH)
                case .bottomRight:
                    CGRect(x: anchorX, y: anchorY, width: finalW, height: finalH)
                }

                normalizedCropRect = normalize(resizedRect)
            }
            .onEnded { _ in
                cornerStartRect = nil
            }
    }

    private func normalize(_ rect: CGRect) -> CGRect {
        guard previewSize.width > 0, previewSize.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let x = min(max(rect.minX / previewSize.width, 0), 1)
        let y = min(max(rect.minY / previewSize.height, 0), 1)
        let w = min(max(rect.width / previewSize.width, 0.01), 1 - x)
        let h = min(max(rect.height / previewSize.height, 0.01), 1 - y)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
