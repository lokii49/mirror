import SwiftUI
import SwiftData

struct MonthlyReportView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @AppStorage(GenerationDetails.key) private var showGenerationDetails = false
    /// The whole journal. Read `entries`, which leaves out collections kept out of insights.
    @Query(sort: \Entry.createdAt, order: .reverse) private var journalEntries: [Entry]
    @Query private var scopeCollections: [JournalCollection]
    @State private var insightEntries = InsightEntriesMemo()
    private var entries: [Entry] { insightEntries.entries(journalEntries, collections: scopeCollections) }
    @Query private var insights: [Insight]

    @State private var showPaywall = false
    @State private var selectedMonth: Date = Calendar.current.startOfMonth(Date())
    #if os(macOS)
    @FocusState private var macReportFocused: Bool
    #if os(macOS)
    private enum MacReportControl: Hashable { case previous, next, numbers }
    /// The control Tab is on; the page's own focus reads true then too.
    @FocusState private var macReportControl: MacReportControl?
    #endif
    #endif
    var viewModel: InsightViewModel

    private var contentMaxWidth: CGFloat { hSizeClass == .regular ? 700 : .infinity }

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    private var isCurrentMonth: Bool {
        DateHelpers.monthIdentifier(for: selectedMonth) == DateHelpers.monthIdentifier(for: Date())
    }

    private var selectedMonthEntries: [Entry] {
        let cal = Calendar.current
        let start = cal.startOfMonth(selectedMonth)
        guard let end = cal.date(byAdding: .month, value: 1, to: start) else { return [] }
        return entries.filter { $0.createdAt >= start && $0.createdAt < end }
    }

    // Was `insights.first { ... }` on this file's unsorted `@Query` — not newest, and no
    // fallback exclusion. A month retried after an initial grounding-fallback (same
    // non-destructive insert-new-row-per-retry pattern as daily nudge/weekly digest) could have
    // multiple monthlyReport rows for one periodIdentifier; `.first` on undefined fetch order
    // could show a stale fallback row even once a real report exists for that month.
    // Newest-wins, matching InsightViewModel.loadMonthlyReport's own current-month lookup
    // (cachedThisMonth) — and a fallback-only result is treated as no report at all here,
    // same "fallback doesn't count as a real one" reasoning used throughout this area, so
    // reportContent falls through to pastMonthNoReportCard instead of rendering boilerplate
    // fallback text inside a report card.
    private var cachedReportForSelectedMonth: Insight? {
        let period = DateHelpers.monthIdentifier(for: selectedMonth)
        let matching = insights.filter { $0.type == .monthlyReport && $0.periodIdentifier == period }
        guard let newest = matching.max(by: { $0.generatedAt < $1.generatedAt }) else { return nil }
        return InsightService.isUngroundedFallback(newest.content) ? nil : newest
    }

    private var earliestAllowedMonth: Date {
        guard let oldest = entries.last else { return Calendar.current.startOfMonth(Date()) }
        return Calendar.current.startOfMonth(oldest.createdAt)
    }

    private var canGoBack: Bool { selectedMonth > earliestAllowedMonth }
    private var canGoForward: Bool { !isCurrentMonth }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heroCard
                reportContent
                // The month in numbers (Deep, app-counted): Year in Review's month view.
                if SubscriptionService.shared.isDeep {
                    NavigationLink {
                        ReviewView(span: .month, anchor: selectedMonth)
                    } label: {
                        Label("This month in numbers", systemImage: "calendar.badge.checkmark")
                            .scaledFont(15, weight: .semibold)
                            .foregroundStyle(MirrorTheme.violet)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .insightHoverButton(cornerRadius: 10)
                    #if os(macOS)
                    .focused($macReportControl, equals: .numbers)
                    .macFocusRing(macReportControl == .numbers, cornerRadius: 10)
                    #endif
                    .accessibilityIdentifier("report.monthInNumbers")
                }
            }
            .padding(16)
            .padding(.bottom, 24)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
        .background(MirrorTheme.bgBase)
        #if os(macOS)
        .macPage("Monthly report")
        .focusable()
        .focusEffectDisabled()
        .focused($macReportFocused)
        .onAppear { macReportFocused = true }
        .onKeyPress(.leftArrow) {
            guard canGoBack else { return .ignored }
            selectedMonth = Calendar.current.date(byAdding: .month, value: -1, to: selectedMonth) ?? selectedMonth
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard canGoForward else { return .ignored }
            selectedMonth = Calendar.current.date(byAdding: .month, value: 1, to: selectedMonth) ?? selectedMonth
            return .handled
        }
        #endif
        .navigationTitle("Monthly Report")
        .navigationBarTitleDisplayMode(.inline)
        #if os(iOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .sheet(isPresented: $showPaywall) { PaywallView(initialTier: .deep) }  // a Deep lock (audit M1)
        .task {
            await viewModel.loadMonthlyReport(entries: entries, insights: insights, context: modelContext)
        }
        .onChange(of: insights.count) { _, _ in
            Task { await viewModel.loadMonthlyReport(entries: entries, insights: insights, context: modelContext) }
        }
    }

    private var heroCard: some View {
        HStack(alignment: .center, spacing: 14) {
            Button {
                guard canGoBack else { return }
                selectedMonth = Calendar.current.date(byAdding: .month, value: -1, to: selectedMonth) ?? selectedMonth
            } label: {
                Image(systemName: "chevron.left")
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(canGoBack ? MirrorTheme.violetLight : MirrorTheme.textTertiary)
                    .frame(width: 32, height: 32)
                    .background(canGoBack ? MirrorTheme.violetDim : Color.clear, in: Circle())
            }
            .accessibilityLabel("Previous month")
            .insightHoverButton(cornerRadius: 16, overLabel: true)
            .disabled(!canGoBack)
            #if os(macOS)
            .focused($macReportControl, equals: .previous)
            .macFocusRing(macReportControl == .previous, cornerRadius: 16)
            .keyboardShortcut(.leftArrow, modifiers: [])
            .help("Previous month")
            #endif

            VStack(alignment: .center, spacing: 4) {
                Label("Monthly Deep Report", systemImage: "doc.text.magnifyingglass")
                    .scaledFont(11, weight: .bold)
                    .foregroundStyle(MirrorTheme.violetLight)
                    .tracking(0.8)
                Text(Self.monthFormatter.string(from: selectedMonth))
                    .scaledFont(18, weight: .bold, design: .rounded)
                    .foregroundStyle(MirrorTheme.textPrimary)
                    .animation(.none, value: selectedMonth)
            }
            .frame(maxWidth: .infinity)

            Button {
                guard canGoForward else { return }
                selectedMonth = Calendar.current.date(byAdding: .month, value: 1, to: selectedMonth) ?? selectedMonth
            } label: {
                Image(systemName: "chevron.right")
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(canGoForward ? MirrorTheme.violetLight : MirrorTheme.textTertiary)
                    .frame(width: 32, height: 32)
                    .background(canGoForward ? MirrorTheme.violetDim : Color.clear, in: Circle())
            }
            .accessibilityLabel("Next month")
            .insightHoverButton(cornerRadius: 16, overLabel: true)
            .disabled(!canGoForward)
            #if os(macOS)
            .focused($macReportControl, equals: .next)
            .macFocusRing(macReportControl == .next, cornerRadius: 16)
            .keyboardShortcut(.rightArrow, modifiers: [])
            .help("Next month")
            #endif
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
        #if os(macOS)
        // The page's own Tab stop, where ← → change month.
        .macFocusRing(macReportFocused && macReportControl == nil, cornerRadius: 22)
        #endif
    }

    @ViewBuilder
    private func reportCard(_ insight: Insight) -> some View {
        MonthlyReportCard(insight: insight, showSourceButton: showGenerationDetails)
            .glowShadow(color: MirrorTheme.violet, radius: 28)
    }

    @ViewBuilder
    private var reportContent: some View {
        if !isCurrentMonth {
            // Past month: show cached report only, no generation
            if let cached = cachedReportForSelectedMonth {
                MonthlyStatsStrip(entries: selectedMonthEntries)
                reportCard(cached)
            } else {
                pastMonthNoReportCard
            }
        } else {
            // Current month: full generation flow via ViewModel
            switch viewModel.monthlyReportState {
            case .idle:
                EmptyView()
            case .loading:
                reportLoadingCard
            case .loaded(let insight):
                MonthlyStatsStrip(entries: selectedMonthEntries)
                reportCard(insight)
            case .waitingForMonthEnd(let entryCount):
                waitingForMonthEndCard(entryCount: entryCount)
            case .endOfMonthTooFewEntries(let count):
                endOfMonthTooFewEntriesCard(count: count)
            case .subscriptionRequired:
                deepLockedCard
            case .pendingNightlyGeneration:
                nightlyPendingCard
            case .modelNotInstalled:
                ModelNotInstalledCard()
            case .groundingFallback(let insight) where InsightService.isUnsupportedLanguageNotice(insight.content):
                // Retrying can't help: say which languages work, with no "Try Again".
                GroundingFallbackCard(title: "Reflections aren't available in this language yet", message: InsightService.unsupportedLanguageCardMessage(insight.content))
            case .groundingFallback(let insight):
                groundingFallbackCard(message: insight.content) {
                    // Instant feedback — generation gives no progress callback of its
                    // own, so without this the tap looks dead for however long
                    // inference takes.
                    viewModel.monthlyReportState = .loading
                    Task {
                        await viewModel.loadMonthlyReport(
                            entries: entries,
                            insights: insights,
                            context: modelContext,
                            forceRegenerate: true
                        )
                    }
                }
            case .error(let message):
                errorCard(message: message) {
                    viewModel.monthlyReportState = .loading
                    Task {
                        await viewModel.loadMonthlyReport(
                            entries: entries,
                            insights: insights,
                            context: modelContext,
                            forceRegenerate: true
                        )
                    }
                }
            }
        }
    }

    private var pastMonthNoReportCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .scaledFont(32, weight: .semibold)
                .foregroundStyle(MirrorTheme.violetLight.opacity(0.5))
            Text("No report for \(Self.monthFormatter.string(from: selectedMonth))")
                .scaledFont(15, weight: .semibold)
                .foregroundStyle(MirrorTheme.textPrimary)
            Text("Reports generate automatically during the month. This month didn't have one.")
                .scaledFont(13)
                .foregroundStyle(MirrorTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .themedCard(cornerRadius: 22)
    }

    private var reportLoadingCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(MirrorTheme.violetDim)
                        .frame(width: 40, height: 40)
                    Image(systemName: "doc.text.magnifyingglass")
                        .scaledFont(18, weight: .semibold)
                        .foregroundStyle(MirrorTheme.violetLight)
                        .symbolEffect(.variableColor.iterative, isActive: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Building your monthly report").scaledFont(15, weight: .medium)
                    Text("Reading all your entries this month…").scaledFont(13)
                        .foregroundStyle(MirrorTheme.textSecondary)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(.orange)
                Text("Keep mirror open — this takes 1–2 minutes").scaledFont(12, weight: .medium)
                    .foregroundStyle(.orange)
                Spacer()
            }
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }

    // Replaces the old notEnoughEntriesCard(remaining:total:) — that copy ("N more entries to
    // go") assumed entry count was the only blocker, which stopped being true once generation
    // was gated on DateHelpers.isInLastWeekOfMonth as well. No progress bar here: there's no
    // fixed count this state is progressing toward, so one would misrepresent what's actually
    // blocking (the date, not the entry count).
    private func waitingForMonthEndCard(entryCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(MirrorTheme.violetDim)
                        .frame(width: 40, height: 40)
                    Image(systemName: "calendar")
                        .scaledFont(18, weight: .semibold)
                        .foregroundStyle(MirrorTheme.violetLight)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready in the last week").scaledFont(16, weight: .semibold)
                    Text(entryCount == 1 ? "1 entry logged so far." : "\(entryCount) entries logged so far.")
                        .scaledFont(13)
                        .foregroundStyle(MirrorTheme.textSecondary)
                }
            }
            Text("Your monthly report reflects the whole month, so it generates in the final week rather than partway through.")
                .scaledFont(13)
                .foregroundStyle(MirrorTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Keep writing — it generates automatically when the window opens.").scaledFont(12, weight: .medium)
                .foregroundStyle(MirrorTheme.textTertiary)
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }

    private func endOfMonthTooFewEntriesCard(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.10))
                        .frame(width: 40, height: 40)
                    Image(systemName: "calendar.badge.exclamationmark")
                        .scaledFont(18, weight: .semibold)
                        .foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not enough entries this month").scaledFont(16, weight: .semibold)
                    Text(count == 1 ? "Only 1 entry written so far." : "Only \(count) entries written so far.").scaledFont(13)
                        .foregroundStyle(MirrorTheme.textSecondary)
                }
            }
            Text("The monthly report needs at least 10 entries to reflect your month meaningfully. With less than a week left, there isn't enough to generate one for this month.")
                .scaledFont(13)
                .foregroundStyle(MirrorTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Keep writing — your report will be ready next month.").scaledFont(12, weight: .medium)
                .foregroundStyle(MirrorTheme.textTertiary)
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }

    private var deepLockedCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(MirrorTheme.violetDim)
                        .frame(width: 40, height: 40)
                    Image(systemName: "flame.fill")
                        .scaledFont(18, weight: .semibold)
                        .foregroundStyle(MirrorTheme.violetLight)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deep required").scaledFont(16, weight: .semibold)
                    Text("Monthly reports are part of MirrorNotes Deep.").scaledFont(14)
                        .foregroundStyle(MirrorTheme.textSecondary)
                }
            }
            Button(action: { showPaywall = true }) {
                Text("Upgrade to Deep").scaledFont(15, weight: .semibold)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
            }
            .background(
                LinearGradient(colors: [MirrorTheme.buttonFill, MirrorTheme.hex(0x9A4478, 0x9A4478)], startPoint: .leading, endPoint: .trailing),
                in: Capsule()
            )
            .buttonStyle(.plain)
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }

    private var nightlyPendingCard: some View {
        NightlyPendingCard(
            label: "Report generates overnight",
            sublabel: "Mirror will prepare this while your phone is charging. To protect device performance.",
            icon: "doc.text.magnifyingglass",
            iconColor: MirrorTheme.violet
        )
    }

    // Deliberately distinct from errorCard below: this isn't a failure (generation succeeded,
    // the model just didn't produce anything grounded in the entries after 3 attempts), so no
    // orange warning triangle and no "will retry tonight" — that claim is false here (the
    // nightly pass needs a newer entry than this insight's own generatedAt to attempt again,
    // same gate InsightService.weeklyDigestUngroundedFallback's comment names). "Try Again"
    // re-runs the same bounded grounding loop fresh — real chance of a different result since
    // generation is stochastic, not just a way to write more first.
    private func groundingFallbackCard(message: String, onRetry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Couldn't confirm this report", systemImage: "text.magnifyingglass")
                .scaledFont(15, weight: .semibold)
                .foregroundStyle(MirrorTheme.violetLight)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MirrorTheme.textSecondary)
            Button(action: onRetry) {
                Label("Try Again", systemImage: "arrow.clockwise").scaledFont(14, weight: .semibold)
                    .foregroundStyle(MirrorTheme.violetLight)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }

    private func errorCard(message: String, onRetry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Couldn't generate report", systemImage: "exclamationmark.triangle")
                .scaledFont(15, weight: .semibold)
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(MirrorTheme.textSecondary)
            Text("Mirror will retry automatically tonight while your phone charges.").scaledFont(13)
                .foregroundStyle(MirrorTheme.textTertiary)
            Button(action: onRetry) {
                Label("Try Again", systemImage: "arrow.clockwise").scaledFont(14, weight: .semibold)
                    .foregroundStyle(MirrorTheme.violetLight)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }
}

