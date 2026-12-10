import CoreGraphics
import Foundation
import PhotosUI
import SwiftUI
import UIKit

struct BookBackgroundPickerSheet: View {
    let scope: BookBackgroundScope
    let partTitle: String?
    let targetAspectRatio: CGFloat
    let backgroundStore: AppBackgroundStore

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var loadedImage: UIImage?
    @State private var isLoadingPhoto = false
    @State private var loadErrorMessage: String?

    @MainActor
    init(
        scope: BookBackgroundScope,
        partTitle: String?,
        targetAspectRatio: CGFloat,
        backgroundStore: AppBackgroundStore
    ) {
        self.scope = scope
        self.partTitle = partTitle
        self.targetAspectRatio = max(0.3, targetAspectRatio)
        self.backgroundStore = backgroundStore
    }

    private var scopeTitle: String {
        switch scope {
        case .book:
            return "Book Background"
        case .part:
            if let partTitle, !partTitle.isEmpty {
                return "Background for “\(partTitle)”"
            }
            return "Part Background"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let loadedImage {
                    BookBackgroundCropView(
                        sourceImage: loadedImage,
                        targetAspectRatio: targetAspectRatio,
                        selectedPhotoItem: $selectedPhotoItem,
                        onApply: { croppedImage in
                            backgroundStore.setBackground(image: croppedImage, for: scope)
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.success)
                            dismiss()
                        }
                    )
                } else {
                    photoSelectionPrompt
                }
            }
            .navigationTitle(loadedImage == nil ? scopeTitle : "Crop Background")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                loadSelectedPhoto(from: newItem)
            }
        }
    }

    private var photoSelectionPrompt: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)

            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                Text("Choose a Background Photo")
                    .font(.title3.weight(.semibold))

                Text("Pick an image from your Photo Library and crop it to fit the reader background.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            if isLoadingPhoto {
                ProgressView("Loading photo…")
                    .padding(.top, 4)
            } else {
                PhotosPicker(
                    selection: $selectedPhotoItem,
                    matching: .images,
                    photoLibrary: .shared()
                ) {
                    Label("Choose from Photos", systemImage: "photo.badge.plus")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
            }

            if let loadErrorMessage {
                Text(loadErrorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadSelectedPhoto(from item: PhotosPickerItem) {
        isLoadingPhoto = true
        loadErrorMessage = nil

        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else {
                    loadErrorMessage = "Couldn’t load the selected photo."
                    isLoadingPhoto = false
                    return
                }
                withAnimation(.snappy(duration: 0.22)) {
                    loadedImage = image
                }
            } catch {
                loadErrorMessage = "Couldn’t load the selected photo."
            }
            isLoadingPhoto = false
        }
    }
}

private struct BookBackgroundCropView: View {
    let sourceImage: UIImage
    let targetAspectRatio: CGFloat
    @Binding var selectedPhotoItem: PhotosPickerItem?
    let onApply: (UIImage) -> Void

    @State private var normalizedCropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var isApplying = false

    private var currentImageAspectRatio: CGFloat {
        guard sourceImage.size.height > 0, sourceImage.size.width > 0 else { return 1 }
        return sourceImage.size.width / sourceImage.size.height
    }

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            let previewSize = fittedPreviewSize(for: containerSize)
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

            VStack(spacing: 20) {
                Spacer(minLength: 0)

                ZStack {
                    Image(uiImage: sourceImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: previewSize.width, height: previewSize.height)
                        .clipped()
                        .overlay {
                            BookBackgroundCropMaskView(
                                previewSize: previewSize,
                                normalizedCropRect: normalizedCropRect
                            )
                            .allowsHitTesting(false)
                        }
                        .clipShape(shape)
                        .overlay {
                            shape
                                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 8)

                    BookBackgroundCropOverlay(
                        previewSize: previewSize,
                        targetAspectRatio: targetAspectRatio,
                        normalizedCropRect: $normalizedCropRect
                    )
                    .frame(width: previewSize.width, height: previewSize.height)
                }
                .frame(width: previewSize.width, height: previewSize.height)

                Spacer(minLength: 0)

                HStack(spacing: 12) {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Text("Choose Another")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isApplying)

                    Button {
                        applyCroppedBackground()
                    } label: {
                        HStack(spacing: 8) {
                            if isApplying {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("Set Background")
                                    .fontWeight(.semibold)
                            }
                        }
                        .frame(minWidth: 150)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isApplying)
                }
                .padding(.bottom, 12)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(width: containerSize.width, height: containerSize.height)
        }
        .onAppear {
            resetInitialCropRect()
        }
        .onChange(of: sourceImage) { _, _ in
            resetInitialCropRect()
        }
    }

    private func fittedPreviewSize(for containerSize: CGSize) -> CGSize {
        let maxWidth = max(160, containerSize.width - 48)
        let maxHeight = max(160, containerSize.height - 120)
        let aspect = currentImageAspectRatio
        let widthLimitedHeight = maxWidth / aspect
        if widthLimitedHeight <= maxHeight {
            return CGSize(width: maxWidth.rounded(.down), height: widthLimitedHeight.rounded(.down))
        }
        return CGSize(width: (maxHeight * aspect).rounded(.down), height: maxHeight.rounded(.down))
    }

    private func resetInitialCropRect() {
        normalizedCropRect = BookBackgroundCropOverlay.initialNormalizedCropRect(
            imageAspectRatio: currentImageAspectRatio,
            targetAspectRatio: targetAspectRatio
        )
    }

    private func applyCroppedBackground() {
        guard !isApplying else { return }
        isApplying = true
        let cropRectToApply = normalizedCropRect
        let imageToCrop = sourceImage

        Task {
            let cropped = await Task.detached(priority: .userInitiated) {
                AppBackgroundStore.cropImage(imageToCrop, normalizedRect: cropRectToApply)
            }.value
            isApplying = false
            onApply(cropped)
        }
    }
}
