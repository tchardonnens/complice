import Foundation
import LibSignalClient

/// This phone's end-to-end encryption state (keys, session, ratchet), persisted as one file in the
/// app group so the app, the share extension and the widget share it. The conversation is in its own
/// file (`Conversation`), so a ratchet step doesn't rewrite it. Binary fields hold libsignal serializations.
struct CryptoState: Codable, Equatable {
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
    /// The key that signs this phone's requests to the server; nil until first used.
    var device: DeviceKey?
    /// This device's number in its person's devices: nil or 1 for the phone, 2 and up for a linked one.
    var deviceId: UInt32? = nil
    /// Sessions with every device but the partner's phone (that one stays in `session`, where older
    /// builds keep it), keyed "name.device".
    var sessions: [String: Data]? = nil
    /// Every device in the couple, from the server's last /sync; nil while the server doesn't know
    /// about devices, and then everything goes to the partner's phone only, as before.
    var devices: [DeviceRef]? = nil

    /// A new identity, signed prekey and Kyber prekey: this phone's long-term Signal keys.
    static func generate() throws -> CryptoState { try generate(identity: IdentityKeyPair.generate()) }

    /// A linked device's keys: its phone's identity, with its own prekeys and registration id.
    static func generate(identity: IdentityKeyPair) throws -> CryptoState {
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
struct DeviceKey: Codable, Equatable {
    var key: Data
    var paired = false
}

/// libsignal's store protocols over a `CryptoState`. Complice has exactly one partner. Each person
/// has a phone (device 1) and maybe linked devices, which all share that person's identity key: so
/// the partner's identity is one value, and my own other devices are trusted only with my own key.
final class StateStore: IdentityKeyStore, PreKeyStore, SignedPreKeyStore, KyberPreKeyStore, SessionStore {
    var state: CryptoState
    /// My name in the couple: addresses with it are my own other devices.
    let localName: String

    init(_ state: CryptoState, localName: String = sharedDefaults.string(forKey: "name") ?? "") {
        self.state = state
        self.localName = localName
    }

    private func isMine(_ address: ProtocolAddress) -> Bool { !localName.isEmpty && address.name == localName }
    private func ownIdentity() throws -> IdentityKey { try IdentityKeyPair(bytes: state.identity).identityKey }

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair { try IdentityKeyPair(bytes: state.identity) }
    func localRegistrationId(context: StoreContext) throws -> UInt32 { state.registrationId }

    func saveIdentity(_ identity: IdentityKey, for address: ProtocolAddress, context: StoreContext) throws -> IdentityChange {
        if isMine(address) { return .newOrUnchanged }
        let new = identity.serialize()
        defer { state.partnerIdentity = new }
        return state.partnerIdentity == nil || state.partnerIdentity == new ? .newOrUnchanged : .replacedExisting
    }

    /// Trust on first use; after that only the same key, until the user accepts a new one. My own
    /// other devices only with my own identity.
    func isTrustedIdentity(_ identity: IdentityKey, for address: ProtocolAddress, direction: Direction, context: StoreContext) throws -> Bool {
        if isMine(address) { return identity.serialize() == (try ownIdentity().serialize()) }
        return state.partnerIdentity.map { $0 == identity.serialize() } ?? true
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        if isMine(address) { return try ownIdentity() }
        return try state.partnerIdentity.map { try IdentityKey(bytes: $0) }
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

    /// The partner's phone: its session lives in `session`, as older builds expect.
    private func isPartnerPhone(_ address: ProtocolAddress) -> Bool { address.deviceId == 1 && !isMine(address) }
    static func sessionKey(_ address: ProtocolAddress) -> String { "\(address.name).\(address.deviceId)" }

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        let data = isPartnerPhone(address) ? state.session : state.sessions?[Self.sessionKey(address)]
        return try data.map { try SessionRecord(bytes: $0) }
    }
    func loadExistingSessions(for addresses: [ProtocolAddress], context: StoreContext) throws -> [SessionRecord] {
        try addresses.compactMap { try loadSession(for: $0, context: context) }
    }
    func storeSession(_ record: SessionRecord, for address: ProtocolAddress, context: StoreContext) throws {
        if isPartnerPhone(address) {
            state.session = record.serialize()
        } else {
            var all = state.sessions ?? [:]
            all[Self.sessionKey(address)] = record.serialize()
            state.sessions = all
        }
    }
}
