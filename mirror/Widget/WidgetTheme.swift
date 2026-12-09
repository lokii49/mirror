import WidgetKit
import SwiftUI

// Shared by every widget in this folder. The widget extension is a separate
// target with no access to the app's `MirrorTheme`, so before this file each
// widget hand-copied the same handful of `Color(red:…)` literals and the same
// `widget.tier` reads. Those are consolidated here.
//
// The values are the DARK variant of the matching `MirrorTheme` tokens, frozen
// as hex integers — widgets render dark chrome regardless of system appearance,
// so this deliberately does NOT use `MirrorTheme.hex(dark:light:)`'s adaptive
// `UIColor { trait in … }` form. `WidgetThemeTokenTests` asserts each value
// still matches its `MirrorTheme` counterpart so the two can't silently drift.
enum WidgetTheme {
    /// Non-adaptive hex → Color. No trait lookup: the widget palette is fixed-dark.
    static func hex(_ v: UInt32) -> Color {
        Color(
            red:   Double((v >> 16) & 0xFF) / 255,
            green: Double((v >> 8) & 0xFF) / 255,
            blue:  Double(v & 0xFF) / 255
        )
    }

    static let bgTop        = hex(0x241C22)  // MirrorTheme.inkRaised (dark)
    static let bgBottom      = hex(0x1C171A)  // MirrorTheme.inkMid (dark)
    static let violet        = hex(0xC98BC6)  // MirrorTheme.violet (dark)
    static let violetLight    = hex(0xD8A3D4)  // MirrorTheme.violetLight (dark)
    static let ember          = hex(0xF97B8B)  // MirrorTheme.ember (dark)

    /// `MirrorTheme.moodColor(for:)`, frozen: the twelve mood colours, with the six difficult
    /// moods dusted (2026-10-21 design review). Until then the map widgets painted moods in
    /// system colours (`.yellow`, `.indigo`, `.gray.opacity(0.5)`…) that never matched the
    /// app. Mood colours are the same in both appearances, so no dark/light pair. nil for an
    /// unknown mood, so each widget keeps its own fallback. Pinned by `WidgetThemeTokenTests`.
    static func moodColor(for mood: String) -> Color? {
        switch mood {
        case "Joyful":      return hex(0xFFD54F)
        case "Grateful":    return hex(0x66BB6A)
        case "Peaceful":    return hex(0x81D4FA)
        case "Content":     return hex(0x4DB6AC)
        case "Energized":   return hex(0xFF9800)
        case "Hopeful":     return hex(0x9575CD)
        case "Anxious":     return hex(0xD4A84B)
        case "Overwhelmed": return hex(0xD96A63)
        case "Frustrated":  return hex(0xD98A4F)
        case "Drained":     return hex(0x9A96A3)
        case "Sad":         return hex(0x6A9FD1)
        case "Numb":        return hex(0xC3CBD1)
        default:            return nil
        }
    }

    /// The moods `moodColor(for:)` knows, for tests and legends.
    static let moods = ["Joyful", "Grateful", "Peaceful", "Content", "Energized", "Hopeful",
                        "Anxious", "Overwhelmed", "Frustrated", "Drained", "Sad", "Numb"]
}

// App-group access shared across widgets. Kept as free functions with the exact
// bodies the widgets used before, so this is a move, not a rewrite.
enum WidgetShared {
    /// App Lock is on (the app mirrors its setting here): widgets show counts and moods but no
    /// journal words (owner, 2026-12-09).
    static let appLockKey = "widget.appLock"
    static func appLockOn() -> Bool {
        UserDefaults(suiteName: appGroupID)?.bool(forKey: appLockKey) ?? false
    }

    /// Streak and "written today" from the per-day entry counts (`widget.entries.heatmap`, keys
    /// `yyyy-MM-dd`), worked out at the moment asked. The widget reads the counts and decides
    /// itself: the app's stored flags were only rewritten when the app ran, so the lock screen
    /// said "Written today" all of the next day (audit L5).
    static func writingStatus(countByDay: [String: Int], now: Date = .now, calendar: Calendar = .current)
        -> (streak: Int, wroteToday: Bool) {
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        let today = calendar.startOfDay(for: now)
        let wroteToday = (countByDay[fmt.string(from: today)] ?? 0) > 0
        var day = today
        if !wroteToday {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  (countByDay[fmt.string(from: yesterday)] ?? 0) > 0 else { return (0, false) }
            day = yesterday
        }
        var streak = 0
        while (countByDay[fmt.string(from: day)] ?? 0) > 0 {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return (streak, wroteToday)
    }

    /// `writingStatus` from the counts the app last wrote to the app group.
    static func storedWritingStatus(now: Date = .now) -> (streak: Int, wroteToday: Bool) {
        guard let data = UserDefaults(suiteName: appGroupID)?.data(forKey: "widget.entries.heatmap"),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data) else { return (0, false) }
        return writingStatus(countByDay: counts, now: now)
    }

