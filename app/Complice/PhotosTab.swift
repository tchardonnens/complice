import PhotosUI
import SwiftUI

/// The conversation: messages as bubbles and photos as big black-and-white squares, theirs on the
/// left, yours on the right, grouped by day, with Play Mood in the top-right menu.
struct PhotosTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLibrary = false
    @State private var showCamera = false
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
    /// when you're at the bottom; scrolled up, a button takes you down and counts what's new.
    @State private var scrolled = ScrollSpot()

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
                                              first: !joinsPrevious, last: !joinsNext, sendSpace: sendSpace)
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
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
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
                .overlay(alignment: .bottomTrailing) {
                    ZStack {
                        if showJump {
                            jumpToNewest { if let lastID { withAnimation(AppModel.motion) { proxy.scrollTo(lastID, anchor: .bottom) } } }
                        }
                    }
                    .animation(AppModel.motion, value: showJump)
                }
                // initial: also when the first load arrives, so the newest photo is in view. Scrolled
                // up to read, only what I send takes me down.
                .onChange(of: lastID, initial: true) { _, last in
                    guard let last, scrolled.nearBottom || lastIsMine else { return }
                    withAnimation(AppModel.motion) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    ConnectionBanner()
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
                ToolbarItem(placement: .principal) { PlayMoodTitle().animation(AppModel.motion, value: model.playOn) }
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
        model.uploads.last.map { AnyHashable($0.id) } ?? entries.last.map { AnyHashable($0.id) }
    }

    private var lastIsMine: Bool {
        guard model.uploads.isEmpty else { return true }
        switch entries.last {
        case .photo(let photo): return photo.from == model.me
        case .message(let message): return message.from == model.me
        case nil: return false
        }
    }

    /// Their messages that haven't been on screen yet.
    private var unread: Int { model.messages.filter { $0.from != model.me && $0.seenAt == nil }.count }

    private var showJump: Bool { scrolled.pageUp || (!scrolled.nearBottom && unread > 0) }

    /// Bottom right, over the conversation: back to the newest, with how many of theirs are new.
    private func jumpToNewest(_ jump: @escaping () -> Void) -> some View {
        Button(action: jump) {
            Image("ph.arrow-down").resizable().frame(width: 20, height: 20).frame(width: 40, height: 40).glass(.circle)
        }
        .overlay(alignment: .top) {
            if unread > 0 {
                Text(unread, format: .number)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color(.systemBackground))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary, in: .capsule)
                    .offset(y: -10)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .accessibilityLabel(unread > 0 ? "\(unread) new, go to the newest" : "Go to the newest")
        .padding(.trailing, 14)
        .padding(.bottom, 10)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
        .animation(AppModel.motion, value: unread)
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
        HStack(spacing: 10) {
            Button { showLibrary = true } label: {
                Image("ph.image").resizable().frame(width: 24, height: 24).frame(width: 44, height: 44).glass(.circle)
            }
            .accessibilityLabel("Choose from Library")
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(minHeight: 44)
                .glass(.rect(cornerRadius: 22, style: .continuous))
                .overlay(alignment: .leading) {
                    // Sits exactly over the typed text (same 14 pt inset), then flies to its place.
                    if let flying {
                        BubbleText(text: flying.text, mine: true)
                            .matchedGeometryEffect(id: flying.id, in: sendSpace, properties: .position)
                            .transition(.identity)
                            .onAppear { Task { @MainActor in land() } } // next turn: after this frame is laid out
                    }
                }
            if !trimmedDraft.isEmpty {
                Button { send() } label: {
                    Image("ph.paper-plane-tilt").resizable().frame(width: 24, height: 24).frame(width: 44, height: 44).glass(.circle)
                }
                .accessibilityLabel("Send")
                // While catching up only Send waits: disabling the field would drop the keyboard.
                .disabled(model.catchingUp != nil)
                .opacity(model.catchingUp != nil ? 0.5 : 1)
                .transition(.scale.combined(with: .opacity))
            } else if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: {
                    Image("ph.camera").resizable().frame(width: 24, height: 24).frame(width: 44, height: 44).glass(.circle)
                }
                .accessibilityLabel("Take Photo")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .animation(AppModel.motion, value: trimmedDraft.isEmpty)
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Sending happens in two frames. First the text is drawn as a bubble over the field, so
    /// SwiftUI knows where it starts. Then, in one animated change, that bubble goes, the field
    /// clears and the message joins the conversation under the same id: matchedGeometryEffect
    /// carries it from the field to its place. With Reduce Motion it just fades in.
    private func send() {
        let text = trimmedDraft
        guard !text.isEmpty, flying == nil, model.catchingUp == nil else { return }
        if reduceMotion {
            let pending = withAnimation(AppModel.motion) {
                draft = ""
                return model.post(text)
            }
            deliver(pending)
        } else {
            flying = Flying(text: text)
        }
    }

    private func land() {
        guard let flying else { return }
        landed = flying.id
        let pending = withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
            self.flying = nil
            draft = ""
            return model.post(flying.text, id: flying.id)
        }
        deliver(pending)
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
    /// Scrolled up by more than a screen: the way down is worth a button.
    var pageUp = false
}

private extension View {
    /// Follows the scroll position on iOS 18 and later. On iOS 17 the conversation behaves as if
    /// always at the bottom, as it did before.
    @ViewBuilder func onScrollSpotChange(_ action: @escaping (ScrollSpot) -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollGeometryChange(for: ScrollSpot.self) { geometry in
                let below = geometry.contentSize.height + geometry.contentInsets.bottom
                    - geometry.containerSize.height - geometry.contentOffset.y
                return ScrollSpot(nearBottom: below < 80, pageUp: below > geometry.containerSize.height)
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
    /// Shared with the message field, so a message I send flies from there to here.
    let sendSpace: Namespace.ID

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
        .animation(AppModel.motion, value: last)
    }

    /// Seen, it's on its way out: a ring beside it runs down to when it vanishes.
    private var vanishing: Date? {
        guard let seenAt = message.seenAt, !(message.play && model.playOn) else { return nil }
        return seenAt
    }

    private var bubble: some View {
        BubbleText(text: message.text, mine: mine, first: first, last: last)
            .matchedGeometryEffect(id: message.id, in: sendSpace, properties: .position)
            .contextMenu {
                Button { UIPasteboard.general.string = message.text } label: { Label("Copy", image: "ph.copy") }
                if model.canUnsend(message) {
                    Button(role: .destructive) { Task { await model.unsend(message) } } label: { Label("Delete", image: "ph.trash") }
                }
                Text(message.at, format: .dateTime.hour().minute())
            }
            .overlay(alignment: mine ? .bottomLeading : .bottomTrailing) {
                if let vanishing {
                    VanishTimer(seenAt: vanishing)
                        .offset(x: mine ? -20 : 20, y: -4)
                        .transition(.opacity)
                }
            }
            .animation(AppModel.motion, value: vanishing)
            .accessibilityLabel("\(message.from): \(message.text), \(message.at.formatted(.dateTime.hour().minute()))")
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
/// Delivered or Seen, each confirmed by their phone, not the server. Still unconfirmed after a
/// minute, it says so and offers to send it again.
private struct MessageFooter: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let mine: Bool
    let showTime: Bool
    let showStatus: Bool

    var body: some View {
        if mine {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                line(late: isLate(at: context.date))
            }
            .animation(AppModel.motion, value: label)
        } else {
            line(late: false)
        }
    }

    @ViewBuilder private func line(late: Bool) -> some View {
        let status = mine && (showStatus || late || queued)
        if showTime || status {
            HStack(spacing: 4) {
                if showTime { Text(message.at, format: .dateTime.hour().minute()) }
                if showTime && status { Text(verbatim: "·") }
                if status { Text(late ? "Not delivered yet" : label) }
                if late {
                    Button("Resend") { Task { await model.resend(message) } }
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .padding(.leading, 2)
                }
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

    private func isLate(at now: Date) -> Bool {
        guard receipts, message.deliveredAt == nil, !model.isSending(message), !queued else { return false }
        return now.timeIntervalSince(model.resentAt[message.id] ?? message.at) > undeliveredAfter
    }
}

/// The bubble itself, also drawn over the message field while a message I send takes off. One to
/// five emoji alone show large, with no bubble, as in Signal.
private struct BubbleText: View {
    @Environment(\.playMood) private var playMood
    @Environment(\.overPhoto) private var overPhoto
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    let text: String
    let mine: Bool
    var first = true
    var last = true

    var body: some View {
        if let count = jumboEmojiCount(text) {
            Text(text)
                .font(.system(size: bodySize * CGFloat(jumboEmojiScale(count))))
                .padding(.horizontal, 2)
        } else {
            Text(text)
                .foregroundStyle(mine ? (playMood ? Color.white : Color(.systemBackground)) : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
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
        "Photo, \(caption), \(photo.at.formatted(.dateTime.hour().minute()))"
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
    @State private var opened = Date.now
    /// Set when time is up, so the photo dissolves before the viewer closes.
    @State private var vanished = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                CaptureProof(image: image)
                    .ignoresSafeArea()
                    .modifier(Vanish(progress: vanished ? 1 : 0, anchor: .center, motion: !reduceMotion))
                    .accessibilityLabel("Photo from \(from)")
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
        // Not while it's loading: a stray second tap on the tile would close it, and a view-once
        // photo is used up by then. The close button still works for a slow connection.
        .onTapGesture { if image != nil { close() } }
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
