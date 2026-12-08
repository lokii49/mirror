import Foundation
import SwiftData

/// When the mood check-in opens by itself. iPhone and iPad: the first launch or return to the
/// foreground after the check-in time. Mac (3.1.10, backlog 19, owner option C): at the check-in
/// time when MirrorNotes is in front, else the first time it comes back after it
/// (`MacMoodCheckInTrigger`). Either way at most once a day: every presentation (by itself, the
/// reminder, Log mood) stamps `MoodCheckInShownDay`, so "Not now" counts.
enum MoodCheckInPrompt {
    /// Today's check-in time.
    static func time(on now: Date, hour: Int, minute: Int, calendar: Calendar = .current) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now)
    }

    /// Past today's check-in time, and the check-in hasn't been shown today
    /// (`MoodCheckInShownDay.isShownToday`).
    static func isDue(now: Date, hour: Int, minute: Int, shownToday: Bool, calendar: Calendar = .current) -> Bool {
        guard !shownToday, let time = time(on: now, hour: hour, minute: minute, calendar: calendar) else { return false }
        return now >= time
    }

    /// The next check-in time after `now`: today's if it's still ahead, else tomorrow's.
    static func nextTime(after now: Date, hour: Int, minute: Int, calendar: Calendar = .current) -> Date? {
        guard let today = time(on: now, hour: hour, minute: minute, calendar: calendar) else { return nil }
        if today > now { return today }
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
        return time(on: tomorrow, hour: hour, minute: minute, calendar: calendar)
    }

    /// A mood is already on the books for today: a check-in, or an entry's mood. An entry in a
    /// kept-out collection doesn't answer "how are you today?" (InsightScope). One rule for "what
    /// was the mood, and when": `MoodLog.dailyMoods`.
    @MainActor
    static func hasMoodToday(context: ModelContext, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let startOfDay = calendar.startOfDay(for: now)
        let checkIns = (try? context.fetch(
            FetchDescriptor<MoodCheckIn>(predicate: #Predicate { $0.createdAt >= startOfDay })
        )) ?? []
        let todaysEntries = InsightScope(context: context).filter((try? context.fetch(
            FetchDescriptor<Entry>(predicate: #Predicate { $0.createdAt >= startOfDay })
        )) ?? [])
        return MoodLog.dailyMoods(entries: todaysEntries, checkIns: checkIns, calendar: calendar)[startOfDay] != nil
    }
}

/// "Already shown today", shared by the person's iPhone, iPad and Mac through iCloud key-value
/// storage (owner, 2026-12-07): "Not now" on one device stops the others asking later that day.
///
/// Stored as the moment it was last shown (`moodCheckInShownAt`, seconds since 1970), on the
/// device and in iCloud, never as a day: each device asks "same day as now?" in its own calendar
/// and time zone at the moment of asking. Day strings went wrong across time zones (a device
/// already on the 7th silenced one still on the 6th for two days), for a person who travels, and
/// in non-Gregorian calendars. A moment more than `futureTolerance` ahead of now (a clock that was
/// set ahead) is ignored, and the next presentation replaces it, so it can't silence the prompt
/// until that date. Only the moment is stored, never journal content. 3.1.9 and earlier wrote a
/// day string (`legacyKey`) on the device only; it is read on the upgrade day and dropped on the
/// next stamp. Without the entitlement (test copies) iCloud just stays empty.
enum MoodCheckInShownDay {
    /// The moment, on this device (UserDefaults) and in iCloud.
    static let key = "moodCheckInShownAt"
    static let cloudKey = "moodCheckInShownAt"
    /// 3.1.9 and earlier: "yyyy-MM-dd", this device only.
    static let legacyKey = "moodCheckInShownDay"
    /// Clocks of one person's devices differ by seconds; more than this ahead is a wrong clock.
    static let futureTolerance: TimeInterval = 10 * 60

    /// `seconds` as a moment worth trusting at `now`: set, and not in the future beyond the tolerance.
    nonisolated static func usable(_ seconds: Double, now: Date) -> Double? {
        seconds > 0 && seconds <= now.timeIntervalSince1970 + futureTolerance ? seconds : nil
    }

    /// Shown on `now`'s day in `calendar`: by the stored moment, or (upgrade day) the old day string.
    nonisolated static func isShownToday(shownAt: Double, legacyDay: String?, now: Date,
                                         calendar: Calendar = .current) -> Bool {
        if let moment = usable(shownAt, now: now),
           calendar.isDate(Date(timeIntervalSince1970: moment), inSameDayAs: now) { return true }
        return legacyDay != nil && legacyDay == DateHelpers.dayIdentifier(for: now)
    }

    /// This device's answer, after taking in another device's moment.
    @MainActor
    static func isShownToday(now: Date = Date(), defaults: UserDefaults = .standard,
                             cloud: NSUbiquitousKeyValueStore? = .default, calendar: Calendar = .current) -> Bool {
        pull(now: now, defaults: defaults, cloud: cloud)
        return isShownToday(shownAt: defaults.double(forKey: key), legacyDay: defaults.string(forKey: legacyKey),
                            now: now, calendar: calendar)
    }

    /// The moment iCloud should hold after a presentation at `moment`, or nil to leave it: a later
    /// usable moment is already there.
    nonisolated static func cloudMoment(stamping moment: Date, over stored: Double) -> Double? {
        if let stored = usable(stored, now: moment), stored >= moment.timeIntervalSince1970 { return nil }
        return moment.timeIntervalSince1970
    }

    /// This device's moment after reading iCloud's, or nil when it stays: iCloud's is newer and usable.
    nonisolated static func mergedMoment(local: Double, cloud: Double, now: Date) -> Double? {
        guard let cloud = usable(cloud, now: now) else { return nil }
        return cloud > (usable(local, now: now) ?? 0) ? cloud : nil
    }

    /// Every presentation stamps the moment, here and for the other devices. It replaces this
    /// device's mark outright, so a mark from a clock that was ahead can't outlive it.
    @MainActor
    static func stamp(at moment: Date = Date(), defaults: UserDefaults = .standard,
                      cloud: NSUbiquitousKeyValueStore? = .default) {
        defaults.set(moment.timeIntervalSince1970, forKey: key)
        defaults.removeObject(forKey: legacyKey)
        if let cloud, let next = cloudMoment(stamping: moment, over: cloud.double(forKey: cloudKey)) {
            cloud.set(next, forKey: cloudKey)
        }
    }

    /// Takes another device's newer moment into this one's mark.
    @MainActor
    static func pull(now: Date = Date(), defaults: UserDefaults = .standard,
                     cloud: NSUbiquitousKeyValueStore? = .default) {
        guard let cloud, let merged = mergedMoment(local: defaults.double(forKey: key),
                                                   cloud: cloud.double(forKey: cloudKey), now: now) else { return }
        defaults.set(merged, forKey: key)
    }

    @MainActor private static var observer: NSObjectProtocol?

    /// Listens for another device's stamp and asks iCloud for the latest; call on every
    /// foreground (idempotent).
    @MainActor
    static func sync() {
        let cloud = NSUbiquitousKeyValueStore.default
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main
            ) { _ in
                MainActor.assumeIsolated { pull() }
            }
        }
        cloud.synchronize()
        pull()
    }
}
