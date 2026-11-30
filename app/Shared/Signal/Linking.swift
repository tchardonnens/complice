import CryptoKit
import Foundation

/// Linking a Mac to the phone, as Signal Desktop does. The Mac shows a QR code with a random id
/// and a fresh public key; the iPhone's Camera opens it in Complice, which asks before linking,
/// gets a one-time link code from the server, and leaves a message sealed to that key under the id.
/// The Mac picks it up, takes the phone's identity (so the partner's safety number doesn't change),
/// and joins as a linked device with its own keys. The server only ever sees the sealed message.
enum Linking {
    /// What the Mac's QR code carries: `complice://link?id=…&key=…`.
    struct Offer: Equatable {
        /// Where the sealed message waits: 32 hex characters, unguessable.
        let id: String
        /// The Mac's X25519 public key.
        let publicKey: Data

        var url: URL {
            var components = URLComponents()
            components.scheme = "complice"
            components.host = "link"
            components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "key", value: base64url(publicKey))]
            return components.url!
        }

        init(id: String, publicKey: Data) {
            self.id = id
            self.publicKey = publicKey
        }

        init?(url: URL) {
            guard url.scheme == "complice", url.host == "link",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let id = items.first(where: { $0.name == "id" })?.value, id.count == 32, id.allSatisfy(\.isHexDigit),
                  let key = items.first(where: { $0.name == "key" })?.value.flatMap(Linking.data(base64url:)), key.count == 32
            else { return nil }
            self.init(id: id, publicKey: key)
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

    /// The provision sealed to the new device: an ephemeral X25519 key and AES-GCM over the rest.
    struct Sealed: Codable {
        let ephemeral: Data
        let box: Data
    }

    // MARK: On the phone

    /// Links the device that showed `offer`: a link code from the server, then the sealed provision.
    static func approve(_ offer: Offer) async throws {
        let code = try await API.link()
        let sealed = try seal(try SecureChannel.provision(code: code), to: offer.publicKey)
        try await API.putProvision(id: offer.id, body: try JSONEncoder().encode(sealed).base64EncodedString())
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

        init() {
            key = Curve25519.KeyAgreement.PrivateKey()
            var bytes = [UInt8](repeating: 0, count: 16)
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
            offer = Offer(id: bytes.map { String(format: "%02x", $0) }.joined(), publicKey: key.publicKey.rawRepresentation)
        }

        /// The phone's provision, once it has sent it; nil until then.
        func poll(server: String) async throws -> Provision? {
            guard let text = try await API.takeProvision(id: offer.id, server: server),
                  let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines))
            else { return nil }
            return try Linking.open(try JSONDecoder().decode(Sealed.self, from: data), with: key)
        }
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
