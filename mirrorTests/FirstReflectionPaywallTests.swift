import Testing
@testable import mirror

/// The paywall after a Free user's first reflection: when it is due. The waiting (other sheets, tab
/// changes) needs a window and is covered by `FirstReflectionUITests`.
@MainActor
struct FirstReflectionPaywallTests {
    @Test func followsAReflectionForFreeOnce() {
        #expect(FirstReflectionPaywall.isDue(reflectionShown: true, alreadyShown: false, isSubscribed: false))
        #expect(!FirstReflectionPaywall.isDue(reflectionShown: true, alreadyShown: true, isSubscribed: false))
    }

    @Test func neverBeforeAReflectionOrForSubscribers() {
        #expect(!FirstReflectionPaywall.isDue(reflectionShown: false, alreadyShown: false, isSubscribed: false))
        #expect(!FirstReflectionPaywall.isDue(reflectionShown: true, alreadyShown: false, isSubscribed: true))
    }

    private func waitUntilFree(_ delay: Duration, isFree: () -> Bool, isDue: () -> Bool = { true }) async -> Bool {
        await FirstReflectionPaywall.waitUntilFree(for: delay, poll: .milliseconds(10), isFree: isFree, isDue: isDue)
    }

    /// Leaving the screen cancels the wait, and a cancelled wait must not use up the showing.
    @Test func aCancelledWaitReturnsFalse() async {
        let wait = Task { await self.waitUntilFree(.seconds(60), isFree: { true }) }
        wait.cancel()
        #expect(await wait.value == false)
    }

    /// Time under another sheet, locked or in the background isn't reading time: once the screen
    /// is free the whole delay counts again.
    @Test func aBusyScreenStartsTheCountAgain() async {
        let clock = ContinuousClock(), start = clock.now
        var freedAt: ContinuousClock.Instant?
        let shown = await waitUntilFree(.milliseconds(300), isFree: {
            guard start.duration(to: clock.now) > .milliseconds(500) else { return false }
            freedAt = freedAt ?? clock.now
            return true
        })
        #expect(shown)
        if let freedAt { #expect(freedAt.duration(to: clock.now) >= .milliseconds(300)) }
        #expect(freedAt != nil)
    }

    /// Subscribed, or a paywall the person opened themselves, while waiting: over.
    @Test func noLongerDueEndsTheWait() async {
        var looks = 0
        let shown = await waitUntilFree(.seconds(60), isFree: { false }, isDue: { looks += 1; return looks < 5 })
        #expect(!shown)
    }
}
