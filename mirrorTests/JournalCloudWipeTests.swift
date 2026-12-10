import Testing
import Foundation
@testable import mirror

/// Delete Everything's iCloud state: clear only when every journal record iCloud holds is one
/// this device still has (writing made since the erase).
struct JournalCloudWipeTests {
    let a = UUID(), b = UUID()

    @Test func anEmptyZoneIsClear() {
        #expect(JournalCloudWipe.isCleared(cloudIDs: [], localIDs: []))
    }

    @Test func aRecordThisDeviceDeletedIsNotClear() {
        #expect(!JournalCloudWipe.isCleared(cloudIDs: [a], localIDs: []))
        #expect(!JournalCloudWipe.isCleared(cloudIDs: [a, b], localIDs: [b]))
    }

    @Test func writingAfterTheEraseDoesNotHoldItUp() {
        #expect(JournalCloudWipe.isCleared(cloudIDs: [b], localIDs: [b]))
    }

    @Test func aRecordWithNoIDIsNotClear() {
        #expect(!JournalCloudWipe.isCleared(cloudIDs: [nil], localIDs: [a]))
    }

    @Test func keepingTheAppOpenIsAskedOnlyWhenUploadsWork() {
        #expect(JournalCloudWipe.pendingLine(accountAvailable: true, exportFailing: false, lastCheckFailed: false) == .clearing)
        #expect(JournalCloudWipe.pendingLine(accountAvailable: false, exportFailing: false, lastCheckFailed: false) == .blocked)
        // Not read yet: not blocked (a check without an account marks lastCheckFailed instead).
        #expect(JournalCloudWipe.pendingLine(accountAvailable: nil, exportFailing: false, lastCheckFailed: false) == .clearing)
        #expect(JournalCloudWipe.pendingLine(accountAvailable: true, exportFailing: true, lastCheckFailed: false) == .blocked)
        #expect(JournalCloudWipe.pendingLine(accountAvailable: true, exportFailing: false, lastCheckFailed: true) == .blocked)
    }

    @Test func theBlockedAlertDoesNotAskToKeepTheAppOpen() {
        let blocked = JournalCloudWipe.message(for: .waiting, blocked: true) ?? ""
        let working = JournalCloudWipe.message(for: .waiting, blocked: false) ?? ""
        #expect(blocked != working)
        #expect(!blocked.contains("Keep MirrorNotes open"))
        #expect(working.contains("Keep MirrorNotes open"))
    }

    @Test func everyShownOutcomeHasALine() {
        #expect(JournalCloudWipe.message(for: .wiped) != nil)
        #expect(JournalCloudWipe.message(for: .waiting) != nil)
        #expect(JournalCloudWipe.message(for: .skipped) == nil)
    }
}
