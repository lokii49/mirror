import CloudKit
import Foundation
import SwiftData

/// Delete Everything's iCloud half (owner, 2026-12-09). `JournalErase` deletes this device's rows,
/// and those deletes sync, but records this device never downloaded (written on another device and
/// not yet here) stayed in iCloud and came back. This deletes the journal's whole CloudKit zone:
/// the one SwiftData's mirroring keeps every synced model in.
///
/// Order: the local erase runs first (it saves the synced `JournalErasure` marker), then the zone
/// goes. A wipe that can't reach iCloud is remembered and retried on app-active, but only while
/// this device's journal is still empty: a later retry would also delete whatever was written
/// since. Past that point the person decides (Settings › Your Data › Try again).
enum JournalCloudWipe {
    /// NSPersistentCloudKitContainer's zone in the private database (SwiftData uses it as is).
    nonisolated static let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone",
                                                    ownerName: CKCurrentUserDefaultName)
    static let pendingKey = "journal.cloudWipePending"
    static let lastOutcomeKey = "journal.cloudWipeLastOutcome"

    enum Outcome: String {
        /// The zone is gone (or was already).
        case wiped
        /// No connection, no account right now, or iCloud busy: retried on app-active.
        case waiting
        /// Anything else CloudKit refused: shown with Try again.
        case failed
        /// This build has no iCloud container (test copies, snapshots): nothing to wipe.
        case skipped
    }

    static var isPending: Bool { UserDefaults.standard.bool(forKey: pendingKey) }

    static var lastOutcome: Outcome? {
        UserDefaults.standard.string(forKey: lastOutcomeKey).flatMap(Outcome.init(rawValue:))
    }

    /// What a CloudKit error means for the wipe.
    nonisolated static func outcome(for error: Error) -> Outcome {
        guard let ck = error as? CKError else { return .failed }
        switch ck.code {
        case .zoneNotFound, .userDeletedZone:
            return .wiped
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited,
             .zoneBusy, .notAuthenticated, .accountTemporarilyUnavailable:
            return .waiting
        case .partialFailure:
            // A batch of one zone: the zone's own error decides.
            if let inner = ck.partialErrorsByItemID?[zoneID] { return outcome(for: inner) }
            return .failed
        default:
            return .failed
        }
    }

    /// Whether this process can touch CloudKit at all. Builds with no iCloud container raise an
    /// Objective-C exception from `CKContainer.default()` (same guard as Settings' iCloud status).
    static var hasCloudContainer: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--macSnapshot") || args.contains("--uitesting") || PerfSeed.isRequested { return false }
        #endif
        return true
    }

    /// Deletes the zone now. Marks the wipe pending first, so a crash or a lost connection leaves
    /// it to be retried.
    @MainActor
    @discardableResult
    static func wipe(database: CKDatabase? = nil) async -> Outcome {
        guard hasCloudContainer else { return record(.skipped) }
        UserDefaults.standard.set(true, forKey: pendingKey)
        let db = database ?? CKContainer.default().privateCloudDatabase
        do {
            _ = try await db.deleteRecordZone(withID: zoneID)
            return record(.wiped)
        } catch {
            return record(outcome(for: error))
        }
    }

    /// App-active: finish a wipe that couldn't reach iCloud, while nothing has been written here
    /// since. Once something has, the retry is left to the person (it would delete that too).
    @MainActor
    static func retryIfPending(context: ModelContext) async {
        guard isPending, hasCloudContainer else { return }
        guard journalIsEmpty(context: context) else {
            UserDefaults.standard.set(false, forKey: pendingKey)
            record(.failed)
            return
        }
        await wipe()
    }

    @MainActor
    static func journalIsEmpty(context: ModelContext) -> Bool {
        let entries = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? 1
        let checkIns = (try? context.fetchCount(FetchDescriptor<MoodCheckIn>())) ?? 1
        return entries == 0 && checkIns == 0
    }

    /// Settings' Try again after a failed wipe: the person has been told it deletes everything in
    /// iCloud, written since or not.
    static func clearFailure() {
        UserDefaults.standard.removeObject(forKey: lastOutcomeKey)
    }

    @discardableResult
    private static func record(_ outcome: Outcome) -> Outcome {
        let defaults = UserDefaults.standard
        if outcome == .wiped || outcome == .skipped { defaults.set(false, forKey: pendingKey) }
        defaults.set(outcome.rawValue, forKey: lastOutcomeKey)
        return outcome
    }

    /// The line Settings shows after Delete Everything.
    static func message(for outcome: Outcome) -> String? {
        switch outcome {
        case .wiped: String(localized: "Deleted from this device and iCloud.")
        case .waiting: String(localized: "Deleted from this device. iCloud clears when you're back online.")
        case .failed: String(localized: "Deleted from this device, but iCloud couldn't be cleared. Try again from Your Data.")
        case .skipped: nil
        }
    }
}
