import PhotosUI
import SwiftUI

/// The photos between the two of you as a conversation: theirs on the left, yours on the right.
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
        let replayable: Bool
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ConnectionNotice()
                        if model.canAskForNotifications || model.notificationsDenied { NotificationCard() }
                        PlayMoodCard()
                        if model.thread.isEmpty {
                            ContentUnavailableView(
                                "No Photos Yet",
                                systemImage: "photo.on.rectangle.angled",
                                description: Text("Photos you send can be viewed once, then they're gone. To send a hidden photo, open it in Photos, tap Share, then Complice.")
                            )
                        }
                        ForEach(model.thread) { photo in
                            PhotoBubble(photo: photo, mine: photo.from == model.me) { await open(photo) }
                                .id(photo.id)
                                .transition(bubbleTransition)
                        }
                        ForEach(model.uploads) { upload in
                            UploadBubble(upload: upload)
                                .id(upload.id)
                                .transition(bubbleTransition)
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
                // initial: also when the first load arrives, so the newest photo is in view.
                .onChange(of: lastID, initial: true) { _, last in
                    guard let last else { return }
                    withAnimation(AppModel.motion) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { SettingsButton() } }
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
                ViewOnce(image: photo.image, from: photo.from, replayable: photo.replayable) { viewing = nil }
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lastID: AnyHashable? {
        model.uploads.last.map { AnyHashable($0.id) } ?? model.thread.last.map { AnyHashable($0.id) }
    }

    private var bubbleTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
    }

    private var composer: some View {
        HStack(spacing: 12) {
            Button { showLibrary = true } label: {
                Label("Library", systemImage: "photo.on.rectangle")
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: {
                    Label("Camera", systemImage: "camera")
                }
            }
            Spacer()
            Text(model.playOn ? "Play Mood photo" : "View-once photo")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
        .labelStyle(.iconOnly)
        .font(.title2)
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func open(_ photo: PhotoInfo) async {
        let replayable = photo.play == true && model.playOn
        if let image = await model.open(photo) {
            viewing = Viewing(image: image, from: photo.from, replayable: replayable)
        }
    }
}

/// Offers notifications in context, instead of asking at launch. Once someone has said no, iOS
/// won't ask again, so the card sends them to Settings instead.
private struct NotificationCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(model.notificationsDenied ? "Notifications Are Off" : "Know When a Photo Arrives",
                  systemImage: model.notificationsDenied ? "bell.slash" : "bell.badge")
                .font(.headline)
            Text(model.notificationsDenied
                ? "You won't know when \(model.partnerName) sends you a photo. Turn on notifications for Complice in Settings."
                : "Get a notification when \(model.partnerName) sends you a photo or opens yours.")
                .foregroundStyle(.secondary)
            if model.notificationsDenied {
                Button("Open Settings") { openURL(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Turn On Notifications") { Task { await model.enableNotifications() } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
    }
}

/// Play Mood starts only when both of you agree; either of you can end it.
private struct PlayMoodCard: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEnd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch (model.play.state, model.play.by == model.me) {
            case ("on", _):
                HStack {
                    Label("Play Mood is on", systemImage: "dice.fill").font(.headline)
                    Spacer()
                    Button("End", role: .destructive) { confirmEnd = true }
                        .buttonStyle(.bordered)
                }
                Text("Photos sent now can be viewed again and again, and saved if their sender allows.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case ("requested", true):
                Label("Waiting for \(model.partnerName) to join Play Mood…", systemImage: "hourglass").font(.headline)
                    .symbolEffect(.pulse)
                Button("Cancel Invitation") { Task { await model.stopPlay() } }
                    .buttonStyle(.bordered)
            case ("requested", false):
                Label("\(model.play.by ?? model.partnerName) invites you to Play Mood", systemImage: "dice").font(.headline)
                Text("Photos sent during Play Mood can be viewed again and again until one of you ends it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Join") { Task { await model.startPlay() } }
                        .buttonStyle(.borderedProminent)
                    Button("Decline") { Task { await model.stopPlay() } }
                        .buttonStyle(.bordered)
                }
            default:
                Label("Play Mood", systemImage: "dice").font(.headline)
                Text("Photos you both can view again and again, and save if their sender allows. It starts when you both agree; either of you can end it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Invite \(model.partnerName)") { Task { await model.startPlay() } }
                    .buttonStyle(.bordered)
            }
        }
        .tint(.purple)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.purple.opacity(model.playOn ? 0.15 : 0.07), in: .rect(cornerRadius: 16))
        .animation(AppModel.motion, value: model.play)
        .confirmationDialog("End Play Mood?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End Play Mood", role: .destructive) { Task { await model.stopPlay() } }
        } message: {
            Text("Photos already opened will be deleted. Unopened ones can still be viewed once.")
        }
    }
}

