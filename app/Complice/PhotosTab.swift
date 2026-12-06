import AudioToolbox
import PhotosUI
import SwiftUI

/// The conversation: messages as bubbles and photos as big black-and-white squares, theirs on the
/// left, yours on the right, grouped by day, with Play Mood in the top-right menu.
struct PhotosTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var showMediaPicker = false
    @State private var picked: PhotosPickerItem?
    @State private var viewing: Viewing?
    /// Why the photo couldn't be shown; told once the viewer has closed, since an alert can't
    /// appear over it.
    @State private var failedToOpen: String?
    @State private var draft = ""
    /// The message being sent, drawn as a bubble over the field for one frame, so it can fly from
    /// there into the conversation (see `send`).
    @State private var flying: Flying?
    /// The newest message that flew in from the field; it skips the usual slide-in.
    @State private var landed: String?
    @Namespace private var sendSpace
    /// Advances every second, so seen messages and opened photos disappear on time.
    @State private var now = Date.now
    @FocusState private var typing: Bool
    /// Where the conversation ends and the composer begins, in the scroll view's space.
    @State private var conversationBottom = CGFloat.infinity
    /// How far up the conversation is scrolled. As in Signal, what arrives scrolls into view only
    /// when you're at the bottom.
    @State private var scrolled = ScrollSpot()
    /// The message my next one answers, chosen by swiping it right (or Reply in its menu).
    @State private var replyingTo: ChatMessage?
    /// A message is being swiped sideways: the conversation holds still meanwhile.
    @State private var swiping = false
    /// The message whose details are open, chosen by swiping it left (or Info in its menu).
    @State private var info: ChatMessage?
    /// The original a quote was tapped for, pulsing once the conversation has scrolled to it.
    @State private var highlighted: String?
    @AppStorage("sendSound", store: sharedDefaults) private var sendSound = true

    /// Photos come from the server, messages from this phone; both show in one timeline.
    enum Entry: Identifiable {
        case photo(PhotoInfo)
        case message(ChatMessage)

        var id: String {
            switch self {
            case .photo(let photo): "photo-" + photo.id
            case .message(let message): "message-" + message.id
            }
        }

        var at: Date {
            switch self {
            case .photo(let photo): photo.at
            case .message(let message): message.at
            }
        }

        var message: ChatMessage? {
            if case .message(let message) = self { return message }
            return nil
        }
    }

    private var entries: [Entry] {
        let photos = model.thread.filter { !isGone($0, at: now) }
        return (photos.map(Entry.photo) + model.messages.map(Entry.message)).sorted { $0.at < $1.at }
    }

    private func isGone(_ photo: PhotoInfo, at date: Date) -> Bool {
        hasVanished(seenAt: photo.openedAt, play: photo.play == true, playOn: model.playOn, now: date)
    }

    /// Moves the clock on; when that makes a photo disappear, it dissolves instead of blinking out.
    private func advanceClock() {
        // Only when that changes something: moving `now` every second would rebuild the whole
        // conversation every second, which made it stutter.
        let next = Date.now
        guard model.thread.contains(where: { isGone($0, at: next) && !isGone($0, at: now) }) else { return }
        withAnimation(AppModel.vanish) { now = next }
    }

    struct Flying {
        let id = UUID().uuidString
        let text: String
        let replyTo: String?
    }

    /// The viewer opens on tap and the photo arrives while it slides up; `image` is nil until then.
    struct Viewing: Identifiable {
        let id = UUID()
        var image: UIImage?
        let from: String
        let replayable: Bool
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        IdentityChangedNotice().padding(.vertical, 6)
                        if model.canAskForNotifications || model.notificationsDenied {
                            NotificationNotice()
                        }
                        let entries = entries
                        let lastMine = model.messages.last { $0.from == model.me }?.id
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            let previous = index > 0 ? entries[index - 1] : nil
                            if previous.map({ !Calendar.current.isDate($0.at, inSameDayAs: entry.at) }) ?? true {
                                DaySeparator(date: entry.at)
                            }
                            switch entry {
                            case .photo(let photo):
                                PhotoTile(photo: photo, mine: photo.from == model.me) { await open(photo, preview: $0) }
                                    .id(entry.id)
                                    .transition(tileTransition(mine: photo.from == model.me))
                            case .message(let message):
                                let next = index + 1 < entries.count ? entries[index + 1] : nil
                                let joinsPrevious: Bool = previous?.message.map { clusters($0, message) } ?? false
                                let joinsNext: Bool = next?.message.map { clusters(message, $0) } ?? false
                                MessageBubble(message: message, mine: message.from == model.me, showStatus: message.id == lastMine,
                                              first: !joinsPrevious, last: !joinsNext, quote: quote(for: message.replyTo),
                                              highlighted: highlighted == message.id, swiping: $swiping, sendSpace: sendSpace,
                                              onReply: { reply(to: message) }, onInfo: { info = message },
                                              onQuote: { jump(to: $0, with: proxy) },
                                              onReact: { emoji in Task { await model.react(to: message, with: emoji) } },
                                              onSendPhoto: { camera in typing = false; if camera { showCamera = true } else { showLibrary = true } })
                                    .id(entry.id)
                                    .onAppear { model.saw(message) }
                                    .transition(tileTransition(mine: message.from == model.me, flewIn: message.id == landed))
                            }
                        }
                        ForEach(model.uploads) { upload in
                            UploadTile(upload: upload)
                                .id(upload.id)
                                .transition(tileTransition(mine: true, vanishes: false))
                        }
                        if model.partnerTyping {
                            TypingBubble()
                                .id("typing")
                                .transition(tileTransition(mine: false, vanishes: false))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDisabled(swiping)
                // As in Messages: drag the conversation down to put the keyboard away, or tap it.
                // Always bouncing, so the drag works even when the conversation is too short to scroll.
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.always)
                .onGeometryChange(for: CGFloat.self) { $0.size.height - $0.safeAreaInsets.bottom } action: { conversationBottom = $0 }
                // The composer sits over the scroll view: a tap on Send mustn't put the keyboard away.
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    if typing, tap.location.y < conversationBottom { typing = false }
                })
                .onScrollSpotChange { scrolled = $0 }
                // initial: also when the first load arrives, so the newest photo is in view. Scrolled
                // up to read, only what I send takes me down.
                .onChange(of: lastID, initial: true) { _, last in
                    guard let last, scrolled.nearBottom || lastIsMine else { return }
                    withAnimation(AppModel.motion) { proxy.scrollTo(last, anchor: .bottom) }
                }
                // Newer than what was last: not the first load, nor an older one left when the newest vanishes.
                .onChange(of: entries.last?.at) { old, new in
                    if let old, let new, new > old { announceArrival() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    ConnectionBanner()
                    if let replyingTo { replyBar(replyingTo) }
                    if let catchingUp = model.catchingUp {
                        Label { Text(catchingUp) } icon: { ProgressView().controlSize(.mini) }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .transition(.opacity)
                    }
                    composer
                }
                .animation(AppModel.motion, value: model.catchingUp)
                .animation(AppModel.motion, value: replyingTo?.id)
            }
            // The message being answered vanished meanwhile: nothing to answer any more.
            .onChange(of: model.messages.map(\.id)) { _, ids in
                if let replyingTo, !ids.contains(replyingTo.id) { self.replyingTo = nil }
            }
            .sheet(item: $info) { MessageInfo(id: $0.id) }
            .sheet(isPresented: $showMediaPicker) {
                MediaPicker(replyTo: replyingTo?.id) { withAnimation(AppModel.motion) { replyingTo = nil } }
            }
            .task {
                while !Task.isCancelled {
                    advanceClock()
                    model.tickMessages()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SettingsButton() }
                ToolbarItem(placement: .principal) { ChatTitle() }
                ToolbarItem(placement: .topBarTrailing) { PlayMoodMenu() }
            }
            .safeAreaInset(edge: .top, spacing: 0) { PlayInviteBanner() }
            .background { PlayMoodBackdrop() }
            .environment(\.playMood, model.playOn)
            .environment(\.overPhoto, model.shownBackdrop != nil)
            .tint(model.playOn ? Color.play : .primary)
            .sensoryFeedback(.impact(weight: .medium), trigger: model.playOn) { _, on in on }
            .refreshable { await model.refresh() }
            .sensoryFeedback(.success, trigger: model.sentCount)
            .photosPicker(isPresented: $showLibrary, selection: $picked, matching: .images)
            .onChange(of: picked) {
                guard let item = picked else { return }
                picked = nil
                // The tile shows at once; the photo is read (maybe from iCloud) behind it.
                Task { await model.sendPhoto { try? await item.loadTransferable(type: Data.self) } }
            }
            .fullScreenCover(isPresented: $showCamera) {
                Camera { image in
                    // Encoded off the main thread, so the camera closes onto the tile at once.
                    Task { await model.sendPhoto { await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.9) }.value } }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(item: $viewing, onDismiss: {
                if let failedToOpen { model.fail("The photo didn't open", why: failedToOpen) }
                failedToOpen = nil
            }) { photo in
                ViewOnce(image: photo.image, from: photo.from, replayable: photo.replayable) { viewing = nil }
            }
        }
    }

    private var lastID: AnyHashable? {
        if model.partnerTyping { return AnyHashable("typing") }
        return model.uploads.last.map { AnyHashable($0.id) } ?? entries.last.map { AnyHashable($0.id) }
    }

    /// With VoiceOver on, what my partner sends is read out as it arrives, as in Messages, so it's
    /// heard wherever the cursor is, and before it vanishes.
    private func announceArrival() {
        guard voiceOver, !lastIsMine, let last = entries.last else { return }
        let text = switch last {
        case .photo(let photo): "\(photo.from) sent a photo"
        case .message(let message): "\(message.from): \(message.summary)"
        }
        AccessibilityNotification.Announcement(text).post()
    }

    private var lastIsMine: Bool {
        guard model.uploads.isEmpty else { return true }
        switch entries.last {
        case .photo(let photo): return photo.from == model.me
        case .message(let message): return message.from == model.me
        case nil: return false
        }
    }

    /// Tiles slide in from the bottom and dissolve when they vanish. An upload tile `vanishes: false`:
    /// it just fades as the real photo takes its place. A message that `flewIn` from the field is
    /// already moved there by its matched geometry, so it appears as it is.
    private func tileTransition(mine: Bool, vanishes: Bool = true, flewIn: Bool = false) -> AnyTransition {
        let anchor: UnitPoint = mine ? .bottomTrailing : .bottomLeading
        return reduceMotion ? .opacity : .asymmetric(
            insertion: flewIn ? .identity : .move(edge: .bottom).combined(with: .scale(scale: 0.9, anchor: anchor)).combined(with: .opacity),
            removal: vanishes ? .vanish(toward: mine ? .trailing : .leading) : .opacity
        )
    }

    private var composer: some View {
        // As in Messages: ＋ on the left for photos; inside the field, Camera until there's text, then Send.
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { showCamera = true } label: { Label("Camera", image: "ph.camera") }
                }
                Button { showLibrary = true } label: { Label("Photo Library", image: "ph.image") }
                Divider()
                Button { askForPhoto() } label: { Label("Ask for a Photo", image: "ph.hand") }
                    .disabled(model.catchingUp != nil)
            } label: {
                Image("ph.plus").resizable().frame(width: 22, height: 22).frame(width: 44, height: 44).glass(.circle)
            }
            .accessibilityLabel("Send a Photo")
            .accessibilityShowsLargeContentViewer()
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.leading, 14)
                .padding(.trailing, trimmedDraft.isEmpty ? 88 : 44) // room for the buttons inside the field
                .padding(.vertical, 9)
                .frame(minHeight: 44)
                .glass(.rect(cornerRadius: 22, style: .continuous))
                .overlay(alignment: .leading) {
                    // Sits exactly over the typed text (same 14 pt inset), then flies to its place.
                    if let flying {
                        BubbleText(text: flying.text, mine: true, quote: quote(for: flying.replyTo))
                            .matchedGeometryEffect(id: flying.id, in: sendSpace, properties: .position)
                            .transition(.identity)
                            .onAppear { Task { @MainActor in land() } } // next turn: after this frame is laid out
                    }
                }
                .overlay(alignment: .bottomTrailing) { fieldButton }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        // Signal's swap of Send and Camera: they grow from a tenth of their size on a lively spring.
        .animation(reduceMotion ? AppModel.motion : .spring(response: 0.25, dampingFraction: 0.645), value: trimmedDraft.isEmpty)
        .onChange(of: draft) { _, text in model.typed(text) }
    }

    @ViewBuilder private var fieldButton: some View {
        if !trimmedDraft.isEmpty {
            Button { send() } label: {
                Image("ph.arrow-circle-up-fill").resizable().frame(width: 32, height: 32).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Send")
            .accessibilityShowsLargeContentViewer()
            // While catching up only Send waits: disabling the field would drop the keyboard.
            .disabled(model.catchingUp != nil)
            .opacity(model.catchingUp != nil ? 0.5 : 1)
            .transition(.scale(scale: 0.1).combined(with: .opacity))
        } else {
            HStack(spacing: 0) {
                Button { typing = false; showMediaPicker = true } label: {
                    Image("ph.sticker").resizable().frame(width: 24, height: 24).frame(width: 44, height: 44)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Stickers and GIFs")
                .accessibilityShowsLargeContentViewer()
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { showCamera = true } label: {
                        Image("ph.camera").resizable().frame(width: 24, height: 24).frame(width: 44, height: 44)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Take Photo")
                    .accessibilityShowsLargeContentViewer()
                }
            }
            .transition(.scale(scale: 0.1).combined(with: .opacity))
        }
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Sending happens in two frames. First the text is drawn as a bubble over the field, so
    /// SwiftUI knows where it starts. Then, in one animated change, that bubble goes, the field
    /// clears and the message joins the conversation under the same id: matchedGeometryEffect
    /// carries it from the field to its place. With Reduce Motion it just fades in.
    private func send() {
        let text = trimmedDraft
        guard !text.isEmpty, flying == nil, model.catchingUp == nil else { return }
        // A quiet sound as it leaves, as in Signal; the silent switch mutes it. Off in Settings.
        if sendSound { AudioServicesPlaySystemSound(1004) }
        if reduceMotion {
            let pending = withAnimation(AppModel.motion) {
                draft = ""
                defer { replyingTo = nil }
                return model.post(text, replyTo: replyingTo?.id)
            }
            deliver(pending)
        } else {
            flying = Flying(text: text, replyTo: replyingTo?.id)
        }
    }

    private func land() {
        guard let flying else { return }
        landed = flying.id
        let pending = withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
            self.flying = nil
            draft = ""
            replyingTo = nil
            return model.post(flying.text, id: flying.id, replyTo: flying.replyTo)
        }
        deliver(pending)
    }

    /// Asks my partner for a photo. Their phone shows it with a button that opens the camera.
    private func askForPhoto() {
        let replyTo = replyingTo?.id
        withAnimation(AppModel.motion) { replyingTo = nil }
        if sendSound { AudioServicesPlaySystemSound(1004) }
        Task { await model.askForPhoto(replyTo: replyTo) }
    }

    /// Answering a message, as in Signal: the field opens with the message shown above it.
    private func reply(to message: ChatMessage) {
        withAnimation(AppModel.motion) { replyingTo = message }
        typing = true
    }

    /// What a reply shows of the message it answers, from the original while it's still here.
    private func quote(for id: String?) -> Quote? {
        guard let id else { return nil }
        guard let original = model.messages.first(where: { $0.id == id }) else { return Quote(id: id, from: nil, text: nil) }
        return Quote(id: id, from: original.from == model.me ? "You" : original.from, text: original.summary)
    }

    /// A tap on a quote scrolls to the original, which then pulses so it's easy to spot.
    private func jump(to id: String, with proxy: ScrollViewProxy) {
        withAnimation(AppModel.motion) { proxy.scrollTo("message-" + id, anchor: .center) }
        Task {
            try? await Task.sleep(for: .seconds(0.35))
            highlighted = id
            try? await Task.sleep(for: .seconds(0.6))
            if highlighted == id { highlighted = nil }
        }
    }

    /// Above the field while answering: who and what, and a way to stop.
    private func replyBar(_ message: ChatMessage) -> some View {
        HStack(spacing: 10) {
            Capsule().fill(model.playOn ? Color.play : Color.primary).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(message.from == model.me ? "Replying to yourself" : "Replying to \(message.from)")
                    .font(.caption.weight(.semibold))
                Text(message.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { withAnimation(AppModel.motion) { replyingTo = nil } } label: {
                Image("ph.x").resizable().frame(width: 16, height: 16).frame(width: 36, height: 36)
            }
            .accessibilityLabel("Cancel Reply")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 12)
        .padding(.vertical, 4)
        .glass(.rect(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// If sending fails the bubble goes and, unless something new was typed, the text comes back.
    private func deliver(_ pending: ChatMessage) {
        Task { if !(await model.deliver(pending)) && draft.isEmpty { draft = pending.text } }
    }

    /// Opens the viewer at once and fetches the photo while it slides up, instead of fetching first.
    /// A Play Mood photo that's already on screen (its tile's preview, or the backdrop) isn't
    /// fetched again: it can be viewed again anyway, so the copy in memory is shown straight away.
    private func open(_ photo: PhotoInfo, preview: UIImage?) async {
        let replayable = photo.play == true && model.playOn
        let backdrop = model.backdrop.flatMap { $0.id == photo.id ? $0.image : nil }
        let shown = Viewing(image: replayable ? preview ?? backdrop : nil, from: photo.from, replayable: replayable)
        viewing = shown
        guard shown.image == nil else { return }
        let image = await model.open(photo)
        guard viewing?.id == shown.id else { return } // closed while it loaded
        if let image {
            viewing?.image = image
        } else {
            failedToOpen = model.alert
            model.alert = nil
            viewing = nil
        }
    }
}

/// Disappearing: blurs, shrinks toward its side of the screen, drifts up and fades out, like smoke.
/// Without `motion` (Reduce Motion) it only fades.
struct Vanish: ViewModifier {
    let progress: CGFloat
    let anchor: UnitPoint
    var motion = true

    func body(content: Content) -> some View {
        let amount = motion ? progress : 0
        content
            .blur(radius: 14 * amount)
            .scaleEffect(1 - 0.35 * amount, anchor: anchor)
            .offset(y: -24 * amount)
            .opacity(1 - progress)
    }
}

extension AnyTransition {
    /// What a seen message or opened photo does as it goes.
    static func vanish(toward anchor: UnitPoint = .center) -> AnyTransition {
        .modifier(active: Vanish(progress: 1, anchor: anchor), identity: Vanish(progress: 0, anchor: anchor))
    }
}

/// Where the conversation is scrolled to, relative to its newest end.
private struct ScrollSpot: Equatable {
    /// At the bottom, or close enough that what arrives should scroll into view.
    var nearBottom = true
}

private extension View {
    /// Follows the scroll position on iOS 18 and later. On iOS 17 the conversation behaves as if
    /// always at the bottom, as it did before.
    @ViewBuilder func onScrollSpotChange(_ action: @escaping (ScrollSpot) -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollGeometryChange(for: ScrollSpot.self) { geometry in
                let below = geometry.contentSize.height + geometry.contentInsets.bottom
                    - geometry.containerSize.height - geometry.contentOffset.y
                return ScrollSpot(nearBottom: below < 80)
            } action: { _, spot in
                action(spot)
            }
        } else {
            self
        }
    }

    /// Liquid Glass on iOS 26, frosted material on earlier versions.
    @ViewBuilder func glass(_ shape: some Shape) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

/// A text message: mine filled black (white in dark mode), theirs light gray, like the photo squares.
/// In Play Mood, mine take its color and theirs a tint of it, or frosted glass over a photo.
/// As in Signal, messages from one person a few minutes apart form a group: close together, the
/// corners between them tucked in, and the time once under the last of them.
private struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let mine: Bool
    /// My newest message says how far it got; an older one only if it may not have arrived.
    let showStatus: Bool
    /// First and last of its group.
    let first: Bool
    let last: Bool
    /// The message it answers, if it's a reply.
    let quote: Quote?
    /// Just jumped to from a reply's quote.
    let highlighted: Bool
    @Binding var swiping: Bool
    /// Shared with the message field, so a message I send flies from there to here.
    let sendSpace: Namespace.ID
    let onReply: () -> Void
    let onInfo: () -> Void
    let onQuote: (String) -> Void
    let onReact: (String) -> Void
    /// Answers an ask for a photo: true for the camera, false for the library.
    let onSendPhoto: (Bool) -> Void
    @Environment(\.openURL) private var openURL
    @State private var menuOpen = false
    /// Read here so the menu shows a newly picked emoji the next time it opens.
    @AppStorage(Reactions.key, store: sharedDefaults) private var savedReactions = ""

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 60) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                bubble
                MessageFooter(message: message, mine: mine, showTime: last, showStatus: showStatus)
            }
            if !mine { Spacer(minLength: 60) }
        }
        .padding(.top, first ? 10 : 2)
        .padding(.top, reactions.isEmpty ? 0 : 12) // room for the badge that sits on the top corner
        .animation(AppModel.motion, value: last)
        .animation(.spring(response: 0.3, dampingFraction: 0.55), value: reactions)
    }

    /// Theirs first, then mine, the same emoji once with a count.
    private var reactions: [String] { [message.theirReaction, message.myReaction].compactMap { $0 } }

    /// Sits on the bubble's inner top corner, clear of the time and status below it.
    @ViewBuilder private var reactionBadge: some View {
        if !reactions.isEmpty {
            let both = reactions.count == 2 && reactions[0] == reactions[1]
            HStack(spacing: 2) {
                if both {
                    Text(reactions[0])
                    Text(verbatim: "2").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(reactions.enumerated()), id: \.offset) { Text($0.element) }
                }
            }
            .font(.footnote)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: .capsule)
            .overlay(Capsule().stroke(Color(.systemBackground), lineWidth: 2))
            .offset(x: mine ? -10 : 10, y: -16)
            .transition(.scale(scale: 0.3).combined(with: .opacity))
            .onTapGesture { if let mine = message.myReaction { onReact(mine) } } // a tap takes mine back
            .accessibilityLabel(reactionsLabel)
        }
    }

    /// Who, what, which message it answers, when, its reactions, and that it's on its way out.
    private var accessibilityText: String {
        var parts = ["\(message.from): \(message.summary)"]
        if let quote {
            parts.append(quote.text.map { "replying to \(quote.from ?? ""): \($0)" } ?? "replying to a message that's gone")
        }
        parts.append(message.at.formatted(.dateTime.hour().minute()))
        if !reactions.isEmpty { parts.append(reactionsLabel) }
        if vanishing != nil { parts.append("disappearing") }
        return parts.joined(separator: ", ")
    }

    /// The link a tap on the text would open: the card's, or the first one in the text.
    private var firstLink: URL? {
        if let url = message.link.flatMap({ URL(string: $0.url) }) { return url }
        guard message.shownMedia == nil, !message.asksForPhoto,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let text = message.text
        return detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }

    private var reactionsLabel: String {
        [message.theirReaction.map { "\(message.from == model.me ? model.partnerName : message.from) reacted \($0)" },
         message.myReaction.map { "you reacted \($0)" }].compactMap { $0 }.joined(separator: ", ")
    }

    private var menuActions: [MenuAction] {
        var actions = [MenuAction(title: "Reply", image: "ph.arrow-bend-up-left", run: onReply)]
        if let item = message.shownMedia {
            if !item.isGIF, model.media[item.id] != nil {
                actions.append(MenuAction(title: "Save to My Stickers", image: "ph.sticker") { model.saveSticker(message) })
            }
        } else {
            actions.append(MenuAction(title: "Copy", image: "ph.copy") { UIPasteboard.general.string = message.text })
        }
        actions.append(MenuAction(title: "Info", image: "ph.info", run: onInfo))
        if model.mightBeLost(message) {
            actions.append(MenuAction(title: "Send Again", image: "ph.arrow-clockwise") { Task { await model.resend(message) } })
        }
        if model.canUnsend(message) {
            actions.append(MenuAction(title: "Delete", image: "ph.trash", destructive: true) { Task { await model.unsend(message) } })
        }
        return actions
    }

    @ViewBuilder private var content: some View {
        if let item = message.shownMedia {
            MediaBubble(item: item, mine: mine, quote: quote, onQuote: onQuote)
        } else if message.asksForPhoto {
            PhotoAskBubble(from: message.from, mine: mine, first: first, last: last, onSend: onSendPhoto)
        } else if let link = message.link {
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                // A message that's only the link shows just its card.
                if quote != nil || message.text.trimmingCharacters(in: .whitespacesAndNewlines) != link.url {
                    BubbleText(text: message.text, mine: mine, first: first, last: last, quote: quote, onQuote: onQuote)
                }
                LinkCard(link: link)
            }
        } else {
            BubbleText(text: message.text, mine: mine, first: first, last: last, quote: quote, onQuote: onQuote)
        }
    }

    private var swipeable: some View {
        content
            .scaleEffect(highlighted ? 1.06 : 1, anchor: mine ? .trailing : .leading)
            .animation(.spring(response: 0.3, dampingFraction: 0.5), value: highlighted)
            .modifier(MessageSwipe(swiping: $swiping, onReply: onReply, onInfo: onInfo))
    }

    /// Seen, it's on its way out: a ring beside it runs down to when it vanishes.
    private var vanishing: Date? {
        guard let seenAt = message.seenAt, !(message.play && model.playOn) else { return nil }
        return seenAt
    }

    private var bubble: some View {
        swipeable
            .matchedGeometryEffect(id: message.id, in: sendSpace, properties: .position)
            // Double-tap for a heart, or take it back.
            .onTapGesture(count: 2) { onReact("❤️") }
            .sensoryFeedback(.impact(weight: .light), trigger: message.myReaction) { _, new in new != nil }
            .overlay(alignment: mine ? .topLeading : .topTrailing) { reactionBadge }
            // Touch and hold: large reactions above the message, what can be done with it below.
            .onLongPressGesture(minimumDuration: 0.3) { withoutAnimation { menuOpen = true } }
            .sensoryFeedback(.impact(weight: .medium), trigger: menuOpen) { _, open in open }
            .fullScreenCover(isPresented: $menuOpen) {
                MessageMenu(mine: mine, choices: Reactions.choices(savedReactions), current: message.myReaction,
                            time: message.at, actions: menuActions, onReact: onReact) {
                    content.environment(model)
                }
                .presentationBackground(.clear)
            }
            .accessibilityAction(named: "Reactions and More") { withoutAnimation { menuOpen = true } }
            .overlay(alignment: mine ? .bottomLeading : .bottomTrailing) {
                if let vanishing {
                    VanishTimer(seenAt: vanishing)
                        .offset(x: mine ? -20 : 20, y: -4)
                        .transition(.opacity)
                }
            }
            .animation(AppModel.motion, value: vanishing)
            .accessibilityLabel(accessibilityText)
            .accessibilityAction(named: "React with a heart") { onReact("❤️") }
            .accessibilityActions {
                if let reaction = message.myReaction {
                    Button("Remove Your Reaction") { onReact(reaction) }
                }
                if let quote, quote.text != nil {
                    Button("Show Quoted Message") { onQuote(quote.id) }
                }
                if let url = firstLink {
                    Button("Open Link") { openURL(url) }
                }
            }
    }
}

