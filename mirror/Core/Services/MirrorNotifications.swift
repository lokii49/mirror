#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import UserNotifications
import Intents

// Shows mood alert banner even when app is in foreground; suppresses all others.
final class MirrorNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MirrorNotificationDelegate()
    private override init() {}

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        #if os(macOS)
        // The check-in reminder shows while MirrorNotes is frontmost only when its main window
        // isn't open (menu bar, New Entry window). With the main window open the app opens the
        // check-in itself (MacMoodCheckInTrigger), so the banner and the sheet never both show.
        let showsInForeground: Set<String> = Self.macCheckInHandledInApp
            ? ["mirror.moodAlert"] : ["mirror.moodAlert", "mirror.moodCheckIn"]
        #else
        // The first reflection is made while the person is elsewhere in the app (Entries, after
        // saving), so its one-time notice shows in front too.
        let showsInForeground: Set = ["mirror.moodAlert", "mirror.firstNudge"]
        #endif
        // A reminder the person set on a Scratch note shows even with the app open.
        if showsInForeground.contains(notification.request.identifier)
            || ScratchReminders.entryID(from: notification.request) != nil {
            completionHandler([.banner, .sound])
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.identifier == "mirror.moodCheckIn",
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in
                MoodCheckInPresenter.shared.pending = true
                #if os(macOS)
                // The sheet lives in the main window; reopen it if it was closed.
                MacMainWindow.bringForward()
                #endif
            }
        }
        if response.notification.request.identifier == NotificationService.moodAlertID,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier
            || response.actionIdentifier == NotificationService.moodAlertWriteActionID,
           let url = URL(string: "mirror://write") {
            Task { @MainActor in
                UIApplication.shared.open(url)
            }
        }
        // "Ready" notices open what is ready; a cold launch landed on Write (audit gap 4).
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let link = NotificationService.openLink(identifier: response.notification.request.identifier,
                                                  body: response.notification.request.content.body),
           let url = URL(string: link) {
            Task { @MainActor in
                #if os(macOS)
                MacMainWindow.bringForward()
                #endif
                UIApplication.shared.open(url)
            }
        }
        if let entryID = ScratchReminders.entryID(from: response.notification.request),
           response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let url = URL(string: EntryLinks.urlString(for: entryID)) {
            Task { @MainActor in
                #if os(macOS)
                MacMainWindow.bringForward()
                #endif
                UIApplication.shared.open(url)
            }
        }
        // moodAlertDismissActionID ("Not now") needs no handling — the system already
        // dismissed the notification before this fires.
        completionHandler()
    }
}

enum NotificationService {
    private static let nudgeID = "mirror.dailyNudge"
    // Matches MirrorNotificationContentExtension's Info.plist UNNotificationExtensionCategory —
    // that string match is what makes the system attach the expanded custom view.
    private static let nudgeCategoryID = "mirror.dailyNudge"
    private static let firstNudgeID = "mirror.firstNudge"
    private static let digestID = "mirror.weeklyDigest"
    // Not `private` — MirrorNotificationDelegate (same file, different type) reads these.
    static let moodAlertID = "mirror.moodAlert"
    static let moodAlertCategoryID = "mirror.moodAlert.category"
    static let moodAlertWriteActionID = "mirror.moodAlert.writeNow"
    private static let moodAlertDismissActionID = "mirror.moodAlert.notNow"
    private static let monthlyReportID = "mirror.monthlyReport"
    private static let writingReminderID = "mirror.writingReminder"
    private static let moodCheckInID = "mirror.moodCheckIn"
    private static let title = String(localized: "MirrorNotes", comment: "Push notification title")

