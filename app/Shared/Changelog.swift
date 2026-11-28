import Foundation

/// One version of Complice, as Settings › What's New lists it.
struct Release: Identifiable {
    var id: String { version }
    /// Semantic version: major.minor.patch. The newest entry is the app's version (MARKETING_VERSION).
    let version: String
    let date: String
    let notes: [String]
}

/// Newest first, one patch per change until 0.1.0. A release adds its entry here and bumps MARKETING_VERSION in project.yml to match;
/// ChangelogTests fails the build's tests when they differ.
let changelog: [Release] = [
    Release(version: "0.0.64", date: "2026-11-28", notes: ["Play Mood looks cleaner: no more pink wash over the chat; \"Play Mood\" shows under your partner's name, and the buttons turn pink."]),
    Release(version: "0.0.63", date: "2026-11-28", notes: ["Chat looks more like Messages: your partner's name at the top, one ＋ button for Camera or Photo Library, and Camera and Send inside the message field."]),
    Release(version: "0.0.62", date: "2026-11-28", notes: ["Dark mode: the switches in Settings show green when on, and the Share button on Mood shows its text.", "Settings: Verified sits right beside its shield."]),
    Release(version: "0.0.61", date: "2026-11-28", notes: ["Screen Lock opens the conversation the moment Face ID recognizes you, with no fade."]),
    Release(version: "0.0.60", date: "2026-11-28", notes: ["The arrow down to the newest message is gone from the conversation."]),
    Release(version: "0.0.59", date: "2026-11-28", notes: ["Server: deploys run on the server's own machine, from a one-time setup script."]),
    Release(version: "0.0.58", date: "2026-11-28", notes: ["Server: new versions are built and rolled out by themselves once they reach main, with no Mac needed."]),
    Release(version: "0.0.57", date: "2026-11-28", notes: ["Choose the app icon in Settings › App Icon: the two hearts in Classic, Paper, Play Mood, Sunset, Midnight or Ruby."]),
    Release(version: "0.0.56", date: "2026-11-28", notes: ["React to a message: touch and hold it and pick an emoji, or double-tap it for a ❤️. The same emoji again takes it back. Your partner needs this version to see reactions.", "Screen Lock in Settings › Privacy: Complice asks for Face ID or your passcode when it opens, right away or after a while away.", "The app switcher no longer shows the conversation."]),
    Release(version: "0.0.55", date: "2026-11-28", notes: ["See when your partner is typing: three dots on their side of the conversation, gone when their message arrives. Only the fact that someone is typing is shared, never what they type.", "Send and Camera swap with a livelier spring, and a quiet sound plays as a message leaves. Turn the sound off in Settings.", "Photos: pinch or double-tap to zoom in, drag down to close. Leaving the app closes the photo.", "Server: passes typing on between the two open apps, without storing it."]),
    Release(version: "0.0.54", date: "2026-11-28", notes: ["Swipe a message right to reply to it. Your reply shows the message it answers; tap that to jump back to it. Once the original disappears, the reply says so.", "Swipe a message left to see when it was sent, delivered and seen, and when it disappears.", "Reply and Info are also in a message's menu: touch and hold it."]),
    Release(version: "0.0.53", date: "2026-11-28", notes: ["Messages sent close together sit together, with the time once under the last of them.", "A seen message shows a small ring beside it that runs down to when it disappears.", "One to five emoji on their own show large, without a bubble.", "Scrolled up to read? New messages no longer pull you down. A button takes you to the newest and counts what's new."]),
    Release(version: "0.0.52", date: "2026-11-27", notes: ["The keyboard stays put when a message or a read receipt arrives. While the chat catches up, you can keep typing; only Send waits."]),
    Release(version: "0.0.51", date: "2026-11-27", notes: ["Changed your mind? Touch and hold a message that hasn't reached your partner's phone, or a photo they haven't opened, and choose Delete. It's gone for both of you.", "Server: a message or an unopened photo can be taken back by the person who sent it."]),
    Release(version: "0.0.50", date: "2026-11-27", notes: ["A photo you sent shows as opened once your partner opened it, even if their phone's confirmation never arrived."]),
    Release(version: "0.0.49", date: "2026-11-27", notes: ["Sending a message keeps the keyboard open, instead of closing it and opening it again."]),
    Release(version: "0.0.48", date: "2026-11-27", notes: ["Mood: the emoji circle opens the emoji keyboard straight away, and picking one moves on to the note.", "Mood: a clear Share button that says which emoji it shares; Return on the note shares too.", "The keyboard closes again: drag the conversation down or tap it, and in Mood scroll or tap Done."]),
    Release(version: "0.0.47", date: "2026-11-27", notes: ["With the chat open, a message you see sends one receipt instead of two.", "With no internet, Complice looks for your partner's phone nearby for two minutes, then stops to save battery. Retry, or reopening the app, looks again."]),
    Release(version: "0.0.46", date: "2026-11-27", notes: ["Uses less battery: the conversation is saved only when something changed, in a file of its own, and the chat does nothing while nothing changes.", "Play Mood photos you've opened aren't downloaded again each time you scroll back to them.", "One request to the server per refresh instead of five, and a phone isn't refreshed by its own changes."]),
    Release(version: "0.0.45", date: "2026-11-27", notes: ["Messages written with no internet wait on your phone and go by themselves, straight to your partner's phone once it's connected nearby, or through the server when the internet is back.", "While messages that waited are still arriving, the conversation says it's catching up, and the message field waits for them."]),
    Release(version: "0.0.44", date: "2026-11-27", notes: ["Instructions for coding agents: every change adds an entry here."]),
    Release(version: "0.0.43", date: "2026-11-27", notes: ["Version numbers, and this list in Settings › What's New."]),
    Release(version: "0.0.42", date: "2026-11-27", notes: ["No internet? When your partner's phone is nearby, Complice offers to send messages straight to it."]),
    Release(version: "0.0.41", date: "2026-11-27", notes: ["Delivered, Seen and Opened now come from your partner's phone, end to end, not from the server.", "A message that hasn't reached their phone after a minute says so, with Resend.", "Your copy of a message vanishes 30 seconds after your partner sees it."]),
    Release(version: "0.0.40", date: "2026-11-27", notes: ["Server: usage and health dashboard."]),
    Release(version: "0.0.39", date: "2026-11-27", notes: ["Everything you do shows at once; if it doesn't go through, the banner says so, with Retry."]),
    Release(version: "0.0.38", date: "2026-11-27", notes: ["No notifications while the app is open."]),
    Release(version: "0.0.37", date: "2026-11-27", notes: ["New photos load ahead of time, still encrypted, so they open instantly."]),
    Release(version: "0.0.36", date: "2026-11-27", notes: ["Photos open at once and load while the viewer slides up."]),
    Release(version: "0.0.35", date: "2026-11-27", notes: ["In Play Mood, the newest photo fills the conversation's background."]),
    Release(version: "0.0.34", date: "2026-11-27", notes: ["A sent message flies from the field into the conversation."]),
    Release(version: "0.0.33", date: "2026-11-27", notes: ["Connection problems show just above the message field, with Retry."]),
    Release(version: "0.0.32", date: "2026-11-27", notes: ["A banner for Play Mood invitations, and a look of its own while it's on."]),
    Release(version: "0.0.31", date: "2026-11-27", notes: ["Messages and photos dissolve as they vanish."]),
    Release(version: "0.0.30", date: "2026-11-27", notes: ["Each phone pairs once, then signs everything it sends with its own key.", "Invite a replacement phone from Settings."]),
    Release(version: "0.0.29", date: "2026-11-27", notes: ["Server: older builds keep opening photos."]),
    Release(version: "0.0.28", date: "2026-11-27", notes: ["Server: simpler storage; couple codes are kept only as hashes."]),
    Release(version: "0.0.27", date: "2026-11-27", notes: ["Code reorganized; nothing changes in the app."]),
    Release(version: "0.0.26", date: "2026-11-27", notes: ["Liquid Glass message field, gallery and camera buttons."]),
    Release(version: "0.0.25", date: "2026-11-26", notes: ["Softer look: no more thin outlines, a gray fill for your partner's messages and photos."]),
    Release(version: "0.0.24", date: "2026-11-26", notes: ["Messages: end-to-end encrypted text that vanishes 30 seconds after it's seen.", "Photos vanish the same way; Play Mood keeps both until it ends."]),
    Release(version: "0.0.23", date: "2026-11-26", notes: ["The server is reachable from anywhere, with sign-ups closed."]),
    Release(version: "0.0.22", date: "2026-11-26", notes: ["New icons throughout the app."]),
    Release(version: "0.0.21", date: "2026-11-26", notes: ["Rounder tiles, buttons and icons."]),
    Release(version: "0.0.20", date: "2026-11-26", notes: ["Share any emoji with any text as your mood."]),
    Release(version: "0.0.19", date: "2026-11-26", notes: ["Black-and-white look with square photo tiles, a Play Mood menu and the new icon."]),
    Release(version: "0.0.18", date: "2026-11-26", notes: ["End-to-end encryption with the Signal Protocol: the server can't read moods or photos.", "Safety numbers to check you're talking to the right phone."]),
    Release(version: "0.0.17", date: "2026-11-26", notes: ["Chat-style Photos tab and new colors."]),
    Release(version: "0.0.16", date: "2026-11-26", notes: ["If you declined notifications, the app shows how to turn them on in Settings."]),
    Release(version: "0.0.15", date: "2026-11-26", notes: ["Play Mood: view photos again while you both agree, and ask to save them.", "Photos as a conversation.", "What you do shows at once, with animations."]),
    Release(version: "0.0.14", date: "2026-11-25", notes: ["Updates arrive live while the app is open.", "A notification when your photo is opened."]),
    Release(version: "0.0.13", date: "2026-11-25", notes: ["Server: builds on a Mac."]),
    Release(version: "0.0.12", date: "2026-11-25", notes: ["Pokes are now moods, and the whole app follows Apple's design guidelines."]),
    Release(version: "0.0.11", date: "2026-11-25", notes: ["Server: automatic builds."]),
    Release(version: "0.0.10", date: "2026-11-25", notes: ["Send a photo from the Hidden album through the share sheet."]),
    Release(version: "0.0.9", date: "2026-11-25", notes: ["A notification when your partner sends a photo."]),
    Release(version: "0.0.8", date: "2026-11-25", notes: ["Every TestFlight upload gets its own build number."]),
    Release(version: "0.0.7", date: "2026-11-25", notes: ["Photos show Sent or Opened.", "The photo viewer hides the photo from screenshots and recordings.", "The widget shows new photos."]),
    Release(version: "0.0.6", date: "2026-11-25", notes: ["Portrait only, full screen."]),
    Release(version: "0.0.5", date: "2026-11-25", notes: ["App icon, and the first TestFlight build."]),
    Release(version: "0.0.4", date: "2026-11-25", notes: ["Server: waits for its network to be ready when it starts."]),
    Release(version: "0.0.3", date: "2026-11-25", notes: ["View-once photos, including from the Hidden album."]),
    Release(version: "0.0.2", date: "2026-11-25", notes: ["The app talks to the server only over the private network."]),
    Release(version: "0.0.1", date: "2026-11-25", notes: ["First version: send your partner a mood, see theirs on the app and the home screen widget."]),
]
