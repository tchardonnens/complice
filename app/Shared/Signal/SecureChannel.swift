import CryptoKit
import Foundation
import LibSignalClient

/// What travels inside a Signal message. The server only ever sees the ciphertext.
enum Payload: Codable {
    case mood(Mood)
    /// The AES-256-GCM key of a photo the server stores encrypted under `id`.
    case photoKey(id: String, key: Data)
    case message(ChatMessage)
    /// The partner's phone confirming my messages or photos; older builds ignore it.
    case receipt(kind: ReceiptKind, ids: [String])
    /// Sent before messages that waited on my phone: the partner's input waits until they're in.
    case catchUp(ids: [String])
    /// The sender's reaction to a message; nil takes it back. Older builds can't read it and drop it.
    case reaction(id: String, emoji: String?)
}

enum ChannelError: LocalizedError {
    case identityChanged(partner: String)
    case partnerNotReady
    case photoKeyMissing

    var errorDescription: String? {
        switch self {
        case .identityChanged(let partner): "\(partner)'s safety number changed. Review it in Settings before sending."
        case .partnerNotReady: "Your partner hasn't finished setting up Complice yet. Once they've joined with your code, this will go through."
        case .photoKeyMissing: "This photo's key hasn't arrived yet. Pull to refresh, then try again."
        }
    }
}

