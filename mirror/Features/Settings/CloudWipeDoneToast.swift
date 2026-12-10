import SwiftUI

/// "Your journal is deleted from iCloud too." for 5 s at the bottom, when a Delete Everything
/// that was still clearing iCloud is found clear (`JournalCloudWipe.Status.justCleared`). On the
/// app's root and on the Settings sheet (iPhone) / Settings window (Mac), since Delete
/// Everything is in Settings and the root's copy is hidden under the sheet.
struct CloudWipeDoneToast: ViewModifier {
    @State private var status = JournalCloudWipe.Status.shared

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if status.justCleared {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.icloud")
                        .foregroundStyle(MirrorTheme.primary)
                        .accessibilityHidden(true)
                    Text(JournalCloudWipe.doneMessage)
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(MirrorTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(MirrorTheme.inkRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(MirrorTheme.inkBorder, lineWidth: 1))
                .padding(.horizontal, 20)
                #if os(iOS)
                .padding(.bottom, 72)   // above the tab bar
                #else
                .padding(.bottom, 20)
                #endif
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .task {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    withAnimation { status.justCleared = false }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: status.justCleared)
    }
}
