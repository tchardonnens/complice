import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Compiled into both the app and the widget. Settings live in the App Group so the widget can read them.
let sharedDefaults = UserDefaults(suiteName: "group.com.tchardonnens.complice")!

struct Mood: Codable, Equatable {
    let from: String
    let mood: String
    let note: String
    let at: Date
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

enum API {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func sendMood(_ mood: String, note: String) async throws {
        var req = try request(try url("moods"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["from": name, "mood": mood, "note": note])
        try check(try await URLSession.shared.data(for: req))
    }

    /// The partner's latest mood, nil if they haven't shared one yet.
    static func partnerMood() async throws -> Mood? {
        try decoder.decode(Mood?.self, from: try await fetch(request(url("moods", me: true))))
    }

    static func sendPhoto(jpeg: Data) async throws {
        var req = try request(url("photos", from: true))
        req.httpMethod = "POST"
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpeg
        _ = try await fetch(req)
    }

    /// Photos from the partner not opened yet.
    static func pendingPhotos() async throws -> [PhotoInfo] {
        try decoder.decode([PhotoInfo].self, from: try await fetch(request(url("photos", me: true))))
    }

    /// Photos I sent, newest first; `openedAt` is set once my partner has viewed one.
    static func sentPhotos() async throws -> [PhotoInfo] {
        try decoder.decode([PhotoInfo].self, from: try await fetch(request(url("photos/sent", me: true))))
    }

    /// Fetches the photo; the server deletes it in the same call, so this works once.
    static func openPhoto(_ id: String) async throws -> Data {
        var req = try request(url("photos/\(id)/open", me: true))
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return try await fetch(req)
    }

    /// Where the server pushes "new photo" notifications for me. `sandbox` for Xcode (debug) installs.
    static func registerDevice(token: String, sandbox: Bool) async throws {
        struct Body: Encodable { let name: String; let token: String; let sandbox: Bool }
        var req = try request(url("devices"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(Body(name: name, token: token, sandbox: sandbox))
        _ = try await fetch(req)
    }

    /// The /events WebSocket: a "changed" frame whenever the couple's moods or photos change.
    static func eventsRequest() throws -> URLRequest {
        var comps = URLComponents(url: try url("events", me: true), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        return try request(comps.url!)
    }

    /// Both directions, oldest first.
    static func thread() async throws -> [PhotoInfo] {
        try decoder.decode([PhotoInfo].self, from: try await call("photos/thread"))
    }

    static func play() async throws -> PlayState {
        try decoder.decode(PlayState.self, from: try await call("play"))
    }

    /// Invites the partner, or starts Play Mood if they already invited me.
    static func startPlay() async throws { _ = try await call("play/start", method: "POST") }

    /// Ends Play Mood, or cancels or declines an invitation.
    static func stopPlay() async throws { _ = try await call("play/stop", method: "POST") }

    static func requestSave(_ id: String) async throws { _ = try await call("photos/\(id)/save-request", method: "POST") }

    static func answerSave(_ id: String, allow: Bool) async throws {
        _ = try await call("photos/\(id)/save-answer", method: "POST", extra: [URLQueryItem(name: "allow", value: String(allow))])
    }

    private static func call(_ path: String, method: String = "GET", extra: [URLQueryItem] = []) async throws -> Data {
        var url = try url(path, me: true)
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
        let result = try await URLSession.shared.data(for: req)
        try check(result)
        return result.0
    }

    private static var name: String { sharedDefaults.string(forKey: "name") ?? "" }

    private static func url(_ path: String, me: Bool = false, from: Bool = false) throws -> URL {
        let server = (sharedDefaults.string(forKey: "server") ?? "").trimmingCharacters(in: .whitespaces)
        guard let base = URL(string: server), base.scheme != nil, !name.isEmpty else {
            throw Failure(errorDescription: "Set the server and your name first.")
        }
        var url = base.appending(path: path)
        if me { url.append(queryItems: [URLQueryItem(name: "me", value: name)]) }
        if from { url.append(queryItems: [URLQueryItem(name: "from", value: name)]) }
        return url
    }

    /// The couple code goes in a header so it never lands in URLs or access logs.
    private static func request(_ url: URL) throws -> URLRequest {
        let code = sharedDefaults.string(forKey: "code") ?? ""
        guard code.count >= 16 else { throw Failure(errorDescription: "The couple code needs at least 16 characters.") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
        return req
    }

    private static func check(_ result: (Data, URLResponse)) throws {
        guard let http = result.1 as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw Failure(errorDescription: String(data: result.0, encoding: .utf8) ?? "Server error \(http.statusCode)")
    }
}
