import XCTest

final class EntrySearchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 90
    }

    @MainActor func testClassicArchiveSearch() throws { try checkSearch(mode: "classic", tab: "Entries") }

    /// Japanese typed without spaces finds its words apart (3.1.10), and the reader highlights
    /// those words. The synthetic Japanese App Store journal on the scratch store; the search
    /// comes in by launch argument, so no Japanese keyboard is needed.
    @MainActor func testJapaneseSearchFindsWordsApart() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=0", "--seedStoreDemo=ja", "--initialTab=entries",
                               "--forceDisplayMode=classic", "--entriesSearch=川沿いランニング", "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        // No entry has 川沿いランニング together; one has 川沿い and ランニング apart.
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "川沿いの道")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Japanese search"
        attachment.lifetime = .keepAlways
        add(attachment)
        row.tap()
        let position = app.descendants(matching: .any)["reader.matchPosition"]
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        let reader = XCTAttachment(screenshot: app.screenshot())
        reader.name = "Japanese search reader"
        reader.lifetime = .keepAlways
        add(reader)
        XCTAssertTrue(position.label.contains("of 2"), position.label)
        app.terminate()
    }

    @MainActor private func checkSearch(mode: String, tab: String) throws {
        let app = XCUIApplication()
        // Separate synthetic store and fixed key; no deletion or real journal access.
        // Start on Entries: Write (the default tab) focuses its editor, and the keyboard covers the tab bar.
        app.launchArguments = ["--uitesting", "--perfSeed=50", "--initialTab=entries", "--forceDisplayMode=\(mode)", "-AppleLanguages", "(en)"]
        app.launch()
        let entriesTab = app.tabBars.buttons[tab]
        XCTAssertTrue(entriesTab.waitForExistence(timeout: 10))
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        entriesTab.tap()
        app.buttons["Search entries"].tap()
        let search = app.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        search.typeText("\"made coffee\" -noodles")
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "made coffee")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        // A word search switches the list to one ranked section.
        let ranked = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "best matches")).firstMatch
        XCTAssertTrue(ranked.waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Archive search \(mode)"
        attachment.lifetime = .keepAlways
        add(attachment)
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "\"made coffee\" -noodles".count))
        search.typeText("has:video")
        let error = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Unsupported filter value")).firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        app.buttons["Search help"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.terminate()
    }
}
