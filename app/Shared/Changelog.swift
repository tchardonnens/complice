import Foundation

/// One version of Complice, as Settings › What's New lists it.
struct Release: Identifiable {
    var id: String { version }
    /// Semantic version: major.minor.patch. The newest entry is the app's version (MARKETING_VERSION).
    let version: String
    let date: String
    let notes: [String]
}

/// Newest first. A release adds its entry here and bumps MARKETING_VERSION in project.yml to match;
/// ChangelogTests fails the build's tests when they differ.
let changelog: [Release] = [
    Release(version: "1.4.0", date: "2026-11-27", notes: [
        "Delivered, Seen and Opened now come from your partner's phone, end to end, not from the server.",
        "A message that hasn't reached their phone after a minute says so, with Resend.",
        "Your copy of a message now vanishes 30 seconds after your partner sees it.",
        "No internet? When your partner's phone is nearby, Complice offers to send messages straight to it.",
        "What's New, in Settings.",
    ]),
    Release(version: "1.3.0", date: "2026-11-27", notes: [
        "Messages and photos dissolve as they vanish.",
        "A banner for Play Mood invitations, and a look of its own while it's on.",
        "In Play Mood, the newest photo fills the conversation's background.",
        "Photos load ahead of time, so they open at once.",
        "Everything you do shows at once; if it doesn't go through, the banner says so, with Retry.",
        "No push notifications while the app is open.",
    ]),
    Release(version: "1.2.0", date: "2026-11-27", notes: [
        "Each phone pairs once, then signs everything it sends with its own key.",
        "Invite a replacement phone from Settings.",
        "Liquid Glass message field and buttons.",
    ]),
    Release(version: "1.1.0", date: "2026-11-26", notes: [
        "Messages, end-to-end encrypted, that vanish 30 seconds after they're seen.",
        "End-to-end encryption with the Signal Protocol, and safety numbers to verify.",
        "Play Mood: view photos again, and save them when the sender allows.",
        "Share any emoji with any text as your mood.",
    ]),
    Release(version: "1.0.0", date: "2026-11-25", notes: [
        "Share your mood with your partner, on the app and the widget.",
        "View-once photos, including from the Hidden album through the share sheet.",
        "Push notifications for new and opened photos.",
    ]),
]
