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
        /// Delete Everything's alert is still waiting for the answer (it says it itself).
        var alertPending = false
        /// The last check couldn't read iCloud (or there was no account): shown as blocked.
        var lastCheckFailed = false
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

    /// After `JournalErase`: marks the erase pending, starts checking iCloud, and waits up to
    /// `timeout` for the answer, so the alert can say "and iCloud" when it's quick. A check that
    /// finishes later shows the done message instead (`Status.justCleared`).
    @MainActor
    @discardableResult
    static func confirm(erasedAt: Date, timeout: Duration = .seconds(10)) async -> Outcome {
        // Nothing to clear only when this device has no iCloud and never synced: a device that
        // synced and is signed out now still leaves the journal in iCloud, so it stays pending
        // (shown as blocked) until it can reach iCloud again.
        guard hasCloudContainer,
              JournalSafety.shared.accountAvailable == true || JournalSafety.shared.hasSeenCloudKitEvent else {
            return record(.skipped, erasedAt: erasedAt)
        }
        setLastCheckFailed(false)
        record(.waiting, erasedAt: erasedAt)
        Status.shared.alertPending = true
        defer { Status.shared.alertPending = false }
        settleIfPending()
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while isPending, clock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return isPending ? .waiting : (lastOutcome ?? .waiting)
    }

    /// A successful export, app-active or the erase itself, while an erase is pending: check
    /// iCloud. One check at a time; a request during a check runs one more after it, so the
    /// export that finishes the deletions is never missed.
    @MainActor
    static func settleIfPending(fromRetryTimer: Bool = false) {
        guard isPending, hasCloudContainer else { return }
        // The backoff counts only checks the timer itself started; an upload or app-active
        // check starts it again from 30 s.
        if !fromRetryTimer { retryDelay = retryDelays.first! }
        if checkTask != nil {
            recheck = true
            return
        }
        retryTask?.cancel()
        retryTask = nil
        checkTask = Task { @MainActor in
            repeat {
                recheck = false
                await checkOnce()
            } while recheck && isPending
            checkTask = nil
            scheduleRetry()
        }
    }

    #if DEBUG
    /// `--wipeTestShowState=clearing|blocked` pins the pending line (simulators have no account).
    @MainActor private static var debugLine: Line?
    @MainActor private static var debugFailedChecks = 0
    private static let debugFailChecks: Int = ProcessInfo.processInfo.arguments
        .first(where: { $0.hasPrefix("--wipeTestFailChecks=") })
        .flatMap { Int($0.dropFirst("--wipeTestFailChecks=".count)) } ?? 0
    #endif
    @MainActor private static var checkTask: Task<Void, Never>?
    @MainActor private static var recheck = false
    @MainActor private static var retryTask: Task<Void, Never>?
    @MainActor private static var retryDelay: Duration = retryDelays.first!

    /// Waits between checks while an erase stays pending with the app open: the line asks the
    /// person to keep MirrorNotes open, so the app must keep looking even when no export or
    /// app-active comes (a check that couldn't read iCloud, or ran before the last deletions
    /// landed). Each check reads the zone from the start, hence the backoff.
    static let retryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(120), .seconds(300)]

    @MainActor
    private static func scheduleRetry() {
        guard isPending else {
            retryDelay = retryDelays.first!
            return
        }
        let delay = retryDelay
        retryDelay = retryDelays.first(where: { $0 > delay }) ?? retryDelays.last!
        retryTask = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            settleIfPending(fromRetryTimer: true)
        }
    }

    /// An error or an unreadable page means still waiting, never cleared.
    @MainActor
    private static func checkOnce() async {
        guard let erasedAt = pendingSince else { return }
        // No account: iCloud can't be read, so still pending (blocked). Not read (nil: just after
        // launch, or the status call failed): read the zone anyway; it works or fails into blocked.
        if JournalSafety.shared.accountAvailable == false {
            setLastCheckFailed(true)
            return
        }
        #if DEBUG
        // `--wipeTestFailChecks=N`: the first N checks act as if iCloud couldn't be read.
        if debugFailedChecks < debugFailChecks {
            debugFailedChecks += 1
            debugChecks += 1
            debugLastResult = "forced"
            setLastCheckFailed(true)
            return
        }
        #endif
        guard let localIDs = localJournalIDs() else { return }
        let cleared = await cloudHoldsOnly(localIDs)
        #if DEBUG
        debugChecks += 1
        debugLastResult = cleared.map { "\($0)" } ?? "unreadable"
        #endif
        setLastCheckFailed(cleared == nil)
        guard cleared == true else { return }
        record(.wiped, erasedAt: erasedAt)
        // While the alert is still waiting it says so itself.
        guard !Status.shared.alertPending else { return }
        Status.shared.justCleared = true
        #if os(iOS)
        UIAccessibility.post(notification: .announcement, argument: doneMessage)
        #endif
    }

    /// Whether every journal record in the zone is one of `localIDs` (`isCleared`), reading only
    /// `CD_id`, never a journal field, and stopping at the first one that isn't. Nil when iCloud
    /// couldn't be read. Reads the zone from the start, so it takes a while on a zone with a long
    /// history (about 38 s on the 14 Pro after several 2,000-entry erases).
    @MainActor
    static func cloudHoldsOnly(_ localIDs: Set<UUID>) async -> Bool? {
        let db = CKContainer.default().privateCloudDatabase
        var token: CKServerChangeToken?
        var more = true
        do {
            while more {
                let changes = try await db.recordZoneChanges(inZoneWith: zoneID, since: token, desiredKeys: ["CD_id"])
                var page: [UUID?] = []
                for (_, result) in changes.modificationResultsByID {
                    guard case .success(let modification) = result else { return nil }
                    let record = modification.record
                    guard journalRecordTypes.contains(record.recordType) else { continue }
                    page.append((record["CD_id"] as? String).flatMap(UUID.init(uuidString:)))
                }
                if !isCleared(cloudIDs: page, localIDs: localIDs) { return false }
                token = changes.changeToken
                more = changes.moreComing
            }
        } catch {
            #if DEBUG
            debugLastError = "\((error as NSError).domain) \((error as NSError).code)"
            #endif
            return (error as? CKError)?.code == .zoneNotFound ? true : nil
        }
        return true
    }

    #if DEBUG
    /// The wipe-test probe's view of the checks: how many ran, the last result and error code.
    nonisolated(unsafe) static var debugLastError = "none"
    @MainActor static var debugChecks = 0
    @MainActor static var debugLastResult = "none"
    #endif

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
    private static func setLastCheckFailed(_ failed: Bool) {
        if Status.shared.lastCheckFailed != failed { Status.shared.lastCheckFailed = failed }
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
    /// `clearing`: uploads are working, so keeping the app open helps. `blocked`: no iCloud
    /// account, the last upload failed, or iCloud couldn't be read; keeping it open won't help,
    /// so the line says it finishes when iCloud can be reached. No time limit hides either:
    /// only iCloud read as clear ends them (owner, 2026-12-10).
    enum Line: Equatable { case clearing, blocked, cleared }

    nonisolated static func pendingLine(accountAvailable: Bool?, exportFailing: Bool, lastCheckFailed: Bool) -> Line {
        // nil = not read yet (the first moments after launch): not blocked, or the line would
        // flash. A check made without an account still marks it (`lastCheckFailed`).
        (accountAvailable == false || exportFailing || lastCheckFailed) ? .blocked : .clearing
    }

    @MainActor
    static func line(now: Date = Date()) -> Line? {
        _ = Status.shared.revision
        #if DEBUG
        if let debugLine, isPending { return debugLine }
        #endif
        if isPending {
            // A transient upload error (offline, cancelled when the app went to the background,
            // throttled) is kept across launches until the next success, so it would show a
            // reopened app as blocked while uploads are fine; offline shows through the check.
            return pendingLine(accountAvailable: JournalSafety.shared.accountAvailable,
                               exportFailing: JournalSafety.shared.exportError.map { !$0.isTransient && !$0.isExportInterrupted } ?? false,
                               lastCheckFailed: Status.shared.lastCheckFailed)
        }
        if let clearedAt, now.timeIntervalSince(clearedAt) < 86_400 { return .cleared }
        return nil
    }

    #if DEBUG
    /// `--wipeTestShowState=clearing|blocked|cleared|done`: puts Your Data's line (and, for done, the
    /// message) on screen for captures, with no erase and no iCloud.
    @MainActor
    static func applyDebugState() {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--wipeTestShowState=") }) else { return }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: pendingKey)
        defaults.removeObject(forKey: clearedAtKey)
        switch arg.dropFirst("--wipeTestShowState=".count) {
        case "clearing":
            defaults.set(Date(), forKey: pendingKey)
            debugLine = .clearing
        case "blocked":
            defaults.set(Date(), forKey: pendingKey)
            debugLine = .blocked
        case "cleared": defaults.set(Date(), forKey: clearedAtKey)
        case "done":
            defaults.set(Date(), forKey: clearedAtKey)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                Status.shared.justCleared = true
            }
        default: break
        }
        Status.shared.revision += 1
    }
    #endif

    /// The alert after Delete Everything.
    static func message(for outcome: Outcome, blocked: Bool = false) -> String? {
        switch outcome {
        case .wiped: String(localized: "Deleted from this device and iCloud.")
        case .waiting:
            blocked
                ? String(localized: "Deleted from this device. iCloud isn't cleared yet; MirrorNotes will finish when it can reach iCloud.")
                : String(localized: "Deleted from this device. iCloud is still being cleared. Keep MirrorNotes open until it's done.")
        case .skipped: nil
        }
    }

    /// The message shown once, wherever the person is, when a pending erase clears.
    static var doneMessage: String {
        String(localized: "Your journal is deleted from iCloud too.")
    }
}
