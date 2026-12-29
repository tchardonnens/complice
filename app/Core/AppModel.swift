import Network
import Photos
import SwiftUI
import UserNotifications
import WidgetKit

/// Everything both tabs show, loaded from the server. What the user does shows at once and goes to
/// the server after (see `optimistic`). Errors from a refresh (usually no connection) and from
/// something the user just did (`failure`) show in the banner above the message field.
@MainActor @Observable
final class AppModel {
    var partner: Mood?
    /// End-to-end encryption with the partner: verified, or their safety number changed.
    var security: SecureChannel.Status?
    /// Every photo between the two of you, oldest first.
    var thread: [PhotoInfo] = []
    /// Text messages both ways, oldest first, kept on this phone only.
    var messages: [ChatMessage] = []
    /// The partner is writing, as their open app says over the live connection. It lapses after
    /// 15 s without word from them, and goes as soon as their message arrives. As in Signal.
    var partnerTyping = false
    @ObservationIgnored private var typingLapse: Task<Void, Never>?
    /// The live connection to the server while the app is open; typing goes over it.
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    /// When "typing" last went to the partner; nil once "stopped" has.
    @ObservationIgnored private var typingSaidAt: Date?
    @ObservationIgnored private var typingPause: Task<Void, Never>?
    var play = PlayState()
    /// Can't reach the server: meanwhile look for the partner's phone nearby for a while; found, the
    /// banner offers it. Looking again takes a Retry or reopening the app, not the automatic retries.
    var connectionProblem: String? {
        didSet {
            if connectionProblem == nil { nearby.quiet() } else if oldValue == nil { nearby.look() }
        }
    }
    let nearby = Nearby()
    /// A retry is under way, from the banner's Retry button or because the network came back.
    var retrying = false
    /// Something the user just did that didn't go through (it's been undone on screen), in the
    /// banner with Retry when it can simply be tried again.
    var failure: Failure?
    /// For what needs reading or an answer, such as a permission to give in Settings.
    var alert: String?
    var showSettings = false
    var showSafetyNumber = false
    /// Photos on their way up, shown as "Sending…" tiles at the end of the conversation.
    var uploads: [Upload] = []
    /// Photos the server took but a refresh may not list yet (it asked before they arrived), so
    /// they don't blink out of the conversation and back in.
    @ObservationIgnored private var justSent: [PhotoInfo] = []
    /// Photos the user has saved to their library, marked at once.
    var savedPhotos: Set<String> = []
    /// Optimistic changes awaiting the server; refreshes don't overwrite thread/play meanwhile.
    private var inFlight = 0
    /// Of those, the ones `optimistic` runs, and what was on screen before the first of them.
    @ObservationIgnored private var optimisticRunning = 0
    @ObservationIgnored private var beforeOptimistic: (thread: [PhotoInfo], play: PlayState) = ([], PlayState())
    /// Refreshes overlap, and one that asked earlier can answer later. Each gets a number as it asks;
    /// `newestShown` is the last whose answer counts, so an older one doesn't bring old state back.
    @ObservationIgnored private var refreshes = 0
    @ObservationIgnored private var newestShown = 0
    /// Whether Play Mood is on as the server last said; nil until it has. Play Mood messages are
    /// deleted only when it says no, never on a guess that may be rolled back.
    @ObservationIgnored private var serverPlayOn: Bool?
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

    @ObservationIgnored private var registeredForPush = false

    /// Play Mood photos I've opened, decoded, so a tile scrolling back into view doesn't download
    /// and decrypt the photo again. In memory only, and emptied when Play Mood ends.
    @ObservationIgnored private var previews: [String: PlatformImage] = [:]

    /// The preview of a Play Mood photo I've already opened (fetching it doesn't open anything).
    func preview(_ photo: PhotoInfo) async -> PlatformImage? {
        if let cached = previews[photo.id] { return cached }
        guard let data = try? await SecureChannel.openPhoto(photo), let image = await decoded(data) else { return nil }
        previews[photo.id] = image
        return image
    }

    /// Retries as soon as the phone is back online, so the banner goes without waiting for the
    /// live connection's backoff.
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    init() {
        nearby.onEnvelope = { [weak self] envelope in Task { await self?.receivedNearby(envelope) } }
        nearby.onConnected = { [weak self] in Task { await self?.flushOutbox() } }
        SecureChannel.direct = { [nearby] kind, body in await nearby.send(kind: kind, body: body) }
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
        var thumbnail: PlatformImage?
        /// The photo ready to go, kept until the server has it so a failed upload can be retried…
        var jpeg: Data?
        /// …and as it was sealed for the first try: a retry sends the same one.
        var sealed: SecureChannel.SealedPhoto?
        /// Why it didn't go: the tile then offers Retry and Delete.
        var failed: String?
    }

    struct Failure: Equatable {
        let id = UUID()
        /// What didn't happen, e.g. "Play Mood didn't end".
        let what: String
        /// Why, e.g. no connection.
        let why: String
        let retry: (() async -> Void)?

        static func == (a: Failure, b: Failure) -> Bool { a.id == b.id }
    }

    struct Backdrop: Equatable {
        /// The photo's id in the conversation.
        let id: String
        let at: Date
        let image: PlatformImage

        static func == (a: Backdrop, b: Backdrop) -> Bool { a.id == b.id }
    }

