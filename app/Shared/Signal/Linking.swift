import CryptoKit
import Foundation

/// Linking a Mac to the phone, as Signal Desktop does. The Mac shows a QR code with a random id
/// and a fresh public key; the iPhone's Camera opens it in Complice, which asks before linking,
/// gets a one-time link code from the server, and leaves a message sealed to that key under the id.
/// The Mac picks it up, takes the phone's identity (so the partner's safety number doesn't change),
/// and joins as a linked device with its own keys. The server only ever sees the sealed message.
///
/// Post-quantum: on iOS 26 and macOS 26 or later, the message is sealed with HPKE under X-Wing
/// (ML-KEM-768 combined with X25519), so recording it today and breaking X25519 later with a
/// quantum computer doesn't open it. The QR code then also carries the Mac's X-Wing key (`pq`).
/// With an older phone or Mac on either side, the classical X25519 seal is used, as before.
enum Linking {
    /// What the Mac's QR code carries: `complice://link?id=…&key=…`, plus `&pq=…` from macOS 26.
    struct Offer: Equatable {
        /// Where the sealed message waits: 32 hex characters, unguessable.
        let id: String
        /// The Mac's X25519 public key.
        let publicKey: Data
        /// The Mac's X-Wing (ML-KEM-768 + X25519) public key; nil from a Mac before macOS 26 or an
        /// older Mac app. An older phone ignores it and seals with `publicKey` alone.
        var quantumKey: Data? = nil

