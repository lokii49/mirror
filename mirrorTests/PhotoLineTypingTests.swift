import Testing
import SwiftUI
import UIKit
@testable import mirror

/// A photo keeps a line of its own while typing (2026-11-14): words typed beside a photo used to
/// land on its line, which drew a Thumbnail full width and broke one-token-per-line. Synthetic
/// text only.
@MainActor
struct PhotoLineTypingTests {
    private static let portrait: Data = UIGraphicsImageRenderer(size: CGSize(width: 70, height: 100)).image { ctx in
        UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 70, height: 100))
    }.pngData()!

    private final class Store {
        var text: String
        var styles: Data?
        var inline: Data?
        var photos: [Data]
        init(text: String, inline: Data?, photos: [Data]) { self.text = text; self.inline = inline; self.photos = photos }
    }

    private func harness(_ text: String, photos: Int, inline: Data? = nil) -> (NoteEditorTextView.Coordinator, UITextView, Store) {
        let store = Store(text: text, inline: inline, photos: Array(repeating: Self.portrait, count: photos))
        let editor = NoteEditorTextView(
            text: Binding(get: { store.text }, set: { store.text = $0 }),
            textStyleData: Binding(get: { store.styles }, set: { store.styles = $0 }),
            inlineStyleData: Binding(get: { store.inline }, set: { store.inline = $0 }),
            photoDataArray: Binding(get: { store.photos }, set: { store.photos = $0 }),
            command: .constant(nil), commandRevision: .constant(0), isFocused: .constant(false),
            activeParagraphStyle: .constant(.body), activeInlineStyles: .constant(InlineStyleSet()),
            showFormattingPanel: .constant(false), canUndo: .constant(false), canRedo: .constant(false),
            fontChoiceRaw: .constant(WritingFontChoice.system.rawValue), panelState: FormattingPanelState()
        )
        let coordinator = editor.makeCoordinator()
        let textView = UITextView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        textView.delegate = coordinator
        coordinator.applyStyledText(to: textView, preservingSelection: false)
        return (coordinator, textView, store)
    }

    /// Types `replacement` at display offset `location` the way the keyboard does: ask the
    /// delegate, and apply it when allowed.
    private func type(_ replacement: String, at location: Int, in textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        textView.selectedRange = NSRange(location: location, length: 0)
        let range = NSRange(location: location, length: 0)
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: replacement) {
            textView.textStorage.replaceCharacters(in: range, with: replacement)
            textView.selectedRange = NSRange(location: location + (replacement as NSString).length, length: 0)
            coordinator.textViewDidChange(textView)
        }
    }

    private func backspace(at location: Int, in textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        let range = NSRange(location: location - 1, length: 1)
        textView.selectedRange = NSRange(location: location, length: 0)
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: "") {
            textView.textStorage.replaceCharacters(in: range, with: "")
            textView.selectedRange = NSRange(location: location - 1, length: 0)
            coordinator.textViewDidChange(textView)
        }
    }

    private let p0 = inlinePhotoToken(at: 0)
    private let p1 = inlinePhotoToken(at: 1)

    @Test func wordsTypedAfterAPhotoStartTheNextLine() {
        let (coordinator, textView, store) = harness(p0, photos: 1)
        type("h", at: 1, in: textView, coordinator)
        type("i", at: textView.selectedRange.location, in: textView, coordinator)
        #expect(store.text == "\(p0)\nhi")
        #expect(textView.selectedRange.location == 4, "caret after the typed words")
    }

    @Test func aThumbnailStaysATileWhenWordsAreTypedBesideIt() {
        let thumb = PhotoSizes.setting(stored: PhotoSizes.thumbnail, atInlineOffset: 0, in: nil)
        let (coordinator, textView, store) = harness(p0, photos: 1, inline: thumb)
        type("x", at: 1, in: textView, coordinator)
        #expect(store.text == "\(p0)\nx")
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [0: PhotoSizes.thumbnail])
        let placement = PhotoPlacement.placements(text: store.text, inlineStyleData: store.inline,
                                                  hasPicture: { _ in true }, isLandscape: { _ in false })[0]
        #expect(placement.isTile)
    }

    @Test func wordsTypedBeforeAPhotoGoOnTheLineAbove() {
        let (coordinator, textView, store) = harness("Day\n\(p0)", photos: 1)
        type("x", at: 4, in: textView, coordinator)
        #expect(store.text == "Day\nx\n\(p0)")
        #expect(textView.selectedRange.location == 5, "caret after the typed letter, above the photo")
    }

    @Test func returnAfterAPhotoIsUnchanged() {
        let (coordinator, textView, store) = harness(p0, photos: 1)
        type("\n", at: 1, in: textView, coordinator)
        #expect(store.text == "\(p0)\n")
    }

    @Test func backspaceUnderAPhotoDoesNotPullWordsOntoItsLine() {
        let (coordinator, textView, store) = harness("\(p0)\nhi", photos: 1)
        backspace(at: 2, in: textView, coordinator)
        #expect(store.text == "\(p0)\nhi")
        #expect(textView.selectedRange.location == 1, "the caret moves to the photo's line end")
    }

    @Test func backspaceBeforeAPhotoDoesNotPullItOntoTheWordsLine() {
        let (coordinator, textView, store) = harness("hi\n\(p0)", photos: 1)
        backspace(at: 3, in: textView, coordinator)
        #expect(store.text == "hi\n\(p0)")
        #expect(textView.selectedRange.location == 2)
    }

    @Test func backspaceBetweenTwoPhotosAndOnBlankLinesIsUnchanged() {
        // An empty line under a photo still goes.
        let (c1, t1, s1) = harness("\(p0)\n\nhi", photos: 1)
        backspace(at: 2, in: t1, c1)
        #expect(s1.text == "\(p0)\nhi")
        // Typing between two photo lines goes on its own line too (it breaks the row).
        let (c2, t2, s2) = harness("\(p0)\n\(p1)", photos: 2)
        type("x", at: 1, in: t2, c2)
        #expect(s2.text == "\(p0)\nx\n\(p1)")
    }

    private func tiles(_ textView: UITextView) -> [Bool] {
        var result: [Bool] = []
        textView.attributedText.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textView.attributedText.length)) { value, _, _ in
            if let photo = value as? PhotoAttachment { result.append(photo.isTile) }
        }
        return result
    }

    /// Return then words between two tiles: the row splits, and both photos keep their look
    /// (they store "thumbnail" now that no row makes them tiles).
    @Test func typingBetweenTwoTilesKeepsThemTiles() {
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)", photos: 2)
        #expect(tiles(textView) == [true, true])
        type("\n", at: 1, in: textView, coordinator)
        type("w", at: 2, in: textView, coordinator)
        #expect(store.text == "\(p0)\nw\n\(p1)")
        #expect(tiles(textView) == [true, true])
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [0: PhotoSizes.thumbnail, 1: PhotoSizes.thumbnail])
    }

    /// Owner, 14 Pro 2026-11-14: a row of thumbnails, a photo added, Backspace until a photo is
    /// deleted: the photo left alone went back to full width.
    @Test func deletingAPhotoLeavesItsNeighbourAThumbnail() {
        let p2 = inlinePhotoToken(at: 2)
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)\n\(p2)\n", photos: 3)
        #expect(tiles(textView) == [true, true, true])
        let end = (textView.text as NSString).length
        backspace(at: end, in: textView, coordinator)          // the empty last line
        backspace(at: end - 1, in: textView, coordinator)      // photo 2
        #expect(store.photos.count == 2)
        #expect(tiles(textView) == [true, true])
        #expect(store.inline == nil, "still a row: nothing stored")
        backspace(at: (textView.text as NSString).length, in: textView, coordinator)   // photo 1
        #expect(store.photos.count == 1)
        #expect(tiles(textView) == [true], "the photo left keeps its look")
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [0: PhotoSizes.thumbnail])
    }

    /// A photo shown full width (a lone photo, a row's map) stays full width when its neighbour goes.
    @Test func deletingANeighbourOfAFullWidthPhotoStoresNothing() {
        let (coordinator, textView, store) = harness("\(p0)\n\nWords\n\(p1)", photos: 2)
        #expect(tiles(textView) == [false, false])
        backspace(at: (textView.text as NSString).length, in: textView, coordinator)
        #expect(store.photos.count == 1)
        #expect(store.inline == nil)
    }
    /// A row's photo that was never given a size stays a thumbnail too when it's left alone:
    /// the rule can't tell a chosen Thumbnail from one the row made (both store nothing), so
    /// every photo keeps the look it had.
    @Test func aRowPhotoNeverSizedStaysAThumbnailWhenLeftAlone() {
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)", photos: 2)
        #expect(tiles(textView) == [true, true])
        backspace(at: (textView.text as NSString).length, in: textView, coordinator)
        #expect(store.photos.count == 1)
        #expect(tiles(textView) == [true])
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [0: PhotoSizes.thumbnail])
    }

    /// Deleting the first photo renumbers the rest: the row photo left alone keeps its tile, the
    /// full-width photo below the blank line stays full width, and a stored size moves with it.
    @Test func deletingTheFirstPhotoKeepsEachOtherPhotosLook() {
        let p2 = inlinePhotoToken(at: 2)
        let small = PhotoSizes.setting(stored: "small", atInlineOffset: 5, in: nil)   // P0 \n P1 \n \n P2: a photo counts as one
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)\n\n\(p2)", photos: 3, inline: small)
        #expect(tiles(textView) == [true, true, false])
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [2: "small"])
        backspace(at: 1, in: textView, coordinator)   // photo 0
        #expect(store.photos.count == 2)
        #expect(store.text == "\(p0)\n\n\(p1)")
        #expect(tiles(textView) == [true, false])
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [0: PhotoSizes.thumbnail, 1: "small"])
    }

    /// Deleting a middle photo of a row of three leaves a row of two: nothing to store.
    @Test func deletingAMiddlePhotoLeavesTheRow() {
        let p2 = inlinePhotoToken(at: 2), p3 = inlinePhotoToken(at: 3)
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)\n\(p2)\n\nWords\n\(p3)", photos: 4)
        #expect(tiles(textView) == [true, true, true, false])
        backspace(at: 3, in: textView, coordinator)   // photo 1 (display: P0 \n P1)
        #expect(store.photos.count == 3)
        #expect(tiles(textView) == [true, true, false])
        #expect(store.inline == nil)
    }
    /// Replaces `range` with `replacement` the way the keyboard does (a selection delete, Cut,
    /// or a paste over a selection).
    private func replace(_ range: NSRange, with replacement: String, in textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        textView.selectedRange = range
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: replacement) {
            textView.textStorage.replaceCharacters(in: range, with: replacement)
            textView.selectedRange = NSRange(location: range.location + (replacement as NSString).length, length: 0)
            coordinator.textViewDidChange(textView)
        }
    }

    /// Backspace at the start of the second photo's line never puts two photos on one line
    /// (3.1.7's reader and the Mac would show the raw tokens): the caret moves up instead.
    @Test func backspaceBetweenTwoPhotoLinesNeverJoinsThem() {
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)", photos: 2)
        backspace(at: 2, in: textView, coordinator)
        #expect(store.text == "\(p0)\n\(p1)")
        #expect(textView.selectedRange.location == 1)
        #expect(tiles(textView) == [true, true])
    }

    /// A selection from words down to a photo's line, deleted: the photo keeps its own line.
    @Test func selectionDeleteFromWordsOntoAPhotoKeepsItsLine() {
        let (coordinator, textView, store) = harness("ab\ncd\n\(p0)", photos: 1)
        replace(NSRange(location: 1, length: 5), with: "", in: textView, coordinator)   // "b\ncd\n"
        #expect(store.text == "a\n\(p0)")
        #expect(textView.selectedRange.location == 1, "caret after the kept words")
    }

    /// Words pasted over a selection that ran from one photo's line to the next: each photo
    /// keeps its own line and the words go between them.
    @Test func pasteOverASelectionBetweenTwoPhotos() {
        let (coordinator, textView, store) = harness("\(p0)\nab\n\(p1)", photos: 2)
        replace(NSRange(location: 1, length: 4), with: "xy", in: textView, coordinator)   // "\nab\n"
        #expect(store.text == "\(p0)\nxy\n\(p1)")
        #expect(textView.selectedRange.location == 4, "caret after the pasted words")
    }

    /// A paste of words with a line break, between two tiles: both keep their look.
    @Test func pasteBetweenTwoTilesKeepsThemTiles() {
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)", photos: 2)
        type("\nPasted words", at: 1, in: textView, coordinator)
        #expect(store.text == "\(p0)\nPasted words\n\(p1)")
        #expect(tiles(textView) == [true, true])
    }

    /// Selecting the words between two thumbnails and deleting them makes the row again.
    @Test func selectionDeleteOfWordsBetweenPhotosRejoinsTheRow() {
        let (coordinator, textView, store) = harness("\(p0)\nab\n\(p1)", photos: 2)
        replace(NSRange(location: 2, length: 3), with: "", in: textView, coordinator)   // "ab\n"
        #expect(store.text == "\(p0)\n\(p1)")
        #expect(tiles(textView) == [true, true])
    }

    /// A selection over a photo and the words under it.
    @Test func selectionDeleteOverAPhotoAndWords() {
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)\nab", photos: 2)
        replace(NSRange(location: 2, length: 4), with: "", in: textView, coordinator)   // P1 \n a b
        #expect(!store.text.contains("\(p0)\(p1)"))
        #expect(store.text == "\(p0)\n", "the whole selection goes, photo and words")
        #expect(store.photos.count == 1)
    }

    private func onePhotoPerLine(_ text: String) -> Bool {
        text.components(separatedBy: "\n").allSatisfy { line in
            let tokens = allPhotoTokens(in: line).count
            return tokens == 0 || (tokens == 1 && allPhotoTokens(in: line).first.map { line.trimmingCharacters(in: .whitespaces) == String(line[$0.range]) } == true)
        }
    }
    /// Typing just before the second photo of a row: the words go on their own line and both
    /// photos keep their look (the line break goes in with the words, never after them).
    @Test func typingJustBeforeASecondRowPhotoKeepsBothTiles() {
        let (coordinator, textView, store) = harness("\(p0)\n\(p1)", photos: 2)
        type("a", at: 2, in: textView, coordinator)
        #expect(store.text == "\(p0)\na\n\(p1)")
        #expect(textView.selectedRange.location == 3, "caret after the typed letter")
        #expect(tiles(textView) == [true, true])
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline) == [0: PhotoSizes.thumbnail, 1: PhotoSizes.thumbnail])
    }

    /// A selection from words over the photo under them: all of it goes, and the bold on the
    /// words left stays where it was.
    @Test func selectionDeleteFromWordsOverAPhotoKeepsTheWordsFormatting() throws {
        let bold = InlineStyleRange(location: 0, length: 2, bold: true, italic: false, underline: false,
                                    strikethrough: false, highlightIndex: nil, photoSize: nil)
        let inline = try JSONEncoder().encode(InlineStyleDocument(ranges: [bold]))
        let (coordinator, textView, store) = harness("ab\n\(p0)", photos: 1, inline: inline)
        replace(NSRange(location: 1, length: 3), with: "", in: textView, coordinator)   // "b\n" + photo
        #expect(store.photos.isEmpty)
        #expect(!store.text.contains("mirror-photo"))
        let ranges = store.inline.flatMap { try? JSONDecoder().decode(InlineStyleDocument.self, from: $0) }?.ranges ?? []
        #expect(store.text == "a")
        #expect(ranges.contains { $0.bold && $0.location == 0 && $0.length == 1 }, "bold still on \"a\": \(ranges)")
    }

    // MARK: Input methods that compose (Japanese, Chinese, Korean)

    /// What UIKit does for a composition keystroke: ask the delegate, mark the text, report it.
    /// UIKit's own `setMarkedText`/`unmarkText`; the keyboard's language is set on the editor,
    /// since a test has no keyboard.
    private func compose(_ marked: String, in textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        let range = textView.markedTextRange.map { tr in
            NSRange(location: textView.offset(from: textView.beginningOfDocument, to: tr.start),
                    length: textView.offset(from: tr.start, to: tr.end))
        } ?? textView.selectedRange
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: marked) {
            textView.setMarkedText(marked, selectedRange: NSRange(location: (marked as NSString).length, length: 0))
        }
        coordinator.textViewDidChange(textView)
    }

    private func commit(_ textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        textView.unmarkText()
        coordinator.textViewDidChange(textView)
    }

    private func composingHarness(_ text: String, photos: Int, language: String, inline: Data? = nil)
        -> (NoteEditorTextView.Coordinator, UITextView, Store) {
        let (coordinator, textView, store) = harness(text, photos: photos, inline: inline)
        coordinator.inputLanguage = { _ in language }
        return (coordinator, textView, store)
    }

    /// Japanese typed right after a photo: the composition stays whole while it's being built,
    /// and once it's committed the words move to the line under the photo (3.1.10 item 4).
    @Test func japaneseComposedAfterAPhotoEndsUpUnderIt() {
        let (coordinator, textView, store) = composingHarness(p0, photos: 1, language: "ja-JP")
        textView.selectedRange = NSRange(location: 1, length: 0)
        for step in ["か", "かん", "漢字"] { compose(step, in: textView, coordinator) }
        #expect(textView.markedTextRange != nil, "nothing interrupts the composition")
        commit(textView, coordinator)
        #expect(store.text == "\(p0)\n漢字")
        #expect(textView.selectedRange.location == 4, "caret after the composed words")
        #expect(store.inline == nil, "a lone photo needs no stored size")
    }

    @Test func chineseComposedBeforeAPhotoEndsUpAboveIt() {
        let (coordinator, textView, store) = composingHarness("Day\n\(p0)", photos: 1, language: "zh-Hans")
        textView.selectedRange = NSRange(location: 4, length: 0)
        for step in ["n", "ni", "你"] { compose(step, in: textView, coordinator) }
        commit(textView, coordinator)
        #expect(store.text == "Day\n你\n\(p0)")
        #expect(textView.selectedRange.location == 5, "caret after the composed word, above the photo")
    }

    /// The Korean keyboard shows no marked text: it types each letter, then replaces the letters
    /// before the caret with the syllable they make (ㅎ, 하, 한). Driven that way here.
    private func koreanKey(_ replacing: Int, with syllable: String, in textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        let caret = textView.selectedRange.location
        let range = NSRange(location: caret - replacing, length: replacing)
        textView.selectedRange = range
        if coordinator.textView(textView, shouldChangeTextIn: range, replacementText: syllable) {
            textView.textStorage.replaceCharacters(in: range, with: syllable)
            textView.selectedRange = NSRange(location: range.location + (syllable as NSString).length, length: 0)
            coordinator.textViewDidChange(textView)
        }
    }

    /// Korean after a photo: nothing moves while the word is typed (a line break after ㅎ split
    /// 한 into ㅎㅏㄴ on the simulator's Korean keyboard); the space that ends it moves the word
    /// under the photo.
    @Test func koreanWordAfterAPhotoMovesWhenItIsFinished() {
        let (coordinator, textView, store) = composingHarness(p0, photos: 1, language: "ko-KR")
        textView.selectedRange = NSRange(location: 1, length: 0)
        koreanKey(0, with: "ㅎ", in: textView, coordinator)
        koreanKey(1, with: "하", in: textView, coordinator)
        koreanKey(1, with: "한", in: textView, coordinator)
        koreanKey(0, with: "ㄱ", in: textView, coordinator)
        koreanKey(1, with: "구", in: textView, coordinator)
        koreanKey(1, with: "국", in: textView, coordinator)
        #expect(store.text == "\(p0)한국", "nothing moves mid-word")
        type(" ", at: textView.selectedRange.location, in: textView, coordinator)
        #expect(store.text == "\(p0)\n한국 ")
        #expect(textView.selectedRange.location == 5, "caret after the space")
    }

    @Test func koreanWordBeforeAPhotoMovesOnReturn() {
        let (coordinator, textView, store) = composingHarness("Day\n\(p0)", photos: 1, language: "ko-KR")
        textView.selectedRange = NSRange(location: 4, length: 0)
        koreanKey(0, with: "ㄴ", in: textView, coordinator)
        koreanKey(1, with: "나", in: textView, coordinator)
        #expect(store.text == "Day\n나\(p0)")
        type("\n", at: textView.selectedRange.location, in: textView, coordinator)
        #expect(store.text == "Day\n나\n\(p0)", "got \(store.text.debugDescription)")
    }

    /// A space ends a Korean word before a photo: the break goes in before the photo, the caret
    /// stays after the word and its space, and the next word joins the same line (it used to
    /// land beside the photo and split off again, one word per line; 3.1.10 review).
    @Test func koreanWordsBeforeAPhotoStayOnOneLine() {
        let (coordinator, textView, store) = composingHarness("Day\n\(p0)", photos: 1, language: "ko-KR")
        textView.selectedRange = NSRange(location: 4, length: 0)
        koreanKey(0, with: "ㄴ", in: textView, coordinator)
        koreanKey(1, with: "나", in: textView, coordinator)
        type(" ", at: textView.selectedRange.location, in: textView, coordinator)
        #expect(store.text == "Day\n나 \n\(p0)", "got \(store.text.debugDescription)")
        #expect(textView.selectedRange.location == 6, "caret after the space, above the photo")
        koreanKey(0, with: "ㄷ", in: textView, coordinator)
        koreanKey(1, with: "다", in: textView, coordinator)
        type(" ", at: textView.selectedRange.location, in: textView, coordinator)
        #expect(store.text == "Day\n나 다 \n\(p0)", "got \(store.text.debugDescription)")
    }

    /// Leaving the editor with an unfinished Korean word beside a photo still moves it.
    @Test func koreanWordMovesWhenEditingEnds() {
        let (coordinator, textView, store) = composingHarness(p0, photos: 1, language: "ko-KR")
        textView.selectedRange = NSRange(location: 1, length: 0)
        koreanKey(0, with: "ㅎ", in: textView, coordinator)
        koreanKey(1, with: "하", in: textView, coordinator)
        coordinator.textViewDidEndEditing(textView)
        #expect(store.text == "\(p0)\n하")
    }

    /// Between two tiles, a composition ends the same way as typing in English: words on their
    /// own line, both photos keep their thumbnail look.
    @Test func composedBetweenTwoTilesMatchesTyping() {
        let (english, englishView, englishStore) = harness("\(p0)\n\(p1)", photos: 2)
        type("字", at: 1, in: englishView, english)
        let (coordinator, textView, store) = composingHarness("\(p0)\n\(p1)", photos: 2, language: "ja-JP")
        textView.selectedRange = NSRange(location: 1, length: 0)
        for step in ["じ", "字"] { compose(step, in: textView, coordinator) }
        commit(textView, coordinator)
        #expect(store.text == englishStore.text, "got \(store.text.debugDescription)")
        #expect(store.text == "\(p0)\n字\n\(p1)")
        #expect(tiles(textView) == [true, true])
        #expect(PhotoSizes.storedSizes(text: store.text, inlineStyleData: store.inline)
                == PhotoSizes.storedSizes(text: englishStore.text, inlineStyleData: englishStore.inline))
    }

    /// A Suggestion's map is a linked photo. Words typed right after it, by any keyboard, must
    /// not pick up its link (they were stored as a link to the map and drawn in the link color:
    /// 14 Pro, 2026-12-06, backlog 4a).
    private var linkedPhoto: Data {
        let link = InlineStyleRange(location: 0, length: 1, bold: false, italic: false, underline: false, strikethrough: false,
                                    highlightIndex: nil, linkURL: "https://maps.apple.com/?q=x")
        return try! JSONEncoder().encode(InlineStyleDocument(ranges: [link]))
    }

    private func links(_ store: Store) -> [InlineStyleRange] {
        guard let data = store.inline, let doc = try? JSONDecoder().decode(InlineStyleDocument.self, from: data) else { return [] }
        return doc.ranges.filter { $0.linkURL != nil }
    }

    /// The 14 Pro's Korean keyboard, as a probe saw it (2026-12-06): it asks about the letter at
    /// the caret, then swaps the syllable in over the letters before it, with the attributes of
    /// the character before them (a photo's link included), whatever the typing attributes say.
    private func koreanKeyAsOnThePhone(_ letter: String, replacing: Int, with syllable: String,
                                       in textView: UITextView, _ coordinator: NoteEditorTextView.Coordinator) {
        let caret = textView.selectedRange.location
        guard coordinator.textView(textView, shouldChangeTextIn: NSRange(location: caret, length: 0), replacementText: letter) else { return }
        let range = NSRange(location: caret - replacing, length: replacing)
        var attributes = range.location > 0 ? textView.textStorage.attributes(at: range.location - 1, effectiveRange: nil) : [:]
        attributes.removeValue(forKey: .attachment)
        textView.textStorage.replaceCharacters(in: range, with: NSAttributedString(string: syllable, attributes: attributes))
        textView.selectedRange = NSRange(location: range.location + (syllable as NSString).length, length: 0)
        coordinator.textViewDidChange(textView)
    }

    @Test func wordsTypedAfterALinkedPhotoAreNotLinked() {
        let (english, englishView, englishStore) = harness(p0, photos: 1, inline: linkedPhoto)
        type("h", at: 1, in: englishView, english)
        type("i", at: englishView.selectedRange.location, in: englishView, english)
        #expect(englishStore.text == "\(p0)\nhi")
        #expect(links(englishStore).map { [$0.location, $0.length] } == [[0, 1]], "English: \(links(englishStore))")

        let (japanese, japaneseView, japaneseStore) = composingHarness(p0, photos: 1, language: "ja-JP", inline: linkedPhoto)
        japaneseView.selectedRange = NSRange(location: 1, length: 0)
        for step in ["か", "かん", "漢字"] { compose(step, in: japaneseView, japanese) }
        commit(japaneseView, japanese)
        #expect(japaneseStore.text == "\(p0)\n漢字")
        #expect(links(japaneseStore).map { [$0.location, $0.length] } == [[0, 1]], "Japanese: \(links(japaneseStore))")

        let (korean, koreanView, koreanStore) = composingHarness(p0, photos: 1, language: "ko-KR", inline: linkedPhoto)
        koreanView.selectedRange = NSRange(location: 1, length: 0)
        koreanKeyAsOnThePhone("ㅎ", replacing: 0, with: "ㅎ", in: koreanView, korean)
        koreanKeyAsOnThePhone("ㅏ", replacing: 1, with: "하", in: koreanView, korean)
        type(" ", at: koreanView.selectedRange.location, in: koreanView, korean)
        #expect(koreanStore.text == "\(p0)\n하 ")
        #expect(links(koreanStore).map { [$0.location, $0.length] } == [[0, 1]], "Korean: \(links(koreanStore))")
    }

    /// A line that already had words beside its photo (older entries) is left as it is.
    @Test func compositionOnALineThatAlreadySharedIsLeftAlone() {
        let (coordinator, textView, store) = composingHarness("\(p0) old", photos: 1, language: "ja-JP")
        textView.selectedRange = NSRange(location: 5, length: 0)
        compose("か", in: textView, coordinator)
        commit(textView, coordinator)
        #expect(store.text == "\(p0) oldか")
    }

    /// One Undo takes the words and their line break together, back to the photo alone: undoing
    /// the break alone left the words on the photo's line for good (3.1.10 review). Redo brings
    /// both back.
    @Test func composedWordsAndTheirLineBreakUndo() {
        let (coordinator, textView, store) = composingHarness(p0, photos: 1, language: "ja-JP")
        textView.selectedRange = NSRange(location: 1, length: 0)
        compose("か", in: textView, coordinator)
        commit(textView, coordinator)
        #expect(store.text == "\(p0)\nか")
        coordinator.apply(.undo, to: textView)
        #expect(store.text == p0, "got \(store.text.debugDescription)")
        coordinator.apply(.redo, to: textView)
        #expect(store.text == "\(p0)\nか", "got \(store.text.debugDescription)")
    }
}
