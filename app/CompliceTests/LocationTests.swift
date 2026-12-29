import XCTest

/// A location is a chat message with `location`; a live one moves by `Payload.location`. Older builds
/// show the message's text and drop the moves, and nothing breaks.
final class LocationTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testALocationTravelsAndOlderBuildsSeeTextWithAMapsLink() throws {
        let place = Location(latitude: 48.8584, longitude: 2.2945, name: "Eiffel Tower", address: "Paris")
        let message = ChatMessage(id: "m1", from: "Tom", text: place.fallback(), at: t0, location: place)
        let json = try JSONEncoder().encode(Payload.message(message))

        struct OlderPayload: Decodable {
            let message: Wrapped
            struct Wrapped: Decodable { let _0: Older }
            struct Older: Decodable { let text: String }
        }
        let text = try JSONDecoder().decode(OlderPayload.self, from: json).message._0.text
        XCTAssertTrue(text.hasPrefix("📍 Eiffel Tower, Paris: https://maps.apple.com/?ll=48.858400,2.294500"), text)

        guard case .message(let back) = try JSONDecoder().decode(Payload.self, from: json) else { return XCTFail("not a message") }
        XCTAssertEqual(back.location, place)
        XCTAssertEqual(back.summary, "Eiffel Tower")
    }

    func testAMessageWithoutLocationHasNone() throws {
        let json = #"{"id":"m1","from":"Tom","text":"hi","at":0,"play":false}"#
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8)).location)
    }

    func testALiveLocationStaysWhileLiveThenVanishes30SecondsAfter() {
        var state = Conversation()
        let live = Location(latitude: 1, longitude: 2, at: t0, liveUntil: t0 + 3600)
        state.addMessage(ChatMessage(id: "live", from: "Tom", text: "", at: t0, location: live))
        state.addMessage(ChatMessage(id: "plain", from: "Tom", text: "hi", at: t0))
        let ids = { (state.messages ?? []).map(\.id) }

        state.updateMessages(seen: ["live", "plain"], playOn: false, now: t0)
        state.updateMessages(seen: [], playOn: false, now: t0 + 600)
        XCTAssertEqual(ids(), ["live"], "seen, the plain one goes; the live one stays while it's live")

        state.updateMessages(seen: [], playOn: false, now: t0 + 3600 + 29)
        XCTAssertEqual(ids(), ["live"])
        state.updateMessages(seen: [], playOn: false, now: t0 + 3600 + 30)
        XCTAssertEqual(ids(), [], "30 s after it ended")
    }

    func testStoppingEarlyEndsItAndAnOlderMoveDoesNotUndoIt() {
        var state = Conversation()
        let start = Location(latitude: 1, longitude: 2, at: t0, liveUntil: t0 + 3600)
        state.addMessage(ChatMessage(id: "live", from: "Tom", text: "", at: t0, location: start))

        var moved = start
        moved.latitude = 1.001
        moved.at = t0 + 60
        state.move("live", to: moved)
        XCTAssertEqual(state.messages?.first?.location?.latitude, 1.001)

        var stopped = moved
        stopped.stoppedAt = t0 + 120
        state.move("live", to: stopped)
        state.move("live", to: start) // a late, older position
        let location = state.messages?.first?.location
        XCTAssertEqual(location?.latitude, 1.001, "the newest position stays")
        XCTAssertEqual(location?.liveEnds, t0 + 120, "the stop stays")
        XCTAssertFalse(location?.isSharing(at: t0 + 121) ?? true)
        XCTAssertEqual(location?.title(from: "Tom", mine: false, now: t0 + 121), "Live location ended")

        state.updateMessages(seen: ["live"], playOn: false, now: t0 + 130)
        state.updateMessages(seen: [], playOn: false, now: t0 + 160)
        XCTAssertEqual(state.messages ?? [], [], "seen after it was stopped: 30 s from being seen")
    }

    func testMovesTravelAsTheirOwnPayloadAndReplaceOnTheServer() throws {
        let move = Payload.location(id: "m1", location: Location(latitude: 1, longitude: 2, at: t0, liveUntil: t0 + 60))
        XCTAssertEqual(move.replaces, "location-m1")
        let stop = Location(latitude: 1, longitude: 2, at: t0, liveUntil: t0 + 60, stoppedAt: t0 + 30)
        XCTAssertNil(Payload.location(id: "m1", location: stop).replaces, "a late position mustn't take the stop's place")
        guard case .locatedElsewhere(let id, _) = move.forMyOtherDevices else { return XCTFail("my Mac should follow") }
        XCTAssertEqual(id, "m1")
        XCTAssertFalse(move.isBetweenMyDevices)
        XCTAssertNil(Payload.reaction(id: "m1", emoji: "❤️").replaces)
    }
}