    /// Registers the mood alert's quick actions. Must run before any mood alert notification
    /// is scheduled — called once from mirrorApp's init, alongside setting the delegate.
    static func registerCategories() {
        let writeAction = UNNotificationAction(
            identifier: moodAlertWriteActionID,
            title: String(localized: "Write now", comment: "Mood alert notification action — opens the write screen"),
            options: [.foreground]
        )
        let dismissAction = UNNotificationAction(
            identifier: moodAlertDismissActionID,
            title: String(localized: "Not now", comment: "Mood alert notification action — dismisses without opening the app"),
            options: []
        )
        let category = UNNotificationCategory(
            identifier: moodAlertCategoryID,
            actions: [writeAction, dismissAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    /// Context-aware daily nudge — single repeating notification whose content is
    /// refreshed on every app-active and every nightly background task run.
    /// Three states: reflection ready / wrote but not ready yet / nothing written.
    ///
    /// `previewText`, when non-nil (user opted in via Settings, and the caller's `degraded`
    /// check already passed), replaces the generic "ready" body with a snippet of the actual
    /// nudge — the lock-screen surface is the whole product for anyone who doesn't open the
    /// app. Ignored unless `insightReady` is also true.
    /// After Delete Everything: the repeating daily nudge may carry a line of a deleted reflection,
    /// pending or already delivered. Reschedules it with the generic body at the same time.
    static func dropNudgePreview() async {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [nudgeID])
        let pending = await center.pendingNotificationRequests()
        guard let request = pending.first(where: { $0.identifier == nudgeID }),
              let trigger = request.trigger as? UNCalendarNotificationTrigger,
              let hour = trigger.dateComponents.hour, let minute = trigger.dateComponents.minute else { return }
        await rescheduleContextualNudge(hasWrittenToday: false, insightReady: false, hour: hour, minute: minute)
    }

    /// For a plan that can't make new reflections (Free, or a lapsed Core/Deep): a pending nudge
    /// scheduled while reflections were made says "Your daily reflection is ready." (or quotes one)
    /// and repeats every day, so it's turned back into the plain writing reminder at the same time.
    /// Does nothing when no nudge is pending (reminders off or never allowed).
    static func useWritingReminderBody() async {
        await dropNudgePreview()
    }

    static func rescheduleContextualNudge(
        hasWrittenToday: Bool,
        insightReady: Bool,
        hour: Int,
        minute: Int,
        previewText: String? = nil
    ) async {
        guard await isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [nudgeID])

        let content = UNMutableNotificationContent()
        content.title = title
        content.sound = .default
        content.categoryIdentifier = nudgeCategoryID
        // Never the user's own quoted journal sentence on the lock screen — see nudgeTextForOutsideApp.
        if hasWrittenToday, insightReady, let preview = previewText.map(InsightService.nudgeTextForOutsideApp),
           let snippet = notificationSnippet(preview) {
            content.body = snippet
        } else {
            content.body = hasWrittenToday
                ? (insightReady
                    ? String(localized: "Your daily reflection is ready.", comment: "Push notification body when today's daily reflection is ready")
                    : String(localized: "Come check your daily reflection.", comment: "Push notification body when today's reflection should be checked"))
                : writePromptBody
        }

        var components = DateComponents()
        components.hour = hour
        components.minute = minute

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        let finalContent = await communicationContent(from: content)
        let request = UNNotificationRequest(identifier: nudgeID, content: finalContent, trigger: trigger)
        try? await center.add(request)
    }

    /// Sender identity donated for the nudge's Communication Notification treatment — same
    /// person across every nudge (one stable conversation, not per-day), so this is a constant
    /// rather than something built fresh per call.
    private static let nudgeSender = INPerson(
        personHandle: INPersonHandle(value: "mirror.dailyNudge.sender", type: .unknown),
        nameComponents: nil,
        displayName: title,
        image: nil,
        contactIdentifier: nil,
        customIdentifier: "mirror.dailyNudge.sender"
    )

    /// Donates an incoming-message interaction and folds it into `content` so the system
    /// renders the nudge as a Communication Notification (sender avatar/name, eligible to
    /// bypass Focus modes as a "conversation") instead of a generic app banner. Donation is
    /// what makes Focus's "allow people you've talked to" recognize this as a person, not
    /// just cosmetic — `content.updating(from:)` alone wouldn't get that behavior.
    /// Falls back to the plain content untouched if either step fails.
    private static func communicationContent(from content: UNMutableNotificationContent) async -> UNNotificationContent {
        let intent = INSendMessageIntent(
            recipients: nil,
            outgoingMessageType: .outgoingMessageText,
            content: content.body,
            speakableGroupName: nil,
            conversationIdentifier: nudgeCategoryID,
            serviceName: nil,
            sender: nudgeSender,
            attachments: nil
        )
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try? await interaction.donate()
        return (try? content.updating(from: intent)) ?? content
    }

    /// Free users — one-time notification after their first nudge is generated.
    /// Brings them back to see the paywall at the right moment.
    /// `now`: the reflection was just made with the app in front, so the notice shows right away
    /// as a banner (`willPresent` lets this id through). Before, a reflection made after the
    /// reminder time waited for that time on the next day.
    /// `skip`: the person is looking at the reflection as it appears (Insights in front), so no
    /// notice is needed at all; a waiting one is still removed.
    /// `firstEver`: false for Free's later weekly reflections (3.1.13), which get their own words.
    static func scheduleFirstNudgeHook(hour: Int, minute: Int, now: Bool = false, skip: Bool = false, firstEver: Bool = true) async {
        guard await isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [firstNudgeID])
        if skip { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = firstEver
            ? String(localized: "MirrorNotes noticed something in your first entries. Open to see.", comment: "Push notification body after the first generated nudge")
            : String(localized: "This week's free reflection is ready.", comment: "Push notification body when a Free user's one reflection of the week is made")
        content.sound = .default

        var components = DateComponents()
        components.hour = hour
        components.minute = minute

        // One-time only — free users don't get daily repeating nudges (one a week, 3.1.13)
        let trigger: UNNotificationTrigger = now
            ? UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
            : UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: firstNudgeID, content: content, trigger: trigger)
        try? await center.add(request)
    }

