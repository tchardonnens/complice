import XCTest

/// Tom and Bella, each with their own Signal state, talking through a real Complice server.
/// Run with COMPLICE_TEST_SERVER pointing at a local server (see app/README.md).
final class EndToEndTests: XCTestCase {
    private let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    override func setUp() async throws {
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["COMPLICE_TEST_SERVER"], "set COMPLICE_TEST_SERVER")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sharedDefaults.set(server, forKey: "server")
        sharedDefaults.set("e2e-test-" + UUID().uuidString, forKey: "code")
    }

    /// Makes `name` the current phone: its name in settings and its own Signal state file.
    private func be(_ name: String) {
        sharedDefaults.set(name, forKey: "name")
        SecureChannel.stateURL = dir.appending(path: "\(name).json")
    }

    func testMoodsAndPhotosTravelEndToEndAndAChangedIdentityBlocksUntilAccepted() async throws {
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()

        // A mood, Tom to Bella: the first message runs PQXDH from Bella's published bundle.
        be("Tom")
        try await SecureChannel.send(.mood(Mood(from: "Tom", mood: "🥰", note: "secret note", at: .now)))
        be("Bella")
        let arrived = try await SecureChannel.receive()
        XCTAssertTrue(arrived)
        XCTAssertEqual(try SecureChannel.status().partnerMood?.note, "secret note")
        let again = try await SecureChannel.receive()
        XCTAssertFalse(again, "a second fetch finds nothing new")

        // Messages both ways land in both phones' conversation, in order, each once.
        let hi = ChatMessage(from: "Bella", text: "hi Tom", at: .now)
        try await SecureChannel.sendMessage(hi)
        be("Tom")
        try await SecureChannel.receive()
        try await SecureChannel.sendMessage(ChatMessage(from: "Tom", text: "hi Bella", at: .now, play: true))
        XCTAssertEqual(try SecureChannel.status().messages.map(\.text), ["hi Tom", "hi Bella"])
        be("Bella")
        try await SecureChannel.receive()
        XCTAssertEqual(try SecureChannel.status().messages.map(\.text), ["hi Tom", "hi Bella"])
        XCTAssertEqual(try SecureChannel.status().messages.first?.id, hi.id)
        XCTAssertNotNil(try SecureChannel.status().messages.first?.seenAt, "my own copy starts vanishing when sent")
        XCTAssertNil(try SecureChannel.status().messages.last?.seenAt, "a received message waits until it's shown")
        XCTAssertEqual(try SecureChannel.status().messages.last?.play, true, "the Play Mood flag travels with it")

        // A photo, Bella to Tom: key through the ratchet first, then the sealed bytes.
        let jpeg = Data((0..<5000).map { UInt8($0 % 251) })
        let (sealed, key) = try PhotoCrypto.seal(jpeg)
        let id = UUID().uuidString
        try await SecureChannel.send(.photoKey(id: id, key: key))
        try await API.sendPhoto(sealed: sealed, id: id)

        be("Tom")
        try await SecureChannel.receive()
        let stored = try await API.openPhoto(id)
        XCTAssertNotEqual(stored, jpeg, "the server only ever had ciphertext")
        XCTAssertEqual(stored, sealed)
        XCTAssertEqual(try PhotoCrypto.open(stored, key: XCTUnwrap(try SecureChannel.photoKey(id))), jpeg)

        // Several turns each way through the Double Ratchet.
        for i in 0..<3 {
            be("Tom"); try await SecureChannel.send(.mood(Mood(from: "Tom", mood: "😊", note: "t\(i)", at: .now)))
            be("Bella"); try await SecureChannel.receive()
            XCTAssertEqual(try SecureChannel.status().partnerMood?.note, "t\(i)")
            try await SecureChannel.send(.mood(Mood(from: "Bella", mood: "😴", note: "b\(i)", at: .now)))
            be("Tom"); try await SecureChannel.receive()
            XCTAssertEqual(try SecureChannel.status().partnerMood?.note, "b\(i)")
        }

        // Both phones show the same safety number.
        be("Tom"); let tomSees = try XCTUnwrap(try SecureChannel.safetyNumber())
        be("Bella"); let bellaSees = try XCTUnwrap(try SecureChannel.safetyNumber())
        XCTAssertEqual(tomSees, bellaSees)
        XCTAssertEqual(tomSees.count, 60)

        // Bella reinstalls: a new phone key and a new identity. The setup code is used up, so Tom
        // invites her new phone; his phone refuses the new identity until he accepts it.
        try SecureChannel.reset()
        be("Tom"); let invite = try await API.invite()
        be("Bella"); sharedDefaults.set(invite, forKey: "code")
        try await SecureChannel.publishKeys()
        try await SecureChannel.send(.mood(Mood(from: "Bella", mood: "🤗", note: "new phone", at: .now)))

        be("Tom")
        try await SecureChannel.receive()
        XCTAssertTrue(try SecureChannel.status().identityChanged)
        XCTAssertEqual(try SecureChannel.status().partnerMood?.note, "b2", "nothing from the new identity is trusted yet")
        do {
            try await SecureChannel.send(.mood(Mood(from: "Tom", mood: "🤔", note: "", at: .now)))
            XCTFail("sending to an unaccepted identity must fail")
        } catch ChannelError.identityChanged {}
        XCTAssertNotEqual(try SecureChannel.safetyNumber(), tomSees, "the review screen shows the new number")

        try SecureChannel.acceptNewIdentity()
        try await SecureChannel.receive()
        XCTAssertEqual(try SecureChannel.status().partnerMood?.note, "new phone", "the queued message decrypts once accepted")
        try await SecureChannel.send(.mood(Mood(from: "Tom", mood: "❤️", note: "welcome back", at: .now)))
        be("Bella"); try await SecureChannel.receive()
        XCTAssertEqual(try SecureChannel.status().partnerMood?.note, "welcome back")
    }
}
