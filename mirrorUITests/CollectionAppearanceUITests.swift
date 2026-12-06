import XCTest

/// Collection icon and colour (3.1.10, backlog 12): made in the New collection sheet, changed on
/// the collection's page, and drawn on the Entries chip, Organize's tile and Write's label.
/// Synthetic store only (`--perfSeed`); screenshots in light and dark for the design check.
final class CollectionAppearanceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 120
    }

    @MainActor func testCollectionColorDark() throws { try checkCollectionColor(appearance: "dark") }
    @MainActor func testCollectionColorLight() throws { try checkCollectionColor(appearance: "light") }

    @MainActor private func checkCollectionColor(appearance: String) throws {
        let app = XCUIApplication()
        let name = "Trips \(appearance)"
        app.launchArguments = ["--uitesting", "--perfSeed=12", "--initialTab=entries", "--forceDisplayMode=classic",
                               "--forceAppearance=\(appearance)", "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }

        let menu = app.buttons["savedViews.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        app.buttons["Manage collections and views…"].firstMatch.tap()
        // Its own synthetic store (perf-12); clear what an earlier run left.
        XCTAssertTrue(app.navigationBars["Organize"].waitForExistence(timeout: 5))
        let stale = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Trips "))
        for _ in 0..<10 {
            let row = stale.firstMatch
            guard row.waitForExistence(timeout: 1) else { break }
            row.swipeLeft()
            app.buttons["Delete"].firstMatch.tap()
            let confirm = app.buttons["Delete collection"].firstMatch
            if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        }
        let newCollection = app.buttons["New collection…"].firstMatch
        XCTAssertTrue(newCollection.waitForExistence(timeout: 5))
        newCollection.tap()

        // The sheet: name, colour, icon.
        let field = app.textFields["collection.new.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        app.buttons["collection.color.6"].tap()
        let airplane = app.buttons["collection.icon.airplane"]
        if !airplane.isHittable { app.swipeUp() }
        airplane.tap()
        XCTAssertTrue(app.buttons["collection.color.6"].isSelected)
        XCTAssertTrue(airplane.isSelected)
        shot(app, "1 new collection sheet \(appearance)")
        app.buttons["collection.new.create"].tap()

        // Organize: the new row's tile, beside Scratch with no colour.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let scratch = app.buttons["collections.addScratch"]
        if scratch.exists { scratch.tap() }
        shot(app, "2 organize \(appearance)")

        // The collection's page keeps what the sheet picked; a tap there saves at once.
        row.tap()
        let sky = app.buttons["collection.color.6"]
        XCTAssertTrue(sky.waitForExistence(timeout: 5))
        XCTAssertTrue(sky.isSelected)
        shot(app, "3 collection page \(appearance)")
        app.buttons["collection.color.2"].tap()
        XCTAssertTrue(app.buttons["collection.color.2"].isSelected)
        app.buttons["collection.color.6"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        // Entries: the chip unpicked (coloured icon), then picked (colour throughout).
        let chip = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        // Earlier runs' collections stay in the synthetic store and can push the chip off screen.
        let screen = app.windows.firstMatch.frame
        for _ in 0..<4 where chip.frame.maxX > screen.maxX {
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: screen.maxX - 60, dy: chip.frame.midY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -160, dy: 0)))
        }
        shot(app, "4 chips unpicked \(appearance)")
        chip.tap()
        XCTAssertTrue(chip.isSelected)
        shot(app, "5 chip picked \(appearance)")

        // Write: a new entry starts in the collection being viewed, labelled in its colour.
        app.tabBars.buttons["Write"].tap()
        let label = app.buttons["write.collection"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertEqual(label.value as? String, name)
        shot(app, "6 write label \(appearance)")
        app.terminate()
    }

    /// Write's "New collection…" opens the sheet over the keyboard; the draft stays and the
    /// label takes the new collection's colour.
    @MainActor func testNewCollectionFromWriteKeepsDraft() throws {
        let app = XCUIApplication()
        let name = "Trips write"
        app.launchArguments = ["--uitesting", "--perfSeed=12", "--forceDisplayMode=classic", "--scratchDraftStorage",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
        editor.tap()
        editor.typeText("Synthetic draft line.")
        let picker = app.buttons["write.collection"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["New collection…"].firstMatch.tap()
        let field = app.textFields["collection.new.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // The sheet focuses its name field itself.
        field.typeText(name)
        app.buttons["collection.color.3"].tap()
        shot(app, "7 new collection from write")
        app.buttons["collection.new.create"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, name)
        XCTAssertTrue((editor.value as? String ?? "").contains("Synthetic draft line."))
        shot(app, "8 write after create")
        app.terminate()
    }

    /// Long press › Move to › New collection…: the sheet's "Create and move" makes the coloured
    /// collection and moves the entry into it.
    @MainActor func testMoveToNewCollection() throws {
        let app = launchOnEntries()
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "made coffee")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.press(forDuration: 1.2)
        let moveTo = app.buttons["Move to"].firstMatch
        XCTAssertTrue(moveTo.waitForExistence(timeout: 5))
        moveTo.tap()
        app.buttons["New collection…"].firstMatch.tap()
        let name = "Trips moved \(Int.random(in: 100...999))"
        createInSheet(app, name: name, color: 1, confirm: "Create and move")
        showOnly(app, collection: name)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "made coffee")).firstMatch
            .waitForExistence(timeout: 5))
        shot(app, "9 moved into new collection")
        app.terminate()
    }

    /// Select Entries › Move to › New collection… moves every selected entry.
    @MainActor func testSelectionBarNewCollection() throws {
        let app = launchOnEntries()
        let menu = app.buttons["savedViews.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        let select = app.buttons["Select Entries"].firstMatch
        for _ in 0..<3 where !select.exists {
            menu.tap()
            _ = select.waitForExistence(timeout: 3)
        }
        select.tap()
        XCTAssertTrue(app.buttons["Select All"].firstMatch.waitForExistence(timeout: 5))
        // In select mode the whole row is the button that toggles it; its label starts with the day
        // ("6, Sun, …"). The synthetic entries repeat sentences, so pick rows by position.
        let rows = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]+, [A-Za-z]+, .*"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        var picked: [String] = []
        for index in 0..<2 {
            let row = rows.element(boundBy: index)
            picked.append(String(row.label.split(separator: ",").dropFirst(2).joined(separator: ",").prefix(60))
                .trimmingCharacters(in: .whitespaces))
            row.tap()
        }
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 5))
        shot(app, "10a two selected")
        app.buttons["Move to"].firstMatch.tap()
        app.buttons["New collection…"].firstMatch.tap()
        let name = "Trips selected \(Int.random(in: 100...999))"
        createInSheet(app, name: name, color: 5, confirm: "Create and move")
        if app.buttons["Done"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Done"].firstMatch.tap() }
        showOnly(app, collection: name)
        for text in picked {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
                .waitForExistence(timeout: 5), text)
        }
        XCTAssertEqual(rows.count, 2)
        shot(app, "10 selection moved into new collection")
        app.terminate()
    }

    @MainActor private func launchOnEntries() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=12", "--initialTab=entries", "--forceDisplayMode=classic",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        return app
    }

    /// Names the collection, picks a colour, and checks that return only hides the keyboard.
    @MainActor private func createInSheet(_ app: XCUIApplication, name: String, color: Int, confirm: String) {
        let field = app.textFields["collection.new.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText(name + "\n")
        XCTAssertTrue(field.exists, "Return must not create the collection")
        app.buttons["collection.color.\(color)"].tap()
        let create = app.buttons["collection.new.create"]
        XCTAssertEqual(create.label, confirm)
        create.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    /// Picks the collection's chip, scrolling the bar if earlier collections push it off screen.
    @MainActor private func showOnly(_ app: XCUIApplication, collection name: String) {
        let chip = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        let screen = app.windows.firstMatch.frame
        for _ in 0..<6 where chip.frame.maxX > screen.maxX {
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: screen.maxX - 60, dy: chip.frame.midY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -160, dy: 0)))
        }
        chip.tap()
        XCTAssertTrue(chip.isSelected)
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
