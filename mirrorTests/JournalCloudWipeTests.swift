import Testing
import Foundation
@testable import mirror

/// Delete Everything's iCloud state: cleared only by an export that started after the erase.
struct JournalCloudWipeTests {
    let erasedAt = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func anExportAfterTheEraseClearsIt() {
        #expect(JournalCloudWipe.outcome(erasedAt: erasedAt, lastExportStart: erasedAt.addingTimeInterval(2),
                                         accountAvailable: true) == .wiped)
    }

    @Test func anExportFromBeforeTheEraseDoesNot() {
        #expect(JournalCloudWipe.outcome(erasedAt: erasedAt, lastExportStart: erasedAt.addingTimeInterval(-60),
                                         accountAvailable: true) == .waiting)
        #expect(JournalCloudWipe.outcome(erasedAt: erasedAt, lastExportStart: erasedAt,
                                         accountAvailable: true) == .waiting)
        #expect(JournalCloudWipe.outcome(erasedAt: erasedAt, lastExportStart: nil, accountAvailable: nil) == .waiting)
    }

    @Test func noAccountHasNothingToClear() {
        #expect(JournalCloudWipe.outcome(erasedAt: erasedAt, lastExportStart: nil, accountAvailable: false) == .skipped)
    }

    @Test func everyShownOutcomeHasALine() {
        #expect(JournalCloudWipe.message(for: .wiped) != nil)
        #expect(JournalCloudWipe.message(for: .waiting) != nil)
        #expect(JournalCloudWipe.message(for: .skipped) == nil)
    }
}