    /// Snappy springs, or a short crossfade when Reduce Motion is on.
    static var motion: Animation {
        Platform.reduceMotion ? .easeInOut(duration: 0.2) : .snappy
    }

    /// How long a seen message or opened photo takes to dissolve away.
    static let vanishDuration: TimeInterval = 0.7

    /// A slow dissolve for what disappears, or the same short crossfade when Reduce Motion is on.
    static var vanish: Animation {
        Platform.reduceMotion ? .easeInOut(duration: 0.2) : .easeIn(duration: vanishDuration)
    }

    func refresh() async {
        await sendUnsentOpens()
        let started = Date.now
        do {
            try await SecureChannel.pairIfNeeded() // every other request is signed by the paired key
            refreshes += 1
            let turn = refreshes
            let sync = try await API.sync()
            if turn > newestShown { try SecureChannel.updateDevices(sync.devices, you: sync.device) }
            try await SecureChannel.publishKeys(prekeysLeft: sync.prekeys)
            try await SecureChannel.receive(sync.inbox, sendingReceipts: false) { [weak self] reading in
                self?.setReading(reading)
            }
            let (serverThread, newPlay) = (sync.thread, sync.play)
            if newPlay.state != "on" { previews = [:] }
            let newSecurity = try SecureChannel.status()
            var newThread = serverThread.map { photo in
                // My photo: their phone's receipt says when, else the server's word. A receipt can be lost (or
                // predate receipts), and the server deleted the photo at that open anyway.
                if photo.from == me {
                    return PhotoInfo(id: photo.id, from: photo.from, at: photo.at, openedAt: newSecurity.photosOpened[photo.id] ?? photo.openedAt, play: photo.play, save: photo.save)
                }
                guard photo.openedAt == nil, let opened = unsentOpens[photo.id] else { return photo }
                return PhotoInfo(id: photo.id, from: photo.from, at: photo.at, openedAt: opened, play: photo.play, save: photo.save)
            }
            // A photo the server took after this refresh asked isn't missing, just not listed yet.
            let listed = Set(newThread.map(\.id))
            justSent.removeAll { $0.at < started || listed.contains($0.id) }
            newThread += justSent
            // Keys of photos that can no longer be opened go, so not even this phone can decrypt them.
            try SecureChannel.forgetPhotoKeys(Set(newThread.filter { $0.from == me || ($0.openedAt != nil && !($0.play == true && newPlay.state == "on")) }.map(\.id)))
            show(newSecurity.messages, animation: Self.motion)
            withAnimation(Self.motion) {
                partner = newSecurity.partnerMood
                security = newSecurity
                if inFlight == 0, turn > newestShown {
                    newestShown = turn
                    thread = newThread
                    play = newPlay
                    serverPlayOn = newPlay.state == "on"
                }
                // Its upload failed only as far as this phone knew: it's there.
                uploads.removeAll { $0.failed != nil && $0.sealed.map { listed.contains($0.id) } == true }
                connectionProblem = nil
            }
            preload(newThread)
            sendReceiptsSoon()
            await flushOutbox()
            await updateBackdrop()
            WidgetCenter.shared.reloadAllTimelines()
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            canAskForNotifications = status == .notDetermined
            notificationsDenied = status == .denied
            // Once per launch: the token rarely changes, and iOS hands it over again when it does.
            if !registeredForPush, status == .authorized || status == .provisional {
                registeredForPush = true
                Platform.registerForRemoteNotifications()
            }
        } catch is CancellationError {
            // The app went inactive mid-refresh (an alert, Control Center); the next activation refreshes.
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            connectionProblem = describe(error)
        }
    }

    /// Something from the partner's phone nearby: shown without the server.
    private func receivedNearby(_ envelope: Envelope) async {
        guard (try? await SecureChannel.receiveDirect(envelope, sendingReceipts: false)) == true else { return }
        showLocal()
        sendReceiptsSoon()
    }

    @ObservationIgnored private var receiptsSoon: Task<Void, Never>?

