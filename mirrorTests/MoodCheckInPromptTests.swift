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
        #expect(!MoodCheckInPrompt.isDue(now: at(8, 59), hour: 9, minute: 0, shownDay: ""))
        #expect(MoodCheckInPrompt.isDue(now: at(9, 0), hour: 9, minute: 0, shownDay: ""))
        #expect(MoodCheckInPrompt.isDue(now: at(22, 30), hour: 9, minute: 0, shownDay: ""))
    }

    @Test func shownTodayIsNotDueAgainButYesterdayDoesNotCount() {
        let now = at(10, 30)
        #expect(!MoodCheckInPrompt.isDue(now: now, hour: 9, minute: 0, shownDay: DateHelpers.dayIdentifier(for: now)))
        #expect(MoodCheckInPrompt.isDue(now: now, hour: 9, minute: 0, shownDay: DateHelpers.dayIdentifier(for: at(10, 30, daysAgo: 1))))
    }

    @Test func aMarkLaterThanTodayCountsAsShown() throws {
        let now = at(10, 30)
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: now))
        #expect(!MoodCheckInPrompt.isDue(now: now, hour: 9, minute: 0, shownDay: DateHelpers.dayIdentifier(for: tomorrow)))
        // Stamping today can't replace a later mark from another device, and it stays not due.
        let defaults = try #require(UserDefaults(suiteName: "MoodCheckInPromptTests.\(UUID().uuidString)"))
        defaults.set(DateHelpers.dayIdentifier(for: tomorrow), forKey: MoodCheckInShownDay.key)
        MoodCheckInShownDay.stamp(at: now, defaults: defaults, cloud: nil)
        #expect(defaults.string(forKey: MoodCheckInShownDay.key) == DateHelpers.dayIdentifier(for: tomorrow), "the later mark stays")
        #expect(!MoodCheckInPrompt.isDue(now: now, hour: 9, minute: 0, shownDay: defaults.string(forKey: MoodCheckInShownDay.key) ?? ""))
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

    @Test func theLaterDayWins() {
        #expect(MoodCheckInShownDay.later("2026-12-06", "2026-12-07") == "2026-12-07")
        #expect(MoodCheckInShownDay.later("2026-12-07", "2026-12-06") == "2026-12-07")
        #expect(MoodCheckInShownDay.later(nil, "2026-12-07") == "2026-12-07")
        #expect(MoodCheckInShownDay.later("", nil) == nil)
        #expect(MoodCheckInShownDay.later("2026-09-30", "2026-10-01") == "2026-10-01", "month boundary sorts as text")
    }

    @Test func stampAndPullKeepTheLaterDayLocally() throws {
        let defaults = try #require(UserDefaults(suiteName: "MoodCheckInPromptTests.\(UUID().uuidString)"))
        let ist = zoned("Asia/Kolkata")
        MoodCheckInShownDay.stamp(at: moment, defaults: defaults, cloud: nil, calendar: ist)
        #expect(defaults.string(forKey: MoodCheckInShownDay.key) == "2026-12-07")
        MoodCheckInShownDay.pull(defaults: defaults, cloud: nil, calendar: ist)
        #expect(defaults.string(forKey: MoodCheckInShownDay.key) == "2026-12-07", "no cloud: unchanged")
    }

    // MARK: - Devices in different time zones (iPhone on US Pacific, Mac on India time)

    private func zoned(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// 2026-12-07 01:18 UTC: Sunday 6 December 5:18 PM in California, Monday 7 December 6:48 AM in India.
    private let moment = Date(timeIntervalSince1970: 1_796_606_280)

    private func date(_ day: Int, _ hour: Int, _ minute: Int, in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func oneMomentIsEachDevicesOwnDay() {
        #expect(MoodCheckInShownDay.day(of: moment, calendar: zoned("America/Los_Angeles")) == "2026-12-06")
        #expect(MoodCheckInShownDay.day(of: moment, calendar: zoned("Asia/Kolkata")) == "2026-12-07")
    }

    @Test func notNowOnAPhoneBehindKeepsTheMacQuiet() {
        let pacific = zoned("America/Los_Angeles"), india = zoned("Asia/Kolkata")
        // "Not now" on the iPhone at 5:18 PM on its 6th; the Mac, check-in at 6:00, is on its 7th.
        #expect(MoodCheckInShownDay.day(of: moment, calendar: pacific) == "2026-12-06")
        let stored = MoodCheckInShownDay.cloudMoment(stamping: moment, over: 0)
        #expect(stored == moment.timeIntervalSince1970)
        let macDay = MoodCheckInShownDay.mergedDay(local: "2026-12-06", cloudMoment: stored ?? 0, calendar: india)
        #expect(macDay == "2026-12-07")
        #expect(!MoodCheckInPrompt.isDue(now: date(7, 6, 48, in: india), hour: 6, minute: 0,
                                         shownDay: macDay ?? "", calendar: india), "the Mac stays quiet")
    }

    @Test func aMacAheadDoesNotMakeThePhoneSkipItsNextDay() {
        let pacific = zoned("America/Los_Angeles"), india = zoned("Asia/Kolkata")
        // The Mac shows it at 6:00 AM on its 7th: 4:30 PM on the phone's 6th.
        let macMoment = date(7, 6, 0, in: india)
        let stored = MoodCheckInShownDay.cloudMoment(stamping: macMoment, over: 0) ?? 0
        let phoneDay = MoodCheckInShownDay.mergedDay(local: nil, cloudMoment: stored, calendar: pacific)
        #expect(phoneDay == "2026-12-06", "shown on the phone's 6th")
        #expect(!MoodCheckInPrompt.isDue(now: date(6, 21, 0, in: pacific), hour: 9, minute: 0,
                                         shownDay: phoneDay ?? "", calendar: pacific), "quiet the rest of its 6th")
        #expect(MoodCheckInPrompt.isDue(now: date(7, 9, 30, in: pacific), hour: 9, minute: 0,
                                        shownDay: phoneDay ?? "", calendar: pacific), "asks again on its 7th")
    }

    @Test func iCloudKeepsTheLaterMoment() {
        #expect(MoodCheckInShownDay.cloudMoment(stamping: moment, over: moment.timeIntervalSince1970 + 60) == nil)
        #expect(MoodCheckInShownDay.cloudMoment(stamping: moment, over: moment.timeIntervalSince1970 - 60) == moment.timeIntervalSince1970)
        #expect(MoodCheckInShownDay.mergedDay(local: "2026-12-07", cloudMoment: 0) == nil, "nothing in iCloud")
        #expect(MoodCheckInShownDay.mergedDay(local: "2026-12-08", cloudMoment: moment.timeIntervalSince1970,
                                              calendar: zoned("Asia/Kolkata")) == nil, "a later local day stays")
    }
}
