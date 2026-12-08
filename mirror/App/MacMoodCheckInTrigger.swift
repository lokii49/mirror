#if os(macOS)
import SwiftUI
import SwiftData
import AppKit

/// Opens the mood check-in by itself on Mac (3.1.10, backlog 19, owner option C, 2026-12-07): at
/// the check-in time when MirrorNotes is in front, else the first time it comes back after it.
///
/// - "In front" = MirrorNotes is the active app and its main window is the key window: not the
///   menu bar alone, a New Entry window, Settings or another sheet. It never brings the app
///   forward or reopens a closed main window: opening it later counts as coming back.
/// - Never over typing (an editable text view has the keyboard: Write, an entry being edited,
///   Ask's question): it waits until the keyboard is let go or you leave the page, checked on a
///   page change and every 30 seconds while waiting. The reminder banner shows meanwhile.
/// - Not on a visit opened by a widget, control or notification link (owner, 2026-12-07): only
///   the check-in time itself asks then; the next return does.
/// - Once a day and not when a mood is logged today (`MoodCheckInPrompt`). When MirrorNotes is
///   in front the reminder banner is held back (`MirrorNotificationDelegate`), so the banner
///   and the sheet never show for the same moment.
/// - The sheet is the existing one: setting `MoodCheckInPresenter.pending` lets ContentView
///   present it once no other sheet is up, and stamp the day.
struct MacMoodCheckInTrigger: ViewModifier {
    let destination: MacDestination
    /// Onboarded, not a UI-test run (unless a capture asks for it), no What's New waiting.
    let ready: Bool

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("moodCheckInEnabled") private var enabled: Bool = true
    @AppStorage("moodCheckInHour") private var hour: Int = 9
    @AppStorage("moodCheckInMinute") private var minute: Int = 0
    @State private var appLock = AppLock.shared
    /// Due, but MirrorNotes wasn't free (typing in Write, another window key, locked).
    @State private var waiting = false

    private struct TimeKey: Equatable {
        let enabled: Bool, hour: Int, minute: Int, ready: Bool
    }

    func body(content: Content) -> some View {
        content
            // The check-in time itself, every day, while the main window is open.
            .task(id: TimeKey(enabled: enabled, hour: hour, minute: minute, ready: ready)) {
                guard enabled, ready else { return }
                while !Task.isCancelled {
                    guard let next = MoodCheckInPrompt.nextTime(after: Date(), hour: hour, minute: minute) else { return }
                    do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) } catch { return }
                    attempt()
                }
            }
            // Coming back: the app activated, or the main window opened again.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { attemptSoon() }
            }
            .onAppear { attemptSoon() }
            // Any return to the app (a click from another app, unlock, wake), whatever the scene does.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                attemptSoon()
            }
            // A visit opened by a widget or notification link ends when MirrorNotes stops being active.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                MoodCheckInPresenter.shared.openedByLink = false
            }
            // Back to the main window from Settings, a New Entry window or a sheet while waiting.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if waiting, let window = note.object as? NSWindow, window === MacMainWindow.existing { attemptSoon() }
            }
            // What's New closed, or onboarding finished.
            .onChange(of: ready) { _, isReady in
                if isReady { attemptSoon() }
            }
            // Left the page while waiting: once it's gone (its editor lets go of the keyboard
            // only as it leaves, so not at once).
            .onChange(of: destination) { _, _ in
                if waiting { attemptSoon() }
            }
            .onChange(of: appLock.hidesContent) { _, hidden in
                if !hidden { attempt(onReturn: true) }
            }
            .task(id: waiting) {
                while waiting, !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    attempt()
                }
            }
    }

    /// After coming back, once the window has settled and the legacy check-in migration (its own
    /// Task on app-active) has landed, as iPhone waits.
    private func attemptSoon() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            attempt(onReturn: true)
        }
    }

    /// `onReturn`: coming back, a page change, a window or lock change. Not when this visit was
    /// opened by a widget or notification link (`MoodCheckInPresenter.openedByLink`): the person
    /// came for that. The check-in time itself, and the retries while typing, still ask.
    private func attempt(onReturn: Bool = false) {
        // `waiting` stays: a check-in time that found someone typing still asks once they stop.
        if onReturn, MoodCheckInPresenter.shared.openedByLink { return }
        let now = Date()
        // Shown on another device today ("Not now" on the iPhone): not again here.
        guard ready, enabled, !MoodCheckInPresenter.shared.pending,
              MoodCheckInPrompt.isDue(now: now, hour: hour, minute: minute,
                                      shownToday: MoodCheckInShownDay.isShownToday(now: now)) else {
            waiting = false
            return
        }
        // Not in front: the next activation (or the window opening) tries again.
        guard NSApp.isActive else {
            waiting = false
            return
        }
        guard Self.canShowNow else {
            waiting = true
            return
        }
        waiting = false
        guard !MoodCheckInPrompt.hasMoodToday(context: modelContext, now: now) else { return }
        MoodCheckInPresenter.shared.pending = true
    }

    /// MirrorNotes is in front and free for the sheet: active, the main window key and on screen,
    /// not locked, and nobody typing (an editable text view has the keyboard: Write's editor, an
    /// entry being edited, Ask's question; search fields use the field editor and don't count).
    /// The reminder banner is held back exactly when this holds (`macCheckInHandledInApp`), so a
    /// moment gets the sheet or the banner, never neither: someone who leaves Write focused all
    /// day still gets the banner, and the sheet once they stop typing.
    static var canShowNow: Bool {
        guard NSApp.isActive, let main = MacMainWindow.existing, main.isVisible, !main.isMiniaturized,
              main.isKeyWindow, !AppLock.shared.hidesContent else { return false }
        if let text = main.firstResponder as? NSTextView, text.isEditable, !text.isFieldEditor { return false }
        return true
    }
}

extension MirrorNotificationDelegate {
    /// The in-app trigger can show the sheet right now (`MacMoodCheckInTrigger.canShowNow`), so
    /// it owns the moment (the sheet, or nothing when a mood is logged) and the banner is held back.
    /// Otherwise (typing, another window or sheet, hidden, locked) the banner shows.
    static var macCheckInHandledInApp: Bool {
        MacMoodCheckInTrigger.canShowNow
    }
}
#endif
