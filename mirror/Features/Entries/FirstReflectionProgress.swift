import SwiftUI
import SwiftData

extension Notification.Name {
    /// Entries' first-reflection card asks ContentView for the Insights tab.
    static let mirrorShowInsightsTab = Notification.Name("mirror.showInsightsTab")
}

/// The first days on the Entries list (3.1.13, owner 2026-12-17): after a save the user lands on
/// Entries, so the way to the first reflection is shown there: how many entries are still needed,
/// the one-time model download on a device without Apple Intelligence (offered, never started by
/// itself), and the reflection once it is made. Insights keeps its own cards; this only repeats
/// them where people are.
enum FirstReflectionProgress {
    /// Entries at or under this count consider the card; a longer journal never pays for it.
    static let entryCountLimit = 10
    /// The ready card shows for a first reflection made in the last 3 days, until it's opened.
    static let readyWindow: TimeInterval = 3 * 24 * 60 * 60
    static let readySeenKey = "firstReflectionReadySeen"
    static let downloadLaterKey = "firstReflectionDownloadLater"

    enum Stage: Equatable {
        /// 1 or 2 more readable entries needed; `offersDownload` when the model is missing.
        case needsEntries(remaining: Int, offersDownload: Bool)
        /// Three entries are in but the reflection waits for the model download.
        case waitingForModel
        /// The first real reflection exists and hasn't been opened.
        case ready
    }

    /// nil: nothing to show.
    static func stage(entryCount: Int, readableCount: Int, realReflectionDates: [Date], modelNeeded: Bool,
                      downloadLater: Bool, downloadActive: Bool, readySeen: Bool, now: Date) -> Stage? {
        guard entryCount > 0, entryCount <= entryCountLimit else { return nil }
        if let first = realReflectionDates.min() {
            guard !readySeen, now.timeIntervalSince(first) < readyWindow else { return nil }
            return .ready
        }
        if readableCount < 3 {
            return .needsEntries(remaining: 3 - readableCount, offersDownload: modelNeeded && (!downloadLater || downloadActive))
        }
        return modelNeeded ? .waitingForModel : nil
    }

    static func markReadySeen() {
        UserDefaults.standard.set(true, forKey: readySeenKey)
    }
}

/// The card's row in Entries' List, or nothing. Owns the Insight query so Entries itself doesn't
/// re-render on insight changes; only built for a short journal (`entryCountLimit`).
struct FirstReflectionProgressSection: View {
    let entries: [Entry]
    let topInset: CGFloat
    /// iPhone/iPad's List wants a Section row; the Mac's column takes the card alone.
    var inList = true
    /// An entry is open beside the list (iPad, an opened iPhone Duo, the Mac): someone is reading
    /// it, so the paywall waits until it is closed. On iPhone the reader covers this card instead.
    var readerOpen = false

    @Query private var insights: [Insight]
    @Query private var collections: [JournalCollection]
    @State private var scope = InsightEntriesMemo()
    @AppStorage(FirstReflectionProgress.readySeenKey) private var readySeen = false
    @AppStorage(FirstReflectionProgress.downloadLaterKey) private var downloadLater = false
    @AppStorage(FirstReflectionPaywall.shownKey) private var paywallShown = false
    @State private var manager = ModelDownloadManager.shared

    private var realReflections: [Insight] {
        insights.filter { $0.type == .dailyNudge && !InsightService.isUngroundedFallback($0.content) }
    }

    /// The same model check as Insights' reflection card: Foundation Models alone isn't enough for
    /// a language it can't do (Russian), which needs Gemma.
    private func modelNeeded(_ scoped: [Entry]) -> Bool {
        guard LocalLLMService.isModelAvailable else { return true }
        return !LocalLLMService.isGemmaModelAvailable && InsightService.nudgeNeedsGemma(entries: scoped)
    }

    private func stage(_ realReflections: [Insight]) -> FirstReflectionProgress.Stage? {
        // Kept-out collections (Scratch) never feed a reflection, so they don't count here either.
        let scoped = scope.entries(entries, collections: collections)
        let readable = scoped.lazy.filter(InsightService.hasReadableContext).prefix(3).count
        let active = ModelDownloadStage(manager.state) == .active || ModelDownloadStage(manager.state) == .failed
        let needsModel = realReflections.isEmpty && readable > 0 ? modelNeeded(scoped) : false
        return FirstReflectionProgress.stage(
            entryCount: entries.count, readableCount: readable, realReflectionDates: realReflections.map(\.generatedAt),
            modelNeeded: needsModel, downloadLater: downloadLater,
            downloadActive: active, readySeen: readySeen, now: Date())
    }

