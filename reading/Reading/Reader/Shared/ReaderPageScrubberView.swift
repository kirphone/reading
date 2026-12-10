import CoreGraphics
import SwiftUI

struct ReaderPageScrubberView: View {
    private static let trackWidth: CGFloat = 68
    private static let trackHeight: CGFloat = 224
    private static let cornerRadius: CGFloat = 22

    @Binding var currentSpreadIndex: Int
    @Binding var isScrubbing: Bool
    let spreadCount: Int

    @State private var dragProgress: Double?
    @GestureState private var isDraggingScrubber = false

    private var normalizedSpreadProgress: Double {
        guard spreadCount > 1 else { return 0 }
        return min(max(Double(currentSpreadIndex) / Double(spreadCount - 1), 0), 1)
    }

    private var displayedProgress: Double {
        dragProgress ?? normalizedSpreadProgress
    }

    private var fillHeight: CGFloat {
        Self.trackHeight * displayedProgress
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        ZStack(alignment: .bottom) {
            shape
                .fill(.ultraThinMaterial)

            shape
                .fill(Color(white: 0.14, opacity: 0.68))

            Rectangle()
                .fill(Color.white)
                .frame(height: fillHeight)
        }
        .frame(width: Self.trackWidth, height: Self.trackHeight)
        .clipShape(shape)
        .overlay {
            shape
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 8)
        .contentShape(shape)
        .gesture(scrubberGesture)
        .onChange(of: isDraggingScrubber) { wasDragging, nowDragging in
            if wasDragging && !nowDragging && isScrubbing {
                withAnimation(.easeOut(duration: 0.14)) {
                    dragProgress = nil
                }
                isScrubbing = false
            }
        }
        .onDisappear {
            if isScrubbing || dragProgress != nil {
                dragProgress = nil
                isScrubbing = false
            }
        }
        .sensoryFeedback(.selection, trigger: currentSpreadIndex) { _, _ in
            isScrubbing
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page Scrubber")
        .accessibilityAdjustableAction { direction in
            guard spreadCount > 1 else { return }
            switch direction {
            case .increment:
                currentSpreadIndex = min(spreadCount - 1, currentSpreadIndex + 1)
            case .decrement:
                currentSpreadIndex = max(0, currentSpreadIndex - 1)
            @unknown default:
                break
            }
        }
    }

    private var scrubberGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($isDraggingScrubber) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard spreadCount > 1 else { return }
                if !isScrubbing {
                    isScrubbing = true
                }
                let progress = progress(forLocationY: value.location.y)
                dragProgress = progress
                let targetSpread = spreadIndex(for: progress)
                if currentSpreadIndex != targetSpread {
                    currentSpreadIndex = targetSpread
                }
            }
            .onEnded { value in
                guard spreadCount > 1 else {
                    dragProgress = nil
                    isScrubbing = false
                    return
                }
                let progress = progress(forLocationY: value.location.y)
                let targetSpread = spreadIndex(for: progress)
                if currentSpreadIndex != targetSpread {
                    currentSpreadIndex = targetSpread
                }
                withAnimation(.easeOut(duration: 0.14)) {
                    dragProgress = nil
                }
                isScrubbing = false
            }
    }

    private func progress(forLocationY y: CGFloat) -> Double {
        let rawProgress = 1.0 - Double(y / Self.trackHeight)
        return min(max(rawProgress, 0), 1)
    }

    private func spreadIndex(for progress: Double) -> Int {
        guard spreadCount > 1 else { return 0 }
        let rawIndex = Int((progress * Double(spreadCount - 1)).rounded())
        return min(max(rawIndex, 0), spreadCount - 1)
    }
}
