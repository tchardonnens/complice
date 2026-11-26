import XCTest

final class VanishTests: XCTestCase {
    func testSeenMessagesVanishAfter30SecondsUnlessPlayMoodKeepsThem() throws {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var state = try CryptoState.generate()
        state.addMessage(ChatMessage(id: "plain", from: "Tom", text: "hi", at: t0))
        state.addMessage(ChatMessage(id: "play", from: "Tom", text: "psst", at: t0, play: true))
        state.addMessage(ChatMessage(id: "unseen", from: "Tom", text: "later", at: t0))
        let ids = { (state.messages ?? []).map(\.id) }

        state.updateMessages(seen: ["plain", "play"], playOn: true, now: t0)
        state.updateMessages(seen: [], playOn: true, now: t0 + 29)
        XCTAssertEqual(ids(), ["plain", "play", "unseen"], "nothing goes before 30 s")

        state.updateMessages(seen: [], playOn: true, now: t0 + 30)
        XCTAssertEqual(ids(), ["play", "unseen"], "a seen message goes at 30 s; Play Mood keeps its own; unseen stays")

        state.updateMessages(seen: [], playOn: true, now: t0 + 3600)
        XCTAssertEqual(ids(), ["play", "unseen"], "Play Mood keeps it as long as it's on")

        state.updateMessages(seen: [], playOn: false, now: t0 + 3601)
        XCTAssertEqual(ids(), ["unseen"], "ending Play Mood removes what was seen during it")

        state.addMessage(ChatMessage(id: "unseen", from: "Tom", text: "later", at: t0))
        XCTAssertEqual(ids(), ["unseen"], "a redelivered message isn't duplicated")
    }

    func testOpenedPhotosFollowTheSameRule() {
        let opened = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(hasVanished(seenAt: nil, play: false, playOn: false, now: opened + 999), "unopened stays")
        XCTAssertFalse(hasVanished(seenAt: opened, play: false, playOn: false, now: opened + 29))
        XCTAssertTrue(hasVanished(seenAt: opened, play: false, playOn: false, now: opened + 30))
        XCTAssertFalse(hasVanished(seenAt: opened, play: true, playOn: true, now: opened + 999))
        XCTAssertTrue(hasVanished(seenAt: opened, play: true, playOn: false, now: opened + 31))
    }
}
