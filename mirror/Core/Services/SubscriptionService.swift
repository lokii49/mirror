import RevenueCat
import StoreKit
import SwiftUI
import WidgetKit

enum SubscriptionTier: String {
    case free
    case core
    case deep
}

@Observable
final class SubscriptionService {
    static let shared = SubscriptionService()

    /// A plan fixed for this run instead of RevenueCat's answer: Debug only, nil in Release. The
    /// free period that made everyone Deep ended on 15 November 2026 (3.1.8). Unit tests that
    /// generate insights still assume a paid tier (the gating tests set theirs with
    /// `debugSetTier`), and UI tests and screenshots (`--uitesting`) shouldn't follow whichever
    /// sandbox account the device has, so both run as Deep. `--forceTier=free|core|deep` picks
    /// another plan.
    /// DEBUG `--forceTrial`: the pinned plan counts as in its free trial. Always false in Release.
    static var pinnedTrial: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--forceTrial")
        #else
        return false
        #endif
    }

    static var pinnedTier: SubscriptionTier? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let arg = arguments.first(where: { $0.hasPrefix("--forceTier=") }) {
            return SubscriptionTier(rawValue: String(arg.dropFirst("--forceTier=".count)))
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || arguments.contains("--uitesting") {
            return .deep
        }
        #endif
        return nil
    }

    private(set) var tier: SubscriptionTier = pinnedTier ?? .free
    /// The active plan is in its free trial (RevenueCat's `periodType == .trial`; an offer code's
    /// free month is not a trial). Ask opens at 3 entries during it (owner, 2026-12-17).
    /// DEBUG `--forceTrial` sets it on top of a pinned plan.
    private(set) var isInTrial: Bool = pinnedTrial
    private(set) var corePackages: [Package] = []
    private(set) var deepPackages: [Package] = []
    private(set) var isPurchasing = false
    private(set) var purchaseError: String?
    /// Set when offerings couldn't be fetched, so the paywall offers a retry instead of a spinner.
    private(set) var productsLoadFailed = false
    /// Product IDs whose introductory offer (the 7-day trial) this Apple ID can still use. Apple
    /// gives one trial per subscription group, and all four products share one group, so after a
    /// Core trial Deep has none: the paywall must not promise it.
    private(set) var trialEligibleProductIDs: Set<String> = []
    /// Subscriptions active on this Apple ID right now, from the latest customer info.
    private(set) var activeProductIDs: Set<String> = []
    /// One-line result of a Restore tap that found nothing to restore (not an error).
    private(set) var restoreMessage: String?
    /// A purchase or restore that changed nothing on screen (UI 3, owner picked a toast,
    /// 2026-12-09): a switch Apple schedules for the next renewal, or a restore that finds the
    /// plan already active. `PurchaseConfirmationToast` shows it and clears it.
    var confirmation: String?
    /// RevenueCat's current app user ID, for the support row in Settings. Re-read after the launch
    /// iCloud login and on every customer info update, so a Settings screen opened before the
    /// login finished doesn't keep showing the anonymous ID.
    private(set) var appUserID: String = Purchases.shared.appUserID
    private(set) var isAnonymousUser: Bool = Purchases.shared.isAnonymous

    #if DEBUG
    /// Snapshot mode only: lets the Mac UI be checked in each plan without a purchase.
    func debugSetTier(_ newTier: SubscriptionTier) { tier = newTier }
    #endif

    var isSubscribed: Bool { tier != .free }
    var isDeep: Bool { tier == .deep }

    /// Ask questions a month: none on Free, 15 on Core, unlimited on Deep (CLAUDE.md tiers).
    static func askMonthlyLimit(for tier: SubscriptionTier) -> Int {
        switch tier {
        case .free: 0
        case .core: 15
        case .deep: .max
        }
    }

    /// Talk It Out is offered on Core and Deep only. Free users don't see it at all, so it never
    /// shows a paywall before the first nudge (CLAUDE.md, staged onboarding; owner, 2026-10-11).
    static func offersTalkItOut(for tier: SubscriptionTier) -> Bool {
        tier != .free
    }

    /// Patterns and Year in Review (3.1.8) are Deep only, like the Mood Timeline and the monthly
    /// report: Free and Core see the Deep lock card.
    static func unlocksPatternsAndReview(for tier: SubscriptionTier) -> Bool {
        tier == .deep
    }

    private init() {
        // Widgets read the tier from the app group and treat a missing key as "free".
        if let pinned = Self.pinnedTier { Self.publishTierToWidgets(pinned) }
        // Start from RevenueCat's cached customer info so a cold launch (a background refresh,
        // the nightly task) doesn't treat a subscriber as Free until the network answers and skip
        // their digest, report or mood alert. Purchases is configured before this runs.
        else if let cached = Purchases.shared.cachedCustomerInfo { updateTier(from: cached) }
        // Nothing cached: Free until RevenueCat answers. The app group may still say "deep" from
        // the free period, and the widgets would keep generating views for it until then.
        else { Self.publishTierToWidgets(.free) }
        Task {
            // First, so the sync and refresh below already run as the iCloud account's customer
            // (where any granted entitlement lives) rather than this install's anonymous one.
            await RevenueCatIdentity.logInWithICloudAccount()
            refreshAppUserID()
            // RevenueCat: restorePurchases "may force your users to enter the App Store password
            // so should only be performed on request of the user" (5.89.0 docs), so launch uses
            // the silent syncPurchases instead (owner, 2026-10-11); the Restore buttons keep
            // restorePurchases. A pinned plan throws the result away (`updateTier`), so it skips it.
            if Self.pinnedTier == nil { await syncPurchasesSilently() }
            await refresh()
            // Warm the paywall: RevenueCat caches offerings, so the first open shows plans, not
            // "Loading plans…". The What's New tier chips and the widgets' locked states take their
            // price from these products too (`localizedMonthlyPrice`): the storefront's own figure
            // is the only honest one to show.
            await loadProducts()
        }
        // Follow every customer info change while the app runs: RevenueCat refreshes it on
        // foreground, so a purchase made on another device with the same App Store account,
        // an expiry or a refund reaches the tier without a relaunch or a Settings visit.
        Task { [weak self] in
            for await customerInfo in Purchases.shared.customerInfoStream {
                self?.updateTier(from: customerInfo)
            }
        }
    }

    var hasProducts: Bool { !corePackages.isEmpty || !deepPackages.isEmpty }

    /// The monthly plan's price as StoreKit formats it for this Apple ID's storefront ("$2.99",
    /// "2,99 €", "₹299"); nil until products have loaded. Every price the app shows comes from
    /// here or from a `Package` directly, never from a typed-in number: Apple sets a different
    /// price in each of the 175 storefronts, so a literal "$2.99" is wrong outside the US.
    func localizedMonthlyPrice(for tier: SubscriptionTier) -> String? {
        let packages: [Package]
        switch tier {
        case .free: return nil
        case .core: packages = corePackages
        case .deep: packages = deepPackages
        }
        return packages.first { !PaywallView.isYearly($0) }?.storeProduct.localizedPriceString
    }

    func isTrialEligible(_ package: Package) -> Bool {
        trialEligibleProductIDs.contains(package.storeProduct.productIdentifier)
    }

    /// Clears the previous attempt's messages when the paywall opens again (this is a singleton).
    func clearMessages() {
        purchaseError = nil
        restoreMessage = nil
        confirmation = nil
    }

    func loadProducts() async {
        productsLoadFailed = false
        do {
            let offerings = try await Purchases.shared.offerings()
            corePackages = (offerings.offering(identifier: "core")?.availablePackages
                ?? offerings.current?.availablePackages.filter {
                    $0.storeProduct.productIdentifier.contains("core")
                } ?? [])
                .sorted { $0.storeProduct.price < $1.storeProduct.price }
            deepPackages = (offerings.offering(identifier: "deep")?.availablePackages
                ?? offerings.current?.availablePackages.filter {
                    $0.storeProduct.productIdentifier.contains("deep")
                } ?? [])
                .sorted { $0.storeProduct.price < $1.storeProduct.price }
            Self.publishPricesToWidgets(core: localizedMonthlyPrice(for: .core),
                                        deep: localizedMonthlyPrice(for: .deep))
            await loadTrialEligibility()
            // A store that answers with no products (a storefront hiccup, a missing offering) is
            // a failed load too: the paywall showed a spinner and a grey Subscribe forever (gap 1).
            productsLoadFailed = !hasProducts
        } catch {
            // A cached list from an earlier load is still good; only an empty paywall needs a retry.
            productsLoadFailed = !hasProducts
        }
    }

    private func loadTrialEligibility() async {
        let packages = corePackages + deepPackages
        guard !packages.isEmpty else { return }
        let eligibility = await Purchases.shared.checkTrialOrIntroDiscountEligibility(packages: packages)
        // A definite "ineligible" or "no offer" hides the trial. `.unknown` (a first-time user with
        // no receipt yet, or RevenueCat unable to tell, as when offline) asks StoreKit 2, which
        // decides from this Apple ID's transactions in the group on the device; only without it
        // does `.unknown` count as eligible. Audit L7: a lapsed subscriber offline could be promised
        // "No charge during trial" and be charged at once. A paid introductory price is not a free
        // trial, so it never counts.
        var eligible: Set<String> = []
        for package in packages {
            guard package.storeProduct.introductoryDiscount?.paymentMode == .freeTrial else { continue }
            switch eligibility[package]?.status {
            case .ineligible, .noIntroOfferExists:
                continue
            case .eligible:
                eligible.insert(package.storeProduct.productIdentifier)
            default:
                if let subscription = package.storeProduct.sk2Product?.subscription,
                   !(await subscription.isEligibleForIntroOffer) {
                    continue
                }
                eligible.insert(package.storeProduct.productIdentifier)
            }
        }
        trialEligibleProductIDs = eligible
    }

    func purchase(_ package: Package) async {
        isPurchasing = true
        clearMessages()
        defer { isPurchasing = false }

        do {
            let tierBefore = tier
            let result = try await Purchases.shared.purchase(package: package)
            guard !result.userCancelled else { return }
            updateTier(from: result.customerInfo)
            if Self.changeWaitsForRenewal(tierBefore: tierBefore, tierAfter: tier,
                                          bought: package.storeProduct.productIdentifier, active: activeProductIDs) {
                confirmation = String(localized: "Your new plan starts at your next renewal.")
            }
        } catch ErrorCode.purchaseCancelledError {
            // Closing the App Store sheet is a choice, not a failure: no red text.
        } catch ErrorCode.paymentPendingError {
            purchaseError = String(localized: "Waiting for approval. Your plan starts as soon as the purchase is approved.")
        } catch {
            purchaseError = error.localizedDescription
        }
    }

    /// A paid plan that stays the same after a purchase of a product not yet active: Apple moves
    /// a same-level switch (monthly ↔ yearly) or a downgrade to the next renewal.
    nonisolated static func changeWaitsForRenewal(tierBefore: SubscriptionTier, tierAfter: SubscriptionTier,
                                                  bought: String, active: Set<String>) -> Bool {
        tierBefore != .free && tierAfter == tierBefore && !active.contains(bought)
    }

    func restorePurchases() async {
        clearMessages()
        do {
            let customerInfo = try await Purchases.shared.restorePurchases()
            updateTier(from: customerInfo)
            if customerInfo.entitlements.active.isEmpty {
                restoreMessage = String(localized: "No active subscription found for this Apple ID.")
            } else {
                confirmation = String(localized: "Your plan is active.")
            }
        } catch {
            purchaseError = error.localizedDescription
        }
    }

    /// After Apple's offer-code sheet closes: a redeemed code is a new transaction, so pass it to
    /// RevenueCat the same quiet way as launch (never `restorePurchases`, which can ask for a password).
    func offerCodeSheetClosed() async {
        await syncPurchasesSilently()
        await refresh()
    }

    /// Launch-time sync: no password prompt, and a failure stays quiet (no `purchaseError`),
    /// since the user didn't ask for anything. `refresh()` runs right after either way.
    private func syncPurchasesSilently() async {
        if let customerInfo = try? await Purchases.shared.syncPurchases() {
            updateTier(from: customerInfo)
        }
    }

    func refresh() async {
        do {
            let customerInfo = try await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent)
            updateTier(from: customerInfo)
            #if DEBUG
            print("[RC] customerID: \(customerInfo.originalAppUserId)")
            print("[RC] activeEntitlements: \(customerInfo.entitlements.active.keys.joined(separator: ", "))")
            print("[RC] tier: \(tier)")
            #endif
        } catch {
            #if DEBUG
            print("[RC] refresh error: \(error.localizedDescription)")
            print("[RC] full error: \(error)")
            #endif
        }
    }

    private func refreshAppUserID() {
        appUserID = Purchases.shared.appUserID
        isAnonymousUser = Purchases.shared.isAnonymous
    }

    private func updateTier(from customerInfo: CustomerInfo) {
        refreshAppUserID()
        activeProductIDs = customerInfo.activeSubscriptions
        if let pinned = Self.pinnedTier {
            tier = pinned
            isInTrial = Self.pinnedTrial && pinned != .free
            Self.publishTierToWidgets(tier)
            return
        }
        let active: EntitlementInfo?
        if let deep = customerInfo.entitlements["deep"], deep.isActive {
            tier = .deep
            active = deep
        } else if let core = customerInfo.entitlements["core"], core.isActive {
            tier = .core
            active = core
        } else {
            tier = .free
            active = nil
        }
        isInTrial = active?.periodType == .trial
        Self.publishTierToWidgets(tier)
    }

    /// Reloads the widgets only when the tier actually changed (a purchase, a lapse, the first
    /// answer after a launch with no cached customer info), so they unlock or lock right away
    /// without spending WidgetKit's reload budget on every refresh.
    private static func publishTierToWidgets(_ tier: SubscriptionTier) {
        guard let defaults = UserDefaults(suiteName: WidgetShared.appGroupID) else { return }
        guard defaults.string(forKey: "widget.tier") != tier.rawValue else { return }
        defaults.set(tier.rawValue, forKey: "widget.tier")
        // Rebuilds the Still Open snapshot for the new plan (and reloads every widget).
        Task { @MainActor in WidgetSaveRefresher.shared.refreshNow() }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The widgets' locked states show the monthly price next to the tier name. The extension
    /// can't ask RevenueCat itself, so the app hands StoreKit's formatted strings over the app
    /// group whenever products load. A nil (a plan that didn't load) never erases a price already
    /// published. Timelines reload only when a value changed (the first load, a price change):
    /// WidgetKit budgets reloads and `loadProducts` runs on every paywall open.
    private static func publishPricesToWidgets(core: String?, deep: String?) {
        guard let defaults = UserDefaults(suiteName: WidgetShared.appGroupID) else { return }
        var changed = false
        for (key, value) in [(WidgetShared.corePriceKey, core), (WidgetShared.deepPriceKey, deep)] {
            guard let value, defaults.string(forKey: key) != value else { continue }
            defaults.set(value, forKey: key)
            changed = true
        }
        if changed { WidgetCenter.shared.reloadAllTimelines() }
    }
}
