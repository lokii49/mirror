import SwiftUI
import RevenueCat
import StoreKit
import SwiftData

struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    /// At accessibility sizes the pinned bar (button, cancel line, four links) took about half
    /// the screen; there only the button stays pinned and the rest ends the scroll (UI 1).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var subscriptionService = SubscriptionService.shared
    @State private var selectedTier: PaywallTier
    @State private var selectedProductID = ""
    @State private var showRedeemCode = false

    init(initialTier: PaywallTier = .core) {
        _selectedTier = State(initialValue: initialTier)
    }

    enum PaywallTier: String, CaseIterable {
        case core = "Core"
        case deep = "Deep"

        var displayName: LocalizedStringKey {
            switch self {
            case .core: return "Core"
            case .deep: return "Deep"
            }
        }

        var subscriptionTier: SubscriptionTier { self == .core ? .core : .deep }
    }

    private struct Feature: Identifiable {
        let icon: String
        let title: LocalizedStringKey
        let detail: LocalizedStringKey?
        let color: Color
        var id: String { icon }
    }

    private var accent: Color { MirrorTheme.primary }

    private var currentPackages: [Package] {
        selectedTier == .core ? subscriptionService.corePackages : subscriptionService.deepPackages
    }

    private var selectedPackage: Package? {
        currentPackages.first { $0.storeProduct.productIdentifier == selectedProductID }
    }

    private var defaultProductID: String {
        currentPackages.first(where: { Self.isYearly($0) })?.storeProduct.productIdentifier
            ?? currentPackages.first?.storeProduct.productIdentifier
            ?? ""
    }

    /// The trial is promised only where this Apple ID can still use it (one per subscription group).
    private var showsTrial: Bool {
        if let selectedPackage { return subscriptionService.isTrialEligible(selectedPackage) }
        return currentPackages.contains { subscriptionService.isTrialEligible($0) }
    }

    /// The badge's trial length, from the store's own offer; nil (no badge) when it isn't known.
    private var trialLength: String? {
        guard showsTrial else { return nil }
        if let selectedPackage { return Self.freeTrialLength(selectedPackage) }
        return currentPackages.lazy
            .filter { subscriptionService.isTrialEligible($0) }
            .compactMap { Self.freeTrialLength($0) }
            .first
    }

    /// "7 days", "1 week": the introductory offer's period in the app's language, only when that
    /// offer is a free trial (a paid intro price is not a trial).
    static func freeTrialLength(_ package: Package) -> String? {
        guard let offer = package.storeProduct.introductoryDiscount, offer.paymentMode == .freeTrial else { return nil }
        let period = offer.subscriptionPeriod
        guard period.value > 0 else { return nil }
        var components = DateComponents()
        let unit: NSCalendar.Unit
        switch period.unit {
        case .day: components.day = period.value; unit = .day
        case .week: components.weekOfMonth = period.value; unit = .weekOfMonth
        case .month: components.month = period.value; unit = .month
        case .year: components.year = period.value; unit = .year
        @unknown default: return nil
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [unit]
        formatter.maximumUnitCount = 1
        // The app's language, not the device region's, so the length matches the sentence around it.
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        formatter.calendar = calendar
        return formatter.string(from: components)
    }

    /// Yearly vs twelve months, from the store's own prices in the user's currency.
    static func yearlySavingsPercent(in packages: [Package]) -> Int? {
        guard let monthly = packages.first(where: { !isYearly($0) })?.storeProduct.price,
              let yearly = packages.first(where: { isYearly($0) })?.storeProduct.price,
              monthly > 0 else { return nil }
        let fullYear = monthly * 12
        let percent = NSDecimalNumber(decimal: (fullYear - yearly) / fullYear * 100).doubleValue
        return percent >= 1 ? Int(percent.rounded()) : nil
    }

    private var selectedIsCurrentPlan: Bool {
        subscriptionService.activeProductIDs.contains(selectedProductID)
    }

    static func isYearly(_ package: Package) -> Bool {
        let id = package.storeProduct.productIdentifier
        return id.contains("yearly") || id.contains("annual")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    heroSection
                    tierPicker
                    featuresSection
                    planSection
                    if dynamicTypeSize.isAccessibilitySize {
                        termsAndLinks.padding(.top, 8)
                    }
                }
                .padding(16)
            }
            .background(MirrorTheme.bgBase)
            // Above the pinned bar: errors keep their place over the button.
            .modifier(PurchaseConfirmationToast())
            .safeAreaInset(edge: .bottom, spacing: 0) { ctaBar }
            .navigationBarTitleDisplayMode(.inline)
            #if os(macOS)
            // A Mac sheet puts toolbar items in a strip under the content, below the pinned bar,
            // so the close button sits on the hero's corner instead, and the sheet opens big
            // enough to show the features without scrolling first.
            .overlay(alignment: .topTrailing) { closeButton.padding(28) }
            .frame(minWidth: 500, idealWidth: 540, minHeight: 720, idealHeight: 840)
            #else
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { closeButton }
            }
            #endif
            .onAppear { FirstReflectionPaywall.paywallAppeared() }
            .task {
                // A previous open's message must not greet this one (the service is shared).
                subscriptionService.clearMessages()
                // Plans are usually preloaded at launch; selecting here covers the case where
                // they were, since no package change will fire below.
                selectDefaultIfNeeded()
                await subscriptionService.loadProducts()
                selectDefaultIfNeeded()
            }
            // Watch the tier, not "subscribed": a Core → Deep upgrade keeps `isSubscribed` true.
            // Also covers a purchase that lands from another device while the paywall is open.
            .onChange(of: subscriptionService.tier) { old, new in
                if Self.rank(new) > Self.rank(old) { finishPurchase() }
            }
            .onChange(of: selectedTier) { _, _ in
                selectedProductID = defaultProductID
            }
            .onChange(of: subscriptionService.corePackages) { _, _ in selectDefaultIfNeeded() }
            .onChange(of: subscriptionService.deepPackages) { _, _ in selectDefaultIfNeeded() }
            // A redeemed code raises the tier, and the tier change above closes the paywall.
            .modifier(RedeemCodeSheet(isPresented: $showRedeemCode))
        }
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .scaledFont(22)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(MirrorTheme.textSecondary)
        }
        .accessibilityLabel("Close")
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
    }

    private static func rank(_ tier: SubscriptionTier) -> Int {
        switch tier {
        case .free: 0
        case .core: 1
        case .deep: 2
        }
    }

    private func selectDefaultIfNeeded() {
        if selectedPackage == nil { selectedProductID = defaultProductID }
    }

    private func finishPurchase() {
        // Generate right away: don't make a new subscriber wait for Sunday or the month's end.
        let ctx = modelContext
        Task { @MainActor in
            await mirrorApp.runWeeklyDigestIfNeeded(context: ctx)
            await mirrorApp.runMonthlyReportIfNeeded(context: ctx)
        }
        dismiss()
    }

    // MARK: Hero

    private var heroSection: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(
                // Plum & Paper: deep plums only, so the white title and copy stay at 6:1 or
                // better in both appearances (the old ends, violetLight under white, were ~2:1).
                // Deep runs darker than Core so the two plans still read apart.
                colors: selectedTier == .core
                    ? [MirrorTheme.hex(0x6E2A55, 0x6E2A55), MirrorTheme.buttonFill, MirrorTheme.hex(0x9A4478, 0x9A4478)]
                    : [MirrorTheme.hex(0x4E1B3C, 0x4E1B3C), MirrorTheme.hex(0x6E2A55, 0x6E2A55), MirrorTheme.buttonFill],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.white.opacity(0.07))
                .frame(width: 180, height: 180)
                .offset(x: 60, y: -70)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: selectedTier == .core ? "sparkles" : "flame.fill")
                        .scaledFont(20, weight: .semibold)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.18), in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                    if let trialLength {
                        trialBadge(trialLength)
                    }
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(selectedTier == .core ? "MirrorNotes Core" : "MirrorNotes Deep")
                        .scaledFont(30, weight: .bold, design: .rounded)
                        .foregroundStyle(.white)
                        .contentTransition(.opacity)

                    Text(selectedTier == .core
                         ? "Private journal intelligence,\nbuilt around your writing."
                         : "The full picture: mood, patterns,\nand monthly deep reflection.")
                        .scaledFont(15, weight: .medium)
                        .foregroundStyle(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: MirrorTheme.primary.opacity(0.18), radius: 14, x: 0, y: 8)
        .animation(.easeInOut(duration: 0.25), value: selectedTier)
    }

    private func trialBadge(_ length: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "gift")
                .scaledFont(12, weight: .semibold)
            Text("Free for \(length)")
                .scaledFont(13, weight: .semibold, design: .default)
                .textCase(nil)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.18), in: Capsule())
    }

    // MARK: Tier picker

    private var tierPicker: some View {
        HStack(spacing: 0) {
            ForEach(PaywallTier.allCases, id: \.self) { tier in
                let isSelected = selectedTier == tier
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        selectedTier = tier
                    }
                } label: {
                    VStack(spacing: 3) {
                        Text(tier.displayName)
                            .font(.system(size: 16, weight: isSelected ? .bold : .medium))
                            .textCase(nil)
                            .foregroundStyle(isSelected ? accent : MirrorTheme.textSecondary)
                        tierCaption(tier, isSelected: isSelected)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(MirrorTheme.violetDim)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .themedCard(cornerRadius: 18)
    }

    /// "Current plan" for the subscriber's own tier, otherwise the tier's tagline.
    @ViewBuilder
    private func tierCaption(_ tier: PaywallTier, isSelected: Bool) -> some View {
        let caption: LocalizedStringKey = subscriptionService.tier == tier.subscriptionTier
            ? "Current plan"
            : (tier == .core ? "Most popular" : "More AI")
        Text(caption)
            .scaledFont(11, weight: .semibold, design: .default)
            .textCase(nil)
            .foregroundStyle(isSelected ? accent.opacity(0.85) : MirrorTheme.textTertiary)
    }

    // MARK: Features

    private var coreFeatures: [Feature] {
        [
            Feature(icon: "sparkles", title: "Daily Reflection",
                    detail: "Personal observations from your recent entries.", color: MirrorTheme.primary),
            Feature(icon: "bubble.left.and.bubble.right", title: "Ask",
                    detail: "15 grounded questions per month from your own writing.", color: .blue),
            Feature(icon: "calendar.badge.clock", title: "Weekly Digest",
                    detail: "A pattern summary every Sunday.", color: .indigo),
            Feature(icon: "face.smiling", title: "Auto Mood Detection",
                    detail: "Mood tagged automatically on every save.", color: .pink),
            Feature(icon: "square.grid.2x2", title: "Home screen widget", detail: nil, color: .orange),
        ]
    }

    private var deepFeatures: [Feature] {
        [
            Feature(icon: "checkmark.circle", title: "Everything in Core", detail: nil, color: .green),
            Feature(icon: "bubble.left.and.bubble.right.fill", title: "Ask",
                    detail: "Unlimited questions, no monthly cap.", color: .blue),
            Feature(icon: "doc.text.magnifyingglass", title: "Monthly Deep Report",
                    detail: "A full reflection on your month.", color: MirrorTheme.violet),
            Feature(icon: "waveform.path.ecg", title: "Mood Timeline",
                    detail: "30/90/all-time chart + analytics.", color: .pink),
            Feature(icon: "bell.badge", title: "Mood Alerts",
                    detail: "A heads-up after three low-mood days.", color: .orange),
        ]
    }

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("What's included")

            VStack(alignment: .leading, spacing: 14) {
                ForEach(selectedTier == .core ? coreFeatures : deepFeatures) { feature in
                    featureRow(feature)
                }
            }
            .id(selectedTier)
            .transition(.opacity)

            Divider().overlay(MirrorTheme.inkBorder).padding(.vertical, 16)

            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .scaledFont(15, weight: .semibold)
                    .foregroundStyle(.green)
                Text("AI runs on your device")
                    .scaledFont(14, weight: .semibold, design: .default)
                    .textCase(nil)
                    .foregroundStyle(MirrorTheme.textSecondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard(cornerRadius: 22)
        .animation(.easeInOut(duration: 0.2), value: selectedTier)
    }

    private func featureRow(_ feature: Feature) -> some View {
        HStack(alignment: feature.detail == nil ? .center : .top, spacing: 14) {
            Image(systemName: feature.icon)
                .scaledFont(16, weight: .semibold)
                .foregroundStyle(feature.color)
                .frame(width: 38, height: 38)
                .background(
                    feature.color.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                    .scaledFont(15, weight: .semibold, design: .default)
                    .textCase(nil)
                    .foregroundStyle(MirrorTheme.textPrimary)
                if let detail = feature.detail {
                    Text(detail)
                        .scaledFont(13, weight: .regular, design: .default)
                        .foregroundStyle(MirrorTheme.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .scaledFont(12, weight: .semibold, design: .default)
            .foregroundStyle(MirrorTheme.textSecondary)
            .textCase(.uppercase)
            .tracking(0.8)
            .padding(.bottom, 14)
    }

    // MARK: Plans

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Choose a plan")

            if currentPackages.isEmpty {
                if subscriptionService.productsLoadFailed {
                    plansUnavailable
                } else {
                    // Placeholder rows the size of real ones, so nothing jumps when plans arrive.
                    VStack(spacing: 10) {
                        ForEach(0..<2, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(MirrorTheme.inkMid)
                                .frame(height: 70)
                        }
                    }
                    .overlay { ProgressView() }
                    .accessibilityLabel("Loading plans…")
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(currentPackages, id: \.storeProduct.productIdentifier) { package in
                        let id = package.storeProduct.productIdentifier
                        PlanCard(
                            package: package,
                            savingsPercent: Self.isYearly(package) ? yearlySavingsPercent : nil,
                            isSelected: selectedProductID == id,
                            isCurrent: subscriptionService.activeProductIDs.contains(id),
                            onTap: { selectedProductID = id }
                        )
                    }
                }
            }
        }
        .padding(20)
        .themedCard(cornerRadius: 22)
    }

    /// Gap 1 (owner picked A, 2026-12-09): say so in the plan list; the big button becomes Try Again.
    private var plansUnavailable: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Couldn't load plans")
                .scaledFont(15, weight: .semibold, design: .default)
                .foregroundStyle(MirrorTheme.textPrimary)
            Text("Check your connection. Your journal isn't affected.")
                .scaledFont(13, weight: .regular, design: .default)
                .foregroundStyle(MirrorTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(MirrorTheme.inkRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(MirrorTheme.inkBorder, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    /// No plan rows because the store didn't answer: the button retries instead of buying.
    private var plansFailed: Bool { currentPackages.isEmpty && subscriptionService.productsLoadFailed }

    private func reloadPlans() {
        Task {
            await subscriptionService.loadProducts()
            selectDefaultIfNeeded()
        }
    }

    private var yearlySavingsPercent: Int? { Self.yearlySavingsPercent(in: currentPackages) }

    // MARK: CTA

    private var ctaTitle: LocalizedStringKey {
        if plansFailed { return "Try Again" }
        if selectedIsCurrentPlan { return "Current plan" }
        if subscriptionService.tier == .core && selectedTier == .deep {
            return "Upgrade to Deep"
        }
        return showsTrial ? "Start Free Trial" : "Subscribe"
    }

    private var ctaDisabled: Bool {
        if plansFailed { return false }
        return subscriptionService.isPurchasing || selectedPackage == nil || selectedIsCurrentPlan
    }

    private var ctaBar: some View {
        VStack(spacing: 10) {
            if let message = subscriptionService.purchaseError ?? subscriptionService.restoreMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(subscriptionService.purchaseError != nil ? Color.red : MirrorTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            Button {
                if plansFailed { reloadPlans(); return }
                guard let package = selectedPackage else { return }
                Task { await subscriptionService.purchase(package) }
            } label: {
                ZStack {
                    if subscriptionService.isPurchasing {
                        ProgressView().tint(.white)
                    } else {
                        Text(ctaTitle)
                            .scaledFont(17, weight: .semibold, design: .default)
                            .textCase(nil)
                            // White on the disabled grey was barely readable (gap 1).
                            .foregroundStyle(ctaDisabled ? MirrorTheme.textTertiary : .white)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    ctaDisabled ? AnyShapeStyle(MirrorTheme.inkRaised)
                        : plansFailed ? AnyShapeStyle(MirrorTheme.primary) : AnyShapeStyle(MirrorTheme.ember),
                    in: RoundedRectangle(cornerRadius: 27, style: .continuous)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(ctaDisabled)

            if !dynamicTypeSize.isAccessibilitySize {
                termsAndLinks
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider().overlay(MirrorTheme.inkBorder) }
    }
}

extension PaywallView {
    /// The cancel line and the purchase/legal links: under the button, or at the end of the
    /// scroll at accessibility sizes.
    fileprivate var termsAndLinks: some View {
        VStack(spacing: 10) {
            Text(showsTrial ? "Cancel anytime in App Store settings. No charge during trial." : "Cancel anytime in App Store settings.")
                .scaledFont(12, weight: .regular, design: .default)
                .textCase(nil)
                .foregroundStyle(MirrorTheme.textTertiary)
                .multilineTextAlignment(.center)

            // One line when it fits, else purchase links over legal links; at large text sizes
            // every link gets its own line instead of truncating ("Restore P… · Privacy…").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    purchaseLinks(separated: true)
                    legalLinks(separated: true, followsOthers: true)
                }
                .lineLimit(1)
                VStack(spacing: 6) {
                    HStack(spacing: 6) { purchaseLinks(separated: true) }
                    HStack(spacing: 6) { legalLinks(separated: true, followsOthers: false) }
                }
                .lineLimit(1)
                VStack(spacing: 8) {
                    purchaseLinks(separated: false)
                    legalLinks(separated: false, followsOthers: false)
                }
            }
            .scaledFont(12, weight: .medium, design: .default)
            .textCase(nil)
            .foregroundStyle(MirrorTheme.textSecondary)
        }
    }

    /// Apple's offer-code sheet. Hidden for the iPhone app on a Mac, where RevenueCat found the older
    /// StoreKit 1 version of this sheet crashes.
    fileprivate var offersRedeemCode: Bool { RedeemCodeSheet.isAvailable }

    @ViewBuilder
    fileprivate func purchaseLinks(separated: Bool) -> some View {
        Button("Restore Purchases") {
            Task { await subscriptionService.restorePurchases() }
        }
        .buttonStyle(.plain)
        if offersRedeemCode {
            if separated { Text(verbatim: "·") }
            Button("Redeem Code") { showRedeemCode = true }
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    fileprivate func legalLinks(separated: Bool, followsOthers: Bool) -> some View {
        if let privacyURL = AppConstants.privacyPolicyURL {
            if separated && followsOthers { Text(verbatim: "·") }
            Link("Privacy Policy", destination: privacyURL)
        }
        if let termsURL = AppConstants.termsOfUseURL {
            if separated && (followsOthers || AppConstants.privacyPolicyURL != nil) { Text(verbatim: "·") }
            Link("Terms of Use", destination: termsURL)
        }
    }
}

private struct PlanCard: View {
    let package: Package
    let savingsPercent: Int?
    let isSelected: Bool
    let isCurrent: Bool
    let onTap: () -> Void

    private var isYearly: Bool { PaywallView.isYearly(package) }
    private var price: String { package.storeProduct.localizedPriceString }
    private var accent: Color { MirrorTheme.primary }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                selectionMark

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(isYearly ? "Yearly" : "Monthly")
                            .scaledFont(16, weight: .semibold, design: .default)
                            .textCase(nil)
                            .foregroundStyle(MirrorTheme.textPrimary)
                        if isCurrent {
                            badge("Current plan")
                        } else if isYearly {
                            badge("Best value")
                        }
                    }
                    priceLine
                        .scaledFont(13, weight: .regular, design: .default)
                        .foregroundStyle(MirrorTheme.textSecondary)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(
                isSelected ? MirrorTheme.violetDim : MirrorTheme.inkMid,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        isSelected ? MirrorTheme.violet.opacity(0.45) : MirrorTheme.inkBorder,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isSelected)
    }

    @ViewBuilder
    private var priceLine: some View {
        if isYearly, let savingsPercent {
            Text("\(price) / year (save ~\(savingsPercent)%)")
        } else if isYearly {
            Text("\(price) / year").textCase(nil)
        } else {
            Text("\(price) / month")
        }
    }

    private var selectionMark: some View {
        ZStack {
            Circle()
                .stroke(isSelected ? MirrorTheme.primary : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1.5)
                .frame(width: 22, height: 22)
            if isSelected {
                Circle()
                    .fill(MirrorTheme.accentGradient)
                    .frame(width: 12, height: 12)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isSelected)
    }

    private func badge(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .scaledFont(11, weight: .bold, design: .default)
            .textCase(nil)
            .foregroundStyle(accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(accent.opacity(0.12), in: Capsule())
    }
}
