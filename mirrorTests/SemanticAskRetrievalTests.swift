import Testing
import Foundation
@testable import mirror

// Ask's retrieval switch (2026-10-08): EmbeddingGemma when installed and indexed, keyword search
// otherwise. Synthetic entries only.
@MainActor
struct SemanticAskRetrievalTests {

    private func journal(_ texts: [String]) -> [Entry] {
        texts.map { Entry(text: $0) }
    }

    @Test func withoutTheModelAskUsesKeywordSearch() async throws {
        try #require(!FileManager.default.fileExists(atPath: SemanticSearchService.modelFileURL().path),
                     "this test assumes the simulator has no downloaded embedding model")
        let entries = journal(["Bus was late.", "Went to the gym before work.", "Laundry day."])
        let found = await InsightService.askRelevantEntries(question: "When did I go to the gym?", newestFirst: entries)
        #expect(found.map(\.text) == SearchService.search(query: "When did I go to the gym?", in: entries, limit: 10).map(\.text))
    }

    @Test func embeddedTextIsTrimmedAndCapped() {
        let long = "  " + String(repeating: "a", count: SemanticSearchService.maxEmbeddedCharacters + 50) + "  "
        #expect(SemanticSearchService.embeddedText(long).count == SemanticSearchService.maxEmbeddedCharacters)
        #expect(SemanticSearchService.embeddedText("  walk  ") == "walk")
    }

    @Test func editedTextChangesTheHash() {
        #expect(SemanticSearchService.textHash("Went to the gym.") != SemanticSearchService.textHash("Went to the gym!"))
        #expect(SemanticSearchService.textHash("same") == SemanticSearchService.textHash("same"))
    }

    @Test func modelIsPinnedToTheMeasuredFile() {
        #expect(SemanticSearchService.modelSHA256.count == 64)
        #expect(SemanticSearchService.modelURL.lastPathComponent == SemanticSearchService.modelFileName)
        #expect(SemanticSearchService.modelURL.scheme == "https")
    }

    /// The download is opt-in: without an explicit yes (Ask's offer card or Settings), asking does
    /// nothing on the network.
    @Test func noDownloadStartsWithoutConsent() async throws {
        try #require(!SemanticSearchService.isModelOnDisk, "assumes no downloaded model on this simulator")
        let saved = SemanticSearchService.consent
        defer { SemanticSearchService.consent = saved }
        for answer in [SemanticSearchService.Consent.undecided, .declined] {
            SemanticSearchService.consent = answer
            await SemanticSearchService.shared.ensureModelDownloadStarted()
            #expect(await SemanticSearchService.shared.modelState == .absent, "\(answer)")
            #expect(await ModelDownloadManager.searchModel.state == .notStarted, "\(answer)")
        }
    }

    @Test func consentRoundTripsAndDefaultsToUndecided() {
        let saved = UserDefaults.standard.string(forKey: SemanticSearchService.consentKey)
        defer { UserDefaults.standard.set(saved, forKey: SemanticSearchService.consentKey) }
        UserDefaults.standard.removeObject(forKey: SemanticSearchService.consentKey)
        #expect(SemanticSearchService.consent == .undecided)
        SemanticSearchService.consent = .declined
        #expect(SemanticSearchService.consent == .declined)
        SemanticSearchService.consent = .accepted
        #expect(SemanticSearchService.consent == .accepted)
    }

    /// The vector index is sealed with the entries' content key: the bytes on disk are neither a
    /// readable plist nor contain the vector values, and they open back to the same index.
    @Test func indexIsSealedWithTheContentKey() throws {
        let id = UUID()
        let index = [id: SemanticSearchService.IndexRecord(textHash: "abc", vector: [0.25, -0.5, 0.125])]
        let sealed = try #require(SemanticSearchService.sealIndex(index))
        #expect((try? PropertyListDecoder().decode([UUID: SemanticSearchService.IndexRecord].self, from: sealed)) == nil)
        #expect(sealed.range(of: Data("abc".utf8)) == nil)
        let opened = try #require(SemanticSearchService.openIndex(sealed))
        #expect(opened[id]?.textHash == "abc")
        #expect(opened[id]?.vector == [0.25, -0.5, 0.125])
    }

    @Test func unsealedOrDamagedIndexIsRejected() throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let plaintext = try encoder.encode([UUID(): SemanticSearchService.IndexRecord(textHash: "x", vector: [1])])
        #expect(SemanticSearchService.openIndex(plaintext) == nil)
        var damaged = try #require(SemanticSearchService.sealIndex([:]))
        damaged[damaged.count - 1] ^= 0xFF
        #expect(SemanticSearchService.openIndex(damaged) == nil)
    }

    /// Inside a collection the index must cover the collection too, not only the journal: a new
    /// collection's entries can all be the journal's unindexed few (3.1.10 review).
    @Test func coverageCountsInsideTheCollection() {
        let ids = (0..<100).map { _ in UUID() }
        // 97 of 100 indexed: enough for the journal.
        var current = Array(repeating: true, count: 100)
        for i in 97..<100 { current[i] = false }
        #expect(SemanticSearchService.coversEnough(current: current, ids: ids, among: nil))
        // A collection of the 3 unindexed and 2 indexed entries: 40%, so keyword search instead.
        let collection = Set(ids[95..<100])
        #expect(!SemanticSearchService.coversEnough(current: current, ids: ids, among: collection))
        // A fully indexed collection still uses the index.
        #expect(SemanticSearchService.coversEnough(current: current, ids: ids, among: Set(ids[0..<10])))
        // A collection with no readable entries doesn't block the journal's check.
        #expect(SemanticSearchService.coversEnough(current: current, ids: ids, among: [UUID()]))
        // Too little of the journal indexed: never.
        #expect(!SemanticSearchService.coversEnough(current: Array(repeating: false, count: 10), ids: Array(ids[0..<10]), among: nil))
        #expect(!SemanticSearchService.coversEnough(current: [], ids: [], among: nil))
    }
}
