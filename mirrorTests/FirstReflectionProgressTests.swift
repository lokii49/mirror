import Testing
import Foundation
@testable import mirror

/// Entries' first-reflection card (3.1.13): which stage shows, from counts and dates only.
struct FirstReflectionProgressTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func stage(entries: Int = 1, readable: Int = 1, reflections: [Date] = [], modelNeeded: Bool = false,
                       later: Bool = false, active: Bool = false, seen: Bool = false) -> FirstReflectionProgress.Stage? {
        FirstReflectionProgress.stage(entryCount: entries, readableCount: readable, realReflectionDates: reflections,
                                      modelNeeded: modelNeeded, downloadLater: later, downloadActive: active,
                                      readySeen: seen, now: now)
    }

    @Test func noEntriesShowsNothing() {
        #expect(stage(entries: 0, readable: 0) == nil)
    }

    @Test func countsDownToTheFirstReflection() {
        #expect(stage(entries: 1, readable: 1) == .needsEntries(remaining: 2, offersDownload: false))
        #expect(stage(entries: 2, readable: 2) == .needsEntries(remaining: 1, offersDownload: false))
        // A photo-only entry doesn't count.
        #expect(stage(entries: 2, readable: 1) == .needsEntries(remaining: 2, offersDownload: false))
    }

    @Test func offersTheDownloadOnlyWhenTheModelIsMissing() {
        #expect(stage(modelNeeded: true) == .needsEntries(remaining: 2, offersDownload: true))
        #expect(stage(modelNeeded: false) == .needsEntries(remaining: 2, offersDownload: false))
    }

    @Test func laterHidesTheOfferButNotARunningDownload() {
        #expect(stage(modelNeeded: true, later: true) == .needsEntries(remaining: 2, offersDownload: false))
        #expect(stage(modelNeeded: true, later: true, active: true) == .needsEntries(remaining: 2, offersDownload: true))
    }

    @Test func threeEntriesWithoutTheModelWaitForIt() {
        #expect(stage(entries: 3, readable: 3, modelNeeded: true) == .waitingForModel)
        // With the model there, Insights shows the reflection's progress; nothing here.
        #expect(stage(entries: 3, readable: 3, modelNeeded: false) == nil)
    }

    @Test func readyUntilSeenAndOnlyForARecentFirstReflection() {
        let recent = now.addingTimeInterval(-3600)
        #expect(stage(entries: 3, readable: 3, reflections: [recent]) == .ready)
        #expect(stage(entries: 3, readable: 3, reflections: [recent], seen: true) == nil)
        // An older first reflection (an existing journal on a new phone): nothing.
        let old = now.addingTimeInterval(-4 * 24 * 3600)
        #expect(stage(entries: 3, readable: 3, reflections: [old, recent]) == nil)
    }

    @Test func aLongJournalNeverShowsIt() {
        #expect(stage(entries: FirstReflectionProgress.entryCountLimit + 1, readable: 3, modelNeeded: true) == nil)
    }
}
