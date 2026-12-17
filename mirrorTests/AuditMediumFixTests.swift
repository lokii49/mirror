import Testing
import SwiftData
import Foundation
@testable import mirror

/// Audit 2026-12-09, medium items M4/L4, M7, M8, M9. Synthetic text only.
extension SharedLLMState {
    @Suite(.serialized)
    @MainActor
    struct AuditMediumFixTests {
        private func makeContext() throws -> ModelContext {
            let config = ModelConfiguration(schema: MirrorModelContainer.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return ModelContext(try ModelContainer(for: MirrorModelContainer.schema, configurations: config))
        }

        private func withTier(_ tier: SubscriptionTier, _ body: () async throws -> Void) async rethrows {
            let before = SubscriptionService.shared.tier
            SubscriptionService.shared.debugSetTier(tier)
            defer { SubscriptionService.shared.debugSetTier(before) }
            try await body()
        }

        private func entries(_ n: Int, in context: ModelContext, now: Date) -> [Entry] {
            (0..<n).map { i in
                let e = Entry(text: "Synthetic entry \(i): a walk, some work, an early night.", mood: "Content")
                e.createdAt = now.addingTimeInterval(Double(-i) * 3_600)
                context.insert(e)
                return e
            }
        }

        // MARK: M4 / L4

        private func calendar(_ locale: String) -> Calendar {
            var cal = Calendar(identifier: .gregorian)
            cal.locale = Locale(identifier: locale)
            cal.timeZone = TimeZone(identifier: "Europe/London")!
            return cal
        }

        /// Wednesday 9 Dec 2026: the US week starts Sunday the 6th, the UK week Monday the 7th.
        /// The old code gave the UK Sunday the 13th, the end of the week, so Week mode opened on next week.
        @Test func weekStartFollowsTheRegion() {
            for (locale, day) in [("en_US", 6), ("en_GB", 7), ("de_DE", 7)] {
                let cal = calendar(locale)
                let wednesday = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12))!
                let start = CalendarHeatmap.weekStart(of: wednesday, calendar: cal)
                #expect(start == cal.date(from: DateComponents(year: 2026, month: 12, day: day)), "\(locale)")
            }
        }

        /// Year grid letters: Monday, Wednesday and Friday on their own rows (L4: they sat one row low).
        @Test func yearGridLabelsMondayWednesdayFriday() {
            let us = (0..<7).filter { CalendarHeatmap.yearRowWeekday(row: $0, firstWeekday: 1).labelled }
            #expect(us == [1, 3, 5])
            #expect(CalendarHeatmap.yearRowWeekday(row: 1, firstWeekday: 1).symbolIndex == 1)
            let uk = (0..<7).filter { CalendarHeatmap.yearRowWeekday(row: $0, firstWeekday: 2).labelled }
            #expect(uk == [0, 2, 4])
            #expect(CalendarHeatmap.yearRowWeekday(row: 0, firstWeekday: 2).symbolIndex == 1)
        }

        // MARK: M3

        private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        private func reflection(at date: Date, in context: ModelContext) {
            let row = Insight(type: .dailyNudge, content: #"You wrote, "Synthetic evening sentence." You seem calm."#,
                              periodIdentifier: DateHelpers.dayIdentifier(for: date), generatedByEngine: .gemma)
            row.generatedAt = date
            context.insert(row)
        }

        private func entry(at date: Date, in context: ModelContext) {
            let e = Entry(text: "Synthetic entry written for the midnight check.", mood: "Content")
            e.createdAt = date
            context.insert(e)
        }

        /// Write at 9:50 PM, reflection at 10:05 PM, write again at 11:30 PM: at 12:10 AM the
        /// calendar day has no row, but it's the same journal day, so no second reflection (M3).
        @Test func noSecondReflectionAboutTheSameEveningAfterMidnight() throws {
            UserDefaults.standard.removeObject(forKey: mirrorApp.extraReflectionFailedAttemptKey)
            let context = try makeContext()
            entry(at: at(8, 21, 50), in: context)
            reflection(at: at(8, 22, 5), in: context)
            entry(at: at(8, 23, 30), in: context)
            try context.save()
            #expect(!mirrorApp.dailyReflectionMayBeDue(context: context, now: at(9, 0, 10)))
            // The next journal day (from 4 AM) with new writing gets its own.
            entry(at: at(9, 8, 30), in: context)
            try context.save()
            #expect(mirrorApp.dailyReflectionMayBeDue(context: context, now: at(9, 9)))
        }

