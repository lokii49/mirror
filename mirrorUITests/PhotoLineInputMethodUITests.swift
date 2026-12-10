import XCTest
import UIKit

/// Japanese, Chinese and Korean typed right after a photo, with the system's own keyboards
/// (3.1.10 backlog item 4). The unit tests drive `setMarkedText`/`unmarkText` directly; this
/// taps the real keys, so it checks how each keyboard actually composes and commits.
///
/// The app is launched with Korean, Japanese Romaji and Pinyin offered (`keyboards`), so no
/// simulator or phone setup is needed; a keyboard that still isn't there skips its test.
/// Synthetic text only.
final class PhotoLineInputMethodUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private let photo: Character = "\u{FFFC}"

    /// The keyboards the app is offered, passed as a launch argument: the keyboard runs in the
    /// app's process and reads this from its defaults. On a phone under UI testing the Settings
    /// list didn't reach the app (only English and Emoji, no globe); on a simulator it saves a
    /// `defaults write -g AppleKeyboards`.
    private static let keyboards = "(" + ["en_US@sw=QWERTY;hw=Automatic", "ko_KR@sw=Korean;hw=Automatic",
                                          "ja_JP-Romaji@sw=QWERTY-Japanese;hw=Automatic",
                                          "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic", "emoji@sw=Emoji"]
        .map { "\"\($0)\"" }.joined(separator: ", ") + ")"

    /// Write with one picture, the keyboard up. Simulator: a pasted synthetic gradient (it has no
    /// Journaling Suggestions for `--demoSuggestion`). Device: the synthetic run suggestion's map
    /// (a test runner in the background can't write the pasteboard there); it leaves the caret on
    /// the empty line under the map, as the paste does.
    private func launchWithAPhoto() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--clearWriteTestState", "--forceDisplayMode=classic", "--scratchDraftStorage",
                               "-AppleKeyboards", Self.keyboards]
        #if !targetEnvironment(simulator)
        app.launchArguments.append("--demoSuggestion=run")
        #endif
        app.launch()
        addTeardownBlock { @MainActor [weak self] in self?.switchToEnglishKeyboard(in: app) }
        app.tabBars.buttons["Write"].tap()
        let tv = app.textViews.firstMatch
        XCTAssertTrue(tv.waitForExistence(timeout: 5))
        #if targetEnvironment(simulator)
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { ctx in
            UIColor(red: 0.5, green: 0.66, blue: 0.54, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        }
        #endif
        tv.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard up")
        #if targetEnvironment(simulator)
        tv.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3), "Paste in the edit menu")
        paste.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for allow in [app.buttons["Allow Paste"], springboard.buttons["Allow Paste"]] where allow.waitForExistence(timeout: 2) {
            allow.tap()
            break
        }
        #endif
        let photos = expectation(for: NSPredicate { [photo] element, _ in
            ((element as? XCUIElement)?.value as? String)?.contains(photo) == true
        }, evaluatedWith: tv)
        if XCTWaiter().wait(for: [photos], timeout: 10) != .completed {
            attach(app, "no-photo")
            XCTFail("a photo in the editor; value: \(text(tv).debugDescription)")
        }
        Thread.sleep(forTimeInterval: 0.8)
        attach(app, "pasted")
        return (app, tv)
    }

    /// Audit W9: closing the full-screen photo while editing a saved entry kept the reader's
    /// stored text, not the edits (the editor's onAppear ran again and reloaded the entry).
    /// Not reproduced (iOS 27 simulator, 2026-12-10): passes with and without a guard on the
    /// editor's onAppear, so none was added; kept as a regression check.
    @MainActor func testClosingFullscreenPhotoKeepsEdits() throws {
        #if !targetEnvironment(simulator)
        // A phone gets the demo Suggestion's map, which links to Maps: a tap opens the link, not
        // the full-screen photo, and a test runner can't paste a plain picture there.
        throw XCTSkip("Needs an unlinked photo: simulator only")
        #endif
        let (app, tv) = launchWithAPhoto()
        app.typeText("Synthetic first line for the photo test.")
        let save = app.descendants(matching: .any).matching(identifier: "write.save").firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        app.tabBars.buttons["Entries"].tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Synthetic first line'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the saved entry isn't listed")
        row.tap()
        // The simulator's first photo reader can keep the main thread busy for a while.
        let edit = app.buttons.matching(NSPredicate(format: "label == 'Edit'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 30), "no Edit in the reader")
        edit.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        app.typeText(" Edited after saving.")
        let edited = text(editor)
        XCTAssertTrue(edited.contains("Edited after saving."))
        // The picture sits at the top of the entry; a tap on it opens it full screen.
        let photoLine = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 80))
        photoLine.tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the photo didn't open full screen")
        attach(app, "fullscreen photo")
        done.tap()
        Thread.sleep(forTimeInterval: 1.5)
        attach(app, "after closing the photo")
        XCTAssertTrue(text(app.textViews.firstMatch).contains("Edited after saving."),
                      "closing the photo put the stored text back over the edit")
        _ = tv
    }

    private var globe: NSPredicate {
        NSPredicate(format: "label IN %@ OR identifier IN %@", ["Next keyboard", "Next Keyboard"], ["Next keyboard", "Next Keyboard"])
    }

    /// Picks the keyboard `name` from the globe's touch-and-hold list (a tap on a phone only flips
    /// between the last two keyboards used), else taps the globe, until `key`, which only that
    /// keyboard has, is there. List names: English (US), 한국어, 日本語ローマ字, 简体拼音.
    private func switchKeyboard(in app: XCUIApplication, to name: String, untilKey key: String) throws {
        for _ in 0..<6 {
            if app.keyboards.keys[key].exists { return }
            let next = app.descendants(matching: .any).matching(globe).firstMatch
            guard next.exists else { break }
            next.press(forDuration: 1.2)
            let row = app.cells[name].firstMatch
            if row.waitForExistence(timeout: 2) {
                row.tap()
            } else {
                next.tap()
            }
            Thread.sleep(forTimeInterval: 0.6)
            dismissKeyboardTip(in: app)
        }
        if !app.keyboards.keys[key].exists {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "keyboard-tree"
            tree.lifetime = .keepAlways
            add(tree)
            throw XCTSkip("No \(name) keyboard (no \(key) key) here")
        }
    }

    /// The first globe tap on a device shows "Quickly Change Keyboards" over the keys.
    private func dismissKeyboardTip(in app: XCUIApplication) {
        let tip = app.buttons["Continue"].firstMatch
        if tip.waitForExistence(timeout: 1) {
            tip.tap()
            Thread.sleep(forTimeInterval: 0.6)
        }
    }

    /// Leaves English up: the device or simulator keeps the last keyboard used, and later tests'
    /// typed text would otherwise go through Pinyin or Kana. English has a "space" space bar and
    /// no ㅎ key (Korean's says "space" too; Pinyin's 空格, Japanese 空白).
    private func switchToEnglishKeyboard(in app: XCUIApplication) {
        let space = app.keyboards.keys["space"].firstMatch
        let isEnglish = { space.exists && space.label == "space" && !app.keyboards.keys["ㅎ"].exists }
        for _ in 0..<6 where app.keyboards.firstMatch.exists && !isEnglish() {
            let next = app.descendants(matching: .any).matching(globe).firstMatch
            guard next.exists else { return }
            next.press(forDuration: 1.2)
            let row = app.cells["English (US)"].firstMatch
            if row.waitForExistence(timeout: 2) {
                row.tap()
            } else {
                next.tap()
            }
            Thread.sleep(forTimeInterval: 0.6)
            dismissKeyboardTip(in: app)
        }
    }

    private func tapKeys(_ keys: [String], in app: XCUIApplication) {
        for key in keys {
            let element = app.keyboards.keys[key]
            XCTAssertTrue(element.waitForExistence(timeout: 2), "key \(key)")
            element.tap()
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    private func text(_ tv: XCUIElement) -> String { (tv.value as? String) ?? "" }

    /// Puts the caret at the end of the photo's line (the paste leaves it on an empty line under
    /// the picture; Backspace there removes that line).
    private func backspaceOntoLastPhotoLine(_ app: XCUIApplication, _ tv: XCUIElement) {
        if text(tv).last != photo {
            app.keyboards.keys["delete"].tap()
            let caretOnPhotoLine = expectation(for: NSPredicate { [photo] element, _ in
                ((element as? XCUIElement)?.value as? String)?.last == photo
            }, evaluatedWith: tv)
            _ = XCTWaiter().wait(for: [caretOnPhotoLine], timeout: 3)
        }
        XCTAssertEqual(text(tv).last, photo, "caret at the end of the photo's line: \(text(tv).debugDescription)")
    }

    /// After a commit: the typed words are the last line, the line above them the photo alone.
    private func assertWordsUnderTheLastPhoto(_ words: String, _ tv: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let lines = text(tv).components(separatedBy: "\n")
        XCTAssertEqual(lines.last, words, "got \(text(tv).debugDescription)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(lines.count, 2, file: file, line: line)
        if lines.count >= 2 {
            XCTAssertEqual(lines[lines.count - 2].trimmingCharacters(in: .whitespaces), String(photo),
                           "the photo keeps its line: \(text(tv).debugDescription)", file: file, line: line)
        }
        XCTAssertEqual(text(tv).filter { $0 == photo }.count, 1, file: file, line: line)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Korean 2-set: 한국, syllable by syllable, then a space to finish the last one.
    func testKoreanAfterAPhoto() throws {
        let (app, tv) = launchWithAPhoto()
        try switchKeyboard(in: app, to: "한국어", untilKey: "ㅎ")
        backspaceOntoLastPhotoLine(app, tv)
        tapKeys(["ㅎ", "ㅏ", "ㄴ", "ㄱ", "ㅜ", "ㄱ"], in: app)
        attach(app, "ko-composing")
        app.keyboards.keys["space"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.6)
        attach(app, "ko-committed")
        assertWordsUnderTheLastPhoto("한국 ", tv)
    }

    /// Japanese Romaji: かんじ, committed with the Return key (確定).
    func testJapaneseConfirmedWithReturnAfterAPhoto() throws {
        let (app, tv) = launchWithAPhoto()
        try switchKeyboard(in: app, to: "日本語ローマ字", untilKey: "空白")
        backspaceOntoLastPhotoLine(app, tv)
        tapKeys(["k", "a", "n", "j", "i"], in: app)
        attach(app, "ja-composing")
        let confirm = app.keyboards.buttons["確定"].exists ? app.keyboards.buttons["確定"] : app.keyboards.buttons["Return"]
        confirm.tap()
        Thread.sleep(forTimeInterval: 0.6)
        attach(app, "ja-confirmed")
        assertWordsUnderTheLastPhoto("かんじ", tv)
    }

    /// Japanese Romaji: かんじ, committed by tapping the 感じ candidate.
    func testJapaneseCandidateAfterAPhoto() throws {
        let (app, tv) = launchWithAPhoto()
        try switchKeyboard(in: app, to: "日本語ローマ字", untilKey: "空白")
        backspaceOntoLastPhotoLine(app, tv)
        tapKeys(["k", "a", "n", "j", "i"], in: app)
        // Candidates are cells named by their word.
        let candidate = app.cells["感じ"].firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 3), "感じ among the candidates")
        candidate.tap()
        Thread.sleep(forTimeInterval: 0.6)
        attach(app, "ja-candidate")
        assertWordsUnderTheLastPhoto("感じ", tv)
    }

    /// Pinyin: ni, committed by tapping the 你 candidate.
    func testPinyinCandidateAfterAPhoto() throws {
        let (app, tv) = launchWithAPhoto()
        try switchKeyboard(in: app, to: "简体拼音", untilKey: "空格")
        backspaceOntoLastPhotoLine(app, tv)
        tapKeys(["n", "i"], in: app)
        let candidate = app.cells["你"].firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 3), "你 among the candidates")
        candidate.tap()
        Thread.sleep(forTimeInterval: 0.6)
        attach(app, "zh-candidate")
        assertWordsUnderTheLastPhoto("你", tv)
    }
}
