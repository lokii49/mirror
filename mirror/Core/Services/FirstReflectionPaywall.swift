import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension Notification.Name {
    /// Entries' first-reflection card asks ContentView for the paywall (`FirstReflectionPaywall`).
    static let mirrorShowFirstReflectionPaywall = Notification.Name("mirror.showFirstReflectionPaywall")
}

/// The paywall that follows a Free user's first reflection, once per device, wherever they read it:
/// on Insights' Today card, or in the "Your first reflection" card on Entries.
///
/// The screen showing the reflection waits in a `.task`, which SwiftUI cancels when that screen
/// goes away and starts again when it comes back, so leaving early or having another sheet open
/// puts the paywall off instead of losing it (before, one timer fired once and was gone).
@MainActor
enum FirstReflectionPaywall {
    /// Set when the paywall appears, never when it is only asked for.
    static let shownKey = "firstReflectionPaywallShown"
    /// Time to take the reflection in, with the screen free. Longer on Entries, where it arrives
    /// beside other things.
    static let insightsDelay: Duration = {
        #if DEBUG
        // `--insightsPaywallDelay=8`: long enough for a UI test to leave Insights first.
        if let seconds = CommandLine.arguments.first(where: { $0.hasPrefix("--insightsPaywallDelay=") })?
            .split(separator: "=").last.flatMap({ Double($0) }) { return .seconds(seconds) }
        #endif
        return .seconds(1.2)
    }()
    static let entriesDelay: Duration = .seconds(5)
    /// How often the screen is looked at while waiting.
    private static let poll: Duration = .seconds(0.4)

    /// One screen took this launch's showing (on the Mac both can be visible at once). Given back
    /// if its sheet never appeared.
    private static var claimed = false
    private static var requested = false
    /// A wait has begun this launch: the reflection is there and the paywall is owed.
    private static var pending = false

    static func isDue(reflectionShown: Bool, alreadyShown: Bool, isSubscribed: Bool) -> Bool {
        reflectionShown && !alreadyShown && !isSubscribed
    }

    static func markShown() {
        UserDefaults.standard.set(true, forKey: shownKey)
    }

    /// Any paywall opened, by the person or by this. Once one is owed, that was it: closing a
    /// paywall they opened themselves must not bring the same one straight back.
    static func paywallAppeared() {
        if pending { markShown() }
    }

    /// Waits for the turn, then calls `show`. If no paywall appeared (another sheet won the moment),
    /// `withdraw` takes the request back and the wait starts over.
    static func present(after delay: Duration, isInFront: @escaping () -> Bool = { true },
                        show: () -> Void, withdraw: () -> Void) async {
        pending = true
        while await waitForTurn(after: delay, isInFront: isInFront) {
            show()
            try? await Task.sleep(for: .seconds(2))
            if UserDefaults.standard.bool(forKey: shownKey) { return }
            withdraw()
            claimed = false
        }
    }

    private static func waitForTurn(after delay: Duration, isInFront: () -> Bool) async -> Bool {
        guard await waitUntilFree(for: delay, poll: poll, isFree: { !claimed && isInFront() && screenIsFree }, isDue: stillDue)
        else { return false }
        claimed = true
        return true
    }

    /// The plan is read again each time: it can settle late after a cold launch.
    private static func stillDue() -> Bool {
        isDue(reflectionShown: true, alreadyShown: UserDefaults.standard.bool(forKey: shownKey),
              isSubscribed: SubscriptionService.shared.isSubscribed)
    }

    /// True once the screen was free for `delay` without a break. Time under a sheet, locked, typing
    /// or in the background is not reading time, so any of them starts the count again; a sheet that
    /// was waiting for another to close (it opens within 0.6 s) therefore also goes first.
    /// False: cancelled, or no longer due.
    static func waitUntilFree(for delay: Duration, poll: Duration, isFree: () -> Bool, isDue: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        var freeSince: ContinuousClock.Instant?
        var last = clock.now
        while true {
            guard isDue() else { return false }
            let now = clock.now
            // A long gap: the app was suspended in between.
            if last.duration(to: now) > .seconds(2) { freeSince = nil }
            last = now
            if isFree() {
                let since = freeSince ?? now
                freeSince = since
                if since.duration(to: now) >= delay { return true }
            } else {
                freeSince = nil
            }
            do { try await Task.sleep(for: poll) } catch { return false }
        }
    }

    /// From Entries, whose list row can't own a sheet: ContentView presents it.
    static func requestFromRoot() {
        requested = true
        NotificationCenter.default.post(name: .mirrorShowFirstReflectionPaywall, object: nil)
    }

    static func withdrawRequest() { requested = false }

    /// True once per request: with two Mac windows open, the first one takes it.
    static func takeRequest() -> Bool {
        defer { requested = false }
        return requested
    }

    /// The app is in front with nothing over the page, nothing waiting to open and nobody typing.
    private static var screenIsFree: Bool {
        guard !MoodCheckInPresenter.shared.pending, !AppLock.shared.hidesContent, !TrashUndoToast.isVisible else { return false }
        #if os(macOS)
        // `canShowNow` lets search fields through (they use the field editor); this is typing too.
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable { return false }
        return MacMoodCheckInTrigger.canShowNow
        #else
        guard UIApplication.shared.applicationState == .active else { return false }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap(\.keyWindow)
        return !windows.isEmpty && windows.allSatisfy {
            $0.rootViewController?.presentedViewController == nil && !isTyping(in: $0)
        }
        #endif
    }

    #if os(iOS)
    private static func isTyping(in view: UIView) -> Bool {
        if view.isFirstResponder { return view is UITextInput }
        return view.subviews.contains { isTyping(in: $0) }
    }
    #endif
}
