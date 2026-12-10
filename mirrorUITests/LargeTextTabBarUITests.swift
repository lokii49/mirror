import XCTest

/// UI 11 (audit 2026-12-09, owner picked "content clears the bar"): at accessibility text sizes the
/// floating tab bar must not cover the last thing on Insights or Entries once scrolled to the end.
/// Synthetic store demo data (`--seedStoreDemo=en`), no journal text.
final class LargeTextTabBarUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    @MainActor func testInsightsClearsTabBarAtAccessibility3() throws {
        try check(tab: "insights", name: "insights")
    }

    @MainActor func testEntriesClearsTabBarAtAccessibility3() throws {
        try check(tab: "entries", name: "entries")
    }

    @MainActor private func check(tab: String, name: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--perfSeed=0", "--seedStoreDemo=en", "--initialTab=\(tab)",
                               "--forceDisplayMode=classic", "--forceTier=core", "--dynamicTypeSize=accessibility3",
                               "-AppleLanguages", "(en)"]
        app.launch()
        let dismissCheckIn = app.buttons["Not now"]
        if dismissCheckIn.waitForExistence(timeout: 3) { dismissCheckIn.tap() }
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 20))
        shot(app, "\(name) top")
        // Swipe the screen's middle (the first scroll view can be a horizontal chip row).
        let middle = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let upper = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        for _ in 0..<30 { middle.press(forDuration: 0.01, thenDragTo: upper) }
        sleep(1)
        shot(app, "\(name) end")
        // The lowest hittable text above the bar must end above the bar's top edge.
        let barTop = tabBar.frame.minY
        let texts = app.staticTexts.allElementsBoundByIndex.filter { $0.exists && $0.frame.height > 0 && !$0.frame.isEmpty }
        let inBar = texts.filter { $0.frame.minY < barTop && $0.frame.maxY > barTop + 4 && $0.frame.minY > 80 }
            .filter { !tabBar.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) || $0.frame.maxY > tabBar.frame.maxY }
        XCTAssertTrue(inBar.isEmpty, "\(name): text runs under the tab bar at the end of scrolling: \(inBar.map(\.label).prefix(3))")
        app.terminate()
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
