import LinksKit
import PhotosUI
import SwiftUI
import UIKit

struct ProfilePhotoCropView: View {
    struct Photo: Identifiable {
        let id = UUID()
        let data: Data
        let image: UIImage

        static func load(_ item: PhotosPickerItem) async throws -> Photo {
            guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                throw APIError.server("That photo couldn't be opened. Try another one.")
            }
            return Photo(data: data, image: image)
        }
    }

    let photo: Photo
    let onCancel: () -> Void
    let onConfirm: (ProfilePhoto.Crop) -> Void

    @State private var crop = ProfilePhoto.Crop.centered
    @GestureState private var liveCrop: ProfilePhoto.Crop? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                GeometryReader { geometry in
                    let side = min(geometry.size.width, geometry.size.height)
                    viewport(side: side)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("Move and Scale")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("Crop Profile Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .accessibilityIdentifier("photoCrop.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use Photo") { onConfirm(liveCrop ?? crop) }
                        .accessibilityIdentifier("photoCrop.save")
                }
            }
        }
    }

    private func viewport(side: CGFloat) -> some View {
        let framing = liveCrop ?? crop
        let size = photo.image.size
        let imageScale = side / min(size.width, size.height) * CGFloat(framing.scale)
        return ZStack {
            Color.white
            Image(uiImage: photo.image)
                .resizable()
                .frame(width: size.width * imageScale, height: size.height * imageScale)
                .offset(x: CGFloat(framing.offsetX) * side, y: CGFloat(framing.offsetY) * side)
        }
        .frame(width: side, height: side)
        .clipped()
        .overlay {
            Rectangle().fill(.black)
                .overlay { Circle().blendMode(.destinationOut) }
                .compositingGroup()
                .opacity(0.55)
                .allowsHitTesting(false)
        }
        .overlay { Circle().strokeBorder(.white.opacity(0.8)).allowsHitTesting(false) }
        .contentShape(.rect)
        .gesture(
            MagnifyGesture().simultaneously(with: DragGesture())
                .updating($liveCrop) { value, state, _ in
                    state = framingFor(side: side, pinch: value.first, drag: value.second)
                }
                .onEnded { value in
                    crop = framingFor(side: side, pinch: value.first, drag: value.second)
                }
        )
        .onTapGesture(count: 2) { withAnimation { crop = .centered } }
        .accessibilityLabel("Profile photo crop")
        .accessibilityAction(named: Text("Reset Crop")) { crop = .centered }
    }

    private func framingFor(side: CGFloat, pinch: MagnifyGesture.Value?, drag: DragGesture.Value?) -> ProfilePhoto.Crop {
        guard side > 0 else { return crop }
        let scale = min(5, max(1, crop.scale * Double(pinch?.magnification ?? 1)))
        let translation = drag?.translation ?? .zero
        let anchor = pinch?.startAnchor ?? .center
        let ratio = scale / crop.scale
        return ProfilePhoto.Crop(
            scale: scale,
            offsetX: crop.offsetX * ratio + (Double(anchor.x) - 0.5) * (1 - ratio) + Double(translation.width / side),
            offsetY: crop.offsetY * ratio + (Double(anchor.y) - 0.5) * (1 - ratio) + Double(translation.height / side)
        ).clamped(imageWidth: photo.image.size.width, imageHeight: photo.image.size.height)
    }
}
