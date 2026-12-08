import Foundation
import SwiftData
import Testing
@testable import mirror

/// When the mood check-in opens by itself (iPhone on coming back; Mac at the time or on coming
/// back, backlog 19). Synthetic text only.
@Suite("Mood check-in prompt")
@MainActor
struct MoodCheckInPromptTests {
    private final class Containers { var all: [ModelContainer] = [] }
    private let containers = Containers()

    private func context() throws -> ModelContext {
        let config = ModelConfiguration(schema: MirrorModelContainer.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: MirrorModelContainer.schema, configurations: [config])
        containers.all.append(container)
        container.mainContext.autosaveEnabled = false
        return container.mainContext
    }

    private let calendar = Calendar.current
    private func at(_ hour: Int, _ minute: Int, daysAgo: Int = 0) -> Date {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: Date())!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
    }

    @Test func dueOnlyFromTheCheckInTime() {
        #expect(!MoodCheckInPrompt.isDue(now: at(8, 59), hour: 9, minute: 0, shownToday: false))
        #expect(MoodCheckInPrompt.isDue(now: at(9, 0), hour: 9, minute: 0, shownToday: false))
        #expect(MoodCheckInPrompt.isDue(now: at(22, 30), hour: 9, minute: 0, shownToday: false))
    }

    @Test func shownTodayIsNotDueAgain() {
        #expect(!MoodCheckInPrompt.isDue(now: at(10, 30), hour: 9, minute: 0, shownToday: true))
        #expect(MoodCheckInPrompt.isDue(now: at(10, 30), hour: 9, minute: 0, shownToday: false))
    }

    @Test func nextTimeIsTodayWhileAheadElseTomorrow() throws {
        let morning = at(8, 0)
        #expect(MoodCheckInPrompt.nextTime(after: morning, hour: 9, minute: 15) == at(9, 15))
        let evening = at(21, 0)
        let next = try #require(MoodCheckInPrompt.nextTime(after: evening, hour: 9, minute: 15))
        #expect(next > evening)
        #expect(calendar.component(.hour, from: next) == 9 && calendar.component(.minute, from: next) == 15)
        #expect(!calendar.isDate(next, inSameDayAs: evening))
        // Exactly at the time: it's now, so the next one is tomorrow (the trigger already ran).
        #expect(MoodCheckInPrompt.nextTime(after: at(9, 15), hour: 9, minute: 15) != at(9, 15))
    }

    @Test func noMoodTodayWithNothingOrOnlyYesterday() throws {
        let context = try context()
        #expect(!MoodCheckInPrompt.hasMoodToday(context: context))
        context.insert(MoodCheckIn(mood: "Content", createdAt: at(12, 0, daysAgo: 1)))
        let old = Entry(text: "Synthetic: a slow walk home.", mood: "Peaceful", source: .typed)
        old.createdAt = at(18, 0, daysAgo: 1)
        context.insert(old)
        try context.save()
        #expect(!MoodCheckInPrompt.hasMoodToday(context: context))
    }

    @Test func aCheckInTodayCounts() throws {
        let context = try context()
        context.insert(MoodCheckIn(mood: "Anxious", createdAt: Date()))
        try context.save()
        #expect(MoodCheckInPrompt.hasMoodToday(context: context))
    }

    @Test func anEntryWithAMoodTodayCounts() throws {
        let context = try context()
        context.insert(Entry(text: "Synthetic: tea and a short list.", mood: "Grateful", source: .typed))
        try context.save()
        #expect(MoodCheckInPrompt.hasMoodToday(context: context))
    }

    @Test func aKeptOutEntryDoesNotAnswerHowYouAre() throws {
        let context = try context()
        let scratch = try JournalOrganizationStore.createCollection(name: "Synthetic scratch", keepOutOfInsights: true, in: context)
        let entry = Entry(text: "Synthetic: gate code and a grocery list.", mood: "Content", source: .typed)
        context.insert(entry)
        entry.collectionID = scratch.id
        try context.save()
        #expect(!MoodCheckInPrompt.hasMoodToday(context: context))
    }

    // MARK: - Shown today, shared across devices (iCloud key-value storage)

    private func zoned(_ zone: String, _ identifier: Calendar.Identifier = .gregorian) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// 2026-12-07 01:18 UTC: Sunday 6 December 5:18 PM in California, Monday 7 December 6:48 AM in India.
    private let moment = Date(timeIntervalSince1970: 1_796_606_280)

    private func date(_ day: Int, _ hour: Int, _ minute: Int, in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func shown(_ at: Date, now: Date, in calendar: Calendar, legacy: String? = nil) -> Bool {
        MoodCheckInShownDay.isShownToday(shownAt: at.timeIntervalSince1970, legacyDay: legacy, now: now, calendar: calendar)
    }

    @Test func shownMeansTheSameDayInThisDevicesCalendar() {
        let india = zoned("Asia/Kolkata")
        #expect(shown(moment, now: date(7, 22, 0, in: india), in: india))
        #expect(!shown(moment, now: date(8, 0, 30, in: india), in: india), "the next day asks again")
        #expect(!MoodCheckInShownDay.isShownToday(shownAt: 0, legacyDay: nil, now: moment, calendar: india), "never shown")
    }

    @Test func notNowOnAPhoneBehindKeepsTheMacQuiet() {
        let pacific = zoned("America/Los_Angeles"), india = zoned("Asia/Kolkata")
        // "Not now" on the iPhone at 5:18 PM on its 6th; the Mac, check-in at 6:00, is on its 7th.
        let stored = MoodCheckInShownDay.cloudMoment(stamping: moment, over: 0) ?? 0
        let macNow = date(7, 6, 48, in: india)
        let macMark = MoodCheckInShownDay.mergedMoment(local: 0, cloud: stored, now: macNow) ?? 0
        #expect(MoodCheckInShownDay.isShownToday(shownAt: macMark, legacyDay: nil, now: macNow, calendar: india))
        #expect(shown(moment, now: date(6, 21, 0, in: pacific), in: pacific), "the phone is done for its 6th")
    }

    @Test func aMacAheadDoesNotMakeThePhoneSkipItsNextDay() {
        let pacific = zoned("America/Los_Angeles"), india = zoned("Asia/Kolkata")
        // The Mac shows it at 6:00 AM on its 7th: 4:30 PM on the phone's 6th.
        let macMoment = date(7, 6, 0, in: india)
        #expect(shown(macMoment, now: date(6, 21, 0, in: pacific), in: pacific), "quiet the rest of its 6th")
        #expect(!shown(macMoment, now: date(7, 9, 30, in: pacific), in: pacific), "asks again on its 7th")
    }

    @Test func aTravellerAsksOnTheirNewDay() {
        // Shown at 9:00 on the 7th in India, then flown to California, where the 7th starts later.
        let india = zoned("Asia/Kolkata"), pacific = zoned("America/Los_Angeles")
        let shownAt = date(7, 9, 0, in: india)          // 6th, 7:30 PM in California
        #expect(!shown(shownAt, now: date(7, 10, 0, in: pacific), in: pacific), "their 7th in California is a new day")
    }

    @Test func aClockSetAheadCannotSilenceThePrompt() throws {
        let india = zoned("Asia/Kolkata")
        let now = date(7, 10, 0, in: india)
        let ahead = try #require(india.date(byAdding: .day, value: 90, to: now))
        // A moment stamped while the clock was 90 days ahead doesn't count today…
        #expect(!shown(ahead, now: now, in: india))
        // …isn't taken from iCloud, and a stamp now replaces it there and here.
        #expect(MoodCheckInShownDay.mergedMoment(local: 0, cloud: ahead.timeIntervalSince1970, now: now) == nil)
        #expect(MoodCheckInShownDay.cloudMoment(stamping: now, over: ahead.timeIntervalSince1970) == now.timeIntervalSince1970)
        let defaults = try #require(UserDefaults(suiteName: "MoodCheckInPromptTests.\(UUID().uuidString)"))
        defaults.set(ahead.timeIntervalSince1970, forKey: MoodCheckInShownDay.key)
        MoodCheckInShownDay.stamp(at: now, defaults: defaults, cloud: nil)
        #expect(defaults.double(forKey: MoodCheckInShownDay.key) == now.timeIntervalSince1970)
        // A few seconds of difference between two devices' clocks is still trusted.
        #expect(shown(now.addingTimeInterval(60), now: now, in: india))
    }

    @Test func iCloudKeepsTheNewerMoment() {
        let now = moment
        #expect(MoodCheckInShownDay.cloudMoment(stamping: now, over: now.timeIntervalSince1970 + 60) == nil, "a slightly later one stays")
        #expect(MoodCheckInShownDay.cloudMoment(stamping: now, over: now.timeIntervalSince1970 - 60) == now.timeIntervalSince1970)
        #expect(MoodCheckInShownDay.mergedMoment(local: now.timeIntervalSince1970, cloud: 0, now: now) == nil, "nothing in iCloud")
        #expect(MoodCheckInShownDay.mergedMoment(local: now.timeIntervalSince1970, cloud: now.timeIntervalSince1970 - 3600, now: now) == nil, "older stays out")
        #expect(MoodCheckInShownDay.mergedMoment(local: 0, cloud: now.timeIntervalSince1970 - 3600, now: now) == now.timeIntervalSince1970 - 3600)
    }

    @Test func theUpgradeDayStillCountsTheOldMark() throws {
        let now = Date()
        #expect(MoodCheckInShownDay.isShownToday(shownAt: 0, legacyDay: DateHelpers.dayIdentifier(for: now), now: now))
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        #expect(!MoodCheckInShownDay.isShownToday(shownAt: 0, legacyDay: DateHelpers.dayIdentifier(for: yesterday), now: now))
        // The first stamp drops the old mark.
        let defaults = try #require(UserDefaults(suiteName: "MoodCheckInPromptTests.\(UUID().uuidString)"))
        defaults.set(DateHelpers.dayIdentifier(for: now), forKey: MoodCheckInShownDay.legacyKey)
        MoodCheckInShownDay.stamp(at: now, defaults: defaults, cloud: nil)
        #expect(defaults.string(forKey: MoodCheckInShownDay.legacyKey) == nil)
        #expect(MoodCheckInShownDay.isShownToday(now: now, defaults: defaults, cloud: nil))
    }

    @Test func aChineseCalendarLeapMonthIsANewDay() throws {
        // Day strings sorted wrong in calendars whose month numbers repeat; the same-day test doesn't.
        let chinese = zoned("Asia/Shanghai", .chinese)
        let shownAt = try #require(chinese.date(from: DateComponents(year: 2025, month: 6, day: 10, hour: 9)))
        let monthLater = try #require(chinese.date(byAdding: .day, value: 30, to: shownAt))
        #expect(shown(shownAt, now: shownAt.addingTimeInterval(3600), in: chinese))
        #expect(!shown(shownAt, now: monthLater, in: chinese))
    }
}
