import XCTest

final class BubbleTests: XCTestCase {
    func testOneToFiveEmojiAloneShowLarge() {
        XCTAssertEqual(jumboEmojiCount("❤️"), 1)
        XCTAssertEqual(jumboEmojiCount("🥰 😘"), 2, "spaces between them don't count")
        XCTAssertEqual(jumboEmojiCount("👍🏽👨‍👩‍👧"), 2, "skin tones and families are one emoji each")
        XCTAssertEqual(jumboEmojiCount("😂😂😂😂😂"), 5)
        XCTAssertNil(jumboEmojiCount("😂😂😂😂😂😂"), "six is a normal message")
        XCTAssertNil(jumboEmojiCount("love ❤️"))
        XCTAssertNil(jumboEmojiCount("1"), "a digit isn't an emoji")
        XCTAssertNil(jumboEmojiCount("  "))
        XCTAssertEqual(jumboEmojiScale(1), 3.5)
        XCTAssertEqual(jumboEmojiScale(5), 2.25)
    }

    func testMessagesFromTheSamePersonWithinThreeMinutesGroup() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let t0 = Date(timeIntervalSince1970: 1_000_000) // 12 Jan 1970, 13:46 UTC
        let first = ChatMessage(from: "Tom", text: "hi", at: t0)
        XCTAssertTrue(clusters(first, ChatMessage(from: "Tom", text: "you", at: t0 + 179), calendar: calendar))
        XCTAssertFalse(clusters(first, ChatMessage(from: "Tom", text: "you", at: t0 + 180), calendar: calendar))
        XCTAssertFalse(clusters(first, ChatMessage(from: "Ana", text: "hey", at: t0 + 10), calendar: calendar))
        let lateNight = Date(timeIntervalSince1970: 86_400 * 12 - 60)
        XCTAssertFalse(clusters(ChatMessage(from: "Tom", text: "night", at: lateNight),
                                ChatMessage(from: "Tom", text: "morning", at: lateNight + 90), calendar: calendar),
                       "a new day starts a new group")
    }
}

final class ReplyTests: XCTestCase {
    func testAReplyCarriesOnlyTheIdOfWhatItAnswers() throws {
        let reply = ChatMessage(id: "b", from: "Tom", text: "yes!", at: Date(timeIntervalSince1970: 1), replyTo: "a")
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(reply))
        XCTAssertEqual(decoded.replyTo, "a")
        let older = #"{"id":"c","from":"Tom","text":"hi","at":0,"play":false}"#
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: Data(older.utf8)).replyTo,
                     "a message from a phone without replies still reads")
    }
}
