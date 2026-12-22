import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Compiled into both the app and the widget. Settings live in the App Group so the widget can read them.
let sharedDefaults = UserDefaults(suiteName: "group.com.tchardonnens.complice")!

let defaultServer = "https://complice.thomascdnns.com"
/// Where the server lived while it was reachable only over Tailscale; saved settings move off it.
let tailnetServer = "https://complice.taild63b70.ts.net"

struct Mood: Codable, Equatable {
    let from: String
    let mood: String
    let note: String
    let at: Date
}

/// A text message. It exists only on the two phones; the server relays it as Signal ciphertext.
struct ChatMessage: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    let from: String
    let text: String
    let at: Date
    /// Sent during Play Mood: it stays until Play Mood ends.
    var play = false
    /// Theirs: when this phone first showed it. Mine: when their receipt said they saw it.
    var seenAt: Date? = nil
    /// Mine only: when their receipt said it reached their phone.
    var deliveredAt: Date? = nil
    /// The message this one answers. Only its id travels: the quote is drawn from the original while
    /// it's still there, so a reply never keeps a vanished message alive.
    var replyTo: String? = nil
    /// The emoji each of us reacted with, as this phone sees it: one each at most, as in Signal.
    /// Kept on this phone only; a reaction travels as its own payload.
    var myReaction: String? = nil
    var theirReaction: String? = nil
    /// A sticker or GIF instead of text. Older builds don't know this key and show `text`, which
    /// then says what was sent (see `Media.fallback`).
    var media: Media? = nil
    /// A preview of the first link in `text`, made on the sender's phone, so the partner's phone never
    /// contacts the site. Older builds don't know this key and show the text, link included.
    var link: LinkPreview? = nil
    /// What the sender asks the partner for: "photo" for now. A string, so a kind a later build adds
    /// still decodes. Older builds don't know this key and show `text`, which asks in plain words.
    var ask: String? = nil
    /// A place on a map: where the sender is or a place they picked, or, with `liveUntil`, where they
    /// are as they move. Older builds don't know this key and show `text`, which says where in words
    /// and with an Apple Maps link (see `Location.fallback`).
    var location: Location? = nil

    static let photoAsk = "photo"
    /// What an ask for a photo says, on every build: older ones show just this.
    static let photoAskText = "📸 Can you send me a photo?"

    /// A request for a photo, which this build draws as a card with a way to answer it.
    var asksForPhoto: Bool { ask == Self.photoAsk && shownMedia == nil }

    /// What the message says in a quote, the reply bar or VoiceOver: the text, or what was sent.
    var summary: String {
        if asksForPhoto { return "Asked for a photo" }
        if let location { return location.isLive ? "Live location" : location.name ?? "Location" }
        return switch media?.kind {
        case Media.gif: "GIF"
        case Media.sticker: "Sticker"
        default: text // none, or a kind from a newer build: its text says what it is
        }
    }

    /// The sticker or GIF this build can draw; nil for text, or a kind from a newer build.
    var shownMedia: Media? { media.flatMap { $0.kind == Media.gif || $0.kind == Media.sticker ? $0 : nil } }

    /// When it starts its 30 seconds: when it was seen, except that a live location stays while it's
    /// live and starts them when it ends.
    var vanishClock: Date? {
        guard let seenAt else { return nil }
        guard let ends = location?.liveEnds else { return seenAt }
        return max(seenAt, ends)
    }

    /// The one disappearing rule (`hasVanished`), with a live location kept while it's live.
    func vanished(playOn: Bool, now: Date) -> Bool {
        hasVanished(seenAt: vanishClock, play: play, playOn: playOn, now: now)
    }
}

/// A shared place: a moment's position, a picked place, or a live position that moves until
/// `liveUntil` or until the sender stops it. A live one moves by `Payload.location`, which carries the
/// same message id and a newer `Location`.
struct Location: Codable, Equatable {
    var latitude: Double
    var longitude: Double
    /// How far off the position may be, in metres; nil for a picked place.
    var accuracy: Double? = nil
    /// A picked place's name and address, as Apple Maps gives them.
    var name: String? = nil
    var address: String? = nil
    /// When this position was taken.
    var at: Date? = nil
    /// Live: when it stops on its own. nil for a one-off location.
    var liveUntil: Date? = nil
    /// Live: when the sender stopped it early.
    var stoppedAt: Date? = nil

