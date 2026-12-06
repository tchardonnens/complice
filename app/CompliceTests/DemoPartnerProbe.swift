import XCTest

/// Plays an App Review phone against a running demo partner (tools/demo-partner.sh): joins with the
/// review code, as a reinstalled phone would, then checks Alex greets, answers and sends a photo when asked, and that leaving deletes the phone.
/// Runs only with COMPLICE_DEMO_CODE and COMPLICE_TEST_SERVER set.
final class DemoPartnerProbe: XCTestCase {
    func testTheDemoPartnerAnswersAReviewPhone() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let code = env["COMPLICE_DEMO_CODE"] else { throw XCTSkip("needs a running demo partner") }
        sharedDefaults.set(env["COMPLICE_TEST_SERVER"], forKey: "server")
        sharedDefaults.set(code, forKey: "code")
        let name = "Reviewer " + UUID().uuidString.prefix(4) // a fresh review phone
        sharedDefaults.set(name, forKey: "name")
        SecureChannel.stateURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        try await SecureChannel.pairIfNeeded(join: true)
        try await SecureChannel.publishKeys()

        let fromAlex = { try SecureChannel.status().messages.filter { $0.from == "Alex" } }
        try await waitFor("a greeting") { try !fromAlex().isEmpty }
        try await SecureChannel.sendMessage(ChatMessage(from: name, text: "hello", at: .now))
        try await waitFor("an answer") { try fromAlex().count >= 2 }

        let ask = ChatMessage(from: name, text: ChatMessage.photoAskText, at: .now, ask: ChatMessage.photoAsk)
        try await SecureChannel.sendMessage(ask)
        var photo: PhotoInfo?
        try await waitFor("a photo") {
            photo = try await API.sync().thread.first { $0.from == "Alex" && $0.at >= ask.at.addingTimeInterval(-1) }
            return photo != nil
        }
        let jpeg = try await SecureChannel.openPhoto(try XCTUnwrap(photo))
        XCTAssertEqual(jpeg.prefix(2), Data([0xFF, 0xD8]), "a JPEG")

        try await API.leave() // as Leave Couple does
        do { _ = try await API.sync(); XCTFail("the server still knows this phone") } catch let error as API.Failure { XCTAssertEqual(error.status, 401) }
    }

    private func waitFor(_ what: String, _ done: () async throws -> Bool) async throws {
        for _ in 0..<20 {
            _ = try await SecureChannel.receive()
            if try await done() { return }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("no \(what) within 20 s")
    }
}