/// A small ring that empties over the 30 seconds a seen message has left, like Signal's timer.
private struct VanishTimer: View {
    let seenAt: Date

    var body: some View {
        // Once a second is enough for a 30 s countdown, and costs far less than every frame.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, 1 - context.date.timeIntervalSince(seenAt) / vanishAfter)
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 1.5)
                Circle()
                    .trim(from: 0, to: left)
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: left)
            }
            .frame(width: 12, height: 12)
        }
        .accessibilityHidden(true)
    }
}

/// Under a message: the time, once for its group, and under mine how far it got: Sending…, Sent,
/// Delivered or Seen, each confirmed by their phone, not the server. Sent means the server has it:
/// it waits there until their phone comes for it, so it isn't called a failure.
private struct MessageFooter: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let mine: Bool
    let showTime: Bool
    let showStatus: Bool

    var body: some View {
        line.animation(AppModel.motion, value: label)
    }

    @ViewBuilder private var line: some View {
        let status = mine && (showStatus || queued)
        if showTime || status {
            HStack(spacing: 4) {
                if showTime { Text(message.at, format: .dateTime.hour().minute()) }
                if showTime && status { Text(verbatim: "·") }
                if status { Text(label) }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    private var receipts: Bool { model.security?.partnerSendsReceipts == true }
    private var queued: Bool { model.security?.queued.contains(message.id) == true }

    private var label: String {
        if queued { return "Waiting for a connection" }
        if model.isSending(message) { return "Sending…" }
        guard receipts else { return "Sent" }
        if message.seenAt != nil { return "Seen" }
        return message.deliveredAt != nil ? "Delivered" : "Sent"
    }
}

/// A sticker or GIF: no bubble, as in Messages. Its size is known from the message, so the space
/// is there before it downloads; a GIF gets round corners, a sticker keeps its own outline.
private struct MediaBubble: View {
    @Environment(AppModel.self) private var model
    let item: Media
    let mine: Bool
    let quote: Quote?
    let onQuote: (String) -> Void

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            if let quote { quoted(quote) }
            picture
                .frame(width: size.width, height: size.height)
                .task(id: item.id) { await model.loadMedia(item) }
        }
    }

    @ViewBuilder private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: item.isGIF ? 18 : 0, style: .continuous)
        if let data = model.media[item.id] {
            AnimatedImage(data: data).scaledToFit().clipShape(shape)
        } else {
            ZStack {
                if item.isGIF { shape.fill(Color(.secondarySystemBackground)) }
                if model.mediaFailed.contains(item.id) {
                    Button {
                        model.mediaFailed.remove(item.id)
                        Task { await model.loadMedia(item) }
                    } label: {
                        Label("Tap to Retry", image: "ph.arrow-clockwise").font(.footnote)
                    }
                    .buttonStyle(.bordered)
                } else {
                    ProgressView()
                }
            }
        }
    }

    /// At most 150 pt for a sticker, 240 pt wide (or 300 pt tall) for a GIF, in its own proportions.
    private var size: CGSize {
        let (w, h) = (max(item.width ?? 1, 1), max(item.height ?? 1, 1))
        let (maxW, maxH): (Double, Double) = item.isGIF ? (240, 300) : (150, 150)
        let scale = min(maxW / w, maxH / h)
        return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    }

    private func quoted(_ quote: Quote) -> some View {
        HStack(spacing: 6) {
            Image("ph.arrow-bend-up-left").resizable().frame(width: 12, height: 12)
            Text(quote.text.map { "\(quote.from ?? ""): \($0)" } ?? "Message gone").lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(.secondarySystemBackground), in: .capsule)
        .onTapGesture { if quote.text != nil { onQuote(quote.id) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(quote.text.map { "Reply to \(quote.from ?? ""): \($0)" } ?? "Reply to a message that's gone")
        .accessibilityAddTraits(quote.text != nil ? .isButton : [])
    }
}

/// An ask for a photo: a card with a camera, and on the partner's side a button to send one, which
/// opens the camera (or Photos, where there's no camera or they choose it from the menu).
private struct PhotoAskBubble: View {
    @Environment(\.playMood) private var playMood
    let from: String
    let mine: Bool
    let first: Bool
    let last: Bool
    let onSend: (Bool) -> Void

    private var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image("ph.camera").resizable().frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(mine ? "You asked for a photo" : "\(from) asked for a photo").font(.subheadline.weight(.semibold))
                    Text(mine ? "They can answer with one tap." : "Send one now?").font(.caption).opacity(0.75)
                }
            }
            if !mine {
                HStack(spacing: 8) {
                    if hasCamera {
                        Button { onSend(true) } label: { Label("Camera", image: "ph.camera").foregroundStyle(buttonText) }
                    }
                    Button { onSend(false) } label: { Label("Library", image: "ph.image").foregroundStyle(buttonText) }
                }
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(playMood ? Color.play : Color.primary)
            }
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(fill, in: UnevenRoundedRectangle(
            topLeadingRadius: !mine && !first ? 5 : 20, bottomLeadingRadius: !mine && !last ? 5 : 20,
            bottomTrailingRadius: mine && !last ? 5 : 20, topTrailingRadius: mine && !first ? 5 : 20, style: .continuous))
        .animation(AppModel.motion, value: playMood)
    }

    private var textColor: Color { mine ? (playMood ? Color.white : Color(.systemBackground)) : Color.primary }
    private var buttonText: Color { playMood ? .white : Color(.systemBackground) }

    private var fill: Color {
        switch (mine, playMood) {
        case (true, true): .play
        case (true, false): .primary
        case (false, true): Color.play.opacity(0.14)
        case (false, false): Color(.secondarySystemBackground)
        }
    }
}

