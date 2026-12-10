import CloudKit
import CoreData
import Foundation
import Observation
import SwiftData
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// iCloud upload status plus the restore-from-device flow, for the entry list's banners.
///
/// **Upload status.** iOS never tells the app before the user turns iCloud off for it, so the
/// best warning is a standing one: "your latest changes haven't reached iCloud yet." That's
/// derived from NSPersistentCloudKitContainer's event stream (posted under SwiftData too):
/// changes are pending when the last `ModelContext` save is newer than the start of the last
/// export that succeeded.
///
/// **Restore.** When `LocalJournalBackup` has frozen a backup (the store collapsed), this
/// offers to put back the entries and mood check-ins the backup has and the journal doesn't.
/// While iCloud is available the offer waits for a successful import (or 3 minutes), so
/// "missing" means "not in iCloud either" and re-downloads rarely collide with restores.
/// Rows it inserts are remembered; if CloudKit later delivers an original with the same `id`,
/// only this device removes only its own copy (`reconcileRestoredCopies`). Removing
/// duplicates on every device could delete both copies. Entries and check-ins
/// listed in a synced `JournalErasure` ("Delete Everything" on any device) are never
/// offered or restored.
@MainActor @Observable
final class JournalSafety {
    static let shared = JournalSafety()

    struct RestoreOffer: Equatable {
        let entries: Int
        let checkIns: Int
    }

    private(set) var accountAvailable: Bool? = nil
    private(set) var lastLocalSave: Date? = UserDefaults.standard.object(forKey: JournalSafety.lastLocalSaveKey) as? Date
    private(set) var lastExportSucceededStart: Date? = UserDefaults.standard.object(forKey: JournalSafety.lastExportKey) as? Date
    /// The last upload's error while uploads keep failing; nil once one succeeds. Kept across
    /// launches: it used to live in memory only, so after a relaunch a stuck upload read as
    /// "not backed up yet" again and nobody could tell what was wrong (2026-10-20).
    private(set) var exportError: ExportError? = JournalSafety.loadExportError()
    var lastExportFailed: Bool { exportError != nil }
    /// Set the first time any CloudKit event arrives, ever. Until then the "not backed up"
    /// banner stays silent: if the event stream never fires under SwiftData, the banner
    /// must never show rather than always show.
    private(set) var hasSeenCloudKitEvent = UserDefaults.standard.bool(forKey: JournalSafety.seenEventKey)
    private(set) var importSucceededThisLaunch = false
    private(set) var restoreOffer: RestoreOffer? = nil
    private(set) var isRestoring = false

    private static let lastLocalSaveKey = "mirror.journalSafety.lastLocalSave"
    private static let lastExportKey = "mirror.journalSafety.lastExportSucceededStart"
    private static let seenEventKey = "mirror.journalSafety.hasSeenCloudKitEvent"
    private static let exportErrorKey = "mirror.journalSafety.exportError"
    /// Restore waits this long for a successful import before offering anyway (an import
    /// that never succeeds — offline, quota, schema — must not hide the offer forever).
    private static let importGrace: TimeInterval = 180
    /// Restored-row bookkeeping is kept this long; past it, originals aren't coming.
    private static let restoredBookkeepingLifetime: TimeInterval = 30 * 24 * 3600

    private var container: ModelContainer?
    private var observers: [NSObjectProtocol] = []
    private let launchedAt = Date()

    private init() {}

    // MARK: - Derived

    var hasPendingChanges: Bool {
        guard let lastLocalSave else { return false }
        return lastLocalSave > (lastExportSucceededStart ?? .distantPast)
    }

