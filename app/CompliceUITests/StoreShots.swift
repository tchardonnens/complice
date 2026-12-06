import XCTest

/// Drives the real app through a conversation with a demo partner run as Emma (tools/store-shots.sh)
/// and saves the App Store screenshots. Runs only with COMPLICE_SHOTS_DIR, _CODE and _SERVER set.
final class StoreShots: XCTestCase {
    private var app: XCUIApplication!
    private var dir: String!

    @MainActor
    func testStoreShots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["COMPLICE_SHOTS_DIR"], let code = env["COMPLICE_SHOTS_CODE"], let server = env["COMPLICE_SHOTS_SERVER"] else {
            throw XCTSkip("store screenshots only")
        }
        self.dir = dir
        app = XCUIApplication()
        app.launchArguments = ["-name", "Tom", "-code", code, "-server", server, "-setupPending", "NO", "-tab", "1"]
        app.launch()

        let notify = app.buttons["Turn On Notifications"]
        if notify.waitForExistence(timeout: 8) {
            notify.tap()
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
        }
        waitForText("slept", timeout: 40) // Emma's greeting
        pause(2)

        send("Like a baby 😴 dreamt of you")
        waitForText("Missed you")
        send("Dinner tonight? 🍝")
        waitForText("our place")
        hideKeyboard()
        shot("1-chat")

        app.buttons["Send a Photo"].tap()
        let ask = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Ask for a Photo'")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        ask.tap()
        hideKeyboard()
        waitForText("Tap to view") // Emma answers with a photo
        pause(1)
        shot("2-photo")

        hideKeyboard()
        app.tabBars.buttons["Mood"].tap()
        pause(2)
        shot("3-mood")

        app.buttons["Settings"].tap()
        let safety = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Safety Number'")).firstMatch
        XCTAssertTrue(safety.waitForExistence(timeout: 5))
        safety.tap()
        pause(1.5)
        shot("4-safety")
    }

    private func send(_ text: String) {
        // Once it has focus, the field's label is its text, so find it by type.
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText(text)
        app.buttons["Send"].tap()
    }

    private func waitForText(_ part: String, timeout: TimeInterval = 20) {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", part)).firstMatch.waitForExistence(timeout: timeout)
        XCTAssertTrue(found, "no \(part)")
    }

    private func hideKeyboard() {
        // The conversation dismisses the keyboard interactively: drag it down from the middle.
        for _ in 0..<3 where app.keyboards.count > 0 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        pause(1.5)
    }

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(filePath: "\(dir!)/\(name).png"))
    }
}