/// What a reply shows of the message it answers; no text once the original has vanished.
struct Quote: Equatable {
    let id: String
    let from: String?
    let text: String?
}

/// The bubble itself, also drawn over the message field while a message I send takes off. One to
/// five emoji alone show large, with no bubble, as in Signal. A reply carries its quote on top.
private struct BubbleText: View {
    @Environment(\.playMood) private var playMood
    @Environment(\.overPhoto) private var overPhoto
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    let text: String
    let mine: Bool
    var first = true
    var last = true
    var quote: Quote? = nil
    var onQuote: ((String) -> Void)? = nil

    var body: some View {
        if quote == nil, let count = jumboEmojiCount(text) {
            Text(text)
                .font(.system(size: bodySize * CGFloat(jumboEmojiScale(count))))
                .padding(.horizontal, 2)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let quote { quoted(quote) }
                Text(linked(text))
            }
                .foregroundStyle(textColor)
                .tint(textColor)
                .padding(.horizontal, 14)
                .padding(.top, quote == nil ? 9 : 8)
                .padding(.bottom, 9)
                .background {
                    if overPhoto && !mine {
                        shape.fill(.regularMaterial)
                    } else {
                        shape.fill(fill)
                    }
                }
                .animation(AppModel.motion, value: playMood)
                .animation(AppModel.motion, value: overPhoto)
        }
    }

    private var textColor: Color { mine ? (playMood ? Color.white : Color(.systemBackground)) : Color.primary }

    /// Signal's quote: a bar, who wrote it and two lines of it, on a tint of the bubble. A tap goes to it.
    private func quoted(_ quote: Quote) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(textColor.opacity(0.6)).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                if let from = quote.from { Text(from).font(.caption.weight(.semibold)) }
                Text(quote.text ?? "Message gone").font(.caption).italic(quote.text == nil).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(textColor.opacity(0.85))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(textColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, -6)
        .contentShape(.rect)
        .onTapGesture { if quote.text != nil { onQuote?(quote.id) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(quote.text.map { "Reply to \(quote.from ?? ""): \($0)" } ?? "Reply to a message that's gone")
        .accessibilityAddTraits(quote.text != nil && onQuote != nil ? .isButton : [])
    }

    /// Round, except the corners on my side that touch the next or previous message of the group.
    private var shape: UnevenRoundedRectangle {
        let wide: CGFloat = 20, tucked: CGFloat = 5
        return UnevenRoundedRectangle(
            topLeadingRadius: !mine && !first ? tucked : wide,
            bottomLeadingRadius: !mine && !last ? tucked : wide,
            bottomTrailingRadius: mine && !last ? tucked : wide,
            topTrailingRadius: mine && !first ? tucked : wide,
            style: .continuous
        )
    }

    private var fill: Color {
        switch (mine, playMood) {
        case (true, true): .play
        case (true, false): .primary
        case (false, true): Color.play.opacity(0.14)
        case (false, false): Color(.secondarySystemBackground)
        }
    }
}

