import Testing
import CloudKit
@testable import mirror

/// Delete Everything's iCloud wipe: what each CloudKit answer means.
struct JournalCloudWipeTests {
    @Test func aMissingZoneCountsAsWiped() {
        #expect(JournalCloudWipe.outcome(for: CKError(.zoneNotFound)) == .wiped)
        #expect(JournalCloudWipe.outcome(for: CKError(.userDeletedZone)) == .wiped)
    }

    @Test func noConnectionWaits() {
        for code in [CKError.Code.networkUnavailable, .networkFailure, .serviceUnavailable,
                     .requestRateLimited, .zoneBusy, .notAuthenticated, .accountTemporarilyUnavailable] {
            #expect(JournalCloudWipe.outcome(for: CKError(code)) == .waiting)
        }
    }

    @Test func anythingElseFails() {
        #expect(JournalCloudWipe.outcome(for: CKError(.permissionFailure)) == .failed)
        #expect(JournalCloudWipe.outcome(for: CocoaError(.fileNoSuchFile)) == .failed)
    }

    @Test func everyShownOutcomeHasALine() {
        #expect(JournalCloudWipe.message(for: .wiped) != nil)
        #expect(JournalCloudWipe.message(for: .waiting) != nil)
        #expect(JournalCloudWipe.message(for: .failed) != nil)
        #expect(JournalCloudWipe.message(for: .skipped) == nil)
    }
}
