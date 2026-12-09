import Testing
import Foundation
@testable import mirror

/// Owner decisions of 2026-12-09: mood alert once per streak, Sunday-evening digest.
struct OwnerDecisionTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    // MARK: Mood alert

    @Test func alertOncePerRunOfHardDays() {
        let runStart = cal.startOfDay(for: at(5, 9))
        // Sent on the run's third day: the same run doesn't alert again.
        #expect(MoodLog.moodAlertAlreadySent(lastSentAt: at(7, 21), runStart: runStart, calendar: cal))
        // Sent before this run began (a lighter day came between): a new run alerts.
        #expect(!MoodLog.moodAlertAlreadySent(lastSentAt: at(3, 21), runStart: runStart, calendar: cal))
        #expect(!MoodLog.moodAlertAlreadySent(lastSentAt: nil, runStart: runStart, calendar: cal))
    }

    // MARK: Sunday digest (6 December 2026 is a Sunday)

    @Test func oneMoreDigestOnSundayEvening() {
        let early = at(6, 0, 30)
        let wroteLater = at(6, 19)
        #expect(cal.component(.weekday, from: at(6, 12)) == 1)
        // 8 PM: written since, only one digest so far.
        #expect(InsightService.weeklyDigestNeedsRefresh(generatedAt: early, newestWeekEntry: wroteLater,
                                                        digestsThisWeek: 1, now: at(6, 20), calendar: cal))
        // Not before 6 PM.
        #expect(!InsightService.weeklyDigestNeedsRefresh(generatedAt: early, newestWeekEntry: at(6, 10),
                                                         digestsThisWeek: 1, now: at(6, 17), calendar: cal))
        // Not a third.
        #expect(!InsightService.weeklyDigestNeedsRefresh(generatedAt: at(6, 18, 30), newestWeekEntry: wroteLater,
                                                         digestsThisWeek: 2, now: at(6, 20), calendar: cal))
        // Not without new writing.
        #expect(!InsightService.weeklyDigestNeedsRefresh(generatedAt: early, newestWeekEntry: at(5, 22),
                                                         digestsThisWeek: 1, now: at(6, 20), calendar: cal))
    }
}
