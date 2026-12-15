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

    /// The main path: two entries already, the third is written and saved (which lands on
    /// Entries); the reflection is made from that save and is on the card when Insights opens.
    @MainActor func testSavingTheThirdEntryMakesTheFirstReflection() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=2", "--initialTab=write",
                               "--scratchDraftStorage", "--forceDisplayMode=classic", "-AppleLanguages", "(en)",
                               // Once per device: an earlier test on this simulator may have shown it.
                               "-firstReflectionPaywallShown", "NO"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }

        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("I finally sent the application today. I feel relieved and a little proud.")
        let save = app.buttons["Save entry"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        // Stay off Insights while it is made, as a new user would be.
        let insightsTab = app.tabBars.buttons["Insights"]
        XCTAssertTrue(insightsTab.waitForExistence(timeout: 10))
        sleep(60)
        insightsTab.tap()
        if app.staticTexts["AI model needed"].waitForExistence(timeout: 3) { throw XCTSkip("no on-device model here") }
        let reflection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You wrote")).firstMatch
        let fallback = app.staticTexts["Couldn't confirm this reflection"]
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, !reflection.exists, !fallback.exists { usleep(500_000) }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "first reflection after third save"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(reflection.exists || fallback.exists, "the third save made the first reflection")
        // The paywall follows the first reflection.
        XCTAssertTrue(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 10), "the paywall follows it")
    }
}
