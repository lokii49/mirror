import XCTest

/// Widget links, audit 2026-12-09: M1 (`mirror://upgrade?tier=deep`), M5 (Monthly Report and Mood
/// Map open their pages on iPhone/iPad), M10 (a widget sheet tapped over an open sheet). M10 did
/// not reproduce on the 14 Pro (iOS 26): SwiftUI shows the widget's sheet once the other closes,
/// so the app sets its flag directly; this test guards that. Synthetic store only (`--perfSeed`).
final class WidgetLinkUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
    }

    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=13", "--forceDisplayMode=classic", "-AppleLanguages", "(en)"] + extra
        app.launch()
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 3) { notNow.tap() }
        return app
    }

    /// Opens a link while the app runs, as a widget tap does (warm).
    @MainActor private func openWarm(_ link: String, in app: XCUIApplication) {
        XCUIDevice.shared.system.open(URL(string: link)!)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = springboard.buttons["Open"]
        if open.waitForExistence(timeout: 2) { open.tap() }
        _ = app.wait(for: .runningForeground, timeout: 10)
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testUpgradeLinkOpensTheTierAsked() throws {
        let app = launch(["--forceTier=free"])
        openWarm("mirror://upgrade?tier=deep", in: app)
        XCTAssertTrue(app.staticTexts["MirrorNotes Deep"].firstMatch.waitForExistence(timeout: 10), "?tier=deep opens Deep")
        shot(app, "upgrade deep")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.staticTexts["MirrorNotes Deep"].firstMatch.waitForNonExistence(timeout: 5))
        openWarm("mirror://upgrade", in: app)
        XCTAssertTrue(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 10), "a Core lock opens Core for Free")
    }

    @MainActor func testMonthlyReportAndMoodMapLinksOpenTheirPages() throws {
        let app = launch()
        openWarm("mirror://mood-timeline", in: app)
        XCTAssertTrue(app.navigationBars["Mood Timeline"].waitForExistence(timeout: 10), "warm Mood Map link")
        shot(app, "mood timeline from link")
        openWarm("mirror://monthly-report", in: app)
        XCTAssertTrue(app.navigationBars["Monthly Report"].waitForExistence(timeout: 10), "warm Monthly Report link")
        app.terminate()
        // Cold launch from the link.
        let cold = XCUIApplication()
        cold.launchArguments = ["--uitesting", "--perfSeed=13", "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        cold.open(URL(string: "mirror://monthly-report")!)
        XCTAssertTrue(cold.navigationBars["Monthly Report"].waitForExistence(timeout: 20), "cold Monthly Report link")
        shot(cold, "monthly report cold")
    }

    /// The Prompt widget tapped while the check-in is up: its Write sheet opens once the check-in closes.
    @MainActor func testPromptWidgetWaitsForAnOpenSheet() throws {
        let app = launch()
        openWarm("mirror://mood-checkin", in: app)
        let notNow = app.buttons["Not now"]
        XCTAssertTrue(notNow.waitForExistence(timeout: 10), "check-in up")
        openWarm("mirror://write?promptIndex=0", in: app)
        XCTAssertTrue(notNow.waitForExistence(timeout: 3), "the check-in is still up")
        notNow.tap()
        // The sheet's editor starts with the first prompt (the Write tab behind it doesn't).
        let seeded = app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "quietly weighing on you")).firstMatch
        let seededValue = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "quietly weighing on you")).firstMatch
        XCTAssertTrue(seededValue.waitForExistence(timeout: 10) || seeded.exists, "the prompt's Write sheet opens after")
        shot(app, "prompt write after check-in")
        // And a later sheet still works: close it, open the paywall.
        app.swipeDown(velocity: .fast)
        let discard = app.buttons["Discard"].firstMatch
        if discard.waitForExistence(timeout: 2) { discard.tap() }
        openWarm("mirror://upgrade", in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'MirrorNotes '")).firstMatch.waitForExistence(timeout: 10),
                      "later sheets aren't blocked")
    }
}
