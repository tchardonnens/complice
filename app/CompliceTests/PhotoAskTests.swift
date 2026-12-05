import XCTest

/// An ask for a photo is a chat message with `ask`, so older builds show its text and nothing breaks.
final class PhotoAskTests: XCTestCase {
    func testAnAskTravelsAndOlderBuildsSeeItsText() throws {
        let ask = ChatMessage(id: "m1", from: "Tom", text: ChatMessage.photoAskText, at: .now, ask: ChatMessage.photoAsk)
        let json = try JSONEncoder().encode(Payload.message(ask))

        struct OlderPayload: Decodable {
            let message: Wrapped
            struct Wrapped: Decodable { let _0: Older }
            struct Older: Decodable { let text: String }
        }
        XCTAssertEqual(try JSONDecoder().decode(OlderPayload.self, from: json).message._0.text, "📸 Can you send me a photo?")

        guard case .message(let back) = try JSONDecoder().decode(Payload.self, from: json) else { return XCTFail("not a message") }
        XCTAssertTrue(back.asksForPhoto)
        XCTAssertEqual(back.summary, "Asked for a photo")
    }

    func testAMessageWithoutAskIsPlainText() throws {
        let json = #"{"id":"m1","from":"Tom","text":"hi","at":0,"play":false}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertFalse(message.asksForPhoto)
        XCTAssertEqual(message.summary, "hi")
    }

    func testAnAskFromANewerBuildIsShownAsText() throws {
        let json = #"{"id":"m1","from":"Tom","text":"Can you send a video?","at":0,"play":false,"ask":"video"}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(json.utf8))
        XCTAssertFalse(message.asksForPhoto)
        XCTAssertEqual(message.summary, "Can you send a video?")
    }
}
