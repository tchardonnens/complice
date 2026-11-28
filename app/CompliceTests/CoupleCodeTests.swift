import XCTest

final class CoupleCodeTests: XCTestCase {
    func testNewCodesReadWell() {
        let code = CoupleCode.make()
        XCTAssertEqual(code.count, 19)
        XCTAssertGreaterThanOrEqual(code.count, 16, "the app and server need at least 16 characters")
        XCTAssertEqual(CoupleCode.normalize(code), code)
        XCTAssertNotEqual(CoupleCode.make(), code)
    }

    func testTypedCodesMatchWhateverTheSpacing() {
        XCTAssertEqual(CoupleCode.normalize(" k7qm 2xpf-9hta wr3d\n"), "K7QM-2XPF-9HTA-WR3D")
        XCTAssertEqual(CoupleCode.normalize("K7QM2XPF9HTAWR3D"), "K7QM-2XPF-9HTA-WR3D")
    }

    func testOlderCodesAndInvitesStayAsTheServerKnowsThem() {
        XCTAssertEqual(CoupleCode.normalize("7871ec6b-6d69-46d1-8bb9-aac0a99d13de"), "7871EC6B-6D69-46D1-8BB9-AAC0A99D13DE")
        XCTAssertEqual(CoupleCode.normalize("0A1B2C3D4E5F60718293A4B5C6D7E8F9"), "0a1b2c3d4e5f60718293a4b5c6d7e8f9")
        XCTAssertEqual(CoupleCode.normalize(" something-else "), "something-else")
    }

    func testTheQRLinkCarriesTheCode() {
        let code = CoupleCode.make()
        XCTAssertEqual(CoupleCode.code(from: CoupleCode.link(code)), code)
        XCTAssertNil(CoupleCode.code(from: URL(string: "https://example.com/join?code=X")!))
    }
}
