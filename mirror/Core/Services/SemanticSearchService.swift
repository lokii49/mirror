import CryptoKit
import Foundation
import SwiftLlama

/// Ask's semantic retrieval (2026-10-08): EmbeddingGemma v1 300M (Q8_0 GGUF) through SwiftLlama's
/// `LlamaEmbedder`, measured in tools/llmrig/retrieval. The one-time model download
/// (`ModelDownloadManager.searchModel`: background, pause/resume, any network, like Gemma) happens
/// only after the user agrees, in Ask's offer card or in Settings > Smarter Ask search (`consent`).
/// Until the model is installed and the index covers the journal, Ask keeps using
/// `SearchService.search`.
///
/// Privacy: entry text never leaves the device. The download sends no journal data. Vectors are
/// derived from journal text, so they live only in Application Support: excluded from backups,
/// never in SwiftData/CloudKit, and never logged.
actor SemanticSearchService {
    static let shared = SemanticSearchService()

    // MARK: Model

    static let modelFileName = "embeddinggemma-300M-Q8_0.gguf"
    /// Own static host (owner decision 2026-10-08). Must serve exactly the file below.
    static let modelURL = URL(string: "https://models.mirrornotes.org/embeddinggemma/embeddinggemma-300M-Q8_0.gguf")!
    /// SHA-256 of ggml-org/embeddinggemma-300M-GGUF `embeddinggemma-300M-Q8_0.gguf` (333,590,944 bytes).
    static let modelSHA256 = "b5ce9d77a3fc4b3b39ccb5643c36777911cc4eb46a66962eadfa3f5f60490d63"
    static let queryPrefix = "task: search result | query: "
    static let documentPrefix = "title: none | text: "
    /// Characters of an entry that are embedded. 2,048 tokens fit far more, but long entries are
    /// truncated anyway so one pass stays bounded; the rig's entries were 1-3 sentences.
    static let maxEmbeddedCharacters = 4_000
    /// Ask switches to semantic retrieval only when the index covers this share of readable entries.
    static let minimumCoverage = 0.95

    /// Whether the model is on disk. The download's own progress, pause and failures live in
    /// `ModelDownloadManager.searchModel`, which only moves a file here after its hash matched.
    enum ModelState: Equatable {
        case absent, installed
    }

    /// The user's per-device answer to "download the search model?". Nothing downloads before
    /// `.accepted`; `.declined` hides Ask's offer card (Settings can still turn it on).
    enum Consent: String {
        case undecided = "", accepted, declined
    }

    static let consentKey = "smartAskSearchConsent"
    static let modelByteCount: Int64 = 333_590_944
    /// "333.6 MB", with a no-break space so a translated sentence never wraps between number and unit.
    static var modelSizeText: String {
        ByteCountFormatter.string(fromByteCount: modelByteCount, countStyle: .file)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    nonisolated static var consent: Consent {
        get { Consent(rawValue: UserDefaults.standard.string(forKey: consentKey) ?? "") ?? .undecided }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: consentKey) }
    }

    /// Cheap check for views: the model file is on disk (the actor's `modelState` is authoritative).
    nonisolated static var isModelOnDisk: Bool {
        (try? FileManager.default.fileExists(atPath: modelFileURL().path)) == true
    }

    var modelState: ModelState { Self.isModelOnDisk ? .installed : .absent }
    private var index: [UUID: IndexRecord]
    private var backfillTask: Task<Void, Never>?

    private init() {
        index = (try? Self.loadIndex()) ?? [:]
    }

    static func modelFileURL() throws -> URL {
        try LocalLLMService.modelDirectory().appendingPathComponent(modelFileName)
    }

    /// Starts the download right after the user agrees (Ask's card). Never called without a tap:
    /// the download may use mobile data. A download the user paused stays paused.
    func ensureModelDownloadStarted() async {
        guard Self.consent == .accepted, !Self.isModelOnDisk else { return }
        await MainActor.run { ModelDownloadManager.searchModel.startIfIdle() }
    }

    /// Settings > Smarter Ask search > Remove: deletes the model and every stored vector.
    func removeModel() async {
        backfillTask?.cancel()
        await MainActor.run { ModelDownloadManager.searchModel.removeInstalledModel() }
        try? FileManager.default.removeItem(at: Self.indexURL())
        try? FileManager.default.removeItem(at: Self.legacyPlaintextIndexURL())
        index = [:]
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Index

    /// What the index needs from an entry, copied off the main actor's SwiftData objects.
    struct Document: Sendable {
        let id: UUID
        let text: String
    }

    struct IndexRecord: Codable {
        let textHash: String
        let vector: [Float]
    }

    /// The index is sealed with the same Keychain key as entry text (`MirrorEncryption`, AES-GCM):
    /// vectors are derived from journal text and can leak some of it, so they get the entries'
    /// protection, not just iOS file protection (which is weaker still on the Mac).
    private static func indexDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = appSupport.appendingPathComponent("Mirror", isDirectory: true).appendingPathComponent("Index", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func indexURL() throws -> URL {
        try indexDirectory().appendingPathComponent("entry-embeddings.sealed")
    }

    /// Pre-encryption dev builds (2026-10-08) wrote the index unsealed under this name.
    private static func legacyPlaintextIndexURL() throws -> URL {
        try indexDirectory().appendingPathComponent("entry-embeddings.plist")
    }

    /// The index as a sealed blob, or nil when the content key isn't available (nothing is written then).
    static func sealIndex(_ index: [UUID: IndexRecord]) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let plain = try? encoder.encode(index) else { return nil }
        return MirrorEncryption.sealData(plain)
    }

    /// nil when the blob can't be opened (key unavailable, or not a sealed index); the index is then rebuilt.
    static func openIndex(_ sealed: Data) -> [UUID: IndexRecord]? {
        guard let plain = MirrorEncryption.openData(sealed) else { return nil }
        return try? PropertyListDecoder().decode([UUID: IndexRecord].self, from: plain)
    }

    private static func loadIndex() throws -> [UUID: IndexRecord] {
        if let legacy = try? legacyPlaintextIndexURL() { try? FileManager.default.removeItem(at: legacy) }
        guard let index = openIndex(try Data(contentsOf: indexURL())) else {
            try? FileManager.default.removeItem(at: indexURL())
            return [:]
        }
        return index
    }

    private func saveIndex() throws {
        guard let sealed = Self.sealIndex(index) else { return }
        var url = try Self.indexURL()
        try sealed.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    static func embeddedText(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxEmbeddedCharacters))
    }

    static func textHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// At least `minimumCoverage` of the documents are indexed and current, and of those in
    /// `among` too when Ask is limited to a collection. `current[i]` is `ids[i]`'s state.
    nonisolated static func coversEnough(current: [Bool], ids: [UUID], among: Set<UUID>?) -> Bool {
        func enough(_ states: [Bool]) -> Bool {
            states.isEmpty || Double(states.filter { $0 }.count) / Double(states.count) >= minimumCoverage
        }
        guard !current.isEmpty, enough(current) else { return false }
        guard let among else { return true }
        return enough(zip(ids, current).filter { among.contains($0.0) }.map(\.1))
    }

    private func isCurrent(_ document: Document) -> Bool {
        index[document.id]?.textHash == Self.textHash(Self.embeddedText(document.text))
    }

    /// Embeds every document that's missing or edited since, drops vectors of deleted entries, and
    /// saves. Loads the embedder for the pass and releases it after, so it never sits in memory next
    /// to Gemma longer than one pass.
    func refresh(_ documents: [Document]) async {
        guard modelState == .installed else { return }
        // One pass at a time. The task clears `backfillTask` itself before it finishes, so a caller
        // that waited never sees the finished task again (2026-10-08: re-checking a finished task
        // that hadn't been cleared yet recursed without end, and iOS killed the app mid-backfill).
        while let running = backfillTask {
            await running.value
        }
        let task = Task {
            await runRefresh(documents)
            backfillTask = nil
        }
        backfillTask = task
        await task.value
    }

    private func runRefresh(_ documents: [Document]) async {
        let live = Set(documents.map(\.id))
        index = index.filter { live.contains($0.key) }
        let stale = documents.filter { !isCurrent($0) }
        guard !stale.isEmpty else {
            try? saveIndex()
            return
        }
        // A model that won't load (memory pressure) is skipped this pass, not downloaded again.
        // llama.cpp logs to stderr by default; silence it before loading, as the Gemma path does.
        LlamaLog.silence()
        guard let embedder = try? LlamaEmbedder(path: Self.modelFileURL().path) else { return }
        for (count, document) in stale.enumerated() {
            if Task.isCancelled { break }
            let text = Self.embeddedText(document.text)
            do {
                let vector = try Self.embed(Self.documentPrefix + text, with: embedder)
                index[document.id] = IndexRecord(textHash: Self.textHash(text), vector: vector)
            } catch LlamaError.gpuUnavailable {
                break   // backgrounded (LlamaGPUGate): the rest waits for the next pass
            } catch {
                continue
            }
            if count % 50 == 49 { try? saveIndex() }
        }
        try? saveIndex()
    }

    /// `LlamaEmbedder.embed`, halving text that's over the token limit instead of failing.
    private static func embed(_ text: String, with embedder: LlamaEmbedder) throws -> [Float] {
        var text = text
        while true {
            do {
                return try embedder.embed(text)
            } catch LlamaEmbedder.EmbedderError.tooLong {
                guard text.count > 64 else { throw LlamaEmbedder.EmbedderError.tooLong(tokens: 0, limit: embedder.maxTokens) }
                text = String(text.prefix(text.count / 2))
            }
        }
    }

    // MARK: Search

    /// The `limit` documents closest to `question`, best first, or nil when Ask should use keyword
    /// search instead: no model yet, or the index doesn't cover enough of the journal (a backfill
    /// is started for next time). `documents` must be the readable entries, newest first; ties keep
    /// that order. `among` (Ask inside one collection) ranks only those ids; the index still goes
    /// by every document, since a refresh drops vectors of documents it isn't given. Coverage must
    /// hold for the journal and for the collection: a new collection's entries can all sit in the
    /// journal's unindexed 5%, and ranking only its indexed few would miss the rest.
    ///
    /// `maintainsIndex` false ranks against the index as it is and never refreshes it: for a
    /// caller holding only part of the journal (the Mac reader's "Related entries", its 300 newest
    /// entries). A refresh from such a list dropped every other entry's vector, so Ask then fell
    /// below coverage and back to keywords (audit H7, 2026-12-09). Ask, which passes the whole
    /// readable journal, keeps the index up to date.
    func search(question: String, in documents: [Document], limit: Int, among: Set<UUID>? = nil,
                maintainsIndex: Bool = true) async -> [UUID]? {
        guard modelState == .installed, !documents.isEmpty else { return nil }
        let current = documents.map(isCurrent)
        let covered = current.filter { $0 }.count
        guard Self.coversEnough(current: current, ids: documents.map(\.id), among: among) else {
            if maintainsIndex { Task { await refresh(documents) } }
            return nil
        }
        // llama.cpp logs to stderr by default; silence it before loading, as the Gemma path does.
        LlamaLog.silence()
        guard let embedder = try? LlamaEmbedder(path: Self.modelFileURL().path),
              let query = try? Self.embed(Self.queryPrefix + question, with: embedder) else { return nil }
        let scored: [(index: Int, id: UUID, score: Float)] = documents.enumerated().compactMap { position, document in
            guard among?.contains(document.id) ?? true, isCurrent(document), let record = index[document.id] else { return nil }
            return (position, document.id, zip(query, record.vector).reduce(0) { $0 + $1.0 * $1.1 })
        }
        let ranked = scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        let result = ranked.prefix(limit).map(\.id)
        // Entries written since the last pass get indexed in the background for the next question.
        if maintainsIndex, covered < documents.count { Task { await refresh(documents) } }
        return result
    }

    /// How close each of `sentences` is to `question`, scored as `search` scores entries, or nil
    /// when the model isn't installed or won't load. English Ask on Gemma shows the closest one
    /// (`InsightService.rankedAskAnswer`). Sentences aren't stored: they're embedded per question
    /// (0.75–1.0 s for ~48 on an iPhone 14 Pro, tools/llmrig/ask/RUBRIC.md).
    func sentenceScores(question: String, sentences: [String]) async -> [Float]? {
        guard modelState == .installed, !sentences.isEmpty else { return nil }
        LlamaLog.silence()
        guard let embedder = try? LlamaEmbedder(path: Self.modelFileURL().path),
              let query = try? Self.embed(Self.queryPrefix + question, with: embedder) else { return nil }
        var scores: [Float] = []
        for sentence in sentences {
            guard let vector = try? Self.embed(Self.documentPrefix + sentence, with: embedder) else { return nil }
            scores.append(zip(query, vector).reduce(0) { $0 + $1.0 * $1.1 })
        }
        return scores
    }
}
