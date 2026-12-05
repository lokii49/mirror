//
//  mirrorUITestsLaunchTests.swift
//  mirrorUITests
//
//  Created by Lokesh Pudhari on 25/04/26.
//

import XCTest

final class mirrorUITestsLaunchTests: XCTestCase {

    // One launch. `true` repeats the test for every language and appearance the app has, which
    // ran it about 1,460 times over 12 hours on 2026-12-01.
    override class var runsForEachTargetApplicationUIConfiguration: Bool {
        false
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunch() throws {
        let app = XCUIApplication()
        app.launch()

        // Insert steps here to perform after app launch but before taking a screenshot,
        // such as logging into a test account or navigating somewhere in the app
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Launch Screen"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