/// Swipe a message right to answer it, left for its details, as in Signal. It follows the finger;
/// past 55 pt a light tap and a bounce of the icon say that letting go will do it, and it springs
/// back. Only a sideways swipe starts it, so scrolling is untouched. iOS 18 and later; before, the
/// same actions are in the message's menu.
private struct MessageSwipe: ViewModifier {
    @Binding var swiping: Bool
    let onReply: () -> Void
    let onInfo: () -> Void
    @State private var offset: CGFloat = 0
    /// 1 past the reply threshold, -1 past the info one, 0 neither.
    @State private var armed = 0
    private let threshold: CGFloat = 55

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .offset(x: shown)
                .overlay(alignment: .leading) {
                    icon("ph.arrow-bend-up-left", active: armed == 1, progress: offset / threshold)
                        .offset(x: shown - 40)
                }
                .overlay(alignment: .trailing) {
                    icon("ph.info", active: armed == -1, progress: -offset / threshold)
                        .offset(x: shown + 40)
                }
                .gesture(HorizontalPan(changed: changed, ended: ended))
                .accessibilityAction(named: "Reply", onReply)
                .accessibilityAction(named: "Info", onInfo)
        } else {
            content
        }
    }

    /// Follows the finger up to the threshold, then gives way slowly.
    private var shown: CGFloat {
        let distance = abs(offset)
        guard distance > threshold else { return offset }
        return (offset < 0 ? -1 : 1) * (threshold + (distance - threshold) * 0.25)
    }

    private func icon(_ name: String, active: Bool, progress: CGFloat) -> some View {
        Image(name).resizable().frame(width: 18, height: 18)
            .frame(width: 30, height: 30)
            .background(.ultraThinMaterial, in: .circle)
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .scaleEffect(active ? 1.16 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.45), value: active)
            .opacity(min(1, max(0, progress)))
            .accessibilityHidden(true)
    }

    private func changed(_ x: CGFloat) {
        if !swiping { swiping = true }
        offset = x
        let side = x >= threshold ? 1 : (x <= -threshold ? -1 : 0)
        if side != armed {
            armed = side
            if side != 0 { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
    }

    private func ended(_ x: CGFloat) {
        let action = armed
        armed = 0
        swiping = false
        withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { offset = 0 }
        if action == 1 { onReply() } else if action == -1 { onInfo() }
    }
}

/// A pan that only starts when the finger moves sideways, and lets the conversation's scrolling be.
@available(iOS 18, *)
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: changed(x)
        case .ended: ended(x)
        default: ended(0) // cancelled: nothing happens
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.5
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// A message's details, as Signal shows on a left swipe: when it was sent, reached their phone and
/// was seen, and when it disappears. It closes onto "Message gone" if it vanishes meanwhile.
private struct MessageInfo: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        NavigationStack {
            Group {
                if let message = model.messages.first(where: { $0.id == id }) {
                    details(message)
                } else {
                    ContentUnavailableView("Message gone", image: "ph.hourglass", description: Text("It disappeared."))
                }
            }
            .navigationTitle("Message Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func details(_ message: ChatMessage) -> some View {
        let mine = message.from == model.me
        return List {
            Section { Text(message.summary).lineLimit(6) }
            Section {
                row(mine ? "Sent" : "Received", message.at)
                if mine {
                    row("Delivered", message.deliveredAt)
                    row("Seen", message.seenAt)
                } else {
                    row("Seen", message.seenAt)
                }
            } footer: {
                if mine && model.security?.partnerSendsReceipts != true {
                    Text("\(model.partnerName)'s phone doesn't confirm delivery yet.")
                }
            }
            Section {
                if message.play && model.playOn {
                    Label("Kept while Play Mood is on", image: "ph.infinity")
                } else if let seenAt = message.seenAt {
                    Label { Text("Disappears in \(Text(timerInterval: Date.now...max(Date.now, seenAt.addingTimeInterval(vanishAfter)), countsDown: true))") }
                        icon: { Image("ph.hourglass") }
                        .monospacedDigit()
                } else {
                    Label("Disappears 30 seconds after it's seen", image: "ph.hourglass")
                }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ date: Date?) -> some View {
        LabeledContent(title) {
            if let date {
                Text(date, format: .dateTime.hour().minute().second())
            } else {
                Text("Not yet")
            }
        }
    }
}

/// Their side, while they write: three dots that swell and brighten one after the other, Signal's
/// rhythm (a 1.5 s cycle, 0.15 s apart). Still dots with Reduce Motion.
private struct TypingBubble: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playMood) private var playMood
    @Environment(\.overPhoto) private var overPhoto

    var body: some View {
        HStack {
            TimelineView(.animation(paused: reduceMotion)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.5)
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { dot in
                        let swell = reduceMotion ? 0.5 : max(0, 1 - abs(phase - (0.3 + 0.15 * Double(dot))) / 0.3)
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 8, height: 8)
                            .scaleEffect(0.75 + 0.25 * swell)
                            .opacity(0.4 + 0.6 * swell)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background {
                if overPhoto {
                    Capsule().fill(.regularMaterial)
                } else {
                    Capsule().fill(playMood ? Color.play.opacity(0.14) : Color(.secondarySystemBackground))
                }
            }
            Spacer(minLength: 60)
        }
        .padding(.top, 10)
        .accessibilityElement()
        .accessibilityLabel("\(model.partnerName) is typing")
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
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 22, style: .continuous))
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
                Label(model.notificationsDenied ? "Notifications are off" : "Know when something arrives",
                      image: model.notificationsDenied ? "ph.bell-slash" : "ph.bell")
                    .font(.footnote.weight(.semibold))
                Text(model.notificationsDenied
                    ? "You won't know when \(model.partnerName) writes or sends you a photo."
                    : "Get notified when \(model.partnerName) writes, sends a photo or opens yours.")
                    .foregroundStyle(.secondary)
                if model.notificationsDenied {
                    Button("Open Settings") { openURL(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground)).controlSize(.small)
                } else {
                    Button("Turn On Notifications") { Task { await model.enableNotifications() } }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground)).controlSize(.small)
                }
            }
        }
    }
}

