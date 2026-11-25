import PhotosUI
import SwiftUI

struct PhotosTab: View {
    @Environment(AppModel.self) private var model
    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var picked: PhotosPickerItem?
    @State private var viewing: Viewing?

    struct Viewing: Identifiable {
        let id = UUID()
        let image: UIImage
        let from: String
    }

    var body: some View {
        NavigationStack {
            List {
                ConnectionNotice()

                if model.canAskForNotifications {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Know When a Photo Arrives", systemImage: "bell.badge").font(.headline)
                            Text("Get a notification when \(model.partner?.from ?? "your partner") sends you a photo.")
                                .foregroundStyle(.secondary)
                            Button("Turn On Notifications") { Task { await model.enableNotifications() } }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 6)
                    }
                }

                if !model.received.isEmpty {
                    Section("New") {
                        ForEach(model.received) { photo in
                            Button { Task { await open(photo) } } label: {
                                ReceivedRow(photo: photo)
                            }
                            .tint(.primary)
                        }
                    }
                }

                if model.sendingPhoto || !model.sent.isEmpty {
                    Section {
                        if model.sendingPhoto {
                            Label { Text("Sending…") } icon: { ProgressView() }
                        }
                        ForEach(model.sent.prefix(10)) { SentRow(photo: $0) }
                    } header: {
                        Text("Sent")
                    } footer: {
                        Text("To send a hidden photo, open it in Photos, tap Share, then Complice.")
                    }
                }
            }
            .overlay {
                if model.received.isEmpty && model.sent.isEmpty && !model.sendingPhoto && !model.canAskForNotifications {
                    ContentUnavailableView {
                        Label("No Photos", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Photos you send can be viewed once, then they're gone. Hidden photos: Photos › Share › Complice.")
                    } actions: {
                        sendMenu.buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Photos")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SettingsButton() }
                ToolbarItem(placement: .primaryAction) { sendMenu.disabled(model.sendingPhoto) }
            }
            .refreshable { await model.refresh() }
            .sensoryFeedback(.success, trigger: model.sentCount)
            .photosPicker(isPresented: $showLibrary, selection: $picked, matching: .images)
            .onChange(of: picked) {
                guard let item = picked else { return }
                picked = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self) else {
                        model.alert = "Couldn't read that photo."
                        return
                    }
                    await model.sendPhoto(data)
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                Camera { image in
                    guard let data = image.jpegData(compressionQuality: 0.9) else { return }
                    Task { await model.sendPhoto(data) }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(item: $viewing) { photo in
                ViewOnce(image: photo.image, from: photo.from) { viewing = nil }
            }
        }
    }

    private var sendMenu: some View {
        Menu {
            Button("Choose from Library", systemImage: "photo.on.rectangle") { showLibrary = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take Photo", systemImage: "camera") { showCamera = true }
            }
        } label: {
            Label("Send Photo", systemImage: "plus")
        }
    }

    private func open(_ photo: PhotoInfo) async {
        if let image = await model.open(photo) {
            viewing = Viewing(image: image, from: photo.from)
        }
    }
}

private struct ReceivedRow: View {
    let photo: PhotoInfo

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye.circle.fill")
                .font(.title)
                .foregroundStyle(.pink) // the row's .tint(.primary) would turn .tint black
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Photo from \(photo.from)").font(.headline)
                Text("Tap to view. You can see it only once.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(photo.at, format: .relative(presentation: .named))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the photo. It can be viewed only once.")
    }
}

private struct SentRow: View {
    let photo: PhotoInfo

    var body: some View {
        LabeledContent {
            if photo.openedAt != nil {
                Label("Opened", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            } else {
                Text("Delivered")
            }
        } label: {
            Label {
                Text(photo.at, format: .relative(presentation: .named))
            } icon: {
                Image(systemName: photo.openedAt == nil ? "paperplane" : "eye")
            }
        }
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

/// Full-screen viewer; the image exists only in memory and is gone when this closes.
private struct ViewOnce: View {
    let image: UIImage
    let from: String
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CaptureProof(image: image)
                .ignoresSafeArea()
                .accessibilityLabel("Photo from \(from)")
        }
        .overlay(alignment: .top) {
            HStack {
                Text("From \(from)").font(.headline).foregroundStyle(.white)
                Spacer()
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .font(.title3.bold())
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .tint(.white)
            }
            .padding()
            .background(.linearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .bottom) {
            Text("Gone once you close it.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .padding()
        }
        .contentShape(.rect)
        .onTapGesture(perform: close)
        .statusBarHidden()
    }
}
