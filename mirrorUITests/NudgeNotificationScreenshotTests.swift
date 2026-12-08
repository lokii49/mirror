import XCTest

// Captures the daily nudge notification and its expanded MirrorNotificationContentExtension view
// (attachments "01-banner", "02-expanded") so a change to the extension can be checked by eye.
final class NudgeNotificationScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testCaptureExpandedNudge() throws {
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Notification permission") { alert in
            let allow = alert.buttons["Allow"]
            if allow.exists { allow.tap(); return true }
            return false
        }
        app.launchArguments = ["--uitesting", "--scheduleTestNudge"]
        app.launch()
        Thread.sleep(forTimeInterval: 1)
        app.tap() // wakes the interruption monitor if a permission alert is up

        XCUIDevice.shared.press(.home)
        // The test nudge fires 8 s after launch (3 s raced Home and failed about half the runs:
        // the app doesn't show a nudge while it is in front, so it went straight to Notification
        // Center). Look for the banner, then in Notification Center as a fallback.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let nudge = springboard.staticTexts["mirror"].firstMatch
        if !nudge.waitForExistence(timeout: 15) {
            let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.005))
            top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)))
            XCTAssertTrue(nudge.waitForExistence(timeout: 5), "The nudge reached neither a banner nor Notification Center")
        }
        attach(name: "01-banner")

        nudge.press(forDuration: 1.3)
        // The content extension draws a moment after the card opens; its "Write now" button
        // shows it did (an empty card stayed grey here).
        let writeNow = springboard.descendants(matching: .any)["Write now"].firstMatch
        let drawn = writeNow.waitForExistence(timeout: 8)
        Thread.sleep(forTimeInterval: 0.5)
        attach(name: "02-expanded")
        XCTAssertTrue(drawn, "The expanded nudge must show the content extension's Write now button")
    }

    private func attach(name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.lifetime = .keepAlways
        attachment.name = name
        add(attachment)
    }
}
