import XCTest

/// Ask inside one collection (3.1.10, backlog 13): the top-bar menu limits the next question to one
/// collection. Synthetic store only (`--perfSeed` + `--organizationFixture`: "Synthetic trips" holds
/// the 3 newest entries, "Work notes" is empty); screenshots for the design check.
final class AskScopeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
    }

    @MainActor func testScopeMenuDark() throws { try checkScope(appearance: "dark") }
    @MainActor func testScopeMenuLight() throws { try checkScope(appearance: "light") }

    @MainActor private func checkScope(appearance: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=13", "--organizationFixture", "--initialTab=insights", "--openAsk",
                               "--forceDisplayMode=classic", "--forceAppearance=\(appearance)", "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }

        let scope = app.buttons["ask.scope"].firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 20), "Ask's collection menu")
        XCTAssertEqual(scope.value as? String, "All entries")
        shot(app, "1 ask all entries \(appearance)")

        scope.tap()
        let trips = app.buttons["Synthetic trips"].firstMatch
        XCTAssertTrue(trips.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Work notes"].firstMatch.exists)
        shot(app, "2 scope menu open \(appearance)")
        trips.tap()
        XCTAssertEqual(scope.value as? String, "Synthetic trips")
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertEqual(field.placeholderValue, "Ask about Synthetic trips…")
        shot(app, "3 scoped to trips \(appearance)")
        // A collection with entries is searched (not answered as if it were empty).
        let question = "What did I drink before the meeting? (\(appearance))"
        field.tap()
        field.typeText(question)
        app.buttons["Ask"].firstMatch.tap()
        let questionBubble = app.staticTexts.matching(NSPredicate(format: "label == %@", question)).firstMatch
        XCTAssertTrue(questionBubble.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Ask"].firstMatch.waitForExistence(timeout: 5))
        let done = NSPredicate { _, _ in field.isEnabled && (field.value as? String ?? "") != question
            && !app.staticTexts["Looking in Synthetic trips…"].exists }
        wait(for: [XCTNSPredicateExpectation(predicate: done, object: nil)], timeout: 90)
        XCTAssertFalse(app.staticTexts["You haven't written about this in Synthetic trips yet."].exists)
        XCTAssertFalse(app.buttons["ask.allEntries"].exists)
        shot(app, "3b answered in trips \(appearance)")

        // The empty collection: the app's own line names it, and one tap asks the whole journal.
        scope.tap()
        app.buttons["Work notes"].firstMatch.tap()
        XCTAssertEqual(scope.value as? String, "Work notes")
        field.tap()
        field.typeText("How was the dentist?")
        app.buttons["Ask"].firstMatch.tap()
        let miss = app.staticTexts["You haven't written about this in Work notes yet."].firstMatch
        XCTAssertTrue(miss.waitForExistence(timeout: 30))
        let allEntries = app.buttons["ask.allEntries"].firstMatch
        XCTAssertTrue(allEntries.waitForExistence(timeout: 5))
        shot(app, "4 scoped miss \(appearance)")
        // Earlier runs' questions stay in the synthetic store; the re-ask adds one more bubble
        // (the pending one while it runs, then the saved one).
        let bubbles = app.staticTexts.matching(NSPredicate(format: "label == %@", "How was the dentist?"))
        let before = bubbles.count
        allEntries.tap()
        XCTAssertEqual(scope.value as? String, "All entries")
        XCTAssertTrue(allEntries.waitForNonExistence(timeout: 5), "the offer goes once the whole journal is asked")
        let asked = NSPredicate { _, _ in bubbles.count > before }
        wait(for: [XCTNSPredicateExpectation(predicate: asked, object: nil)], timeout: 10)
        shot(app, "5 asked all entries \(appearance)")
        app.terminate()
    }

    /// Core shows "N left" in the top bar too: three items on the right, at a large text size.
    @MainActor func testScopeMenuBesideCoreBadgeAtLargeText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=13", "--organizationFixture", "--initialTab=insights", "--openAsk",
                               "--forceDisplayMode=classic", "--forceTier=core", "--dynamicTypeSize=accessibility2",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        let scope = app.buttons["ask.scope"].firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 20))
        scope.tap()
        app.buttons["Synthetic trips"].firstMatch.tap()
        XCTAssertEqual(scope.value as? String, "Synthetic trips")
        XCTAssertTrue(scope.isHittable)
        XCTAssertTrue(app.buttons["Suggested questions"].firstMatch.isHittable)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " left")).firstMatch.exists)
        shot(app, "6 core badge large text")
        app.terminate()
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