    /// The "not backed up yet" banner: iCloud is on, there are changes it doesn't have, and
    /// either the last upload failed or they've waited long enough not to be a normal
    /// in-flight upload. `now` comes from the view's TimelineView.
    func showsNotBackedUp(now: Date) -> Bool {
        guard hasSeenCloudKitEvent, accountAvailable == true, hasPendingChanges, let lastLocalSave else { return false }
        // While Delete Everything is clearing iCloud and nothing has been written since, Your
        // Data says where that stands; "not backed up" over an emptied journal would read as if
        // entries were at risk. Writing after the erase gets the warning as usual: the erase has
        // no time limit, so hiding it for as long as it's pending could hide it for good.
        _ = JournalCloudWipe.Status.shared.revision
        if JournalCloudWipe.isPending, journalIsEmpty { return false }
        // A network error kept from an earlier launch gets the normal wait: the next upload may
        // well succeed.
        let failing = exportError.map { !$0.isTransient } ?? false
        return failing || now.timeIntervalSince(lastLocalSave) > 120
    }

    /// No entries and no mood check-ins on this device (counts only, nothing decrypted).
    private var journalIsEmpty: Bool {
        guard let context = container?.mainContext else { return false }
        let entries = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? 1
        let checkIns = (try? context.fetchCount(FetchDescriptor<MoodCheckIn>())) ?? 1
        return entries == 0 && checkIns == 0
    }

    // MARK: - Lifecycle