/// Play Mood in the top-right corner. It starts only when both of you agree; either can end it.
private struct PlayMoodMenu: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEnd = false

    var body: some View {
        Menu {
            Section(subtitle) { actions }
        } label: {
            Label("Play Mood", image: model.playOn ? "ph.infinity-bold" : "ph.infinity")
                .symbolEffect(.pulse, isActive: model.play.state == "requested")
        }
        .confirmationDialog("End Play Mood?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End Play Mood", role: .destructive) { Task { await model.stopPlay() } }
        } message: {
            Text("Messages and opened photos from Play Mood will vanish. Unopened photos can still be viewed once.")
        }
    }

    private var invitedByMe: Bool { model.play.by == model.me }

    private var subtitle: String {
        switch model.play.state {
        case "on": "Play Mood is on: nothing vanishes until it ends, photos can be viewed again"
        case "requested" where invitedByMe: "Waiting for \(model.partnerName) to join…"
        case "requested": "\(model.play.by ?? model.partnerName) invites you to Play Mood"
        default: "Play Mood: keep messages and photos until it ends, when you both agree"
        }
    }

    @ViewBuilder private var actions: some View {
        switch model.play.state {
        case "on":
            Button("End Play Mood", role: .destructive) { confirmEnd = true }
        case "requested" where invitedByMe:
            Button("Cancel Invitation") { Task { await model.stopPlay() } }
        case "requested":
            Button { Task { await model.startPlay() } } label: { Label("Join", image: "ph.check") }
            Button { Task { await model.stopPlay() } } label: { Label("Decline", image: "ph.x") }
        default:
            Button { Task { await model.startPlay() } } label: { Label("Invite \(model.partnerName)", image: "ph.infinity") }
        }
    }
}

