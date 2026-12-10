import Foundation

/// Where a mood reading came from.
enum MoodOrigin: String, Codable {
    /// A mood tagged on a journal entry (auto-detected or set by hand).
    case entry
    /// A standalone daily check-in — one tap, no writing.
    case checkIn
}

/// One mood reading at one moment.
struct MoodEvent: Identifiable {
    let id: UUID
    let date: Date
    let mood: String
    let origin: MoodOrigin

    /// 1–5 scale from `MirrorTheme.moodScore`; nil for an unrecognized label.
    var score: Double? { MirrorTheme.moodScore[mood] }
}

/// Single source of truth for "what was the user's mood, and when" — merges
/// journal-entry moods (`Entry.mood`) and standalone daily check-ins
/// (`MoodCheckIn`) under one set of rules, so every surface (Mood Timeline,
/// the weekly chart on Insights, the Mood Map widget, the low-mood alert)
/// gives the same answer.
///
/// Every function here is pure: the caller passes the already-loaded `entries`
/// and `checkIns`. `Entry.mood` decrypts on every access, so these MUST be
/// called off the view body — from `.task` / `.onChange` into `@State`, never
/// inline in `body`.
///
/// Deliberately NOT wired into the writing streak: a streak counts days the
/// user *wrote*, by definition — a mood tap isn't writing. That's a permanent
/// line, not a v1 shortcut.
enum MoodLog {

    /// All mood events, optionally clipped to `range` (nil = all time),
    /// sorted ascending by date (oldest first, newest last).
    static func events(
        in range: DateInterval? = nil,
        origins: Set<MoodOrigin> = [.entry, .checkIn],
        entries: [Entry],
        checkIns: [MoodCheckIn]
    ) -> [MoodEvent] {
        var out: [MoodEvent] = []

        if origins.contains(.entry) {
            for entry in entries {
                guard let mood = entry.mood, !mood.isEmpty else { continue }
                guard range?.contains(entry.createdAt) ?? true else { continue }
                out.append(MoodEvent(id: entry.id, date: entry.createdAt, mood: mood, origin: .entry))
            }
        }
        if origins.contains(.checkIn) {
            for checkIn in checkIns {
                guard let mood = checkIn.decryptedMood, !mood.isEmpty else { continue }
                guard range?.contains(checkIn.createdAt) ?? true else { continue }
                out.append(MoodEvent(id: checkIn.id, date: checkIn.createdAt, mood: mood, origin: .checkIn))
            }
        }

        return out.sorted { $0.date < $1.date }
    }

    /// One representative mood per calendar day: the latest event of that day
    /// wins — whichever the user logged later, an entry mood or a check-in.
    static func dailyMoods(
        in range: DateInterval? = nil,
        origins: Set<MoodOrigin> = [.entry, .checkIn],
        entries: [Entry],
        checkIns: [MoodCheckIn],
        calendar: Calendar = .current
    ) -> [Date: MoodEvent] {
        var byDay: [Date: MoodEvent] = [:]
        for event in events(in: range, origins: origins, entries: entries, checkIns: checkIns) {
            let day = calendar.startOfDay(for: event.date)
            if let existing = byDay[day], existing.date >= event.date { continue }
            byDay[day] = event
        }
        return byDay
    }

    /// How many of the user's most recent mood-*days* are all negative — the
    /// signal behind the Deep low-mood alert and the Mood Timeline banner.
    ///
    /// Walks mood-days newest-first. Days with **no** reading are simply absent
    /// from the walk (see the loop comment), so someone who journals every
    /// other day still registers; a day whose latest reading is non-negative
    /// ends the run. Only looks back `maxLookbackDays`, and only counts an
    /// active run — the most recent reading must be within `anchorGraceDays` of
    /// today, else a low patch from weeks ago would keep re-alerting.
    static func recentNegativeMoodDays(
        entries: [Entry],
        checkIns: [MoodCheckIn],
        negativeMoods: Set<String> = MirrorTheme.negativeMoods,
        maxLookbackDays: Int = 12,
        anchorGraceDays: Int = 2,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> Int {
        recentNegativeStreak(entries: entries, checkIns: checkIns, negativeMoods: negativeMoods,
                             maxLookbackDays: maxLookbackDays, anchorGraceDays: anchorGraceDays,
                             calendar: calendar, now: now).count
    }

    /// `recentNegativeMoodDays` plus where that run starts: its oldest hard day, or the lookback's
    /// first day when the run goes back past it. The streak's identity, so the mood alert fires
    /// once per run of hard days (owner, 2026-12-09).
    static func recentNegativeStreak(
        entries: [Entry],
        checkIns: [MoodCheckIn],
        negativeMoods: Set<String> = MirrorTheme.negativeMoods,
        maxLookbackDays: Int = 12,
        anchorGraceDays: Int = 2,
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> (count: Int, firstDay: Date?) {
        let byDay = dailyMoods(entries: entries, checkIns: checkIns, calendar: calendar)
        guard !byDay.isEmpty else { return (0, nil) }

        let today = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(byAdding: .day, value: -maxLookbackDays, to: today),
              let anchorFloor = calendar.date(byAdding: .day, value: -anchorGraceDays, to: today)
        else { return (0, nil) }

        let recent = byDay
            .filter { $0.key >= cutoff }
            .sorted { $0.key > $1.key }
        guard let latestDay = recent.first?.key, latestDay >= anchorFloor else { return (0, nil) }

        var count = 0
        var firstDay: Date?
        for (day, event) in recent {
            // `recent` holds only days that have a reading — gap days are absent,
            // which IS the gap-skip. Do not rewrite this to iterate calendar days.
            if negativeMoods.contains(event.mood) { count += 1; firstDay = day } else { break }
        }
        // No lighter day inside the lookback: the run may go back further.
        let runsPastLookback = count == recent.count
        return (count, runsPastLookback && count > 0 ? cutoff : firstDay)
    }

    /// Whether an alert was already sent during the current run of hard days: sent on or after the
    /// run's first day (`recentNegativeStreak`). A lighter day starts the next run afresh.
    static func moodAlertAlreadySent(lastSentAt: Date?, runStart: Date?, calendar: Calendar = .current) -> Bool {
        guard let lastSentAt, let runStart else { return false }
        return calendar.startOfDay(for: lastSentAt) >= calendar.startOfDay(for: runStart)
    }

    /// The mood read most often in `events`. A tie goes to the mood read most recently, so the
    /// answer doesn't change from launch to launch (a bare `Dictionary.max` picked a tied mood
    /// by hash order: "Mostly Anxious", then "Mostly Hopeful" on the same week).
    static func dominantMood(_ events: [MoodEvent]) -> String? {
        var counts: [String: Int] = [:]
        var latest: [String: Date] = [:]
        for event in events {
            counts[event.mood, default: 0] += 1
            latest[event.mood] = max(latest[event.mood] ?? .distantPast, event.date)
        }
        return counts.max { a, b in
            a.value != b.value ? a.value < b.value : (latest[a.key] ?? .distantPast) < (latest[b.key] ?? .distantPast)
        }?.key
    }
}
