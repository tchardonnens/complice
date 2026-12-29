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
    /// A live location moved, or stopped (`stoppedAt`): the newest word about the message `id`.
    /// Older builds can't read it and drop it: they keep showing the message's text and link.
    case location(id: String, location: Location)

    // Only between my own devices (my phone and a linked Mac), to stay in step. A device on an
    // older build drops them: it just doesn't mirror that change.

    /// A message I sent from my other device.
    case sent(ChatMessage)
    /// The partner's messages I saw on my other device: they start vanishing here too.
    case seenElsewhere(ids: [String])
    /// My reaction on my other device; nil took it back.
    case reactedElsewhere(id: String, emoji: String?)
    /// A message I took back from my other device.
    case unsentElsewhere(id: String)
    /// The partner's receipt as my other device got it, in case the partner's build sent it only there.
    case receiptElsewhere(kind: ReceiptKind, ids: [String])
    /// My live location as my phone sent it to the partner.
    case locatedElsewhere(id: String, location: Location)

    /// What my other devices get when I send this to the partner; nil when they need nothing.
    var forMyOtherDevices: Payload? {
        switch self {
        case .message(let message): .sent(message)
        case .reaction(let id, let emoji): .reactedElsewhere(id: id, emoji: emoji)
        case .receipt(kind: .seen, ids: let ids): .seenElsewhere(ids: ids)
        case .location(let id, let location): .locatedElsewhere(id: id, location: location)
        default: nil
        }
    }

    /// Payloads only my own devices send; one from the partner is ignored.
    var isBetweenMyDevices: Bool {
        switch self {
        case .sent, .seenElsewhere, .reactedElsewhere, .unsentElsewhere, .receiptElsewhere, .locatedElsewhere: true
        default: false
        }
    }

    /// Only the newest of these matters while they wait on the server: a live location's position.
    /// Not its stop: a position that was still on its way would take the stop's place.
    var replaces: String? {
        switch self {
        case .location(let id, let location), .locatedElsewhere(let id, let location): location.stoppedAt == nil ? "location-" + id : nil
        default: nil
        }
    }

    /// May go straight to the partner's phone nearby. Not a photo's key: the link can drop before the
    /// key lands, and the photo, which goes through the server, could then never be opened.
    var mayGoNearby: Bool {
        if case .photoKey = self { false } else { true }
    }
}

enum ChannelError: LocalizedError {
    case identityChanged(partner: String)
    case partnerNotReady
    case photoKeyMissing
    /// Deleted here, but an earlier copy may have reached the partner's phone.
    case mayHaveArrived

