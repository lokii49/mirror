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
        MoodCheckInShownDay.stamp(DateHelpers.dayIdentifier(for: now), defaults: defaults, cloud: nil)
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
        MoodCheckInShownDay.stamp("2026-12-07", defaults: defaults, cloud: nil)
        #expect(defaults.string(forKey: MoodCheckInShownDay.key) == "2026-12-07")
        MoodCheckInShownDay.pull(defaults: defaults, cloud: nil)
        #expect(defaults.string(forKey: MoodCheckInShownDay.key) == "2026-12-07", "no cloud: unchanged")
    }
}