    var isLive: Bool { liveUntil != nil }

    /// When a live location stops moving: its end, or when it was stopped. nil for a one-off one.
    var liveEnds: Date? {
        guard let liveUntil else { return nil }
        return min(liveUntil, stoppedAt ?? liveUntil)
    }

    func isSharing(at now: Date) -> Bool { liveEnds.map { $0 > now } ?? false }

    /// The place in Apple Maps, for older builds' text and for Open in Maps.
    var mapsURL: URL {
        var parts = URLComponents(string: "https://maps.apple.com/")!
        let ll = String(format: "%.6f,%.6f", latitude, longitude)
        parts.queryItems = [URLQueryItem(name: "ll", value: ll), URLQueryItem(name: "q", value: name ?? (isLive ? "Live location" : "Shared location"))]
        return parts.url!
    }

    /// A newer word about the same live location: the newest position, and a stop once there is one.
    func updated(by newer: Location) -> Location {
        var next = (newer.at ?? .distantPast) >= (at ?? .distantPast) ? newer : self
        next.stoppedAt = [stoppedAt, newer.stoppedAt].compactMap { $0 }.min()
        next.liveUntil = liveUntil ?? newer.liveUntil
        return next
    }

    /// The message's text, for builds from before locations: where, in words, with a link to Apple Maps.
    func fallback(until: String? = nil) -> String {
        if isLive {
            return "📍 Sharing my live location\(until.map { " until \($0)" } ?? ""). Update Complice to follow it: \(mapsURL.absoluteString)"
        }
        let what = [name, address].compactMap { $0 }.joined(separator: ", ")
        return "📍 \(what.isEmpty ? "My location" : what): \(mapsURL.absoluteString)"
    }

    /// How many hours a live location can last, as offered when starting one.
    static let liveHours = [1, 4, 8, 12]

    /// What its bubble says, under the map: what it is…
    func title(from: String, mine: Bool, now: Date) -> String {
        if isLive {
            if !isSharing(at: now) { return "Live location ended" }
            return mine ? "Sharing your live location" : "\(from)'s live location"
        }
        return name ?? (mine ? "Your location" : "\(from)'s location")
    }

    /// …and, below that, until when it's live and how fresh it is, when it ended, or the address.
    func detail(now: Date) -> String? {
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        if let ends = liveEnds {
            guard ends > now else { return "Ended at \(ends.formatted(time))" }
            let updated = at.map { now.timeIntervalSince($0) < 60 ? "just now" : $0.formatted(.relative(presentation: .named)) }
            return ["Until \(ends.formatted(time))", updated.map { "updated \($0)" }].compactMap { $0 }.joined(separator: " · ")
        }
        if let address { return address }
        if let accuracy, name == nil { return "Accurate to \(Int(accuracy.rounded())) m" }
        return nil
    }
}

/// What a link's card shows: from the page's OpenGraph tags, or for an X post its text and author.
struct LinkPreview: Codable, Equatable {
    let url: String
    var title: String? = nil
    /// The page's description, or the post's text.
    var text: String? = nil
    /// Who or what it's from: "YouTube", "@nasa on X".
    var site: String? = nil
    /// A small JPEG of the page's picture, at most 600 pixels wide.
    var image: Data? = nil
}

/// A sticker or GIF in a message. Its bytes are sealed on the sender's phone with `key` and kept a
/// week by the server under `id` (`API.uploadMedia`); the key only travels inside the Signal message.
struct Media: Codable, Equatable {
    /// "sticker" or "gif". A string, so a kind a later build adds still decodes here.
    var kind: String
    var id: String
    var key: Data
    /// The size it's drawn at, known before it downloads so nothing jumps when it arrives.
    var width: Double?
    var height: Double?

    static let sticker = "sticker", gif = "gif"

    var isGIF: Bool { kind == Self.gif }

    /// The message's text, for builds from before stickers and GIFs.
    static func fallback(_ kind: String) -> String {
        "Sent you a \(kind == gif ? "GIF" : "sticker"). Update Complice to see it."
    }
}

