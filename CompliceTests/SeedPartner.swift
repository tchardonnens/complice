import UIKit
import XCTest

/// Plays "Bella" for a Simulator app logged in as Tom, to see the real encrypted flow on screen.
/// Runs only with COMPLICE_SEED_CODE set; COMPLICE_SEED_REINSTALL=1 gives Bella a new identity.
final class SeedPartner: XCTestCase {
    func testSeedBellaForSimulatorTom() async throws {
        let env = ProcessInfo.processInfo.environment
        let code = try XCTSkipUnless(env["COMPLICE_SEED_CODE"], "manual seeding only")
        sharedDefaults.set(env["COMPLICE_TEST_SERVER"], forKey: "server")
        sharedDefaults.set(code, forKey: "code")
        sharedDefaults.set("Bella", forKey: "name")
        SecureChannel.stateURL = FileManager.default.temporaryDirectory.appending(path: "bella-seed.json")
        if env["COMPLICE_SEED_REINSTALL"] == "1" { try? FileManager.default.removeItem(at: SecureChannel.stateURL) }

        try await SecureChannel.publishKeys()
        try await SecureChannel.send(.mood(Mood(from: "Bella", mood: "🥰", note: "Encrypted end to end", at: .now)))
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).jpegData(withCompressionQuality: 0.8) { c in
            UIColor.systemIndigo.setFill(); c.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        try await SecureChannel.sendPhoto(photo)
        try await SecureChannel.sendMessage(ChatMessage(from: "Bella", text: "Coffee after work? ☕️", at: .now))
    }
}
private func XCTSkipUnless(_ value: String?, _ message: String) throws -> String {
    guard let value else { throw XCTSkip(message) }
    return value
}