/// End-to-end encryption with the partner, over libsignal (Signal Protocol: PQXDH + Double Ratchet).
/// The keys and the conversation are two files (`crypto`, `conversation`) the app, the share
/// extension and the widget all use, under file locks since those are separate processes. When a
/// step needs both, it takes `crypto` first, then `conversation`.
enum SecureChannel {
    /// Where this phone's state lives; tests point it elsewhere to play two people.
    nonisolated(unsafe) static var stateURL: URL = {
        let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.tchardonnens.complice")
            ?? URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "signal-state.json")
    }()

    private static let context = NullContext()

    /// Sends an envelope straight to the partner's phone instead of the server (the app's nearby
    /// link); answers false when it can't, and the server takes it.
    nonisolated(unsafe) static var direct: ((_ kind: UInt8, _ body: String) async -> Bool)?
    private static let refillBelow = 20

    // MARK: State, under the lock

    static let crypto = StateFile<CryptoState>(url: { stateURL }, initial: CryptoState.generate)

    /// Starts from the conversation an older build kept inside the encryption state file, if any.
    static let conversation = StateFile<Conversation>(url: { conversationURL }) {
        (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(Conversation.self, from: $0) } ?? Conversation()
    }

    static var conversationURL: URL {
        stateURL.deletingLastPathComponent().appending(path: stateURL.deletingPathExtension().lastPathComponent + "-conversation.json")
    }

    /// Changes the encryption state through libsignal's store protocols; saved only if it changed.
    @discardableResult
    static func withState<T>(_ body: (StateStore) throws -> T) throws -> T {
        // The conversation first: until it has its own file, it's read from the state file this rewrites.
        try conversation.read { _ in }
        return try crypto.change { state in
            let store = StateStore(state)
            let result = try body(store)
            state = store.state
            return result
        }
    }

    // MARK: This phone with the server

    nonisolated(unsafe) private static var cachedDeviceKey: (URL, Curve25519.Signing.PrivateKey)?

    /// The Ed25519 key that signs every request, made on first use. It never leaves the phone; the
    /// server knows the phone (and so who is asking) by its public half.
    static func deviceKey() throws -> Curve25519.Signing.PrivateKey {
        if let (url, key) = cachedDeviceKey, url == stateURL { return key }
        let key = try withState { store in
            if let raw = store.state.device?.key { return try Curve25519.Signing.PrivateKey(rawRepresentation: raw) }
            let key = Curve25519.Signing.PrivateKey()
            store.state.device = DeviceKey(key: key.rawRepresentation)
            return key
        }
        cachedDeviceKey = (stateURL, key)
        return key
    }

    /// Joins the couple with the code from setup (or a partner's invite), once per device key.
    /// Asks the server nothing once paired.
    static func pairIfNeeded(join: Bool = false) async throws {
        let key = try deviceKey()
        guard !isPaired else { return }
        try await API.pair(publicKey: key.publicKey.rawRepresentation, join: join)
        try withState { $0.state.device?.paired = true }
    }

    static var isPaired: Bool { (try? crypto.read { $0.device?.paired == true }) == true }

    /// Forgets this phone's keys and conversation, as a reinstall would.
    static func reset() throws {
        cachedDeviceKey = nil
        try? FileManager.default.removeItem(at: conversationURL)
        try? FileManager.default.removeItem(at: stateURL)
        crypto.forget()
        conversation.forget()
    }

    // MARK: Keys

    /// Pairs if needed, publishes this phone's public keys once, and tops up one-time prekeys
    /// when they run low: `prekeysLeft` from /sync, or asked for when not given.
    static func publishKeys(prekeysLeft: Int? = nil) async throws {
        try await pairIfNeeded()
        let bundle: KeyBundle? = try withState { store in
            guard !store.state.published else { return nil }
            let identity = try IdentityKeyPair(bytes: store.state.identity)
            let signed = try SignedPreKeyRecord(bytes: store.state.signedPreKey)
            let kyber = try KyberPreKeyRecord(bytes: store.state.kyberPreKey)
            return KeyBundle(
                registrationId: store.state.registrationId,
                identityKey: identity.identityKey.serialize().base64EncodedString(),
                signedPrekey: SignedKey(id: signed.id, key: try signed.publicKey().serialize().base64EncodedString(), signature: signed.signature.base64EncodedString()),
                kyberPrekey: SignedKey(id: kyber.id, key: try kyber.publicKey().serialize().base64EncodedString(), signature: kyber.signature.base64EncodedString()),
                prekeys: try store.state.makePreKeys(50)
            )
        }
        if let bundle {
            try await API.publishKeys(bundle)
            try withState { $0.state.published = true }
            return
        }
        let left: Int
        if let prekeysLeft { left = prekeysLeft } else { left = try await API.keyCount() }
        if left < refillBelow {
            let more = try withState { try $0.state.makePreKeys(50) }
            try await API.addPreKeys(more)
        }
    }

    // MARK: Sending

    static func send(_ payload: Payload) async throws {
        let plaintext = try JSONEncoder().encode(payload)
        if try crypto.read({ $0.session == nil }) {
            try await startSession()
        }
        let (kind, body): (UInt8, Data) = try withState { store in
            if store.state.pendingIdentity != nil { throw ChannelError.identityChanged(partner: store.state.partnerName ?? "Your partner") }
            let (me, partner) = try addresses(store)
            let message = try signalEncrypt(message: plaintext, for: partner, localAddress: me, sessionStore: store, identityStore: store, context: context)
            return (message.messageType.rawValue, message.serialize())
        }
        if let direct, await direct(kind, body.base64EncodedString()) { return }
        var messageID: String?
        if case .message(let message) = payload { messageID = message.id }
        try await API.sendEnvelope(kind: kind, body: body.base64EncodedString(), message: messageID != nil, id: messageID)
    }

    /// Fetches the partner's bundle (using up one of their one-time prekeys) and runs PQXDH.
    private static func startSession() async throws {
        let partner: PartnerKeys
        do {
            partner = try await API.partnerKeys()
        } catch let error as API.Failure where error.status == 404 {
            throw ChannelError.partnerNotReady
        }
        let b = partner.bundle
        try withState { store in
            store.state.partnerName = partner.name
            guard store.state.session == nil else { return } // another process got there first
            let identity = try IdentityKey(bytes: Data(base64Encoded: b.identityKey) ?? Data())
            let oneTime = b.prekeys.first
            let decode = { (s: String) in Data(base64Encoded: s) ?? Data() }
            let bundle = if let oneTime {
                try PreKeyBundle(
                    registrationId: b.registrationId, deviceId: 1,
                    prekeyId: oneTime.id, prekey: try PublicKey(decode(oneTime.key)),
                    signedPrekeyId: b.signedPrekey.id, signedPrekey: try PublicKey(decode(b.signedPrekey.key)), signedPrekeySignature: decode(b.signedPrekey.signature),
                    identity: identity,
                    kyberPrekeyId: b.kyberPrekey.id, kyberPrekey: try KEMPublicKey(decode(b.kyberPrekey.key)), kyberPrekeySignature: decode(b.kyberPrekey.signature))
            } else {
                try PreKeyBundle(
                    registrationId: b.registrationId, deviceId: 1,
                    signedPrekeyId: b.signedPrekey.id, signedPrekey: try PublicKey(decode(b.signedPrekey.key)), signedPrekeySignature: decode(b.signedPrekey.signature),
                    identity: identity,
                    kyberPrekeyId: b.kyberPrekey.id, kyberPrekey: try KEMPublicKey(decode(b.kyberPrekey.key)), kyberPrekeySignature: decode(b.kyberPrekey.signature))
            }
            let (me, partnerAddress) = try addresses(store)
            do {
                try processPreKeyBundle(bundle, for: partnerAddress, ourAddress: me, sessionStore: store, identityStore: store, context: context)
            } catch SignalError.untrustedIdentity {
                store.state.pendingIdentity = identity.serialize()
                throw ChannelError.identityChanged(partner: partner.name)
            }
        }
    }

    // MARK: Receiving

    /// Decrypts everything waiting in the inbox, applies it, and acknowledges it. Returns whether
    /// anything new arrived. Messages from a changed identity stay queued until it's accepted.
    @discardableResult
    /// `sendingReceipts: false` leaves the receipts queued for the caller to send a moment later,
    /// once the app has had a chance to show the messages (see `sendReceipts`).
    static func receive(_ fetched: [Envelope]? = nil, sendingReceipts: Bool = true, arriving: (@MainActor (Bool) -> Void)? = nil) async throws -> Bool {
        let envelopes: [Envelope]
        if let fetched { envelopes = fetched } else { envelopes = try await API.inbox() }
        guard !envelopes.isEmpty else { return false }
        await arriving?(true)
        defer { Task { await arriving?(false) } }
        let (done, changed) = try process(envelopes)
        if !done.isEmpty { try await API.ackInbox(done) }
        if sendingReceipts { try? await sendReceipts() } // left queued on failure, so the next receive retries
        return changed
    }

    /// An envelope that came straight from the partner's phone; it's from whoever this phone knows
    /// as the partner. Returns whether anything new arrived.
    static func receiveDirect(_ envelope: Envelope, sendingReceipts: Bool = true) async throws -> Bool {
        guard let partner = try crypto.read({ $0.partnerName }) else { return false }
        let (_, changed) = try process([Envelope(id: envelope.id, from: partner, at: envelope.at, kind: envelope.kind, body: envelope.body)])
        if sendingReceipts { try? await sendReceipts() }
        return changed
    }

    private static func process(_ envelopes: [Envelope]) throws -> (done: [String], changed: Bool) {
        try withState { store in
            var done: [String] = [], changed = false, forConversation: [Payload] = []
            for envelope in envelopes {
                if store.state.processed.contains(envelope.id) { done.append(envelope.id); continue }
                if store.state.partnerName == nil { store.state.partnerName = envelope.from }
                do {
                    let plaintext = try decrypt(envelope, store)
                    if let payload = try? JSONDecoder().decode(Payload.self, from: plaintext) {
                        if !apply(payload, to: &store.state) { forConversation.append(payload) }
                        changed = true
                    }
                } catch SignalError.untrustedIdentity {
                    break // keep this and later messages until the user accepts the new key
                } catch {
                    print("dropping undecryptable message \(envelope.id): \(error)")
                }
                store.state.markProcessed(envelope.id)
                done.append(envelope.id)
            }
            // Saved before the ratchet step is (this runs inside it): if the app stops in between, the
            // message decrypts again and `received` keeps it from showing twice.
            if !forConversation.isEmpty {
                try conversation.change { c in forConversation.forEach { apply($0, to: &c) } }
            }
            return (done, changed || store.state.pendingIdentity != nil)
        }
    }

    private static func decrypt(_ envelope: Envelope, _ store: StateStore) throws -> Data {
        let body = Data(base64Encoded: envelope.body) ?? Data()
        let (me, partner) = try addresses(store, partnerName: envelope.from)
        if envelope.kind == CiphertextMessage.MessageType.preKey.rawValue {
            let message = try PreKeySignalMessage(bytes: body)
            do {
                return try signalDecryptPreKey(message: message, from: partner, localAddress: me,
                    sessionStore: store, identityStore: store, preKeyStore: store, signedPreKeyStore: store, kyberPreKeyStore: store, context: context)
            } catch SignalError.untrustedIdentity(let reason) {
                store.state.pendingIdentity = IdentityKey(publicKey: message.identityKey).serialize()
                throw SignalError.untrustedIdentity(reason)
            }
        }
        return try signalDecrypt(message: SignalMessage(bytes: body), from: partner, to: me, sessionStore: store, identityStore: store, context: context)
    }

    /// Applies what belongs to the encryption state; false for what belongs to the conversation.
    private static func apply(_ payload: Payload, to state: inout CryptoState) -> Bool {
        switch payload {
        case .mood(let mood): state.partnerMood = mood
        case .photoKey(let id, let key): state.photoKeys[id] = key
        case .message, .receipt, .catchUp, .reaction: return false
        }
        return true
    }

    private static func apply(_ payload: Payload, to conversation: inout Conversation) {
        switch payload {
        case .message(let message): conversation.receive(message)
        case .receipt(let kind, let ids): conversation.apply(kind, ids, now: .now)
        case .catchUp(let ids): conversation.expect(ids, now: .now)
        case .reaction(let id, let emoji): conversation.react(id, mine: false, emoji)
        case .mood, .photoKey: break
        }
    }

    /// Sends the queued receipts, delivered before seen; they leave the queue once the server has them.
    /// A message already seen needs no "delivered" too: seen says both.
    static func sendReceipts() async throws {
        let pending = try conversation.read { $0.unsentReceipts ?? [] }
        let seen = Set(pending.filter { $0.kind == .seen }.map(\.id))
        for kind in ReceiptKind.allCases {
            let ids = pending.filter { $0.kind == kind && !(kind == .delivered && seen.contains($0.id)) }.map(\.id)
            if !ids.isEmpty { try await send(.receipt(kind: kind, ids: ids)) }
        }
        try conversation.change { $0.unsentReceipts?.removeAll { pending.contains($0) } }
    }

    /// Tells the partner's phone I opened their photo.
    static func photoOpened(_ id: String) async throws {
        try conversation.change { $0.queue(.opened, [id]) }
        try await sendReceipts()
    }

    // MARK: Trust

    struct Status {
        var partner: String?
        var verified: Bool
        var identityChanged: Bool
        var partnerMood: Mood?
        var messages: [ChatMessage]
        /// My photos the partner's phone confirmed opening.
        var photosOpened: [String: Date]
        var partnerSendsReceipts: Bool
        /// My messages waiting for a connection.
        var queued: Set<String>
        /// The partner's announced messages not arrived yet.
        var catchingUp: Int
    }

    static func status() throws -> Status {
        let c = try conversation.read { $0 }
        return try crypto.read {
            Status(partner: $0.partnerName, verified: $0.verified, identityChanged: $0.pendingIdentity != nil,
                   partnerMood: $0.partnerMood, messages: c.shown,
                   photosOpened: c.openedByPartner ?? [:], partnerSendsReceipts: c.partnerSendsReceipts == true,
                   queued: Set((c.outbox ?? []).map(\.id)), catchingUp: c.catchingUp(now: .now))
        }
    }

    /// The 60-digit safety number both phones show; equal digits mean no one is in the middle.
    /// Shows the pending identity's number while a change awaits review.
    static func safetyNumber() throws -> String? {
        try crypto.read { state in
            guard let name = state.partnerName, let theirs = state.pendingIdentity ?? state.partnerIdentity else { return nil }
            let mine = try IdentityKeyPair(bytes: state.identity).identityKey.publicKey
            let fingerprint = try NumericFingerprintGenerator(iterations: 5200).create(
                version: 2, localIdentifier: Data(myName.utf8), localKey: mine,
                remoteIdentifier: Data(name.utf8), remoteKey: try IdentityKey(bytes: theirs).publicKey)
            return fingerprint.displayable.formatted
        }
    }

    /// What the couple's two phones advertise to find each other nearby: from both identity keys,
    /// which only they hold together with the server, and the day, so a passer-by can't follow it
    /// from one day to the next. Nil before the partner's keys are known.
    static func nearbyToken(now: Date = .now) throws -> String? {
        try crypto.read { state in
            guard let partner = state.partnerIdentity else { return nil }
            let mine = try IdentityKeyPair(bytes: state.identity).identityKey.serialize()
            let keys = [mine, partner].sorted { $0.lexicographicallyPrecedes($1) }
            let day = Int(now.timeIntervalSince1970 / 86400)
            let digest = SHA256.hash(data: keys[0] + keys[1] + Data("complice-nearby-\(day)".utf8))
            return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    static func setVerified(_ verified: Bool) throws { try withState { $0.state.verified = verified } }

    /// Trusts the partner's new identity: a fresh session starts and it's unverified again.
    static func acceptNewIdentity() throws {
        try withState { store in
            guard let pending = store.state.pendingIdentity else { return }
            store.state.partnerIdentity = pending
            store.state.pendingIdentity = nil
            store.state.session = nil
            store.state.verified = false
        }
    }

    // MARK: Messages

    /// Sends through the ratchet, then keeps my copy: the server never stores the conversation.
    /// My copy starts vanishing when the partner's receipt says they saw it.
    static func sendMessage(_ message: ChatMessage) async throws {
        try await send(.message(message))
        try conversation.change { c in
            var mine = message
            // shortcut: a partner on a build without receipts never confirms, so my copy vanishes from sending,
            // as before. Remove once both phones send receipts.
            if c.partnerSendsReceipts != true { mine.seenAt = .now }
            c.outbox?.removeAll { $0.id == message.id } // one write, so it's never shown twice
            c.addMessage(mine)
        }
    }

    /// Keeps a message that can't go now; `flushOutbox` sends it when there's a way.
    static func enqueue(_ message: ChatMessage) throws {
        try conversation.change { $0.outbox = ($0.outbox ?? []) + [message] }
    }

    nonisolated(unsafe) private static var flushing = false

    /// Sends what waited, oldest first, nearby or through the server: first the list of what's
    /// coming (so the partner's phone can say it's catching up), then each message. Stops at the
    /// first that can't go; the rest wait for the next try.
    static func flushOutbox() async throws {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        let waiting = try conversation.read { $0.outbox ?? [] }
        guard !waiting.isEmpty else { return }
        try await send(.catchUp(ids: waiting.map(\.id)))
        for message in waiting {
            try await sendMessage(message)
        }
    }

    /// Takes back my message before it reaches the partner's phone: from the outbox if it's still
    /// here, else from the server's inbox. Throws `API.Failure` 404 once their phone has it.
    static func unsend(_ message: ChatMessage) async throws {
        let waiting = try conversation.change { c in
            guard c.outbox?.contains(where: { $0.id == message.id }) == true else { return false }
            c.outbox?.removeAll { $0.id == message.id }
            return true
        }
        if !waiting { try await API.unsendEnvelope(message.id) }
        try conversation.change { $0.messages?.removeAll { $0.id == message.id } }
    }

    /// Keeps my reaction here at once, then sends it through the ratchet; if it can't go, the
    /// reaction it replaced comes back.
    static func react(to id: String, with emoji: String?, replacing previous: String?) async throws {
        try conversation.change { $0.react(id, mine: true, emoji) }
        do {
            try await send(.reaction(id: id, emoji: emoji))
        } catch {
            try? conversation.change { $0.react(id, mine: true, previous) }
            throw error
        }
    }

    /// Sends my unconfirmed message again, through the current ratchet. Their phone shows it once.
    static func resend(_ message: ChatMessage) async throws {
        try await send(.message(ChatMessage(id: message.id, from: message.from, text: message.text, at: message.at, play: message.play, replyTo: message.replyTo, media: message.media)))
    }

    /// Marks `seen` as shown on screen and deletes vanished messages; returns what's left.
    static func updateMessages(seen: Set<String>, playOn: Bool) throws -> [ChatMessage] {
        try conversation.change { c in
            c.updateMessages(seen: seen, playOn: playOn, now: .now)
            return c.shown
        }
    }

    // MARK: Photos

    static func photoKey(_ id: String) throws -> Data? { try crypto.read { $0.photoKeys[id] } }

    /// Encrypts the photo with its own key, sends the key through Signal, then uploads the sealed
    /// bytes under the same id, so the photo never reaches the partner without its key.
    /// Returns the id the photo has in the conversation.
    @discardableResult static func sendPhoto(_ jpeg: Data) async throws -> String {
        let (sealed, key) = try PhotoCrypto.seal(jpeg)
        let id = UUID().uuidString
        try await send(.photoKey(id: id, key: key))
        try await API.sendPhoto(sealed: sealed, id: id)
        return id
    }

    /// The photo's JPEG. The key is checked before downloading: the server deletes a view-once
    /// photo as it hands it over, so a missing key found afterwards would lose the photo.
    static func openPhoto(_ photo: PhotoInfo) async throws -> Data {
        guard let key = try photoKey(photo.id) else { throw ChannelError.photoKeyMissing }
        return try PhotoCrypto.open(try await API.openPhoto(photo.id), key: key)
    }

    /// A photo downloaded ahead of the tap (still sealed), decrypted now that it's being opened.
    static func openPhoto(_ photo: PhotoInfo, sealed: Data) async throws -> Data {
        guard let key = try photoKey(photo.id) else { throw ChannelError.photoKeyMissing }
        return try PhotoCrypto.open(sealed, key: key)
    }

    /// Forgets keys of photos that can't be opened any more, so even this phone can't decrypt them.
    static func forgetPhotoKeys(_ ids: Set<String>) throws {
        guard !ids.isEmpty else { return }
        try withState { store in ids.forEach { store.state.photoKeys[$0] = nil } }
    }

    private static var myName: String { sharedDefaults.string(forKey: "name") ?? "" }

    private static func addresses(_ store: StateStore, partnerName: String? = nil) throws -> (me: ProtocolAddress, partner: ProtocolAddress) {
        guard let partner = partnerName ?? store.state.partnerName else { throw ChannelError.partnerNotReady }
        return (try ProtocolAddress(name: myName, deviceId: 1), try ProtocolAddress(name: partner, deviceId: 1))
    }
}

/// A photo's own AES-256-GCM key; the server stores only `sealed`, the key goes through Signal.
enum PhotoCrypto {
    static func seal(_ jpeg: Data) throws -> (sealed: Data, key: Data) {
        let key = SymmetricKey(size: .bits256)
        guard let sealed = try AES.GCM.seal(jpeg, using: key).combined else { throw CocoaError(.coderInvalidValue) }
        return (sealed, key.withUnsafeBytes { Data($0) })
    }

    static func open(_ sealed: Data, key: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key))
    }
}