    func start(container: ModelContainer) {
        guard self.container == nil else { return }
        self.container = container
        JournalCloudWipe.container = container
        #if DEBUG
        JournalCloudWipe.applyDebugState()
        #endif
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main) { [weak self] note in
            guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event else { return }
            let type = event.type, succeeded = event.succeeded, started = event.startDate, ended = event.endDate != nil
            // Domain and code only — never record or entry content.
            let failure = ExportError.Code(event.error)
            #if DEBUG
            let code = failure.map { " error \($0.domain) \($0.code)" } ?? ""
            print("[JournalSafety] cloudkit \(type.rawValue) ended=\(ended) ok=\(succeeded)\(code)")
            #endif
            MainActor.assumeIsolated {
                self?.handleEvent(type: type, succeeded: succeeded, startDate: started, ended: ended, failure: failure)
            }
        })
        // Rows the user deletes here are not a purge: noted before the save, while their ids are
        // still readable, so the backup never offers them back (backlog A13).
        // Main context only: every user delete goes through it, and its models may be read here.
        observers.append(center.addObserver(forName: ModelContext.willSave, object: container.mainContext, queue: .main) { note in
            guard let context = note.object as? ModelContext else { return }
            MainActor.assumeIsolated { Self.recordDeletions(in: context) }
        })
        observers.append(center.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { [weak self] note in
            // An autosave that changed nothing triggers no upload; counting it would leave a
            // "not backed up" banner waiting for an export that never comes.
            let keys: [ModelContext.NotificationKey] = [.insertedIdentifiers, .updatedIdentifiers, .deletedIdentifiers]
            let changed = keys.contains { key in
                (note.userInfo?[key.rawValue] as? [PersistentIdentifier]).map { !$0.isEmpty } ?? false
            }
            guard changed else { return }
            MainActor.assumeIsolated { self?.recordLocalSave() }
        })
        observers.append(center.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccountStatus() }
        })
        #if os(macOS)
        // A Mac app rarely reaches `.background`, so the device backup refreshes when the app loses
        // focus instead: the user has to leave the app to turn iCloud off in System Settings. A
        // full copy of a 2,000-entry store takes ~45 ms off the main thread, and an unchanged store
        // is skipped by the modification-date check.
        observers.append(center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidEnterBackground() }
        })
        #endif
        refreshAccountStatus()
    }

    /// Foreground hook: account may have changed in Settings while we were away.
    func appDidBecomeActive() {
        refreshAccountStatus()
        reconcileRestoredCopies()
        refreshRestoreOffer()
    }

    /// Background hook: refresh the device backup off the main thread.
    func appDidEnterBackground() {
        guard let storeURL = LocalJournalBackup.liveStoreURL() else { return }
        #if os(iOS)
        let cancel = LocalJournalBackup.CancelFlag()
        let finished = DispatchSemaphore(value: 0)
        let task = BackgroundTaskOnce()
        task.begin {
            // Out of time: stop the copy and wait (briefly) for it to close its SQLite
            // connections, so no lock on the app-group store is held across suspension.
            cancel.cancel()
            _ = finished.wait(timeout: .now() + 2)
        }
        Task.detached(priority: .utility) {
            LocalJournalBackup.snapshotIfNeeded(storeURL: storeURL, cancel: cancel)
            finished.signal()
            task.end()
        }
        #else
        Task.detached(priority: .utility) {
            LocalJournalBackup.snapshotIfNeeded(storeURL: storeURL)
        }
        #endif
    }

    private func refreshAccountStatus() {
        #if DEBUG
        // Unsigned screenshot builds and the entitlement-free UI-test copies have no iCloud container;
        // CKContainer.default() throws an ObjC exception (BrainViewUITests crashed on it).
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--macSnapshot") || args.contains("--uitesting") || PerfSeed.isRequested { return }
        #endif
        Task {
            let status = try? await CKContainer.default().accountStatus()
            accountAvailable = status.map { $0 == .available }
            refreshRestoreOffer()
        }
    }

    private func recordLocalSave() {
        let now = Date()
        lastLocalSave = now
        UserDefaults.standard.set(now, forKey: Self.lastLocalSaveKey)
    }

    private func handleEvent(type: NSPersistentCloudKitContainer.EventType, succeeded: Bool, startDate: Date, ended: Bool,
                             failure: ExportError.Code?) {
        if !hasSeenCloudKitEvent {
            hasSeenCloudKitEvent = true
            UserDefaults.standard.set(true, forKey: Self.seenEventKey)
        }
        guard ended else { return }
        switch type {
        case .export:
            if succeeded {
                setExportError(nil)
                if startDate > (lastExportSucceededStart ?? .distantPast) {
                    lastExportSucceededStart = startDate
                    UserDefaults.standard.set(startDate, forKey: Self.lastExportKey)
                }
                // Delete Everything waiting on its deletions' export.
                JournalCloudWipe.settleIfPending()
            } else {
                setExportError(ExportError.next(after: exportError, failure: failure ?? .unknown, now: Date()))
            }
        case .import:
            if succeeded {
                importSucceededThisLaunch = true
                reconcileRestoredCopies()
                refreshRestoreOffer()
                // A record another device sent may be the one a pending erase was waiting on.
                JournalCloudWipe.settleIfPending()
            }
        default:
            break
        }
    }

    private func setExportError(_ error: ExportError?) {
        guard error != exportError else { return }
        exportError = error
        if let error, let data = try? JSONEncoder().encode(error) {
            UserDefaults.standard.set(data, forKey: Self.exportErrorKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.exportErrorKey)
        }
    }

    private static func loadExportError() -> ExportError? {
        guard let data = UserDefaults.standard.data(forKey: exportErrorKey) else { return nil }
        return try? JSONDecoder().decode(ExportError.self, from: data)
    }

    // MARK: - Restore

    private var offerTask: Task<Void, Never>?

    /// Recomputes `restoreOffer`, debounced: imports arrive in bursts during a re-download,
    /// and each recompute copies and opens the backup (off the main thread).
    func refreshRestoreOffer() {
        offerTask?.cancel()
        offerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.computeRestoreOffer()
        }
    }

    private func computeRestoreOffer() async {
        guard let container, !isRestoring else { return }
        guard LocalJournalBackup.loadState().frozen else {
            restoreOffer = nil
            return
        }
        // Account status unknown yet: wait. iCloud on: wait for an import (or the grace).
        guard let accountAvailable else { return }
        if accountAvailable, !importSucceededThisLaunch, Date().timeIntervalSince(launchedAt) < Self.importGrace {
            scheduleGraceRecheck()
            return
        }
        guard let backupIDs = await Task.detached(priority: .utility, operation: { try? Self.backupIDs() }).value,
              let journalEntryIDs = try? Self.entryIDsInJournalOrTrash(container.mainContext),
              let journalCheckInIDs = try? Self.ids(of: MoodCheckIn.self, \.id, in: container.mainContext)
        else { return }
        // Entries a "Delete Everything" (on any device) erased are never offered back.
        let userDeleted = LocalJournalBackup.userDeletedIDs()
        let entries = LocalJournalBackup.offeredIDs(
            backup: backupIDs.entries, journal: journalEntryIDs,
            erased: JournalErasure.allErasedEntryIDs(in: container.mainContext), userDeleted: userDeleted
        ).count
        let checkIns = LocalJournalBackup.offeredIDs(
            backup: backupIDs.checkIns, journal: journalCheckInIDs,
            erased: JournalErasure.allErasedCheckInIDs(in: container.mainContext), userDeleted: userDeleted
        ).count
        if entries == 0 && checkIns == 0 {
            // Everything came back (re-download finished): nothing to offer, resume snapshots.
            LocalJournalBackup.unfreeze()
            restoreOffer = nil
        } else {
            restoreOffer = RestoreOffer(entries: entries, checkIns: checkIns)
        }
    }

    /// Entries in the journal plus those in Recently Deleted (moved there on any device): a
    /// trashed entry is no longer an `Entry`, and the offer used to bring it back (audit gap 8).
    static func entryIDsInJournalOrTrash(_ context: ModelContext) throws -> Set<UUID> {
        var trashed = FetchDescriptor<TrashedEntry>()
        trashed.propertiesToFetch = [\.entryID]
        return try ids(of: Entry.self, \.id, in: context).union(try context.fetch(trashed).map(\.entryID))
    }

    /// IDs only — a full fetch would fault in every entry's photo and voice blobs.
    private static func ids<Model: PersistentModel>(of _: Model.Type, _ id: KeyPath<Model, UUID>, in context: ModelContext) throws -> Set<UUID> {
        var descriptor = FetchDescriptor<Model>()
        descriptor.propertiesToFetch = [id]
        return Set(try context.fetch(descriptor).map { $0[keyPath: id] })
    }

    nonisolated private static func backupIDs() throws -> (entries: Set<UUID>, checkIns: Set<UUID>) {
        let backup = try openBackupCopy()
        defer { backup.cleanup() }
        var entries = FetchDescriptor<Entry>()
        entries.propertiesToFetch = [\.id]
        var checkIns = FetchDescriptor<MoodCheckIn>()
        checkIns.propertiesToFetch = [\.id]
        return (Set(try backup.context.fetch(entries).map(\.id)), Set(try backup.context.fetch(checkIns).map(\.id)))
    }

    private var graceRecheckScheduled = false
    private func scheduleGraceRecheck() {
        guard !graceRecheckScheduled else { return }
        graceRecheckScheduled = true
        let remaining = max(1, Self.importGrace - Date().timeIntervalSince(launchedAt))
        Task {
            try? await Task.sleep(for: .seconds(remaining))
            graceRecheckScheduled = false
            refreshRestoreOffer()
        }
    }

    func restore() {
        guard let container, !isRestoring else { return }
        // Restored copies carry their stored ciphertext; restore only once this device's key is
        // readable (never minting one, which would not open them).
        guard MirrorEncryption.canEncrypt(creatingIfNeeded: false) else { return }
        isRestoring = true
        defer { isRestoring = false }
        let context = container.mainContext
        guard let backup = try? Self.openBackupCopy() else { return }
        defer { backup.cleanup() }
        guard let missing = try? missingFromJournal(context: context, backup: backup.context) else { return }

        let entries = missing.entries.map { Entry.restoredCopy(of: $0) }
        let checkIns = missing.checkIns.map { MoodCheckIn.restoredCopy(of: $0) }
        entries.forEach(context.insert)
        checkIns.forEach(context.insert)
        // Collections and saved views by id. If CloudKit later delivers the same record, only
        // this device removes only its own copy (`reconcileRestoredCopies`, audit H3).
        var restoredCollections: [JournalCollection] = []
        var restoredViews: [SavedEntryView] = []
        if let collections = try? Self.ids(of: JournalCollection.self, \.id, in: context),
           let views = try? Self.ids(of: SavedEntryView.self, \.id, in: context) {
            for collection in (try? backup.context.fetch(FetchDescriptor<JournalCollection>())) ?? [] where !collections.contains(collection.id) {
                let copy = JournalCollection.restoredCopy(of: collection)
                context.insert(copy)
                restoredCollections.append(copy)
            }
            for view in (try? backup.context.fetch(FetchDescriptor<SavedEntryView>())) ?? [] where !views.contains(view.id) {
                let copy = SavedEntryView.restoredCopy(of: view)
                context.insert(copy)
                restoredViews.append(copy)
            }
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            return
        }
        // Persistent ids are read after the save: before it they are temporary.
        let fingerprints = Dictionary(entries.map { ($0.id, $0.restoreFingerprint) },
                                      uniquingKeysWith: { first, _ in first })
        LocalJournalBackup.updateState { state in
            state.restoredEntryIDs += entries.map(\.persistentModelID)
            state.restoredCheckInIDs += checkIns.map(\.persistentModelID)
            state.restoredFingerprints = (state.restoredFingerprints ?? [:]).merging(fingerprints) { _, new in new }
            state.trackOrganizationCopies(collections: restoredCollections.map(\.persistentModelID),
                                          views: restoredViews.map(\.persistentModelID), at: Date())
            state.restoredAt = Date()
            state.frozen = false
        }
        restoreOffer = nil
    }

    /// User declined the offer: drop the frozen backup so the next background snapshot starts
    /// over from the journal as it is now.
    func discardRestoreOffer() {
        let restored = LocalJournalBackup.loadState()
        LocalJournalBackup.deleteBackup()
        LocalJournalBackup.updateState { state in
            state.restoredEntryIDs = restored.restoredEntryIDs
            state.restoredCheckInIDs = restored.restoredCheckInIDs
            state.restoredCollectionIDs = restored.restoredCollectionIDs
            state.restoredViewIDs = restored.restoredViewIDs
            state.restoredFingerprints = restored.restoredFingerprints
            state.restoredAt = restored.restoredAt
        }
        restoreOffer = nil
    }

    /// "Delete Everything" on this device: drop the local backup. Other devices are covered
    /// by the synced `JournalErasure` the caller inserted.
    private static var recordingDeletions = true

    static func recordDeletions(in context: ModelContext) {
        func ids(_ models: [any PersistentModel]) -> [UUID] {
            models.compactMap { model in
                if let entry = model as? Entry { return entry.id }
                if let checkIn = model as? MoodCheckIn { return checkIn.id }
                return nil
            }
        }
        LocalJournalBackup.forgetUserDeleted(ids(context.insertedModelsArray))
        guard recordingDeletions else { return }
        LocalJournalBackup.recordUserDeleted(ids(context.deletedModelsArray))
    }

    func journalWasErased() {
        LocalJournalBackup.deleteBackup()
        restoreOffer = nil
    }

    /// Removes this device's restored (or imported) copy of any entry, check-in, collection or
    /// saved view whose original CloudKit has since delivered. Never touches rows this device
    /// didn't insert: deciding on every device could delete both copies (audit H3). A restored
    /// entry edited since it was restored is never deleted: when it still differs from its
    /// original it becomes an entry of its own with a new id (audit H4).
    func reconcileRestoredCopies() {
        guard let container else { return }
        Self.reconcileRestoredCopies(in: container.mainContext)
    }

    static func reconcileRestoredCopies(in context: ModelContext, defaults: UserDefaults = .standard) {
        let state = LocalJournalBackup.loadState(defaults)
        if let at = state.restoredAt, Date().timeIntervalSince(at) > Self.restoredBookkeepingLifetime {
            LocalJournalBackup.updateState(defaults) { $0.forgetRestoredRows() }
            return
        }
        // 3.1.10 restored collections without remembering them, and collapsed duplicates on
        // every device. Keep that collapse only on a device that restored within the lifetime.
        if state.restoredCollectionIDs == nil, state.restoredAt != nil {
            JournalOrganizationStore.removeDuplicates(in: context)
        }
        guard state.tracksRestoredRows else { return }
        let fingerprints = state.restoredFingerprints ?? [:]
        let entries = reconcile(state.restoredEntryIDs, of: Entry.self, uuid: \.id, context: context) { copy, originals in
            if fingerprints[copy.id] == copy.restoreFingerprint { return .remove }
            // Changed since the restore, or restored by 3.1.10 with no fingerprint: remove it only
            // when it reads the same as an original, else keep the writing as its own entry.
            let mine = copy.archiveSnapshot()?.digest
            if let mine, originals.contains(where: { $0.archiveSnapshot()?.digest == mine }) { return .remove }
            return .separate
        }
        // Check-ins can't be edited: a copy beside its original is always the same reading.
        let checkIns = reconcile(state.restoredCheckInIDs, of: MoodCheckIn.self, uuid: \.id, context: context) { _, _ in .remove }
        let collections = state.restoredCollectionIDs.map {
            reconcile($0, of: JournalCollection.self, uuid: \.id, context: context) { _, _ in .remove }
        }
        let views = state.restoredViewIDs.map {
            reconcile($0, of: SavedEntryView.self, uuid: \.id, context: context) { _, _ in .remove }
        }
        guard entries.changed || checkIns.changed || collections?.changed == true || views?.changed == true else { return }
        // These deletes remove duplicate copies whose originals are present, not writing the user
        // removed: keep their ids out of the user-deletion ledger, or a purge before the next
        // snapshot would leave the originals out of the restore.
        Self.recordingDeletions = false
        defer { Self.recordingDeletions = true }
        do {
            try context.save()
            LocalJournalBackup.updateState(defaults) {
                $0.restoredEntryIDs = entries.kept
                $0.restoredCheckInIDs = checkIns.kept
                $0.restoredCollectionIDs = collections?.kept
                $0.restoredViewIDs = views?.kept
                if let keptUUIDs = entries.keptUUIDs {
                    $0.restoredFingerprints = $0.restoredFingerprints?.filter { keptUUIDs.contains($0.key) }
                }
            }
        } catch {
            context.rollback()
        }
    }

    enum CopyDecision { case remove, separate }

    /// What is still tracked. `keptUUIDs` is nil when the rows couldn't be read (kept as they were).
    struct ReconcileResult {
        var kept: [PersistentIdentifier]
        var keptUUIDs: Set<UUID>?
        var changed: Bool
    }

    /// Resolves the remembered ids to rows with a fetch (a decoded PersistentIdentifier is == to
    /// the live one but hashes differently, so Set and Dictionary lookups on it miss). A tracked
    /// copy with an untracked row of the same id beside it is removed, or (`separate`, entries
    /// only) given a new id; either way it is no longer tracked. Rows the user deleted drop out.
    private static func reconcile<Model: PersistentModel>(
        _ restored: [PersistentIdentifier],
        of _: Model.Type,
        uuid: ReferenceWritableKeyPath<Model, UUID>,
        context: ModelContext,
        decide: (Model, [Model]) -> CopyDecision
    ) -> ReconcileResult {
        let unchanged = ReconcileResult(kept: restored, keptUUIDs: nil, changed: false)
        guard !restored.isEmpty,
              let copies = try? context.fetch(FetchDescriptor<Model>(predicate: #Predicate { restored.contains($0.persistentModelID) }))
        else { return unchanged }
        let uuids = Set(copies.map { $0[keyPath: uuid] })
        let copyRows = Set(copies.map(\.persistentModelID))
        var descriptor = FetchDescriptor<Model>()
        descriptor.propertiesToFetch = [uuid]
        guard let all = try? context.fetch(descriptor) else { return unchanged }
        var originalsByUUID: [UUID: [Model]] = [:]
        for model in all where !copyRows.contains(model.persistentModelID) && uuids.contains(model[keyPath: uuid]) {
            originalsByUUID[model[keyPath: uuid], default: []].append(model)
        }
        var kept: [Model] = []
        for copy in copies {
            let originals = originalsByUUID[copy[keyPath: uuid], default: []]
            guard !originals.isEmpty else { kept.append(copy); continue }
            switch decide(copy, originals) {
            case .remove: context.delete(copy)
            case .separate: copy[keyPath: uuid] = UUID()
            }
        }
        return ReconcileResult(kept: kept.map(\.persistentModelID), keptUUIDs: Set(kept.map { $0[keyPath: uuid] }),
                               changed: kept.count != restored.count)
    }

    // MARK: - Reading the backup

    private struct BackupCopy {
        let context: ModelContext
        let url: URL
        func cleanup() { LocalJournalBackup.removeDatabase(at: url) }
    }

    /// Opens a temp copy, never the backup itself: a newer schema would migrate the file in place.
    nonisolated private static func openBackupCopy() throws -> BackupCopy {
        let source = LocalJournalBackup.backupURL
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("journal-restore-\(UUID().uuidString).store")
        try FileManager.default.copyItem(at: source, to: temp)
        let configuration = ModelConfiguration("JournalRestore", schema: MirrorModelContainer.schema, url: temp, cloudKitDatabase: .none)
        do {
            let container = try ModelContainer(for: MirrorModelContainer.schema, configurations: [configuration])
            return BackupCopy(context: ModelContext(container), url: temp)
        } catch {
            LocalJournalBackup.removeDatabase(at: temp)
            throw error
        }
    }

    private func missingFromJournal(context: ModelContext, backup: ModelContext) throws -> (entries: [Entry], checkIns: [MoodCheckIn]) {
        let userDeleted = LocalJournalBackup.userDeletedIDs()
        let entryIDs = try Self.entryIDsInJournalOrTrash(context)
            .union(JournalErasure.allErasedEntryIDs(in: context)).union(userDeleted)
        let checkInIDs = try Self.ids(of: MoodCheckIn.self, \.id, in: context)
            .union(JournalErasure.allErasedCheckInIDs(in: context)).union(userDeleted)
        let entries = try backup.fetch(FetchDescriptor<Entry>()).filter { !entryIDs.contains($0.id) }
        let checkIns = try backup.fetch(FetchDescriptor<MoodCheckIn>()).filter { !checkInIDs.contains($0.id) }
        return (entries, checkIns)
    }
}

#if os(iOS)
/// A UIKit background task that is ended exactly once, from whichever side gets there first
/// (the work finishing, or the expiration handler).
private final class BackgroundTaskOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var id = UIBackgroundTaskIdentifier.invalid

    @MainActor
    func begin(onExpiration: @escaping @Sendable () -> Void) {
        let started = UIApplication.shared.beginBackgroundTask(withName: "LocalJournalBackup") { [self] in
            onExpiration()
            end()
        }
        lock.withLock { id = started }
    }

    func end() {
        let ending: UIBackgroundTaskIdentifier = lock.withLock {
            defer { id = .invalid }
            return id
        }
        guard ending != .invalid else { return }
        // The expiration handler runs on main and must end the task before it returns.
        if Thread.isMainThread {
            MainActor.assumeIsolated { UIApplication.shared.endBackgroundTask(ending) }
        } else {
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(ending) }
        }
    }
}
#endif

