import Testing
import SwiftData
import Foundation
@testable import mirror

/// Audit 2026-12-09, privacy and loss fixes (gap 8, the duplicate check). Synthetic text only.
extension SharedLLMState {
    @Suite(.serialized)
    @MainActor
    struct AuditGroupOneTests {
        private func makeContext() throws -> ModelContext {
            let config = ModelConfiguration(schema: MirrorModelContainer.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return ModelContext(try ModelContainer(for: MirrorModelContainer.schema, configurations: config))
        }

        /// Gap 8: an entry moved to Recently Deleted (on any device) counts as present, so the
        /// device backup never offers it back.
        @Test func trashedEntriesAreNotMissingFromTheJournal() throws {
            let context = try makeContext()
            let kept = Entry(text: "Synthetic entry that stays in the journal today.")
            let trashed = Entry(text: "Synthetic entry that goes to Recently Deleted.")
            context.insert(kept)
            context.insert(trashed)
            try context.save()
            let trashedID = trashed.id
            context.insert(TrashedEntry(copying: trashed))
            context.delete(trashed)
            try context.save()
            let ids = try JournalSafety.entryIDsInJournalOrTrash(context)
            #expect(ids.contains(kept.id))
            #expect(ids.contains(trashedID))
            let offered = LocalJournalBackup.offeredIDs(backup: [kept.id, trashedID], journal: ids, erased: [], userDeleted: [])
            #expect(offered.isEmpty)
        }

        /// Photo tokens aren't words: entries of photos only are never "the same text".
        @Test func photoOnlyEntriesAreNotDuplicates() {
            let photos = (0..<5).map { "[[mirror-photo-\($0)]]" }.joined(separator: "\n")
            #expect(EntryDuplicates.key(for: photos) == nil)
            let fourWords = "Synthetic four words here\n[[mirror-photo-0]]"
            #expect(EntryDuplicates.key(for: fourWords) == nil)
            #expect(EntryDuplicates.key(for: "A synthetic sentence of six words.") != nil)
            let candidates = (0..<2).map { _ in EntryDuplicates.Candidate(id: UUID(), text: photos, createdAt: Date()) }
            #expect(EntryDuplicates.groups(candidates).isEmpty)
        }
    }
}