/// Side and corner radius of every photo tile.
private let tileSide: CGFloat = 260
private let tileRadius: CGFloat = 28

/// One photo as a big square: mine filled black (white in dark mode), theirs gray. While Play
/// Mood is on, a Play Mood photo I've opened shows its preview, so it can be seen at a glance.
private struct PhotoTile: View {
    @Environment(AppModel.self) private var model
    let photo: PhotoInfo
    let mine: Bool
    /// Given the preview when there is one, so the viewer can show it without fetching it again.
    let open: (UIImage?) async -> Void
    @State private var preview: UIImage?

    private var isPlay: Bool { photo.play == true }
    private var canOpen: Bool { !mine && (photo.openedAt == nil || (isPlay && model.playOn)) }
    /// My photo, until it's opened: a long press deletes it.
    private var canUnsend: Bool { mine && photo.openedAt == nil }
    /// Only replayable photos: fetching an unopened one would open it, and my own keys are gone.
    private var previewable: Bool { !mine && isPlay && model.playOn && photo.openedAt != nil }

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 0) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 6) {
                // Hit-testable for my unopened photo too, so it takes the long press; a tap on it does nothing.
                Button { if canOpen { Task { await open(previewable ? preview : nil) } } } label: { square }
                    .buttonStyle(.plain)
                    .allowsHitTesting(canOpen || canUnsend) // not .disabled: that would dim the tile to grey
                    .contextMenu {
                        if canUnsend {
                            Button(role: .destructive) { Task { await model.unsend(photo) } } label: { Label("Delete", image: "ph.trash") }
                        }
                    }
                    .accessibilityLabel(accessibilityText)
                    .accessibilityHint(canOpen ? (isPlay ? "Opens the photo" : "Opens the photo. It can be viewed only once.") : "")
                if isPlay && model.playOn { saveRow }
            }
            if !mine { Spacer(minLength: 0) }
        }
        .padding(.top, 10)
        .animation(AppModel.motion, value: photo)
        .animation(AppModel.motion, value: model.playOn)
        .task(id: previewable) {
            guard previewable else { preview = nil; return }
            preview = await model.preview(photo)
        }
    }

    private var square: some View {
        ZStack {
            if mine { Color.primary } else { Color(.secondarySystemBackground) }
            if let preview, previewable {
                CaptureProof(image: preview, fill: true)
                    .transition(.opacity)
            } else {
                VStack(spacing: 8) {
                    Image(icon).resizable().frame(width: 52, height: 52)
                    Text(caption).font(.footnote.weight(.medium))
                }
                .opacity(!mine && !canOpen ? 0.4 : 1)
            }
        }
        .foregroundStyle(mine ? Color(.systemBackground) : Color.primary)
        .frame(width: tileSide, height: tileSide)
        .clipShape(RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(alignment: .topLeading) {
            if isPlay { badge(Image("ph.infinity").resizable().frame(width: 14, height: 14)) }
        }
        .overlay(alignment: .bottomTrailing) { badge(meta) }
        .contentShape(RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
    }

    private var icon: String {
        if mine { return photo.openedAt == nil ? "ph.paper-plane-tilt-light" : "ph.checks-light" }
        return canOpen ? "ph.eye-light" : "ph.eye-slash-light"
    }

    private var caption: String {
        if mine { return photo.openedAt == nil ? "Not opened yet" : "Opened" }
        if !canOpen { return "Opened" }
        return photo.openedAt == nil ? "Tap to view" : "View again"
    }

    private var accessibilityText: String {
        let who = mine ? "Your photo" : "Photo from \(photo.from)"
        let kind = isPlay ? "Play Mood" : "view once"
        let state = mine ? caption : (canOpen ? (photo.openedAt == nil ? "not opened yet" : "can be viewed again") : "opened")
        return "\(who), \(kind), \(state), \(photo.at.formatted(.dateTime.hour().minute()))"
    }

    /// Time, and on my photos the delivery state: one check delivered, two checks opened.
    private var meta: some View {
        HStack(spacing: 3) {
            Text(photo.at, format: .dateTime.hour().minute())
            if mine {
                Image(photo.openedAt == nil ? "ph.check" : "ph.checks").resizable().frame(width: 13, height: 13)
            }
        }
        .font(.caption2.monospacedDigit())
    }

    /// Black-on-white label in a tile corner, readable over a preview too.
    private func badge(_ content: some View) -> some View {
        content
            .font(.caption2)
            .foregroundStyle(mine ? Color.primary : Color(.systemBackground))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .padding(.horizontal, 2)
            .background(mine ? Color(.systemBackground) : Color.primary, in: .capsule)
            .padding(12)
            .accessibilityHidden(true)
    }

    /// Asking to save (receiver) and answering (sender), only for Play Mood photos while it's on.
    @ViewBuilder private var saveRow: some View {
        Group {
            switch (mine, photo.save ?? "none") {
            case (false, "none"):
                Button { Task { await model.requestSave(photo) } } label: { Label("Ask to Save", image: "ph.download-simple") }
                    .buttonStyle(.bordered)
            case (false, "requested"):
                Label("Save requested", image: "ph.hourglass").foregroundStyle(.secondary)
            case (false, "approved") where model.savedPhotos.contains(photo.id):
                Label("Saved to Photos", image: "ph.check").foregroundStyle(.secondary)
                    .transition(.blurReplace)
            case (false, "approved"):
                Button { Task { await model.saveToPhotos(photo) } } label: { Label("Save to Photos", image: "ph.download-simple") }
                    .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground)) // white label would vanish on a white (dark mode) button
            case (false, "denied"):
                Label("\(photo.from) would rather you didn't save it", image: "ph.hand").foregroundStyle(.secondary)
            case (true, "requested"):
                HStack {
                    Text("\(model.partnerName) asks to save it").font(.footnote.weight(.semibold))
                    Button("Allow") { Task { await model.answerSave(photo, allow: true) } }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground))
                    Button("Decline") { Task { await model.answerSave(photo, allow: false) } }
                        .buttonStyle(.bordered)
                }
            case (true, "approved"):
                Label("\(model.partnerName) can save it", image: "ph.check").foregroundStyle(.secondary)
            case (true, "denied"):
                Label("You declined saving", image: "ph.hand").foregroundStyle(.secondary)
            default:
                EmptyView()
            }
        }
        .font(.footnote)
        .controlSize(.small)
        .buttonBorderShape(.capsule)
    }
}

