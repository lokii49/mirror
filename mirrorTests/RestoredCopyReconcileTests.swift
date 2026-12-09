import Testing
import SwiftData
import Foundation
@testable import mirror

/// Audit H3–H5 (2026-12-09): restored and imported copies beside the originals iCloud delivers.
/// Only the device that inserted a copy removes it, only that copy, and never writing edited
/// since. "The original arrives" is a second row with the same id inserted here. Synthetic text.
@Suite(.serialized)
@MainActor
struct RestoredCopyReconcileTests {
    private let defaults = UserDefaults(suiteName: "RestoredCopyReconcileTests")!

    private func makeContext() throws -> ModelContext {
        defaults.removePersistentDomain(forName: "RestoredCopyReconcileTests")
        let config = ModelConfiguration(schema: MirrorModelContainer.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return ModelContext(try ModelContainer(for: MirrorModelContainer.schema, configurations: config))
    }

    /// Inserts `copy` as this device's restored row (as `JournalSafety.restore` records it).
    private func restore(_ copy: Entry, in context: ModelContext) throws {
        context.insert(copy)
        try context.save()
        LocalJournalBackup.updateState(defaults) {
            $0.restoredEntryIDs.append(copy.persistentModelID)
            $0.restoredFingerprints = ($0.restoredFingerprints ?? [:]).merging([copy.id: copy.restoreFingerprint]) { _, new in new }
            $0.restoredAt = Date()
        }
    }

    private func original(of copy: Entry, text: String, in context: ModelContext) throws -> Entry {
        let original = Entry(text: text)
        original.id = copy.id
        original.createdAt = copy.createdAt
        context.insert(original)
        try context.save()
        return original
    }

    @Test func unchangedRestoredCopyGivesWayToItsOriginal() throws {
        let context = try makeContext()
        let copy = Entry(text: "A synthetic restored entry.")
        try restore(copy, in: context)
        let original = try original(of: copy, text: "A synthetic restored entry, edited on another device.", in: context)
        JournalSafety.reconcileRestoredCopies(in: context, defaults: defaults)
        let all = try context.fetch(FetchDescriptor<Entry>())
        #expect(all.map(\.persistentModelID) == [original.persistentModelID])
        #expect(LocalJournalBackup.loadState(defaults).restoredEntryIDs.isEmpty)
    }

    @Test func editedRestoredCopyBecomesItsOwnEntry() throws {
        let context = try makeContext()
        let copy = Entry(text: "A synthetic restored entry.")
        try restore(copy, in: context)
        copy.text = "A synthetic restored entry, with words added after the restore."
        try context.save()
        let original = try original(of: copy, text: "A synthetic restored entry.", in: context)
        let originalID = original.id
        JournalSafety.reconcileRestoredCopies(in: context, defaults: defaults)
        let all = try context.fetch(FetchDescriptor<Entry>())
        #expect(all.count == 2, "the edit must survive")
        #expect(all.contains { $0.text.contains("words added") && $0.id != originalID })
        #expect(all.contains { $0.id == originalID && $0.text == "A synthetic restored entry." })
        #expect(LocalJournalBackup.loadState(defaults).restoredEntryIDs.isEmpty)
    }

    @Test func resavedCopyThatReadsTheSameStillGoes() throws {
        let context = try makeContext()
        let copy = Entry(text: "A synthetic restored entry.")
        try restore(copy, in: context)
        copy.text = "A synthetic restored entry."   // re-sealed: new ciphertext, same words
        try context.save()
        let original = try original(of: copy, text: "A synthetic restored entry.", in: context)
        JournalSafety.reconcileRestoredCopies(in: context, defaults: defaults)
        #expect(try context.fetch(FetchDescriptor<Entry>()).map(\.persistentModelID) == [original.persistentModelID])
    }

    /// The ledger goes through JSON; with many rows a Set lookup of decoded ids missed.
    @Test func manyRestoredCopiesAllResolve() throws {
        let context = try makeContext()
        var originals: [PersistentIdentifier] = []
        for n in 0..<20 {
            let copy = Entry(text: "Synthetic restored entry number \(n).")
            try restore(copy, in: context)
            LocalJournalBackup.updateState(defaults) { $0.restoredFingerprints?[copy.id] = copy.restoreFingerprint }
            originals.append(try original(of: copy, text: "Synthetic restored entry number \(n).", in: context).persistentModelID)
        }
        JournalSafety.reconcileRestoredCopies(in: context, defaults: defaults)
        #expect(Set(try context.fetch(FetchDescriptor<Entry>()).map(\.persistentModelID)) == Set(originals))
    }

    /// The real case: the ledger is written in one launch and read in the next, on a store file.
    @Test func ledgerWorksAcrossARelaunchOnDisk() throws {
        defaults.removePersistentDomain(forName: "RestoredCopyReconcileTests")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func container() throws -> ModelContainer {
            let config = ModelConfiguration(schema: MirrorModelContainer.schema, url: dir.appendingPathComponent("journal.store"), cloudKitDatabase: .none)
            return try ModelContainer(for: MirrorModelContainer.schema, configurations: config)
        }
        var originalIDs: [UUID] = []
        do {
            let context = ModelContext(try container())
            for n in 0..<10 {
                let copy = Entry(text: "Synthetic restored entry number \(n).")
                try restore(copy, in: context)
                _ = try original(of: copy, text: "Synthetic restored entry number \(n).", in: context)
                originalIDs.append(copy.id)
            }
        }
        let relaunched = ModelContext(try container())
        JournalSafety.reconcileRestoredCopies(in: relaunched, defaults: defaults)
        let left = try relaunched.fetch(FetchDescriptor<Entry>())
        #expect(left.count == 10, "one row per id: the copies went, the originals stayed")
        #expect(Set(left.map(\.id)) == Set(originalIDs))
        #expect(LocalJournalBackup.loadState(defaults).restoredEntryIDs.isEmpty)
    }

    @Test func onlyTheTrackedCollectionCopyGoes() throws {
        let context = try makeContext()
        let copy = JournalCollection(id: UUID(), payload: .init(name: "Synthetic trips"), sortIndex: 0)
        context.insert(copy)
        try context.save()
        LocalJournalBackup.updateState(defaults) {
            $0.trackOrganizationCopies(collections: [copy.persistentModelID], views: [], at: Date())
        }
        let original = JournalCollection(id: copy.id, payload: .init(name: "Synthetic trips"), sortIndex: 0)
        context.insert(original)
        try context.save()
        JournalSafety.reconcileRestoredCopies(in: context, defaults: defaults)
        #expect(try context.fetch(FetchDescriptor<JournalCollection>()).map(\.persistentModelID) == [original.persistentModelID])
    }

    /// The other device: it restored nothing, so a same-id pair is left for the restoring device.
    @Test func aDeviceThatRestoredNothingDeletesNothing() throws {
        let context = try makeContext()
        let id = UUID()
        context.insert(JournalCollection(id: id, payload: .init(name: "Synthetic trips"), sortIndex: 0))
        context.insert(JournalCollection(id: id, payload: .init(name: "Synthetic trips"), sortIndex: 0))
        try context.save()
        JournalSafety.reconcileRestoredCopies(in: context, defaults: defaults)
        #expect(try context.fetchCount(FetchDescriptor<JournalCollection>()) == 2)
    }

    /// State saved by 3.1.10 has none of the new keys; it must still decode (not reset).
    @Test func stateFrom3110StillDecodes() throws {
        let old = #"{"entryCount":42,"frozen":true,"restoredEntryIDs":[],"restoredCheckInIDs":[],"restoredAt":0}"#
        let state = try JSONDecoder().decode(LocalJournalBackup.State.self, from: Data(old.utf8))
        #expect(state.entryCount == 42 && state.frozen && state.restoredAt != nil)
        #expect(state.restoredCollectionIDs == nil && state.restoredFingerprints == nil)
    }

    // MARK: - Undo import

    private func importedEntry(in context: ModelContext) throws -> (Entry, ArchiveTransfer.ImportBatch) {
        let entry = Entry(text: "A synthetic imported entry.")
        context.insert(entry)
        try context.save()
        let digest = try #require(entry.archiveSnapshot()?.digest)
        return (entry, ArchiveTransfer.ImportBatch(digests: [entry.id: digest], entryRows: [entry.persistentModelID]))
    }

    @Test func undoLeavesTheOriginalThatArrivedMeanwhile() throws {
        let context = try makeContext()
        let (imported, batch) = try importedEntry(in: context)
        let original = try original(of: imported, text: "A synthetic imported entry.", in: context)
        let id = original.id
        let result = try ArchiveTransfer.undoImport(batch, context: context)
        #expect(result.removed == 1)
        #expect(try context.fetch(FetchDescriptor<Entry>()).map(\.persistentModelID) == [original.persistentModelID])
        #expect(!JournalErasure.allErasedEntryIDs(in: context).contains(id), "the original must stay offerable")
    }

    @Test func undoRemovesOnlyTheImportedCollectionCopy() throws {
        let context = try makeContext()
        let (imported, base) = try importedEntry(in: context)
        let copy = JournalCollection(id: UUID(), payload: .init(name: "Synthetic trips"), sortIndex: 0)
        context.insert(copy)
        try context.save()
        let original = JournalCollection(id: copy.id, payload: .init(name: "Synthetic trips"), sortIndex: 0)
        context.insert(original)
        let kept = Entry(text: "A synthetic entry filed on another device.")
        kept.collectionID = copy.id
        context.insert(kept)
        imported.collectionID = copy.id
        try context.save()
        var batch = base
        batch.digests[imported.id] = try #require(imported.archiveSnapshot()?.digest)
        batch.createdCollections = [copy.id]
        batch.collectionRows = [copy.persistentModelID]
        _ = try ArchiveTransfer.undoImport(batch, context: context)
        #expect(try context.fetch(FetchDescriptor<JournalCollection>()).map(\.persistentModelID) == [original.persistentModelID])
    }
}
