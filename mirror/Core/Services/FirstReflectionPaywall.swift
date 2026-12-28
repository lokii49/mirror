import SwiftUI
#if os(iOS)
import UIKit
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
    /// Time to take the reflection in, settle time included. Longer on Entries, where it arrives
    /// beside other things.
    static let insightsDelay: Duration = .seconds(1.2)
    static let entriesDelay: Duration = .seconds(5)
    /// The screen must be free at both ends of this before the paywall opens.
    private static let settle: Duration = .seconds(0.8)

    /// One screen took this launch's showing (on the Mac both can be visible at once). In memory:
    /// if that sheet never appeared, the next launch tries again.
    private static var claimed = false
    private static var requested = false

    static func isDue(reflectionShown: Bool, alreadyShown: Bool, isSubscribed: Bool) -> Bool {
        reflectionShown && !alreadyShown && !isSubscribed
    }

    static func markShown() {
        UserDefaults.standard.set(true, forKey: shownKey)
    }

    /// Waits `delay`, then until the screen is free, and takes the one showing. False: cancelled
    /// (the reflection left the screen), already shown, or subscribed meanwhile.
    static func waitForTurn(after delay: Duration, isInFront: () -> Bool = { true }) async -> Bool {
        do {
            try await Task.sleep(for: max(.zero, delay - settle))
            while true {
                // The plan is read again: it can settle late after a cold launch.
                guard !claimed, isDue(reflectionShown: true,
                                      alreadyShown: UserDefaults.standard.bool(forKey: shownKey),
                                      isSubscribed: SubscriptionService.shared.isSubscribed) else { return false }
                if isInFront(), screenIsFree {
                    // Free twice in a row: a sheet that waited for the last one to close (What's New,
                    // the mood check-in) opens within 0.6 s and goes first. Two at once drops one.
                    try await Task.sleep(for: settle)
                    if isInFront(), screenIsFree, !claimed { break }
                } else {
                    try await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            return false
        }
        // Checked once more, with no suspension before the claim.
        guard isDue(reflectionShown: true, alreadyShown: UserDefaults.standard.bool(forKey: shownKey),
                    isSubscribed: SubscriptionService.shared.isSubscribed) else { return false }
        claimed = true
        return true
    }

    /// From Entries, whose list row can't own a sheet: ContentView presents it.
    static func requestFromRoot() {
        requested = true
        NotificationCenter.default.post(name: .mirrorShowFirstReflectionPaywall, object: nil)
    }

    /// True once per request: with two Mac windows open, the first one takes it.
    static func takeRequest() -> Bool {
        defer { requested = false }
        return requested
    }

    /// The app is in front with nothing over the page, nothing waiting to open and nobody typing.
    private static var screenIsFree: Bool {
        guard !MoodCheckInPresenter.shared.pending, !AppLock.shared.hidesContent else { return false }
        #if os(macOS)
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