/// My photo on its way up: its thumbnail, dimmed, until the server has it. It shows before the
/// photo has even been read (no thumbnail yet). If the upload fails it stays, marked "Not sent",
/// with Retry and Delete, so the photo isn't lost.
private struct UploadTile: View {
    @Environment(AppModel.self) private var model
    let upload: AppModel.Upload

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                ZStack {
                    Color.black
                    if let thumbnail = upload.thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFill().opacity(0.5)
                            .transition(.opacity)
                    }
                    VStack(spacing: 8) {
                        if upload.failed == nil {
                            ProgressView().tint(.white)
                            Text("Sending…").font(.footnote.weight(.medium))
                        } else {
                            Image("ph.warning-circle").resizable().frame(width: 40, height: 40)
                            Text("Not sent").font(.footnote.weight(.medium))
                        }
                    }
                    .foregroundStyle(.white)
                    .id(upload.failed == nil)
                    .transition(.blurReplace)
                }
                .frame(width: tileSide, height: tileSide)
                .clipShape(RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
                .grayscale(1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(upload.failed == nil ? "Sending photo" : "Photo not sent")
                if let failed = upload.failed {
                    HStack(spacing: 8) {
                        Text(failed).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
                        Button { model.discardUpload(upload) } label: { Label("Delete", image: "ph.trash").labelStyle(.iconOnly) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.circle)
                            .tint(.primary)
                        Button { Task { await model.retryUpload(upload) } } label: { Label("Retry", image: "ph.arrow-clockwise") }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .foregroundStyle(Color(.systemBackground))
                    }
                    .font(.footnote)
                    .controlSize(.small)
                    .frame(maxWidth: tileSide, alignment: .trailing)
                    .transition(.opacity)
                }
            }
        }
        .padding(.top, 10)
        .animation(AppModel.motion, value: upload.failed)
        .animation(AppModel.motion, value: upload.thumbnail != nil)
    }
}

/// Shows `image` inside the layer iOS blanks out of screenshots and screen recordings for password
/// fields. shortcut: borrows UITextField's private canvas view; if a future iOS renames it the photo
/// still shows (never lost, since the server already deleted it) but is capturable. Recheck after major iOS updates.
struct CaptureProof: UIViewRepresentable {
    let image: UIImage
    var fill = false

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
        imageView.contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        container.clipsToBounds = true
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

/// Full-screen viewer; the image exists only in memory and is gone when this closes. It opens
/// before the photo has arrived (`image` nil), shows a spinner until then, and fades
/// the photo in; the view-once countdown starts only once the photo is showing.
private struct ViewOnce: View {
    let image: UIImage?
    let from: String
    let replayable: Bool
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var opened = Date.now
    /// Set when time is up, so the photo dissolves before the viewer closes.
    @State private var vanished = false
    /// Pinch or double-tap to look closer, as in Signal's viewer; drag to move around then.
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var shift = CGSize.zero
    @State private var drag = CGSize.zero

