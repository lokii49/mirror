import XCTest

/// Delete Everything from the real button, with iCloud, on a device: the confirmation, the alert,
/// Your Data's line and the done message. Only in a copy made by
/// `tools/testing/prepare_wipe_test.py` (its own test container); skipped everywhere else, since it
/// erases the journal of the app it runs.
final class DeleteEverythingDeviceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor func testDeleteEverythingFromTheButton() throws {
        let runner = Bundle.main.bundleIdentifier ?? ""
        try XCTSkipUnless(runner.contains("wipetest"), "Only in a prepare_wipe_test.py copy (test iCloud container).")

        let app = XCUIApplication()
        // No --uitesting: that turns iCloud off. WipeTestProbe seeds 20 synthetic entries once.
        app.launchArguments = ["--forceDisplayMode=classic", "--wipeTestSeed=20", "--wipeTestReport",
                               "--initialTab=insights", "--openSettings"]
        app.launch()
        // Give the seed time to upload, so iCloud has something to clear.
        sleep(45)

        let yourData = app.staticTexts["Your Data"].firstMatch
        XCTAssertTrue(yourData.waitForExistence(timeout: 20))
        for _ in 0..<8 where !yourData.isHittable { app.swipeUp() }
        yourData.tap()

        let delete = app.staticTexts["Delete all data"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        for _ in 0..<8 where !delete.isHittable { app.swipeUp() }
        delete.tap()

        let confirm = app.buttons["Delete Everything"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        shot(app, "1 confirmation")
        confirm.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 20), "No alert within 20 s of Delete Everything")
        shot(app, "2 alert")
        let alertText = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        let note = XCTAttachment(string: alertText)
        note.name = "alert text"
        note.lifetime = .keepAlways
        add(note)
        alert.buttons["OK"].tap()

        sleep(1)
        shot(app, "3 your data after the alert")

        // The done message, or (if it went while the alert was up) Your Data's tick.
        let done = app.staticTexts["Your journal is deleted from iCloud too."].firstMatch
        let tick = app.staticTexts["Deleted from iCloud too."].firstMatch
        let deadline = Date().addingTimeInterval(240)
        var sawDone = false
        while Date() < deadline {
            if done.exists { sawDone = true; shot(app, "4 done message"); break }
            if tick.exists { shot(app, "4 tick without a message"); break }
            sleep(2)
        }
        XCTAssertTrue(sawDone || tick.exists, "iCloud not found clear within 4 minutes")
        sleep(6)
        shot(app, "5 your data at the end")
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
