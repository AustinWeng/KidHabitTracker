import SwiftUI
import UIKit

/// Identifiable wrapper so callers can drive the crop sheet with
/// `fullScreenCover(item:)` — avoids the `Bool + optional payload` race we
/// saw with the edit-parent sheet.
struct CropImageHandle: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Modal sheet that lets the user manually pinch-to-zoom and drag-to-pan a
/// picked photo inside a circular mask before saving it as an avatar.
/// Emits the cropped square as JPEG `Data` via `onConfirm`.
struct PhotoCropSheet: View {
    let sourceImage: UIImage
    let onConfirm: (Data) -> Void
    let onCancel: () -> Void

    /// Side length of the on-screen crop square in points. The final output
    /// is rendered at 2x this for reasonable density.
    private let cropSide: CGFloat = 300

    /// Pixel size of the saved image. 512 is plenty for a 100pt avatar at 3x
    /// density and keeps the resulting Data well under CloudKit's per-record
    /// budget.
    private let outputSide: CGFloat = 512

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    /// Scale that fills the crop square when `scale == 1.0`, i.e. the
    /// `scaledToFill` factor for this particular image.
    private var fillScale: CGFloat {
        max(cropSide / sourceImage.size.width, cropSide / sourceImage.size.height)
    }

    /// Size the image occupies on screen at the current zoom.
    private var displaySize: CGSize {
        CGSize(
            width: sourceImage.size.width * fillScale * scale,
            height: sourceImage.size.height * fillScale * scale
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text("移動或縮放照片")
                    .font(.headline)

                cropStage
                    .frame(width: cropSide, height: cropSide)

                VStack(spacing: 8) {
                    HStack {
                        Image(systemName: "minus.magnifyingglass")
                            .foregroundStyle(.secondary)
                        Slider(value: $scale, in: 1.0...4.0) { editing in
                            if !editing { lastScale = scale }
                        }
                        Image(systemName: "plus.magnifyingglass")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal)

                    Text("也可以用雙指縮放、拖曳移動")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Button {
                    resetAdjustments()
                } label: {
                    Label("重設", systemImage: "arrow.counterclockwise")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)

                Spacer()
            }
            .padding(.top, 20)
            .navigationTitle("裁切照片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("確定") {
                        onConfirm(renderCroppedData())
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var cropStage: some View {
        ZStack {
            // Dark background outside the circle makes the crop region obvious.
            Color.black.opacity(0.05)

            Image(uiImage: sourceImage)
                .resizable()
                .scaledToFill()
                .frame(width: cropSide, height: cropSide)
                .scaleEffect(scale)
                .offset(offset)
                .clipped()

            Circle()
                .stroke(Color.white, lineWidth: 2)
                .shadow(color: .black.opacity(0.25), radius: 2)
                .frame(width: cropSide, height: cropSide)
        }
        .frame(width: cropSide, height: cropSide)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.gray.opacity(0.3), lineWidth: 1)
        )
        .gesture(
            SimultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = clampedScale(lastScale * value)
                    }
                    .onEnded { _ in
                        lastScale = scale
                        clampOffset()
                        lastOffset = offset
                    },
                DragGesture()
                    .onChanged { value in
                        offset = CGSize(
                            width: lastOffset.width + value.translation.width,
                            height: lastOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        clampOffset()
                        lastOffset = offset
                    }
            )
        )
    }

    private func clampedScale(_ raw: CGFloat) -> CGFloat {
        min(max(raw, 1.0), 4.0)
    }

    /// Keeps the photo inside the crop square — no blank gutter allowed.
    private func clampOffset() {
        let displayed = displaySize
        let maxX = max(0, (displayed.width - cropSide) / 2)
        let maxY = max(0, (displayed.height - cropSide) / 2)
        offset = CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func resetAdjustments() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }

    /// Draws the portion of the image currently visible inside the crop
    /// square into a `outputSide × outputSide` UIImage and returns its JPEG.
    ///
    /// The math: the image is rendered at `fillScale * scale` relative to its
    /// native pixel size, centered in the crop square, then shifted by
    /// `offset`. We map the crop square back onto the original image to find
    /// the source rectangle, then redraw it at `outputSide`.
    private func renderCroppedData() -> Data {
        let totalScale = fillScale * scale
        // Visible image size in points
        let visiblePixelWidth = cropSide / totalScale
        let visiblePixelHeight = cropSide / totalScale
        // Center of the crop square mapped back to image coordinates.
        let centerX = sourceImage.size.width / 2 - offset.width / totalScale
        let centerY = sourceImage.size.height / 2 - offset.height / totalScale
        let sourceRect = CGRect(
            x: centerX - visiblePixelWidth / 2,
            y: centerY - visiblePixelHeight / 2,
            width: visiblePixelWidth,
            height: visiblePixelHeight
        )

        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: outputSide, height: outputSide)
        )
        let rendered = renderer.image { _ in
            // Translate so that sourceRect maps to (0,0)-(outputSide,outputSide).
            let outputScale = outputSide / sourceRect.width
            let drawRect = CGRect(
                x: -sourceRect.origin.x * outputScale,
                y: -sourceRect.origin.y * outputScale,
                width: sourceImage.size.width * outputScale,
                height: sourceImage.size.height * outputScale
            )
            sourceImage.draw(in: drawRect)
        }

        return rendered.jpegData(compressionQuality: 0.85)
            ?? sourceImage.jpegData(compressionQuality: 0.85)
            ?? Data()
    }
}
