import LocalAuthentication
import Photos
import PhotosUI
import SwiftUI

/// Send a photo (library or camera) and open the partner's view-once photos.
struct PhotosSection: View {
    let pending: [PhotoInfo]
    let sent: [PhotoInfo]
    let onChange: () async -> Void

    @State private var picked: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showHidden = false
    @State private var sending = false
    @State private var opened: UIImage?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 12) {
            ForEach(pending) { photo in
                Button { Task { await open(photo) } } label: {
                    HStack {
                        Text("📸").font(.largeTitle)
                        VStack(alignment: .leading) {
                            Text("Photo from \(photo.from)").font(.headline)
                            Text("Tap to view. You can only see it once.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(photo.at, style: .relative).font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(.pink.opacity(0.12), in: .rect(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }

            HStack {
                PhotosPicker(selection: $picked, matching: .images) {
                    Label("Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                }
                Button { showHidden = true } label: {
                    Label("Hidden", systemImage: "eye.slash").frame(maxWidth: .infinity)
                }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { showCamera = true } label: {
                        Label("Camera", systemImage: "camera").frame(maxWidth: .infinity)
                    }
                }
            }
            .buttonStyle(.bordered)
            .tint(.pink)
            .disabled(sending)
            .overlay { if sending { ProgressView() } }

            if let error { Text(error).foregroundStyle(.red).font(.footnote) }

            if !sent.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sent").font(.subheadline.bold()).foregroundStyle(.secondary)
                    ForEach(sent.prefix(5)) { photo in
                        HStack {
                            Text("📤 Photo")
                            Text(photo.at, style: .relative).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if photo.openedAt != nil {
                                Label("Opened", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            } else {
                                Text("Not opened yet").foregroundStyle(.secondary)
                            }
                        }
                        .font(.footnote)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: picked) {
            guard let item = picked else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    error = "Couldn't read that photo."
                    return
                }
                await send(image)
            }
        }
        .sheet(isPresented: $showHidden) {
            HiddenPicker { image in Task { await send(image) } }
        }
        .fullScreenCover(isPresented: $showCamera) {
            Camera { image in Task { await send(image) } }.ignoresSafeArea()
        }
        .fullScreenCover(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            ViewOnce(image: opened ?? UIImage()) { opened = nil }
        }
    }

    private func send(_ image: UIImage) async {
        sending = true
        defer { sending = false }
        do {
            try await PokesAPI.sendPhoto(jpeg: jpeg(image))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await onChange()
    }

    private func open(_ photo: PhotoInfo) async {
        do {
            let data = try await PokesAPI.openPhoto(photo.id)
            opened = UIImage(data: data)
            error = opened == nil ? "That photo couldn't be shown." : nil
        } catch {
            self.error = error.localizedDescription
        }
        await onChange()
    }
}

/// At most 2048 px on the long side, so uploads stay small and the server's 10 MB cap is never near.
private func jpeg(_ image: UIImage) -> Data {
    let scale = min(1, 2048 / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    return resized.jpegData(compressionQuality: 0.75)!
}

/// Full-screen viewer; the image exists only in memory and is gone when this closes.
private struct ViewOnce: View {
    let image: UIImage
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            CaptureProof(image: image).frame(maxWidth: .infinity, maxHeight: .infinity)
            Button("Close", systemImage: "xmark.circle.fill", action: close)
                .labelStyle(.iconOnly).font(.largeTitle).foregroundStyle(.white).padding()
        }
        .onTapGesture(perform: close)
    }
}

/// Shows `image` inside the layer iOS blanks out of screenshots and screen recordings for password
/// fields. shortcut: borrows UITextField's private canvas view; if a future iOS renames it the photo
/// still shows (never lost, since the server already deleted it) but is capturable. Recheck after major iOS updates.
private struct CaptureProof: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIView {
        let field = UITextField()
        field.isSecureTextEntry = true
        field.layoutIfNeeded()
        let canvas = field.subviews.first { NSStringFromClass(type(of: $0)).contains("CanvasView") }
            ?? field.layer.sublayers?.first?.delegate as? UIView
        let container = canvas ?? UIView()
        if canvas == nil { print("CaptureProof: secure canvas not found, photo is capturable") }
        container.removeFromSuperview()
        container.subviews.forEach { $0.removeFromSuperview() }
        container.isUserInteractionEnabled = false
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.frame = container.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(imageView)
        return container
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private struct Camera: UIViewControllerRepresentable {
    let onPhoto: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: Camera
        init(_ parent: Camera) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onPhoto(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// The system picker never shows the Hidden album, so this reads it through PhotoKit (full library
/// access). Photos keeps Hidden behind Face ID; this asks for the same before showing anything.
private struct HiddenPicker: View {
    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var assets: [PHAsset] = []
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let message { Text(message).foregroundStyle(.secondary).padding() }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 2)], spacing: 2) {
                    ForEach(assets, id: \.localIdentifier) { asset in
                        Thumbnail(asset: asset)
                            .onTapGesture { Task { await pick(asset) } }
                    }
                }
            }
            .navigationTitle("Hidden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Show your hidden photos")
        } catch {
            message = "Unlock with Face ID or your passcode to see Hidden."
            return
        }
        guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
            message = "Hidden needs full photo access: Settings > Complice > Photos > Full Access."
            return
        }
        guard let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumAllHidden, options: nil).firstObject else {
            message = "No Hidden album found."
            return
        }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(in: album, options: options)
        assets = result.objects(at: IndexSet(integersIn: 0..<result.count))
        if assets.isEmpty { message = "Your Hidden album has no photos." }
    }

    private func pick(_ asset: PHAsset) async {
        guard let image = await loadImage(asset, size: CGSize(width: 2048, height: 2048)) else {
            message = "Couldn't load that photo."
            return
        }
        onPick(image)
        dismiss()
    }
}

private struct Thumbnail: View {
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        Color.gray.opacity(0.2)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            .task { image = await loadImage(asset, size: CGSize(width: 300, height: 300)) }
    }
}

/// highQualityFormat calls back exactly once, so the continuation resumes once.
private func loadImage(_ asset: PHAsset, size: CGSize) async -> UIImage? {
    let options = PHImageRequestOptions()
    options.deliveryMode = .highQualityFormat
    options.isNetworkAccessAllowed = true // the original may live only in iCloud
    return await withCheckedContinuation { done in
        PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit, options: options) { image, _ in
            done.resume(returning: image)
        }
    }
}
