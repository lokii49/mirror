import SwiftUI
import SwiftData

private enum AppSidebarItem: String, CaseIterable, Hashable {
    case entries, write, insights, settings

    var title: LocalizedStringKey {
        switch self {
        case .entries:  return "Entries"
        case .write:    return "Write"
        case .insights: return "Insights"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .entries:  return "book.closed"
        case .write:    return "square.and.pencil"
        case .insights: return "sparkles"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @Query private var profiles: [UserProfile]
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = ContentView.launchTab  // 0=Entries, 1=Write, 2=Insights
    @State private var selectedSidebarItem: AppSidebarItem? = ContentView.launchTab == 0 ? .entries : ContentView.launchTab == 2 ? .insights : .write
    @State private var insightViewModel = InsightViewModel()
    @State private var showPaywall = false
    @State private var paywallTier: PaywallView.PaywallTier = .core
    @State private var entriesNavResetID = UUID()
    /// Tapping Entries in the tab bar while already on it: the list scrolls back to the top (or
    /// closes the open reader first). Insights gets this from the system; the Entries list sits
    /// inside the split view's stack, where the system doesn't find it.
    @State private var entriesScrollToTopID = UUID()
    @State private var showWhatsNew = false
    /// What's New was due but another sheet held the screen: it opens once the screen is clear
    /// (build 43 skipped it for the whole launch instead, so an update could show nothing).
    @State private var whatsNewWaiting = false
    /// The paid-plans notice on its own, for installs that never get it in What's New.
    @State private var showRatePrompt = false
    @State private var reviewPromptCoordinator = ReviewPromptCoordinator.shared
    @State private var showMoodCheckIn = false
    /// When a root sheet last went away (`presentMoodCheckInIfClear` waits for it to finish).
    @State private var rootSheetClosedAt = Date.distantPast
    @State private var moodCheckInPresenter = MoodCheckInPresenter.shared
    @State private var scratchNotePresenter = ScratchNotePresenter.shared
    /// The Scratch Note sheet slot shows the Still Open page instead (the widget's list link).
    @State private var scratchSheetShowsStillOpen = false
    @State private var showScratchNote = false
    @State private var appLock = AppLock.shared
    @State private var deepLinkEntryID: UUID? = nil
    #if os(macOS)
    @State private var macSelectedEntry: Entry? = nil
    @State private var macWriteID = UUID()
    @State private var macWriteInitialText = ""
    // Per window when macOS restores windows (UI pass 2026-10-24). By default macOS closes windows
    // on quit and restores none, so a window that wasn't restored starts from the last-used page,
    // sidebar and entry instead (MacLastPlace). The entry is kept by id and fetched on appear.
    @SceneStorage("mac.destination") private var macDestination: MacDestination = .write
    @SceneStorage("mac.sidebarVisible") private var macSidebarVisible = true
    @SceneStorage("mac.selectedEntryID") private var macSelectedEntryID = ""
    @SceneStorage("mac.sceneStarted") private var macSceneStarted = false
    #endif
    @State private var showWriteFromWidgetPrompt = false
    @State private var widgetPromptText: String = ""
    private let featureCardService = FeatureCardService.shared
    @AppStorage("mirrorAppearanceMode") private var appearanceMode: String = "system"

    // Auto mood check-in prompt: if the user hasn't logged a mood today and it's
    // past their preferred check-in time, surface the sheet on launch or the next
    // time the app comes to the foreground. `MoodCheckInShownDay` is stamped at the single
    // presentation site below (any path — auto, notification tap, manual button),
    // so the prompt fires at most once per day and a dismissed reminder isn't
    // re-nagged an hour later.
    @AppStorage("moodCheckInEnabled") private var moodCheckInEnabled: Bool = true
    @AppStorage("moodCheckInHour") private var moodCheckInHour: Int = 9
    @AppStorage("moodCheckInMinute") private var moodCheckInMinute: Int = 0

    private func applyColorScheme(_ mode: String) {
        #if os(macOS)
        switch mode {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":  NSApp.appearance = NSAppearance(named: .darkAqua)
        default:      NSApp.appearance = nil
        }
        #else
        let style: UIUserInterfaceStyle
        switch mode {
        case "light": style = .light
        case "dark":  style = .dark
        default:      style = .unspecified
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach { $0.overrideUserInterfaceStyle = style }
        }
        #endif
    }

    /// UI tests (Debug only): skips onboarding, the mood check-in, What's New and the rate prompt.
    /// A Release build ignores the flag, so a launch argument can't switch those off.
    private var isUITesting: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--uitesting")
        #else
        return false
        #endif
    }

    /// DEBUG `--showRatePrompt`; always false in a Release build.
    /// DEBUG `--testWhatsNew`: What's New opens under `--uitesting` too, so the device test copy
    /// (which needs `--uitesting`) can show it. Pair with `-mirror.whatsNew.lastSeenVersion 3.1.7`.
    private static var isWhatsNewTestLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--testWhatsNew")
        #else
        return false
        #endif
    }

