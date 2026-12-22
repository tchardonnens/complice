import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The partner App Review pairs with: a couple whose other phone is this process. It keeps
// COMPLICE_DEMO_CODE open as an invite (so a reinstalled review phone can join again), accepts each
// new phone's identity, answers messages and photo asks, and opens the photos it gets.
// Run by tools/demo-partner.sh; state lives in COMPLICE_DEMO_DIR.

setvbuf(stdout, nil, _IOLBF, 0)
let env = ProcessInfo.processInfo.environment
guard let reviewCode = env["COMPLICE_DEMO_CODE"], (16...64).contains(reviewCode.count) else {
    FileHandle.standardError.write(Data("set COMPLICE_DEMO_CODE (16-64 characters)\n".utf8))
    exit(2)
}
// COMPLICE_DEMO_NAME, _GREETING and _REPLIES (separated by |) recast it, as for the App Store screenshots.
let me = env["COMPLICE_DEMO_NAME"] ?? "Alex"
let dir = URL(filePath: env["COMPLICE_DEMO_DIR"] ?? NSHomeDirectory() + "/.complice-demo")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
SecureChannel.stateURL = dir.appending(path: "alex.json")
sharedDefaults.set(env["COMPLICE_SERVER"] ?? defaultServer, forKey: "server")
sharedDefaults.set(me, forKey: "name")
if !SecureChannel.isPaired { sharedDefaults.set(UUID().uuidString, forKey: "code") } // a private couple of its own

let greeting = env["COMPLICE_DEMO_GREETING"] ?? "Hi! I'm Alex, the demo partner for App Review 👋 Everything you send me is end-to-end encrypted. Write me anything."
let replies = env["COMPLICE_DEMO_REPLIES"].map { $0.components(separatedBy: "|") } ?? [
    "Hello! 😊 I answer every message.",
    "Try the ＋ button: you can ask me for a photo and I'll send one.",
    "Long-press a message to react or reply 💬",
    "Your mood shows up on my home screen widget. Set one from the top of the chat!",
    "Got it 😊",
    "Sounds good!",
    "❤️",
]

// Kept beside the encryption state, so two demo partners (review, screenshots) never share them.
let notes = UserDefaults(suiteName: dir.appending(path: "notes").path)!

func log(_ text: String) { print(ISO8601DateFormatter().string(from: .now), text) }

var photosSent = 0
func photo() -> Data {
    let (w, h) = (900, 1200)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    // A different sky each time, so two photos in a row don't look the same.
    let palettes: [[CGColor]] = [
        [CGColor(red: 1, green: 0.45, blue: 0.45, alpha: 1), CGColor(red: 0.45, green: 0.35, blue: 0.95, alpha: 1)],
        [CGColor(red: 1, green: 0.75, blue: 0.35, alpha: 1), CGColor(red: 0.95, green: 0.3, blue: 0.55, alpha: 1)],
    ]
    let colors = palettes[photosSent % palettes.count]
    photosSent += 1
    let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.9))
    ctx.fillEllipse(in: CGRect(x: 250, y: 400, width: 400, height: 400))
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return out as Data
}

var answered = Set<String>()
var opened = Set<String>()
var nextReply = 0
var lastInvite = Date.distantPast

@MainActor func tick() async throws {
    try await SecureChannel.publishKeys()
    // The server drops the invite after a day, and once a phone joins with it (lastInvite is reset
    // below then). Each renewal rewrites the server's store, so not every tick.
    if Date.now.timeIntervalSince(lastInvite) > 3600 {
        _ = try await API.invite(code: reviewCode)
        lastInvite = .now
    }
    let sync = try await API.sync()
    _ = try await SecureChannel.receive(sync.inbox)
    if sync.play.state == "requested", sync.play.by != me {
        try await API.startPlay()
        log("joined Play Mood")
    }
    let playing = sync.play.state != "off"
    if try SecureChannel.status().identityChanged {
        try SecureChannel.acceptNewIdentity()
        nextReply = 0
        notes.set(false, forKey: "greeted")
        lastInvite = .distantPast
        log("a new review phone joined")
    }
    // A phone under a new name is a new review phone; one under the same name shows up as an identity change.
    let partner = sync.devices?.first { $0.name != me && $0.device == 1 && $0.ready != false }?.name
    if let partner, partner != notes.string(forKey: "partner") {
        // Trust the new phone from scratch, as a fresh install would, so the next message starts a new session.
        try SecureChannel.withState { store in
            store.state.session = nil
            store.state.sessions = store.state.sessions?.filter { $0.key.hasPrefix(me + ".") }
            store.state.partnerIdentity = nil
            store.state.pendingIdentity = nil
        }
        nextReply = 0
        lastInvite = .distantPast
        log("\(partner) joined")
        notes.set(partner, forKey: "partner")
        notes.set(false, forKey: "greeted")
    }
    if !notes.bool(forKey: "greeted"), partner != nil {
        try await SecureChannel.send(.mood(Mood(from: me, mood: "🥰", note: "Thinking of you", at: .now)))
        try await SecureChannel.sendMessage(ChatMessage(from: me, text: greeting, at: .now))
        notes.set(true, forKey: "greeted")
        log("greeted the review phone")
    }
    let status = try SecureChannel.status()
    let theirs = status.messages.filter { $0.from != me && !answered.contains($0.id) }
    if !theirs.isEmpty {
        _ = try SecureChannel.updateMessages(seen: Set(theirs.map(\.id)), playOn: false)
        try await SecureChannel.sendReceipts()
    }
    for message in theirs {
        answered.insert(message.id)
        if message.asksForPhoto {
            try await SecureChannel.sendPhoto(photo())
            log("sent a photo")
        } else {
            // The tips once, in order, then the last three in turn.
            let text = nextReply < replies.count ? replies[nextReply] : replies[replies.count - 3 + (nextReply - replies.count) % 3]
            nextReply += 1
            try await SecureChannel.sendMessage(ChatMessage(from: me, text: text, at: .now, play: playing))
            log("replied")
        }
    }
    for p in sync.thread where p.from != me && p.openedAt == nil && !opened.contains(p.id) {
        guard (try? await SecureChannel.openPhoto(p)) != nil else { continue }
        try await SecureChannel.photoOpened(p.id)
        opened.insert(p.id)
        log("opened a photo")
    }
}

// What arrived before a restart was answered then.
answered = Set(((try? SecureChannel.status().messages) ?? []).map(\.id))
log("demo partner \(me) on \(sharedDefaults.string(forKey: "server") ?? "")")
while true {
    do { try await tick() } catch { log("error: \(error.localizedDescription)") }
    try await Task.sleep(for: .seconds(3))
}