/// A GIPHY result from the server's /gifs: a small preview for the picker and the GIF to send.
/// Both are GIPHY addresses that the app fetches through the server (`API.gifFile`).
struct GIF: Decodable, Identifiable, Equatable {
    struct Image: Decodable, Equatable {
        let url: String
        let width: Double
        let height: Double
    }
    let id: String
    let title: String
    let preview: Image
    let full: Image
}

/// The six reactions on a message's menu: Signal's at first. An emoji picked with + takes the
/// first place and pushes out the last, so custom ones replace the defaults one by one.
/// Kept on this device only, space-separated (no emoji contains a space).
enum Reactions {
    static let defaults = ["❤️", "👍", "👎", "😂", "😮", "😢"]
    static let key = "reactionChoices"

    static func choices(_ saved: String) -> [String] {
        let list = saved.split(separator: " ").map(String.init)
        return list.count == defaults.count ? list : defaults
    }

    static func remember(_ emoji: String) {
        var list = choices(sharedDefaults.string(forKey: key) ?? "")
        guard !list.contains(emoji) else { return }
        list.insert(emoji, at: 0)
        list.removeLast()
        sharedDefaults.set(list.joined(separator: " "), forKey: key)
    }
}

var reactionChoices: [String] { Reactions.choices(sharedDefaults.string(forKey: Reactions.key) ?? "") }

/// What the partner's phone confirms, end to end, about something I sent. The server can't forge one.
enum ReceiptKind: String, Codable, CaseIterable {
    /// The message decrypted on their phone.
    case delivered
    /// The message was on their screen; its 30 s start.
    case seen
    /// They opened the photo.
    case opened
}

/// My message, still not confirmed delivered this long after sending: offer to send it again.
let undeliveredAfter: TimeInterval = 60

/// How long a message or photo lasts once it's been seen.
let vanishAfter: TimeInterval = 30

/// The one disappearing rule, for messages and photos: gone `vanishAfter` seconds after being seen,
/// except Play Mood ones, which stay while Play Mood is on and go as soon as it ends.
func hasVanished(seenAt: Date?, play: Bool, playOn: Bool, now: Date) -> Bool {
    guard let seenAt, !(play && playOn) else { return false }
    return now.timeIntervalSince(seenAt) >= vanishAfter
}

let moodOptions: [(emoji: String, label: String)] = [
    ("❤️", "Love you"), ("🥰", "Miss you"), ("🤗", "Hug me"), ("😊", "Happy"),
    ("😴", "Tired"), ("😢", "Sad"), ("😤", "Grumpy"), ("🤒", "Sick"),
    ("🍕", "Hungry"), ("💪", "Busy"), ("🎉", "Excited"), ("🫶", "Thinking of you"),
]

/// A photo in the couple's conversation. `play`: sent in Play Mood, so it reopens while that's on.
/// `save`: none / requested / approved / denied, the receiver's request to keep it.
struct PhotoInfo: Codable, Identifiable, Equatable {
    let id: String
    let from: String
    let at: Date
    let openedAt: Date?
    var play: Bool? = nil
    var save: String? = nil
}

/// A phone's public Signal keys as the server stores them (base64), snake_case on the wire.
struct KeyBundle: Codable {
    var registrationId: UInt32
    var identityKey: String
    var signedPrekey: SignedKey
    var kyberPrekey: SignedKey
    var prekeys: [OneTimeKey]
}

struct SignedKey: Codable {
    var id: UInt32
    var key: String
    var signature: String
}

struct OneTimeKey: Codable {
    var id: UInt32
    var key: String
}

/// The partner's bundle with at most one one-time prekey, which the server removed for us.
struct PartnerKeys: Decodable {
    let name: String
    let bundle: KeyBundle

    init(from decoder: Decoder) throws {
        enum Keys: CodingKey { case name }
        name = try decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .name)
        bundle = try KeyBundle(from: decoder)
    }
}

/// One Signal ciphertext waiting in my inbox.
struct Envelope: Decodable {
    let id: String
    let from: String
    let at: Date
    let kind: UInt8
    let body: String
    /// The sender's device: 1 for their phone, 2 and up for a linked device such as a Mac. An older
    /// server leaves it out: then it's their phone.
    var device: UInt32? = nil
}

