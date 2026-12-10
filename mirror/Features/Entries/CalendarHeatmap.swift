import SwiftUI

enum HeatmapMode: String, CaseIterable {
    case week = "Week"
    case month = "Month"
    case year = "Year"

    var localizedName: LocalizedStringKey {
        switch self {
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        }
    }
}

struct CalendarHeatmap: View {
    let entries: [Entry]
    /// Entries outside it (kept-out collections such as Scratch) still count as writing but never
    /// colour a day with their mood, the same rule as the Mood Map widget.
    var moodScope: InsightScope = .everything
    var selectedDate: Date?
    var onDaySelected: ((Date?) -> Void)?
    /// The month the strip shows, in Month mode only (nil in Week and Year, which name no one
    /// month). Entries uses it to drop a first month heading the calendar already names.
    var onShownMonthChange: ((Date?) -> Void)? = nil

    private let cellSize: CGFloat = 12
    private let cellGap: CGFloat = 3
    private let weeksToShow = 53

    private var cellStep: CGFloat { cellSize + cellGap }
    private var cal: Calendar { Calendar.current }
    private var today: Date { cal.startOfDay(for: Date()) }

    // MARK: - Mode & Navigation

    @AppStorage("heatmapMode") private var mode: HeatmapMode = .month
    @State private var viewDate: Date = Date()
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Increase Contrast: future days and weekend initials step up one level so they stay legible.
    @Environment(\.colorSchemeContrast) private var contrast
    private var futureInk: HierarchicalShapeStyle { contrast == .increased ? .secondary : .quaternary }
    private var weekendOpacity: Double { contrast == .increased ? 1 : 0.55 }

    // MARK: - Cache

    private struct DayCacheEntry {
        let count: Int
        let mood: String?
    }

    @State private var dayCache: [Date: DayCacheEntry] = [:]
    @State private var cachedStreak: Int = 0

    // MARK: - Haptic

    private func haptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Data model (Year view)

    private struct WeekColumn: Identifiable {
        let id: Int
        let days: [Date?]
        let monthLabel: String?
        let monthDate: Date?
    }

    private struct MonthWeek: Identifiable {
        let id: Date
        let days: [Date]
    }

    /// The first day of `date`'s week in the person's region (Sunday in the US, Monday in the UK
    /// and most of Europe). Setting `weekday = 1` on the locale week picked the Sunday that ENDS a
    /// Monday-first week, so Week mode opened on next week there (audit M4).
    private func weekStart(of date: Date) -> Date? {
        Self.weekStart(of: date, calendar: cal)
    }

    static func weekStart(of date: Date, calendar: Calendar) -> Date? {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start
    }

    /// Year grid: which `veryShortWeekdaySymbols` index row `row` shows (0 = Sunday), and whether
    /// it is labelled (Monday, Wednesday, Friday only).
    static func yearRowWeekday(row: Int, firstWeekday: Int) -> (symbolIndex: Int, labelled: Bool) {
        let index = (firstWeekday - 1 + row) % 7
        return (index, [1, 3, 5].contains(index))
    }

    private var weeks: [WeekColumn] {
        guard
            let thisWeekStart = weekStart(of: today),
            let firstWeekStart = cal.date(byAdding: .weekOfYear, value: -(weeksToShow - 1), to: thisWeekStart)
        else { return [] }

        var result: [WeekColumn] = []
        var lastMonthLabel: String? = nil

        for i in 0..<weeksToShow {
            guard let columnStart = cal.date(byAdding: .weekOfYear, value: i, to: firstWeekStart) else { continue }
            var days: [Date?] = []
            for d in 0..<7 {
                let day = cal.date(byAdding: .day, value: d, to: columnStart)!
                days.append(day <= today ? day : nil)
            }

            let monthStr = columnStart.formatted(.dateTime.month(.abbreviated))
            let isNewMonth = monthStr != lastMonthLabel
            if isNewMonth { lastMonthLabel = monthStr }

            var monthDate: Date? = nil
            if isNewMonth {
                let comps = cal.dateComponents([.year, .month], from: columnStart)
                monthDate = cal.date(from: comps)
            }

            result.append(WeekColumn(id: i, days: days, monthLabel: isNewMonth ? monthStr : nil, monthDate: monthDate))
        }
        return result
    }

    // MARK: - Period entry counts (from cache, no re-filtering)