    /// DEBUG `--testMoodCheckInPrompt`: the Mac opens the check-in by itself under `--uitesting`
    /// too, for the devmac captures (every Mac run passes `--uitesting`).
    private static var isMoodCheckInPromptTestLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--testMoodCheckInPrompt")
        #else
        return false
        #endif
    }

    private func presentMoodCheckInIfClear() {
        guard canPresentMoodCheckIn, !showRatePrompt else { return }
        moodCheckInPresenter.pending = false
        // Here and, through iCloud key-value storage, on the person's other devices.
        MoodCheckInShownDay.stamp(at: Date())
        showMoodCheckIn = true
    }

    /// Opens What's New now if the screen is clear, else as soon as it is.
    private func presentWhatsNewWhenClear() {
        guard featureCardService.shouldShowWhatsNew, !showWhatsNew else { return }
        if canPresentWhatsNew {
            whatsNewWaiting = false
            showWhatsNew = true
        } else {
            whatsNewWaiting = true
        }
    }

    private static var isRatePromptLaunch: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--showRatePrompt")
        #else
        return false
        #endif
    }

    /// Write, except DEBUG `--initialTab=entries`/`=insights`/`=write` (headless simulator screenshots,
    /// where a mirror:// link would stop at the system's open confirmation).
    private static var launchTab: Int {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--initialTab=entries") { return 0 }
        if ProcessInfo.processInfo.arguments.contains("--initialTab=insights") { return 2 }
        if ProcessInfo.processInfo.arguments.contains("--initialTab=write") { return 1 }
        #endif
        return 1
    }

    /// True when a DEBUG `--initialTab=` asked for a tab; onboarding's tab changes leave it alone.
    private static var hasLaunchTabOverride: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--initialTab=") }
        #else
        return false
        #endif
    }

    /// Set once the user taps Get started, cleared when they finish. A profile synced from iCloud
    /// (already onboarded on another device) used to close the flow on whatever screen it reached,
    /// skipping the mode choice and dropping a typed first entry; while this is set the flow stays
    /// up and everything gated on onboarding waits (owner, 2026-10-16). Not set at launch, so an
    /// existing user whose profile loads a moment late can't get stuck in onboarding.
    @State private var onboardingInProgress = false

    private var onboardingComplete: Bool {
        !onboardingInProgress && (UserProfile.canonical(in: profiles)?.onboardingComplete ?? false)
    }

    /// True only when the rate-us gate is wanted AND the screen is free to show
    /// it — SwiftUI silently drops a second concurrent `.sheet`. Evaluated every
    /// render, so `.onChange` below fires the moment a blocking sheet clears.
    /// The milestone flag is consumed only on a real presentation, so a session
    /// that never clears just defers to the next qualifying entry save.
    private var canPresentRatePrompt: Bool {
        ReviewRequestManager.canPresentPrompt(
            pending: reviewPromptCoordinator.isPending,
            alreadyShown: ReviewRequestManager.hasShownEntryMilestonePrompt,
            rootSheetUp: rootSheetUp,
            childSheetUp: moodCheckInPresenter.blockedByOtherSheet,
            onboardingComplete: onboardingComplete
        )
    }

    /// What's New only on a screen with no other root sheet up or waiting (a cold launch from the
    /// Scratch Note control or the check-in reminder opens that sheet first; presenting both
    /// fails and can leave a flag stuck). It isn't marked seen, so it shows on a later launch.
    private var canPresentWhatsNew: Bool {
        !rootSheetUp
            && !scratchNotePresenter.pending && !scratchNotePresenter.stillOpenPending && !moodCheckInPresenter.pending
            && !moodCheckInPresenter.blockedByOtherSheet
    }

    /// The page with the reflection is the one on screen. Each layout has its own selection: iOS
    /// 18's tabs and the iPad sidebar use `selectedSidebarItem`, iOS 17's tabs `selectedTab`, the
    /// Mac its destination. 3.1.13 read `selectedTab` alone, which a tap on the Insights tab never
    /// sets on iOS 18, so Entries kept offering a reflection already read.
    private var insightsIsOpen: Bool {
        #if os(macOS)
        return macDestination == .today
        #else
        return Self.usesAdaptiveTabs || sizeClass == .regular ? selectedSidebarItem == .insights : selectedTab == 2
        #endif
    }

    /// A sheet on the root view is up. SwiftUI shows one at a time and drops a second, so every
    /// root sheet waits for this to clear (the Prompt widget's Write sheet included, 3.1.10 review).
    private var rootSheetUp: Bool {
        showPaywall || showWhatsNew || showRatePrompt || showMoodCheckIn || showScratchNote || showWriteFromWidgetPrompt
    }

    /// The mood check-in sheet is triggered by tapping the daily reminder —
    /// present it once the screen is free of other modals. If it never clears
    /// in this session, `pending` simply carries to the next launch/tap.
    private var canPresentMoodCheckIn: Bool {
        moodCheckInPresenter.pending
            && !rootSheetUp
            && !moodCheckInPresenter.blockedByOtherSheet
            && onboardingComplete
    }

    /// The quick note into Scratch (Control Center button, Entries menu, Mac File menu), once the
    /// screen is free of other modals. Until then `pending` waits, like the mood check-in.
    private var canPresentScratchNote: Bool {
        (scratchNotePresenter.pending || scratchNotePresenter.stillOpenPending)
            && !rootSheetUp
            && !moodCheckInPresenter.blockedByOtherSheet
            && onboardingComplete
    }

    /// Runs on every foreground. Sets `MoodCheckInPresenter.pending` — which the
    /// existing modal-gated flow turns into a presentation — when the user is
    /// past their preferred time today and no mood (check-in or entry) is on the
    /// books for today yet.
    private func maybeAutoPromptMoodCheckIn() {
        #if os(macOS)
        // The Mac has its own trigger (MacMoodCheckInTrigger, on macLayout): at the check-in time
        // when MirrorNotes is in front, else on coming back, and never over typing in Write.
        return
        #else
        guard onboardingComplete, moodCheckInEnabled, !isUITesting, !moodCheckInPresenter.openedByLink else { return }
        // Don't race the What's New sheet: SwiftUI drops the second concurrent sheet.
        guard !featureCardService.shouldShowWhatsNew else { return }

        guard !moodCheckInPresenter.pending, !showMoodCheckIn,
              MoodCheckInPrompt.isDue(now: Date(), hour: moodCheckInHour, minute: moodCheckInMinute,
                                      shownToday: MoodCheckInShownDay.isShownToday()) else { return }

        Task { @MainActor in
            // Let the legacy check-in migration (its own Task in mirrorApp's
            // `.active` block) land first, so a check-in imported for today isn't missed.
            try? await Task.sleep(for: .seconds(2))
            // Another device may have shown it meanwhile (isShownToday pulls iCloud's mark).
            let now = Date()
            // A widget or control link can land after the scene went active.
            guard !moodCheckInPresenter.pending, !showMoodCheckIn, !moodCheckInPresenter.openedByLink,
                  MoodCheckInPrompt.isDue(now: now, hour: moodCheckInHour, minute: moodCheckInMinute,
                                          shownToday: MoodCheckInShownDay.isShownToday(now: now)),
                  !MoodCheckInPrompt.hasMoodToday(context: modelContext, now: now) else { return }
            moodCheckInPresenter.pending = true
        }
        #endif
    }

    var body: some View {
        Group {
            #if os(macOS)
            macLayout
            #else
            if #available(iOS 18.0, *) {
                adaptiveTabLayout
            } else if sizeClass == .regular {
                ipadLayout
            } else {
                phoneLayout
            }
            #endif
        }
        // Undo after a delete (it goes to Recently Deleted without asking first).
        .modifier(TrashUndoToast())
        // "Your journal is deleted from iCloud too." when a Delete Everything finishes later.
        .modifier(CloudWipeDoneToast())
        #if os(iOS)
        .onAppear {
            MirrorNavigationAppearance.apply()
            // Sentinel was retired in 3.1.8: remember whether this device had it on, so What's New
            // explains the change only to those people.
            if profiles.contains(where: \.hadChosenSentinel),
               !UserDefaults.standard.bool(forKey: DeviceFeature.usedSentinelKey) {
                UserDefaults.standard.set(true, forKey: DeviceFeature.usedSentinelKey)
                // Sentinel forced Appearance to Dark, and leaving it set it back to System (a
                // handler removed in 3.1.10, which couldn't fire any more). Once, on the first launch
                // that finds Sentinel retired, so Paper & Ink opens as the person's system does.
                if appearanceMode == "dark" {
                    appearanceMode = "system"
                    applyColorScheme(appearanceMode)
                }
            }
        }
        #endif
        // App Lock: the real cover is a window of its own (iOS) or one over every window (Mac),
        // which also covers sheets. This one only guarantees the first frame never shows the journal.
        .overlay {
            if appLock.hidesContent {
                AppLockScreen(interactive: false)
            }
        }
        #if os(iOS)
        .background(AppLockWindowInstaller())
        #endif
        .onAppear {
            PerfSignpost.endLaunchIfNeeded()
            applyColorScheme(appearanceMode)
        }
        .onChange(of: appearanceMode) { _, new in applyColorScheme(new) }
        .fullScreenCover(isPresented: .constant(!onboardingComplete && !isUITesting)) {
            OnboardingFlow(
                onBegin: { onboardingInProgress = true },
                onFinish: { onboardingInProgress = false }
            )
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(initialTier: paywallTier)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorShowFirstReflectionPaywall)) { _ in
            guard !rootSheetUp, FirstReflectionPaywall.takeRequest() else { return }
            paywallTier = .core
            showPaywall = true
        }
        .sheet(isPresented: $showWhatsNew) {
            WhatsNewSheet(mode: .whatsNew)
        }
        #if os(iOS)
        // Write focuses its editor on launch, and these sheets open over it a moment later: put the
        // keyboard away so it doesn't sit on top of the sheet (2026-10-09).
        .onChange(of: showWhatsNew || showMoodCheckIn || showRatePrompt || showPaywall || showScratchNote) { _, covered in
            if covered {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        #endif
        .sheet(isPresented: $showRatePrompt) {
            // Neither UI tests nor the DEBUG --showRatePrompt launch may spend the real prompt.
            RateUsPromptSheet(consumesMilestone: !isUITesting && !Self.isRatePromptLaunch)
        }
        .sheet(isPresented: $showScratchNote) {
            if scratchSheetShowsStillOpen {
                LibrarySheet(page: .stillOpen)
                    // Tapping an item's words: close this sheet and open its entry in Entries.
                    .onReceive(NotificationCenter.default.publisher(for: .mirrorOpenEntryFromLibrary)) { note in
                        showScratchNote = false
                        if let id = note.object as? UUID { openEntryFromStillOpen(id) }
                    }
            } else {
                ScratchNoteSheet()
            }
        }
        .onChange(of: canPresentScratchNote, initial: true) { _, canPresent in
            // Re-read `pending`: with two Mac windows open, the first one to see it takes it.
            guard canPresent, scratchNotePresenter.pending || scratchNotePresenter.stillOpenPending else { return }
            scratchSheetShowsStillOpen = !scratchNotePresenter.pending
            if scratchNotePresenter.pending { scratchNotePresenter.pending = false } else { scratchNotePresenter.stillOpenPending = false }
            showScratchNote = true
        }
        .sheet(isPresented: $showMoodCheckIn) {
            MoodCheckInView()
        }
        .sheet(isPresented: $showWriteFromWidgetPrompt) {
            NavigationStack {
                WriteView(autoFocus: true, initialText: widgetPromptText) {
                    showWriteFromWidgetPrompt = false
                }
            }
        }
        .onChange(of: canPresentRatePrompt) { _, canPresent in
            // UI tests and synthetic runs must not consume the once-per-install prompt.
            guard canPresent, !isUITesting else { return }
            reviewPromptCoordinator.isPending = false
            // The once-per-install flag is set by the sheet when it appears (A17).
            showRatePrompt = true
        }
        .onChange(of: canPresentMoodCheckIn, initial: true) { _, canPresent in
            // `initial: true` covers the cold-launch-from-notification case
            // where `pending` was already set (by the delegate, in app init)
            // before this view's first render. If a same-tick race with the
            // rate sheet swallows this presentation, the daily reminder repeats
            // — the next tap re-sets `pending`.
            guard canPresent, !showRatePrompt else { return }
            // Right after another sheet closed, let it finish going away first, as What's New
            // does: two at once drops one, and the day would be marked shown for a sheet never seen.
            let settle = 0.6 - Date().timeIntervalSince(rootSheetClosedAt)
            guard settle > 0 else { presentMoodCheckInIfClear(); return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(settle))
                presentMoodCheckInIfClear()
            }
        }
        .onChange(of: rootSheetUp) { _, up in
            if !up { rootSheetClosedAt = Date() }
        }
        .onChange(of: scenePhase) { _, phase in
            #if os(iOS)
            if phase == .background { moodCheckInPresenter.openedByLink = false }
            #endif
            guard phase == .active else { return }
            MoodCheckInShownDay.sync()
            maybeAutoPromptMoodCheckIn()
        }
        // A profile that synced in beside one this device's onboarding made (UserProfile.mergeDuplicates).
        .onChange(of: profiles.count, initial: true) { _, _ in
            UserProfile.mergeDuplicates(in: modelContext)
        }
        .onChange(of: sizeClass) { _, newClass in
            // iOS 18+ keeps one TabView across size classes, with the same tabs in each.
            if Self.usesAdaptiveTabs { return }
            if newClass == .regular {
                switch selectedTab {
                case 0: selectedSidebarItem = .entries
                case 2: selectedSidebarItem = .insights
                default: selectedSidebarItem = .write
                }
            } else {
                switch selectedSidebarItem {
                case .entries:  selectedTab = 0
                case .insights: selectedTab = 2
                case .settings: selectedTab = 1
                default:        selectedTab = 1
                }
            }
        }
        .onChange(of: onboardingComplete) { _, complete in
            if complete {
                selectedTab = Self.hasLaunchTabOverride ? Self.launchTab : 1
                selectedSidebarItem = .write
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    presentWhatsNewWhenClear()
                }
            }
        }
        .onAppear {
            // Another device's "shown today" mark: listen from launch, not only from the first
            // scene-phase change.
            MoodCheckInShownDay.sync()
            // A fresh launch after the check-in time asks too (owner, 2026-12-07): a cold launch
            // doesn't always deliver a scene-phase change. Same rules; the 2 s re-check inside
            // stops a second sheet when the scene's `.active` also fires.
            maybeAutoPromptMoodCheckIn()
            if !onboardingComplete && !Self.hasLaunchTabOverride {
                selectedTab = 0
                selectedSidebarItem = .entries
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--showMoodCheckIn") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    showMoodCheckIn = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--showScratchNote") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    showScratchNote = true
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--showRatePrompt") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    showRatePrompt = true
                }
            }
            #endif
            if onboardingComplete && (!isUITesting || Self.isWhatsNewTestLaunch) && featureCardService.shouldShowWhatsNew {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    presentWhatsNewWhenClear()
                }
            }
        }
        // A What's New that waited for another sheet opens once that sheet is gone.
        .onChange(of: canPresentWhatsNew) { _, clear in
            guard clear, whatsNewWaiting else { return }
            Task { @MainActor in
                // Let the closing sheet finish its animation first: two at once drops one.
                try? await Task.sleep(nanoseconds: 600_000_000)
                if whatsNewWaiting { presentWhatsNewWhenClear() }
            }
        }
        // Drafts > Continue writing: the Write editor takes the draft (SavedDraftStore).
        .onReceive(NotificationCenter.default.publisher(for: .mirrorResumeSavedDraft)) { _ in
            selectedTab = 1
            selectedSidebarItem = .write
            #if os(macOS)
            // A prompt-seeded editor never takes drafts; a plain one does.
            if !macWriteInitialText.isEmpty {
                macWriteInitialText = ""
                macWriteID = UUID()
            }
            macDestination = .write
            #endif
        }
        .onOpenURL { openMirrorURL($0) }
        // The small Still Open widget's "+" and the controls (`OpenMirrorLinkIntent`): running, or a cold launch.
        .onReceive(NotificationCenter.default.publisher(for: MirrorOpenRequest.notification)) { _ in
            if let url = MirrorOpenRequest.take() { openMirrorURL(url) }
        }
        .onAppear {
            if let url = MirrorOpenRequest.take() { openMirrorURL(url) }
        }
        // Entries' first-reflection card: Insights without going through a link (no `openedByLink`).
        .onReceive(NotificationCenter.default.publisher(for: .mirrorShowInsightsTab)) { _ in
            selectedTab = 2
            selectedSidebarItem = .insights
            #if os(macOS)
            // The Mac shows the reflection on Today; the sidebar selection may already say Insights.
            macDestination = .today
            #endif
        }
        // Read on Insights: Entries' "Your first reflection" card stops showing. Only while the
        // tab is open, so a reflection that lands behind another tab still gets the card.
        .onChange(of: insightsIsOpen && insightViewModel.showsReflection, initial: true) { _, seen in
            if seen { FirstReflectionProgress.markReadySeen() }
        }
    }

    /// A `mirror://` link: widgets, controls, notifications.
    private func openMirrorURL(_ url: URL) {
        guard url.scheme == "mirror" else { return }
        // Opened for something: no check-in by itself over it this visit (owner, 2026-12-07).
        moodCheckInPresenter.openedByLink = true
        #if os(macOS)
        if macHandleWidgetURL(url) { return }
        #endif
        switch url.host {
        case "write":
            if let indexString = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "promptIndex" })?.value,
               let index = Int(indexString), WritingPrompts.all.indices.contains(index) {
                widgetPromptText = WritingPrompts.all[index]
                showWriteFromWidgetPrompt = true
            } else {
                selectedTab = 1
                selectedSidebarItem = .write
            }
        case "entries":
            selectedTab = 0
            selectedSidebarItem = .entries
        case "mood-checkin":
            // The Log Mood control; presents once the screen is free (canPresentMoodCheckIn).
            moodCheckInPresenter.pending = true
        case "scratch-note":
            // The Scratch Note control and the Still Open widget's buttons (`?start=`); presents
            // once the screen is free (canPresentScratchNote).
            scratchNotePresenter.start = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "start" })?.value.flatMap(ScratchNoteStart.init(rawValue:))
            scratchNotePresenter.pending = true
        case "still-open":
            // The Still Open widget; in the Scratch Note's sheet slot, so it waits the same way.
            scratchNotePresenter.stillOpenPending = true
        case "insights", "nudge":
            selectedTab = 2
            selectedSidebarItem = .insights
        case "monthly-report", "mood-timeline":
            // iPhone/iPad (the Mac handled these above): open Insights, then the page (audit M5).
            InsightLink.shared.pending = url.host == "monthly-report" ? .monthlyReport : .moodTimeline
            selectedTab = 2
            selectedSidebarItem = .insights
        case "upgrade":
            // `?tier=deep` from a Deep-locked widget (Monthly Report); a Core subscriber is only
            // ever offered Deep (audit M1).
            let asksDeep = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "tier" }?.value == "deep"
            paywallTier = asksDeep || SubscriptionService.shared.tier == .core ? .deep : .core
            showPaywall = true
        case "entry":
            if let idString = url.pathComponents.dropFirst().first,
               let uuid = UUID(uuidString: idString) {
                deepLinkEntryID = uuid
                selectedTab = 0
                selectedSidebarItem = .entries
            }
        default:
            break
        }
    }

    /// An item's words tapped on the Still Open page opened from the widget: the entry, in Entries.
    private func openEntryFromStillOpen(_ id: UUID) {
        #if os(macOS)
        NotificationCenter.default.post(name: .mirrorMacOpenEntry, object: nil, userInfo: ["id": id])
        #else
        // After the sheet has gone, or the push is dropped under it.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            deepLinkEntryID = id
            selectedTab = 0
            selectedSidebarItem = .entries
        }
        #endif
    }

    // MARK: - One TabView for every size class (iOS 18+)

    static var usesAdaptiveTabs: Bool {
        #if os(iOS)
        if #available(iOS 18.0, *) { return true }
        #endif
        return false
    }

    #if os(iOS)
    /// The same tabs in every size class: a tab bar when compact, a top tab bar on iPad (sidebar
    /// on request), and the vertical bar beside the status bar on iPhone Duo. Folding or unfolding a Duo changes
    /// the size class but keeps these views, so the editor keeps its focus and undo history.
    /// (The iOS 17 path swapped `phoneLayout` and `ipadLayout`, rebuilding every screen.)
    /// No size-class branch may wrap a tab's content, or that rebuild comes back.
    @available(iOS 18.0, *)
    private var adaptiveTabLayout: some View {
        let selection = Binding<AppSidebarItem>(
            get: { selectedSidebarItem ?? .write },
            set: {
                if $0 == .entries && selectedSidebarItem == .entries { entriesScrollToTopID = UUID() }
                selectedSidebarItem = $0
            }
        )
        return TabView(selection: selection) {
            Tab("Entries", systemImage: "book.closed", value: AppSidebarItem.entries) {
                // List and reader side by side where there's room; compact keeps the pushed reader.
                EntriesSplitView(navResetID: entriesNavResetID, scrollToTopID: entriesScrollToTopID, deepLinkEntryID: $deepLinkEntryID)
            }
            Tab("Write", systemImage: "square.and.pencil", value: AppSidebarItem.write) {
                WriteTabView(onSave: {
                    selectedSidebarItem = .entries
                    entriesNavResetID = UUID()
                })
            }
            Tab("Insights", systemImage: "sparkles", value: AppSidebarItem.insights) {
                InsightView(viewModel: insightViewModel)
            }
            // No Settings tab (owner, 2026-10-16; it was one where there's room since
            // 2026-10-11): every width reaches Settings from the Insights toolbar.
        }
        // The default placement: iPad opens with the tabs as a top bar and its sidebar button
        // switches (iOS remembers the choice). Forcing .sidebar slid the sidebar over the content
        // on every upright launch (owner, 2026-10-11). The Duo uses its vertical bar either way.
        .tabViewStyle(.sidebarAdaptable)
        .toolbarBackground(MirrorTheme.inkMid, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .tint(MirrorTheme.primary)
    }
    #endif

    // MARK: - iPhone layout (TabView), iOS 17

    private var phoneLayout: some View {
        let selection = Binding<Int>(
            get: { selectedTab },
            set: {
                if $0 == 0 && selectedTab == 0 { entriesScrollToTopID = UUID() }
                selectedTab = $0
            }
        )
        return TabView(selection: selection) {
            EntriesTabView(navResetID: entriesNavResetID, scrollToTopID: entriesScrollToTopID, deepLinkEntryID: $deepLinkEntryID)
                .tabItem { Label("Entries", systemImage: "book.closed") }
                .tag(0)

            WriteTabView(onSave: {
                selectedTab = 0
                entriesNavResetID = UUID()
            })
            .tabItem { Label("Write", systemImage: "square.and.pencil") }
            .tag(1)

            InsightView(viewModel: insightViewModel)
                .tabItem { Label("Insights", systemImage: "sparkles") }
                .tag(2)
        }
        #if os(iOS)
        .toolbarBackground(MirrorTheme.inkMid, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        #endif
        .tint(MirrorTheme.primary)
    }

    // MARK: - Mac layout (sidebar + detail, list and reader side by side for Entries)

    #if os(macOS)
    /// Widget and deep links on Mac. True when handled here; the rest follow the shared routing.
    private func macHandleWidgetURL(_ url: URL) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        switch url.host {
        case "write":
            // A prompt tile seeds a new entry in the main window (no sheet on Mac).
            if let indexString = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "promptIndex" })?.value,
               let index = Int(indexString), WritingPrompts.all.indices.contains(index) {
                macWriteInitialText = WritingPrompts.all[index] + "\n\n"
                macWriteID = UUID()
                macDestination = .write
                return true
            }
            // Straight to the page: going through `selectedSidebarItem` did nothing when it already
            // held that value (Quick Write, the mood alert's Write now; audit M11).
            macDestination = .write
            return true
        case "entries":
            macDestination = .entries
            return true
        case "insights", "nudge":
            macDestination = .today
            return true
        case "entry":
            guard let idString = url.pathComponents.dropFirst().first, let id = UUID(uuidString: idString) else { return true }
            NotificationCenter.default.post(name: .mirrorMacOpenEntry, object: nil, userInfo: ["id": id])
            return true
        case "monthly-report":
            macDestination = .report
            return true
        case "mood-timeline":
            macDestination = .mood
            return true
        default:
            return false
        }
    }

    private var macLayout: some View {
        MacRootView(selection: $macDestination, sidebarVisible: $macSidebarVisible) {
            macDetailView
        }
        .frame(minWidth: 980, minHeight: 600)
        // The title bar is hidden, but the Window menu and Mission Control still show the title.
        .navigationTitle(macDestination.windowTitle)
        .onChange(of: selectedSidebarItem) { _, item in
            // Widget and URL deep links still set the shared selection.
            switch item {
            case .entries: macDestination = .entries
            case .write: macDestination = .write
            case .insights: macDestination = .today
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacNavigate)) { note in
            if let raw = note.userInfo?["destination"] as? String, let destination = MacDestination(rawValue: raw) {
                macDestination = destination
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacNewEntry)) { _ in
            macWriteInitialText = ""
            macWriteID = UUID()
            macDestination = .write
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacNewEntrySeeded)) { note in
            macWriteInitialText = note.userInfo?["text"] as? String ?? ""
            macWriteID = UUID()
            macDestination = .write
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacOpenEntry)) { note in
            // Set the selection here: the Entries view may not exist yet, and a binding that is
            // already set when a view appears never fires its onChange.
            if let id = note.userInfo?["id"] as? UUID {
                var descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                if let entry = try? modelContext.fetch(descriptor).first {
                    macDestination = .entries
                    macSelectedEntry = entry
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacToggleSidebar)) { _ in
            macSidebarVisible.toggle()
        }
        .modifier(MacMoodCheckInTrigger(
            destination: macDestination,
            // A UI-test run never shows What's New, so a test launch doesn't wait for it.
            ready: onboardingComplete && (isUITesting
                ? Self.isMoodCheckInPromptTestLaunch
                : !featureCardService.shouldShowWhatsNew)))
        .modifier(MacPlaceMemory(destination: $macDestination, sidebarVisible: $macSidebarVisible,
                                 entryID: $macSelectedEntryID, sceneStarted: $macSceneStarted,
                                 selectedEntry: $macSelectedEntry))
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacDebugSelectFirstEntry)) { _ in
            var descriptor = FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            descriptor.fetchLimit = 1
            macSelectedEntry = try? modelContext.fetch(descriptor).first
        }
        .task {
            if MacSnapshot.isRequested { await MacSnapshot.run(context: modelContext) }
        }
        #endif
    }

    @ViewBuilder
    private var macDetailView: some View {
        switch macDestination {
        case .entries:
            HSplitView {
                EntriesTabView(navResetID: entriesNavResetID, deepLinkEntryID: $deepLinkEntryID, macSelection: $macSelectedEntry)
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 420, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .top)
                Group {
                    if let macSelectedEntry {
                        NavigationStack {
                            EntryDetailView(entry: macSelectedEntry) {
                                self.macSelectedEntry = nil
                            }
                        }
                        .ignoresSafeArea(.container, edges: .top)
                        .id(macSelectedEntry.id)
                        // An entry deleted elsewhere (sync, another window) closes the reader and editor.
                        .background(MacSelectionGuard(entryID: macSelectedEntry.id) { self.macSelectedEntry = nil })
                    } else {
                        ContentUnavailableView("Select an entry", systemImage: "book.closed")
                    }
                }
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
            // Without this the split view sizes itself to its content and floats in the middle.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .write:
            WriteTabView(initialText: macWriteInitialText, onSave: {
                // A prompt's entry is saved: Write's next visit is the main editor again, with
                // its own stored draft, not the prompt once more (audit W2).
                macWriteInitialText = ""
                macDestination = .entries
                entriesNavResetID = UUID()
            })
            .id(macWriteID)
        case .today:
            InsightView(viewModel: insightViewModel, macPage: .today)
        case .digest:
            InsightView(viewModel: insightViewModel, macPage: .digest)
        case .report:
            NavigationStack { MonthlyReportView(viewModel: insightViewModel) }
        case .mood:
            NavigationStack { MoodTimelineView() }
        case .patterns:
            NavigationStack { PatternsView() }
        case .review:
            NavigationStack { ReviewView() }
        case .ask:
            NavigationStack { AskView(viewModel: insightViewModel) }
        case .brain:
            NavigationStack { BrainView(viewModel: insightViewModel) }
        }
    }
    #endif

    // MARK: - iPad layout (NavigationSplitView)

    private var ipadLayout: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            // Settings opens from the Insights toolbar, as on iPhone (owner, 2026-10-16).
            List(AppSidebarItem.allCases.filter { $0 != .settings }, id: \.self, selection: $selectedSidebarItem) { item in
                Label(item.title, systemImage: item.icon)
            }
            .navigationTitle("MirrorNotes")
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            ipadDetailView
        }
    }

    @ViewBuilder
    private var ipadDetailView: some View {
        switch selectedSidebarItem ?? .write {
        case .entries:
            EntriesTabView(navResetID: entriesNavResetID, deepLinkEntryID: $deepLinkEntryID)
        case .write:
            WriteTabView(onSave: {
                selectedSidebarItem = .entries
                entriesNavResetID = UUID()
            })
        case .insights:
            InsightView(viewModel: insightViewModel)
        case .settings:
            SettingsView()
        }
    }
}

