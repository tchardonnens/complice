import XCTest

/// Stickers and GIFs travel inside a chat message, so they must not break a phone on an older build.
final class MediaTests: XCTestCase {
    /// The message as builds before stickers and GIFs knew it.
    private struct OlderMessage: Decodable {
        let id: String
        let from: String
        let text: String
        let at: Date
        var replyTo: String?
    }

    func testAnOlderBuildShowsWhatWasSentAsText() throws {
        let media = Media(kind: Media.gif, id: "media-1", key: Data([1, 2, 3]), width: 480, height: 270)
        let message = ChatMessage(id: "m1", from: "Tom", text: Media.fallback(Media.gif), at: .now, replyTo: "m0", media: media)
        let json = try JSONEncoder().encode(Payload.message(message))

        struct OlderPayload: Decodable {
            let message: Wrapped
            struct Wrapped: Decodable { let _0: OlderMessage }
        }
        let older = try JSONDecoder().decode(OlderPayload.self, from: json).message._0
        XCTAssertEqual(older.text, "Sent you a GIF. Update Complice to see it.")
        XCTAssertEqual(older.replyTo, "m0")

        guard case .message(let back) = try JSONDecoder().decode(Payload.self, from: json) else { return XCTFail("not a message") }
        XCTAssertEqual(back.media, media)
        XCTAssertEqual(back.summary, "GIF")
    }

    func testAMessageFromAnOlderBuildHasNoMedia() throws {
        let json = #"{"id":"m1","from":"Tom","text":"hi","at":0,"play":false}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertNil(message.media)
        XCTAssertEqual(message.summary, "hi")
    }

    func testAKindFromANewerBuildStillDecodes() throws {
        let json = #"{"id":"m1","from":"Tom","text":"Sent you a thing.","at":0,"play":false,"media":{"kind":"hologram","id":"x","key":"AQI="}}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertEqual(message.media?.kind, "hologram")
        XCTAssertNil(message.shownMedia, "drawn as its text")
        XCTAssertEqual(message.summary, "Sent you a thing.")
    }
}
