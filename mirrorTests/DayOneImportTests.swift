import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Testing
@testable import mirror

/// Synthetic journals only, in the shape of a Day One JSON export.
@Suite("Day One import")
@MainActor
struct DayOneImportTests {
    private final class Containers { var all: [ModelContainer] = [] }
    private let containers = Containers()

    private func testContext() throws -> ModelContext {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Entry.self, JournalCollection.self, SavedEntryView.self, JournalErasure.self, configurations: config)
        containers.all.append(container)
        container.mainContext.autosaveEnabled = false
        return container.mainContext
    }

    private static func picture(_ gray: CGFloat) -> Data {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private static let audio = Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70] + Array(repeating: 3, count: 40))
    private static func hex(_ digit: Character) -> String { String(repeating: digit, count: 32) }

    private func export(_ journals: [String: [[String: Any]]], photos: [String: Data] = [:], audios: [String: Data] = [:],
                        inSubfolder: Bool = false) throws -> URL {
        let root = try ArchivePackage.makeStagingDirectory(named: "Day One")
        let base = inSubfolder ? root.appendingPathComponent("Export", isDirectory: true) : root
        let fm = FileManager.default
        for folder in ["photos", "audios"] {
            try fm.createDirectory(at: base.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, entries) in journals {
            let json: [String: Any] = ["metadata": ["version": "1.0"], "entries": entries]
            try JSONSerialization.data(withJSONObject: json).write(to: base.appendingPathComponent("\(name).json"))
        }
        for (name, data) in photos { try data.write(to: base.appendingPathComponent("photos/\(name)")) }
        for (name, data) in audios { try data.write(to: base.appendingPathComponent("audios/\(name)")) }
        return root
    }

    private func entry(_ digit: Character, _ text: String, date: String = "2021-05-04T09:30:00Z", _ more: [String: Any] = [:]) -> [String: Any] {
        ["uuid": Self.hex(digit), "creationDate": date, "timeZone": "Europe/Berlin", "text": text].merging(more) { $1 }
    }

    private func styles(_ data: Data?) throws -> [NoteParagraphTextStyle] {
        try JSONDecoder().decode(NoteTextStyleDocument.self, from: #require(data)).paragraphStyles
    }

    @Test func markdownBecomesPlainTextWithParagraphStyles() throws {
        let body = DayOneImport.convert(markdown: """
        # A title

        Rain all day\\. Tea \\(green\\), **very** *slow* `morning`\\!

        - milk
            - oat
        - [ ] call Sam
        - [x] post letter

        3. third
        > quoted

        ---

        ```
        let a = *b*
        ```
        [the page](https://example.com/a_b_c) and snake_case_name, 2 * 3 * 4, 1\\. not a list
        """, photos: [])
        #expect(body.text == """
        A title

        Rain all day. Tea (green), very slow morning!

        milk
        oat
        call Sam
        post letter

        third
        quoted

        let a = *b*
        the page (https://example.com/a_b_c) and snake_case_name, 2 * 3 * 4, 1. not a list
        """)
        #expect(try styles(body.styleData) == [
            .title, .body, .body, .body, .bulletedList, .bulletedList, .checklistUnchecked, .checklistChecked, .body,
            .numberedList, .blockQuote, .body, .monospaced, .body,
        ])
        let document = try JSONDecoder().decode(NoteTextStyleDocument.self, from: #require(body.styleData))
        #expect(document.indentLevels?[5] == 1)
        #expect(document.indentLevels?.count == document.paragraphStyles.count)
    }

    @Test func plainTextHasNoStyleDataAndEscapedMarkersStayWords() {
        let body = DayOneImport.convert(markdown: "\\# not a title\n\\- not a list\nC:\\temp \\*stars\\*", photos: [])
        #expect(body.text == "# not a title\n- not a list\nC:\\temp *stars*")
        #expect(body.styleData == nil)
    }

    @Test func photosAreNumberedInTextOrder() {
        // The JSON lists B before A; the text shows A, then B; C isn't in the text.
        let body = DayOneImport.convert(
            markdown: "One.![](dayone-moment://A) Two.\n\n![](dayone-moment://B)\n![](dayone-moment:/video/V)\n![](dayone-moment://GONE)",
            photos: ["B", "A", "C"])
        #expect(body.photoOrder == ["A", "B", "C"])
        #expect(body.text == "One.\n[[mirror-photo-0]]\nTwo.\n\n[[mirror-photo-1]]\n[[mirror-photo-2]]")
    }

    @Test func typedPhotoTokenIsNotAPhoto() {
        let body = DayOneImport.convert(markdown: "I typed [[mirror-photo-0]] here", photos: [])
        #expect(allPhotoTokens(in: body.text).isEmpty)
        let code = DayOneImport.convert(markdown: "```\n[[mirror-photo-0]]\n```", photos: [])
        #expect(allPhotoTokens(in: code.text).isEmpty)
        let escaped = DayOneImport.convert(markdown: "\\[\\[mirror-photo-0\\]\\]", photos: [])
        #expect(allPhotoTokens(in: escaped.text).isEmpty)
    }

    @Test func readsFieldsMediaAndWhatIsLeftOut() throws {
        let folder = try export(["Journal": [
            entry("1", "Lake walk\\.\n\n![](dayone-moment://P1)", ["isPinned": true, "tags": ["Long Walk", "#Lake", "lake"],
                "photos": [["identifier": "P1", "md5": Self.hex("a"), "type": "jpeg"], ["identifier": "P2", "md5": Self.hex("b"), "type": "jpeg"]],
                "audios": [["identifier": "S1", "md5": Self.hex("c"), "format": "aac", "duration": 5.5]],
                "videos": [["identifier": "V1", "md5": Self.hex("d"), "type": "mp4"]]]),
            entry("2", "![](dayone-moment:/video/V2)", ["videos": [["identifier": "V2", "md5": Self.hex("e")]]]),
            ["uuid": Self.hex("3"), "creationDate": "not a date", "text": "x"],
            ["creationDate": 12],
        ]], photos: ["\(Self.hex("a")).jpeg": Self.picture(0.2)], audios: ["\(Self.hex("c")).m4a": Self.audio])
        let result = try DayOneImport.read(from: folder)
        #expect(result.entries.count == 1)
        let first = try #require(result.entries.first)
        #expect(first.id == UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        #expect(first.text == "Lake walk.\n\n[[mirror-photo-0]]")
        #expect(first.tags == ["long-walk", "lake"])
        #expect(first.isPinned)
        #expect(first.mood == nil)
        #expect(first.photos.count == 1)
        #expect(first.voiceNotes.map(\.duration) == [5.5])
        #expect(result.skipped == .init(videos: 2, documents: 0, missingMedia: 1, emptyEntries: 1, unreadableEntries: 2))
        #expect(result.collections.isEmpty)
    }

    @Test func richTextFillsInForMissingText() throws {
        let rich = #"{"contents":[{"text":"- a dash, 5 * 3.\n"},{"embeddedObjects":[{"type":"photo","identifier":"P1"}]}]}"#
        let folder = try export(["Journal": [["uuid": Self.hex("1"), "creationDate": "2021-05-04T09:30:00Z", "richText": rich,
                                              "photos": [["identifier": "P1", "md5": Self.hex("a")]]]]],
                                photos: ["\(Self.hex("a")).png": Self.picture(0.5)])
        #expect(try DayOneImport.read(from: folder).entries.first?.text == "- a dash, 5 * 3.\n\n[[mirror-photo-0]]")
    }

    @Test func allDayEntryKeepsItsDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // Midnight on 17 April in Dublin.
        let raw = DayOneImport.RawEntry(creationDate: "2024-04-16T23:00:00Z", timeZone: "Europe/Dublin", isAllDay: true)
        let date = try #require(DayOneImport.date(of: raw, calendar: calendar))
        #expect(calendar.dateComponents([.year, .month, .day, .hour], from: date) == DateComponents(year: 2024, month: 4, day: 17, hour: 12))
        let timed = DayOneImport.RawEntry(creationDate: "1951-10-17T10:18:42.250Z")
        #expect(DayOneImport.date(of: timed) != nil)
    }

    @Test func severalJournalsBecomeCollectionsAndOneIDStaysOneEntry() throws {
        let folder = try export(["Travel": [entry("1", "Ferry")], "Work": [entry("1", "Ferry"), entry("2", "Desk")], "Empty": []], inSubfolder: true)
        let result = try DayOneImport.read(from: folder)
        #expect(result.collections.map(\.name) == ["Travel", "Work"])
        #expect(result.entries.map(\.text) == ["Ferry", "Desk"])
        #expect(result.entries.map(\.collectionID) == result.collections.map(\.id))
        #expect(try DayOneImport.read(from: folder).collections == result.collections)
    }

    @Test func importingAgainAddsNothingAndUndoRemovesEverything() async throws {
        let context = try testContext()
        let folder = try export(["A": [entry("1", "# Lake\n![](dayone-moment://P1)", ["photos": [["identifier": "P1", "md5": Self.hex("a")]]])],
                                 "B": [entry("2", "- one\n- two", date: "1951-10-17T10:18:42Z")]],
                                photos: ["\(Self.hex("a")).jpeg": Self.picture(0.7)])
        let plan = try await ArchiveTransfer.planDayOneImport(folder: folder, existing: [])
        #expect(plan.new.count == 2)
        let batch = try ArchiveTransfer.applyImport(plan, importChangedAsCopies: false, context: context)
        let stored = try context.fetch(FetchDescriptor<Entry>())
        #expect(stored.count == 2)
        #expect(stored.allSatisfy { !$0.encryptedText.contains("Lake") && $0.collectionID != nil })

        let known = Set(try context.fetch(FetchDescriptor<JournalCollection>()).map(\.id))
        let again = try await ArchiveTransfer.planDayOneImport(folder: folder, existing: stored, knownCollections: known)
        #expect(again.new.isEmpty && again.changed.isEmpty)
        #expect(again.collections.isEmpty)
        #expect(again.identical == 2)

        let undone = try ArchiveTransfer.undoImport(batch, context: context)
        #expect(undone.removed == 2 && undone.kept == 0)
        #expect(try context.fetchCount(FetchDescriptor<Entry>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<JournalCollection>()) == 0)
    }

    @Test func notAnExportIsRefused() throws {
        let empty = try ArchivePackage.makeStagingDirectory(named: "Empty")
        #expect(throws: ArchivePackage.PackageError.notAPackage) { try DayOneImport.read(from: empty) }
        try Data("{\"format\":\"other\"}".utf8).write(to: empty.appendingPathComponent("other.json"))
        #expect(throws: ArchivePackage.PackageError.notAPackage) { try DayOneImport.read(from: empty) }
    }

    @Test func linksAndPathsOutsideTheFolderAreIgnored() throws {
        let secret = try ArchivePackage.makeStagingDirectory(named: "Secret").appendingPathComponent("secret.png")
        try Self.picture(0.1).write(to: secret)
        let folder = try export(["Journal": [
            entry("1", "Text", ["photos": [["identifier": "P1", "md5": Self.hex("a")],
                                           ["identifier": "P2", "md5": "../../Secret/secret"]]]),
        ]])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("photos/\(Self.hex("a")).png"), withDestinationURL: secret)
        let result = try DayOneImport.read(from: folder)
        #expect(result.entries.count == 1)
        #expect(result.entries.first?.photos.isEmpty == true)
        #expect(result.skipped.missingMedia == 2)
    }

    /// Stored entries are matched by id and digest when an export is imported again. If a later
    /// version changes either for the same export, everything is offered again "as a copy".
    @Test func idsAndDigestsStayTheSameAcrossVersions() throws {
        let folder = try export(["Journal": [
            entry("A", "# Walk\\.\n\n- [x] boots\n    - socks\n\nLong **way** home", ["tags": ["Long Walk"], "isPinned": true]),
        ]])
        let result = try #require(DayOneImport.read(from: folder).entries.first)
        #expect(result.id.uuidString == "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")
        #expect(result.digest == "ed6d36b8b8c7fb3c2ccd2cfce6cceed2bffd2dfad27f7e802f1094bc05deef2a")
    }

    @Test func futureEntriesAreLeftOutAndCounted() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = try export(["Journal": [entry("1", "Plan", date: "2031-03-05T09:00:00Z"), entry("2", "Past")]])
        let result = try DayOneImport.read(from: folder, now: now)
        #expect(result.entries.map(\.text) == ["Past"])
        #expect(result.skipped.futureEntries == 1)
    }

    @Test func limitsApply() throws {
        let folder = try export(["Journal": [entry("1", "a"), entry("2", "b")]])
        var limits = ArchivePackage.Limits.standard
        limits.maxEntries = 1
        #expect(throws: ArchivePackage.PackageError.tooLarge) { try DayOneImport.read(from: folder, limits: limits) }
    }

    /// Old entries alone still give the first reflection something to read: the newest one.
    @Test func yearsOldEntriesFeedTheFirstReflection() throws {
        let context = try testContext()
        for (index, text) in ["First old day", "Second old day", "Third old day"].enumerated() {
            let entry = Entry(text: text)
            entry.createdAt = Date(timeIntervalSince1970: 1_400_000_000 + Double(index) * 86_400)
            context.insert(entry)
        }
        let recent = InsightService.dailyNudgeContext(from: try context.fetch(FetchDescriptor<Entry>()), asOf: Date()).recent
        #expect(recent.map(\.text) == ["Third old day"])
    }

    @Test func previewNamesWhatIsLeftOut() {
        let plan = ArchiveTransfer.ImportPlan(new: [], changed: [], identical: 0, unreadableInPackage: 0,
                                              dayOne: .init(videos: 2, documents: 1, missingMedia: 4))
        let summary = ArchiveTransferAlerts.summary(plan)
        #expect(summary.contains("3") && summary.contains("4"))
    }
}
