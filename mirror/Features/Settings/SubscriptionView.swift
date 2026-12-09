import SwiftUI
import RevenueCat
import StoreKit

// futureSurface has a distinct two-shadow signature from themedCard's .surface
// base (inkSurface), so swapping to themedCard would shift the look.
private struct SubscriptionCardModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content.futureSurface(cornerRadius: cornerRadius)
    }
}

private extension View {
    func subscriptionCard(cornerRadius: CGFloat = 22) -> some View {
        modifier(SubscriptionCardModifier(cornerRadius: cornerRadius))
    }
}

struct SubscriptionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var subscriptionService = SubscriptionService.shared
    @State private var isLoading = false
    @State private var showPaywall = false
    @State private var showRedeemCode = false
    /// Shown as a tab of the Mac Settings window: no navigation bar or Done, and no own scroll view.
    var embedded = false

    private var statusSections: some View {
        VStack(spacing: 24) {
            statusCard

            if !subscriptionService.isSubscribed {
                upgradeSection
            } else {
                manageSection
            }
        }
        .padding(16)
        .padding(.bottom, 32)
    }

    var body: some View {
        Group {
            if embedded {
                statusSections
            } else {
                NavigationStack {
                    ScrollView { statusSections }
                    .navigationTitle("Subscription")
                    .navigationBarTitleDisplayMode(.inline)
                    .background(MirrorTheme.bgBase)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { dismiss() }
                        .cancelActionOnMac()
                                .scaledFont(16, weight: .medium)
                        }
                    }
                }
            }
        }
        .modifier(PurchaseConfirmationToast(showsErrors: true))
        .task {
            await subscriptionService.refresh()
            await subscriptionService.loadProducts()
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(initialTier: subscriptionService.tier == .core ? .deep : .core)
        }
        .modifier(RedeemCodeSheet(isPresented: $showRedeemCode))
    }

    private var statusCard: some View {
        HStack(spacing: 14) {
            Image(systemName: subscriptionService.isSubscribed ? "checkmark.seal.fill" : "seal")
                .scaledFont(28, weight: .semibold)
                .foregroundStyle(subscriptionService.isDeep ? MirrorTheme.violet : subscriptionService.isSubscribed ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(tierName).scaledFont(17, weight: .semibold)
                Text(tierDescription).scaledFont(14)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
        .subscriptionCard(cornerRadius: 22)
    }

    private var tierName: LocalizedStringKey {
        switch subscriptionService.tier {
        case .free: return "Free Plan"
        case .core: return "MirrorNotes Core"
        case .deep: return "MirrorNotes Deep"
        }
    }

    private var tierDescription: LocalizedStringKey {
        switch subscriptionService.tier {
        case .free:
            return "Unlimited writing, full history, iCloud sync"
        case .core:
            return "Daily nudges, weekly digest, 15 Ask questions/month"
        case .deep:
            return "Everything in Core + unlimited Ask, monthly report, mood timeline"
        }
    }

    private var upgradeSection: some View {
        VStack(spacing: 16) {
            Text("Upgrade your plan").scaledFont(20, weight: .bold, design: .rounded)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Core card
            tierUpgradeCard(
                title: "Core",
                icon: "sparkles",
                iconColor: MirrorTheme.primary,
                bullets: [
                    "Daily reflections from your entries",
                    "15 Ask questions per month",
                    "Weekly digest every Sunday",
                ],
                packages: subscriptionService.corePackages
            )

            // Deep card
            tierUpgradeCard(
                title: "Deep",
                icon: "flame.fill",
                iconColor: MirrorTheme.violet,
                bullets: [
                    "Everything in Core",
                    "Unlimited Ask questions",
                    "Monthly deep report",
                    "Mood timeline + alerts",
                ],
                packages: subscriptionService.deepPackages
            )

            Button {
                Task {
                    isLoading = true
                    await subscriptionService.restorePurchases()
                    isLoading = false
                }
            } label: {
                Text("Restore Purchases").scaledFont(14, weight: .medium)
            }
            .foregroundStyle(.secondary)
            .padding(.top, 4)

            redeemCodeButton

            HStack(spacing: 16) {
                if let privacyURL = AppConstants.privacyPolicyURL {
                    Link("Privacy Policy", destination: privacyURL)
                }
                if let termsURL = AppConstants.termsOfUseURL {
                    Link("Terms of Use", destination: termsURL)
                }
            }
            .scaledFont(12)
            .foregroundStyle(.secondary)

            if isLoading {
                ProgressView().padding(.top, 4)
            }
        }
    }

    private func tierUpgradeCard(title: LocalizedStringKey, icon: String, iconColor: Color, bullets: [LocalizedStringKey], packages: [Package]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(iconColor.opacity(0.12))
                        .frame(width: 36, height: 36)
                    Image(systemName: icon)
                        .scaledFont(16, weight: .semibold)
                        .foregroundStyle(iconColor)
                }
                (Text("MirrorNotes ") + Text(title)).font(.system(size: 16, weight: .bold))
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                    Label(bullet, systemImage: "checkmark")
                        .scaledFont(13, weight: .regular, design: .default)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                }
            }

            if packages.isEmpty && subscriptionService.productsLoadFailed {
                // As on the paywall: a failed load offers a retry instead of spinning forever.
                VStack(alignment: .leading, spacing: 8) {
                    Text("Couldn't load plans. Check your connection.")
                        .scaledFont(13, weight: .medium, design: .default)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await subscriptionService.loadProducts() }
                    } label: {
                        Text("Try Again")
                            .scaledFont(14, weight: .semibold, design: .default)
                            .textCase(nil)
                            .foregroundStyle(iconColor)
                    }
                    .buttonStyle(.plain)
                }
            } else if packages.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("Loading…").scaledFont(13)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(packages, id: \.storeProduct.productIdentifier) { package in
                        Button {
                            Task {
                                isLoading = true
                                await subscriptionService.purchase(package)
                                isLoading = false
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(packageLabel(package)).scaledFont(15, weight: .semibold)
                                    if let subtitle = packageSubtitle(package, in: packages) {
                                        Text(subtitle).scaledFont(12)
                                            .foregroundStyle(.secondary)
                                    }
                                    // Gap 3 (owner picked A, 2026-12-09): the trial the Settings
                                    // card promises, on the plan rows too, only while this Apple
                                    // ID can still use it.
                                    if let length = trialLength(package) {
                                        Text("Free for \(length)").scaledFont(12, weight: .medium)
                                            .foregroundStyle(MirrorTheme.primary)
                                    }
                                }
                                Spacer()
                                Text(package.storeProduct.localizedPriceString)
                                    .scaledFont(15, weight: .bold, design: .default)
                            }
                            .padding(14)
                            .background(
                                iconColor.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(iconColor.opacity(0.15), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoading)
                    }
                }
            }
        }
        // Full width while plans load too, not only once a price row's Spacer stretches it.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .subscriptionCard(cornerRadius: 18)
    }

    private func packageLabel(_ package: Package) -> LocalizedStringKey {
        switch package.packageType {
        case .monthly:  return "Monthly"
        case .annual:   return "Yearly"
        case .weekly:   return "Weekly"
        case .lifetime: return "Lifetime"
        default:
            let id = package.storeProduct.productIdentifier
            if id.contains("month") { return "Monthly" }
            if id.contains("year") || id.contains("annual") { return "Yearly" }
            return LocalizedStringKey(id)
        }
    }

    /// Savings come from the store's own prices (as on the paywall); a trial is mentioned only
    /// when this Apple ID can still use it, with the length the store gives.
    private func packageSubtitle(_ package: Package, in packages: [Package]) -> LocalizedStringKey? {
        switch package.packageType {
        case .monthly:
            return "Billed monthly · cancel anytime"
        case .annual:
            if let percent = PaywallView.yearlySavingsPercent(in: packages) {
                return "Billed yearly · save ~\(percent)%"
            }
            return "Billed yearly"
        default:
            return nil
        }
    }

    private func trialLength(_ package: Package) -> String? {
        guard subscriptionService.isTrialEligible(package) else { return nil }
        return PaywallView.freeTrialLength(package)
    }

    private var manageSection: some View {
        VStack(spacing: 12) {
            if subscriptionService.tier == .core {
                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Upgrade to Deep").scaledFont(16, weight: .semibold)
                            Text("Unlimited Ask, monthly report, mood timeline").scaledFont(13)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "flame.fill")
                            .scaledFont(15)
                            .foregroundStyle(MirrorTheme.violetLight)
                    }
                    .padding(16)
                    .subscriptionCard(cornerRadius: 16)
                }
                .buttonStyle(.plain)
            }

            Button {
                if let url = URL(string: "itms-apps://apps.apple.com/account/subscriptions") {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack {
                    Text("Manage Subscription").scaledFont(16, weight: .medium)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .scaledFont(14)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .subscriptionCard(cornerRadius: 16)
            }
            .buttonStyle(.plain)

            Text("Manage or cancel your subscription in the App Store.")
                .scaledFont(13)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)

            // Subscribers too: an offer code can be for existing subscribers, and the What's New
            // card sends everyone here.
            redeemCodeButton
                .padding(.top, 4)
        }
    }

    /// Apple's offer-code sheet (`offerCodeRedemption` on the body). Hidden for the iPhone app on
    /// a Mac, where RevenueCat found the older StoreKit 1 version of this sheet crashes.
    @ViewBuilder
    private var redeemCodeButton: some View {
        if RedeemCodeSheet.isAvailable {
            Button { showRedeemCode = true } label: {
                Text("Redeem Code").scaledFont(14, weight: .medium)
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// Apple's offer-code sheet, then a silent purchase sync. iPhone and iPad; the Mac app on
/// macOS 15+ (owner, 2026-11-06: Mac like iOS). Not for the iPhone app running on a Mac, where
/// RevenueCat found the older StoreKit 1 sheet crashes.
struct RedeemCodeSheet: ViewModifier {
    @Binding var isPresented: Bool

    static var isAvailable: Bool {
        #if os(iOS)
        return !ProcessInfo.processInfo.isiOSAppOnMac
        #else
        if #available(macOS 15.0, *) { return true }
        return false
        #endif
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content.offerCodeRedemption(isPresented: $isPresented) { _ in
            Task { await SubscriptionService.shared.offerCodeSheetClosed() }
        }
        #else
        if #available(macOS 15.0, *) {
            content.offerCodeRedemption(isPresented: $isPresented) { _ in
                Task { await SubscriptionService.shared.offerCodeSheetClosed() }
            }
        } else {
            content
        }
        #endif
    }
}
