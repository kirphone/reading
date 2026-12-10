import CoreGraphics
import SwiftUI

struct ReaderSavedPageActionPopover: View {
    let saveTitle: String
    let clearTitle: String?
    let onSave: () -> Void
    let onClear: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSave) {
                Text(saveTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let clearTitle, let onClear {
                Divider()

                Button(role: .destructive, action: onClear) {
                    Text(clearTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(minWidth: clearTitle != nil ? 210 : nil)
        .fixedSize()
        .presentationCompactAdaptation(.popover)
    }
}

struct ReaderBackgroundScopePopover: View {
    let activePart: BookPart?
    let hasBookBackground: Bool
    let hasActivePartBackground: Bool
    let onSelectBook: () -> Void
    let onSelectCurrentPart: () -> Void
    let onResetBackground: () -> Void

    private var canReset: Bool {
        hasActivePartBackground || hasBookBackground
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelectBook) {
                HStack(spacing: 10) {
                    Image(systemName: "book")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    Text("Entire Book")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 12)
                    if hasBookBackground {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.green)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let activePart {
                Divider()

                Button(action: onSelectCurrentPart) {
                    HStack(spacing: 10) {
                        Image(systemName: "bookmark")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Current Part")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(activePart.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        if hasActivePartBackground {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if canReset {
                Divider()

                Button(role: .destructive, action: onResetBackground) {
                    HStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.subheadline.weight(.medium))
                            .frame(width: 20)
                        Text(hasActivePartBackground ? "Reset Part Background" : "Reset Book Background")
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(minWidth: 230)
        .fixedSize()
    }
}

private struct VerticalLabeledScrubberTrack: View {
    static let width: CGFloat = 68
    static let height: CGFloat = 224
    static let cornerRadius: CGFloat = 22

    let fillProgress: Double
    let topLabel: String
    let centerLabel: String
    let bottomLabel: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        ZStack(alignment: .bottom) {
            shape
                .fill(.ultraThinMaterial)

            shape
                .fill(Color(white: 0.14, opacity: 0.68))

            Rectangle()
                .fill(Color.white)
                .frame(height: Self.height * fillProgress)
        }
        .overlay {
            VStack {
                Text(topLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.top, 10)

                Spacer()

                Text(centerLabel)
                    .font(.caption.weight(.bold).monospacedDigit())

                Spacer()

                Text(bottomLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.bottom, 10)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
            .allowsHitTesting(false)
        }
        .frame(width: Self.width, height: Self.height)
        .clipShape(shape)
        .overlay {
            shape
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 8)
        .contentShape(shape)
    }
}

struct ReaderBackgroundOpacityScrubberView: View {
    @Binding var opacity: Double
    @State private var dragOpacity: Double?

    private var displayedOpacity: Double {
        min(max(dragOpacity ?? opacity, 0), 1)
    }

    private var percentageValue: Int {
        Int((displayedOpacity * 100).rounded())
    }

    var body: some View {
        VerticalLabeledScrubberTrack(
            fillProgress: displayedOpacity,
            topLabel: "100",
            centerLabel: "\(percentageValue)%",
            bottomLabel: "0"
        )
        .gesture(opacityGesture)
        .sensoryFeedback(.selection, trigger: percentageValue / 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Background Opacity")
        .accessibilityValue("\(percentageValue)%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                opacity = min(1.0, opacity + 0.05)
            case .decrement:
                opacity = max(0.0, opacity - 0.05)
            @unknown default:
                break
            }
        }
    }

    private var opacityGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let newOpacity = opacityValue(forLocationY: value.location.y)
                dragOpacity = newOpacity
                opacity = newOpacity
            }
            .onEnded { value in
                let newOpacity = opacityValue(forLocationY: value.location.y)
                opacity = newOpacity
                withAnimation(.easeOut(duration: 0.14)) {
                    dragOpacity = nil
                }
            }
    }

    private func opacityValue(forLocationY y: CGFloat) -> Double {
        let raw = 1.0 - Double(y / VerticalLabeledScrubberTrack.height)
        return min(max(raw, 0), 1)
    }
}

struct ReaderFontSizeScrubberView: View {
    @Binding var fontSize: Int
    @Binding var isScrubbing: Bool
    let minFontSize: Int
    let maxFontSize: Int

    @State private var dragProgress: Double?

    private var clampedRangeSpan: Double {
        Double(max(1, maxFontSize - minFontSize))
    }

    private var clampedFontSize: Int {
        min(max(fontSize, minFontSize), maxFontSize)
    }

    private var normalizedFontSizeProgress: Double {
        min(max(Double(clampedFontSize - minFontSize) / clampedRangeSpan, 0), 1)
    }

    private var displayedProgress: Double {
        min(max(dragProgress ?? normalizedFontSizeProgress, 0), 1)
    }

    var body: some View {
        VerticalLabeledScrubberTrack(
            fillProgress: displayedProgress,
            topLabel: "\(maxFontSize)",
            centerLabel: "\(clampedFontSize)",
            bottomLabel: "\(minFontSize)"
        )
        .gesture(fontSizeGesture)
        .sensoryFeedback(.selection, trigger: clampedFontSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Font Size")
        .accessibilityValue("\(clampedFontSize)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                fontSize = min(maxFontSize, clampedFontSize + 1)
            case .decrement:
                fontSize = max(minFontSize, clampedFontSize - 1)
            @unknown default:
                break
            }
        }
    }

    private var fontSizeGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !isScrubbing {
                    isScrubbing = true
                }
                let progress = progressValue(forLocationY: value.location.y)
                dragProgress = progress
                let targetSize = fontSize(forProgress: progress)
                if fontSize != targetSize {
                    fontSize = targetSize
                }
            }
            .onEnded { value in
                let progress = progressValue(forLocationY: value.location.y)
                let targetSize = fontSize(forProgress: progress)
                if fontSize != targetSize {
                    fontSize = targetSize
                }
                isScrubbing = false
                withAnimation(.easeOut(duration: 0.14)) {
                    dragProgress = nil
                }
            }
    }

    private func progressValue(forLocationY y: CGFloat) -> Double {
        let raw = 1.0 - Double(y / VerticalLabeledScrubberTrack.height)
        return min(max(raw, 0), 1)
    }

    private func fontSize(forProgress progress: Double) -> Int {
        let raw = Double(minFontSize) + progress * clampedRangeSpan
        return min(max(Int(raw.rounded()), minFontSize), maxFontSize)
    }
}

struct ReaderAddPartPopover: View {
    private enum SpreadPageSide: Hashable {
        case left
        case right
    }

    let leftPageIndex: Int
    let rightPageIndex: Int?
    let onAdd: (String, Int) -> Void
    let onCancel: () -> Void

    @State private var partTitle = ""
    @State private var selectedSide: SpreadPageSide = .left
    @FocusState private var isTitleFocused: Bool

    private var trimmedTitle: String {
        partTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedPageIndex: Int {
        switch selectedSide {
        case .left:
            leftPageIndex
        case .right:
            rightPageIndex ?? leftPageIndex
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            TextField("Part Title", text: $partTitle)
                .textFieldStyle(.roundedBorder)
                .focused($isTitleFocused)
                .submitLabel(.done)
                .onSubmit {
                    submitIfValid()
                }

            if let rightPageIndex {
                Picker("Starting Page", selection: $selectedSide) {
                    Text("Left (\(leftPageIndex + 1))")
                        .tag(SpreadPageSide.left)
                    Text("Right (\(rightPageIndex + 1))")
                        .tag(SpreadPageSide.right)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack(spacing: 10) {
                Button {
                    submitIfValid()
                } label: {
                    Text("Add")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(trimmedTitle.isEmpty)

                Button {
                    onCancel()
                } label: {
                    Text("Cancel")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
            }
        }
        .padding(16)
        .frame(width: 280)
        .onAppear {
            isTitleFocused = true
        }
    }

    private func submitIfValid() {
        guard !trimmedTitle.isEmpty else { return }
        onAdd(trimmedTitle, selectedPageIndex)
    }
}