    static let appGroupID = "group.com.lokesh.mirror"

    // App-group keys for the two 2.1.0 insight widgets. Declared here (not in
    // `WidgetBridge`) because `WidgetBridge` is app-target-only — it pulls in
    // SwiftData / `InsightService` — while the widget extension needs to read
    // these keys too. The app writes them via `WidgetBridge`.
    static let digestThemeKey   = "widget.digest.theme.text"
    static let digestWeekKey    = "widget.digest.weekIdentifier"
    static let monthlyImageKey  = "widget.monthlyReport.image.text"
    static let monthlyPeriodKey = "widget.monthlyReport.periodIdentifier"

    // Monthly prices for the locked states, as StoreKit formats them for this storefront
    // ("$2.99", "2,99 €", "₹299"). `SubscriptionService.loadProducts` writes them; the widget
    // extension can't run RevenueCat. Absent until products have loaded once, and for as long
    // as every feature is free (the paywall never loads them then, and nothing is locked).
    static let corePriceKey = "widget.price.coreMonthly"
    static let deepPriceKey = "widget.price.deepMonthly"

    /// A locked state's second line: "Core · 2,99 €/mo" in the storefront's own currency, or
    /// just "Core" while no price has been published. Never a typed-in dollar amount: Apple
    /// charges each country its own price, so "$2.99" was wrong everywhere but the US.
    static func lockedTierLabel(deep: Bool = false) -> Text {
        let price = UserDefaults(suiteName: appGroupID)?.string(forKey: deep ? deepPriceKey : corePriceKey)
        if deep {
            return price.map { Text("Deep · \($0)/mo") } ?? Text("Deep")
        }
        return price.map { Text("Core · \($0)/mo") } ?? Text("Core")
    }

    /// "free" | "core" | "deep"
    static func tier() -> String {
        UserDefaults(suiteName: appGroupID)?.string(forKey: "widget.tier") ?? "free"
    }

    /// Core+ — the gate most premium widgets use (`NudgeWidget`, `PromptWidget`, …).
    static func isSubscribed() -> Bool {
        let t = tier()
        return t == "core" || t == "deep"
    }

    /// Deep only. A distinct predicate from `isSubscribed()` — the Monthly Report
    /// widget is priced at Deep, not Core, so it must NOT unlock for a
    /// Core subscriber.
    static func isDeep() -> Bool {
        tier() == "deep"
    }

    /// Which period a stored digest or report is from, relative to now (backlog A16). Between
    /// digests (Monday–Saturday) and before the month-end report, the widgets show the previous
    /// one, labelled, instead of an empty placeholder; anything older shows the placeholder.
    enum StoredPeriod { case current, previous, older }

    static func storedPeriod(_ stored: String?, current: String, previous: String) -> StoredPeriod {
        switch stored {
        case current?: .current
        case previous?: .previous
        default: .older
        }
    }

    static func previousDigestWeek(before now: Date) -> String {
        DateHelpers.digestWeekIdentifier(for: Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now)
    }

    static func previousMonth(before now: Date) -> String {
        DateHelpers.monthIdentifier(for: Calendar.current.date(byAdding: .month, value: -1, to: now) ?? now)
    }
}


/// What a widget shows in place of journal words while App Lock is on (owner picked "count + lock",
/// 2026-12-09).
struct WidgetAppLockLine: View {
    var plural = false
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 10))
            (plural ? Text("Open to see them") : Text("Open to see it"))
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.7))
        .accessibilityElement(children: .combine)
    }
}

/// A reflection, digest or report widget while App Lock is on: its title and the lock line.
struct WidgetAppLockedCard: View {
    let title: LocalizedStringKey
    let link: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(WidgetTheme.violetLight)
            Spacer(minLength: 0)
            WidgetAppLockLine()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [WidgetTheme.bgTop, WidgetTheme.bgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .widgetURL(URL(string: link))
    }
}
