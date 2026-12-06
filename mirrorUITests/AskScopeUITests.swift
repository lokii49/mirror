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

        // The empty collection: the app's own line names it, isn't saved, and one tap asks the
        // whole journal. Earlier runs' saved questions stay in the synthetic store, so count.
        // (Runs before this rule saved such lines; count rather than expect none.)
        let bubbles = app.staticTexts.matching(NSPredicate(format: "label == %@", "How was the dentist?"))
        let missLines = app.staticTexts.matching(NSPredicate(format: "label == %@", "You haven't written about this in Work notes yet."))
        let saved = bubbles.count
        let savedMisses = missLines.count
        _ = missInWorkNotes(app, scope: scope, field: field)
        XCTAssertEqual(missLines.count, savedMisses + 1)
        let allEntries = app.buttons["ask.allEntries"].firstMatch
        XCTAssertTrue(allEntries.waitForExistence(timeout: 5))
        XCTAssertEqual(bubbles.count, saved + 1, "the no-answer shows its question once")
        shot(app, "4 scoped miss \(appearance)")
        allEntries.tap()
        XCTAssertEqual(scope.value as? String, "All entries")
        XCTAssertTrue(allEntries.waitForNonExistence(timeout: 5), "the offer goes once the whole journal is asked")
        let asked = NSPredicate { _, _ in !app.buttons["ask.allEntries"].exists && missLines.count == savedMisses
            && bubbles.count == saved + 1 && field.isEnabled && !app.staticTexts["Searching your journal"].exists }
        wait(for: [XCTNSPredicateExpectation(predicate: asked, object: nil)], timeout: 90)
        shot(app, "5 asked all entries \(appearance)")
        // Only the whole-journal answer was saved: reopening Ask shows no Work notes line.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["ask.scope"].firstMatch.waitForExistence(timeout: 20))
        let afterLaunch = app.staticTexts.matching(NSPredicate(format: "label == %@", "How was the dentist?"))
        XCTAssertTrue(afterLaunch.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(afterLaunch.count, saved + 1)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "You haven't written about this in Work notes yet.")).count, savedMisses)
        app.terminate()
    }

    /// Core shows "N left" in the top bar too: three items on the right, at a large text size. A
    /// no-answer inside a collection doesn't take one of Core's 15. Its own store (perf-14): the
    /// other tests save questions this month.
    @MainActor func testScopeMenuBesideCoreBadgeAtLargeText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=14", "--organizationFixture", "--initialTab=insights", "--openAsk",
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
        let badge = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " left")).firstMatch
        XCTAssertTrue(badge.exists)
        let left = badge.label
        shot(app, "6 core badge large text")
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        _ = missInWorkNotes(app, scope: scope, field: field)
        XCTAssertEqual(badge.label, left, "a no-answer inside a collection is free")
        shot(app, "7 core miss is free")
        app.terminate()
    }

    /// Asks inside the empty "Work notes" and waits for the app's own no-answer line.
    @MainActor private func missInWorkNotes(_ app: XCUIApplication, scope: XCUIElement, field: XCUIElement) -> XCUIElement {
        scope.tap()
        app.buttons["Work notes"].firstMatch.tap()
        XCTAssertEqual(scope.value as? String, "Work notes")
        field.tap()
        field.typeText("How was the dentist?")
        app.buttons["Ask"].firstMatch.tap()
        let miss = app.staticTexts["You haven't written about this in Work notes yet."].firstMatch
        XCTAssertTrue(miss.waitForExistence(timeout: 30))
        return miss
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
