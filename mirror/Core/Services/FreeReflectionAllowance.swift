import Foundation

/// Free gets one real daily reflection per week (owner, 2026-12-17; before that, one ever).
///
/// The week is the digest's fixed ISO Monday–Sunday week (`DateHelpers.digestWeekIdentifier`),
/// never the locale week, so every device and region agrees on when the next one opens. A
/// reflection counts by when it was made (`generatedAt`), which syncs. Fallback rows never count:
/// callers pass real reflections only. Core and Deep are not limited here.
enum FreeReflectionAllowance {
    /// A real reflection was already made in the week containing `now`.
    static func usedThisWeek(realReflectionDates: some Sequence<Date>, now: Date) -> Bool {
        let week = DateHelpers.digestWeekIdentifier(for: now)
        return realReflectionDates.contains { DateHelpers.digestWeekIdentifier(for: $0) == week }
    }

    /// The newest real reflection made in the week containing `now`, if any.
    static func thisWeeksReflection(_ realReflections: [Insight], now: Date) -> Insight? {
        let week = DateHelpers.digestWeekIdentifier(for: now)
        return realReflections
            .filter { DateHelpers.digestWeekIdentifier(for: $0.generatedAt) == week }
            .max { $0.generatedAt < $1.generatedAt }
    }

    /// Start of the Monday after the week containing `now`: when the next free reflection opens.
    static func nextWeekStart(after now: Date) -> Date? {
        guard let monday = DateHelpers.digestWeekDays(for: now)?.monday else { return nil }
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = Calendar.current.timeZone
        return cal.date(byAdding: .day, value: 7, to: monday)
    }
}
