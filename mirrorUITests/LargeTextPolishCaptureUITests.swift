import XCTest

/// Captures for the 2026-12-09 polish (UI 1, 6, 12 and Write's "Now"), at accessibility3 and at the
/// default size. Synthetic store demo data (`--seedStoreDemo=en`), no journal text. Read the
/// screenshots from the result bundle; the asserts only catch layouts that clip.
final class LargeTextPolishCaptureUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func launch(_ extra: [String], size: String? = "accessibility3", language: String = "en") -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["--uitesting", "--perfSeed=0", "--seedStoreDemo=\(language)", "--forceDisplayMode=classic",
                    "--forceTier=core", "-AppleLanguages", "(\(language))"]
        if let size { args.append("--dynamicTypeSize=\(size)") }
        app.launchArguments = args + extra
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        return app
    }

    @MainActor func testCalendarMonthAndWeek() throws {
        for (mode, size) in [("Month", "accessibility3"), ("Week", "accessibility3"), ("Month", nil), ("Week", nil)] {
            let app = launch(["--initialTab=entries", "-heatmapMode", mode], size: size)
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
            sleep(2)
            shot(app, "calendar \(mode) \(size ?? "default")")
            app.terminate()
        }
    }

    @MainActor func testSelectionBar() throws {
        let app = launch(["--initialTab=entries"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        let menu = app.buttons["savedViews.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let select = app.buttons["Select Entries"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        sleep(1)
        shot(app, "selection bar none selected")
        // Select one row. At accessibility sizes the calendar fills the screen and the first row
        // sits under the bar, so scroll rows into view first (the first version tapped nothing).
        let bar = app.buttons["Done"].frame
        // The seeded demo's newest entry (StoreDemoSeed, synthetic text).
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'First week leading'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for _ in 0..<8 where !(row.isHittable && row.frame.maxY < bar.minY - 8) { app.swipeUp(velocity: .slow) }
        row.tap()
        sleep(1)
        shot(app, "selection bar one selected")
        XCTAssertTrue(app.buttons["Delete"].isEnabled, "Delete stays disabled: no row was selected")
        // On screen and tappable, not only present: a row too wide runs off the edge.
        let done = app.buttons["Done"]
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(done.exists && done.isHittable && window.contains(done.frame), "Done is off the selection bar")
        for name in ["Move to", "Delete"] {
            let b = app.buttons[name]
            XCTAssertTrue(b.exists && window.contains(b.frame), "\(name) is off the selection bar")
        }
        app.terminate()
    }

    @MainActor func testPaywallLinksScrollAtLargeText() throws {
        let app = launch(["--initialTab=insights", "--openPaywall"])
        sleep(4)
        shot(app, "paywall top")
        let middle = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let upper = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        for _ in 0..<20 { middle.press(forDuration: 0.01, thenDragTo: upper) }
        sleep(1)
        shot(app, "paywall end")
        XCTAssertTrue(app.buttons["Restore Purchases"].exists, "Restore Purchases is missing")
        app.terminate()
    }

    @MainActor func testWriteSaysNow() throws {
        let app = launch(["--initialTab=write"], size: nil)
        sleep(3)
        shot(app, "write new entry")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Now'")).firstMatch.exists
                      || app.buttons.containing(NSPredicate(format: "label CONTAINS 'Now'")).firstMatch.exists,
                      "The new entry's date line doesn't say Now")
        app.terminate()
    }

    /// Write's Cancel (editing a saved entry): with no changes it leaves nothing behind; with a
    /// change, the next Edit offers it back.
    @MainActor func testEditCancelKeepsOnlyRealChanges() throws {
        // --perfSeed turns draft storage off; the scratch store keeps it on, apart from real drafts.
        let app = launch(["--initialTab=entries", "--scratchDraftStorage"], size: nil)
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // An entry row (about 107 pt), not the calendar or a day label.
        let row = app.cells.allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 300 && $0.frame.height > 60 }
        guard let row else { return XCTFail("no entry row") }
        row.tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))

        edit.tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "editing has no Cancel")
        shot(app, "edit with cancel")
        cancel.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "Cancel didn't go back to the entry")
        edit.tap()
        XCTAssertFalse(app.alerts["Restore unsaved changes?"].waitForExistence(timeout: 3),
                       "Cancel with no changes left a draft to restore")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))

        app.typeText(" synthetic edit")
        shot(app, "typed before cancel")
        cancel.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        let restore = app.alerts["Restore unsaved changes?"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5), "Cancel lost the edit")
        shot(app, "restore offered after cancel")
        restore.buttons.element(boundBy: restore.buttons.count - 1).tap()
        app.terminate()
    }

    /// Insights tiles at the default size: a title with its badge should stay on one line
    /// (ViewThatFits measures unscaled widths; the 0.85 step stands in for minimumScaleFactor).
    @MainActor func testInsightsTilesAtDefaultSize() throws {
        for language in ["en", "de"] {
            let app = launch(["--initialTab=insights"], size: nil, language: language)
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
            let middle = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            let upper = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            for _ in 0..<30 { middle.press(forDuration: 0.01, thenDragTo: upper) }
            sleep(1)
            shot(app, "insights tiles default \(language)")
            app.terminate()
        }
    }

    /// Delete Everything's line in Your Data (clearing, cleared) and the done message.
    @MainActor func testCloudWipeLineAndDoneMessage() throws {
        let lines = ["clearing": "iCloud is still being cleared. Keep MirrorNotes open until it's done.",
                     "blocked": "iCloud isn't cleared yet. MirrorNotes will finish when it can reach iCloud.",
                     "cleared": "Deleted from iCloud too."]
        for state in ["clearing", "blocked", "cleared"] {
            let app = launch(["--initialTab=insights", "--openSettings", "--wipeTestShowState=\(state)"], size: nil)
            // The row's label is "Your Data, Export, import, iCloud sync", below the fold.
            let yourData = app.staticTexts["Your Data"].firstMatch
            XCTAssertTrue(yourData.waitForExistence(timeout: 20))
            for _ in 0..<8 where !yourData.isHittable { app.swipeUp() }
            yourData.tap()
            let line = app.staticTexts[lines[state]!].firstMatch
            for _ in 0..<8 where !line.isHittable { app.swipeUp() }
            XCTAssertTrue(line.waitForExistence(timeout: 5))
            shot(app, "your data \(state)")
            app.terminate()
        }
        let app = launch(["--initialTab=insights", "--openSettings", "--wipeTestShowState=done"], size: nil)
        let message = app.staticTexts["Your journal is deleted from iCloud too."].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 20))
        shot(app, "done message over settings")
    }

    /// Audit W8: Delete from an editor opened from the reader leaves both, after the editor's
    /// Undo countdown, instead of popping back to a reader showing the trashed entry.
    @MainActor func testDeleteFromEditorLeavesTheReader() throws {
        let app = launch(["--initialTab=entries", "--scratchDraftStorage"], size: nil)
        // The seeded demo's newest entry (StoreDemoSeed, synthetic text). iPad: a sidebar, no tab bar.
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'First week leading'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        row.tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        // iPad: the reader column's Edit did nothing on iOS 27 until the split view pushed the editor.
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10), "the editor didn't open")
        let more = app.navigationBars.buttons.matching(NSPredicate(format: "label == 'More' OR identifier == 'ellipsis' OR label == 'ellipsis'")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "no More menu in the editor")
        more.tap()
        let delete = app.buttons["Delete entry"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        shot(app, "editor delete countdown")
        // Countdown is 10 s; then the reader and the editor are gone and the list shows.
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["Edit"])
        waitForExpectations(timeout: 25)
        sleep(2)
        shot(app, "after editor delete")
        XCTAssertEqual(app.state, .runningForeground, "the app quit")
        XCTAssertFalse(app.buttons["Edit"].exists, "back on a reader after deleting its entry")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'First week leading'")).firstMatch.exists,
                       "the deleted entry is still listed")
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