    var errorDescription: String? {
        switch self {
        case .identityChanged(let partner): "\(partner)'s safety number changed. Review it in Settings before sending."
        case .partnerNotReady: "Your partner hasn't finished setting up Complice yet. Once they've joined with your code, this will go through."
        case .photoKeyMissing: "This photo's key hasn't arrived yet. Pull to refresh, then try again."
        case .mayHaveArrived: "It's deleted here, but a copy may already have reached your partner's phone."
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

    /// The Ed25519 key that signs every request, made on first use. It never leaves the phone; the
    /// server knows the phone (and so who is asking) by its public half.
    static func deviceKey() throws -> Curve25519.Signing.PrivateKey {
        // Read each time (the state file keeps it in memory): a widget or extension that outlives Leave
        // Couple must sign with the keys the phone has now.
        if let raw = try crypto.read({ $0.device?.key }) { return try Curve25519.Signing.PrivateKey(rawRepresentation: raw) }
        return try withState { store in
            if let raw = store.state.device?.key { return try Curve25519.Signing.PrivateKey(rawRepresentation: raw) }
            let key = Curve25519.Signing.PrivateKey()
            store.state.device = DeviceKey(key: key.rawRepresentation)
            return key
        }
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
        try crypto.delete { try conversation.delete() }
    }

    // MARK: Linking a device

    /// What this phone hands a device it links: who I am, my identity key pair, and the partner as
    /// this phone trusts them. It travels sealed to the new device's key (see `Linking`).
    static func provision(code: String) throws -> Linking.Provision {
        try crypto.read { state in
            Linking.Provision(name: myName, server: sharedDefaults.string(forKey: "server") ?? defaultServer,
                              identity: state.identity, partnerName: state.partnerName,
                              partnerIdentity: state.partnerIdentity, verified: state.verified, code: code)
        }
    }

    /// On the new device: starts its encryption state from the phone's identity (so the safety
    /// number stays the same), joins as a linked device, and publishes its own keys.
    static func adopt(_ provision: Linking.Provision, label: String) async throws {
        try reset()
        sharedDefaults.set(provision.name, forKey: "name")
        sharedDefaults.set(provision.server, forKey: "server")
        var fresh = try CryptoState.generate(identity: try IdentityKeyPair(bytes: provision.identity))
        fresh.partnerName = provision.partnerName
        fresh.partnerIdentity = provision.partnerIdentity
        fresh.verified = provision.verified
        try crypto.change { $0 = fresh }
        let key = try deviceKey()
        let joined = try await API.linkJoin(code: provision.code, publicKey: key.publicKey.rawRepresentation, label: label)
        try withState { store in
            store.state.deviceId = joined.device
            store.state.device?.paired = true
        }
        try await publishKeys()
    }

    /// My own other devices that are linked (on the phone: the Mac), from the last /sync.
    static func myLinkedDevices() -> [DeviceRef] {
        guard let known = try? crypto.read({ ($0.devices, $0.deviceId ?? 1) }), let devices = known.0 else { return [] }
        return devices.filter { $0.name == myName && $0.device != known.1 }
    }

    /// This device's number: 1 for a phone, 2 and up for a linked device.
    static var deviceNumber: UInt32 { ((try? crypto.read { $0.deviceId }) ?? nil) ?? 1 }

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

    /// Sends to the partner, and mirrors what my other devices need to them. With a device list
    /// from the server, each device gets its own copy; without one (an older server, or nobody has
    /// linked a device), only the partner's phone, as before.
    /// One at a time, in the order asked: two at once could reach the server the other way round, and
    /// the partner would keep the older mood or reaction. `check` runs when its turn comes.
    /// `envelope`: the id on the server for a message, when it isn't the message's own.
    static func send(_ payload: Payload, envelope: String? = nil, check: () throws -> Void = {}) async throws {
        try await inTurn {
            try check()
            try await sendNow(payload, envelope: envelope)
        }
    }

    private static let turn = Turn()

    private static func inTurn(_ body: () async throws -> Void) async throws {
        await turn.take()
        do { try await body() } catch {
            await turn.pass()
            throw error
        }
        await turn.pass()
    }

    /// Lets one send through at a time, first come first served.
    private actor Turn {
        private var taken = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func take() async {
            guard taken else { taken = true; return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func pass() {
            if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
        }
    }

    private static func sendNow(_ payload: Payload, envelope: String?) async throws {
        let (devices, me) = try crypto.read { ($0.devices, $0.deviceId ?? 1) }
        guard let devices, me != 1 || devices.contains(where: { $0.device != 1 }) else {
            return try await sendToPartnerPhone(payload, envelope: envelope)
        }
        let plaintext = try JSONEncoder().encode(payload)
        var messageID: String?
        if case .message(let message) = payload { messageID = envelope ?? message.id }
        let theirs = devices.filter { $0.name != myName && $0.ready != false }.sorted { $0.device < $1.device }
        guard let phone = theirs.first, phone.device == 1 else { throw ChannelError.partnerNotReady }
        // Their phone must have it, as always; their other devices get it if they can.
        try await deliver(plaintext, to: phone, id: messageID, message: messageID != nil, replaces: payload.replaces, nearby: payload.mayGoNearby)
        for device in theirs.dropFirst() {
            do { try await deliver(plaintext, to: device, id: messageID, message: messageID != nil, replaces: payload.replaces) } catch { print("not delivered to \(device): \(error)") }
        }
        if let mirror = payload.forMyOtherDevices { await mirrorNow(mirror, id: messageID) }
    }

    /// Sends to my own other devices only, as far as each can be reached.
    static func sendToMyOtherDevices(_ payload: Payload) async {
        try? await inTurn { await mirrorNow(payload, id: nil) }
    }

    private static func mirrorNow(_ payload: Payload, id: String?) async {
        guard let known = try? crypto.read({ ($0.devices, $0.deviceId ?? 1) }), let devices = known.0,
              let plaintext = try? JSONEncoder().encode(payload) else { return }
        let me = known.1
        for device in devices where device.name == myName && device.device != me && device.ready != false {
            do { try await deliver(plaintext, to: device, id: id, message: false, replaces: payload.replaces) } catch { print("not mirrored to \(device): \(error)") }
        }
    }

    /// Encrypts for one device (starting a session with it first if there's none) and sends it:
    /// straight to the partner's phone when it's nearby, else through the server.
    private static func deliver(_ plaintext: Data, to device: DeviceRef, id: String?, message: Bool, replaces: String? = nil, nearby: Bool = true) async throws {
        let address = try ProtocolAddress(name: device.name, deviceId: device.device)
        if try withState({ try $0.loadSession(for: address, context: context) == nil }) {
            try await startSession(with: device)
        }
        let (kind, body): (UInt8, Data) = try withState { store in
            if device.name != myName, store.state.pendingIdentity != nil { throw ChannelError.identityChanged(partner: store.state.partnerName ?? "Your partner") }
            let message = try signalEncrypt(message: plaintext, for: address, localAddress: try localAddress(store), sessionStore: store, identityStore: store, context: context)
            return (message.messageType.rawValue, message.serialize())
        }
        if nearby, device.name != myName, device.device == 1, let direct, await direct(kind, body.base64EncodedString()) { return }
        try await API.sendEnvelope(kind: kind, body: body.base64EncodedString(), message: message, id: id, to: device, replaces: replaces)
    }

    /// Fetches one device's bundle (using up one of its one-time prekeys) and runs PQXDH with it.
    private static func startSession(with device: DeviceRef) async throws {
        let keys: PartnerKeys
        do {
            keys = try await API.deviceKeys(device)
        } catch let error as API.Failure where error.status == 404 {
            throw ChannelError.partnerNotReady
        }
        try withState { store in
            let address = try ProtocolAddress(name: device.name, deviceId: device.device)
            guard try store.loadSession(for: address, context: context) == nil else { return } // another process got there first
            if device.name != myName { store.state.partnerName = keys.name }
            let identity = try IdentityKey(bytes: Data(base64Encoded: keys.bundle.identityKey) ?? Data())
            do {
                try processPreKeyBundle(try preKeyBundle(keys.bundle, identity: identity, deviceId: device.device), for: address, ourAddress: try localAddress(store), sessionStore: store, identityStore: store, context: context)
            } catch SignalError.untrustedIdentity where device.name != myName {
                store.state.pendingIdentity = identity.serialize()
                throw ChannelError.identityChanged(partner: keys.name)
            }
        }
    }

    private static func preKeyBundle(_ b: KeyBundle, identity: IdentityKey, deviceId: UInt32) throws -> PreKeyBundle {
        let decode = { (s: String) in Data(base64Encoded: s) ?? Data() }
        if let oneTime = b.prekeys.first {
            return try PreKeyBundle(
                registrationId: b.registrationId, deviceId: deviceId,
                prekeyId: oneTime.id, prekey: try PublicKey(decode(oneTime.key)),
                signedPrekeyId: b.signedPrekey.id, signedPrekey: try PublicKey(decode(b.signedPrekey.key)), signedPrekeySignature: decode(b.signedPrekey.signature),
                identity: identity,
                kyberPrekeyId: b.kyberPrekey.id, kyberPrekey: try KEMPublicKey(decode(b.kyberPrekey.key)), kyberPrekeySignature: decode(b.kyberPrekey.signature))
        }
        return try PreKeyBundle(
            registrationId: b.registrationId, deviceId: deviceId,
            signedPrekeyId: b.signedPrekey.id, signedPrekey: try PublicKey(decode(b.signedPrekey.key)), signedPrekeySignature: decode(b.signedPrekey.signature),
            identity: identity,
            kyberPrekeyId: b.kyberPrekey.id, kyberPrekey: try KEMPublicKey(decode(b.kyberPrekey.key)), kyberPrekeySignature: decode(b.kyberPrekey.signature))
    }

    /// Keeps the server's list of devices (from /sync) and this device's number. nil (an older
    /// server) keeps sending to the partner's phone only.
    static func updateDevices(_ devices: [DeviceRef]?, you: UInt32?) throws {
        try withState { store in
            store.state.devices = devices
            if let you { store.state.deviceId = you }
        }
    }

    /// How many of the partner's devices a message goes to, for taking it back.
    static func partnerDeviceCount() -> Int? {
        guard let devices = try? crypto.read({ $0.devices }) else { return nil }
        return devices.filter { $0.name != myName && $0.ready != false }.count
    }

    /// The partner's phone only: how every message went before devices.
    private static func sendToPartnerPhone(_ payload: Payload, envelope: String?) async throws {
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
        if payload.mayGoNearby, let direct, await direct(kind, body.base64EncodedString()) { return }
        var messageID: String?
        if case .message(let message) = payload { messageID = envelope ?? message.id }
        try await API.sendEnvelope(kind: kind, body: body.base64EncodedString(), message: messageID != nil, id: messageID, replaces: payload.replaces)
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
        let (done, changed, mirrored) = try process(envelopes)
        // Even when the acknowledgement fails: what's processed isn't looked at again.
        await mirror(mirrored)
        if !done.isEmpty { try await API.ackInbox(done) }
        if sendingReceipts { try? await sendReceipts() } // left queued on failure, so the next receive retries
        return changed
    }

    /// An envelope that came straight from the partner's phone; it's from whoever this phone knows
    /// as the partner. Returns whether anything new arrived.
    static func receiveDirect(_ envelope: Envelope, sendingReceipts: Bool = true) async throws -> Bool {
        guard let partner = try crypto.read({ $0.partnerName }) else { return false }
        let (_, changed, mirrored) = try process([Envelope(id: envelope.id, from: partner, at: envelope.at, kind: envelope.kind, body: envelope.body)])
        await mirror(mirrored)
        if sendingReceipts { try? await sendReceipts() }
        return changed
    }

    private static func process(_ envelopes: [Envelope]) throws -> (done: [String], changed: Bool, mirror: [Payload]) {
        try withState { store in
            var done: [String] = [], changed = false, forConversation: [Payload] = [], mirror: [Payload] = []
            for envelope in envelopes {
                if store.state.processed.contains(envelope.id) { done.append(envelope.id); continue }
                let fromMe = envelope.from == myName && !myName.isEmpty
                if store.state.partnerName == nil, !fromMe { store.state.partnerName = envelope.from }
                do {
                    let plaintext = try decrypt(envelope, store)
                    // Between my devices only what keeps them in step; from the partner never that.
                    if let payload = try? JSONDecoder().decode(Payload.self, from: plaintext), payload.isBetweenMyDevices == fromMe {
                        if !apply(payload, to: &store.state) { forConversation.append(payload) }
                        // A partner on an older build confirms only to my phone: my other devices hear it from here.
                        if case .receipt(let kind, let ids) = payload { mirror.append(.receiptElsewhere(kind: kind, ids: ids)) }
                        changed = true
                    }
                } catch SignalError.untrustedIdentity where !fromMe {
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
            return (done, changed || store.state.pendingIdentity != nil, mirror)
        }
    }

    /// Passes the partner's receipts on to my other devices.
    private static func mirror(_ payloads: [Payload]) async {
        for payload in payloads { await sendToMyOtherDevices(payload) }
    }

    private static func decrypt(_ envelope: Envelope, _ store: StateStore) throws -> Data {
        let body = Data(base64Encoded: envelope.body) ?? Data()
        let me = try localAddress(store)
        let partner = try ProtocolAddress(name: envelope.from, deviceId: envelope.device ?? 1)
        if envelope.kind == CiphertextMessage.MessageType.preKey.rawValue {
            let message = try PreKeySignalMessage(bytes: body)
            do {
                return try signalDecryptPreKey(message: message, from: partner, localAddress: me,
                    sessionStore: store, identityStore: store, preKeyStore: store, signedPreKeyStore: store, kyberPreKeyStore: store, context: context)
            } catch SignalError.untrustedIdentity(let reason) where envelope.from != myName {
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
        case .message, .receipt, .catchUp, .reaction, .sent, .seenElsewhere, .reactedElsewhere, .unsentElsewhere, .receiptElsewhere,
             .location, .locatedElsewhere: return false
        }
        return true
    }

    private static func apply(_ payload: Payload, to conversation: inout Conversation) {
        switch payload {
        case .message(let message): conversation.receive(message)
        case .receipt(let kind, let ids): conversation.apply(kind, ids, now: .now)
        case .catchUp(let ids): conversation.expect(ids, now: .now)
        case .reaction(let id, let emoji): conversation.react(id, mine: false, emoji)
        case .sent(let message): conversation.addMessage(message)
        case .seenElsewhere(let ids): conversation.seenElsewhere(ids, now: .now)
        case .reactedElsewhere(let id, let emoji): conversation.react(id, mine: true, emoji)
        case .unsentElsewhere(let id): conversation.messages?.removeAll { $0.id == id }
        case .receiptElsewhere(let kind, let ids): conversation.apply(kind, ids, now: .now)
        case .location(let id, let location), .locatedElsewhere(let id, let location): conversation.move(id, to: location)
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
            if let partner = store.state.partnerName { store.state.sessions = store.state.sessions?.filter { !$0.key.hasPrefix(partner + ".") } }
            store.state.verified = false
        }
    }

    // MARK: Messages

    /// Sends through the ratchet, then keeps my copy: the server never stores the conversation.
    /// My copy starts vanishing when the partner's receipt says they saw it.
    /// Behind messages already waiting in the outbox it throws `notConnectedToInternet`, so that
    /// they all arrive in order: the caller lets it wait with them.
    static func sendMessage(_ message: ChatMessage) async throws {
        try await send(.message(message)) {
            if try conversation.read({ $0.outbox?.isEmpty == false }) { throw URLError(.notConnectedToInternet) }
        }
        try conversation.change { $0.sent(message, now: .now) }
    }

    /// Keeps a message that can't go now; `flushOutbox` sends it when there's a way.
    /// `mayHaveArrived`: its send was cut off, so the server may have it all the same.
    static func enqueue(_ message: ChatMessage, mayHaveArrived: Bool = false) throws {
        try conversation.change { c in
            c.outbox = (c.outbox ?? []) + [message]
            if mayHaveArrived { c.mayHaveArrived(message.id) }
        }
    }

    /// One flush at a time; one asked for meanwhile makes the running one look again before it ends.
    nonisolated(unsafe) private static var flush = (running: false, again: false)
    private static let flushLock = NSLock()

    /// Sends what waited, oldest first, nearby or through the server: first the list of what's
    /// coming (so the partner's phone can say it's catching up), then each message, those written
    /// meanwhile too. Stops at the first that can't go; the rest wait for the next try.
    /// Returns the messages deleted while they were on their way but too late: they're back.
    @discardableResult
    static func flushOutbox() async throws -> [ChatMessage] {
        let mine = flushLock.withLock {
            if flush.running { flush.again = true; return false }
            flush = (true, false)
            return true
        }
        guard mine else { return [] }
        var tooLate: [ChatMessage] = []
        var more = true
        while more {
            do { tooLate += try await sendOutbox() } catch {
                flushLock.withLock { flush = (false, false) }
                throw error
            }
            more = flushLock.withLock {
                flush = (flush.again, false)
                return flush.running
            }
        }
        return tooLate
    }

    private static func sendOutbox() async throws -> [ChatMessage] {
        let waiting = try conversation.read { $0.outbox ?? [] }
        guard !waiting.isEmpty else { return [] }
        try await send(.catchUp(ids: waiting.map(\.id)))
        var tooLate: [ChatMessage] = []
        // Read again before each: one deleted meanwhile doesn't go, and a live location goes as it is now.
        while let message = try conversation.read({ $0.outbox?.first }) {
            try await send(.message(message))
            let kept = try conversation.change { c in
                let kept = c.outbox?.first { $0.id == message.id }
                if let kept { c.sent(kept, now: .now) }
                return kept
            }
            if let kept {
                // It moved or stopped while its message was on its way.
                if let location = kept.location, location != message.location { try? await send(.location(id: kept.id, location: location)) }
                continue
            }
            // Deleted while it was on its way: taken back from the server too, unless they have it.
            do {
                try await API.unsendEnvelope(message.id, copies: partnerDeviceCount())
                await sendToMyOtherDevices(.unsentElsewhere(id: message.id))
            } catch {
                try conversation.change { $0.sent(message, now: .now) }
                tooLate.append(message)
            }
        }
        return tooLate
    }

    /// Takes back my message before it reaches the partner's phone: from the outbox if it's still
    /// here, else from the server's inbox. Throws `API.Failure` 404 once their phone has it, and
    /// `mayHaveArrived` when it's deleted here but an earlier copy may have reached them.
    static func unsend(_ message: ChatMessage) async throws {
        let (waiting, doubt) = try conversation.change { c in
            let waiting = c.outbox?.contains { $0.id == message.id } == true
            let doubt = c.maybeArrived?.contains(message.id) == true
            if waiting, !doubt { c.outbox?.removeAll { $0.id == message.id } }
            return (waiting, doubt)
        }
        var certain = true
        if !waiting || doubt {
            do {
                try await API.unsendEnvelope(message.id, copies: partnerDeviceCount())
                certain = waiting || !doubt // the only copy there was, or one of several
            } catch let error as API.Failure where error.status == 404 && waiting {
                certain = false // it never got to the server, or it's already with them
            }
        }
        try conversation.change { c in
            c.outbox?.removeAll { $0.id == message.id }
            c.messages?.removeAll { $0.id == message.id }
        }
        await sendToMyOtherDevices(.unsentElsewhere(id: message.id))
        if !certain { throw ChannelError.mayHaveArrived }
    }

    /// Keeps my reaction here at once, then sends it through the ratchet.
    static func react(to id: String, with emoji: String?) async throws {
        try conversation.change { $0.react(id, mine: true, emoji) }
        try await send(.reaction(id: id, emoji: emoji))
    }

    /// A reaction that couldn't go: back to `sent`, the last one that did, unless I've changed it
    /// again meanwhile.
    static func undoReaction(to id: String, with emoji: String?, sent: String?) throws {
        try conversation.change { c in
            if c.messages?.first(where: { $0.id == id })?.myReaction == emoji { c.react(id, mine: true, sent) }
        }
    }

    /// Sends my unconfirmed message again, through the current ratchet. Their phone shows it once.
    /// It goes under an envelope id of its own: their phone skips an id it has already handled, also
    /// when it couldn't decrypt what came under it.
    static func resend(_ message: ChatMessage) async throws {
        try conversation.change { $0.mayHaveArrived(message.id) }
        let envelope = message.id + "-r\(Int(Date.now.timeIntervalSince1970))"
        try await send(.message(ChatMessage(id: message.id, from: message.from, text: message.text, at: message.at, play: message.play, replyTo: message.replyTo, media: message.media, link: message.link, ask: message.ask, location: message.location)), envelope: envelope)
    }

    /// Sends where my live location is now (or that it stopped) and keeps it on my copy. A move
    /// that can't go is dropped: the next one carries the newer position anyway.
    static func moveLocation(_ id: String, to location: Location) async throws {
        try conversation.change { $0.move(id, to: location) }
        try await send(.location(id: id, location: location))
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

    /// A photo encrypted with its own key, under the id it will have in the conversation. Trying again
    /// sends the same one, so a photo whose first upload did arrive isn't there twice.
    struct SealedPhoto {
        let id = UUID().uuidString
        fileprivate let sealed: Data
        fileprivate let key: Data

        init(_ jpeg: Data) throws { (sealed, key) = try PhotoCrypto.seal(jpeg) }
    }

    /// Sends the key through Signal, then uploads the sealed bytes under the same id, so the photo
    /// never reaches the partner without its key. Returns that id.
    @discardableResult static func sendPhoto(_ photo: SealedPhoto) async throws -> String {
        try await send(.photoKey(id: photo.id, key: photo.key))
        do {
            try await API.sendPhoto(sealed: photo.sealed, id: photo.id)
        } catch let error as API.Failure where error.status == 409 {
            // The server already has it: only the answer to an earlier try got lost.
        }
        return photo.id
    }

    @discardableResult static func sendPhoto(_ jpeg: Data) async throws -> String { try await sendPhoto(SealedPhoto(jpeg)) }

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
        return (try localAddress(store), try ProtocolAddress(name: partner, deviceId: 1))
    }

    private static func localAddress(_ store: StateStore) throws -> ProtocolAddress {
        try ProtocolAddress(name: myName, deviceId: store.state.deviceId ?? 1)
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
