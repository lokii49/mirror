import Testing
import Foundation
import UserNotifications
@testable import mirror

// NotificationService.notificationSnippet is pure string truncation with no notification-center
// dependency — the rest of the notification-gating logic (permission timing, category
// registration) needs a UNUserNotificationCenter fake this suite doesn't have, so only this piece
// is covered.
@Suite("NotificationService.notificationSnippet")
struct NotificationSnippetTests {

    @Test func shortTextReturnedUnchanged() {
        #expect(NotificationService.notificationSnippet("A short reflection.") == "A short reflection.")
    }

    @Test func longTextTruncatesAtWordBoundary() {
        let text = "This reflection goes on for quite a while about several different things you wrote"
        let result = NotificationService.notificationSnippet(text, limit: 30)
        #expect(result == "This reflection goes on for…")
        #expect(!(result?.hasSuffix(" …") ?? false))
    }

    @Test func noSpaceBeforeLimitStillTruncates() {
        let text = String(repeating: "a", count: 80)
        let result = NotificationService.notificationSnippet(text, limit: 30)
        #expect(result?.count == 31)
        #expect(result?.hasSuffix("…") == true)
    }

    @Test func emptyStringReturnsNil() {
        #expect(NotificationService.notificationSnippet("") == nil)
    }

    @Test func whitespaceOnlyReturnsNil() {
        #expect(NotificationService.notificationSnippet("   \n  ") == nil)
    }

    @Test func exactlyAtLimitReturnedUnchanged() {
        let text = String(repeating: "b", count: 60)
        #expect(NotificationService.notificationSnippet(text, limit: 60) == text)
    }
}

// "Ready" notices for a digest or report fire once (audit H2, 2026-12-09): in the morning when the
// insight was made overnight, else right away.
@Suite("NotificationService.readyFireDate")
struct ReadyFireDateTests {
    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }

    private static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func madeOvernightWaitsForTheMorning() {
        let now = Self.date(13, 3, 10)   // Sunday 03:10, the nightly pass
        #expect(NotificationService.readyFireDate(now: now, hour: 7, calendar: Self.calendar) == Self.date(13, 7))
    }

    @Test func madeAfterTheHourGoesOutRightAway() {
        let now = Self.date(13, 15, 30)
        let fire = NotificationService.readyFireDate(now: now, hour: 7, calendar: Self.calendar)
        #expect(fire > now && fire.timeIntervalSince(now) < 60)
    }

    @Test func exactlyOnTheHourGoesOutRightAway() {
        let now = Self.date(28, 9)
        let fire = NotificationService.readyFireDate(now: now, hour: 9, calendar: Self.calendar)
        #expect(fire > now && fire.timeIntervalSince(now) < 60)
    }
}

// Against the real notification center of the test host (audit H1/H2, 2026-12-09).
@Suite("NotificationService scheduling", .serialized)
struct NotificationSchedulingTests {
    private static let checkInID = "mirror.moodCheckIn"
    private static let digestID = "mirror.weeklyDigest"
    private static let monthlyID = "mirror.monthlyReport"

    private static func pendingIDs() async -> Set<String> {
        Set(await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier))
    }

    /// Settings › Notifications off: nothing is scheduled, whatever the system permission.
    @Test func switchOffSchedulesNothing() async throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: NotificationService.enabledKey)
        defer { defaults.set(saved, forKey: NotificationService.enabledKey) }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.checkInID])

        defaults.set(false, forKey: NotificationService.enabledKey)
        await NotificationService.scheduleMoodCheckIn(hour: 9, minute: 0)
        #expect(!(await Self.pendingIDs()).contains(Self.checkInID))

        // With the switch on, it schedules when the system allows notifications at all.
        defaults.set(true, forKey: NotificationService.enabledKey)
        let status = await center.notificationSettings().authorizationStatus
        await NotificationService.scheduleMoodCheckIn(hour: 9, minute: 0)
        if status == .authorized || status == .provisional {
            #expect((await Self.pendingIDs()).contains(Self.checkInID))
        }
        center.removePendingNotificationRequests(withIdentifiers: [Self.checkInID])
    }

    /// The repeating "ready" requests 3.1.10 and earlier left go; a one-time one stays.
    @Test func repeatingReadyNoticesAreRemoved() async throws {
        let center = UNUserNotificationCenter.current()
        var weekly = DateComponents(); weekly.weekday = 1; weekly.hour = 7
        var monthly = DateComponents(); monthly.day = 2; monthly.hour = 9
        let content = UNMutableNotificationContent()
        content.body = "Synthetic test notice"
        try await center.add(UNNotificationRequest(identifier: Self.digestID, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: weekly, repeats: true)))
        try await center.add(UNNotificationRequest(identifier: Self.monthlyID, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3600, repeats: false)))

        await NotificationService.removeRepeatingReadyNotices()
        let left = await Self.pendingIDs()
        #expect(!left.contains(Self.digestID))
        #expect(left.contains(Self.monthlyID))

        NotificationService.cancelMonthlyReportNotice()
        #expect(!(await Self.pendingIDs()).contains(Self.monthlyID))
    }
}