// Write tab wraps WriteView in a NavigationStack for its toolbar + sheets.
private struct WriteTabView: View {
    var initialText: String = ""
    var onSave: (() -> Void)? = nil

    var body: some View {
        #if os(macOS)
        // The Mac Write screen draws its own toolbar, so it needs no navigation bar.
        WriteView(autoFocus: true, initialText: initialText) {
            onSave?()
        }
        #else
        NavigationStack {
            WriteView(autoFocus: true) {
                onSave?()
            }
        }
        #endif
    }
}


#if os(macOS)
/// Keeps a Mac window's page, sidebar and entry: in the scene's own storage, and as the app's last
/// place for windows macOS didn't restore.
private struct MacPlaceMemory: ViewModifier {
    @Binding var destination: MacDestination
    @Binding var sidebarVisible: Bool
    @Binding var entryID: String
    @Binding var sceneStarted: Bool
    @Binding var selectedEntry: Entry?
    @Environment(\.modelContext) private var modelContext

    func body(content: Content) -> some View {
        content
            .onChange(of: selectedEntry?.id) { _, id in
                entryID = id?.uuidString ?? ""
                MacLastPlace.entryID = entryID
            }
            .onChange(of: destination) { _, value in MacLastPlace.destination = value.rawValue }
            .onChange(of: sidebarVisible) { _, value in MacLastPlace.sidebarVisible = value }
            .onAppear(perform: restore)
    }

    private func restore() {
        if !sceneStarted {
            sceneStarted = true
            if let raw = MacLastPlace.destination, let value = MacDestination(rawValue: raw) { destination = value }
            sidebarVisible = MacLastPlace.sidebarVisible
            entryID = MacLastPlace.entryID
        }
        guard selectedEntry == nil, let id = UUID(uuidString: entryID) else { return }
        var descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        selectedEntry = try? modelContext.fetch(descriptor).first
    }
}

/// The page, sidebar state and entry the Mac app was last on, for a window macOS didn't restore.
enum MacLastPlace {
    private static let defaults = UserDefaults.standard

    static var destination: String? {
        get { defaults.string(forKey: "mac.last.destination") }
        set { defaults.set(newValue, forKey: "mac.last.destination") }
    }

    static var sidebarVisible: Bool {
        get { defaults.object(forKey: "mac.last.sidebarVisible") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "mac.last.sidebarVisible") }
    }

    static var entryID: String {
        get { defaults.string(forKey: "mac.last.entryID") ?? "" }
        set { defaults.set(newValue, forKey: "mac.last.entryID") }
    }
}
#endif