    private var scale: CGFloat { min(max(zoom * pinch, 1), 5) }
    /// Not zoomed in, a drag down closes the viewer: the photo follows and the black thins out.
    private var pullDown: CGFloat { zoom > 1 ? 0 : max(0, drag.height) }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(pullDown / 400, 0.6)).ignoresSafeArea()
            if let image {
                CaptureProof(image: image)
                    .ignoresSafeArea()
                    .scaleEffect(scale * (1 - min(pullDown / 2000, 0.15)))
                    .offset(zoom > 1 ? CGSize(width: shift.width + drag.width, height: shift.height + drag.height) : CGSize(width: 0, height: pullDown))
                    .modifier(Vanish(progress: vanished ? 1 : 0, anchor: .center, motion: !reduceMotion))
                    .accessibilityLabel("Photo from \(from)")
                    // As an image, VoiceOver can describe what's in it (VoiceOver › Descriptions).
                    .accessibilityAddTraits(.isImage)
                    .accessibilityZoomAction { action in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            zoom = min(max(zoom + (action.direction == .zoomIn ? 1 : -1), 1), 5)
                            if zoom == 1 { shift = .zero }
                        }
                    }
                    .transition(.opacity)
            } else {
                ProgressView()
                    .tint(.white)
                    .controlSize(.large)
                    .accessibilityLabel("Loading photo")
            }
        }
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .overlay(alignment: .top) {
            HStack {
                Text("From \(from)").font(.headline).foregroundStyle(.white)
                Spacer()
                Button(action: close) { Label("Close", image: "ph.x") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .tint(.white)
            }
            .padding()
            .background(.linearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .bottom) {
            Group {
                if image == nil {
                    EmptyView()
                } else if replayable {
                    Text("Play Mood: you can view it again.")
                } else {
                    Text("Gone in \(Text(timerInterval: opened...opened.addingTimeInterval(vanishAfter), countsDown: true))")
                }
            }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
                .padding()
        }
        .contentShape(.rect)
        .gesture(MagnifyGesture()
            .onChanged { pinch = $0.magnification }
            .onEnded { value in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    zoom = min(max(zoom * value.magnification, 1), 5)
                    pinch = 1
                    if zoom == 1 { shift = .zero }
                }
            }
            .simultaneously(with: DragGesture()
                .onChanged { drag = $0.translation }
                .onEnded { value in
                    if zoom > 1 {
                        shift.width += value.translation.width
                        shift.height += value.translation.height
                        drag = .zero
                    } else if image != nil && (value.translation.height > 120 || value.predictedEndTranslation.height > 400) {
                        close()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = .zero }
                    }
                }))
        .onTapGesture(count: 2) {
            guard image != nil else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                if zoom > 1 { zoom = 1; shift = .zero } else { zoom = 2.5 }
            }
        }
        // Not while it's loading: a stray second tap on the tile would close it, and a view-once
        // photo is used up by then. The close button still works for a slow connection.
        .onTapGesture { if image != nil { close() } }
        // Leaving the app closes it, as Signal does with view-once media: it isn't left on screen
        // for the app switcher, or for whoever picks the phone up next.
        .onChange(of: scenePhase) { _, phase in if phase == .background { close() } }
        // VoiceOver's two-finger scrub closes it, as it does any screen.
        .accessibilityAction(.escape) { close() }
        .statusBarHidden()
        .task(id: image != nil) {
            guard image != nil, !replayable else { return }
            opened = .now
            try? await Task.sleep(for: .seconds(vanishAfter))
            guard !Task.isCancelled else { return }
            withAnimation(AppModel.vanish) { vanished = true }
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.2 : AppModel.vanishDuration))
            close()
        }
    }
}

/// The text with its web links tappable and underlined, in the bubble's own colour.
private func linked(_ text: String) -> AttributedString {
    var out = AttributedString(text)
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
    for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        guard let url = match.url, let range = Range(match.range, in: text),
              let lower = AttributedString.Index(range.lowerBound, within: out),
              let upper = AttributedString.Index(range.upperBound, within: out) else { continue }
        out[lower..<upper].link = url
        out[lower..<upper].underlineStyle = .single
    }
    return out
}

/// A link's card under its message: the page's picture, title and site, as the sender's phone saw
/// them. A tap opens the link.
private struct LinkCard: View {
    @Environment(\.openURL) private var openURL
    let link: LinkPreview
    private let width: CGFloat = 250

    var body: some View {
        Button { if let url = URL(string: link.url) { openURL(url) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let data = link.image, let image = UIImage(data: data), image.size.width > 0 {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: min(max(width * image.size.height / image.size.width, 110), 260))
                        .clipped()
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let title = link.title { Text(title).font(.subheadline.weight(.semibold)).lineLimit(2) }
                    if let text = link.text, !text.isEmpty { Text(text).font(.footnote).lineLimit(5) }
                    Text(link.site ?? URL(string: link.url)?.host() ?? link.url)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: width)
            .background(Color(.secondarySystemBackground))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color(.separator).opacity(0.6), lineWidth: 0.5))
            .contentShape(.rect(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel([link.title, link.text, link.site].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens the link")
    }
}

/// Opens or closes a full-screen cover at once, without its slide.
private func withoutAnimation(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}

struct MenuAction: Identifiable {
    var id: String { title }
    let title: String
    let image: String
    var destructive = false
    let run: () -> Void
}

/// A message's menu, as in Signal: the blurred conversation, large reactions over the message
/// (+ opens the emoji keyboard for any other), and what can be done with it underneath.
private struct MessageMenu<Preview: View>: View {
    @Environment(\.dismiss) private var dismiss
    let mine: Bool
    let choices: [String]
    let current: String?
    let time: Date
    let actions: [MenuAction]
    let onReact: (String) -> Void
    @ViewBuilder let preview: Preview
    @State private var shown = false
    @State private var custom = ""
    @State private var typing = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .ignoresSafeArea()
                .opacity(shown ? 1 : 0)
                .onTapGesture { close() }
                .accessibilityLabel("Close")
                .accessibilityAddTraits(.isButton)
            VStack(alignment: mine ? .trailing : .leading, spacing: 10) {
                bar
                // Picking any emoji: only the bar, just above the keyboard.
                if !typing {
                    preview
                        .allowsHitTesting(false)
                        .frame(maxHeight: 300, alignment: .top)
                        .clipped()
                    list
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .scaleEffect(shown ? 1 : 0.92, anchor: mine ? .trailing : .leading)
            .opacity(shown ? 1 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: typing)
        }
        .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { shown = true } }
        .accessibilityAction(.escape) { close() }
    }

    private var bar: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { emoji in
                Button { pick(emoji) } label: {
                    Text(emoji)
                        .font(.system(size: 30))
                        .frame(width: 44, height: 44)
                        .background(current == emoji ? Color.secondary.opacity(0.3) : .clear, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(current == emoji ? "Remove \(emoji)" : emoji)
            }
            if typing {
                EmojiField(emoji: $custom, editing: $typing, size: 28) {
                    Reactions.remember(custom)
                    pick(custom)
                }
                .frame(width: 44, height: 44)
                .background(Color(.tertiarySystemFill), in: .circle)
            } else {
                Button { typing = true } label: {
                    Image("ph.plus").resizable().frame(width: 20, height: 20)
                        .frame(width: 44, height: 44)
                        .background(Color(.tertiarySystemFill), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More Reactions")
            }
        }
        .padding(6)
        .background(.regularMaterial, in: .capsule)
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(actions) { action in
                Button { close(then: action.run) } label: {
                    HStack {
                        Text(action.title)
                        Spacer()
                        Image(action.image).resizable().frame(width: 20, height: 20)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(action.destructive ? Color.red : Color.primary)
                Divider()
            }
            Text(time, format: .dateTime.hour().minute())
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: 38)
        }
        .frame(width: 250)
        .background(.regularMaterial, in: .rect(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }

    private func pick(_ emoji: String) {
        guard !emoji.isEmpty else { return }
        close { onReact(emoji) }
    }

    private func close(then run: @escaping () -> Void = {}) {
        typing = false
        withAnimation(.easeOut(duration: 0.15)) { shown = false } completion: {
            withoutAnimation { dismiss() }
            run()
        }
    }
}
