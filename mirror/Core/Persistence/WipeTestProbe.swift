#if DEBUG
import CloudKit
import CoreData
import Foundation
import SwiftData

/// DEBUG only: measures Delete Everything's iCloud wipe across two devices on an isolated test
/// container (never the real one: build with `tools/testing/prepare_wipe_test.py`).
///
/// - `--wipeTestSeed=N`: adds N synthetic entries and two check-ins to the synced store, once.
/// - `--wipeTestErase`: runs Delete Everything (local erase, then `JournalCloudWipe.confirm`) once, 20 s after launch.
/// - `--wipeTestReport`: every 15 s for 6 minutes, appends one JSON line of counts to
///   Documents/wipetest.jsonl: local rows per model, the restore offer, the wipe state, and the
///   zone's records per type in iCloud. Counts only, never journal text.
/// - `--wipeTestMoodSeed`: adds three hard-day check-ins (today and the two days before), once.
/// - `--wipeTestMoodAlert` (with `--forceTier=deep`): runs the mood alert check once and logs what
///   decided it; `--wipeTestMoodAlert=wait` first waits up to 5 minutes for three check-ins and
///   another device's alert moment to arrive. Logs the check-in's shown moment as this device reads
///   it too; `--wipeTestStampCheckIn` stamps it as a presentation would. Moments and counts only.
enum WipeTestProbe {
    /// SwiftData's CloudKit zone, read (never deleted) to count what iCloud holds.
    static let zoneID = CKRecordZone.ID(zoneName: "com.apple.coredata.cloudkit.zone", ownerName: CKCurrentUserDefaultName)

    static var args: [String] { ProcessInfo.processInfo.arguments }
    static var isRequested: Bool {
        args.contains { $0.hasPrefix("--wipeTestSeed=") || $0.hasPrefix("--wipeTestMood") }
            || args.contains("--wipeTestErase") || args.contains("--wipeTestReport")
    }

