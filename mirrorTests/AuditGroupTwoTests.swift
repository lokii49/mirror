import Testing
import Foundation
@testable import mirror

/// Audit 2026-12-09, wrong-data fixes (W3, W6, L5, gap 4). Synthetic text only.
struct AuditGroupTwoTests {
    // MARK: W3

    @Test func leadingBlankLinesTakeTheirStylesWithThem() throws {
        let text = "\n\nSynthetic heading\nFirst task\nSecond task"
        let doc = NoteTextStyleDocument(paragraphStyles: [.body, .body, .heading, .checklistUnchecked, .checklistChecked],
                                        indentLevels: nil, fontChoices: nil)
        let trimmed = ScratchNotes.trimmed(text: text, textStyleData: try JSONEncoder().encode(doc), inlineStyleData: nil)
        #expect(trimmed.text == "Synthetic heading\nFirst task\nSecond task")
        let styles = try JSONDecoder().decode(NoteTextStyleDocument.self, from: try #require(trimmed.textStyleData))
        #expect(styles.paragraphStyles == [.heading, .checklistUnchecked, .checklistChecked])
    }

    /// Write's body paragraphs carry their own fonts: those aren't dropped as "plain".
    @Test func trimmingKeepsParagraphFonts() throws {
        let doc = NoteTextStyleDocument(paragraphStyles: [.body, .body], indentLevels: nil, fontChoices: ["serif", "serif"])
        let trimmed = ScratchNotes.trimmed(text: "\nSynthetic serif line", textStyleData: try JSONEncoder().encode(doc), inlineStyleData: nil)
        let styles = try JSONDecoder().decode(NoteTextStyleDocument.self, from: try #require(trimmed.textStyleData))
        #expect(styles.fontChoices == ["serif"])
    }

    // MARK: W6

    @Test func editDraftTokensPointAtTheStoredPhotos() {
        let a = Data("photo-a".utf8), b = Data("photo-b".utf8), c = Data("photo-c".utf8)
        // Stored [a, b]; the edit removed a (b is now 0) and added c (1).
        let mapped = EditDraftPhotos.mapped(text: "Start\n[[mirror-photo-0]]\n[[mirror-photo-1]]\nEnd",
                                            inlineStyleData: nil, current: [b, c], stored: [a, b])
        #expect(mapped.text == "Start\n[[mirror-photo-1]]\n\nEnd")
    }

    @Test func aDroppedPhotoMovesLaterStylesBackOneCharacter() throws {
        let a = Data("photo-a".utf8), c = Data("photo-c".utf8)
        // "X\n" + new photo (1 char) + "\n" + "Bold": bold starts at 4 in inline units.
        let bold = InlineStyleRange(location: 4, length: 4, bold: true, italic: false, underline: false,
                                    strikethrough: false, highlightIndex: nil)
        let data = try JSONEncoder().encode(InlineStyleDocument(ranges: [bold]))
        let mapped = EditDraftPhotos.mapped(text: "X\n[[mirror-photo-1]]\nBold\n[[mirror-photo-0]]",
                                            inlineStyleData: data, current: [a, c], stored: [a])
        #expect(mapped.text == "X\n\nBold\n[[mirror-photo-0]]")
        let ranges = try JSONDecoder().decode(InlineStyleDocument.self, from: try #require(mapped.inlineStyleData)).ranges
        #expect(ranges.first?.location == 3)
        #expect(ranges.first?.length == 4)
    }

    // MARK: L5

    @Test func writtenTodayIsWorkedOutForTheDayAsked() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/London")!
        let evening = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 21))!
        let nextMorning = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 8))!
        let counts = ["2026-12-07": 1, "2026-12-08": 2]
        let then = WidgetShared.writingStatus(countByDay: counts, now: evening, calendar: cal)
        #expect(then.wroteToday && then.streak == 2)
        let now = WidgetShared.writingStatus(countByDay: counts, now: nextMorning, calendar: cal)
        #expect(!now.wroteToday && now.streak == 2)
        let twoDaysOn = cal.date(byAdding: .day, value: 2, to: nextMorning)!
        #expect(WidgetShared.writingStatus(countByDay: counts, now: twoDaysOn, calendar: cal).streak == 0)
    }

    // MARK: Gap 4

    @Test func readyNoticesOpenWhatIsReady() {
        #expect(NotificationService.openLink(identifier: "mirror.weeklyDigest", body: "x") == "mirror://insights")
        #expect(NotificationService.openLink(identifier: "mirror.monthlyReport", body: "x") == "mirror://monthly-report")
        #expect(NotificationService.openLink(identifier: "mirror.firstNudge", body: "x") == "mirror://insights")
        #expect(NotificationService.openLink(identifier: "mirror.dailyNudge", body: "Your daily reflection is ready.") == "mirror://insights")
        #expect(NotificationService.openLink(identifier: "mirror.dailyNudge", body: NotificationService.writePromptBody) == "mirror://write")
        #expect(NotificationService.openLink(identifier: "mirror.moodCheckIn", body: "x") == nil)
    }
}
