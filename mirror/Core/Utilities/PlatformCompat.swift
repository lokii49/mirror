import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// Cross-platform shims so the shared SwiftUI code builds on native macOS.
// iOS builds use UIKit directly; on macOS the UIKit names map to their AppKit
// equivalents where the API shape matches, and the rest is stubbed below.

#if os(macOS)
import AppKit

typealias UIColor = NSColor
typealias UIFont = NSFont
typealias UIFontDescriptor = NSFontDescriptor
typealias UIImage = NSImage

extension NSImage {
    convenience init?(systemName name: String) {
        self.init(systemSymbolName: name, accessibilityDescription: nil)
    }

    private var bitmapRep: NSBitmapImageRep? {
        guard let tiff = tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }

    var cgImage: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    func jpegData(compressionQuality: CGFloat) -> Data? {
        bitmapRep?.representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }

    func pngData() -> Data? {
        bitmapRep?.representation(using: .png, properties: [:])
    }
}

/// UIApplication stand-in: only what the shared code calls on Mac.
struct UIBackgroundTaskIdentifier: Equatable {
    let rawValue: Int
    static let invalid = UIBackgroundTaskIdentifier(rawValue: 0)
}

final class UIApplication {
    static let shared = UIApplication()
    enum State { case active, inactive, background }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    /// Mac apps are not suspended while they run, so there is no background time to request.
    var applicationState: State { NSApp.isActive ? .active : .inactive }
    func beginBackgroundTask(withName name: String?, expirationHandler: (() -> Void)? = nil) -> UIBackgroundTaskIdentifier { .invalid }
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {}
}

final class UIPasteboard {
    static let general = UIPasteboard()
    var string: String? {
        get { NSPasteboard.general.string(forType: .string) }
        set {
            NSPasteboard.general.clearContents()
            if let newValue { NSPasteboard.general.setString(newValue, forType: .string) }
        }
    }
}

extension NSColor {
    static var tintColor: NSColor { .controlAccentColor }
    // UIKit semantic colors, mapped to their AppKit counterparts.
    static var label: NSColor { .labelColor }
    static var secondaryLabel: NSColor { .secondaryLabelColor }
    static var tertiaryLabel: NSColor { .tertiaryLabelColor }
    static var systemBackground: NSColor { .windowBackgroundColor }
    static var secondarySystemBackground: NSColor { .controlBackgroundColor }
    static var systemGroupedBackground: NSColor { .windowBackgroundColor }
    static var secondarySystemGroupedBackground: NSColor { .controlBackgroundColor }
    static var tertiarySystemFill: NSColor { .quaternaryLabelColor }
    static var secondarySystemFill: NSColor { .tertiaryLabelColor }
    static var systemFill: NSColor { .quaternaryLabelColor }
}

extension NSFontDescriptor.SymbolicTraits {
    static let traitBold = NSFontDescriptor.SymbolicTraits.bold
    static let traitItalic = NSFontDescriptor.SymbolicTraits.italic
}

extension NSFont {
    func withTrait(_ trait: NSFontDescriptor.SymbolicTraits, add: Bool) -> NSFont {
        var traits = fontDescriptor.symbolicTraits
        if add { traits.insert(trait) } else { traits.remove(trait) }
        return NSFont(descriptor: fontDescriptor.withSymbolicTraits(traits), size: pointSize) ?? self
    }
}

extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}

/// Keyboard notifications are iOS-only; on Mac they are never posted, so keyboard-avoidance code stays idle.
enum UIResponder {
    static let keyboardWillShowNotification = Notification.Name("mirror.mac.keyboardWillShow")
    static let keyboardWillHideNotification = Notification.Name("mirror.mac.keyboardWillHide")
    static let keyboardWillChangeFrameNotification = Notification.Name("mirror.mac.keyboardWillChangeFrame")
    static let keyboardFrameEndUserInfoKey = "mirror.mac.keyboardFrameEnd"
    static let keyboardAnimationDurationUserInfoKey = "mirror.mac.keyboardAnimationDuration"
}

// SwiftUI APIs that exist only on iOS. On Mac they degrade to the closest native behavior.
extension ToolbarItemPlacement {
    static var topBarLeading: ToolbarItemPlacement { .navigation }
    static var topBarTrailing: ToolbarItemPlacement { .automatic }
}

enum PlatformKeyboardType { case `default`, URL, emailAddress }
enum PlatformAutocapitalization { case never, words, sentences }

enum PlatformTitleDisplayMode { case automatic, inline, large }