    private func paywallIsDue(_ stage: FirstReflectionProgress.Stage) -> Bool {
        !readerOpen && FirstReflectionPaywall.isDue(reflectionShown: stage == .ready, alreadyShown: paywallShown,
                                                    isSubscribed: SubscriptionService.shared.isSubscribed)
    }

    var body: some View {
        let reflections = realReflections
        if let stage = stage(reflections) {
            let card = FirstReflectionProgressCard(
                stage: stage,
                reflectionText: stage == .ready ? reflections.min(by: { $0.generatedAt < $1.generatedAt })?.content : nil,
                downloadState: manager.state,
                onLater: { downloadLater = true })
                // The reflection can be read right here, so the paywall that follows it can't wait
                // for Insights to be opened. Cancelled when the card leaves the screen ("Read it"
                // goes to Insights, which shows the paywall itself) or an entry opens beside it.
                .task(id: paywallIsDue(stage)) {
                    guard paywallIsDue(stage) else { return }
                    await FirstReflectionPaywall.present(
                        after: FirstReflectionPaywall.entriesDelay,
                        show: FirstReflectionPaywall.requestFromRoot, withdraw: FirstReflectionPaywall.withdrawRequest)
                }
            if inList {
                Section {
                    card
                        .listRowInsets(EdgeInsets(top: topInset, leading: 16, bottom: 8, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            } else {
                card
            }
        }
    }
}

struct FirstReflectionProgressCard: View {
    let stage: FirstReflectionProgress.Stage
    /// The first reflection's stored words, for the ready card.
    var reflectionText: String? = nil
    let downloadState: ModelDownloadState
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch stage {
            case .needsEntries(let remaining, let offersDownload):
                progressDots(done: 3 - remaining)
                Text(remaining == 1 ? "1 more entry until your first reflection" : "\(remaining) more entries until your first reflection")
                    .scaledFont(16, weight: .semibold, design: .default)
                    .foregroundStyle(MirrorTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if offersDownload {
                    downloadPart(showsLater: true)
                } else {
                    Text("It quotes something you wrote, word for word.")
                        .scaledFont(14)
                        .foregroundStyle(MirrorTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .waitingForModel:
                progressDots(done: 3)
                Text("Your first reflection is waiting for the download")
                    .scaledFont(16, weight: .semibold, design: .default)
                    .foregroundStyle(MirrorTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                downloadPart(showsLater: false)
            case .ready:
                Text("YOUR FIRST REFLECTION")
                    .scaledFont(12, weight: .semibold, design: .default)
                    .kerning(0.8)
                    .foregroundStyle(MirrorTheme.primary)
                if let reflectionText, !reflectionText.isEmpty {
                    Text(reflectionText)
                        .readingFont(size: 17)
                        .foregroundStyle(MirrorTheme.textPrimary)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("It's ready on Insights, made from what you wrote.")
                        .readingFont(size: 17)
                        .foregroundStyle(MirrorTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    FirstReflectionProgress.markReadySeen()
                    NotificationCenter.default.post(name: .mirrorShowInsightsTab, object: nil)
                } label: {
                    Text("Read it")
                        .scaledFont(15, weight: .semibold, design: .default)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(MirrorTheme.primary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .inkSurface(cornerRadius: 18)
        .accessibilityElement(children: .contain)
    }

    private func progressDots(done: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(index < done ? MirrorTheme.primary : MirrorTheme.inkBorder)
                    .frame(width: 22, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("\(done) of 3 entries written"))
    }

    @ViewBuilder
    private func downloadPart(showsLater: Bool) -> some View {
        Text("Reflections are made on this device, never on a server. They need a one-time download, best on Wi-Fi.")
            .scaledFont(14)
            .foregroundStyle(MirrorTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        ModelDownloadStateControl()
        if showsLater, ModelDownloadStage(downloadState) == .notStarted {
            Button("Later", action: onLater)
                .scaledFont(14, weight: .medium, design: .default)
                .foregroundStyle(MirrorTheme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .buttonStyle(.plain)
        }
    }
}