    private var weekEntryCount: Int {
        weekDays.reduce(0) { $0 + (dayCache[cal.startOfDay(for: $1)]?.count ?? 0) }
    }

    private var monthEntryCount: Int {
        monthDays.reduce(0) { $0 + (dayCache[cal.startOfDay(for: $1)]?.count ?? 0) }
    }

    /// Whether the month strip draws its mood-mark line. Before the day cache lands (cold launch)
    /// it's read from `entries` directly: from the cache alone, the strip drew without marks and
    /// grew about 10 pt a moment later (audit gap 11). A scan that stops at the first match.
    private var monthHasEntries: Bool {
        guard dayCache.isEmpty else { return monthEntryCount > 0 }
        guard let first = monthDays.first, let last = monthDays.last,
              let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: last)) else { return false }
        let start = cal.startOfDay(for: first)
        return entries.contains { $0.createdAt >= start && $0.createdAt < end }
    }

    private func periodSubtitle(_ count: Int) -> LocalizedStringKey {
        switch count {
        case 0: return "no entries"
        case 1: return "1 entry"
        default: return "\(count) entries"
        }
    }

    // MARK: - Cell color

    private func color(for date: Date?) -> Color {
        guard let date else { return MirrorTheme.inkMid }
        guard let cached = dayCache[date] else { return MirrorTheme.inkMid }
        let count = cached.count
        if let mood = cached.mood {
            let base = MirrorTheme.moodColor(for: mood)
            return count >= 3 ? base : base.opacity(0.35 + Double(count) * 0.25)
        }
        switch count {
        case 1: return MirrorTheme.primary.opacity(0.30)
        case 2: return MirrorTheme.primary.opacity(0.60)
        default: return MirrorTheme.primary
        }
    }

    private func representativeMood(for dayEntries: [Entry]) -> String? {
        let moodEntries = dayEntries
            .compactMap { entry -> (mood: String, createdAt: Date)? in
                guard moodScope.includes(entry) else { return nil }
                guard let mood = entry.mood, !mood.isEmpty else { return nil }
                return (mood, entry.createdAt)
            }
        guard !moodEntries.isEmpty else { return nil }

        let counts = Dictionary(grouping: moodEntries, by: \.mood).mapValues(\.count)
        let highestCount = counts.values.max() ?? 0
        let topMoods = Set(counts.filter { $0.value == highestCount }.map(\.key))

        return moodEntries
            .filter { topMoods.contains($0.mood) }
            .max { $0.createdAt < $1.createdAt }?
            .mood
    }

    private var shownMonth: Date? {
        guard mode == .month else { return nil }
        return cal.dateInterval(of: .month, for: viewDate)?.start
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summaryRow

            Group {
                switch mode {
                case .week:  weekView
                case .month: monthView
                case .year:  yearView
                }
            }
            .animation(.easeInOut(duration: 0.2), value: mode)
        }
        .onChange(of: selectedDate) { _, newDate in
            if let newDate { viewDate = newDate }
        }
        // Fires on a new month or mode only: tapping a day in the same month changes nothing.
        .onChange(of: shownMonth, initial: true) { _, month in onShownMonthChange?(month) }
        // Count, ends and JournalRevision: a mood or date edit saves, which bumps the revision.
        // The old key hashed every entry's mood on each body evaluation and missed date edits.
        .task(id: JournalCacheKey(entries: entries.count, checkIns: 0, revision: JournalRevision.shared.value,
                                  first: entries.first?.id, last: entries.last?.id)) {
            var dict: [Date: [Entry]] = [:]
            for e in entries {
                let day = cal.startOfDay(for: e.createdAt)
                dict[day, default: []].append(e)
            }
            var newCache: [Date: DayCacheEntry] = [:]
            for (day, dayEntries) in dict {
                newCache[day] = DayCacheEntry(count: dayEntries.count, mood: representativeMood(for: dayEntries))
            }
            dayCache = newCache

            let days = Set(dict.keys)
            var day = today
            if !days.contains(day) {
                guard let yesterday = cal.date(byAdding: .day, value: -1, to: today),
                      days.contains(yesterday) else {
                    cachedStreak = 0
                    return
                }
                day = yesterday
            }
            var streak = 0
            while days.contains(day) {
                streak += 1
                guard let prev = cal.date(byAdding: .day, value: -1, to: day) else { break }
                day = prev
            }
            cachedStreak = streak
        }
    }

    // MARK: - Summary Row

    private var summaryRow: some View {
        Group {
            // At accessibility text sizes the three parts stack; in one row each broke mid-word.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    entryCountChip
                    if cachedStreak > 0 { streakChip }
                    modeMenu
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 0) {
                    entryCountChip
                    Spacer()
                    modeMenu
                    if cachedStreak > 0 {
                        Spacer().frame(width: 12)
                        streakChip
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private var entryCountChip: some View {
        statChip(
            value: "\(entries.count)",
            label: entries.count == 1 ? "entry" : "entries",
            icon: "book.pages",
            color: MirrorTheme.primary
        )
    }

    private var streakChip: some View {
        statChip(
            value: "\(cachedStreak)",
            label: "Day streak",
            icon: "flame.fill",
            color: .orange
        )
    }

    private var modeMenu: some View {
        Menu {
            ForEach(HeatmapMode.allCases, id: \.self) { m in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { mode = m }
                } label: {
                    if mode == m {
                        Label(m.localizedName, systemImage: "checkmark")
                    } else {
                        Text(m.localizedName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(mode.localizedName)
                    .textCase(nil)
                    .scaledFont(12, weight: .semibold, design: .default)
                    .kerning(0)
                Image(systemName: "chevron.up.chevron.down")
                    .scaledFont(9, weight: .semibold)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                AnyShapeStyle(MirrorTheme.inkRaised),
                in: AnyShape(Capsule())
            )
            .overlay {
                Capsule().stroke(MirrorTheme.inkBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func statChip(value: String, label: LocalizedStringKey, icon: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .scaledFont(11, weight: .semibold)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(value)
                .scaledFont(13, weight: .bold, design: .rounded)
                .foregroundStyle(.primary)
            Text(label)
                .scaledFont(12, weight: .regular, design: .default)
                .kerning(0)
                .textCase(nil)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Shared nav header

    private func navHeader(
        title: String,
        subtitle: LocalizedStringKey? = nil,
        canGoBack: Bool,
        canGoForward: Bool,
        onBack: @escaping () -> Void,
        onForward: @escaping () -> Void
    ) -> some View {
        HStack {
            // 44 pt targets around the small chevrons, and VoiceOver hears which period is shown
            // ("Back, November 2026"): UI checklist 2026-11-07.
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(canGoBack ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(MirrorTheme.textSecondary.opacity(0.5)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Back")
            .accessibilityValue(Text(verbatim: title))
            .buttonStyle(.plain)
            .disabled(!canGoBack)

            Spacer()

            VStack(spacing: 1) {
                Text(title)
                    .scaledFont(16, weight: .medium, design: .serif)
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .scaledFont(11)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Button(action: onForward) {
                Image(systemName: "chevron.right")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(canGoForward ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(MirrorTheme.textSecondary.opacity(0.5)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Next")
            .accessibilityValue(Text(verbatim: title))
            .buttonStyle(.plain)
            .disabled(!canGoForward)
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Week View

    private var weekDays: [Date] {
        guard let start = weekStart(of: viewDate) else { return [] }
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    private var canGoForwardWeek: Bool {
        guard let thisWeek = weekStart(of: today), let viewWeek = weekStart(of: viewDate) else { return false }
        return viewWeek < thisWeek
    }

    private var weekRangeTitle: String {
        let days = weekDays
        guard let first = days.first, let last = days.last else { return "" }
        let start = first.formatted(.dateTime.month(.abbreviated).day())
        let end = last.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(start) – \(end)"
    }

    private var weekView: some View {
        VStack(spacing: 10) {
            navHeader(
                title: weekRangeTitle,
                subtitle: periodSubtitle(weekEntryCount),
                canGoBack: true,
                canGoForward: canGoForwardWeek,
                onBack: { viewDate = cal.date(byAdding: .weekOfYear, value: -1, to: viewDate) ?? viewDate },
                onForward: { viewDate = cal.date(byAdding: .weekOfYear, value: 1, to: viewDate) ?? viewDate }
            )

            // At accessibility sizes the numerals grow with the text, so the week takes two rows
            // instead of clipping at both ends (UI 12, owner 2026-12-09).
            if typeSize.isAccessibilitySize {
                let days = weekDays
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach(days.prefix(4), id: \.self) { day in weekDayCell(for: day) }
                    }
                    HStack(spacing: 6) {
                        ForEach(days.dropFirst(4), id: \.self) { day in weekDayCell(for: day) }
                        if days.count > 4 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                    }
                }
                .padding(.horizontal, 16)
            } else {
                HStack(spacing: 6) {
                    ForEach(weekDays, id: \.self) { day in
                        weekDayCell(for: day)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        // Swipe left/right to change week
        .gesture(
            DragGesture(minimumDistance: 40, coordinateSpace: .local)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    if value.translation.width < 0, canGoForwardWeek {
                        viewDate = cal.date(byAdding: .weekOfYear, value: 1, to: viewDate) ?? viewDate
                        haptic()
                    } else if value.translation.width > 0 {
                        viewDate = cal.date(byAdding: .weekOfYear, value: -1, to: viewDate) ?? viewDate
                        haptic()
                    }
                }
        )
    }

    @ViewBuilder
    private func weekDayCell(for date: Date) -> some View {
        paperDayCell(for: date, numeralSize: 19).frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func monthStripCell(for date: Date, showsMarks: Bool) -> some View {
        // 36 wide, as before; at accessibility sizes as wide as the grown numeral needs (the strip
        // scrolls). A bare minWidth in the scroll view left today's fill at the digits' own width.
        paperDayCell(for: date, numeralSize: 17, showsMarks: showsMarks)
            .frame(width: typeSize.isAccessibilitySize ? nil : 36)
            .frame(minWidth: 36)
    }

    /// Paper & Ink (owner 2026-11-07): a serif numeral on the page, today filled in plum, and a
    /// short mood bar under any day with writing. Difficult moods keep their ink ring (the
    /// colour-blind cue, `MirrorTheme.moodRing`); the day's count is in its VoiceOver label.
    /// `showsMarks` false drops the mood bar line: a month with no entries kept it as an empty band
    /// above the list (owner, 2026-12-09).
    private func paperDayCell(for date: Date, numeralSize: CGFloat, showsMarks: Bool = true) -> some View {
        let startOfDay = cal.startOfDay(for: date)
        let isSelected = cal.isDate(date, inSameDayAs: selectedDate ?? .distantPast)
        let isToday = cal.isDateInToday(date)
        let isFuture = date > today
        let isWeekend = cal.isDateInWeekend(date)
        let cached = isFuture ? nil : dayCache[startOfDay]
        let count = cached?.count ?? 0
        let barColor = cached?.mood.map { MirrorTheme.moodColor(for: $0) } ?? MirrorTheme.primary
        let ring = cached?.mood.flatMap(MirrorTheme.moodRing(for:))

        return VStack(spacing: 5) {
            Text(date.formatted(.dateTime.weekday(.narrow)))
                .scaledFont(10, weight: .medium)
                .foregroundStyle(isFuture ? futureInk : .tertiary)
                .opacity(isWeekend ? weekendOpacity : 1)
            Text(date.formatted(.dateTime.day()))
                // Grows with the text size like the weekday letter above it (UI 12): fixed
                // numerals under growing letters read as a mismatch at accessibility sizes.
                .scaledFont(numeralSize, weight: isToday ? .semibold : .regular, design: .serif)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isToday ? AnyShapeStyle(Color.white) : (isFuture ? AnyShapeStyle(futureInk) : AnyShapeStyle(MirrorTheme.textPrimary)))
                // How many entries, when more than one (owner, 2026-11-07: a small count), at the
                // numeral's top right (owner, 2026-12-09: it had its own line under every day, which
                // left a blank band above the list). Fixed size like the numerals; VoiceOver already
                // reads the count in the day's label.
                .overlay(alignment: .topTrailing) {
                    if count > 1 {
                        Text(verbatim: "\(count)")
                            .font(.system(size: 9, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(isToday ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(MirrorTheme.textSecondary))
                            .fixedSize()
                            .offset(x: 8, y: -2)
                            .accessibilityHidden(true)
                    }
                }
                // Under the minimum height at the default size (no change there); room around the
                // numeral once it grows.
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: numeralSize + 16)
                .background {
                    if isToday {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MirrorTheme.buttonFill)
                    }
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(MirrorTheme.primary, lineWidth: 1.5)
                            .padding(isToday ? -3 : 0)
                    }
                }
            if showsMarks {
                Capsule()
                    .fill(count > 0 ? barColor : Color.clear)
                    .overlay { if count > 0, let ring { Capsule().strokeBorder(ring, lineWidth: 1) } }
                    .frame(width: 20, height: 5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isFuture else { return }
            haptic()
            onDaySelected?(isSelected ? nil : startOfDay)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HeatmapAccessibility.label(for: startOfDay, count: count))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            guard !isFuture else { return }
            onDaySelected?(isSelected ? nil : startOfDay)
        }
    }

    // MARK: - Month View (week-separated strip)

    private var monthDays: [Date] {
        let comps = cal.dateComponents([.year, .month], from: viewDate)
        guard let firstOfMonth = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else { return [] }
        return range.compactMap { cal.date(byAdding: .day, value: $0 - 1, to: firstOfMonth) }
    }

    private var monthWeeks: [MonthWeek] {
        var weeks: [MonthWeek] = []
        var currentWeek: [Date] = []

        for day in monthDays {
            let weekday = cal.component(.weekday, from: day)
            if weekday == cal.firstWeekday, !currentWeek.isEmpty {
                weeks.append(MonthWeek(id: currentWeek[0], days: currentWeek))
                currentWeek = []
            }
            currentWeek.append(day)
        }

        if !currentWeek.isEmpty {
            weeks.append(MonthWeek(id: currentWeek[0], days: currentWeek))
        }
        return weeks
    }

    private var canGoForwardMonth: Bool {
        let todayComps = cal.dateComponents([.year, .month], from: today)
        let viewComps = cal.dateComponents([.year, .month], from: viewDate)
        guard let todayMonth = cal.date(from: todayComps),
              let viewMonth = cal.date(from: viewComps) else { return false }
        return viewMonth < todayMonth
    }

    private var monthView: some View {
        VStack(spacing: 10) {
            navHeader(
                title: viewDate.formatted(.dateTime.month(.wide).year()),
                subtitle: periodSubtitle(monthEntryCount),
                canGoBack: true,
                canGoForward: canGoForwardMonth,
                onBack: { viewDate = cal.date(byAdding: .month, value: -1, to: viewDate) ?? viewDate },
                onForward: { viewDate = cal.date(byAdding: .month, value: 1, to: viewDate) ?? viewDate }
            )

            let weeks = monthWeeks
            let showsMarks = monthHasEntries
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(weeks) { week in
                            HStack(spacing: 6) {
                                ForEach(week.days, id: \.self) { day in
                                    monthStripCell(for: day, showsMarks: showsMarks)
                                        .id(day)
                                }
                            }

                            if week.id != weeks.last?.id {
                                weekSeparator(for: week, showsMarks: showsMarks)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                }
                .horizontalEdgeFade()
                .onAppear { scrollMonthStrip(proxy) }
                // Only a new month moves the strip. Tapping a day sets viewDate to that day, and
                // re-centring on today then scrolled the tapped day out of sight (2026-11-03).
                .onChange(of: viewDate) { old, new in
                    guard !cal.isDate(old, equalTo: new, toGranularity: .month) else { return }
                    scrollMonthStrip(proxy)
                }
            }
        }
    }

    /// The selected day if it's in this month, else today, else the month's first day.
    private func scrollMonthStrip(_ proxy: ScrollViewProxy) {
        if let selectedDate, let day = monthDays.first(where: { cal.isDate($0, inSameDayAs: selectedDate) }) {
            proxy.scrollTo(day, anchor: .center)
        } else if let todayInMonth = monthDays.first(where: { cal.isDateInToday($0) }) {
            proxy.scrollTo(todayInMonth, anchor: .center)
        } else if let first = monthDays.first {
            proxy.scrollTo(first, anchor: .leading)
        }
    }

    private func weekEntryCount(for week: MonthWeek) -> Int {
        week.days.reduce(0) { total, day in
            total + (dayCache[cal.startOfDay(for: day)]?.count ?? 0)
        }
    }

    private func weekSeparator(for week: MonthWeek, showsMarks: Bool) -> some View {
        let count = weekEntryCount(for: week)

        return VStack(spacing: 4) {
            Text("\(count)")
                .scaledFont(9, weight: .semibold, design: .rounded)
                .foregroundStyle(count > 0 ? .secondary : .tertiary)
                .frame(minWidth: 14, minHeight: 12)
                .padding(.horizontal, 3)
                .background(MirrorTheme.inkRaised.opacity(count > 0 ? 1 : 0.55), in: Capsule())
                .overlay(Capsule().stroke(MirrorTheme.inkBorder, lineWidth: 1))

            Rectangle()
                .fill(Color.platformSeparator.opacity(0.35))
                // Shorter without the mood bars, so the rule never makes the strip taller than its days.
                .frame(width: 1, height: showsMarks ? 38 : 28)
        }
        .padding(.horizontal, 7)
    }

    // MARK: - Year View

    private var yearView: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    dayLabels
                    LazyHStack(alignment: .top, spacing: cellGap) {
                        ForEach(weeks) { week in
                            column(week)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 2)
            }
            .horizontalEdgeFade()
            // A horizontal ScrollView takes all the height it is offered; the grid is the month
            // label row plus seven rows of cells, so that is the height it gets.
            .frame(height: 14 + CGFloat(7) * (cellSize + cellGap) + 8)
            .onAppear {
                if let last = weeks.last {
                    proxy.scrollTo(last.id, anchor: .trailing)
                }
            }
        }
    }

    // MARK: - Day-of-week labels (Year view)

    private var dayLabels: some View {
        let symbols = cal.veryShortWeekdaySymbols // index 0 = Sunday, locale-aware
        return VStack(spacing: cellGap) {
            Color.clear.frame(height: 14)
            // Row i is the i-th day of the region's week (columns start on `cal.firstWeekday`).
            // Monday, Wednesday and Friday are labelled on their own rows (audit L4, M4).
            ForEach(0..<7, id: \.self) { i in
                let row = Self.yearRowWeekday(row: i, firstWeekday: cal.firstWeekday)
                Group {
                    if row.labelled {
                        Text(symbols[row.symbolIndex])
                    } else {
                        Color.clear
                    }
                }
                .scaledFont(8, weight: .medium)
                .foregroundStyle(.tertiary)
                .frame(width: 12, height: cellSize, alignment: .trailing)
            }
        }
        .padding(.trailing, 4)
    }

    // MARK: - Week column (Year view)

    private func column(_ week: WeekColumn) -> some View {
        VStack(alignment: .leading, spacing: cellGap) {
            if let label = week.monthLabel {
                // Tap month label → jump to that month in Month mode
                Button {
                    if let monthDate = week.monthDate {
                        haptic()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            viewDate = monthDate
                            mode = .month
                        }
                    }
                } label: {
                    Text(label)
                        .scaledFont(8, weight: .semibold)
                        .foregroundStyle(.tertiary)
                        .frame(height: 14, alignment: .bottomLeading)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(height: 14)
            }
            ForEach(0..<7, id: \.self) { i in
                cell(for: week.days[i])
            }
        }
        .id(week.id)
    }

    // MARK: - Individual day cell (Year view)

    /// A day with no entries still shows as a faint box. On Mac the list column behind the grid is
    /// the same colour as `inkMid`, which would make those boxes vanish, so they get their own fill;
    /// the padding cells before the first day stay empty.
    private func yearFill(for date: Date?) -> Color {
        #if os(macOS)
        guard let date else { return .clear }
        if dayCache[date] == nil {
            return MacTokens.controlBorder.opacity(date > today ? 0.5 : 1)
        }
        #endif
        return color(for: date)
    }

    private func cell(for date: Date?) -> some View {
        let isSelected = date.map { cal.isDate($0, inSameDayAs: selectedDate ?? .distantPast) } ?? false
        let isToday = date.map { cal.isDateInToday($0) } ?? false

        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(yearFill(for: date))
            .frame(width: cellSize, height: cellSize)
            .overlay {
                if isToday || isSelected {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(
                            isSelected ? MirrorTheme.primary : Color.primary.opacity(0.45),
                            lineWidth: isSelected ? 1.5 : 1
                        )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard let date else { return }
                haptic()
                onDaySelected?(isSelected ? nil : date)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(date.map { HeatmapAccessibility.label(for: $0, count: dayCache[$0]?.count ?? 0) } ?? "")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHidden(date == nil)
            .accessibilityAction {
                guard let date else { return }
                onDaySelected?(isSelected ? nil : date)
            }
    }
}

/// VoiceOver text for one heatmap day: the full date, then how many entries (backlog A19). Reuses
/// the catalog's "1 entry" / "%lld entries".
enum HeatmapAccessibility {
    static func label(for date: Date, count: Int) -> String {
        let day = date.formatted(.dateTime.weekday(.wide).month(.wide).day())
        switch count {
        case 0: return day
        case 1: return day + ", " + String(localized: "1 entry")
        default: return day + ", " + String(localized: "\(count) entries")
        }
    }
}