/// Why uploads to iCloud are failing: the error's domain and code (no record or entry content)
/// and when this same error first failed. Drives the banner's wording (`NotBackedUpBanner`).
struct ExportError: Codable, Equatable {
    struct Code: Codable, Equatable {
        let domain: String
        let code: Int

        static let unknown = Code(domain: "unknown", code: 0)

        /// The CloudKit error underneath, which says why (a schema rejection, a full iCloud).
        /// Core Data can wrap it (`NSUnderlyingErrorKey`), and a partial failure's own code says
        /// only "some records failed", so both are unwrapped, a few levels at most.
        init?(_ error: Error?) {
            guard var error = error as NSError? else { return nil }
            for _ in 0..<4 {
                if error.domain == CKError.errorDomain, error.code == CKError.Code.partialFailure.rawValue,
                   let records = error.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] {
                    // A record that failed only because its batch did says nothing; prefer the cause.
                    let errors = records.values.map { $0 as NSError }
                    let sideEffects = [CKError.Code.batchRequestFailed, .serverRecordChanged].map(\.rawValue)
                    guard let cause = errors.filter({ !sideEffects.contains($0.code) }).min(by: { $0.code < $1.code })
                            ?? errors.min(by: { $0.code < $1.code }) else { break }
                    error = cause
                } else if error.domain != CKError.errorDomain,
                          let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                    error = underlying
                } else {
                    break
                }
            }
            self.init(domain: error.domain, code: error.code)
        }

        init(domain: String, code: Int) {
            self.domain = domain
            self.code = code
        }
    }

    let failure: Code
    let since: Date

    /// Same error as last time keeps its start, so `isStuck` measures how long it has repeated.
    static func next(after previous: ExportError?, failure: Code, now: Date) -> ExportError {
        if let previous, previous.failure == failure { return previous }
        return ExportError(failure: failure, since: now)
    }

    /// NSPersistentCloudKitContainer's own code (not in the SDK headers) for the export cut off
    /// when the app went to the background mid-upload (14 Pro, 2026-12-10); the next export after
    /// reopening succeeded. Only Delete Everything's line treats it as passing; the banner and
    /// the stuck rule are unchanged, on one observation.
    static let exportInterruptedCode = 134419
    var isExportInterrupted: Bool { failure.domain == NSCocoaErrorDomain && failure.code == Self.exportInterruptedCode }

    /// The same non-network error this long means waiting on Wi-Fi won't clear it.
    static let stuckAfter: TimeInterval = 6 * 3600

    var isQuotaExceeded: Bool {
        failure.domain == CKError.errorDomain && failure.code == CKError.Code.quotaExceeded.rawValue
    }

    /// Offline, throttled, iCloud busy, or something NSPersistentCloudKitContainer repairs on
    /// its own (a zone or change token it recreates): these clear without the user.
    var isTransient: Bool {
        if failure.domain == NSURLErrorDomain { return true }
        guard failure.domain == CKError.errorDomain else { return false }
        let transient: [CKError.Code] = [.networkUnavailable, .networkFailure, .serviceUnavailable,
                                         .requestRateLimited, .zoneBusy, .serverResponseLost,
                                         .operationCancelled, .accountTemporarilyUnavailable,
                                         .zoneNotFound, .userDeletedZone, .changeTokenExpired]
        return transient.map(\.rawValue).contains(failure.code)
    }

    func isStuck(now: Date) -> Bool {
        !isTransient && !isQuotaExceeded && now.timeIntervalSince(since) >= Self.stuckAfter
    }

    /// Short and content-free, for the banner: "CKError 12", "CoreData 134400".
    var label: String {
        let domain: String
        switch failure.domain {
        case CKError.errorDomain: domain = "CKError"
        case NSCocoaErrorDomain: domain = "CoreData"
        case NSURLErrorDomain: domain = "URLError"
        default: domain = failure.domain
        }
        return "\(domain) \(failure.code)"
    }
}
