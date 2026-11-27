import Network
import Photos
import SwiftUI
import UserNotifications
import WidgetKit

/// Everything both tabs show, loaded from the server. Errors from a refresh show in a banner above
/// the message field (they're usually no connection); errors from something the user just did show
/// as an alert.
@MainActor @Observable
final class AppModel {
    var partner: Mood?
    /// End-to-end encryption with the partner: verified, or their safety number changed.
    var security: SecureChannel.Status?
    /// Every photo between the two of you, oldest first.
    var thread: [PhotoInfo] = []
    /// Text messages both ways, oldest first, kept on this phone only.
    var messages: [ChatMessage] = []
    var play = PlayState()
    var connectionProblem: String?
    /// A retry is under way, from the banner's Retry button or because the network came back.
    var retrying = false
    var alert: String?
    var showSettings = false
    var showSafetyNumber = false
    /// Photos on their way up, shown as "Sending…" bubbles at the end of the conversation.
    var uploads: [Upload] = []
    var sendingPhoto: Bool { !uploads.isEmpty }
    /// Optimistic changes awaiting the server; refreshes don't overwrite thread/play meanwhile.
    private var inFlight = 0
    /// iOS hasn't asked about notifications yet: the Photos tab offers to turn them on, in context
    /// rather than at launch.
    var canAskForNotifications = false
    /// The user said no (or turned them off): only Settings can turn them back on.
    var notificationsDenied = false
    /// Bumped after each successful send, to trigger haptics.
    var sentCount = 0
    /// While Play Mood is on, the newest photo either of you sent in it, shown behind the
    /// conversation. In memory only, and gone as soon as Play Mood ends.
    var backdrop: Backdrop?
    /// The partner's photo being fetched for the backdrop, so two refreshes don't fetch it twice.
    @ObservationIgnored private var fetchingBackdrop: String?
    /// The partner's photos I haven't opened, downloaded as they arrive so they open at once. Still
    /// sealed (decrypted only on tap), in memory only, and dropped once opened or gone.
    @ObservationIgnored private var preloaded: [String: Data] = [:]
    @ObservationIgnored private var preloading: Set<String> = []
    /// Photos opened from `preloaded` whose "opened" hasn't reached the server yet (say, offline),
    /// with when. Kept across launches, so this phone treats them as opened (they vanish on time
    /// and can't be opened again) until the server knows; each refresh sends them first.
    @ObservationIgnored private var unsentOpens: [String: Date] = sharedDefaults.dictionary(forKey: "unsentOpens") as? [String: Date] ?? [:] {
        didSet { sharedDefaults.set(unsentOpens, forKey: "unsentOpens") }
    }
    /// Settings › Play Mood: new photos as the conversation's background. On unless turned off.
    var photoBackdrops = sharedDefaults.object(forKey: "photoBackdrops") as? Bool ?? true {
        didSet {
            sharedDefaults.set(photoBackdrops, forKey: "photoBackdrops")
            if photoBackdrops { Task { await updateBackdrop() } } else { backdrop = nil }
        }
    }
    /// The photo behind the conversation right now, if any.
    var shownBackdrop: Backdrop? { playOn && photoBackdrops ? backdrop : nil }

