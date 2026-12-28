import Testing
import Foundation
@testable import mirror

// Free gets one real daily reflection per ISO Monday–Sunday week (owner, 2026-12-17), and a
// Core/Deep trial opens Ask at 3 entries. Pure date and count rules, no model or device.
@Suite("Free weekly reflection + trial Ask gate")
@MainActor
struct FreeWeeklyReflectionTests {

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    // 2026-12-14 is a Monday, 2026-12-20 the Sunday of that week, 2026-12-21 the next Monday.

    @Test func noReflectionYet_weekIsOpen() {
        #expect(!FreeReflectionAllowance.usedThisWeek(realReflectionDates: [Date](), now: date(2026, 12, 16)))
    }

    @Test func reflectionEarlierThisWeek_weekIsUsed() {
        #expect(FreeReflectionAllowance.usedThisWeek(realReflectionDates: [date(2026, 12, 14, 9)], now: date(2026, 12, 20, 22)))
    }

    @Test func reflectionLastSunday_newWeekIsOpen() {
        #expect(!FreeReflectionAllowance.usedThisWeek(realReflectionDates: [date(2026, 12, 20, 21)], now: date(2026, 12, 21, 8)))
    }

    /// The week is ISO Monday–Sunday whatever the locale: a Saturday reflection still blocks Sunday.
    @Test func saturdayReflection_blocksSunday() {
        #expect(FreeReflectionAllowance.usedThisWeek(realReflectionDates: [date(2026, 12, 19)], now: date(2026, 12, 20)))
    }

    @Test func nextWeekStart_isFollowingMonday() {
        let next = FreeReflectionAllowance.nextWeekStart(after: date(2026, 12, 16))!
        #expect(Calendar.current.isDate(next, inSameDayAs: date(2026, 12, 21)))
        #expect(Calendar.current.component(.hour, from: next) == 0)
    }

    @Test func nextWeekStart_fromSunday_isNextDay() {
        let next = FreeReflectionAllowance.nextWeekStart(after: date(2026, 12, 20, 23))!
        #expect(Calendar.current.isDate(next, inSameDayAs: date(2026, 12, 21)))
    }

    @Test func nextWeekStart_acrossYearEnd() {
        // 2026-12-31 is a Thursday; its ISO week ends Sunday 2027-01-03.
        let next = FreeReflectionAllowance.nextWeekStart(after: date(2026, 12, 31))!
        #expect(Calendar.current.isDate(next, inSameDayAs: date(2027, 1, 4)))
    }

    @Test func askRequiredEntries_trialIsThree_otherwiseSeven() {
        #expect(AskState.requiredEntries(isInTrial: true) == 3)
        #expect(AskState.requiredEntries(isInTrial: false) == 7)
    }

    @Test func askGateMet_staysOpenWithFewerEntries() {
        let defaults = UserDefaults(suiteName: "FreeWeeklyReflectionTests.\(UUID().uuidString)")!
        #expect(AskState.entriesStillNeeded(entryCount: 5, defaults: defaults) == (SubscriptionService.shared.isInTrial ? 0 : 2))
        defaults.set(true, forKey: AskState.askEntriesGateMetKey)
        #expect(AskState.entriesStillNeeded(entryCount: 1, defaults: defaults) == 0)
    }
}
