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

extension SharedLLMState {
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

        /// The Sunday look-back is armed once and cancelled with nil; a waiting "ready" isn't replaced.
        @Test func lookBackArmsCancelsAndYieldsToReady() async throws {
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let sunday = Date().addingTimeInterval(3 * 86_400)

            await NotificationService.armWeeklyLookBack(at: sunday)
            var pending = await center.pendingNotificationRequests().first { $0.identifier == Self.digestID }
            #expect(pending?.content.body == String(localized: "Open MirrorNotes to look back on your week."))
            #expect(pending?.trigger?.repeats == false)

            await NotificationService.armWeeklyLookBack(at: nil)
            #expect(!(await Self.pendingIDs()).contains(Self.digestID))

            // Made at 6:00 tomorrow, so "ready" waits for 7:00 and is still pending below (an hour
            // ago fired it after 1 s: the look-back then found nothing waiting).
            let earlyTomorrow = Calendar.current.date(byAdding: .hour, value: 30, to: Calendar.current.startOfDay(for: Date()))!
            await NotificationService.announceWeeklyDigest(digestText: "You wrote, \"Synthetic test sentence.\" You seem calm.",
                                                           now: earlyTomorrow)
            await NotificationService.armWeeklyLookBack(at: sunday)
            pending = await center.pendingNotificationRequests().first { $0.identifier == Self.digestID }
            #expect(pending?.content.body == String(localized: "Your weekly reflection is ready."))
            NotificationService.cancelWeeklyDigestNotice()
        }

        /// The repeating "ready" requests 3.1.10 and earlier left go; a one-time one stays.
        @Test func repeatingReadyNoticesAreRemoved() async throws {
            let center = UNUserNotificationCenter.current()
            // Adding a request needs notification permission (UNErrorDomain 2003 without it), which
            // a CI simulator doesn't have: checked on a device where the host app is allowed.
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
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
}

// The Sunday notice armed ahead for a week that should get a digest (audit H2, 2026-12-09).
@Suite("NotificationService.weeklyLookBackDate")
struct WeeklyLookBackDateTests {
    private static func date(_ day: Int, _ hour: Int, calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    private static func fire(_ now: Date, subscribed: Bool = true, count: Int = 3, exists: Bool = false,
                             calendar: Calendar = .current) -> Date? {
        NotificationService.weeklyLookBackDate(now: now, subscribed: subscribed, weekEntryCount: count,
                                               digestExists: exists, calendar: calendar)
    }

    @Test func saturdayWithThreeEntriesArmsSunday7() {
        #expect(Self.fire(Self.date(12, 10)) == Self.date(13, 7))
    }

    @Test func sundayBefore7ArmsToday() {
        #expect(Self.fire(Self.date(13, 6)) == Self.date(13, 7))
    }

    @Test func sundayAfter7ArmsNothing() {
        #expect(Self.fire(Self.date(13, 8)) == nil)
    }

    @Test func tooFewEntriesFreeOrDigestMadeArmNothing() {
        #expect(Self.fire(Self.date(12, 10), count: 2) == nil)
        #expect(Self.fire(Self.date(12, 10), subscribed: false) == nil)
        #expect(Self.fire(Self.date(12, 10), exists: true) == nil)
    }

    /// The digest week is ISO (Monday to Sunday) whatever the locale's first weekday.
    @Test func mondayFirstLocaleStillEndsOnSunday() {
        var gb = Calendar(identifier: .gregorian)
        gb.locale = Locale(identifier: "en_GB")
        gb.timeZone = Calendar.current.timeZone
        #expect(Self.fire(Self.date(9, 12, calendar: gb), calendar: gb) == Self.date(13, 7))
        // Monday belongs to the next week: its Sunday is the 20th.
        #expect(Self.fire(Self.date(14, 9, calendar: gb), calendar: gb) == Self.date(20, 7))
    }
}