private struct PhotoBubble: View {
    @Environment(AppModel.self) private var model
    let photo: PhotoInfo
    let mine: Bool
    let open: () async -> Void

    private var isPlay: Bool { photo.play == true }
    private var canOpen: Bool { !mine && (photo.openedAt == nil || (isPlay && model.playOn)) }

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 56) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 8) {
                    content
                    if isPlay && model.playOn { saveRow }
                }
                .padding(12)
                .background(mine ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                .overlay {
                    if isPlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.purple.opacity(0.5), lineWidth: 1.5) }
                }
                Text(photo.at, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !mine { Spacer(minLength: 56) }
        }
        .animation(AppModel.motion, value: photo)
        .animation(AppModel.motion, value: model.playOn)
    }

    @ViewBuilder private var content: some View {
        if canOpen {
            Button { Task { await open() } } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(photo.openedAt == nil ? "Photo" : "View Again").font(.headline)
                        Text(isPlay ? "Play Mood: view it as often as you like" : "Tap to view. You can see it only once.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: isPlay ? "dice.fill" : "eye.circle.fill")
                        .font(.title)
                        .foregroundStyle(isPlay ? .purple : .pink)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(isPlay ? "Opens the photo" : "Opens the photo. It can be viewed only once.")
        } else if mine {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo").font(.headline)
                    Text(photo.openedAt == nil ? "Delivered" : "Opened")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: photo.openedAt == nil ? "paperplane.fill" : "checkmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(photo.openedAt == nil ? Color.secondary : Color.green)
                    .contentTransition(.symbolEffect(.replace))
            }
        } else {
            Label("Opened", systemImage: "eye.slash")
                .foregroundStyle(.secondary)
        }
    }

    /// Asking to save (receiver) and answering (sender), only for Play Mood photos while it's on.
    @ViewBuilder private var saveRow: some View {
        switch (mine, photo.save ?? "none") {
        case (false, "none"):
            Button("Ask to Save", systemImage: "square.and.arrow.down") {
                Task { await model.requestSave(photo) }
            }
            .buttonStyle(.bordered).tint(.purple)
        case (false, "requested"):
            Label("Save requested", systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary)
        case (false, "approved"):
            Button("Save to Photos", systemImage: "square.and.arrow.down.fill") {
                Task { await model.saveToPhotos(photo) }
            }
            .buttonStyle(.borderedProminent).tint(.purple)
        case (false, "denied"):
            Label("\(photo.from) would rather you didn't save it", systemImage: "hand.raised").font(.footnote).foregroundStyle(.secondary)
        case (true, "requested"):
            Text("\(model.partnerName) asks to save it").font(.subheadline.bold())
            HStack {
                Button("Allow") { Task { await model.answerSave(photo, allow: true) } }
                    .buttonStyle(.borderedProminent)
                Button("Decline") { Task { await model.answerSave(photo, allow: false) } }
                    .buttonStyle(.bordered)
            }
            .tint(.purple)
        case (true, "approved"):
            Label("\(model.partnerName) can save it", systemImage: "checkmark").font(.footnote).foregroundStyle(.secondary)
        case (true, "denied"):
            Label("You declined saving", systemImage: "hand.raised").font(.footnote).foregroundStyle(.secondary)
        default:
            EmptyView()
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

/// My photo on its way up: a thumbnail and a spinner until the server has it.
private struct UploadBubble: View {
    let upload: AppModel.Upload

    var body: some View {
        HStack {
            Spacer(minLength: 56)
            HStack(spacing: 10) {
                if let thumbnail = upload.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(.rect(cornerRadius: 8))
                        .accessibilityHidden(true)
                }
                ProgressView()
                Text("Sending…").foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 18))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sending photo")
    }
}

/// Full-screen viewer; the image exists only in memory and is gone when this closes.
private struct ViewOnce: View {
    let image: UIImage
    let from: String
    let replayable: Bool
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
            Text(replayable ? "Play Mood: you can view it again." : "Gone once you close it.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.7))
                .padding()
        }
        .contentShape(.rect)
        .onTapGesture(perform: close)
        .statusBarHidden()
    }
}