    static var logURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("wipetest.jsonl")
    }

    @MainActor
    static func run(container: ModelContainer) async {
        let context = container.mainContext
        log(["event": "launch", "args": args.filter { $0.hasPrefix("--wipeTest") }.joined(separator: " ")])
        if let seed = args.first(where: { $0.hasPrefix("--wipeTestSeed=") }),
           let n = Int(seed.dropFirst("--wipeTestSeed=".count)),
           (try? context.fetchCount(FetchDescriptor<Entry>())) == 0 {
            for i in 0..<n {
                let entry = Entry(text: "Synthetic wipe test entry \(i + 1).", mood: i.isMultiple(of: 2) ? "Calm" : "Content")
                context.insert(entry)
            }
            context.insert(MoodCheckIn(mood: "Calm"))
            context.insert(MoodCheckIn(mood: "Content"))
            try? context.save()
            log(["event": "seeded", "entries": n])
        }
        // Every CloudKit export event, with iCloud's Entry count read when each one ends, so the
        // "first export after the erase leaves iCloud empty" rule is checked at the instant it
        // flips, not 15-30 s later.
        // From launch, before any erase: the export carrying a small erase ends within the 10 s
        // confirm, and an observer started after it logged nothing (2026-12-10).
        if args.contains("--wipeTestReport") { Task { @MainActor in
            for await note in NotificationCenter.default.notifications(named: NSPersistentCloudKitContainer.eventChangedNotification) {
                guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                        as? NSPersistentCloudKitContainer.Event, event.type == .export else { continue }
                var line: [String: Any] = ["event": "export", "start": event.startDate.timeIntervalSince1970,
                                           "ended": event.endDate != nil, "ok": event.succeeded,
                                           "wipe.pending": JournalCloudWipe.isPending,
                                           "wipe.last": JournalCloudWipe.lastOutcome?.rawValue ?? "none"]
                log(line)
                // Counted in its own task so a slow count never delays the next event's line.
                if event.endDate != nil {
                    let start = event.startDate.timeIntervalSince1970
                    Task { @MainActor in log(["event": "export-count", "start": start, "cloud.CD_Entry": await cloudEntryCount()]) }
                }
            }
        } }
        if args.contains("--wipeTestErase") {
            try? await Task.sleep(for: .seconds(20))
            await snapshot(context: context, label: "before-erase")
            let erasedAt = JournalErase.eraseEverything(context: context)
            if args.contains("--wipeTestWriteAfter") {
                // Writing straight after the erase must not hold up "cleared".
                context.insert(Entry(text: "Synthetic entry written after the erase.", mood: "Calm"))
                try? context.save()
                log(["event": "wrote-after"])
            }
            let outcome = await JournalCloudWipe.confirm(erasedAt: erasedAt)
            log(["event": "erased", "outcome": outcome.rawValue, "erasedAt": erasedAt.timeIntervalSince1970,
                 "confirmSeconds": Int(Date().timeIntervalSince(erasedAt))])
        }
        if args.contains("--wipeTestMoodSeed"), (try? context.fetchCount(FetchDescriptor<MoodCheckIn>())) == 0 {
            for daysAgo in 0..<3 {
                context.insert(MoodCheckIn(mood: "Anxious", createdAt: Date().addingTimeInterval(-Double(daysAgo) * 86_400)))
            }
            try? context.save()
            log(["event": "mood-seeded"])
        }
        if args.contains("--wipeTestStampCheckIn") {
            MoodCheckInShownDay.stamp()
            NSUbiquitousKeyValueStore.default.synchronize()
            logMood("checkin-stamped", context: context)
        }
        if let flag = args.first(where: { $0.hasPrefix("--wipeTestMoodAlert") }) {
            if flag.hasSuffix("=wait") {
                for _ in 0..<20 {
                    NSUbiquitousKeyValueStore.default.synchronize()
                    let state = moodState(context: context)
                    logMood("mood-wait", context: context)
                    if (state["checkIns"] as? Int ?? 0) >= 3, (state["kvs.moodAlertSentAt"] as? Double ?? 0) > 0 { break }
                    try? await Task.sleep(for: .seconds(15))
                }
            }
            let before = UserDefaults.standard.object(forKey: "mirror.lastMoodAlertSent") as? Date
            logMood("mood-check-before", context: context)
            await mirrorApp.checkMoodAlertIfNeeded(context: context)
            let after = UserDefaults.standard.object(forKey: "mirror.lastMoodAlertSent") as? Date
            logMood("mood-check-after", context: context, extra: ["sentNow": after != nil && after != before])
        }
        guard args.contains("--wipeTestReport") else { return }
        for _ in 0..<24 {
            await snapshot(context: context, label: "tick")
            try? await Task.sleep(for: .seconds(15))
        }
    }

    @MainActor
    static func logMood(_ event: String, context: ModelContext, extra: [String: Any] = [:]) {
        var line = moodState(context: context).merging(extra) { $1 }
        line["event"] = event
        log(line)
    }

    /// The mood alert's and check-in's inputs on this device: moments (seconds since 1970) and counts.
    @MainActor
    static func moodState(context: ModelContext) -> [String: Any] {
        let entries = InsightScope(context: context).filter((try? context.fetch(FetchDescriptor<Entry>())) ?? [])
        let checkIns = (try? context.fetch(FetchDescriptor<MoodCheckIn>())) ?? []
        let streak = MoodLog.recentNegativeStreak(entries: entries, checkIns: checkIns)
        let last = mirrorApp.lastMoodAlertSent()
        let cooldown = UserDefaults.standard.object(forKey: "mirror.lastMoodAlertSent") as? Date
        return [
            "checkIns": checkIns.count, "streak": streak.count,
            "isDeep": SubscriptionService.shared.isDeep,
            "kvs.moodAlertSentAt": NSUbiquitousKeyValueStore.default.double(forKey: "moodAlertSentAt"),
            "local.moodAlertSentAt": cooldown?.timeIntervalSince1970 ?? 0,
            "alreadySent": MoodLog.moodAlertAlreadySent(lastSentAt: last, runStart: streak.firstDay),
            "kvs.moodCheckInShownAt": NSUbiquitousKeyValueStore.default.double(forKey: MoodCheckInShownDay.cloudKey),
            "checkInShownToday": MoodCheckInShownDay.isShownToday(),
        ]
    }

    @MainActor
    static func snapshot(context: ModelContext, label: String) async {
        func count<T: PersistentModel>(_ type: T.Type) -> Int { (try? context.fetchCount(FetchDescriptor<T>())) ?? -1 }
        var line: [String: Any] = [
            "event": label,
            "local.Entry": count(Entry.self),
            "local.MoodCheckIn": count(MoodCheckIn.self),
            "local.Insight": count(Insight.self),
            "local.JournalErasure": count(JournalErasure.self),
            "local.TrashedEntry": count(TrashedEntry.self),
            "restoreOffer": JournalSafety.shared.restoreOffer.map { "\($0.entries)/\($0.checkIns)" } ?? "none",
            "wipe.pending": JournalCloudWipe.isPending,
            "lastExport": JournalSafety.shared.lastExportSucceededStart.map { Int($0.timeIntervalSince1970) } ?? 0,
            "backup": { let b = LocalJournalBackup.loadState(); return "\(b.entryCount)@\(b.snapshotAt.map { Int($0.timeIntervalSince1970) } ?? 0)\(b.frozen ? " frozen" : "")" }(),
            "wipe.last": JournalCloudWipe.lastOutcome?.rawValue ?? "none",
            "wipe.clearedAt": JournalCloudWipe.clearedAt.map { $0.timeIntervalSince1970 } ?? 0,
            "wipe.line": JournalCloudWipe.line().map { "\($0)" } ?? "none",
            "in.account": JournalSafety.shared.accountAvailable.map { "\($0)" } ?? "nil",
            "in.exportError": JournalSafety.shared.exportError.map { "\($0.label)\($0.isTransient ? " transient" : "")" } ?? "none",
            "in.lastCheckFailed": JournalCloudWipe.Status.shared.lastCheckFailed,
            "chk.count": JournalCloudWipe.debugChecks,
            "chk.last": "\(JournalCloudWipe.debugLastResult) err \(JournalCloudWipe.debugLastError)",
        ]
        let container = CKContainer.default()
        let db = container.privateCloudDatabase

        // Which account, as a short hash of the container-scoped user record id: two devices
        // share a private database only when these match. Never the Apple ID itself.
        if let status = try? await container.accountStatus() { line["account"] = status.rawValue }
        if let user = try? await container.userRecordID() {
            line["user"] = String(user.recordName.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }, radix: 16)
        }
        do {
            _ = try await db.recordZone(for: Self.zoneID)
            var byType: [String: Int] = [:]
            var token: CKServerChangeToken?
            var more = true
            while more {
                let changes = try await db.recordZoneChanges(inZoneWith: Self.zoneID, since: token, desiredKeys: [])
                for (_, result) in changes.modificationResultsByID {
                    if case .success(let mod) = result { byType[mod.record.recordType, default: 0] += 1 }
                }
                token = changes.changeToken
                more = changes.moreComing
            }
            line["zone"] = "present"
            for (type, n) in byType { line["cloud.\(type)"] = n }
        } catch {
            line["zone"] = (error as? CKError)?.code == .zoneNotFound ? "absent" : "error \((error as? CKError)?.code.rawValue ?? -1)"
        }
        log(line)
    }

    @MainActor
    static func cloudEntryCount() async -> Int {
        let db = CKContainer.default().privateCloudDatabase
        var n = 0
        var token: CKServerChangeToken?
        var more = true
        do {
            while more {
                let changes = try await db.recordZoneChanges(inZoneWith: Self.zoneID, since: token, desiredKeys: [])
                for (_, result) in changes.modificationResultsByID {
                    if case .success(let mod) = result, mod.record.recordType == "CD_Entry" { n += 1 }
                }
                token = changes.changeToken
                more = changes.moreComing
            }
        } catch { return -1 }
        return n
    }

    static func log(_ fields: [String: Any]) {
        var fields = fields
        fields["t"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              var line = String(data: data, encoding: .utf8) else { return }
        // Counts only: stderr too (unbuffered), since the Mac's app container can't be read from outside.
        FileHandle.standardError.write(Data(("[WipeTest] " + line + "\n").utf8))
        line += "\n"
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}
#endif
