import XCTest
import UIKit

/// Japanese, Chinese and Korean typed right after a photo, with the system's own keyboards
/// (3.1.10 backlog item 4). The unit tests drive `setMarkedText`/`unmarkText` directly; this
/// taps the real keys, so it checks how each keyboard actually composes and commits.
///
/// Needs the simulator's keyboards to include Korean, Japanese Romaji and Pinyin (`defaults
/// write -g AppleKeyboards` on the simulator; see `.claude/3.1.10-backlog.md` item 4). A
/// keyboard that isn't there skips its test. Synthetic text only.
final class PhotoLineInputMethodUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private let photo: Character = "\u{FFFC}"

    /// Write with one pasted picture (a synthetic gradient; the simulator has no Journaling
    /// Suggestions for `--demoSuggestion`), the keyboard up.
    private func launchWithAPhoto() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--clearWriteTestState", "--forceDisplayMode=classic", "--scratchDraftStorage"]
        app.launch()
        // The simulator keeps the last keyboard used: leave it on English for the tests after
        // this one (their typed text would otherwise go through Pinyin or Kana).
        addTeardownBlock { @MainActor [weak self] in self?.switchToEnglishKeyboard(in: app) }
        app.tabBars.buttons["Write"].tap()
        let tv = app.textViews.firstMatch
        XCTAssertTrue(tv.waitForExistence(timeout: 5))
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { ctx in
            UIColor(red: 0.5, green: 0.66, blue: 0.54, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        }
        tv.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard up")
        tv.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3), "Paste in the edit menu")
        paste.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for allow in [app.buttons["Allow Paste"], springboard.buttons["Allow Paste"]] where allow.waitForExistence(timeout: 2) {
            allow.tap()
            break
        }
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

    /// Taps Next Keyboard until a key only that keyboard has is there.
    private func switchKeyboard(in app: XCUIApplication, untilKey key: String) throws {
        for _ in 0..<6 {
            if app.keyboards.keys[key].exists { return }
            let globe = NSPredicate(format: "label IN %@ OR identifier IN %@", ["Next keyboard", "Next Keyboard"], ["Next keyboard", "Next Keyboard"])
            let next = app.descendants(matching: .any).matching(globe).firstMatch
            guard next.exists else { break }
            next.tap()
            Thread.sleep(forTimeInterval: 0.6)
        }
        if !app.keyboards.keys[key].exists {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "keyboard-tree"
            tree.lifetime = .keepAlways
            add(tree)
            throw XCTSkip("No keyboard with the \(key) key on this simulator")
        }
    }

    /// Taps Next Keyboard until the English keyboard is up: its space bar says "space" and it
    /// has no ㅎ key (Korean's space bar says "space" too; Pinyin's 空格, Japanese 空白).
    private func switchToEnglishKeyboard(in app: XCUIApplication) {
        let space = app.keyboards.keys["space"].firstMatch
        let isEnglish = { space.exists && space.label == "space" && !app.keyboards.keys["ㅎ"].exists }
        let globe = NSPredicate(format: "label IN %@ OR identifier IN %@", ["Next keyboard", "Next Keyboard"], ["Next keyboard", "Next Keyboard"])
        for _ in 0..<8 where app.keyboards.firstMatch.exists && !isEnglish() {
            let next = app.descendants(matching: .any).matching(globe).firstMatch
            guard next.exists else { return }
            next.tap()
            Thread.sleep(forTimeInterval: 0.6)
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
        try switchKeyboard(in: app, untilKey: "ㅎ")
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
        try switchKeyboard(in: app, untilKey: "空白")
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
        try switchKeyboard(in: app, untilKey: "空白")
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
        try switchKeyboard(in: app, untilKey: "空格")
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