private struct MonthlyStatsStrip: View {
    let entries: [Entry]

    private var totalWords: Int {
        entries.reduce(0) { $0 + $1.wordCount }
    }

    private var topMood: String? {
        MoodLog.dominantMood(entries.compactMap { entry in
            entry.mood.map { MoodEvent(id: entry.id, date: entry.createdAt, mood: $0, origin: .entry) }
        })
    }

    private var voiceCount: Int {
        entries.filter { $0.source == .voice || $0.hasVoiceNotes }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            statCell(
                value: "\(entries.count)",
                label: "entries"
            )
            Divider().frame(height: 32)
            statCell(
                value: totalWords >= 1000 ? String(format: "%.1fk", Double(totalWords) / 1000.0) : "\(totalWords)",
                label: "words"
            )
            if let mood = topMood {
                Divider().frame(height: 32)
                statCell(value: MirrorTheme.localizedMoodName(for: mood), label: "top mood")
            }
            if voiceCount > 0 {
                Divider().frame(height: 32)
                statCell(value: "\(voiceCount)", label: "voice notes")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .themedCard(cornerRadius: 18)
    }

    private func statCell(value: String, label: LocalizedStringKey) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .scaledFont(18, weight: .bold, design: .rounded)
                .foregroundStyle(MirrorTheme.violet)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label).scaledFont(11, weight: .medium)
                .foregroundStyle(MirrorTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct MonthlyReportCard: View {
    let insight: Insight
    var showSourceButton: Bool = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private let headerDisplayNames: [String: LocalizedStringKey] = [
        "YOUR MONTH IN ONE IMAGE": "Your Month In One Image",
        "THE TENSION AT THE CENTER": "The Tension At The Center",
        "A MOMENT THAT SHIFTED SOMETHING": "A Moment That Shifted Something",
        "WHAT YOU'RE BECOMING": "What You're Becoming",
        "WHAT WANTS TO BE RELEASED": "What Wants To Be Released",
        "YOUR QUESTION FOR NEXT MONTH": "Your Question For Next Month",
    ]

    // One accent for every section; the icon carries the meaning (2026-10-24 UI pass). The six
    // colours before were system orange/blue/green plus a gold at ~2:1 on the light card.
    private let headerIcons: [String: String] = [
        "YOUR MONTH IN ONE IMAGE": "moon.stars.fill",
        "THE TENSION AT THE CENTER": "arrow.left.arrow.right",
        "A MOMENT THAT SHIFTED SOMETHING": "sparkles",
        "WHAT YOU'RE BECOMING": "leaf.fill",
        "WHAT WANTS TO BE RELEASED": "wind",
        "YOUR QUESTION FOR NEXT MONTH": "questionmark.circle.fill",
    ]

    private var sectionAccent: Color { MirrorTheme.violetLight }

    private struct Section: Identifiable {
        let id = UUID()
        let header: String
        let body: String
        let icon: String
    }

    private var sections: [Section] {
        sectionHeaderAliases.compactMap { header in
            guard let body = extractBody(for: header.aliases) else { return nil }
            return Section(header: header.canonical, body: body, icon: headerIcons[header.canonical] ?? "circle.fill")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // At accessibility text sizes the title gets its own line; beside the date it broke
            // mid-word.
            VStack(alignment: .leading, spacing: 8) {
                if typeSize.isAccessibilitySize { cardTitle }
                HStack(spacing: 8) {
                    if !typeSize.isAccessibilitySize { cardTitle }
                    Spacer()
                    if showSourceButton { InsightSourceButton(insight: insight) }
                    Text(insight.generatedAt, format: .dateTime.month(.abbreviated).day())
                        .scaledFont(11, weight: .medium, design: .monospaced)
                        .foregroundStyle(MirrorTheme.textTertiary)
                }
            }
            .padding(.bottom, 16)

            Divider().overlay(MirrorTheme.violet.opacity(0.25))
                .padding(.bottom, 16)

            if sections.isEmpty {
                Text(insight.content)
                    .readingFont(size: 16)
                    .lineSpacing(7)
                    .foregroundStyle(MirrorTheme.textPrimary)
                    .textSelection(.enabled)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(sections) { section in
                        reportSection(section)
                    }
                }
            }
        }
        .padding(22)
        .themedHeroCard(cornerRadius: 22, classicBase: .elevated)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(MirrorTheme.violet.opacity(0.25), lineWidth: 1)
        }
    }

