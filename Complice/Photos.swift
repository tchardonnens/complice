import PhotosUI
import SwiftUI

/// Send a photo (library or camera) and open the partner's view-once photos. Hidden photos go out
/// through the share extension instead: iOS never shows the Hidden album to apps.
struct PhotosSection: View {
    let pending: [PhotoInfo]
    let sent: [PhotoInfo]
    let onChange: () async -> Void

    @State private var picked: PhotosPickerItem?
    @State private var showCamera = false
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

            Text("From Hidden: open the photo in Photos, tap Share, then Complice.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)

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
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    error = "Couldn't read that photo."
                    return
                }
                await send(data)
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            Camera { image in Task { await send(image.jpegData(compressionQuality: 0.9) ?? Data()) } }.ignoresSafeArea()
        }
        .fullScreenCover(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            ViewOnce(image: opened ?? UIImage()) { opened = nil }
        }
    }

    private func send(_ photo: Data) async {
        sending = true
        defer { sending = false }
        do {
            guard let jpeg = uploadJPEG(photo) else { throw PokesAPI.Failure(errorDescription: "Couldn't read that photo.") }
            try await PokesAPI.sendPhoto(jpeg: jpeg)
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