    /// Receipts go 2 s after messages arrive: with the chat open, the 1 s tick has marked them seen
    /// by then, and one "seen" replaces "delivered" then "seen". With the chat closed, "delivered" goes.
    private func sendReceiptsSoon() {
        receiptsSoon?.cancel()
        receiptsSoon = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            try? await SecureChannel.sendReceipts()
        }
    }

    /// What this phone has, shown without asking the server.
    private func showLocal() {
        guard let status = try? SecureChannel.status() else { return }
        show(status.messages, animation: Self.motion)
        withAnimation(Self.motion) {
            partner = status.partnerMood
            security = status
        }
    }

    /// The server's inbox is being read after the app was closed: the conversation is catching up.
    var readingInbox = false
    @ObservationIgnored private var reading = false

    /// Says it's catching up only when reading takes a while: a new message or receipt is read at
    /// once, and flashing the notice for it would move the message field each time.
    private func setReading(_ on: Bool) {
        reading = on
        guard on else {
            if readingInbox { withAnimation(Self.motion) { readingInbox = false } }
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if reading, !readingInbox { withAnimation(Self.motion) { readingInbox = true } }
        }
    }

    /// "Catching up on 3 messages from Bella…" while what the partner sent is still arriving,
    /// nearby or from the server. The message field waits meanwhile, so nothing is answered out of order.
    var catchingUp: String? {
        if let n = security?.catchingUp, n > 0 { return "Catching up on \(n) message\(n == 1 ? "" : "s") from \(partnerName)…" }
        return readingInbox ? "Catching up on what \(partnerName) sent…" : nil
    }

    /// Sends the messages that waited for a connection, nearby or through the server.
    func flushOutbox() async {
        guard security?.queued.isEmpty == false else { return }
        let tooLate = (try? await SecureChannel.flushOutbox()) ?? []
        showLocal()
        if !tooLate.isEmpty { fail("Your message wasn't deleted", why: "It already reached \(partnerName)'s phone.") }
    }

    /// Tries the server again after a connection problem; the banner shows progress meanwhile.
    func retry() async {
        guard !retrying else { return }
        retrying = true
        await refresh()
        if connectionProblem != nil { nearby.look() }
        retrying = false
    }

    /// While the app is in the foreground: refresh now, then again whenever the server says the
    /// couple changed. Reconnects with backoff; returns when the calling task is cancelled.
    func stayLive() async {
        defer { nearby.stop() } // iOS ends the link in the background anyway
        nearby.listen() // findable while open, for when the partner's phone is the one offline
        if connectionProblem != nil { nearby.look() } // still offline from before: back in the app, look again
        var backoff = 1.0
        while !Task.isCancelled {
            if let socket = try? URLSession.shared.webSocketTask(with: API.eventsRequest()) {
                socket.resume()
                self.socket = socket
                await refresh() // catch up on anything missed while disconnected
                do {
                    while !Task.isCancelled {
                        // receive() ignores task cancellation; cancelling the socket ends it.
                        let frame = try await withTaskCancellationHandler {
                            try await socket.receive()
                        } onCancel: {
                            socket.cancel(with: .goingAway, reason: nil)
                        }
                        backoff = 1
                        switch frame {
                        case .string("typing"): heard(typing: true)
                        case .string("stopped"): heard(typing: false)
                        default: await refresh()
                        }
                    }
                } catch {
                    socket.cancel(with: .goingAway, reason: nil)
                }
                self.socket = nil
                typingSaidAt = nil
                heard(typing: false)
            }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(backoff * 2, 30)
        }
    }

    private func heard(typing: Bool) {
        typingLapse?.cancel()
        if partnerTyping != typing { withAnimation(Self.motion) { partnerTyping = typing } }
        guard typing else { return }
        typingLapse = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.partnerTyping else { return }
            withAnimation(Self.motion) { self.partnerTyping = false }
        }
    }

    /// The message field changed. Signal's rhythm: "typing" at the first keystroke and again every
    /// 10 s while it goes on, "stopped" 3 s after the last one, or as soon as the field is empty
    /// (sent or cleared). Only that it's happening goes to the server, never what's typed.
    func typed(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return stoppedTyping() }
        if typingSaidAt.map({ Date.now.timeIntervalSince($0) >= 10 }) ?? true {
            typingSaidAt = .now
            socket?.send(.string("typing")) { _ in }
        }
        typingPause?.cancel()
        typingPause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.stoppedTyping()
        }
    }

    func stoppedTyping() {
        typingPause?.cancel()
        typingPause = nil
        guard typingSaidAt != nil else { return }
        typingSaidAt = nil
        socket?.send(.string("stopped")) { _ in }
    }

    var me: String { sharedDefaults.string(forKey: "name") ?? "" }
    var partnerName: String { partnerKnown ?? "your partner" }
    /// The partner's name, once they've sent something.
    var partnerKnown: String? { partner?.from ?? thread.first { $0.from != me }?.from }
    var playOn: Bool { play.state == "on" }
    /// Photos from the partner not opened yet: the tab badge.
    var unopened: Int { thread.filter { $0.from != me && $0.openedAt == nil }.count }

    /// Shows `change` at once, then runs `action` on the server; if that fails, the change is
    /// rolled back and the banner says `what` didn't happen, with Retry running `retry`. A refresh
    /// afterwards settles on the server's state.
    func optimistic(_ what: String, retry: @escaping () async -> Void, _ change: () -> Void, _ action: () async throws -> Void) async {
        if optimisticRunning == 0 { beforeOptimistic = (thread, play) }
        withAnimation(Self.motion, change)
        inFlight += 1
        optimisticRunning += 1
        do {
            try await action()
            optimisticRunning -= 1
            landed()
        } catch {
            optimisticRunning -= 1
            landed()
            // With another still on its way, what it shows stays; the refresh after it settles both.
            if optimisticRunning == 0 { withAnimation(Self.motion) { (thread, play) = beforeOptimistic } }
            fail(what, error, retry: retry)
        }
        await refresh()
    }

    /// Something in flight is over: a refresh that asked before now may not know about it.
    private func landed() {
        inFlight -= 1
        newestShown = refreshes
    }

    /// Tells the user, in the banner, that `what` didn't happen.
    func fail(_ what: String, why: String, retry: (() async -> Void)? = nil) {
        withAnimation(Self.motion) { failure = Failure(what: what, why: why, retry: retry) }
    }

    func fail(_ what: String, _ error: Error, retry: (() async -> Void)? = nil) {
        fail(what, why: describe(error), retry: retry)
    }

    /// The banner's Retry: tries the failed action again, optimistic once more.
    func retryFailure() async {
        guard let action = failure?.retry else { return }
        withAnimation(Self.motion) { failure = nil }
        await action()
    }

    func dismissFailure() {
        withAnimation(Self.motion) { failure = nil }
    }

    /// Invites the partner, or joins their invitation (then Play Mood is on).
    func startPlay() async {
        let joining = play.state == "requested" && play.by != me
        await optimistic(joining ? "You didn't join Play Mood" : "\(partnerName) wasn't invited", retry: { [weak self] in await self?.startPlay() }, {
            if joining {
                play = PlayState(state: "on", since: .now)
            } else if play.state == "off" {
                play = PlayState(state: "requested", by: me)
            }
        }, API.startPlay)
    }

    /// Ends Play Mood (or cancels / declines an invitation): its photos stop replaying.
    func stopPlay() async {
        let what = switch play.state {
        case "on": "Play Mood didn't end"
        case "requested" where play.by == me: "Your invitation wasn't cancelled"
        default: "The invitation wasn't declined"
        }
        await optimistic(what, retry: { [weak self] in await self?.stopPlay() }, {
            play = PlayState()
            for i in thread.indices { thread[i].play = false }
        }, API.stopPlay)
    }

    func requestSave(_ photo: PhotoInfo) async {
        await optimistic("Your request to save wasn't sent", retry: { [weak self] in await self?.requestSave(photo) }, {
            setSave(photo, "requested")
        }) { try await API.requestSave(photo.id) }
    }

    func answerSave(_ photo: PhotoInfo, allow: Bool) async {
        await optimistic("Your answer wasn't sent", retry: { [weak self] in await self?.answerSave(photo, allow: allow) }, {
            setSave(photo, allow ? "approved" : "denied")
        }) { try await API.answerSave(photo.id, allow: allow) }
    }

    private func setSave(_ photo: PhotoInfo, _ save: String) {
        if let i = thread.firstIndex(where: { $0.id == photo.id }) { thread[i].save = save }
    }

    /// Shows the photo as saved at once, then fetches it again (only a Play Mood photo the sender
    /// allowed reaches this) and adds it to the library; unmarks it if that fails. Add-only access:
    /// Complice can't read the library.
    func saveToPhotos(_ photo: PhotoInfo) async {
        guard !savedPhotos.contains(photo.id) else { return }
        withAnimation(Self.motion) { _ = savedPhotos.insert(photo.id) }
        sentCount += 1
        do {
            let data = try await SecureChannel.openPhoto(photo)
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                withAnimation(Self.motion) { _ = savedPhotos.remove(photo.id) }
                alert = "Allow Complice to add photos in Settings › Complice › Photos."
                return
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
        } catch {
            withAnimation(Self.motion) { _ = savedPhotos.remove(photo.id) }
            fail("The photo wasn't saved", error, retry: { [weak self] in await self?.saveToPhotos(photo) })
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
            Platform.registerForRemoteNotifications()
        }
        canAskForNotifications = false
    }

    /// Highlights the mood and plays the haptic at once; puts the previous mood back if sending
    /// fails, and the banner offers to send it again.
    func sendMood(_ emoji: String, note: String) async {
        if moodsOnTheirWay == 0 { sharedMood = sharedDefaults.string(forKey: "myMood") }
        moodsOnTheirWay += 1
        defer { moodsOnTheirWay -= 1 }
        withAnimation(Self.motion) { sharedDefaults.set(emoji, forKey: "myMood") }
        sentCount += 1
        do {
            try await SecureChannel.send(.mood(Mood(from: me, mood: emoji, note: note, at: .now)))
            sharedMood = emoji
            sharedDefaults.set(Date.now, forKey: "myMoodAt")
        } catch {
            // Unless another mood was picked meanwhile.
            if sharedDefaults.string(forKey: "myMood") == emoji {
                withAnimation(Self.motion) { sharedDefaults.set(sharedMood, forKey: "myMood") }
            }
            fail("Your mood wasn't shared", error, retry: { [weak self] in await self?.sendMood(emoji, note: note) })
        }
    }

    /// My last mood that went, to go back to when the next ones don't.
    @ObservationIgnored private var sharedMood: String?
    @ObservationIgnored private var moodsOnTheirWay = 0

    // MARK: Linked devices

    /// My linked devices (a Mac), as the server last listed them.
    var linkedDevices: [DeviceRef] {
        _ = security // re-read after each refresh
        return SecureChannel.myLinkedDevices()
    }

    /// Links the Mac whose QR code the Camera opened; the alert says how it went.
    func link(_ offer: Linking.Offer) async {
        do {
            try await Linking.approve(offer)
            linkMessage = "Your Mac is setting up. Messages from now on reach it too."
        } catch let error as API.Failure where error.status == 404 {
            alert = "Complice's server needs an update before you can link a Mac."
        } catch {
            alert = describe(error)
        }
        await refresh()
    }

    /// Said once a Mac has been linked.
    var linkMessage: String?

    func unlink(_ device: DeviceRef) async {
        do { try await API.unlink(device.device) } catch { alert = describe(error) }
        await refresh()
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
    func post(_ text: String, id: String = UUID().uuidString, replyTo: String? = nil, media: Media? = nil, ask: String? = nil, location: Location? = nil) -> ChatMessage {
        let pending = ChatMessage(id: id, from: me, text: text, at: .now, play: playOn, replyTo: replyTo, media: media, ask: ask, location: location)
        sendingIDs.insert(pending.id)
        messages.append(pending)
        return pending
    }

    /// Asks my partner for a photo: a message their build shows as a card with a button to send one,
    /// and an older build as its text. Shown at once, like any message.
    func askForPhoto(replyTo: String? = nil) async {
        let pending = withAnimation(Self.motion) { post(ChatMessage.photoAskText, replyTo: replyTo, ask: ChatMessage.photoAsk) }
        _ = await deliver(pending)
    }

    // MARK: Locations

    /// Shares a place, or the start of a live location, shown at once like any message. An older
    /// build shows its text: where, in words, with an Apple Maps link. Returns the message's id once
    /// it's sent (or waiting for a connection), nil if it didn't go.
    func shareLocation(_ location: Location, replyTo: String? = nil) async -> String? {
        let until = location.liveUntil?.formatted(date: .omitted, time: .shortened)
        let pending = withAnimation(Self.motion) { post(location.fallback(until: until), replyTo: replyTo, location: location) }
        return await deliver(pending) ? pending.id : nil
    }

    /// My live location moved or stopped: my bubble shows it at once.
    func showLocation(_ id: String, _ location: Location) {
        guard let i = messages.firstIndex(where: { $0.id == id }), let now = messages[i].location, now.isLive else { return }
        withAnimation(Self.motion) { messages[i].location = now.updated(by: location) }
    }

    /// Sends a message `post` showed; takes it back if sending fails (the caller puts the text
    /// back in the field, so the banner needs no Retry).
    func deliver(_ pending: ChatMessage) async -> Bool {
        defer { sendingIDs.remove(pending.id) }
        var pending = pending
        // A link's card is made here, on my phone, and travels with the message.
        if pending.media == nil, pending.link == nil, pending.location == nil, let url = LinkPreviews.firstURL(in: pending.text),
           let preview = await LinkPreviews.make(for: url) {
            pending.link = preview
            // Long text and a picture could still pass the server's 64 KB: then the card goes without it.
            if let size = try? JSONEncoder().encode(pending).count, size > 40_000 { pending.link?.image = nil }
            if let i = messages.firstIndex(where: { $0.id == pending.id }) {
                withAnimation(Self.motion) { messages[i].link = pending.link }
            }
        }
        // A sticker or GIF goes up first, so the message never arrives without it. It can't wait
        // for a connection like text: it goes now or the banner offers to try again.
        if let media = pending.media, let sealed = unsentMedia.removeValue(forKey: pending.id) {
            do {
                try await API.uploadMedia(sealed: sealed, id: media.id)
            } catch {
                withAnimation(Self.motion) { messages.removeAll { $0.id == pending.id } }
                let what = media.isGIF ? "Your GIF wasn't sent" : "Your sticker wasn't sent"
                let retry: () async -> Void = { [weak self] in
                    guard let self else { return }
                    let again = withAnimation(Self.motion) { self.post(pending.text, replyTo: pending.replyTo, media: media) }
                    self.unsentMedia[again.id] = sealed
                    _ = await self.deliver(again)
                }
                if Self.isGone(error) {
                    fail(what, why: "The Complice server needs an update before it can carry stickers and GIFs.")
                } else {
                    fail(what, error, retry: retry)
                }
                return false
            }
        }
        do {
            // Behind messages already waiting, so they all arrive in order.
            if security?.queued.isEmpty == false { throw URLError(.notConnectedToInternet) }
            try await SecureChannel.sendMessage(pending) // same id: the next tick swaps in the stored copy
            sentCount += 1
            return true
        } catch where Self.isOffline(error) {
            // No server and no phone nearby: it waits here and goes on its own when either is back.
            let cutOff = [.timedOut, .networkConnectionLost].contains((error as? URLError)?.code)
            guard (try? SecureChannel.enqueue(pending, mayHaveArrived: cutOff)) != nil else { return false }
            showLocal()
            // Say so and look for their phone now, without waiting for a refresh to fail.
            if connectionProblem == nil { connectionProblem = describe(error) } else { nearby.look() }
            Task { await flushOutbox() } // in case the connection is already back
            return true
        } catch {
            withAnimation(Self.motion) { messages.removeAll { $0.id == pending.id } }
            fail("Your message wasn't sent", error)
            return false
        }
    }

    func isSending(_ message: ChatMessage) -> Bool { sendingIDs.contains(message.id) }

    /// Reacts to a message, shown at once; the same emoji again takes it back, as in Signal.
    func react(to message: ChatMessage, with emoji: String) async {
        let id = message.id
        let shown = messages.first { $0.id == id }?.myReaction
        let next = shown == emoji ? nil : emoji
        reactions[id] = (count: (reactions[id]?.count ?? 0) + 1, sent: reactions[id].map { $0.sent } ?? shown)
        defer {
            reactions[id]?.count -= 1
            if reactions[id]?.count == 0 { reactions[id] = nil }
        }
        setMyReaction(id, next)
        do {
            try await SecureChannel.react(to: id, with: next)
            reactions[id]?.sent = next
        } catch {
            // Back to the last one that went, unless I've changed it again meanwhile.
            let sent = reactions[id]?.sent
            try? SecureChannel.undoReaction(to: id, with: next, sent: sent)
            if messages.first(where: { $0.id == id })?.myReaction == next { setMyReaction(id, sent) }
            fail("Your reaction wasn't sent", error, retry: { [weak self] in
                guard let self, let current = self.messages.first(where: { $0.id == message.id }) else { return }
                await self.react(to: current, with: emoji)
            })
        }
    }

    /// By message: how many of my reactions are on their way, and the last one that went.
    @ObservationIgnored private var reactions: [String: (count: Int, sent: String?)] = [:]

    private func setMyReaction(_ id: String, _ emoji: String?) {
        guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { messages[i].myReaction = emoji }
    }

    /// Whether my message can still be taken back: it hasn't reached their phone, as far as I know.
    func canUnsend(_ message: ChatMessage) -> Bool {
        message.from == me && message.deliveredAt == nil && !isSending(message)
    }

    /// Takes my message back before it reaches their phone; gone at once, back if that's too late.
    func unsend(_ message: ChatMessage) async {
        withAnimation(Self.motion) { messages.removeAll { $0.id == message.id } }
        do {
            try await SecureChannel.unsend(message)
            if let media = message.media { try? await API.deleteMedia(media.id) }
        } catch ChannelError.mayHaveArrived {
            showLocal()
            fail("\(partnerName) may have your message", why: "It's deleted here, but a copy may already have reached their phone.")
        } catch {
            showLocal()
            fail("Your message wasn't deleted", why: Self.isGone(error) ? "It already reached \(partnerName)'s phone." : describe(error))
        }
    }

    /// Deletes my photo before it's opened; gone at once, back if it was opened meanwhile.
    func unsend(_ photo: PhotoInfo) async {
        withAnimation(Self.motion) { thread.removeAll { $0.id == photo.id } }
        justSent.removeAll { $0.id == photo.id }
        inFlight += 1
        do {
            try await API.unsendPhoto(photo.id)
            landed()
        } catch {
            landed()
            fail("Your photo wasn't deleted", why: Self.isGone(error) ? "\(partnerName) already opened it." : describe(error))
        }
        await refresh()
    }

    private static func isGone(_ error: Error) -> Bool { (error as? API.Failure)?.status == 404 }

    /// When I last sent an unconfirmed message again, so it doesn't offer Send Again again at once.
    var resentAt: [String: Date] = [:]

    /// Mine, on the server for over a minute and still not confirmed by their phone: the long-press
    /// menu offers Send Again, in case their phone couldn't read it.
    func mightBeLost(_ message: ChatMessage) -> Bool {
        guard message.from == me, security?.partnerSendsReceipts == true, message.deliveredAt == nil,
              !isSending(message), security?.queued.contains(message.id) != true else { return false }
        return Date.now.timeIntervalSince(resentAt[message.id] ?? message.at) > undeliveredAfter
    }

    /// Sends my message again when their phone hasn't confirmed it, say because it couldn't decrypt it.
    func resend(_ message: ChatMessage) async {
        resentAt[message.id] = .now
        do {
            try await SecureChannel.resend(message)
            sentCount += 1
        } catch {
            resentAt[message.id] = nil
            fail("Your message wasn't sent again", error, retry: { [weak self] in await self?.resend(message) })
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
            let shownIDs = Set(messages.map(\.id))
            let theirsArrived = next.contains { $0.from != me && !shownIDs.contains($0.id) }
            if theirsArrived { typingLapse?.cancel() }
            withAnimation(animation) {
                messages = next
                if theirsArrived { partnerTyping = false } // their message takes the dots' place
            }
            forgetVanishedMedia()
        }
    }

    // MARK: Stickers and GIFs

    /// Stickers and GIFs of the conversation, decrypted, by media id. A bubble draws its own as
    /// soon as it's here, so mine show the moment they're sent.
    var media: [String: Data] = [:]
    /// Those that didn't download: the bubble offers a tap to try again.
    var mediaFailed: Set<String> = []
    @ObservationIgnored private var loadingMedia: Set<String> = []
    /// My stickers and GIFs, sealed and waiting to be uploaded by `deliver`, by message id.
    @ObservationIgnored private var unsentMedia: [String: Data] = [:]
    /// My stickers, newest first.
    var stickers: [Sticker] = StickerLibrary.load()
    /// A sticker is being cut out of a photo.
    var makingSticker = false

    /// Fetches a sticker or GIF the conversation shows: from this phone if it's here, else from
    /// the server, decrypted with the key that came in the message.
    func loadMedia(_ item: Media) async {
        guard media[item.id] == nil, !loadingMedia.contains(item.id) else { return }
        if let cached = MediaFiles.cached(item.id) {
            media[item.id] = cached
            return
        }
        loadingMedia.insert(item.id)
        defer { loadingMedia.remove(item.id) }
        do {
            let data = try PhotoCrypto.open(try await API.downloadMedia(item.id), key: item.key)
            MediaFiles.store(data, as: item.id)
            mediaFailed.remove(item.id)
            withAnimation(Self.motion) { media[item.id] = data }
        } catch {
            mediaFailed.insert(item.id)
        }
    }

    /// Drops the stickers and GIFs whose messages vanished, here and on disk.
    private func forgetVanishedMedia() {
        let ids = Set(messages.compactMap { $0.media?.id })
        if media.keys.contains(where: { !ids.contains($0) }) { media = media.filter { ids.contains($0.key) } }
        MediaFiles.keep(ids)
    }

    /// Shows my sticker or GIF at once (from `shown`, say a GIF's preview, until `load` brings the
    /// real one), then seals it with its own key, uploads it and sends the message with that key.
    func sendMedia(kind: String, size: CGSize, shown: Data?, replyTo: String? = nil, load: () async throws -> Data) async {
        let id = UUID().uuidString
        var item = Media(kind: kind, id: id, key: Data(), width: Double(size.width), height: Double(size.height))
        if let shown { media[id] = shown }
        let pending = withAnimation(Self.motion) { post(Media.fallback(kind), replyTo: replyTo, media: item) }
        do {
            let data = try await load()
            let (sealed, key) = try PhotoCrypto.seal(data)
            item.key = key
            MediaFiles.store(data, as: id)
            media[id] = data
            // The message on screen gets its key, so a Send Again or the stored copy carries it.
            guard let i = messages.firstIndex(where: { $0.id == pending.id }) else {
                sendingIDs.remove(pending.id)
                return
            }
            messages[i].media = item
            unsentMedia[pending.id] = sealed
            _ = await deliver(messages[i])
        } catch {
            sendingIDs.remove(pending.id)
            withAnimation(Self.motion) { messages.removeAll { $0.id == pending.id } }
            fail(kind == Media.gif ? "Your GIF wasn't sent" : "Your sticker wasn't sent", error)
        }
    }

    func send(_ sticker: Sticker, replyTo: String? = nil) async {
        guard let data = StickerLibrary.data(sticker) else { return }
        await sendMedia(kind: Media.sticker, size: CGSize(width: sticker.width, height: sticker.height), shown: data, replyTo: replyTo) { data }
    }

    /// A GIF (or GIPHY sticker) from the search: its preview shows at once while the full one downloads.
    func send(_ gif: GIF, sticker: Bool, preview: Data?, replyTo: String? = nil) async {
        await sendMedia(kind: sticker ? Media.sticker : Media.gif, size: CGSize(width: gif.full.width, height: gif.full.height),
                        shown: preview, replyTo: replyTo) { try await API.gifFile(gif.full.url) }
    }

    /// A GIF from the phone's photos. Only an animated one: a still photo goes as a view-once photo.
    func sendGIF(_ data: Data, replyTo: String? = nil) async {
        guard isAnimatedImage(data), let size = imageSize(data) else {
            fail("That wasn't sent", why: "It isn't a GIF. Send photos with Photo Library instead.")
            return
        }
        guard data.count < 8 * 1024 * 1024 else {
            fail("That GIF wasn't sent", why: "It's too large. GIFs must be under 8 MB.")
            return
        }
        await sendMedia(kind: Media.gif, size: size, shown: data, replyTo: replyTo) { data }
    }

    /// Cuts a sticker out of a photo and adds it to my stickers.
    func makeSticker(from data: Data) async {
        withAnimation(Self.motion) { makingSticker = true }
        defer { withAnimation(Self.motion) { makingSticker = false } }
        guard let made = await StickerMaker.make(from: data), let all = try? StickerLibrary.add(made.png, width: made.width, height: made.height) else {
            fail("The sticker wasn't made", why: "Complice couldn't read that photo.")
            return
        }
        withAnimation(Self.motion) { stickers = all }
    }

    /// Keeps a sticker from the conversation among my stickers.
    func saveSticker(_ message: ChatMessage) {
        guard let item = message.media, let data = media[item.id], let size = imageSize(data),
              let all = try? StickerLibrary.add(data, width: size.width, height: size.height) else { return }
        withAnimation(Self.motion) { stickers = all }
        sentCount += 1
    }

    func remove(_ sticker: Sticker) {
        guard let all = try? StickerLibrary.remove(sticker) else { return }
        withAnimation(Self.motion) { stickers = all }
    }

    /// Messages shown on screen since the last tick; they start vanishing from then.
    private var newlySeen: Set<String> = []

    /// Only theirs: mine start vanishing when their phone says they saw it.
    func saw(_ message: ChatMessage) {
        if message.seenAt == nil, message.from != me { newlySeen.insert(message.id) }
    }

    /// Runs every second while the conversation is on screen: stamps what was seen, drops what vanished.
    /// Most seconds there's neither, and it touches nothing.
    func tickMessages() {
        let now = Date.now
        let playOn = self.playOn || serverPlayOn != false
        let due = messages.contains { $0.vanished(playOn: playOn, now: now) }
        guard !newlySeen.isEmpty || due || security?.catchingUp ?? 0 > 0 else { return }
        let seen = newlySeen
        newlySeen = []
        guard let kept = try? SecureChannel.updateMessages(seen: seen, playOn: playOn) else { return }
        show(kept, animation: Self.vanish)
        // A catch-up that stalls stops blocking after a while; re-read so the field comes back.
        if security?.catchingUp ?? 0 > 0, let status = try? SecureChannel.status() { security = status }
        if !seen.isEmpty { Task { try? await SecureChannel.sendReceipts() } }
    }

    /// A "Sending…" tile appears at once, before the photo has even been read (one from iCloud can
    /// take a while to arrive); `load` then reads it. Shrinking it happens off the main thread.
    func sendPhoto(_ load: () async -> Data?) async {
        let upload = Upload()
        withAnimation(Self.motion) { uploads.append(upload) }
        guard let data = await load(),
              let jpeg = await Task.detached(priority: .userInitiated, operation: { uploadJPEG(data) }).value
        else {
            withAnimation(Self.motion) { uploads.removeAll { $0.id == upload.id } }
            fail("The photo wasn't sent", why: "Complice couldn't read it.")
            return
        }
        let thumbnail = await PlatformImage.thumbnail(jpeg, side: 320)
        changeUpload(upload.id) {
            $0.jpeg = jpeg
            $0.thumbnail = thumbnail
        }
        await deliverPhoto(upload.id)
    }

    /// The tile's Retry, after an upload failed.
    func retryUpload(_ upload: Upload) async {
        changeUpload(upload.id) { $0.failed = nil }
        await deliverPhoto(upload.id)
    }

    /// The tile's Delete, after an upload failed: the photo never left this phone.
    func discardUpload(_ upload: Upload) {
        withAnimation(Self.motion) { uploads.removeAll { $0.id == upload.id } }
    }

    private func changeUpload(_ id: UUID, _ change: (inout Upload) -> Void) {
        guard let i = uploads.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Self.motion) { change(&uploads[i]) }
    }

    /// Uploads a prepared photo. As soon as the server has it, it takes the tile's place in the
    /// conversation, without waiting for a refresh. If it fails the tile stays, marked, with Retry.
    private func deliverPhoto(_ id: UUID) async {
        guard let jpeg = uploads.first(where: { $0.id == id })?.jpeg else { return }
        do {
            let playing = playOn
            let sealed = try uploads.first { $0.id == id }?.sealed ?? SecureChannel.SealedPhoto(jpeg)
            changeUpload(id) { $0.sealed = sealed }
            let photoID = try await SecureChannel.sendPhoto(sealed)
            // My own photo can't be fetched back (its key goes), so the backdrop is this copy.
            let image = playing && photoBackdrops ? await decoded(jpeg) : nil
            let sent = PhotoInfo(id: photoID, from: me, at: .now, openedAt: nil, play: playing)
            justSent.append(sent)
            withAnimation(Self.motion) {
                uploads.removeAll { $0.id == id }
                if !thread.contains(where: { $0.id == photoID }) { thread.append(sent) }
                if let image, playOn, photoBackdrops { backdrop = Backdrop(id: photoID, at: sent.at, image: image) }
            }
            sentCount += 1
            await refresh()
        } catch {
            changeUpload(id) { $0.failed = describe(error) }
        }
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
        let image: PlatformImage
        if let cached = previews[newest.id] {
            image = cached
        } else {
            guard let data = try? await openedData(newest), let fetched = await decoded(data) else { return }
            image = fetched
            previews[newest.id] = fetched
        }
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

    /// Tells the server about photos opened from preloaded bytes. Only its yes, or its "already opened"
    /// (404), settles it. Anything else, such as a 502 while it restarts, is tried again: until the
    /// server knows, it would list the photo as unopened.
    private func sendUnsentOpens() async {
        for id in unsentOpens.keys {
            do {
                try await API.markOpened(id)
                unsentOpens[id] = nil
            } catch let error as API.Failure where error.status == 404 {
                unsentOpens[id] = nil
            } catch {}
        }
    }

    /// The photo's JPEG, opening it: decrypted from the preloaded copy when there is one (then the
    /// server is told just after), otherwise fetched, which opens it on the server.
    /// The first open also tells the sender's phone, end to end.
    private func openedData(_ photo: PhotoInfo) async throws -> Data {
        let data: Data
        if let sealed = preloaded.removeValue(forKey: photo.id) {
            data = try await SecureChannel.openPhoto(photo, sealed: sealed)
            unsentOpens[photo.id] = .now
            Task { await sendUnsentOpens() }
        } else {
            data = try await SecureChannel.openPhoto(photo)
        }
        if photo.openedAt == nil { Task { try? await SecureChannel.photoOpened(photo.id) } }
        return data
    }

    /// The server deletes the photo as it hands it over: this works once. The tile and the badge
    /// show it opened from the tap, which never makes it last longer than it would have; if it
    /// didn't reach this phone after all, it's openable again (the refresh after has the last word).
    func open(_ photo: PhotoInfo) async -> PlatformImage? {
        let marked = photo.openedAt == nil
        if marked, let i = thread.firstIndex(where: { $0.id == photo.id }), thread[i].openedAt == nil {
            withAnimation(Self.motion) {
                thread[i] = PhotoInfo(id: photo.id, from: photo.from, at: photo.at, openedAt: .now, play: photo.play, save: photo.save)
            }
        }
        inFlight += 1 // a refresh mid-download mustn't flip the tile back to "Tap to view"
        defer {
            landed()
            Task { await refresh() }
        }
        do {
            guard let image = await decoded(try await openedData(photo)) else {
                alert = "That photo couldn't be shown."
                return nil
            }
            return image
        } catch {
            if marked, unsentOpens[photo.id] == nil, let i = thread.firstIndex(where: { $0.id == photo.id }) {
                withAnimation(Self.motion) { thread[i] = photo }
            }
            alert = describe(error)
            return nil
        }
    }

    /// The photo decoded off the main thread. A plain `PlatformImage(data:)` decodes the JPEG on the
    /// main thread the first time it's drawn, which stalled the viewer as it opened.
    func decoded(_ data: Data) async -> PlatformImage? {
        await PlatformImage.decodedForDisplay(data)
    }

    private static func isOffline(_ error: Error) -> Bool {
        let offline: Set<URLError.Code> = [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost]
        return (error as? URLError).map { offline.contains($0.code) } ?? false
    }

    private func describe(_ error: Error) -> String {
        if Self.isOffline(error) {
            return "Can't reach Complice. Check your internet connection."
        }
        return error.localizedDescription
    }
}
