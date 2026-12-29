import XCTest

/// What the TLA+ models (see /tla) found in the conversation's own rules.
final class ReceiptTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testAReceiptThatBeatsMyOwnCopyIsKeptForIt() throws {
        var state = Conversation()
        state.apply(.delivered, ["m1"], now: t0) // their phone answered before the server's answer reached mine
        state.apply(.seen, ["m1"], now: t0 + 1)
        state.sent(ChatMessage(id: "m1", from: "Tom", text: "hi", at: t0), now: t0 + 2)
        let mine = try XCTUnwrap(state.messages?.first)
        XCTAssertEqual(mine.deliveredAt, t0)
        XCTAssertEqual(mine.seenAt, t0 + 1, "so it vanishes on time")

        state.sent(ChatMessage(id: "m2", from: "Tom", text: "again", at: t0), now: t0 + 3)
        XCTAssertNil(state.messages?.first { $0.id == "m2" }?.deliveredAt, "a receipt is only for its own message")
    }

    func testAMessageLeavesTheOutboxAsItIsStored() {
        var state = Conversation()
        state.partnerSendsReceipts = true
        let message = ChatMessage(id: "m1", from: "Tom", text: "hi", at: t0)
        state.outbox = [message]
        state.sent(message, now: t0)
        XCTAssertEqual(state.outbox, [])
        XCTAssertEqual(state.shown.map(\.id), ["m1"])
        XCTAssertNil(state.messages?.first?.seenAt)
    }

    func testAnOlderBuildsConversationStillLoads() throws {
        let old = Data(#"{"messages":[],"received":["a"],"partnerSendsReceipts":true}"#.utf8)
        let state = try JSONDecoder().decode(Conversation.self, from: old)
        XCTAssertNil(state.earlyReceipts)
        XCTAssertNil(state.maybeArrived)
    }
}
