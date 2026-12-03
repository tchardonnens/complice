import XCTest

/// Linking a Mac: what the phone seals opens on the Mac, post-quantum when both can, and the
/// classical seal still works between an older and a newer build.
final class LinkingTests: XCTestCase {
    private let provision = Linking.Provision(name: "Thomas", server: "https://example.com", identity: Data([1, 2, 3]),
                                              partnerName: "Bella", partnerIdentity: Data([4, 5]), verified: true, code: "ABC123")

    func testTheOfferSurvivesItsQRCodeURL() throws {
        let offer = Linking.Waiting().offer
        XCTAssertEqual(Linking.Offer(url: offer.url), offer)
        if #available(iOS 26, macOS 26, *) { XCTAssertEqual(offer.quantumKey?.count, 1216) }
    }

    func testAnOfferFromAnOlderMacHasNoQuantumKey() throws {
        let offer = Linking.Waiting().offer
        let older = try XCTUnwrap(Linking.Offer(url: Linking.Offer(id: offer.id, publicKey: offer.publicKey).url))
        XCTAssertNil(older.quantumKey)
    }

    func testThePhoneSealsPostQuantumWhenBothCan() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)))
        let waiting = Linking.Waiting()
        let sealed = try Linking.seal(provision, to: waiting.offer)
        XCTAssertNotNil(sealed.encapsulated)
        XCTAssertEqual(try waiting.open(sealed).code, "ABC123")
        // An older Mac app's decoder ignores the new key, and the old fields still decode.
        XCTAssertNoThrow(try JSONDecoder().decode(OldSealed.self, from: JSONEncoder().encode(sealed)))
    }

    func testAnOlderPhoneSealsClassicallyAndTheNewMacOpensIt() throws {
        let waiting = Linking.Waiting()
        let sealed = try Linking.seal(provision, to: waiting.offer.publicKey)
        XCTAssertNil(sealed.encapsulated)
        XCTAssertEqual(try waiting.open(sealed).name, "Thomas")
    }

    func testANewPhoneSealsClassicallyToAnOlderMac() throws {
        let waiting = Linking.Waiting()
        let sealed = try Linking.seal(provision, to: Linking.Offer(id: waiting.offer.id, publicKey: waiting.offer.publicKey))
        XCTAssertNil(sealed.encapsulated)
        XCTAssertEqual(try Linking.open(sealed, with: waiting.key).partnerName, "Bella")
    }

    func testTheSealIsBoundToItsLink() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)))
        let waiting = Linking.Waiting()
        let sealed = try Linking.seal(provision, to: waiting.offer)
        let other = Linking.Waiting()
        XCTAssertThrowsError(try other.open(sealed))
    }

    /// `Linking.Sealed` as 0.0.83 and earlier decode it.
    private struct OldSealed: Decodable { let ephemeral: Data; let box: Data }
}