        var url: URL {
            var components = URLComponents()
            components.scheme = "complice"
            components.host = "link"
            components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "key", value: base64url(publicKey))]
            if let quantumKey { components.queryItems?.append(URLQueryItem(name: "pq", value: base64url(quantumKey))) }
            return components.url!
        }

        init(id: String, publicKey: Data, quantumKey: Data? = nil) {
            self.id = id
            self.publicKey = publicKey
            self.quantumKey = quantumKey
        }

        init?(url: URL) {
            guard url.scheme == "complice", url.host == "link",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let id = items.first(where: { $0.name == "id" })?.value, id.count == 32, id.allSatisfy(\.isHexDigit),
                  let key = items.first(where: { $0.name == "key" })?.value.flatMap(Linking.data(base64url:)), key.count == 32
            else { return nil }
            let pq = items.first(where: { $0.name == "pq" })?.value.flatMap(Linking.data(base64url:))
            self.init(id: id, publicKey: key, quantumKey: pq?.isEmpty == false ? pq : nil)
        }
    }

    /// What the phone hands the new device.
    struct Provision: Codable {
        let name: String
        let server: String
        /// The phone's Signal identity key pair, serialized.
        let identity: Data
        let partnerName: String?
        let partnerIdentity: Data?
        let verified: Bool
        /// The one-time code from POST /link.
        let code: String
    }

    /// The provision sealed to the new device: an ephemeral X25519 key and AES-GCM over the rest,
    /// or, when `encapsulated` is set, HPKE with X-Wing (and `ephemeral` is empty).
    struct Sealed: Codable {
        let ephemeral: Data
        let box: Data
        /// The X-Wing encapsulated key of the post-quantum seal; nil for the classical one.
        var encapsulated: Data? = nil
    }

    // MARK: On the phone

    /// Links the device that showed `offer`: a link code from the server, then the sealed provision.
    static func approve(_ offer: Offer) async throws {
        let code = try await API.link()
        let sealed = try seal(try SecureChannel.provision(code: code), to: offer)
        try await API.putProvision(id: offer.id, body: try JSONEncoder().encode(sealed).base64EncodedString())
    }

    /// Post-quantum when both this phone and the offer can, classical otherwise.
    static func seal(_ provision: Provision, to offer: Offer) throws -> Sealed {
        if #available(iOS 26, macOS 26, *), let quantumKey = offer.quantumKey {
            return try sealQuantum(try JSONEncoder().encode(provision), to: quantumKey, offer: offer)
        }
        return try seal(provision, to: offer.publicKey)
    }

    @available(iOS 26, macOS 26, *)
    private static func sealQuantum(_ plain: Data, to quantumKey: Data, offer: Offer) throws -> Sealed {
        let key = try XWingMLKEM768X25519.PublicKey(rawRepresentation: quantumKey)
        var sender = try HPKE.Sender(recipientKey: key, ciphersuite: quantumSuite, info: quantumInfo(offer))
        let box = try sender.seal(plain, authenticating: Data(offer.id.utf8))
        return Sealed(ephemeral: Data(), box: box, encapsulated: sender.encapsulatedKey)
    }

    static func seal(_ provision: Provision, to publicKey: Data) throws -> Sealed {
        let theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let key = try boxKey(ephemeral.sharedSecretFromKeyAgreement(with: theirs), ephemeral: ephemeral.publicKey.rawRepresentation, recipient: publicKey)
        guard let box = try AES.GCM.seal(try JSONEncoder().encode(provision), using: key).combined else { throw CocoaError(.coderInvalidValue) }
        return Sealed(ephemeral: ephemeral.publicKey.rawRepresentation, box: box)
    }

    // MARK: On the new device

    /// The QR code's offer and the private key that opens what the phone sends.
    struct Waiting {
        let offer: Offer
        let key: Curve25519.KeyAgreement.PrivateKey
        /// The X-Wing private key (an `XWingMLKEM768X25519.PrivateKey`), from macOS 26; nil before.
        let quantumKey: Any?

        init() {
            key = Curve25519.KeyAgreement.PrivateKey()
            var bytes = [UInt8](repeating: 0, count: 16)
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
            var quantumPublic: Data?
            if #available(iOS 26, macOS 26, *), let quantum = try? XWingMLKEM768X25519.PrivateKey() {
                quantumKey = quantum
                quantumPublic = quantum.publicKey.rawRepresentation
            } else {
                quantumKey = nil
            }
            offer = Offer(id: bytes.map { String(format: "%02x", $0) }.joined(), publicKey: key.publicKey.rawRepresentation, quantumKey: quantumPublic)
        }

        /// The phone's provision, once it has sent it; nil until then.
        func poll(server: String) async throws -> Provision? {
            guard let text = try await API.takeProvision(id: offer.id, server: server),
                  let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
            else { return nil }
            return try open(try JSONDecoder().decode(Sealed.self, from: data))
        }

        /// Opens the phone's sealed provision: post-quantum when it was sealed so, else classical
        /// (from a phone before iOS 26 or an older app).
        func open(_ sealed: Sealed) throws -> Provision {
            if let encapsulated = sealed.encapsulated {
                guard #available(iOS 26, macOS 26, *), let quantum = quantumKey as? XWingMLKEM768X25519.PrivateKey else {
                    throw CocoaError(.coderInvalidValue)
                }
                var recipient = try HPKE.Recipient(privateKey: quantum, ciphersuite: Linking.quantumSuite, info: Linking.quantumInfo(offer), encapsulatedKey: encapsulated)
                return try JSONDecoder().decode(Provision.self, from: try recipient.open(sealed.box, authenticating: Data(offer.id.utf8)))
            }
            return try Linking.open(sealed, with: key)
        }
    }

    @available(iOS 26, macOS 26, *)
    private static var quantumSuite: HPKE.Ciphersuite { .XWingMLKEM768X25519_SHA256_AES_GCM_256 }

    /// Binds the post-quantum seal to this link and to the Mac's classical key too.
    private static func quantumInfo(_ offer: Offer) -> Data {
        Data("complice-link-v2".utf8) + offer.publicKey
    }

    static func open(_ sealed: Sealed, with key: Curve25519.KeyAgreement.PrivateKey) throws -> Provision {
        let ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: sealed.ephemeral)
        let symmetric = try boxKey(key.sharedSecretFromKeyAgreement(with: ephemeral), ephemeral: sealed.ephemeral, recipient: key.publicKey.rawRepresentation)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed.box), using: symmetric)
        return try JSONDecoder().decode(Provision.self, from: plain)
    }

    private static func boxKey(_ secret: SharedSecret, ephemeral: Data, recipient: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral + recipient, sharedInfo: Data("complice-link-v1".utf8), outputByteCount: 32)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func data(base64url text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}
