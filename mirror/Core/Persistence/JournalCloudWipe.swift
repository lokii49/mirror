import CloudKit
import Foundation
import Observation
import SwiftData
#if os(iOS)
import UIKit
#endif

/// Delete Everything's iCloud half (owner, 2026-12-09): says whether iCloud has been cleared, and
/// says so again when it finishes.
///
/// `JournalErase` deletes this device's rows and saves; SwiftData's CloudKit mirroring exports
/// those deletions, and every other device removes the same rows when it next imports. That is
/// the whole erase: nothing here deletes anything in CloudKit.
///
/// Deleting the journal's CloudKit zone instead was tried and measured on device (2026-12-09, two
/// copies on one account, test container): the other copy saw the zone vanish and uploaded its
/// whole journal again within about a minute, and the erasing copy downloaded it all back.
/// Versions 3.1.10 and earlier react the same way and can't be changed, so the zone is never
/// deleted.
///
/// "Cleared" is checked in iCloud itself, never inferred: after each successful export while an
/// erase is pending, the app reads the zone's journal records (their `CD_id` only, never a text
/// field) and calls iCloud clear when every one of them is a row this device still has, i.e.
/// writing made since the erase. On the 14 Pro the deletions of 2,000 entries took 80–110 s to
/// upload, and the export carrying them started before the erase's `save()` returned, so an
/// export start time can't say which export carried them.
enum JournalCloudWipe {
    static let pendingKey = "journal.cloudWipePending"
    static let lastOutcomeKey = "journal.cloudWipeLastOutcome"
    static let clearedAtKey = "journal.cloudWipeClearedAt"

    enum Outcome: String {
        /// iCloud holds no journal record this device doesn't have.
        case wiped
        /// iCloud still has some (a large journal, offline, iCloud busy): shown in Your Data.
        case waiting
        /// No iCloud account on this device, or a build with no container: nothing to clear.
        case skipped
    }

    /// SwiftData's CloudKit record types for journal data (what `JournalErase` deletes).
    static let journalRecordTypes: Set<String> = [
        "CD_Entry", "CD_MoodCheckIn", "CD_Insight", "CD_JournalCollection", "CD_SavedEntryView", "CD_TrashedEntry",
    ]
    static let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone", ownerName: CKCurrentUserDefaultName)

    /// Observed by Your Data's row and the done message.
    @MainActor @Observable
    final class Status {
        static let shared = Status()
        /// Bumped whenever the stored state changes, so views re-read it.
        var revision = 0
        /// Set when a pending erase is found cleared; the done message shows it once.
        var justCleared = false
    }

    static var lastOutcome: Outcome? {
        UserDefaults.standard.string(forKey: lastOutcomeKey).flatMap(Outcome.init(rawValue:))
    }

    /// When the erase that's still waiting for iCloud ran.
    static var pendingSince: Date? {
        UserDefaults.standard.object(forKey: pendingKey) as? Date
    }

    static var isPending: Bool { pendingSince != nil }

    /// When iCloud was found clear after an erase.
    static var clearedAt: Date? {
        UserDefaults.standard.object(forKey: clearedAtKey) as? Date
    }

    /// iCloud is clear when each journal record it holds is one this device still has (written
    /// since the erase). A record with no id can't be matched, so it counts as not cleared.
    nonisolated static func isCleared(cloudIDs: [UUID?], localIDs: Set<UUID>) -> Bool {
        cloudIDs.allSatisfy { id in id.map(localIDs.contains) ?? false }
    }