        /// The existing exception still holds: tonight's reflection read only earlier days, and the
        /// person wrote tonight since, so one more is allowed (also after midnight).
        @Test func theWroteSinceExceptionStillAppliesAfterMidnight() throws {
            UserDefaults.standard.removeObject(forKey: mirrorApp.extraReflectionFailedAttemptKey)
            let context = try makeContext()
            entry(at: at(7, 20), in: context)
            reflection(at: at(8, 22, 5), in: context)
            entry(at: at(8, 23, 30), in: context)
            try context.save()
            #expect(mirrorApp.dailyReflectionMayBeDue(context: context, now: at(9, 0, 10)))
        }

        /// The Today card at 12:10 AM keeps tonight's 10:05 PM reflection while the runner declines
        /// another (not "coming later"), even with writing after it.
        @Test func todayCardKeepsTonightsReflectionAfterMidnight() async throws {
            let context = try makeContext()
            entry(at: at(8, 21, 50), in: context)
            entry(at: at(8, 21, 0), in: context)
            entry(at: at(8, 20, 0), in: context)
            reflection(at: at(8, 22, 5), in: context)
            entry(at: at(8, 23, 30), in: context)
            try context.save()
            let all = try context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
            let insights = try context.fetch(FetchDescriptor<Insight>())
            try await withTier(.core) {
                let viewModel = InsightViewModel()
                await DateHelpers.$nowForTesting.withValue(at(9, 0, 10)) {
                    await viewModel.loadNudge(entries: all, insights: insights, context: context)
                }
                guard case .loaded(let shown) = viewModel.nudgeState else {
                    Issue.record("got \(viewModel.nudgeState)"); return
                }
                #expect(shown.generatedAt == at(8, 22, 5))
            }
        }

        // MARK: L1 / L2

        /// A Free user whose free reflection this week is used and who is down to two entries is
        /// not promised another ("1 more entry to go", audit L1): the card keeps this week's
        /// reflection. Free gets one a week since 3.1.13.
        @Test func freeUserWithAReflectionIsNotPromisedAnother() async throws {
            let context = try makeContext()
            let now = Date()
            let two = entries(2, in: context, now: now)
            let monday = DateHelpers.digestWeekDays(for: now)!.monday
            reflection(at: max(monday.addingTimeInterval(60), now.addingTimeInterval(-3 * 86_400)), in: context)
            try context.save()
            let insights = try context.fetch(FetchDescriptor<Insight>())
            try await withTier(.free) {
                let viewModel = InsightViewModel()
                await viewModel.loadNudge(entries: two, insights: insights, context: context)
                if case .needsMoreEntries = viewModel.nudgeState { Issue.record("promised another reflection this week") }
                #expect(viewModel.freeNextReflectionDate != nil)
            }
        }

        @Test func titlesSkipPhotoTokens() {
            #expect(firstWordsLine(of: "[[mirror-photo-0]]\n\nSynthetic first words\nMore") == "Synthetic first words")
            #expect(firstWordsLine(of: "[[mirror-photo-0]]\n[[mirror-photo-1]]") == "")
            #expect(firstWordsLine(of: "  Synthetic line  \n[[mirror-photo-0]]") == "Synthetic line")
        }

        // MARK: M7

