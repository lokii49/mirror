import SwiftUI

/// UI 3 (owner picked B, 2026-12-09): a purchase or restore that changes nothing on screen says
/// so at the bottom for 4 s. Settings › Subscription also shows a purchase error here, which it
/// never showed before (the paywall shows errors above its button).
struct PurchaseConfirmationToast: ViewModifier {
    var showsErrors = false
    @State private var service = SubscriptionService.shared

    private var message: String? {
        service.confirmation ?? (showsErrors ? service.purchaseError : nil)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message {
                HStack(spacing: 10) {
                    Image(systemName: service.confirmation != nil ? "checkmark" : "exclamationmark.circle")
                        .foregroundStyle(MirrorTheme.primary)
                        .accessibilityHidden(true)
                    Text(message)
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(MirrorTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(MirrorTheme.inkRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(MirrorTheme.inkBorder, lineWidth: 1))
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    withAnimation { service.confirmation = nil }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: message)
        .onChange(of: message) { _, new in
            #if os(iOS)
            if let new { UIAccessibility.post(notification: .announcement, argument: new) }
            #endif
        }
    }
}
