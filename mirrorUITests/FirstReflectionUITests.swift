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

    /// Leaving Insights while the first reflection is being written used to cancel it, and the
    /// card then said it "didn't finish" (3.1.13 and earlier).
    @MainActor func testLeavingInsightsDoesNotStopTheFirstReflection() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=3", "--freshPerfSeed", "--initialTab=entries",
                               "--forceDisplayMode=classic", "--scratchDraftStorage", "--insightsPaywallDelay=60", "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        let insights = app.buttons["Insights"].firstMatch
        XCTAssertTrue(insights.waitForExistence(timeout: 10))
        insights.tap()
        usleep(300_000)
        app.buttons["Entries"].firstMatch.tap()  // not Write: its keyboard covers the tabs
        sleep(3)
        insights.tap()
        if app.staticTexts["AI model needed"].waitForExistence(timeout: 3) { throw XCTSkip("no on-device model here") }
        let reflection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You wrote")).firstMatch
        let fallback = app.staticTexts["Couldn't confirm this reflection"]
        let failed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "didn't finish")).firstMatch
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline, !reflection.exists, !fallback.exists, !failed.exists { usleep(500_000) }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "back on Insights"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertFalse(failed.exists, "leaving the page must not cancel the reflection")
        XCTAssertTrue(reflection.exists || fallback.exists)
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
        let insightsTab = app.buttons["Insights"].firstMatch   // iPad has its tabs at the top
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
        // Entries already.
        if reflection.exists {
            XCTAssertTrue(paywallOnEntries, "the paywall followed the reflection on Entries")
            XCTAssertFalse(app.buttons["Close"].firstMatch.waitForExistence(timeout: 5), "it shows once")
        } else {
            // The fallback is not a reflection: it must not use up the one showing.
            XCTAssertFalse(paywall.waitForExistence(timeout: 5), "no paywall after a failed reflection")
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
        // Side by side (iPad, an opened iPhone Duo) the card is still on screen; pushed, it isn't.
        if UIDevice.current.userInterfaceIdiom == .pad { XCTAssertTrue(card.exists, "the list is beside the entry") }
        if card.exists, card.isHittable {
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

    /// Writes the third entry of a clean journal and waits for the card on Entries.
    @MainActor private func saveThirdEntry(in app: XCUIApplication) throws {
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
        XCTAssertTrue(app.staticTexts["YOUR FIRST REFLECTION"].waitForExistence(timeout: 90), "Entries shows the first reflection")
    }

    /// Leaving Entries within the 5 s: nothing over Write, and the showing isn't used up.
    @MainActor func testLeavingEntriesForWritePutsThePaywallOff() throws {
        let app = XCUIApplication()
        try saveThirdEntry(in: app)
        app.buttons["Write"].firstMatch.tap()
        let paywall = app.staticTexts["MirrorNotes Core"].firstMatch
        XCTAssertFalse(paywall.waitForExistence(timeout: 12), "no paywall over Write")
        app.terminate()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=2", "--scratchDraftStorage",
                               "--initialTab=entries", "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        app.launch()
        try closePaywall(in: app, name: "paywall on the next visit")
    }

    /// Entries, then Insights before the 5 s are up: one paywall, there, and none back on Entries.
    @MainActor func testGoingToInsightsShowsOnePaywall() throws {
        let app = XCUIApplication()
        try saveThirdEntry(in: app)
        app.buttons["Insights"].firstMatch.tap()
        try closePaywall(in: app, name: "paywall on Insights")
        app.buttons["Entries"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 10), "only once")
        XCTAssertFalse(app.staticTexts["YOUR FIRST REFLECTION"].exists, "read on Insights, so Entries stops offering it")
    }

    /// The search field has the keyboard: the paywall waits for it to go.
    @MainActor func testPaywallWaitsWhileSearching() throws {
        let app = XCUIApplication()
        try saveThirdEntry(in: app)
        app.buttons["Search entries"].firstMatch.tap()
        let field = app.textFields["Search entries..."]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 12), "not over typing")
        XCTAssertTrue(app.staticTexts["YOUR FIRST REFLECTION"].exists, "the card is still there")
        app.buttons["Search entries"].firstMatch.tap()
        try closePaywall(in: app, name: "paywall after searching")
    }

    /// Insights left before the paywall: none elsewhere, and it comes on the way back.
    @MainActor func testLeavingInsightsAndComingBack() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--forceTier=free", "--perfSeed=3", "--freshPerfSeed", "--initialTab=insights",
                               "--insightsPaywallDelay=10", "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        app.launch()
        if app.staticTexts["AI model needed"].waitForExistence(timeout: 5) { throw XCTSkip("no on-device model here") }
        let reflection = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "You wrote")).firstMatch
        XCTAssertTrue(reflection.waitForExistence(timeout: 150))
        app.buttons["Entries"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 14), "leaving stops the wait")
        app.buttons["Insights"].firstMatch.tap()
        try closePaywall(in: app, name: "paywall after coming back")
    }

    /// A paywall the person opened themselves counts: closing it doesn't bring it straight back.
    @MainActor func testAPaywallOpenedByHandIsNotRepeated() throws {
        let app = XCUIApplication()
        try saveThirdEntry(in: app)
        // The same root paywall a locked widget opens.
        XCUIDevice.shared.system.open(URL(string: "mirror://upgrade")!)
        let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if open.waitForExistence(timeout: 2) { open.tap() }
        try closePaywall(in: app, name: "paywall opened by hand")
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.waitForExistence(timeout: 12), "not again")
    }

    /// Undo stays reachable: the paywall waits for the "Moved to Recently Deleted" message.
    @MainActor func testPaywallWaitsForUndo() throws {
        let app = XCUIApplication()
        try saveThirdEntry(in: app)
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Woke up early")).firstMatch.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let undo = app.buttons["trash.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "the Undo message")
        XCTAssertTrue(undo.waitForNonExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.exists, "not before Undo is gone")
        try closePaywall(in: app, name: "paywall after Undo")
    }

    /// What's New is up when the reflection is already there: it goes first, the paywall after it.
    @MainActor func testPaywallWaitsForWhatsNew() throws {
        let app = XCUIApplication()
        try saveThirdEntry(in: app)
        app.terminate()
        app.launchArguments = ["--uitesting", "--testWhatsNew", "-mirror.whatsNew.lastSeenVersion", "3.1.12", "--forceTier=free",
                               "--perfSeed=2", "--scratchDraftStorage", "--initialTab=entries",
                               "--forceDisplayMode=classic", "-AppleLanguages", "(en)"]
        app.launch()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), "What's New opens")
        sleep(10)
        XCTAssertTrue(done.exists, "What's New is still up")
        XCTAssertFalse(app.staticTexts["MirrorNotes Core"].firstMatch.exists, "the paywall waits for it")
        done.tap()
        try closePaywall(in: app, name: "paywall after What's New")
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