        @Test func moodBackfillBatchSkipsWhatCantGetAMood() throws {
            let context = try makeContext()
            let scratch = JournalCollection(payload: .init(name: "Scratch", keepOutOfInsights: true), sortIndex: 0)
            context.insert(scratch)
            let now = Date()
            var newestFirst: [Entry] = []
            for i in 0..<5 {   // five newest: kept-out notes
                let note = Entry(text: "Synthetic scratch note \(i) with enough words.")
                note.collectionID = scratch.id
                note.createdAt = now.addingTimeInterval(Double(-i) * 60)
                newestFirst.append(note)
            }
            let empty = Entry(text: "")
            empty.createdAt = now.addingTimeInterval(-600)
            newestFirst.append(empty)
            let failed = Entry(text: "Synthetic entry the model declined.")
            failed.createdAt = now.addingTimeInterval(-700)
            newestFirst.append(failed)
            let older = Entry(text: "Synthetic older entry that still needs a mood.")
            older.createdAt = now.addingTimeInterval(-800)
            newestFirst.append(older)
            newestFirst.forEach(context.insert)
            try context.save()

            let scope = InsightScope(collections: [scratch])
            let picked = mirrorApp.moodBackfillCandidates(newestFirst, scope: scope, now: now, failedAt: [failed.id: now.addingTimeInterval(-60)])
            #expect(picked.map(\.id) == [older.id])
            let later = mirrorApp.moodBackfillCandidates(newestFirst, scope: scope, now: now.addingTimeInterval(mirrorApp.moodBackfillRetryAfter + 1),
                                                         failedAt: [failed.id: now])
            #expect(later.map(\.id) == [failed.id, older.id], "a failure is retried after a while")
        }

        // MARK: M8

        /// A report made in the month's last week stays when the month drops under 10 entries.
        @Test func reportStaysAfterTheMonthDropsUnderTen() async throws {
            let context = try makeContext()
            let lastWeek = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 12))!
            let few = entries(3, in: context, now: lastWeek)
            let saved = Insight(type: .monthlyReport, content: #"You wrote, "Synthetic entry 0." A full month."#,
                                periodIdentifier: DateHelpers.monthIdentifier(for: lastWeek), generatedByEngine: .gemma)
            context.insert(saved)
            try await withTier(.deep) {
                let viewModel = InsightViewModel()
                await DateHelpers.$nowForTesting.withValue(lastWeek) {
                    await viewModel.loadMonthlyReport(entries: few, insights: [saved], context: context)
                }
                guard case .loaded(let shown) = viewModel.monthlyReportState else {
                    Issue.record("got \(viewModel.monthlyReportState)"); return
                }
                #expect(shown.persistentModelID == saved.persistentModelID)
                await DateHelpers.$nowForTesting.withValue(lastWeek) {
                    await viewModel.loadMonthlyReport(entries: few, insights: [], context: context)
                }
                guard case .endOfMonthTooFewEntries = viewModel.monthlyReportState else {
                    Issue.record("no report: got \(viewModel.monthlyReportState)"); return
                }
            }
        }

        // MARK: M9

        /// "Last week's digest" is last week's real digest only: not a fallback, not an older week.
        @Test func previousWeekIsLastWeeksRealDigest() async throws {
            let context = try makeContext()
            let wednesday = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 12))!
            let one = entries(1, in: context, now: wednesday)
            func digest(daysBack: Int, _ content: String) -> Insight {
                let week = DateHelpers.digestWeekIdentifier(for: wednesday.addingTimeInterval(Double(-daysBack) * 86_400))
                let row = Insight(type: .weeklyDigest, content: content, periodIdentifier: week, generatedByEngine: .gemma)
                context.insert(row)
                return row
            }
            let real = #"You wrote, "Synthetic entry 0." A steady week."#
            let older = digest(daysBack: 21, real)
            let lastFallback = digest(daysBack: 7, InsightService.weeklyDigestUngroundedFallback)
            try await withTier(.core) {
                let viewModel = InsightViewModel()
                for insights in [[older], [lastFallback], [older, lastFallback]] {
                    await DateHelpers.$nowForTesting.withValue(wednesday) {
                        await viewModel.loadWeeklyDigest(entries: one, insights: insights, context: context)
                    }
                    guard case .notEnoughEntries = viewModel.digestState else {
                        Issue.record("got \(viewModel.digestState)"); return
                    }
                }
                let lastReal = digest(daysBack: 7, real)
                await DateHelpers.$nowForTesting.withValue(wednesday) {
                    await viewModel.loadWeeklyDigest(entries: one, insights: [older, lastFallback, lastReal], context: context)
                }
                guard case .previousWeek(let shown, _) = viewModel.digestState else {
                    Issue.record("got \(viewModel.digestState)"); return
                }
                #expect(shown.persistentModelID == lastReal.persistentModelID)
            }
        }
    }
}