    private var cardTitle: some View {
        Label("Monthly Deep Report", systemImage: "doc.text.magnifyingglass")
            .scaledFont(11, weight: .bold, design: .default)
            .foregroundStyle(MirrorTheme.violetLight)
            .tracking(0.8)
    }

    private func reportSection(_ section: Section) -> some View {
        let isQuestion = section.header == "YOUR QUESTION FOR NEXT MONTH"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: section.icon)
                    .scaledFont(10, weight: .bold)
                    .foregroundStyle(sectionAccent)
                Text(headerDisplayNames[section.header] ?? LocalizedStringKey(section.header.localizedCapitalized))
                    .scaledFont(11, weight: .bold, design: .default)
                    .textCase(nil)
                    .foregroundStyle(sectionAccent)
                    .tracking(0.3)
            }
            if isQuestion {
                Text(section.body)
                    .readingFont(size: 17)
                    .italic()
                    .lineSpacing(5)
                    .foregroundStyle(MirrorTheme.textPrimary.opacity(0.85))
                    .textSelection(.enabled)
                    .padding(.top, 2)
            } else {
                Text(section.body)
                    .readingFont(size: 16)
                    .lineSpacing(5)
                    .foregroundStyle(MirrorTheme.textPrimary)
                    .textSelection(.enabled)
            }
        }
    }

    private func extractBody(for aliases: [String]) -> String? {
        let text = insight.content
        let normalizedText = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
        guard let headerRange = firstHeaderRange(in: normalizedText, aliases: aliases) else { return nil }
        let afterHeader = String(normalizedText[headerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        var bodyEnd = afterHeader.endIndex
        for nextHeader in sectionHeaderAliases {
            if nextHeader.aliases == aliases { continue }
            if let nextRange = firstHeaderRange(in: afterHeader, aliases: nextHeader.aliases) {
                if nextRange.lowerBound < bodyEnd {
                    bodyEnd = nextRange.lowerBound
                }
            }
        }
        return InsightService.sectionBodyForDisplay(String(afterHeader[..<bodyEnd]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func firstHeaderRange(in text: String, aliases: [String]) -> Range<String.Index>? {
        aliases
            .lazy
            .compactMap { text.range(of: "\($0):", options: [.caseInsensitive, .diacriticInsensitive]) }
            .min(by: { $0.lowerBound < $1.lowerBound })
    }

    private var sectionHeaderAliases: [(canonical: String, aliases: [String])] {
        InsightService.monthlyReportSectionLabels.map { section in
            (canonical: section["en"] ?? "", aliases: Array(section.values))
        }
    }
}