    /// "Your weekly reflection is ready." once, for the digest just saved (`digestText`): at 7:00
    /// when it was made earlier that morning (the nightly pass, the overnight refresh), else right
    /// away. Never for the fallback card. It used to be a request repeating every Sunday 7:00, so
    /// it kept saying "ready" after a lapse to Free, in weeks with no digest and after a fallback
    /// (audit H2, 2026-12-09). Callers skip it while the app is in front: the digest is on screen.
    static func announceWeeklyDigest(digestText: String, now: Date = Date()) async {
        guard !InsightService.isUngroundedFallback(digestText) else { return }
        await announceReady(id: digestID, body: readyWeeklyBody, at: readyFireDate(now: now, hour: 7))
    }

    /// Deep subscribers only — fires immediately when 3+ consecutive negative moods detected.
    static func sendMoodAlert(consecutiveCount: Int) async {
        guard await isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [moodAlertID])

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(localized: "You've been carrying a lot lately. Take a gentle moment for yourself.", comment: "Push notification body for a mood alert")
        content.sound = .default
        content.categoryIdentifier = moodAlertCategoryID
        // Separates this from the daily nudge's plain-banner treatment — it's the highest-stakes
        // notification the app sends. Without the com.apple.developer.usernotifications.time-
        // sensitive entitlement (not requested from Apple yet) this delivers as a normal active
        // notification; setting it now costs nothing and is a no-op rather than an error either way.
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(identifier: moodAlertID, content: content, trigger: nil)
        try? await center.add(request)
    }

    /// Deep only. "Your monthly deep report is ready." once, for the report just saved: at 9:00
    /// when it was made earlier that morning, else right away; never for the fallback. It used to
    /// repeat on the 2nd of every month, also after losing Deep and in months with no report (H2).
    static func announceMonthlyReport(reportText: String, now: Date = Date()) async {
        guard !InsightService.isUngroundedFallback(reportText) else { return }
        await announceReady(
            id: monthlyReportID,
            body: String(localized: "Your monthly deep report is ready.", comment: "Push notification body for monthly report"),
            at: readyFireDate(now: now, hour: 9)
        )
    }

    /// The Sunday notice for a week that should get a digest but has none yet: armed in advance
    /// (app-active, backgrounding), because iOS rarely runs the background pass that would make the
    /// digest and announce it. Worded so it stays true when the digest is only made once the app
    /// opens; a digest made in the background replaces it with "ready" (same id). Replaced the
    /// "ready" that repeated every Sunday (audit H2, 2026-12-09).
    static func armWeeklyLookBack(at date: Date?) async {
        guard let date else {
            cancelWeeklyDigestNotice()
            return
        }
        guard await isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        // A "ready" already waiting for this week's digest stays (it's true and more specific).
        if let pending = await center.pendingNotificationRequests().first(where: { $0.identifier == digestID }),
           pending.content.body == readyWeeklyBody { return }
        center.removePendingNotificationRequests(withIdentifiers: [digestID])
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(localized: "Open MirrorNotes to look back on your week.", comment: "Push notification body on Sunday morning for a week that has enough entries for a weekly digest")
        content.sound = .default
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: digestID, content: content, trigger: trigger))
    }

    /// When this week's Sunday notice goes out, or nil for none: a plan that makes digests, a
    /// digest week (ISO, Monday to Sunday) with enough entries and no digest yet, and Sunday 7:00
    /// still ahead.
    static func weeklyLookBackDate(now: Date, subscribed: Bool, weekEntryCount: Int, digestExists: Bool,
                                   calendar: Calendar = .current) -> Date? {
        guard subscribed, !digestExists,
              weekEntryCount >= InsightService.weeklyDigestMinimumWeekEntries,
              let sunday = DateHelpers.digestWeekDays(for: now)?.sunday,
              let fire = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: sunday),
              fire > now else { return nil }
        return fire
    }

    private static var readyWeeklyBody: String {
        String(localized: "Your weekly reflection is ready.", comment: "Push notification body for weekly digest")
    }

    /// When a "ready" notice for something made at `now` goes out: at `hour` today when that's
    /// still ahead (made overnight, announced in the morning), else in a few seconds.
    static func readyFireDate(now: Date, hour: Int, calendar: Calendar = .current) -> Date {
        if let morning = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now), morning > now {
            return morning
        }
        return now.addingTimeInterval(5)
    }

    /// The page a tapped notice opens: the weekly digest's notices (ready or look-back) and the
    /// first-reflection hook open Insights, the report its page, the daily notice Insights when it
    /// is about a reflection. Nil: the app opens as it was, as before; the daily writing prompt
    /// stays that way, so its tap still lets the mood check-in open by itself (a link-opened
    /// visit holds it back, owner 2026-12-07), and Write is the launch tab anyway.
    static func openLink(identifier: String, body: String) -> String? {
        switch identifier {
        case digestID, firstNudgeID: return "mirror://insights"
        case monthlyReportID: return "mirror://monthly-report"
        case nudgeID: return body == writePromptBody ? nil : "mirror://insights"
        default: return nil
        }
    }

    static var writePromptBody: String {
        String(localized: "What's on your mind? Take a moment to write.", comment: "Push notification body for a daily writing nudge")
    }

    private static func announceReady(id: String, body: String, at date: Date) async {
        guard await isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    /// A plan that no longer makes digests (Free) or reports (Free, Core), or Delete Everything:
    /// drop any "ready" notice still waiting, and the delivered ones for a deleted journal.
    static func cancelWeeklyDigestNotice(removeDelivered: Bool = false) {
        cancel([digestID], removeDelivered: removeDelivered)
    }

    static func cancelMonthlyReportNotice(removeDelivered: Bool = false) {
        cancel([monthlyReportID], removeDelivered: removeDelivered)
    }

    private static func cancel(_ ids: [String], removeDelivered: Bool) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        if removeDelivered { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    /// 3.1.10 and earlier left "ready" requests repeating every Sunday / every 2nd. Removed on
    /// app-active; the one-time ones this version schedules are left alone.
    static func removeRepeatingReadyNotices() async {
        let center = UNUserNotificationCenter.current()
        let stale = await center.pendingNotificationRequests()
            .filter { [digestID, monthlyReportID].contains($0.identifier) && ($0.trigger?.repeats ?? false) }
            .map(\.identifier)
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
    }

    /// The standalone "time to write" reminder was folded into the unified
    /// daily check-in reminder (see `scheduleMoodCheckIn`). This only clears
    /// any leftover request from a build that still scheduled it.
    static func cancelWritingReminder() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [writingReminderID])
    }

    /// All tiers — daily prompt to log how you're feeling right now, separate
    /// from the Core-only Daily Nudge and from writing a full entry.
    static func scheduleMoodCheckIn(hour: Int, minute: Int) async {
        guard await isAuthorized() else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [moodCheckInID])

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(localized: "How are you feeling right now?", comment: "Push notification body for the daily mood check-in")
        content.sound = .default

        var components = DateComponents()
        components.hour = hour
        components.minute = minute

        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        let request = UNNotificationRequest(identifier: moodCheckInID, content: content, trigger: trigger)
        try? await center.add(request)
    }

    static func cancelMoodCheckIn() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [moodCheckInID])
    }

    static func cancelNudge() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [nudgeID, firstNudgeID])
    }

    /// Settings' Notifications switch turned off: every reminder the app schedules on its own.
    /// A Scratch note's reminder is one the person set by hand for that note, so it stays (the
    /// note's reader still shows it and can remove it); turning the switch back on couldn't
    /// bring it back.
    static func cancelAll() {
        Task {
            let center = UNUserNotificationCenter.current()
            let ids = await center.pendingNotificationRequests().map(\.identifier)
                .filter { !$0.hasPrefix(ScratchReminders.identifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    static func nudgeHour() -> Int {
        UserDefaults.standard.object(forKey: "nudgeHour") as? Int ?? 8
    }

    static func nudgeMinute() -> Int {
        UserDefaults.standard.object(forKey: "nudgeMinute") as? Int ?? 0
    }

    /// Truncates at a word boundary near 60 chars rather than mid-word — nil for empty/whitespace
    /// input so the caller falls back to the generic body instead of pushing an empty banner.
    /// Not `private` so InsightValidationTests can exercise it directly.
    static func notificationSnippet(_ text: String, limit: Int = 60) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > limit else { return trimmed }
        let cutoff = trimmed.index(trimmed.startIndex, offsetBy: limit)
        let truncated = trimmed[..<cutoff]
        let lastSpace = truncated.lastIndex(of: " ") ?? cutoff
        return trimmed[..<lastSpace].trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Settings › Notifications (`ProtocolSettingsView`, on by default). Every reminder scheduled
    /// here checks it through `isAuthorized`: the switch only cancelled what was pending, and the
    /// next app-active scheduled the check-in and the nudge again while it still read Off (audit
    /// H1, 2026-12-09). Scratch reminders, set by hand per note, don't come through here.
    static let enabledKey = "notificationsEnabled"

    static var isEnabledInSettings: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    private static func isAuthorized() async -> Bool {
        guard isEnabledInSettings else { return false }
        let status = await UNUserNotificationCenter.current().notificationSettings()
        return status.authorizationStatus == .authorized
            || status.authorizationStatus == .provisional
    }
}
