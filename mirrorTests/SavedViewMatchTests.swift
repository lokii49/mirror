import Testing
import Foundation
@testable import mirror

/// The Mac sidebar highlights the saved view the list shows (3.1.10, backlog 18): a view opened
/// as saved must match, and any change to its filters, search or sort must not.
struct SavedViewMatchTests {
    private func payload(_ criteria: EntryFilterCriteria, query: String = "", sort: String = "Newest First") -> SavedEntryView.Payload {
        .init(name: "View", query: query, criteria: SavedCriteria(criteria), sort: sort)
    }

    @Test func twoMoodViewMatchesAfterOpening() {
        var filters = EntryFilterCriteria()
        filters.moods = ["Drained", "Anxious"]
        filters.collection = .collection(UUID())
        let view = payload(filters)
        let opened = view.criteria.criteria()
        #expect(view.isShown(filters: opened, query: "", sort: "Newest First"))
    }

    @Test func relativeDateViewMatchesAfterOpening() {
        var filters = EntryFilterCriteria()
        filters.dateScope = .thisMonth
        filters.moods = ["Sad"]
        let view = payload(filters)
        #expect(view.isShown(filters: view.criteria.criteria(), query: "", sort: "Newest First"))
    }

    @Test func fixedRangeViewMatchesAfterOpening() {
        var filters = EntryFilterCriteria()
        filters.dateScope = .range
        filters.startDate = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 1))
        filters.endDate = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 30))
        let view = payload(filters)
        #expect(view.isShown(filters: view.criteria.criteria(), query: "", sort: "Newest First"))
    }

    @Test func anyChangeStopsMatching() {
        var filters = EntryFilterCriteria()
        filters.moods = ["Anxious"]
        let view = payload(filters, query: "walk")
        var changed = view.criteria.criteria()
        changed.moods.insert("Sad")
        #expect(!view.isShown(filters: changed, query: "walk", sort: "Newest First"))
        #expect(!view.isShown(filters: view.criteria.criteria(), query: "walks", sort: "Newest First"))
        #expect(!view.isShown(filters: view.criteria.criteria(), query: "walk", sort: "Oldest First"))
        var otherCollection = view.criteria.criteria()
        otherCollection.collection = .unfiled
        #expect(!view.isShown(filters: otherCollection, query: "walk", sort: "Newest First"))
    }

    @Test func aViewThatSavedNothingNeverLightsUp() {
        let view = payload(EntryFilterCriteria())
        #expect(!view.isShown(filters: EntryFilterCriteria(), query: "", sort: "Newest First"))
    }

    @Test func aSearchOnlyViewMatches() {
        let view = payload(EntryFilterCriteria(), query: "walk")
        #expect(view.isShown(filters: EntryFilterCriteria(), query: "walk", sort: "Newest First"))
    }
}
