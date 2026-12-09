import Foundation

/// Delete Everything's iCloud half (owner, 2026-12-09): says whether iCloud has been cleared.
///
/// `JournalErase` deletes this device's rows and saves; SwiftData's CloudKit mirroring exports
/// those deletions, and every other device removes the same rows when it next imports. That is
/// the whole erase: nothing here deletes anything in CloudKit.
///
/// Deleting the journal's CloudKit zone instead was tried and measured on device (2026-12-09, two
/// copies on one account, test container): the other copy saw the zone vanish and uploaded its
/// whole journal again within about a minute, and the erasing copy downloaded it all back.
/// Versions 3.1.10 and earlier react the same way and can't be changed, so the zone is never
/// deleted. With record deletions, iCloud was empty about 17 s after the erase and the other copy
/// was empty 16 s after it next opened, with no restore offer.
///
/// The deletions wait in the store's history while there's no connection and go out with the
/// next export. "Cleared" means an export that started after the erase finished successfully
/// (`JournalSafety.lastExportSucceededStart`).
enum JournalCloudWipe {
    static let pendingKey = "journal.cloudWipePending"
    static let lastOutcomeKey = "journal.cloudWipeLastOutcome"

    enum Outcome: String {
        /// An export that started after the erase succeeded: iCloud no longer has the journal.
        case wiped
        /// Not exported yet (offline, iCloud busy): shown in Your Data until one is.
        case waiting
        /// No iCloud account on this device, or a build with no container: nothing to clear.
        case skipped
    }

    static var lastOutcome: Outcome? {
        UserDefaults.standard.string(forKey: lastOutcomeKey).flatMap(Outcome.init(rawValue:))
    }

    /// When the erase that's still waiting for an export ran.
    static var pendingSince: Date? {
        UserDefaults.standard.object(forKey: pendingKey) as? Date
    }

    static var isPending: Bool { pendingSince != nil }

    /// What iCloud's state is, from the last successful export and the account.
    nonisolated static func outcome(erasedAt: Date, lastExportStart: Date?, accountAvailable: Bool?) -> Outcome {
        if accountAvailable == false { return .skipped }
        if let lastExportStart, lastExportStart > erasedAt { return .wiped }
        return .waiting
    }

    /// Whether this process syncs with iCloud at all (test copies and snapshots don't).
    static var hasCloudContainer: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--macSnapshot") || args.contains("--uitesting") || PerfSeed.isRequested { return false }
        #endif
        return true
    }

    /// After `JournalErase`: waits up to `timeout` for the deletions' export, then says where
    /// iCloud stands. A wait that runs out leaves it pending for `settleIfPending`.
    @MainActor
    @discardableResult
    static func confirm(erasedAt: Date, timeout: Duration = .seconds(20)) async -> Outcome {
        guard hasCloudContainer else { return record(.skipped, erasedAt: erasedAt) }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while true {
            let current = outcome(erasedAt: erasedAt,
                                  lastExportStart: JournalSafety.shared.lastExportSucceededStart,
                                  accountAvailable: JournalSafety.shared.accountAvailable)
            if current != .waiting || clock.now >= deadline || Task.isCancelled {
                return record(current, erasedAt: erasedAt)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// App-active: a waiting erase becomes "cleared" once an export after it has succeeded.
    @MainActor
    static func settleIfPending() {
        guard let erasedAt = pendingSince else { return }
        let current = outcome(erasedAt: erasedAt,
                              lastExportStart: JournalSafety.shared.lastExportSucceededStart,
                              accountAvailable: JournalSafety.shared.accountAvailable)
        if current != .waiting { record(current, erasedAt: erasedAt) }
    }

    @discardableResult
    private static func record(_ outcome: Outcome, erasedAt: Date) -> Outcome {
        let defaults = UserDefaults.standard
        if outcome == .waiting {
            defaults.set(erasedAt, forKey: pendingKey)
        } else {
            defaults.removeObject(forKey: pendingKey)
        }
        defaults.set(outcome.rawValue, forKey: lastOutcomeKey)
        return outcome
    }

    /// The line Settings shows after Delete Everything.
    static func message(for outcome: Outcome) -> String? {
        switch outcome {
        case .wiped: String(localized: "Deleted from this device and iCloud.")
        case .waiting: String(localized: "Deleted from this device. iCloud clears when you're back online.")
        case .skipped: nil
        }
    }
}