extension View {
    func keyboardType(_ type: PlatformKeyboardType) -> some View { self }
    func textInputAutocapitalization(_ style: PlatformAutocapitalization?) -> some View { self }
    func navigationBarTitleDisplayMode(_ mode: PlatformTitleDisplayMode) -> some View { self }

    /// macOS has no full-screen cover; a sheet is the nearest presentation.
    func fullScreenCover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }

    func fullScreenCover<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item, onDismiss: onDismiss, content: content)
    }
}

// Haptics: Macs have no Taptic engine for apps, so the feedback generators are no-ops there.
// Call sites keep using the UIKit names unchanged.
final class UIImpactFeedbackGenerator {
    enum FeedbackStyle { case light, medium, heavy, soft, rigid }
    init(style: FeedbackStyle) {}
    func prepare() {}
    func impactOccurred() {}
    func impactOccurred(intensity: CGFloat) {}
}

final class UINotificationFeedbackGenerator {
    enum FeedbackType { case success, warning, error }
    init() {}
    func prepare() {}
    func notificationOccurred(_ type: FeedbackType) {}
}

final class UISelectionFeedbackGenerator {
    init() {}
    func prepare() {}
    func selectionChanged() {}
}
#endif

/// A navigation stack on iOS. On Mac the list reports selections to a sibling reader instead of
/// pushing, so the stack (which reserves a title-bar-sized band at the top) is left out.
struct PlatformNavigationStack<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if os(macOS)
        content()
        #else
        NavigationStack { content() }
        #endif
    }
}

/// A NavigationStack, or just the content when a parent already provides one (the Entries list
/// beside the reader shares one stack, so both toolbars sit in a single bar).
struct OptionalNavigationStack<Content: View>: View {
    var enabled: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if os(macOS)
        content()
        #else
        if enabled { NavigationStack { content() } } else { content() }
        #endif
    }
}

/// Resigns the text-input focus (hides the keyboard on iOS).
@MainActor func dismissKeyboard() {
    #if os(iOS)
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    #else
    NSApp.keyWindow?.makeFirstResponder(nil)
    #endif
}

/// Presents the system share sheet for `items`.
@MainActor func presentShareSheet(items: [Any]) {
    #if os(iOS)
    presentShareSheet(items: items, from: nil, rect: nil)
    #else
    guard let window = NSApp.keyWindow, let view = window.contentView else { return }
    // Anchored where the pointer is (the row or button just used), not at the window's corner.
    let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
    NSSharingServicePicker(items: items)
        .show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    #endif
}

#if os(iOS)
/// Presents the share sheet from `anchor`'s own window, on top of anything already presented
/// there, anchored at `rect` in `anchor` (a popover on iPad and an opened iPhone Duo needs a
/// source). Without an anchor it uses the foreground scene's key window. It used to present from
/// the first scene's root view controller: the wrong window with several open, nothing at all
/// while a sheet was up, and no popover source where one is required.
@MainActor func presentShareSheet(items: [Any], from anchor: UIView?, rect: CGRect?, onFinish: (() -> Void)? = nil) {
    let window = anchor?.window ?? UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }?
        .keyWindow
    guard var presenter = window?.rootViewController else { return }
    while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
    let av = UIActivityViewController(activityItems: items, applicationActivities: nil)
    if let onFinish { av.completionWithItemsHandler = { _, _, _, _ in onFinish() } }
    if let popover = av.popoverPresentationController {
        let source = anchor ?? presenter.view!
        popover.sourceView = source
        popover.sourceRect = rect ?? CGRect(x: source.bounds.midX, y: source.bounds.midY, width: 1, height: 1)
    }
    presenter.present(av, animated: true)
}
#endif

extension View {
    /// Fades a horizontal scroll row out at both ends, so a row cut off by a column's edge reads
    /// as scrollable instead of cropped. The rows already pad their content by 16 pt, so at rest
    /// the fade falls on that padding.
    func horizontalEdgeFade(_ width: CGFloat = 16) -> some View {
        mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: width)
            }
        }
    }
}

extension Color {
    /// The system hairline/separator color on both platforms.
    static var platformSeparator: Color {
        #if os(iOS)
        Color(.separator)
        #else
        Color(nsColor: .separatorColor)
        #endif
    }
}

extension View {
    /// A wheel date picker on iPhone/iPad; the standard field style on Mac.
    @ViewBuilder func platformWheelDatePicker() -> some View {
        #if os(iOS)
        datePickerStyle(.wheel)
        #else
        datePickerStyle(.field)
        #endif
    }
}