/// One device in the couple, as the server lists it in /sync. Each person has a phone (device 1)
/// and maybe linked devices; a message goes to each of them, encrypted for each.
struct DeviceRef: Codable, Equatable, Hashable {
    let name: String
    let device: UInt32
    /// What its owner called it when linking, such as "Thomas's MacBook Air"; "" for a phone.
    var label: String? = nil
    /// It has published its keys: until then nothing can be encrypted for it.
    var ready: Bool? = nil
}

/// Play Mood for the couple: "off", "requested" (by someone), or "on" (since).
struct PlayState: Codable, Equatable {
    var state = "off"
    var by: String?
    var since: Date?
}

/// Any image file (HEIC, JPEG, PNG…) as a JPEG of at most 2048 px, upright. ImageIO decodes
/// straight to the small size, so a 48 MP photo never sits in memory full size (the share
/// extension's memory limit is tight). nil if the data isn't an image.
func uploadJPEG(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true, // apply EXIF orientation
              kCGImageSourceThumbnailMaxPixelSize: 2048,
          ] as CFDictionary)
    else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
}

func moodLabel(_ emoji: String) -> String {
    moodOptions.first { $0.emoji == emoji }?.label ?? ""
}

/// The last emoji typed in `text`, or "" if there is none. Plain digits and # count as emoji in
/// Unicode, so a single scalar must render as emoji by default; ❤️ and 👍🏽 carry a second scalar.
func lastEmoji(_ text: String) -> String {
    text.last(where: isEmoji).map(String.init) ?? ""
}

private func isEmoji(_ char: Character) -> Bool {
    char.unicodeScalars.contains { $0.properties.isEmojiPresentation }
        || (char.unicodeScalars.count > 1 && char.unicodeScalars.first?.properties.isEmoji == true)
}

/// A message of one to five emoji and nothing else shows large, without a bubble, as in Signal:
/// how many there are, or nil for any other message.
func jumboEmojiCount(_ text: String) -> Int? {
    let chars = text.filter { !$0.isWhitespace }
    guard (1...5).contains(chars.count), chars.allSatisfy(isEmoji) else { return nil }
    return chars.count
}

/// How much larger than body text a jumbo emoji message is drawn, by count (Signal's scale).
func jumboEmojiScale(_ count: Int) -> Double {
    [3.5, 3.0, 2.75, 2.5, 2.25][min(max(count, 1), 5) - 1]
}

/// Messages from the same person less than this far apart, on the same day, read as one group:
/// close together, with the corners between them tucked in. Signal's rule.
let clusterWindow: TimeInterval = 3 * 60

func clusters(_ earlier: ChatMessage, _ later: ChatMessage, calendar: Calendar = .current) -> Bool {
    earlier.from == later.from
        && abs(later.at.timeIntervalSince(earlier.at)) < clusterWindow
        && calendar.isDate(earlier.at, inSameDayAs: later.at)
}

enum API {
    struct Failure: LocalizedError {
        let errorDescription: String?
        var status: Int? = nil
    }


    /// Uploads a photo already encrypted on this phone, under an id this phone chose (its key went
    /// to the partner through Signal first, so the photo never arrives without it).
    static func sendPhoto(sealed: Data, id: String) async throws {
        var req = try request(url("photos", extra: [URLQueryItem(name: "id", value: id)]))
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = sealed
        _ = try await fetch(req)
    }

    // MARK: Stickers and GIFs

    /// Uploads a sticker or GIF sealed on this phone. An older server answers 404.
    static func uploadMedia(sealed: Data, id: String) async throws {
        var req = try request(url("media", extra: [URLQueryItem(name: "id", value: id)]))
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = sealed
        _ = try await fetch(req)
    }

