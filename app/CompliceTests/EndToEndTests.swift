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

    func testReceiptsFromThePartnersPhoneMarkDeliveredSeenAndOpened() async throws {
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()
        let mine = { try XCTUnwrap(SecureChannel.status().messages.first { $0.from == "Bella" }) }

        // Before any receipt, Tom could be on an older build: my copy vanishes from sending, as before.
        try await SecureChannel.sendMessage(ChatMessage(id: "m1", from: "Bella", text: "one", at: .now))
        XCTAssertNotNil(try mine().seenAt)
        be("Tom"); try await SecureChannel.receive()
        be("Bella"); try await SecureChannel.receive()
        XCTAssertTrue(try SecureChannel.status().partnerSendsReceipts)
        XCTAssertNotNil(try mine().deliveredAt, "delivered: Tom's phone decrypted it")
        _ = try SecureChannel.updateMessages(seen: [], playOn: false)

        // Now my copy waits for Tom's phone: sent, then delivered, then seen.
        let m2 = ChatMessage(id: "m2", from: "Bella", text: "two", at: .now)
        try await SecureChannel.sendMessage(m2)
        let two = { try XCTUnwrap(SecureChannel.status().messages.first { $0.id == "m2" }) }
        XCTAssertNil(try two().seenAt, "not vanishing until Tom has seen it")
        XCTAssertNil(try two().deliveredAt)
        be("Tom"); try await SecureChannel.receive()
        be("Bella"); try await SecureChannel.receive()
        XCTAssertNotNil(try two().deliveredAt)
        XCTAssertNil(try two().seenAt)

        // Sent again (as Resend does): Tom's phone shows it once and confirms again.
        try await SecureChannel.resend(m2)
        be("Tom")
        try await SecureChannel.receive()
        XCTAssertEqual(try SecureChannel.status().messages.filter { $0.id == "m2" }.count, 1)
        _ = try SecureChannel.updateMessages(seen: ["m2"], playOn: false)
        try await SecureChannel.sendReceipts()
        be("Bella"); try await SecureChannel.receive()
        XCTAssertNotNil(try two().seenAt, "seen: Tom had it on screen, so its 30 s start here too")

        // A photo: opened only once Tom's phone says so.
        let p1 = UUID().uuidString
        let (sealed, key) = try PhotoCrypto.seal(Data("photo".utf8))
        try await SecureChannel.send(.photoKey(id: p1, key: key))
        try await API.sendPhoto(sealed: sealed, id: p1)
        be("Tom"); try await SecureChannel.receive()
        _ = try await API.openPhoto(p1)
        be("Bella"); try await SecureChannel.receive()
        XCTAssertNil(try SecureChannel.status().photosOpened[p1], "the server knowing isn't enough")
        be("Tom"); try await SecureChannel.photoOpened(p1)
        be("Bella"); try await SecureChannel.receive()
        XCTAssertNotNil(try SecureChannel.status().photosOpened[p1])
    }

    /// A link card's picture travels inside the encrypted message, and the server takes at most
    /// 64 KB: a picture at LinkPreviews' 20 KB budget gets through, the ~58 KB ones of 0.0.82 didn't.
    func testALinkCardWithItsPictureFitsTheServer() async throws {
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()
        let noise = { (count: Int) in Data((0..<count).map { _ in UInt8.random(in: 0...255) }) } // like JPEG: doesn't compress
        let text = "Look https://example.com " + String(repeating: "a", count: 1_000)

        var tooBig = ChatMessage(from: "Bella", text: text, at: .now)
        tooBig.link = LinkPreview(url: "https://example.com", title: "Example", image: noise(58_000))
        do {
            try await SecureChannel.sendMessage(tooBig)
            XCTFail("the server should refuse a message over 64 KB")
        } catch {}

        var fits = ChatMessage(from: "Bella", text: text, at: .now)
        let picture = noise(20_000)
        fits.link = LinkPreview(url: "https://example.com", title: "Example", site: "example.com", image: picture)
        try await SecureChannel.sendMessage(fits)
        be("Tom"); try await SecureChannel.receive()
        let arrived = try XCTUnwrap(SecureChannel.status().messages.first { $0.id == fits.id })
        XCTAssertEqual(arrived.link?.image, picture)
        XCTAssertEqual(arrived.link?.title, "Example")
    }

    func testWhatHasntArrivedCanBeTakenBack() async throws {
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()
        let bellaHas = { (id: String) in try SecureChannel.status().messages.contains { $0.id == id } }

        // Tom's very first message, the one that starts the session, taken back before Bella's phone fetched it.
        be("Tom")
        let first = ChatMessage(id: UUID().uuidString, from: "Tom", text: "oops", at: .now)
        try await SecureChannel.sendMessage(first)
        try await SecureChannel.unsend(first)
        XCTAssertFalse(try SecureChannel.status().messages.contains { $0.id == first.id }, "gone from Tom's phone")
        let second = ChatMessage(id: UUID().uuidString, from: "Tom", text: "hi", at: .now)
        try await SecureChannel.sendMessage(second)
        be("Bella"); try await SecureChannel.receive()
        XCTAssertFalse(try bellaHas(first.id), "never reached Bella")
        XCTAssertTrue(try bellaHas(second.id), "the next message still decrypts")

        // Once her phone has it, it can't be taken back.
        be("Tom")
        do {
            try await SecureChannel.unsend(second)
            XCTFail("a delivered message was taken back")
        } catch let error as API.Failure {
            XCTAssertEqual(error.status, 404)
        }

        // Written offline: it only leaves the outbox.
        let queued = ChatMessage(id: UUID().uuidString, from: "Tom", text: "later", at: .now)
        try SecureChannel.enqueue(queued)
        try await SecureChannel.unsend(queued)
        try await SecureChannel.flushOutbox()
        be("Bella"); try await SecureChannel.receive()
        XCTAssertFalse(try bellaHas(queued.id))

        // A photo, until it's opened: gone from the thread, for Bella too.
        be("Tom")
        let photo = try await SecureChannel.sendPhoto(Data("photo".utf8))
        try await API.unsendPhoto(photo)
        be("Bella")
        let thread = try await API.sync().thread
        XCTAssertFalse(thread.contains { $0.id == photo })
        be("Tom")
        let opened = try await SecureChannel.sendPhoto(Data("photo".utf8))
        be("Bella"); try await SecureChannel.receive(); _ = try await API.openPhoto(opened)
        be("Tom")
        do {
            try await API.unsendPhoto(opened)
            XCTFail("an opened photo was deleted")
        } catch let error as API.Failure {
            XCTAssertEqual(error.status, 404)
        }
    }

    /// Found by the TLA+ models (see /tla).
    func testSendAgainWorksAndDeletedMeansNeverDelivered() async throws {
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()
        let write = { (text: String) in ChatMessage(id: UUID().uuidString, from: "Bella", text: text, at: .now) }
        let tomHas = { (id: String) in try SecureChannel.status().messages.contains { $0.id == id } }

        // Tom's receipt is lost. Sent again, his phone confirms again, though it handled the first copy.
        let first = write("one")
        try await SecureChannel.sendMessage(first)
        be("Tom"); try await SecureChannel.receive(sendingReceipts: false)
        try SecureChannel.conversation.change { $0.unsentReceipts = [] }
        be("Bella"); try await SecureChannel.resend(first)
        be("Tom"); try await SecureChannel.receive()
        XCTAssertEqual(try SecureChannel.status().messages.count, 1)
        be("Bella"); try await SecureChannel.receive()
        XCTAssertNotNil(try SecureChannel.status().messages.first { $0.id == first.id }?.deliveredAt)

        // Tom's phone has fetched it but not said so yet: too late to delete.
        let fetched = write("two")
        try await SecureChannel.sendMessage(fetched)
        be("Tom"); let inbox = try await API.inbox()
        be("Bella")
        do {
            try await SecureChannel.unsend(fetched)
            XCTFail("a message on Tom's phone was taken back")
        } catch let error as API.Failure {
            XCTAssertEqual(error.status, 404)
        }
        be("Tom"); try await SecureChannel.receive(inbox)
        XCTAssertTrue(try tomHas(fetched.id))

        // The server had it but its answer never came, so it waits to go again: deleting it takes the server's copy too.
        be("Bella")
        let cutOff = write("three")
        try await SecureChannel.send(.message(cutOff))
        try SecureChannel.enqueue(cutOff, mayHaveArrived: true)
        try await SecureChannel.unsend(cutOff)
        be("Tom"); try await SecureChannel.receive()
        XCTAssertFalse(try tomHas(cutOff.id))

        // During a flush: one deleted on its way is taken back, and one written meanwhile goes too.
        be("Bella")
        let (gone, late) = (write("four"), write("five"))
        try SecureChannel.enqueue(gone)
        var sends = 0
        SecureChannel.direct = { _, _ in
            sends += 1
            if sends == 2 { // the first is "what's coming", then the message
                try? SecureChannel.conversation.change { $0.outbox?.removeAll { $0.id == gone.id } } // as `unsend` does
                try? SecureChannel.enqueue(late)
            }
            return false
        }
        defer { SecureChannel.direct = nil }
        let tooLate = try await SecureChannel.flushOutbox()
        SecureChannel.direct = nil
        XCTAssertTrue(tooLate.isEmpty)
        XCTAssertEqual(try SecureChannel.status().queued, [], "nothing is left waiting")
        be("Tom"); try await SecureChannel.receive()
        XCTAssertFalse(try tomHas(gone.id))
        XCTAssertTrue(try tomHas(late.id))

        // A photo sent twice, since the first answer was lost, is there once.
        be("Bella")
        let photo = try SecureChannel.SealedPhoto(Data("photo".utf8))
        try await SecureChannel.sendPhoto(photo)
        try await SecureChannel.sendPhoto(photo)
        let thread = try await API.sync().thread
        XCTAssertEqual(thread.filter { $0.id == photo.id }.count, 1)
    }

    func testNearbyPhonesTalkWithoutTheServer() async throws {
        be("Tom"); try await SecureChannel.publishKeys()
        be("Bella"); try await SecureChannel.publishKeys()
        be("Tom"); try await SecureChannel.send(.mood(Mood(from: "Tom", mood: "🥰", note: "", at: .now)))
        be("Bella"); try await SecureChannel.receive()
        let today = try XCTUnwrap(SecureChannel.nearbyToken())
        be("Tom")
        XCTAssertEqual(try SecureChannel.nearbyToken(), today, "both phones advertise the same token")
        XCTAssertNotEqual(try SecureChannel.nearbyToken(now: .now + 86400), today, "and a new one every day")

        // The radio between the two phones: whatever goes on it never reaches the server.
        final class Radio { var air: [(kind: UInt8, body: String)] = [] }
        let radio = Radio()
        SecureChannel.direct = { kind, body in radio.air.append((kind, body)); return true }
        defer { SecureChannel.direct = nil }
        let land = { () async throws -> Bool in
            let frame = radio.air.removeFirst()
            return try await SecureChannel.receiveDirect(Envelope(id: "nearby-" + UUID().uuidString, from: "", at: .now, kind: frame.kind, body: frame.body))
        }

        be("Bella")
        try await SecureChannel.sendMessage(ChatMessage(id: "n1", from: "Bella", text: "no signal here", at: .now))
        XCTAssertEqual(radio.air.count, 1)
        be("Tom")
        let fromServer = try await SecureChannel.receive()
        XCTAssertFalse(fromServer, "the server never had it")
        let landed = try await land()
        XCTAssertTrue(landed)
        XCTAssertEqual(try SecureChannel.status().messages.last?.text, "no signal here")
        XCTAssertEqual(radio.air.count, 1, "Tom's delivered receipt went straight back")
        be("Bella")
        _ = try await land()
        XCTAssertNotNil(try SecureChannel.status().messages.first { $0.id == "n1" }?.deliveredAt)

        // Written with no way to send: they wait on Bella's phone, shown, then go in order once Tom is near.
        radio.air.removeAll()
        try SecureChannel.enqueue(ChatMessage(id: "q1", from: "Bella", text: "first", at: .now))
        try SecureChannel.enqueue(ChatMessage(id: "q2", from: "Bella", text: "second", at: .now + 1))
        XCTAssertEqual(try SecureChannel.status().queued, ["q1", "q2"])
        XCTAssertEqual(try SecureChannel.status().messages.suffix(2).map(\.id), ["q1", "q2"], "shown while they wait")
        try await SecureChannel.flushOutbox()
        XCTAssertEqual(try SecureChannel.status().queued, [])
        XCTAssertEqual(try SecureChannel.status().messages.filter { $0.id.hasPrefix("q") }.count, 2, "each shown once")
        XCTAssertEqual(radio.air.count, 3, "what's coming, then the two messages")
        be("Tom")
        _ = try await land()
        XCTAssertEqual(try SecureChannel.status().catchingUp, 2, "Tom's phone knows two are on their way")
        _ = try await land()
        XCTAssertEqual(try SecureChannel.status().catchingUp, 1)
        _ = try await land()
        XCTAssertEqual(try SecureChannel.status().catchingUp, 0)
        XCTAssertEqual(try SecureChannel.status().messages.suffix(2).map(\.text), ["first", "second"])

        // Seen before the receipts go: one "seen" receipt, which also says delivered.
        radio.air.removeAll()
        be("Bella")
        try await SecureChannel.sendMessage(ChatMessage(id: "s1", from: "Bella", text: "look", at: .now + 2))
        be("Tom")
        let frame = radio.air.removeFirst()
        _ = try await SecureChannel.receiveDirect(Envelope(id: "nearby-s1", from: "", at: .now, kind: frame.kind, body: frame.body), sendingReceipts: false)
        _ = try SecureChannel.updateMessages(seen: ["s1"], playOn: false)
        try await SecureChannel.sendReceipts()
        XCTAssertEqual(radio.air.count, 1, "seen only, not delivered then seen")
        be("Bella")
        _ = try await land()
        let s1 = try XCTUnwrap(SecureChannel.status().messages.first { $0.id == "s1" })
        XCTAssertNotNil(s1.deliveredAt)
        XCTAssertNotNil(s1.seenAt)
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
        XCTAssertNotNil(try SecureChannel.status().messages.first?.deliveredAt, "Tom's phone confirmed my first message")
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
