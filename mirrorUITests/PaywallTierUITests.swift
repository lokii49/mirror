import XCTest

/// Audit M1 (2026-12-09): a Deep lock opens the paywall on Deep. It opened on Core, where a Free
/// user could buy the plan that doesn't unlock the feature and use up the group's one trial.
/// Synthetic store only (`--perfSeed`).
final class PaywallTierUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
    }

    @MainActor func testBrainViewDeepLockOpensDeep() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=13", "--initialTab=insights", "--openBrainView",
                               "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }

        let unlock = app.buttons["Unlock with Deep"].firstMatch
        XCTAssertTrue(unlock.waitForExistence(timeout: 20), "Brain View's Deep lock")
        unlock.tap()
        XCTAssertTrue(app.staticTexts["MirrorNotes Deep"].firstMatch.waitForExistence(timeout: 10), "the paywall opens on Deep")
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "paywall from Brain View lock"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
