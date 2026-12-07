import Foundation
import SwiftData

/// When the mood check-in opens by itself. iPhone and iPad: the first time the app comes to the
/// foreground after the check-in time. Mac (3.1.10, backlog 19, owner option C): at the check-in
/// time when MirrorNotes is in front, else the first time it comes back after it
/// (`MacMoodCheckInTrigger`). Either way at most once a day: every presentation (by itself, the
/// reminder, Log mood) stamps `moodCheckInShownDay`, so "Not now" counts.
enum MoodCheckInPrompt {
    /// Today's check-in time.
    static func time(on now: Date, hour: Int, minute: Int, calendar: Calendar = .current) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now)
    }

    /// Past today's check-in time, and the check-in hasn't been shown today. A mark later than
    /// today (another device on a clock or time zone ahead) counts as shown: stamping today
    /// can't replace it, so treating it as not shown would reopen the sheet on every foreground.
    static func isDue(now: Date, hour: Int, minute: Int, shownDay: String, calendar: Calendar = .current) -> Bool {
        guard shownDay < MoodCheckInShownDay.day(of: now, calendar: calendar),
              let time = time(on: now, hour: hour, minute: minute, calendar: calendar) else { return false }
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
/// iCloud holds only the moment it was last shown (`moodCheckInShownAt`, seconds since 1970, no
/// journal content); each device turns that moment into its own calendar day, so devices in
/// different time zones agree on "today" for each of them (a day string from a device already on
/// tomorrow would make the other skip a day). `moodCheckInShownDay` in UserDefaults (read by
/// `@AppStorage`) is this device's day; the later one wins. Versions before this one keep their
/// own mark. Without the entitlement (test copies) iCloud just stays empty.
enum MoodCheckInShownDay {
    /// This device's day, "yyyy-MM-dd" (UserDefaults).
    static let key = "moodCheckInShownDay"
    /// The moment it was last shown on any device (iCloud key-value storage).
    static let cloudKey = "moodCheckInShownAt"

    /// The day `date` falls on in `calendar`, as `DateHelpers.dayIdentifier` writes it.
    nonisolated static func day(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The later of two day identifiers ("yyyy-MM-dd" sorts as text); nil when neither is a day.
    nonisolated static func later(_ a: String?, _ b: String?) -> String? {
        let days = [a, b].compactMap { $0 }.filter { !$0.isEmpty }
        return days.max()
    }

    /// The moment iCloud should hold after a presentation at `moment`: the later one, nil when
    /// the stored one is already later (a device whose clock runs ahead).
    nonisolated static func cloudMoment(stamping moment: Date, over stored: Double) -> Double? {
        let seconds = moment.timeIntervalSince1970
        return seconds > stored ? seconds : nil
    }

    /// This device's mark after reading another device's moment: the later day, in this
    /// device's calendar. Nil when nothing changes.
    nonisolated static func mergedDay(local: String?, cloudMoment: Double, calendar: Calendar = .current) -> String? {
        guard cloudMoment > 0 else { return nil }
        let merged = later(local, day(of: Date(timeIntervalSince1970: cloudMoment), calendar: calendar))
        return merged == local ? nil : merged
    }

    /// Every presentation stamps the moment, here (as today's day) and for the other devices.
    @MainActor
    static func stamp(at moment: Date = Date(), defaults: UserDefaults = .standard,
                      cloud: NSUbiquitousKeyValueStore? = .default, calendar: Calendar = .current) {
        defaults.set(later(defaults.string(forKey: key), day(of: moment, calendar: calendar)), forKey: key)
        if let cloud, let next = cloudMoment(stamping: moment, over: cloud.double(forKey: cloudKey)) {
            cloud.set(next, forKey: cloudKey)
        }
    }

    /// Takes another device's later moment into this one's mark, as this device's day.
    @MainActor
    static func pull(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = .default,
                     calendar: Calendar = .current) {
        guard let cloud, let merged = mergedDay(local: defaults.string(forKey: key),
                                                cloudMoment: cloud.double(forKey: cloudKey),
                                                calendar: calendar) else { return }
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
