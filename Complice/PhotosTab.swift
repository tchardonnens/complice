import PhotosUI
import SwiftUI

/// The photos between the two of you as a chat: theirs on the left, yours on the right, grouped by
/// day, with Play Mood pinned under the header and a composer bar at the bottom.
struct PhotosTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    LazyVStack(spacing: 0) {
                        if model.connectionProblem != nil {
                            ServiceNotice { ConnectionNotice() }
                        }
                        IdentityChangedNotice().padding(.vertical, 6)
                        if model.canAskForNotifications || model.notificationsDenied {
                            NotificationNotice()
                        }
                        if model.thread.isEmpty && model.uploads.isEmpty {
                            ServiceNotice {
                                Text("No photos yet. Photos you send can be viewed once, then they're gone.")
                            }
                            .padding(.top, 40)
                        }
                        ForEach(Array(model.thread.enumerated()), id: \.element.id) { index, photo in
                            let previous = index > 0 ? model.thread[index - 1] : nil
                            let next = index + 1 < model.thread.count ? model.thread[index + 1] : nil
                            if previous.map({ !Calendar.current.isDate($0.at, inSameDayAs: photo.at) }) ?? true {
                                DaySeparator(date: photo.at)
                            }
                            MessageBubble(
                                photo: photo,
                                mine: photo.from == model.me,
                                startsGroup: !sameGroup(previous, photo),
                                endsGroup: !sameGroup(photo, next) && !(photo.from == model.me && !model.uploads.isEmpty && next == nil)
                            ) { await open(photo) }
                            .id(photo.id)
                            .transition(bubbleTransition(mine: photo.from == model.me))
                        }
                        ForEach(model.uploads) { upload in
                            UploadBubble(upload: upload, endsGroup: upload.id == model.uploads.last?.id)
                                .id(upload.id)
                                .transition(bubbleTransition(mine: true))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                // initial: also when the first load arrives, so the newest photo is in view.
                .onChange(of: lastID, initial: true) { _, last in
                    guard let last else { return }
                    withAnimation(AppModel.motion) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .background { ChatBackground(playOn: model.playOn) }
            .safeAreaInset(edge: .top, spacing: 0) { PlayMoodBar() }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { ChatHeader() }
                ToolbarItem(placement: .topBarLeading) { SettingsButton() }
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
                ViewOnce(image: photo.image, from: photo.from, replayable: photo.replayable) { viewing = nil }
            }
        }
    }

    private var lastID: AnyHashable? {
        model.uploads.last.map { AnyHashable($0.id) } ?? model.thread.last.map { AnyHashable($0.id) }
    }

    /// Same sender within 5 minutes and the same day: drawn as one group, tail on the last only.
    private func sameGroup(_ a: PhotoInfo?, _ b: PhotoInfo?) -> Bool {
        guard let a, let b else { return false }
        return a.from == b.from && abs(a.at.timeIntervalSince(b.at)) < 300 && Calendar.current.isDate(a.at, inSameDayAs: b.at)
    }

    private func bubbleTransition(mine: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.9, anchor: mine ? .bottomTrailing : .bottomLeading)).combined(with: .opacity),
            removal: .opacity
        )
    }

    private var composer: some View {
        HStack(spacing: 10) {
            Button { showLibrary = true } label: {
                Image(systemName: "paperclip").font(.title3).frame(width: 36, height: 36)
            }
            .accessibilityLabel("Choose from Library")
            Button { showLibrary = true } label: {
                HStack {
                    Image(systemName: model.playOn ? "dice" : "eye")
                        .foregroundStyle(model.playOn ? Color.plum : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                    Text(model.playOn ? "Send a Play Mood photo" : "Send a view-once photo")
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.systemBackground), in: .capsule)
                .overlay(Capsule().strokeBorder(Color(.separator), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.playOn ? "Send a Play Mood photo" : "Send a view-once photo")
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: {
                    Image(systemName: "camera.fill").font(.title3).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Take Photo")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
        .animation(AppModel.motion, value: model.playOn)
    }

    private func open(_ photo: PhotoInfo) async {
        let replayable = photo.play == true && model.playOn
        if let image = await model.open(photo) {
            viewing = Viewing(image: image, from: photo.from, replayable: replayable)
        }
    }
}

/// Partner's initial, name and current mood, in the navigation bar.
private struct ChatHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Text(String(model.partnerName.prefix(1)).uppercased())
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(LinearGradient(colors: [.ink, .plum], startPoint: .topLeading, endPoint: .bottomTrailing), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(model.partnerName.capitalized).font(.headline)
                    if model.security?.verified == true {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .accessibilityLabel("Safety number verified")
                    }
                }
                if let mood = model.partner {
                    Text("\(mood.mood) \(moodLabel(mood.mood))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A soft tint behind the chat, warmer pink normally and purple while Play Mood is on.
private struct ChatBackground: View {
    let playOn: Bool

    var body: some View {
        LinearGradient(
            colors: [Color(.systemBackground), (playOn ? Color.plum : Color.ink).opacity(0.05)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .animation(AppModel.motion, value: playOn)
    }
}

/// Centered system notices between messages, like a chat app's service messages.
private struct ServiceNotice<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 14))
            .frame(maxWidth: 300)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
    }
}

private struct DaySeparator: View {
    let date: Date

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: .capsule)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
    }

    private var label: String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

/// Offers notifications in context, instead of asking at launch. Once someone has said no, iOS
/// won't ask again, so the notice sends them to Settings instead.
private struct NotificationNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        ServiceNotice {
            VStack(spacing: 8) {
                Label(model.notificationsDenied ? "Notifications are off" : "Know when a photo arrives",
                      systemImage: model.notificationsDenied ? "bell.slash" : "bell.badge")
                    .font(.footnote.weight(.semibold))
                Text(model.notificationsDenied
                    ? "You won't know when \(model.partnerName) sends you a photo."
                    : "Get notified when \(model.partnerName) sends a photo or opens yours.")
                    .foregroundStyle(.secondary)
                if model.notificationsDenied {
                    Button("Open Settings") { openURL(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                } else {
                    Button("Turn On Notifications") { Task { await model.enableNotifications() } }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
        }
    }
}

/// Play Mood, pinned under the header. It starts only when both of you agree; either can end it.
private struct PlayMoodBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEnd = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.playOn ? "dice.fill" : "dice")
                .font(.title3)
                .foregroundStyle(.plum)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: model.play.state == "requested")
            VStack(alignment: .leading, spacing: 1) {
                Text("Play Mood").font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 4)
            actions
                .controlSize(.small)
                .tint(.plum)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .animation(AppModel.motion, value: model.play)
        .confirmationDialog("End Play Mood?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End Play Mood", role: .destructive) { Task { await model.stopPlay() } }
        } message: {
            Text("Photos already opened will be deleted. Unopened ones can still be viewed once.")
        }
    }

    private var invitedByMe: Bool { model.play.by == model.me }

    private var subtitle: String {
        switch model.play.state {
        case "on": "On: photos can be viewed again and saved if allowed"
        case "requested" where invitedByMe: "Waiting for \(model.partnerName) to join…"
        case "requested": "\(model.play.by ?? model.partnerName) invites you to play"
        default: "View photos again and again, when you both agree"
        }
    }

    @ViewBuilder private var actions: some View {
        switch model.play.state {
        case "on":
            Button("End", role: .destructive) { confirmEnd = true }.buttonStyle(.bordered)
        case "requested" where invitedByMe:
            Button("Cancel") { Task { await model.stopPlay() } }.buttonStyle(.bordered)
        case "requested":
            HStack(spacing: 6) {
                Button("Join") { Task { await model.startPlay() } }.buttonStyle(.borderedProminent)
                Button("Decline", systemImage: "xmark") { Task { await model.stopPlay() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
            }
        default:
            Button("Invite") { Task { await model.startPlay() } }.buttonStyle(.bordered)
        }
    }
}

/// The squared corner on the sender's side marks the last bubble of a group, like a chat tail.
private func bubbleShape(mine: Bool, tail: Bool) -> UnevenRoundedRectangle {
    let big: CGFloat = 18, small: CGFloat = 5
    return UnevenRoundedRectangle(
        topLeadingRadius: big,
        bottomLeadingRadius: !mine && tail ? small : big,
        bottomTrailingRadius: mine && tail ? small : big,
        topTrailingRadius: big
    )
}

/// Time, and on my photos the delivery state: one check delivered, two checks opened.
private struct MessageMeta: View {
    let at: Date
    let mine: Bool
    let opened: Bool

    var body: some View {
        HStack(spacing: 3) {
            Text(at, format: .dateTime.hour().minute())
            if mine {
                ZStack(alignment: .leading) {
                    Image(systemName: "checkmark")
                    if opened { Image(systemName: "checkmark").offset(x: 4) }
                }
                .font(.system(size: 9, weight: .bold))
                .frame(width: 14, alignment: .leading)
                .accessibilityLabel(opened ? "Opened" : "Delivered")
            }
        }
        .font(.caption2)
        .foregroundStyle(mine ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
    }
}

private struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let photo: PhotoInfo
    let mine: Bool
    let startsGroup: Bool
    let endsGroup: Bool
    let open: () async -> Void

    private var isPlay: Bool { photo.play == true }
    private var canOpen: Bool { !mine && (photo.openedAt == nil || (isPlay && model.playOn)) }
    private var fill: Color { mine ? (isPlay ? .plumBubble : .inkBubble) : Color(.secondarySystemBackground) }

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 64) }
            VStack(alignment: .leading, spacing: 8) {
                content
                if isPlay && model.playOn { saveRow }
                MessageMeta(at: photo.at, mine: mine, opened: photo.openedAt != nil)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 6)
            .frame(minWidth: 150, alignment: .leading)
            .foregroundStyle(mine ? Color.white : Color.primary)
            .background(fill, in: bubbleShape(mine: mine, tail: endsGroup))
            .overlay {
                if isPlay && !mine { bubbleShape(mine: mine, tail: endsGroup).strokeBorder(.plum.opacity(0.6), lineWidth: 1.5) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !mine { Spacer(minLength: 64) }
        }
        .padding(.top, startsGroup ? 8 : 2)
        .animation(AppModel.motion, value: photo)
        .animation(AppModel.motion, value: model.playOn)
    }

    @ViewBuilder private var content: some View {
        if canOpen {
            Button { Task { await open() } } label: {
                row(icon: isPlay ? "dice.fill" : "eye.circle.fill",
                    iconColor: isPlay ? .plum : .ink,
                    title: photo.openedAt == nil ? "Photo" : "View Again",
                    subtitle: isPlay ? "Play Mood: view it as often as you like" : "Tap to view. You can see it only once.")
            }
            .buttonStyle(.plain)
            .accessibilityHint(isPlay ? "Opens the photo" : "Opens the photo. It can be viewed only once.")
        } else if mine {
            row(icon: isPlay ? "dice.fill" : "photo.fill", iconColor: .white,
                title: "Photo", subtitle: photo.openedAt == nil ? "Not opened yet" : "Opened")
        } else {
            row(icon: "eye.slash", iconColor: .secondary, title: "Photo", subtitle: "Opened")
                .opacity(0.7)
        }
    }

    private func row(icon: String, iconColor: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(iconColor)
                .frame(width: 34, height: 34)
                .background((mine ? Color.white : iconColor).opacity(0.18), in: .circle)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.semibold))
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(mine ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Asking to save (receiver) and answering (sender), only for Play Mood photos while it's on.
    @ViewBuilder private var saveRow: some View {
        switch (mine, photo.save ?? "none") {
        case (false, "none"):
            Button("Ask to Save", systemImage: "square.and.arrow.down") { Task { await model.requestSave(photo) } }
                .buttonStyle(.bordered).controlSize(.small).tint(.plum)
        case (false, "requested"):
            Label("Save requested", systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary)
        case (false, "approved"):
            Button("Save to Photos", systemImage: "square.and.arrow.down.fill") { Task { await model.saveToPhotos(photo) } }
                .buttonStyle(.borderedProminent).controlSize(.small).tint(.plumBubble)
                .foregroundStyle(.white) // the bubble's primary text color would otherwise win
        case (false, "denied"):
            Label("\(photo.from) would rather you didn't save it", systemImage: "hand.raised").font(.footnote).foregroundStyle(.secondary)
        case (true, "requested"):
            VStack(alignment: .leading, spacing: 6) {
                Text("\(model.partnerName) asks to save it").font(.footnote.weight(.semibold))
                HStack {
                    Button("Allow") { Task { await model.answerSave(photo, allow: true) } }
                        .buttonStyle(.borderedProminent)
                    Button("Decline") { Task { await model.answerSave(photo, allow: false) } }
                        .buttonStyle(.bordered)
                        .foregroundStyle(.white) // tinted white text would vanish on the bubble
                }
                .controlSize(.small)
                .tint(.white)
                .foregroundStyle(Color.plumBubble)
            }
        case (true, "approved"):
            Label("\(model.partnerName) can save it", systemImage: "checkmark").font(.footnote)
        case (true, "denied"):
            Label("You declined saving", systemImage: "hand.raised").font(.footnote)
        default:
            EmptyView()
        }
    }
}

/// My photo on its way up: a thumbnail and a clock until the server has it.
private struct UploadBubble: View {
    let upload: AppModel.Upload
    let endsGroup: Bool

    var body: some View {
        HStack {
            Spacer(minLength: 64)
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 10) {
                    if let thumbnail = upload.thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(.rect(cornerRadius: 8))
                            .accessibilityHidden(true)
                    }
                    ProgressView().tint(.white)
                    Text("Sending…")
                }
                Image(systemName: "clock").font(.caption2).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.inkBubble.opacity(0.75), in: bubbleShape(mine: true, tail: endsGroup))
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sending photo")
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