    /// Whether this process syncs with iCloud at all (test copies and snapshots don't, and
    /// `CKContainer.default()` throws there).
    static var hasCloudContainer: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--macSnapshot") || args.contains("--uitesting") || PerfSeed.isRequested { return false }
        #endif
        return true
    }

    /// The store whose rows count as "this device still has it"; set at launch.
    @MainActor static var container: ModelContainer?

    /// After `JournalErase`: marks the erase pending and checks iCloud until it is clear or
    /// `timeout` runs out. A pending erase is checked again after every successful export
    /// (`settleIfPending`), and the person is told when it clears.
    @MainActor
    @discardableResult
    static func confirm(erasedAt: Date, timeout: Duration = .seconds(10)) async -> Outcome {
        guard hasCloudContainer, JournalSafety.shared.accountAvailable != false else {
            return record(.skipped, erasedAt: erasedAt)
        }
        record(.waiting, erasedAt: erasedAt)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var checkedExport: Date?
        while clock.now < deadline, !Task.isCancelled {
            let export = JournalSafety.shared.lastExportSucceededStart
            if let export, export != checkedExport, export > erasedAt.addingTimeInterval(-60) {
                checkedExport = export
                if await check(announce: false) == .wiped {
                    // A check settleIfPending started may have flagged the done message: the
                    // alert says it instead.
                    Status.shared.justCleared = false
                    return .wiped
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return isPending ? .waiting : (lastOutcome ?? .waiting)
    }

    /// A successful export or app-active while an erase is pending: check iCloud again.
    @MainActor
    static func settleIfPending() {
        guard isPending, hasCloudContainer, checkTask == nil else { return }
        Task { @MainActor in await check(announce: true) }
    }

    @MainActor private static var checkTask: Task<Outcome, Never>?

    /// One check at a time, shared by `confirm` and `settleIfPending`, so the done message is
    /// shown once. An error or an unreadable page means still waiting, never cleared.
    @MainActor
    @discardableResult
    private static func check(announce: Bool) async -> Outcome {
        if let checkTask { return await checkTask.value }
        let task = Task { @MainActor () -> Outcome in
            guard let erasedAt = pendingSince else { return lastOutcome ?? .waiting }
            if JournalSafety.shared.accountAvailable == false { return record(.skipped, erasedAt: erasedAt) }
            guard let cloudIDs = await cloudJournalIDs(), let localIDs = localJournalIDs(),
                  isCleared(cloudIDs: cloudIDs, localIDs: localIDs) else { return .waiting }
            record(.wiped, erasedAt: erasedAt)
            if announce {
                Status.shared.justCleared = true
                #if os(iOS)
                UIAccessibility.post(notification: .announcement, argument: doneMessage)
                #endif
            }
            return .wiped
        }
        checkTask = task
        let outcome = await task.value
        checkTask = nil
        return outcome
    }

    /// The `CD_id` of every journal record in the zone, or nil when iCloud couldn't be read.
    /// Fetches that one field only: never a journal field.
    @MainActor
    static func cloudJournalIDs() async -> [UUID?]? {
        let db = CKContainer.default().privateCloudDatabase
        var ids: [UUID?] = []
        var token: CKServerChangeToken?
        var more = true
        do {
            while more {
                let changes = try await db.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: ["CD_id"])
                for (_, result) in changes.modificationResultsByID {
                    guard case .success(let modification) = result else { return nil }
                    let record = modification.record
                    guard journalRecordTypes.contains(record.recordType) else { continue }
                    ids.append((record["CD_id"] as? String).flatMap(UUID.init(uuidString:)))
                }
                token = changes.changeToken
                more = changes.moreComing
            }
        } catch {
            return (error as? CKError)?.code == .zoneNotFound ? [] : nil
        }
        return ids
    }

    @MainActor
    private static func localJournalIDs() -> Set<UUID>? {
        guard let container else { return nil }
        let context = ModelContext(container)
        var ids = Set<UUID>()
        do {
            try context.fetch(FetchDescriptor<Entry>()).forEach { ids.insert($0.id) }
            try context.fetch(FetchDescriptor<MoodCheckIn>()).forEach { ids.insert($0.id) }
            try context.fetch(FetchDescriptor<Insight>()).forEach { ids.insert($0.id) }
            try context.fetch(FetchDescriptor<JournalCollection>()).forEach { ids.insert($0.id) }
            try context.fetch(FetchDescriptor<SavedEntryView>()).forEach { ids.insert($0.id) }
            try context.fetch(FetchDescriptor<TrashedEntry>()).forEach { ids.insert($0.id) }
        } catch {
            return nil
        }
        return ids
    }

    @MainActor
    @discardableResult
    private static func record(_ outcome: Outcome, erasedAt: Date) -> Outcome {
        let defaults = UserDefaults.standard
        switch outcome {
        case .waiting:
            defaults.set(erasedAt, forKey: pendingKey)
            defaults.removeObject(forKey: clearedAtKey)
        case .wiped:
            defaults.removeObject(forKey: pendingKey)
            defaults.set(Date(), forKey: clearedAtKey)
        case .skipped:
            defaults.removeObject(forKey: pendingKey)
        }
        defaults.set(outcome.rawValue, forKey: lastOutcomeKey)
        Status.shared.revision += 1
        return outcome
    }

    /// Your Data's line under Delete Everything: while iCloud is being cleared, and for a day
    /// after it was found clear.
    enum Line: Equatable { case clearing, cleared }

    @MainActor
    static func line(now: Date = Date()) -> Line? {
        _ = Status.shared.revision
        if isPending { return .clearing }
        if let clearedAt, now.timeIntervalSince(clearedAt) < 86_400 { return .cleared }
        return nil
    }

    /// The alert after Delete Everything.
    static func message(for outcome: Outcome) -> String? {
        switch outcome {
        case .wiped: String(localized: "Deleted from this device and iCloud.")
        case .waiting: String(localized: "Deleted from this device. iCloud is still being cleared; MirrorNotes will tell you when it's done.")
        case .skipped: nil
        }
    }

    /// The message shown once, wherever the person is, when a pending erase clears.
    static var doneMessage: String {
        String(localized: "Your journal is deleted from iCloud too.")
    }
}
