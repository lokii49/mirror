import Testing
import Foundation
@testable import mirror

/// What's New picks cards by version; the Mac (1.x) maps to the iOS release whose cards it shows.
struct FeatureCardVersionTests {

    @Test func mac110ShowsThe310Cards() {
        let ids = FeatureCardService.macWhatsNewCards(lastSeen: "1.0.2", current: "1.1.0").map(\.id)
        #expect(ids == ["smart-ask-search-310", "reflection-styles-310", "writing-310", "privacy-policy-310"])
        #expect(!ids.contains("format-panel-310"), "the Aa panel is iOS only")
    }

    /// A release with no cards of its own (3.1.12) shows nothing to someone coming from the
    /// release before it: no older cards under the new version.
    @Test func releaseWithNoCardsShowsNothing() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.11", current: "3.1.12").isEmpty)
        // The Mac list keeps the newest release's cards for its What's New screen; the sheet opens
        // by itself only when there are unseen ones.
        #expect(!FeatureCardService.macHasUnseenCards(lastSeen: "1.1.11", current: "1.1.12"))
    }

    /// 3.1.14 has no cards of its own; the Mac skipped 1.1.13, so 1.1.14 brings 3.1.13's.
    @Test func release3114ShowsTheWeeklyReflectionToWhoeverMissedIt() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.13", current: "3.1.14").isEmpty)
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.12", current: "3.1.14").map(\.id) == ["free-weekly-reflection-3113"])
        #expect(FeatureCardService.macHasUnseenCards(lastSeen: "1.1.12", current: "1.1.14"))
        #expect(FeatureCardService.macWhatsNewCards(lastSeen: "1.1.12", current: "1.1.14").map(\.id) == ["free-weekly-reflection-3113"])
        #expect(!FeatureCardService.macHasUnseenCards(lastSeen: "1.1.14", current: "1.1.14"))
    }

    /// 3.1.9: the widget and moving photos on iPhone/iPad, the Mac photo editing on the Mac.
    @Test func release319ShowsEachPlatformItsCards() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.8", current: "3.1.9").map(\.id)
                == ["still-open-widget-319", "photo-sizes-319", "move-photos-319"])
        #expect(FeatureCardService.macWhatsNewCards(lastSeen: "1.1.8", current: "1.1.9").map(\.id)
                == ["photo-sizes-319", "mac-photo-entries-319"])
        #expect(FeatureCardService.macHasUnseenCards(lastSeen: "1.1.8", current: "1.1.9"))
    }

    /// 3.1.10, the first two-digit patch: it must sort after 3.1.9 (and 1.1.10 after 1.1.9).
    @Test func release3110ShowsEachPlatformItsCards() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.9", current: "3.1.10").map(\.id)
                == ["collection-style-3110", "ask-collection-3110", "still-open-plus-3110"])
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.8", current: "3.1.10").map(\.id)
                == ["collection-style-3110", "ask-collection-3110", "still-open-plus-3110"])
        #expect(FeatureCardService.macWhatsNewCards(lastSeen: "1.1.9", current: "1.1.10").map(\.id)
                == ["collection-style-3110", "ask-collection-3110", "mac-sidebar-collections-3110", "mac-today-3110", "mac-checkin-3110"])
        #expect(FeatureCardService.macHasUnseenCards(lastSeen: "1.1.9", current: "1.1.10"))
        #expect(!FeatureCardService.macHasUnseenCards(lastSeen: "1.1.10", current: "1.1.10"))
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.10", current: "3.1.10").map(\.id)
                == ["collection-style-3110", "ask-collection-3110", "still-open-plus-3110"], "an already-seen sheet keeps its list")
    }

    @Test func aMacVersionBeforeAnyMappingShowsNothing() {
        #expect(FeatureCardService.macWhatsNewCards(lastSeen: "1.0.1", current: "1.0.2").isEmpty)
        #expect(!FeatureCardService.macHasUnseenCards(lastSeen: "1.0.1", current: "1.0.2"))
    }

    /// 1.1.1 has no cards of its own: skipping 1.1.0 still brings the 3.1.0 privacy notice, and
    /// a Mac that saw 1.1.0 isn't shown it again.
    @Test func mac111ShowsThe310CardsOnlyToMacsThatSkipped110() {
        #expect(FeatureCardService.macHasUnseenCards(lastSeen: "1.0.2", current: "1.1.1"))
        #expect(FeatureCardService.macWhatsNewCards(lastSeen: "1.0.2", current: "1.1.1").map(\.id).contains("privacy-policy-310"))
        #expect(!FeatureCardService.macHasUnseenCards(lastSeen: "1.1.0", current: "1.1.1"))
        #expect(FeatureCardService.macHasUnseenCards(lastSeen: "0.0.0", current: "1.1.0"))
    }

    @Test func everyMappedReleaseHasCards() {
        for (mac, ios) in FeatureCardService.macFeatureRelease {
            #expect(!FeatureCardService.macWhatsNewCards(lastSeen: "0.0.0", current: mac).isEmpty, "Mac \(mac) -> \(ios) has no cards")
        }
    }

    private let release310 = ["smart-ask-search-310", "reflection-styles-310", "format-panel-310", "writing-310", "privacy-policy-310"]

    /// A reinstall or a restored phone has no last seen version: 3.1.0 showed it all 28 cards.
    @Test func aDeviceWithNoLastSeenVersionGetsOnlyTheNewestRelease() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "0.0.0", current: "3.1.0").map(\.id) == release310)
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "0.0.0", current: "3.1.1").map(\.id) == release310)
    }

    @Test func anOldUpgradeGetsOnlyTheNewestRelease() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "2.0.3", current: "3.1.0").map(\.id) == release310)
    }

    /// 3.1.1 has no cards of its own; someone who skipped 3.1.0 still gets its privacy notice.
    @Test func skippingAReleaseStillShowsItsPrivacyNotice() {
        let ids = FeatureCardService.iOSWhatsNewCards(lastSeen: "3.0.9", current: "3.1.1").map(\.id)
        #expect(ids == release310)
    }

    /// Sentinel was retired in 3.1.8: only a device whose profile had it on gets the note.
    @Test func sentinelNoteOnlyForFormerSentinelUsers() throws {
        let card = try #require(FeatureCardRegistry.all.first { $0.id == "sentinel-retired-318" })
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: DeviceFeature.usedSentinelKey)
        defer { defaults.set(before, forKey: DeviceFeature.usedSentinelKey) }
        defaults.set(false, forKey: DeviceFeature.usedSentinelKey)
        #expect(card.forThisDevice() == nil)
        defaults.set(true, forKey: DeviceFeature.usedSentinelKey)
        #expect(card.forThisDevice()?.id == "sentinel-retired-318")
        #expect(card.iOSOnly, "the Mac never had Sentinel")
    }

    /// 3.1.8: paid plans, Show all and Redeem Code everywhere (Redeem Code hidden where the sheet
    /// isn't, see `DeviceFeature.redeemCode`); focus mode only on iPhone and iPad.
    @Test func release318ShowsPaidPlansAndRedeemCode() {
        let iOS318 = ["paid-plans-318", "theme-318", "sentinel-retired-318", "redeem-code-318", "focus-mode-318", "show-all-318", "faster-318", "scratch-318",
                      "write-318", "still-open-318", "links-318", "patterns-318", "watch-318", "health-318"]
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.7", current: "3.1.8").map(\.id) == iOS318)
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.5", current: "3.1.8").map(\.id) == iOS318)
        #expect(FeatureCardService.macHasUnseenCards(lastSeen: "1.1.7", current: "1.1.8"))
        #expect(FeatureCardService.macWhatsNewCards(lastSeen: "1.1.7", current: "1.1.8").map(\.id) == ["paid-plans-318", "theme-318", "redeem-code-318", "show-all-318", "faster-318", "scratch-318",
                                                                                     "still-open-318", "links-318", "patterns-318"])
    }

    @Test func noCardsMeansNoPages() {
        #expect(FeatureCardService.iOSWhatsNewCards(lastSeen: "3.1.0", current: "3.1.1").isEmpty)
    }
}