    /// Retries as soon as the phone is back online, so the banner goes without waiting for the
    /// live connection's backoff.
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, self.connectionProblem != nil else { return }
                await self.retry()
            }
        }
        pathMonitor.start(queue: .main)
    }

    deinit { pathMonitor.cancel() }

    struct Upload: Identifiable {
        let id = UUID()
        let thumbnail: UIImage?
    }

    struct Backdrop: Equatable {
        /// The photo's id in the conversation.
        let id: String
        let at: Date
        let image: UIImage

        static func == (a: Backdrop, b: Backdrop) -> Bool { a.id == b.id }
    }

    /// Snappy springs, or a short crossfade when Reduce Motion is on.
    static var motion: Animation {
        UIAccessibility.isReduceMotionEnabled ? .easeInOut(duration: 0.2) : .snappy
    }

    /// How long a seen message or opened photo takes to dissolve away.
    static let vanishDuration: TimeInterval = 0.7

    /// A slow dissolve for what disappears, or the same short crossfade when Reduce Motion is on.
    static var vanish: Animation {
        UIAccessibility.isReduceMotionEnabled ? .easeInOut(duration: 0.2) : .easeIn(duration: vanishDuration)
    }

    func refresh() async {
        await sendUnsentOpens()
        do {
            try await SecureChannel.publishKeys()
            try await SecureChannel.receive()
            async let photos = API.thread()
            async let playState = API.play()
            let (serverThread, newPlay) = try await (photos, playState)
            let newThread = serverThread.map { photo in
                guard photo.openedAt == nil, let opened = unsentOpens[photo.id] else { return photo }
                return PhotoInfo(id: photo.id, from: photo.from, at: photo.at, openedAt: opened, play: photo.play, save: photo.save)
            }
            let newSecurity = try SecureChannel.status()
            // Keys of photos that can no longer be opened go, so not even this phone can decrypt them.
            try SecureChannel.forgetPhotoKeys(Set(newThread.filter { $0.from == me || ($0.openedAt != nil && !($0.play == true && newPlay.state == "on")) }.map(\.id)))
            show(newSecurity.messages, animation: Self.motion)
            withAnimation(Self.motion) {
                partner = newSecurity.partnerMood
                security = newSecurity
                if inFlight == 0 {
                    thread = newThread
                    play = newPlay
                }
                connectionProblem = nil
            }
            preload(newThread)
            await updateBackdrop()
            WidgetCenter.shared.reloadAllTimelines()
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            canAskForNotifications = status == .notDetermined
            notificationsDenied = status == .denied
            // The server ignores a token it already has, so registering on every refresh is cheap.
            if status == .authorized || status == .provisional { UIApplication.shared.registerForRemoteNotifications() }
        } catch is CancellationError {
            // The app went inactive mid-refresh (an alert, Control Center); the next activation refreshes.
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            connectionProblem = describe(error)
        }
    }

    /// Tries the server again after a connection problem; the banner shows progress meanwhile.
    func retry() async {
        guard !retrying else { return }
        retrying = true
        await refresh()
        retrying = false
    }

    /// While the app is in the foreground: refresh now, then again whenever the server says the
    /// couple changed. Reconnects with backoff; returns when the calling task is cancelled.
    func stayLive() async {
        var backoff = 1.0
        while !Task.isCancelled {
            if let socket = try? URLSession.shared.webSocketTask(with: API.eventsRequest()) {
                socket.resume()
                await refresh() // catch up on anything missed while disconnected
                do {
                    while !Task.isCancelled {
                        // receive() ignores task cancellation; cancelling the socket ends it.
                        _ = try await withTaskCancellationHandler {
                            try await socket.receive()
                        } onCancel: {
                            socket.cancel(with: .goingAway, reason: nil)
                        }
                        backoff = 1
                        await refresh()
                    }
                } catch {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    var me: String { sharedDefaults.string(forKey: "name") ?? "" }
    var partnerName: String { partner?.from ?? thread.first { $0.from != me }?.from ?? "your partner" }
    var playOn: Bool { play.state == "on" }
    /// Photos from the partner not opened yet: the tab badge.
    var unopened: Int { thread.filter { $0.from != me && $0.openedAt == nil }.count }

    /// Shows `change` at once, then runs `action` on the server; if that fails, the change is
    /// rolled back and an alert explains why. A refresh afterwards settles on the server's state.
    func optimistic(_ change: () -> Void, _ action: () async throws -> Void) async {
        let before = (thread, play)
        withAnimation(Self.motion, change)
        inFlight += 1
        do {
            try await action()
            inFlight -= 1
        } catch {
            inFlight -= 1
            withAnimation(Self.motion) { (thread, play) = before }
            alert = describe(error)
        }
        await refresh()
    }

    /// Invites the partner, or joins their invitation (then Play Mood is on).
    func startPlay() async {
        await optimistic({
            if play.state == "requested" && play.by != me {
                play = PlayState(state: "on", since: .now)
            } else if play.state == "off" {
                play = PlayState(state: "requested", by: me)
            }
        }, API.startPlay)
    }

    /// Ends Play Mood (or cancels / declines an invitation): its photos stop replaying.
    func stopPlay() async {
        await optimistic({
            play = PlayState()
            for i in thread.indices { thread[i].play = false }
        }, API.stopPlay)
    }

    func requestSave(_ photo: PhotoInfo) async {
        await optimistic({ setSave(photo, "requested") }) { try await API.requestSave(photo.id) }
    }

    func answerSave(_ photo: PhotoInfo, allow: Bool) async {
        await optimistic({ setSave(photo, allow ? "approved" : "denied") }) { try await API.answerSave(photo.id, allow: allow) }
    }

    private func setSave(_ photo: PhotoInfo, _ save: String) {
        if let i = thread.firstIndex(where: { $0.id == photo.id }) { thread[i].save = save }
    }

    /// Fetches the photo again (only a Play Mood photo the sender allowed reaches this) and adds it
    /// to the library. Add-only access: Complice can't read the library.
    func saveToPhotos(_ photo: PhotoInfo) async {
        do {
            let data = try await SecureChannel.openPhoto(photo)
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                alert = "Allow Complice to add photos in Settings › Complice › Photos."
                return
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            sentCount += 1
        } catch {
            alert = describe(error)
        }
    }

    func setVerified(_ verified: Bool) async {
        do { try SecureChannel.setVerified(verified) } catch { alert = describe(error) }
        security = try? SecureChannel.status()
    }

    /// The user compared the new safety number: trust it, then fetch what was held back.
    func acceptNewIdentity() async {
        do { try SecureChannel.acceptNewIdentity() } catch { alert = describe(error) }
        await refresh()
    }

    func enableNotifications() async {
        if (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true {
            UIApplication.shared.registerForRemoteNotifications()
        }
        canAskForNotifications = false
    }

    /// Highlights the mood and plays the haptic at once; puts the previous mood back if sending fails.
    func sendMood(_ emoji: String, note: String) async -> Bool {
        let previous = sharedDefaults.string(forKey: "myMood")
        withAnimation(Self.motion) { sharedDefaults.set(emoji, forKey: "myMood") }
        sentCount += 1
        do {
            try await SecureChannel.send(.mood(Mood(from: me, mood: emoji, note: note, at: .now)))
            sharedDefaults.set(Date.now, forKey: "myMoodAt")
            return true
        } catch {
            withAnimation(Self.motion) { sharedDefaults.set(previous, forKey: "myMood") }
            alert = describe(error)
            return false
        }
    }

    /// A one-time code for the partner's new phone, or nil (with an alert) if the server said no.
    func makeInvite() async -> String? {
        do { return try await API.invite() } catch { alert = describe(error); return nil }
    }

    /// My messages on screen that aren't stored on this phone yet. A refresh or tick that lands
    /// before the store has them keeps them, so a new bubble never blinks out and back in.
    private var sendingIDs: Set<String> = []

    /// Puts my message on screen at once, with whatever animation the caller wraps it in.
    /// `deliver` then sends it.
    func post(_ text: String, id: String = UUID().uuidString) -> ChatMessage {
        let pending = ChatMessage(id: id, from: me, text: text, at: .now, play: playOn)
        sendingIDs.insert(pending.id)
        messages.append(pending)
        return pending
    }

    /// Sends a message `post` showed; takes it back if sending fails.
    func deliver(_ pending: ChatMessage) async -> Bool {
        defer { sendingIDs.remove(pending.id) }
        do {
            try await SecureChannel.sendMessage(pending) // same id: the next tick swaps in the stored copy
            sentCount += 1
            return true
        } catch {
            withAnimation(Self.motion) { messages.removeAll { $0.id == pending.id } }
            alert = describe(error)
            return false
        }
    }

    /// Shows the stored messages plus any still sending. When only "seen" stamps changed, nothing
    /// moves on screen, so it updates without an animation instead of re-animating the whole list.
    private func show(_ stored: [ChatMessage], animation: Animation) {
        let storedIDs = Set(stored.map(\.id))
        let next = stored + messages.filter { sendingIDs.contains($0.id) && !storedIDs.contains($0.id) }
        guard next != messages else { return }
        if next.map(\.id) == messages.map(\.id) {
            messages = next
        } else {
            withAnimation(animation) { messages = next }
        }
    }

    /// Messages shown on screen since the last tick; they start vanishing from then.
    private var newlySeen: Set<String> = []

    func saw(_ message: ChatMessage) {
        if message.seenAt == nil { newlySeen.insert(message.id) }
    }

    /// Runs every second while the conversation is on screen: stamps what was seen, drops what vanished.
    func tickMessages() {
        let seen = newlySeen
        newlySeen = []
        guard let kept = try? SecureChannel.updateMessages(seen: seen, playOn: playOn) else { return }
        show(kept, animation: Self.vanish)
    }

    /// A "Sending…" bubble with a thumbnail appears at once and gives way to the real photo.
    func sendPhoto(_ data: Data) async {
        guard let jpeg = uploadJPEG(data) else {
            alert = "That file isn't a photo Complice can read."
            return
        }
        let upload = Upload(thumbnail: UIImage(data: jpeg)?.preparingThumbnail(of: CGSize(width: 160, height: 160)))
        withAnimation(Self.motion) { uploads.append(upload) }
        do {
            let playing = playOn
            let id = try await SecureChannel.sendPhoto(jpeg)
            // My own photo can't be fetched back (its key goes), so the backdrop is this copy.
            if playing && playOn && photoBackdrops, let image = UIImage(data: jpeg) {
                withAnimation(Self.motion) { backdrop = Backdrop(id: id, at: .now, image: image) }
            }
            sentCount += 1
            await refresh()
        } catch {
            alert = describe(error)
        }
        withAnimation(Self.motion) { uploads.removeAll { $0.id == upload.id } }
    }

    /// In Play Mood, a new photo from the partner goes behind the conversation by itself: Play Mood
    /// photos can be viewed again while it's on, so fetching it costs nothing. When Play Mood ends
    /// the backdrop goes (the view dissolves it), like the photos themselves.
    private func updateBackdrop() async {
        guard playOn, photoBackdrops else {
            backdrop = nil
            return
        }
        guard let newest = thread.last(where: { $0.from != me && $0.play == true }),
              newest.at > backdrop?.at ?? .distantPast,
              fetchingBackdrop != newest.id
        else { return }
        fetchingBackdrop = newest.id
        defer { fetchingBackdrop = nil }
        guard let data = try? await openedData(newest), let image = await decoded(data) else { return }
        // Play Mood may have ended, or I sent something newer, while it downloaded.
        guard playOn, photoBackdrops, newest.at > backdrop?.at ?? .distantPast else { return }
        withAnimation(Self.motion) {
            backdrop = Backdrop(id: newest.id, at: newest.at, image: image)
            if let i = thread.firstIndex(where: { $0.id == newest.id }), thread[i].openedAt == nil {
                thread[i] = PhotoInfo(id: newest.id, from: newest.from, at: newest.at, openedAt: .now, play: newest.play, save: newest.save)
            }
        }
    }

    /// Downloads, still sealed, the partner's photos I haven't opened, so the tap only has to
    /// decrypt. The server doesn't count this as opening; `open` does that.
    private func preload(_ photos: [PhotoInfo]) {
        let waiting = Set(photos.filter { $0.from != me && $0.openedAt == nil }.map(\.id))
        preloaded = preloaded.filter { waiting.contains($0.key) }
        for id in waiting where preloaded[id] == nil && !preloading.contains(id) {
            // Its key comes through Signal and may not be here yet; the next refresh tries again.
            guard (try? SecureChannel.photoKey(id)) != nil else { continue }
            preloading.insert(id)
            Task {
                defer { preloading.remove(id) }
                guard let sealed = try? await API.downloadPhoto(id) else { return }
                // Opened (or gone) while it downloaded: don't keep it.
                guard thread.contains(where: { $0.id == id && $0.openedAt == nil }) else { return }
                preloaded[id] = sealed
            }
        }
    }

    /// Tells the server about photos opened from preloaded bytes. Kept for later only when the
    /// server can't be reached; any other answer (such as "already opened") settles it.
    private func sendUnsentOpens() async {
        for id in unsentOpens.keys {
            do {
                try await API.markOpened(id)
                unsentOpens[id] = nil
            } catch is URLError {
            } catch {
                unsentOpens[id] = nil
            }
        }
    }

    /// The photo's JPEG, opening it: decrypted from the preloaded copy when there is one (then the
    /// server is told just after), otherwise fetched, which opens it on the server.
    private func openedData(_ photo: PhotoInfo) async throws -> Data {
        guard let sealed = preloaded.removeValue(forKey: photo.id) else { return try await SecureChannel.openPhoto(photo) }
        let data = try await SecureChannel.openPhoto(photo, sealed: sealed)
        unsentOpens[photo.id] = .now
        Task { await sendUnsentOpens() }
        return data
    }

    /// The server deletes the photo as it hands it over: this works once.
    func open(_ photo: PhotoInfo) async -> UIImage? {
        defer { Task { await refresh() } }
        do {
            guard let image = await decoded(try await openedData(photo)) else {
                alert = "That photo couldn't be shown."
                return nil
            }
            // The server has marked it opened; show that now rather than after the refresh.
            if let i = thread.firstIndex(where: { $0.id == photo.id }), thread[i].openedAt == nil {
                withAnimation(Self.motion) {
                    thread[i] = PhotoInfo(id: photo.id, from: photo.from, at: photo.at, openedAt: .now, play: photo.play, save: photo.save)
                }
            }
            return image
        } catch {
            alert = describe(error)
            return nil
        }
    }

    /// The photo decoded off the main thread. A plain `UIImage(data:)` decodes the JPEG on the
    /// main thread the first time it's drawn, which stalled the viewer as it opened.
    func decoded(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    private func describe(_ error: Error) -> String {
        let offline: Set<URLError.Code> = [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost]
        if let error = error as? URLError, offline.contains(error.code) {
            return "Can't reach Complice. Check your internet connection."
        }
        return error.localizedDescription
    }
}

/// Inline notice for refresh failures, at the top of the Mood tab. The chat shows `ConnectionBanner`.
struct ConnectionNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let problem = model.connectionProblem {
            Label(problem, image: "ph.wifi-slash")
                .foregroundStyle(.orange)
        }
    }
}

struct SettingsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.showSettings = true } label: { Label("Settings", image: "ph.gear-six") }
    }
}
