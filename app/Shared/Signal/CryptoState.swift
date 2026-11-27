import Foundation
import LibSignalClient

/// This phone's whole end-to-end encryption state, persisted as one file in the app group so the
/// app, the share extension and the widget share it. Binary fields hold libsignal serializations.
struct CryptoState: Codable {
    var identity: Data
    var registrationId: UInt32
    var signedPreKey: Data
    var kyberPreKey: Data
    var preKeys: [UInt32: Data] = [:]
    var nextPreKeyId: UInt32 = 1
    var published = false

    var partnerName: String?
    /// The partner identity we trust (first one seen, or one the user accepted).
    var partnerIdentity: Data?
    /// A different identity the partner now presents (reinstall, or an attack): blocks until accepted.
    var pendingIdentity: Data?
    /// The user compared safety numbers in person.
    var verified = false
    var session: Data?
    var kyberBaseKeysSeen: [String: [Data]] = [:]

    /// Inbox ids already decrypted (or dropped), so a retried fetch never decrypts twice.
    var processed: [String] = []
    /// Photo id -> AES-256-GCM key, received through the ratchet.
    var photoKeys: [String: Data] = [:]
    var partnerMood: Mood?
    /// Both directions, oldest first. Optional so state saved before messages existed still decodes.
    var messages: [ChatMessage]?
    /// The key that signs this phone's requests to the server; nil until first used.
    var device: DeviceKey?
    /// Receipts for the partner not sent yet; they go with the next send.
    var unsentReceipts: [Receipt]?
    /// Ids of every message received lately, so one sent again isn't shown again after it vanished.
    var received: [String]?
    /// My photos the partner's receipt says they opened, with when it arrived.
    var openedByPartner: [String: Date]?
    /// A receipt has arrived: the partner's app sends them, so mine wait for theirs.
    var partnerSendsReceipts: Bool?
    /// My messages written with no way to send them (offline, partner not nearby), oldest first.
    /// Not encrypted yet: they go through the ratchet when they leave, in order.
    var outbox: [ChatMessage]?
    /// Messages the partner announced are on their way (their outbox), not arrived yet.
    var expecting: [String]?
    /// When the last of those announced or arrived, so a catch-up that stalls doesn't block for ever.
    var expectingSince: Date?

    /// A new identity, signed prekey and Kyber prekey: this phone's long-term Signal keys.
    static func generate() throws -> CryptoState {
        let identity = IdentityKeyPair.generate()
        let signed = PrivateKey.generate()
        let kyber = KEMKeyPair.generate()
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        return CryptoState(
            identity: identity.serialize(),
            registrationId: UInt32.random(in: 1...0x3FFF),
            signedPreKey: try SignedPreKeyRecord(
                id: 1, timestamp: now, privateKey: signed,
                signature: identity.privateKey.generateSignature(message: signed.publicKey.serialize())
            ).serialize(),
            kyberPreKey: try KyberPreKeyRecord(
                id: 1, timestamp: now, keyPair: kyber,
                signature: identity.privateKey.generateSignature(message: kyber.publicKey.serialize())
            ).serialize()
        )
    }

    /// Makes `count` more one-time prekeys; returns their public halves for the server.
    mutating func makePreKeys(_ count: Int) throws -> [OneTimeKey] {
        try (0..<count).map { _ in
            let id = nextPreKeyId
            nextPreKeyId = nextPreKeyId % 0xFFFFFF + 1
            let key = PrivateKey.generate()
            preKeys[id] = try PreKeyRecord(id: id, privateKey: key).serialize()
            return OneTimeKey(id: id, key: key.publicKey.serialize().base64EncodedString())
        }
    }

    /// Keeps the newest 2,000; a duplicate id (a retried delivery) is ignored.
    mutating func addMessage(_ message: ChatMessage) {
        var all = messages ?? []
        guard !all.contains(where: { $0.id == message.id }) else { return }
        all.append(message)
        all.sort { $0.at < $1.at }
        messages = Array(all.suffix(2000))
    }

    /// The conversation as shown: what's stored and what's waiting to go, in time order.
    var shown: [ChatMessage] { ((messages ?? []) + (outbox ?? [])).sorted { $0.at < $1.at } }

    /// The partner is about to send these: the conversation waits for them (see `catchingUp`).
    mutating func expect(_ ids: [String], now: Date) {
        let known = Set(received ?? [])
        expecting = ids.filter { !known.contains($0) }
        expectingSince = now
    }

    /// Announced messages still on their way, unless nothing came for 20 s (the link dropped).
    func catchingUp(now: Date) -> Int {
        guard let expecting, let since = expectingSince, now.timeIntervalSince(since) < 20 else { return 0 }
        return expecting.count
    }

    /// A message from the partner: kept and confirmed delivered. One already received (sent again
    /// because my receipt hadn't reached them) is only confirmed again, seen too if it was.
    mutating func receive(_ message: ChatMessage) {
        if received?.contains(message.id) == true {
            let shown = messages?.first { $0.id == message.id }
            queue(shown.map { $0.seenAt == nil ? .delivered : .seen } ?? .seen, [message.id]) // gone means it was seen
            return
        }
        addMessage(message)
        received = Array(((received ?? []) + [message.id]).suffix(2000))
        if expecting?.contains(message.id) == true {
            expecting?.removeAll { $0 == message.id }
            expectingSince = .now
        }
        queue(.delivered, [message.id])
    }

