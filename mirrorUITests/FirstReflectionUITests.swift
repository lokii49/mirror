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
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=3", "--freshPerfSeed", "--initialTab=insights",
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
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=2", "--freshPerfSeed", "--initialTab=write",
                               "--scratchDraftStorage", "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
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
        // With notifications allowed, the one-time notice shows as a banner while the person is
        // off Insights. Required only when the run asks for it (`TEST_RUNNER_EXPECT_BANNER=1`,
        // a phone whose copy has permission); the simulator copy has none.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "noticed something in your first entries")).firstMatch
        let expectBanner = ProcessInfo.processInfo.environment["EXPECT_BANNER"] == "1"
        let wait = Date().addingTimeInterval(expectBanner ? 150 : 60)
        var bannerSeen = false
        // Entries shows the reflection too, and the paywall follows it there after a few seconds.
        let paywall = app.staticTexts["MirrorNotes Core"].firstMatch
        while Date() < wait {
            if banner.exists { bannerSeen = true; break }
            if !expectBanner, paywall.exists { break }
            usleep(500_000)
        }
        if bannerSeen {
            let bannerShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            bannerShot.name = "first reflection banner"
            bannerShot.lifetime = .keepAlways
            add(bannerShot)
            sleep(8)   // let it leave before the tab tap
        }
        if expectBanner { XCTAssertTrue(bannerSeen, "the first-reflection banner shows while off Insights") }
        let readyCard = app.staticTexts["YOUR FIRST REFLECTION"]
        let paywallOnEntries = paywall.waitForExistence(timeout: readyCard.exists ? 20 : 1)
        if readyCard.exists { XCTAssertTrue(paywallOnEntries, "the paywall follows the reflection on Entries") }
        if paywallOnEntries {
            let paywallShot = XCTAttachment(screenshot: app.screenshot())
            paywallShot.name = "paywall over Entries"
            paywallShot.lifetime = .keepAlways
            add(paywallShot)
            app.buttons["Close"].firstMatch.tap()
            XCTAssertTrue(paywall.waitForNonExistence(timeout: 5))
        }
        insightsTab.tap()
        if app.staticTexts["AI model needed"].waitForExistence(timeout: 3) { throw XCTSkip("no on-device model here") }
        let reflection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You wrote")).firstMatch
        let fallback = app.staticTexts["Couldn't confirm this reflection"]
        // Already made by the save: opening Insights would start one too, so only a card that is
        // there within a few seconds proves the save did it.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !reflection.exists, !fallback.exists { usleep(250_000) }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "first reflection after third save"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(reflection.exists || fallback.exists, "the third save made the first reflection")
        // The paywall follows the first reflection, once. A real reflection must have shown it on
        // Entries already; only the fallback, which gets no card there, leaves it to Insights.
        if reflection.exists {
            XCTAssertTrue(paywallOnEntries, "the paywall followed the reflection on Entries")
            XCTAssertFalse(app.buttons["Close"].firstMatch.waitForExistence(timeout: 5), "it shows once")
        } else {
            XCTAssertTrue(paywall.waitForExistence(timeout: 10), "the paywall follows it")
        }
    }

    /// Shown over Entries, then the app is opened again with the card still there: not twice.
    @MainActor func testEntriesPaywallShowsOncePerDevice() throws {
        let arguments = ["--uitesting", "--forceTier=free", "--perfSeed=2", "--scratchDraftStorage",
                         "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--freshPerfSeed", "--initialTab=write"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("I finally sent the application today. I feel relieved and a little proud.")
        app.buttons["Save entry"].tap()
        let card = app.staticTexts["YOUR FIRST REFLECTION"]
        if app.staticTexts["Your first reflection is waiting for the download"].waitForExistence(timeout: 3) {
            throw XCTSkip("no on-device model here")
        }
        XCTAssertTrue(card.waitForExistence(timeout: 90), "Entries shows the first reflection")
        try closePaywall(in: app, name: "paywall over Entries, first launch")

        app.terminate()
        app.launchArguments = arguments + ["--initialTab=entries"]
        app.launch()
        XCTAssertTrue(card.waitForExistence(timeout: 20), "the card is still there")
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 12), "once per device")
    }

    /// An entry opened before the paywall is read in peace: pushed over the list on iPhone, beside
    /// it on iPad (3.1.14). The paywall then follows on the list again (iPhone) or on Insights.
    @MainActor func testPaywallWaitsWhileAnEntryIsOpen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=2", "--freshPerfSeed", "--scratchDraftStorage",
                               "--initialTab=write", "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("I finally sent the application today. I feel relieved and a little proud.")
        app.buttons["Save entry"].tap()
        if app.staticTexts["Your first reflection is waiting for the download"].waitForExistence(timeout: 3) {
            throw XCTSkip("no on-device model here")
        }
        let card = app.staticTexts["YOUR FIRST REFLECTION"]
        XCTAssertTrue(card.waitForExistence(timeout: 90), "Entries shows the first reflection")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Woke up early")).firstMatch.tap()
        let paywall = app.staticTexts["MirrorNotes Core"].firstMatch
        XCTAssertFalse(paywall.waitForExistence(timeout: 12), "no paywall over an open entry")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "entry open, no paywall"
        shot.lifetime = .keepAlways
        add(shot)
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(card.exists, "the list is still beside the entry")
            app.buttons["Insights"].firstMatch.tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }
        try closePaywall(in: app, name: "paywall after the entry")
    }

    /// The same on Insights.
    @MainActor func testInsightsPaywallShowsOncePerDevice() throws {
        let arguments = ["--uitesting", "--forceTier=free", "--perfSeed=3", "--initialTab=insights",
                         "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--freshPerfSeed"]
        app.launch()
        if app.staticTexts["AI model needed"].waitForExistence(timeout: 5) { throw XCTSkip("no on-device model here") }
        let reflection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You wrote")).firstMatch
        XCTAssertTrue(reflection.waitForExistence(timeout: 150), "a first reflection is on the card")
        try closePaywall(in: app, name: "paywall over Insights, first launch")

        app.terminate()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(reflection.waitForExistence(timeout: 30), "the saved reflection is still there")
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 10), "once per device")
    }

    @MainActor private func closePaywall(in app: XCUIApplication, name: String) throws {
        let paywall = app.staticTexts["MirrorNotes Core"].firstMatch
        XCTAssertTrue(paywall.waitForExistence(timeout: 20), "the paywall follows the reflection")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(paywall.waitForNonExistence(timeout: 5))
    }
}
