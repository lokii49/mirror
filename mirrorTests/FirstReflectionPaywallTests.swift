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

    /// Leaving the screen cancels the wait, and a cancelled wait must not use up the showing.
    @Test func aCancelledWaitReturnsFalse() async {
        let wait = Task { await FirstReflectionPaywall.waitForTurn(after: .seconds(60)) }
        wait.cancel()
        #expect(await wait.value == false)
    }
}