    mutating func queue(_ kind: ReceiptKind, _ ids: [String]) {
        unsentReceipts = (unsentReceipts ?? []) + ids.map { Receipt(kind: kind, id: $0) }
    }

    /// The partner's phone confirms what I sent. Seen implies delivered.
    mutating func apply(_ kind: ReceiptKind, _ ids: [String], now: Date) {
        partnerSendsReceipts = true
        let ids = Set(ids)
        if kind == .opened {
            var opened = openedByPartner ?? [:]
            for id in ids where opened[id] == nil { opened[id] = now }
            if opened.count > 500 { opened = Dictionary(uniqueKeysWithValues: opened.sorted { $0.value > $1.value }.prefix(500).map { ($0.key, $0.value) }) }
            openedByPartner = opened
            return
        }
        guard var all = messages else { return }
        for i in all.indices where ids.contains(all[i].id) {
            all[i].deliveredAt = all[i].deliveredAt ?? now
            if kind == .seen { all[i].seenAt = all[i].seenAt ?? now }
        }
        messages = all
    }

    /// Stamps newly shown messages (queueing their seen receipts), then deletes the ones that have vanished.
    mutating func updateMessages(seen: Set<String>, playOn: Bool, now: Date) {
        guard var all = messages else { return }
        let stamped = all.indices.filter { all[$0].seenAt == nil && seen.contains(all[$0].id) }
        for i in stamped { all[i].seenAt = now }
        if !stamped.isEmpty { queue(.seen, stamped.map { all[$0].id }) }
        all.removeAll { hasVanished(seenAt: $0.seenAt, play: $0.play, playOn: playOn, now: now) }
        messages = all
    }

    mutating func markProcessed(_ id: String) {
        processed.append(id)
        if processed.count > 500 { processed.removeFirst(processed.count - 500) }
    }
}

struct Receipt: Codable, Equatable {
    let kind: ReceiptKind
    let id: String
}

/// This phone's Ed25519 key with the server (raw private key), and whether it has joined the couple.
struct DeviceKey: Codable {
    var key: Data
    var paired = false
}

/// libsignal's store protocols over a `CryptoState`. Complice has exactly one partner and one
/// device each, so the session and trusted identity are single values, not maps by address.
final class StateStore: IdentityKeyStore, PreKeyStore, SignedPreKeyStore, KyberPreKeyStore, SessionStore {
    var state: CryptoState

    init(_ state: CryptoState) { self.state = state }

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair { try IdentityKeyPair(bytes: state.identity) }
    func localRegistrationId(context: StoreContext) throws -> UInt32 { state.registrationId }

    func saveIdentity(_ identity: IdentityKey, for address: ProtocolAddress, context: StoreContext) throws -> IdentityChange {
        let new = identity.serialize()
        defer { state.partnerIdentity = new }
        return state.partnerIdentity == nil || state.partnerIdentity == new ? .newOrUnchanged : .replacedExisting
    }

    /// Trust on first use; after that only the same key, until the user accepts a new one.
    func isTrustedIdentity(_ identity: IdentityKey, for address: ProtocolAddress, direction: Direction, context: StoreContext) throws -> Bool {
        state.partnerIdentity.map { $0 == identity.serialize() } ?? true
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        try state.partnerIdentity.map { try IdentityKey(bytes: $0) }
    }

    func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        guard let data = state.preKeys[id] else { throw SignalError.invalidKeyIdentifier("no prekey \(id)") }
        return try PreKeyRecord(bytes: data)
    }
    func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws { state.preKeys[id] = record.serialize() }
    func removePreKey(id: UInt32, context: StoreContext) throws { state.preKeys[id] = nil }

    func loadSignedPreKey(id: UInt32, context: StoreContext) throws -> SignedPreKeyRecord {
        let record = try SignedPreKeyRecord(bytes: state.signedPreKey)
        guard record.id == id else { throw SignalError.invalidKeyIdentifier("no signed prekey \(id)") }
        return record
    }
    func storeSignedPreKey(_ record: SignedPreKeyRecord, id: UInt32, context: StoreContext) throws { state.signedPreKey = record.serialize() }

    func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        let record = try KyberPreKeyRecord(bytes: state.kyberPreKey)
        guard record.id == id else { throw SignalError.invalidKeyIdentifier("no kyber prekey \(id)") }
        return record
    }
    func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context: StoreContext) throws { state.kyberPreKey = record.serialize() }

    /// The Kyber prekey is a last-resort key used by many sessions; refusing a repeated base key
    /// stops a captured first message from being replayed.
    func markKyberPreKeyUsed(id: UInt32, signedPreKeyId: UInt32, baseKey: PublicKey, context: StoreContext) throws {
        let slot = "\(id)-\(signedPreKeyId)"
        let key = baseKey.serialize()
        if state.kyberBaseKeysSeen[slot, default: []].contains(key) { throw SignalError.invalidMessage("reused base key") }
        state.kyberBaseKeysSeen[slot, default: []].append(key)
    }

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        try state.session.map { try SessionRecord(bytes: $0) }
    }
    func loadExistingSessions(for addresses: [ProtocolAddress], context: StoreContext) throws -> [SessionRecord] {
        try addresses.compactMap { try loadSession(for: $0, context: context) }
    }
    func storeSession(_ record: SessionRecord, for address: ProtocolAddress, context: StoreContext) throws { state.session = record.serialize() }
}