    static func downloadMedia(_ id: String) async throws -> Data {
        var req = try request(url("media/\(id)"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return try await fetch(req)
    }

    static func deleteMedia(_ id: String) async throws { _ = try await call("media/\(id)", method: "DELETE") }

    /// GIPHY's GIFs or stickers (`stickers: true`) for `query`, or what's trending when it's empty,
    /// searched by the server. 503 when the server has no GIPHY key, 404 from an older server.
    static func searchGIFs(_ query: String, stickers: Bool, offset: Int = 0) async throws -> [GIF] {
        try decoder.decode([GIF].self, from: try await call("gifs", extra: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kind", value: stickers ? "stickers" : "gifs"),
            URLQueryItem(name: "offset", value: String(offset)),
        ]))
    }

    /// A GIPHY file, fetched by the server so GIPHY never sees this phone.
    static func gifFile(_ address: String) async throws -> Data {
        try await call("gifs/file", extra: [URLQueryItem(name: "url", value: address)])
    }

    // MARK: Signal key directory and ciphertext inbox (the server can't read either)

    static func publishKeys(_ bundle: KeyBundle) async throws { _ = try await send("keys", method: "PUT", json: bundle) }
    static func addPreKeys(_ keys: [OneTimeKey]) async throws { _ = try await send("keys/prekeys", json: keys) }
    static func partnerKeys() async throws -> PartnerKeys { try decoder.decode(PartnerKeys.self, from: try await call("keys/partner")) }

    static func keyCount() async throws -> Int {
        struct Count: Decodable { let prekeys: Int }
        return try decoder.decode(Count.self, from: try await call("keys/count")).prekeys
    }

    /// `id`: a message's own id, so it can be taken back while it waits (`unsendEnvelope`).
    /// `to` and `device`: one device of the couple (left out: the partner's phone, as older builds
    /// send). Only an app that got a device list from the server passes them.
    /// `replaces`: only the newest envelope with this key matters (a live location's position), so
    /// the server drops one still waiting with it. An older server ignores it and keeps them all.
    static func sendEnvelope(kind: UInt8, body: String, message: Bool, id: String? = nil, to: DeviceRef? = nil, replaces: String? = nil) async throws {
        struct New: Encodable { let kind: UInt8; let body: String; let message: Bool; let id: String?; let to: String?; let device: UInt32?; let replaces: String? }
        var req = try request(url("inbox"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(New(kind: kind, body: body, message: message, id: id, to: to?.name, device: to?.device, replaces: replaces))
        _ = try await fetch(req)
    }

    /// Takes my message back from the partner's inbox; fails (404) once their phone has it.
    /// `copies`: how many of their devices it went to; it comes back only while all still wait.
    static func unsendEnvelope(_ id: String, copies: Int? = nil) async throws {
        _ = try await call("inbox/\(id)", method: "DELETE", extra: copies.map { [URLQueryItem(name: "copies", value: String($0))] } ?? [])
    }

    /// One device's Signal keys, with one of its one-time prekeys. 404 from an older server.
    static func deviceKeys(_ device: DeviceRef) async throws -> PartnerKeys {
        try decoder.decode(PartnerKeys.self, from: try await call("keys/device", extra: [
            URLQueryItem(name: "name", value: device.name), URLQueryItem(name: "device", value: String(device.device)),
        ]))
    }

    /// Deletes my photo while it's unopened; fails (404) once it was opened.
    static func unsendPhoto(_ id: String) async throws { _ = try await call("photos/\(id)", method: "DELETE") }

    static func inbox() async throws -> [Envelope] { try decoder.decode([Envelope].self, from: try await call("inbox")) }

    static func ackInbox(_ ids: [String]) async throws {
        struct Ack: Encodable { let ids: [String] }
        _ = try await send("inbox/ack", json: Ack(ids: ids))
    }

    private static func send(_ path: String, method: String = "POST", json: some Encodable) async throws -> Data {
        var req = try request(url(path))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        req.httpBody = try encoder.encode(json)
        return try await fetch(req)
    }

    /// Photos from the partner not opened yet.
    static func pendingPhotos() async throws -> [PhotoInfo] {
        try decoder.decode([PhotoInfo].self, from: try await fetch(request(url("photos"))))
    }

    /// The sealed photo without opening it, so it's on the phone before the tap. Older servers
    /// don't have this (404): the photo is then simply fetched on tap.
    static func downloadPhoto(_ id: String) async throws -> Data {
        var req = try request(url("photos/\(id)"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return try await fetch(req)
    }

    /// Opens a photo already downloaded: the server tells the sender and deletes it, without
    /// sending it again. An older server ignores `mark_only` and sends it anyway; that's harmless.
    static func markOpened(_ id: String) async throws {
        _ = try await call("photos/\(id)/open", method: "POST", extra: [URLQueryItem(name: "mark_only", value: "true")])
    }

    /// Fetches the photo; the server deletes it in the same call, so this works once.
    static func openPhoto(_ id: String) async throws -> Data {
        var req = try request(url("photos/\(id)/open"))
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return try await fetch(req)
    }

    /// Where the server pushes "new photo" notifications for me. `sandbox` for Xcode (debug) installs.
    static func registerDevice(token: String, sandbox: Bool) async throws {
        struct Body: Encodable { let token: String; let sandbox: Bool }
        var req = try request(url("devices"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(token: token, sandbox: sandbox))
        _ = try await fetch(req)
    }

    /// The /events WebSocket: a "changed" frame whenever the couple's moods or photos change.
    static func eventsRequest() throws -> URLRequest {
        var comps = URLComponents(url: try url("events"), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        return try signed(URLRequest(url: comps.url!))
    }

    /// Joins the couple with the code from setup or a partner's invite, registering this phone's
    /// key. The only request that carries a code; all others are signed.
    /// `join`: the person chose to join with a partner's code, so an unknown code is refused
    /// instead of starting a new couple. Older servers ignore it.
    static func pair(publicKey: Data, join: Bool) async throws {
        struct Body: Encodable { let name: String; let key: String; let join: Bool }
        let code = (sharedDefaults.string(forKey: "code") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var req = URLRequest(url: try url("pair"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(name: name, key: publicKey.base64EncodedString(), join: join))
        try check(try await URLSession.shared.data(for: req))
    }

    // MARK: Linking a device (a Mac) to my phone

    /// A one-time code, good for 10 minutes, that links a new device to this phone.
    static func link() async throws -> String {
        struct Link: Decodable { let code: String }
        return try decoder.decode(Link.self, from: try await call("link", method: "POST")).code
    }

    /// Leaves the sealed provisioning message where the new device is waiting for it.
    static func putProvision(id: String, body: String) async throws {
        var req = try request(url("provision/\(id)"))
        req.httpMethod = "PUT"
        req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        _ = try await fetch(req)
    }

    /// On the new device, unsigned (the server doesn't know it yet): the phone's sealed message,
    /// or nil while it isn't there.
    static func takeProvision(id: String, server: String) async throws -> String? {
        guard let base = URL(string: server.trimmingCharacters(in: .whitespaces)), base.scheme != nil else {
            throw Failure(errorDescription: "That server address doesn't look right.")
        }
        let result = try await URLSession.shared.data(for: URLRequest(url: base.appending(path: "provision/\(id)")))
        if (result.1 as? HTTPURLResponse)?.statusCode == 404 { return nil }
        try check(result)
        return String(data: result.0, encoding: .utf8)
    }

    /// On the new device: joins my phone with the code it sent, under this device's own key.
    static func linkJoin(code: String, publicKey: Data, label: String) async throws -> (name: String, device: UInt32) {
        struct Body: Encodable { let key: String; let label: String }
        struct Joined: Decodable { let name: String; let device: UInt32 }
        var req = URLRequest(url: try url("link/join"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(key: publicKey.base64EncodedString(), label: label))
        let result = try await URLSession.shared.data(for: req)
        try check(result)
        let joined = try decoder.decode(Joined.self, from: result.0)
        return (joined.name, joined.device)
    }

    /// Unlinks one of my linked devices.
    static func unlink(_ device: UInt32) async throws { _ = try await call("linked/\(device)", method: "DELETE") }

    /// A one-time code for my partner's new phone; it replaces their old one. `code` chooses it.
    static func invite(code: String? = nil) async throws -> String {
        struct Invite: Decodable { let code: String }
        let extra = code.map { [URLQueryItem(name: "code", value: $0)] } ?? []
        return try decoder.decode(Invite.self, from: try await call("invite", method: "POST", extra: extra)).code
    }

    /// Deletes what the server keeps about this device: Leave Couple.
    static func leave() async throws { _ = try await call("me", method: "DELETE") }

    /// What a refresh needs, in one request: my inbox, the photo thread (both directions, oldest
    /// first), Play Mood, and how many of my one-time prekeys the server has left.
    struct Sync: Decodable {
        let inbox: [Envelope]
        let thread: [PhotoInfo]
        let play: PlayState
        let prekeys: Int
        /// This device's number, and every device in the couple; an older server sends neither.
        let device: UInt32?
        let devices: [DeviceRef]?
    }

    static func sync() async throws -> Sync { try decoder.decode(Sync.self, from: try await call("sync")) }

    /// Invites the partner, or starts Play Mood if they already invited me.
    static func startPlay() async throws { _ = try await call("play/start", method: "POST") }

    /// Ends Play Mood, or cancels or declines an invitation.
    static func stopPlay() async throws { _ = try await call("play/stop", method: "POST") }

    static func requestSave(_ id: String) async throws { _ = try await call("photos/\(id)/save-request", method: "POST") }

    static func answerSave(_ id: String, allow: Bool) async throws {
        _ = try await call("photos/\(id)/save-answer", method: "POST", extra: [URLQueryItem(name: "allow", value: String(allow))])
    }

    private static func call(_ path: String, method: String = "GET", extra: [URLQueryItem] = []) async throws -> Data {
        var url = try url(path)
        url.append(queryItems: extra)
        var req = try request(url)
        req.httpMethod = method
        return try await fetch(req)
    }

    private static let decoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private static func fetch(_ req: URLRequest) async throws -> Data {
        let result = try await URLSession.shared.data(for: try signed(req))
        try check(result)
        return result.0
    }

    private static var name: String { sharedDefaults.string(forKey: "name") ?? "" }

    private static func url(_ path: String, extra: [URLQueryItem] = []) throws -> URL {
        let server = (sharedDefaults.string(forKey: "server") ?? "").trimmingCharacters(in: .whitespaces)
        guard let base = URL(string: server), base.scheme != nil, !name.isEmpty else {
            throw Failure(errorDescription: "Set the server and your name first.")
        }
        var url = base.appending(path: path)
        if !extra.isEmpty { url.append(queryItems: extra) }
        return url
    }

    private static func request(_ url: URL) -> URLRequest { URLRequest(url: url) }

    /// Signs the method, path and query, the time, and the body's SHA-256 with this phone's key:
    /// the server knows from the signature which of the two of us is asking.
    private static func signed(_ req: URLRequest) throws -> URLRequest {
        var req = req
        guard let url = req.url else { return req }
        let key = try SecureChannel.deviceKey()
        var path = url.path(percentEncoded: true)
        if let query = url.query(percentEncoded: true) { path += "?" + query }
        let time = String(Int(Date.now.timeIntervalSince1970))
        let body = SHA256.hash(data: req.httpBody ?? Data()).map { String(format: "%02x", $0) }.joined()
        let message = "\(req.httpMethod ?? "GET")\n\(path)\n\(time)\n\(body)"
        req.setValue(key.publicKey.rawRepresentation.base64EncodedString(), forHTTPHeaderField: "X-Complice-Key")
        req.setValue(time, forHTTPHeaderField: "X-Complice-Time")
        req.setValue(try key.signature(for: Data(message.utf8)).base64EncodedString(), forHTTPHeaderField: "X-Complice-Signature")
        return req
    }

    private static func check(_ result: (Data, URLResponse)) throws {
        guard let http = result.1 as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw Failure(errorDescription: String(data: result.0, encoding: .utf8) ?? "Server error \(http.statusCode)", status: http.statusCode)
    }
}

/// The code that starts a couple: 16 characters you can read out loud, in groups of four, with no
/// 0/O or 1/I to mix up. It travels as text, or as a `complice://join` link in a QR code that the
/// iPhone's Camera opens in Complice.
enum CoupleCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    static func make() -> String { group(String((0..<16).map { _ in alphabet.randomElement()! })) }

    /// What someone typed or pasted, as the server knows it. Our codes come out uppercase in groups
    /// whatever the spacing; an older code (a UUID) uppercase, and an invite (32 hex) lowercase.
    static func normalize(_ typed: String) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = trimmed.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        if compact.count == 16, compact.allSatisfy(alphabet.contains) { return group(compact) }
        if let uuid = UUID(uuidString: trimmed) { return uuid.uuidString }
        if compact.count == 32, compact.allSatisfy(\.isHexDigit) { return compact.lowercased() }
        return trimmed
    }

    static func link(_ code: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "complice"
        parts.host = "join"
        parts.queryItems = [URLQueryItem(name: "code", value: code)]
        return parts.url!
    }

    static func code(from link: URL) -> String? {
        guard link.scheme == "complice", link.host == "join" else { return nil }
        return URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "code" }?.value.map(normalize)
    }

    private static func group(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { String(s.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }
}
