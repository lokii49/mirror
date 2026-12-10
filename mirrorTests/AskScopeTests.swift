import Testing
import Foundation
@testable import mirror

// Ask inside one collection (3.1.10, backlog 13): only the collection's entries are found, quoted or
// sent as background; the semantic index keeps covering the whole journal. Synthetic entries only.
extension SharedLLMState {
    @Suite(.serialized)
    @MainActor
    struct AskScopeTests {

        private func entry(_ text: String, day: Int, mood: String = "Content") -> Entry {
            let e = Entry(text: text, mood: mood)
            e.createdAt = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: day, hour: 12))!
            return e
        }

        /// Twelve newer gym entries outside the collection, one older gym entry inside it.
        private func journal() -> (all: [Entry], trip: Entry, tripIDs: Set<UUID>) {
            var all = (0..<12).map { entry("Gym session \($0) before work, legs were sore after.", day: 28 - $0) }
            let trip = entry("Found a hotel gym in Lisbon and ran on the treadmill by the window.", day: 3)
            let harbour = entry("The harbour was quiet at six and the boats barely moved.", day: 2, mood: "Peaceful")
            all += [trip, harbour]
            return (all, trip, [trip.id, harbour.id])
        }

        private func withGemma<T>(_ body: () async throws -> T) async rethrows -> T {
            LocalLLMService.forceGemmaForTesting = true
            LocalLLMService.generateInterceptForTesting = { _, _, _, _ in ("x", .gemma) }
            defer {
                LocalLLMService.forceGemmaForTesting = false
                LocalLLMService.generateInterceptForTesting = nil
            }
            return try await body()
        }

        @Test func retrievalStaysInsideTheCollection() async {
            let (all, trip, tripIDs) = journal()
            let newestFirst = all.sorted { $0.createdAt > $1.createdAt }
            let found = await InsightService.askRelevantEntries(question: "When did I go to the gym?", newestFirst: newestFirst, within: tripIDs)
            #expect(found.contains { $0.id == trip.id }, "an in-collection entry below the journal's top 10 is still found")
            #expect(found.allSatisfy { tripIDs.contains($0.id) })
        }

        @Test func noScopeIsUnchanged() async {
            let (all, _, _) = journal()
            let newestFirst = all.sorted { $0.createdAt > $1.createdAt }
            // With Smart Search's model on disk, the first search starts indexing in the background
            // and the second one would rank by meaning: index first so both take the same path.
            if SemanticSearchService.isModelOnDisk {
                await SemanticSearchService.shared.refresh(newestFirst.map { SemanticSearchService.Document(id: $0.id, text: $0.insightContext) })
            }
            let plain = await InsightService.askRelevantEntries(question: "When did I go to the gym?", newestFirst: newestFirst)
            let nilScope = await InsightService.askRelevantEntries(question: "When did I go to the gym?", newestFirst: newestFirst, within: nil)
            #expect(plain.map(\.id) == nilScope.map(\.id))
        }

        @Test func scopedAnswerQuotesOnlyTheCollection() async throws {
            let (all, _, tripIDs) = journal()
            let (text, _) = try await withGemma {
                try await InsightService.ask(question: "When did I go to the gym?", entries: all,
                                             scope: .init(name: "Trips", entryIDs: tripIDs))
            }
            #expect(text.contains("Lisbon") || text.contains("harbour"), "\(text)")
            #expect(!text.contains("Gym session"), "\(text)")
        }

        @Test func emptyCollectionSaysSoWithItsName() async throws {
            let (all, _, _) = journal()
            let (text, _) = try await withGemma {
                try await InsightService.ask(question: "How was the dentist?", entries: all,
                                             scope: .init(name: "Trips", entryIDs: []))
            }
            #expect(text == "You haven't written about this in Trips yet.")
            #expect(InsightService.isScopedAskNoAnswer(text, name: "Trips"))
        }

        @Test func emptyCollectionInAnUnsupportedLanguageGetsTheLanguageNotice() async throws {
            let (all, _, _) = journal()
            let (text, _) = try await withGemma {
                try await InsightService.ask(question: "Hoe ging het deze zomer met mijn moestuin en de tomaten in de achtertuin?",
                                             entries: all, scope: .init(name: "Trips", entryIDs: []))
            }
            #expect(text == InsightService.dailyNudgeUnsupportedLanguageNotice)
        }

        @Test func unscopedNoAnswerIsUnchanged() async throws {
            let (text, _) = try await withGemma {
                try await InsightService.ask(question: "How is my guitar practice going?", entries: [Entry(text: "Tired.", mood: "Drained")])
            }
            #expect(text == "You haven't written about this yet.")
        }

        @Test func scopedNoAnswerFollowsTheAnswerLanguage() {
            #expect(InsightService.askNoAnswerLanguage("Darüber hast du noch nicht geschrieben.") == "de")
            #expect(InsightService.askNoAnswerLanguage("You haven't written about exercise yet.") == "en")
            #expect(InsightService.askNoAnswerLanguage("On 2 Nov, you wrote, \"The harbour was quiet at six.\"") == nil)
            #expect(InsightService.scopedAskNoAnswer(name: "Reisen", languageCode: "de") == "Darüber hast du in Reisen noch nicht geschrieben.")
            #expect(InsightService.scopedAskNoAnswer(name: "100% Arbeit", languageCode: "xx") == "You haven't written about this in 100% Arbeit yet.")
        }

        /// With Smart Search's model on the simulator: a scoped search ranks only the collection, and
        /// the index still covers the whole journal afterwards (an unscoped search isn't sent back to
        /// keyword search for low coverage).
        @Test(.enabled(if: SemanticSearchService.isModelOnDisk))
        func semanticScopeKeepsTheWholeIndex() async throws {
            let (all, trip, tripIDs) = journal()
            let documents = all.sorted { $0.createdAt > $1.createdAt }.map { SemanticSearchService.Document(id: $0.id, text: $0.insightContext) }
            await SemanticSearchService.shared.refresh(documents)
            let scoped = try #require(await SemanticSearchService.shared.search(question: "When did I go to the gym?", in: documents, limit: 10, among: tripIDs))
            #expect(Set(scoped) == tripIDs)
            #expect(scoped.first == trip.id)
            let unscoped = try #require(await SemanticSearchService.shared.search(question: "When did I go to the gym?", in: documents, limit: 10))
            #expect(unscoped.count == 10)
        }

        /// The Mac reader's "Related entries" searches its 300 newest entries only. Its search must
        /// not refresh the index from that list: that dropped every other entry's vector, and Ask's
        /// next search over the whole journal fell back to keywords for low coverage (audit H7).
        @Test(.enabled(if: SemanticSearchService.isModelOnDisk))
        func partialSearchLeavesTheIndexWhole() async throws {
            let (all, _, _) = journal()
            let documents = all.sorted { $0.createdAt > $1.createdAt }.map { SemanticSearchService.Document(id: $0.id, text: $0.insightContext) }
            await SemanticSearchService.shared.refresh(documents)
            // A few indexed entries plus one written since: below coverage, so no ranking.
            let partial = Array(documents.prefix(3)) + [SemanticSearchService.Document(id: UUID(), text: "A synthetic note written just now about the harbour.")]
            let related = await SemanticSearchService.shared.search(question: "harbour", in: partial, limit: 3, maintainsIndex: false)
            #expect(related == nil)
            try await Task.sleep(for: .seconds(3))   // a refresh, if one had started, would be done
            let whole = await SemanticSearchService.shared.search(question: "When did I go to the gym?", in: documents, limit: 10)
            #expect(whole?.count == 10, "The whole journal must still be covered")
        }
    }
}
