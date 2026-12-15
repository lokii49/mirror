import XCTest

/// 3.1.12: a Free user with three readable entries and no reflection yet gets the first one when
/// they open Insights, at any hour. Before, the card read "generates at 8:00 PM" until the
/// reminder time. Needs a model (the simulator on an Apple Intelligence Mac, or a phone with one);
/// skips otherwise. Synthetic store only (`--perfSeed`).
final class FirstReflectionUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
    }

    @MainActor func testFirstReflectionIsMadeWithoutWaitingForTheReminderTime() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=3", "--initialTab=insights",
                               "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }

        if app.staticTexts["AI model needed"].waitForExistence(timeout: 5) {
            throw XCTSkip("no on-device model here")
        }
        let reflection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You wrote")).firstMatch
        let fallback = app.staticTexts["Couldn't confirm this reflection"]
        let waiting = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "generates at")).firstMatch
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline, !reflection.exists, !fallback.exists { usleep(500_000) }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "first reflection"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertFalse(waiting.exists, "the first reflection must not wait for the reminder time")
        XCTAssertTrue(reflection.exists || fallback.exists, "a first reflection (or its honest fallback) is on the card")
    }
}
