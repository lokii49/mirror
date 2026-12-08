#if os(macOS) && DEBUG
import SwiftUI
import SwiftData
import AppKit
import SceneKit
import PDFKit

// DEBUG-only: renders the Mac UI to PNGs from inside the app, then quits. Run the app binary with
//   --macSnapshot --macSnapshotDir=/some/dir
// It uses an in-memory store and a throwaway encryption key (see MirrorEncryption.debugEphemeralKey
// and MirrorModelContainer.defaultConfiguration), so no real journal data or Keychain item is touched.
// Capturing the app's own window needs no Screen Recording permission.

enum MacSnapshot {
    /// The appearance the harness runs in: `--macSnapshotDark`, `--macSnapshotLight` (App Store
    /// captures, which must not follow a Mac that switches to dark at sunset), else the system's.
    static var harnessAppearance: String {
        if CommandLine.arguments.contains("--macSnapshotDark") { return "dark" }
        if CommandLine.arguments.contains("--macSnapshotLight") { return "light" }
        return "system"
    }

    static var isRequested: Bool { CommandLine.arguments.contains("--macSnapshot") }

    static var outputDirectory: URL {
        let prefix = "--macSnapshotDir="
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix(prefix) }) {
            return URL(fileURLWithPath: String(arg.dropFirst(prefix.count)), isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("mirror-mac-snapshots", isDirectory: true)
    }

    /// Re-applied before every capture: the app refreshes the plan and appearance on its own.
    @MainActor
    static func applyOverrides() {
        if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--macSnapshotTier=") }),
           let tier = SubscriptionTier(rawValue: String(arg.dropFirst("--macSnapshotTier=".count))) {
            SubscriptionService.shared.debugSetTier(tier)
        }
        if CommandLine.arguments.contains("--macSnapshotDark") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// Settings > Appearance preferences: Write and the reader at other sizes and widths, changed
    /// while the screens are open (the live-update path), then put back.
    @MainActor
    static func prefsPass(mainWindow: () -> NSWindow?, go: (String) -> Void) async {
        let defaults = UserDefaults.standard
        func set(_ size: Double, _ width: String, font: String = "serif") {
            defaults.set(size, forKey: MacPrefs.sizeKey)
            defaults.set(width, forKey: MacPrefs.widthKey)
            defaults.set(font, forKey: MacPrefs.fontKey)
        }
        set(22, "wide")
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "8a-write-22-wide")
        set(14, "narrow")
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "8b-write-14-narrow")
        go("entries")
        try? await Task.sleep(for: .seconds(1.5))
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "8c-reader-14-narrow")
        set(22, "wide")
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "8d-reader-22-wide")
        set(18, "comfortable")
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "8e-reader-18-comfortable")
        go("write")
        try? await Task.sleep(for: .seconds(1.5))
        defaults.removeObject(forKey: MacPrefs.sizeKey)
        defaults.removeObject(forKey: MacPrefs.widthKey)
        defaults.removeObject(forKey: MacPrefs.fontKey)
    }

    private static func describeMenus(_ label: String) {
        NSLog("MacSnapshot: [%@] app active = %@, key window = %@", label, NSApp.isActive ? "yes" : "no", NSApp.keyWindow != nil ? "yes" : "no")
        NSApp.mainMenu?.update()
        // SwiftUI refreshes item states as a menu opens; do that for the menus we read.
        for menu in NSApp.mainMenu?.items ?? [] { menu.submenu?.delegate?.menuNeedsUpdate?(menu.submenu!) }
        guard let menus = NSApp.mainMenu?.items else { return }
        NSLog("MacSnapshot: menu bar = %@", menus.map(\.title).joined(separator: " | "))
        for menu in menus where ["File", "Format", "Go"].contains(menu.title) {
            for item in menu.submenu?.items ?? [] {
                let mods = item.keyEquivalentModifierMask
                let keys = (mods.contains(.control) ? "⌃" : "") + (mods.contains(.option) ? "⌥" : "") + (mods.contains(.shift) ? "⇧" : "") + (mods.contains(.command) ? "⌘" : "") + (item.keyEquivalent == "\r" ? "↩" : item.keyEquivalent)
                NSLog("MacSnapshot: [%@] %@ > %@ %@ %@%@", label, menu.title, item.isSeparatorItem ? "—" : item.title, item.isSeparatorItem ? "" : keys, item.isEnabled ? "" : "(disabled)", item.state == .on ? " ✓" : "")
            }
        }
    }

    /// The File and Go menus as the app really builds them, in Write and in the reader, and the
    /// New Entry in New Window item.
    @MainActor
    static func menusPass(mainWindow: () -> NSWindow?, go: (String) -> Void) async {
        mainWindow()?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .seconds(2))
        describeMenus("write")
        go("entries")
        try? await Task.sleep(for: .seconds(1.5))
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(2))
        describeMenus("reader")
        if let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
           let index = file.items.firstIndex(where: { $0.title.hasSuffix("Pin Entry") }) {
            NSLog("MacSnapshot: pin item = %@ enabled=%@", file.items[index].title, file.items[index].isEnabled ? "yes" : "no")
            file.performActionForItem(at: index)
            try? await Task.sleep(for: .seconds(1))
            describeMenus("after-pin")
        }
        let before = NSApp.windows.filter(\.isVisible).count
        if let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
           let index = file.items.firstIndex(where: { $0.title == "New Entry in New Window" }) {
            file.performActionForItem(at: index)
        }
        try? await Task.sleep(for: .seconds(2.5))
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) }
        NSLog("MacSnapshot: windows %d -> %d", before, windows.count)
        if let fresh = windows.first(where: { $0 !== mainWindow() }) {
            NSLog("MacSnapshot: new window size = %@", NSStringFromSize(fresh.frame.size))
            capture(fresh, name: "9-new-entry-window")
            try? await Task.sleep(for: .seconds(3))
            capture(fresh, name: "9b-new-entry-window-later")
            fresh.setContentSize(NSSize(width: 900, height: 820))
            try? await Task.sleep(for: .seconds(2))
            capture(fresh, name: "9c-new-entry-window-resized")
        }
    }

    /// The quick-capture popover in an ordinary window (a menu bar panel can't be captured the
    /// same way), saved through the same model the popover uses.
    @MainActor
    static func quickCapturePass(context: ModelContext) async {
        let model = MacQuickCaptureModel.shared
        if CommandLine.arguments.contains("--macSnapshotQuickAlign") {
            let host = NSHostingController(rootView: MacQuickCaptureView().environment(\.modelContext, context).modelContainer(context.container))
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.borderless]
            window.setContentSize(NSSize(width: 400, height: 420))
            window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            model.text = ""
            try? await Task.sleep(for: .seconds(2))
            capture(window, name: "q-empty")
            model.text = "What's on your mind?"
            try? await Task.sleep(for: .seconds(1.5))
            capture(window, name: "q-typed")
            return
        }
        model.text = "Left the meeting early and felt relieved, which says something. Want to write about it properly tonight."
        model.mood = "Hopeful"
        let host = NSHostingController(rootView: MacQuickCaptureView().environment(\.modelContext, context).modelContainer(context.container))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.backgroundColor = .clear
        window.setContentSize(NSSize(width: 400, height: 420))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "10-quick-capture")

        model.showAllMoods = true
        try? await Task.sleep(for: .seconds(1))
        capture(window, name: "10b-quick-capture-all-moods")
        model.showAllMoods = false
        NSApp.appearance = NSAppearance(named: .aqua)
        try? await Task.sleep(for: .seconds(1))
        capture(window, name: "10d-quick-capture-light")
        NSApp.appearance = nil

        let before = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? -1
        let saved = model.save(in: context)
        let after = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? -1
        NSLog("MacSnapshot: quick capture saved = %@, entries %d -> %d, draft cleared = %@", saved ? "yes" : "no", before, after, model.text.isEmpty ? "yes" : "no")
        try? await Task.sleep(for: .seconds(1.5))
        capture(window, name: "10c-quick-capture-saved")
        model.text = ""
        let blocked = model.save(in: context)
        NSLog("MacSnapshot: quick capture empty save blocked = %@", blocked ? "no" : "yes")
    }

    /// Mac-vs-iPhone parity checks, one section per surface, each reading real state.
    @MainActor
    static func parityPass(context: ModelContext, mainWindow: () -> NSWindow?, go: (String) -> Void) async {
        mainWindow()?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        go("write")
        try? await Task.sleep(for: .seconds(2))

        // Write: the entry date sheet.
        NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "openDate"])
        try? await Task.sleep(for: .seconds(1.5))
        let popover = NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") }
        NSLog("MacSnapshot: date popover presented = %@ size = %@", popover != nil ? "yes" : "no", NSStringFromSize(popover?.frame.size ?? .zero))
        capture(popover ?? mainWindow(), name: "11-write-date-popover")

        // The popover's rule for combining a picked day with the chosen time.
        do {
            let cal = Calendar.current
            let now = cal.date(bySettingHour: 15, minute: 30, second: 0, of: Date())!
            let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
            let evening = cal.date(bySettingHour: 21, minute: 15, second: 0, of: now)!
            let a = MacEntryDatePopover.combining(day: yesterday, time: evening, now: now)
            let b = MacEntryDatePopover.combining(day: now, time: evening, now: now)
            NSLog("MacSnapshot: date combine: yesterday keeps 21:15 = %@, today at a later time is held to now = %@",
                  (cal.isDate(a, inSameDayAs: yesterday) && cal.component(.hour, from: a) == 21 && cal.component(.minute, from: a) == 15) ? "yes" : "no",
                  b == now ? "yes" : "no")
        }
        // Change the date the way the popover does and save; read the stored entry back.
        let target = Calendar.current.date(byAdding: .day, value: -3, to: Date())!
        NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "setDate", "date": target])
        try? await Task.sleep(for: .seconds(1))
        capture(mainWindow(), name: "11b-write-date-changed")
        NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "save"])
        try? await Task.sleep(for: .seconds(2))
        let all = (try? context.fetch(FetchDescriptor<Entry>())) ?? []
        if let saved = all.first(where: { $0.text.hasPrefix("Slow morning. I made coffee") }) {
            let sameDay = Calendar.current.isDate(saved.createdAt, inSameDayAs: target)
            NSLog("MacSnapshot: saved entry on chosen day = %@, weekIdentifier matches = %@", sameDay ? "yes" : "no", saved.weekIdentifier == DateHelpers.weekIdentifier(for: target) ? "yes" : "no")
        } else {
            NSLog("MacSnapshot: saved entry not found")
        }

        // Entries calendar in Year mode (and Month, for comparison).
        for mode in ["Year", "Month"] {
            UserDefaults.standard.set(mode, forKey: "heatmapMode")
            go("entries")
            try? await Task.sleep(for: .seconds(1.5))
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["calendar": true])
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "13-calendar-\(mode.lowercased())")
        }
        UserDefaults.standard.removeObject(forKey: "heatmapMode")
        NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["calendar": false])

        // The photo viewer, opened from Write's photo tile.
        go("write"); try? await Task.sleep(for: .seconds(2))
        NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "openPhoto"])
        try? await Task.sleep(for: .seconds(2))
        let viewer = mainWindow()?.attachedSheet
        NSLog("MacSnapshot: photo viewer presented = %@ size = %@", viewer != nil ? "yes" : "no", NSStringFromSize(viewer?.frame.size ?? .zero))
        capture(viewer ?? mainWindow(), name: "15-photo-viewer")
        if let viewer { mainWindow()?.endSheet(viewer) }
        try? await Task.sleep(for: .seconds(1))

        // Export a real entry to PDF and read it back.
        if let first = (try? context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])))?.first {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-parity-export.pdf")
            try? FileManager.default.removeItem(at: url)
            let wrote = MacEntryExport.writePDF(for: first, to: url)
            let doc = PDFDocument(url: url)
            let text = doc?.string ?? ""
            NSLog("MacSnapshot: pdf written = %@, pages = %d, contains entry text = %@", wrote ? "yes" : "no", doc?.pageCount ?? 0, text.contains(String(first.text.prefix(12))) ? "yes" : "no")
        }
        for dest in ["write", "entries", "today", "ask"] {
            go(dest)
            try? await Task.sleep(for: .seconds(1))
            NSLog("MacSnapshot: window title on %@ = %@", dest, mainWindow()?.title ?? "none")
        }

        // Entries: keyboard navigation with real key events.
        go("entries")
        try? await Task.sleep(for: .seconds(2))
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(1.5))
        if let window = mainWindow() {
            func key(_ code: UInt16, _ chars: String, to target: NSWindow? = nil) {
                let w = target ?? window
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                                    isARepeat: false, keyCode: code) { w.sendEvent(event) }
                }
            }
            key(125, "\u{F701}"); try? await Task.sleep(for: .seconds(0.6))
            key(125, "\u{F701}"); try? await Task.sleep(for: .seconds(0.6))
            key(126, "\u{F700}"); try? await Task.sleep(for: .seconds(0.6))
            capture(window, name: "12-entries-keyboard-moved")
            let before = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? -1
            key(51, "\u{7F}"); try? await Task.sleep(for: .seconds(1.5))
            NSLog("MacSnapshot: delete key shows confirmation = %@", window.attachedSheet != nil ? "yes" : "no")
            capture(window.attachedSheet ?? window, name: "12c-entries-delete-confirm")
            if let sheet = window.attachedSheet { key(53, "\u{1b}", to: sheet) }
            try? await Task.sleep(for: .seconds(1.5))
            let after = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? -1
            NSLog("MacSnapshot: after Esc entries %d -> %d, dialog closed = %@", before, after, window.attachedSheet == nil ? "yes" : "no")
            key(36, "\r"); try? await Task.sleep(for: .seconds(1.5))
            capture(window, name: "12b-entries-return-edits")
        }
    }

    /// Opens Settings the way a user does (the app menu item), captures every tab, then checks a
    /// sheet opened from a settings row, the Appearance choice, and closing and reopening.
    @MainActor
    static func settingsPass(mainWindow: () -> NSWindow?) async {
        UserDefaults.standard.set("general", forKey: "macSettingsTab")

        func openSettings() async {
            // Key focus may sit in a window from an earlier step; make the main window key first.
            mainWindow()?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .seconds(1))
            var opened = false
            if let appMenu = NSApp.mainMenu?.items.first?.submenu {
                for (index, item) in appMenu.items.enumerated() where item.keyEquivalent == "," {
                    appMenu.performActionForItem(at: index)
                    opened = true
                }
            }
            if !opened {
                NSLog("MacSnapshot: no Settings menu item (menu items: %d)", NSApp.mainMenu?.items.count ?? -1)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            try? await Task.sleep(for: .seconds(2))
        }
        func settingsWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && abs($0.frame.width - 720) < 1 } }

        await openSettings()
        for tab in MacSettingsTab.visible {
            UserDefaults.standard.set(tab.rawValue, forKey: "macSettingsTab")
            try? await Task.sleep(for: .seconds(1.5))
            capture(settingsWindow(), name: "5-settings-\(tab.rawValue)")
        }
        NSLog("MacSnapshot: settings window title = %@", settingsWindow()?.title ?? "none")

        // Rapid switching exercises hosting-view updates that settled screenshots miss.
        // The window and traffic-light positions must remain fixed throughout every tab.
        if let window = settingsWindow() {
            let frame = window.frame
            let closeFrame = window.standardWindowButton(.closeButton)?.frame
            var stable = true
            var samples = 0
            for _ in 0..<3 {
                for tab in MacSettingsTab.visible {
                    UserDefaults.standard.set(tab.rawValue, forKey: "macSettingsTab")
                    for _ in 0..<3 {
                        try? await Task.sleep(for: .milliseconds(30))
                        samples += 1
                        stable = stable && window.frame == frame
                            && window.standardWindowButton(.closeButton)?.frame == closeFrame
                            && window.title == String(localized: "Settings")
                    }
                }
            }
            NSLog("MacSnapshot: rapid settings switching geometry/title = %@ (%d samples)", stable ? "PASS" : "FAIL", samples)
        }

        // A sheet opened from a settings row (General > Voice transcription language), closed by Escape.
        UserDefaults.standard.set("general", forKey: "macSettingsTab")
        try? await Task.sleep(for: .seconds(1.5))
        if let window = settingsWindow() {
            window.makeKeyAndOrderFront(nil)
            let pressed = pressElement(labelContaining: "transcription language", in: window.contentView)
            NSLog("MacSnapshot: pressed settings row = %@", pressed ? "yes" : "no")
            try? await Task.sleep(for: .seconds(1.5))
            let sheet = window.attachedSheet
            NSLog("MacSnapshot: settings row sheet presented = %@", sheet != nil ? "yes" : "no")
            capture(sheet ?? window, name: "5b-settings-row-sheet")
            if let sheet { sendEscape(to: sheet) }
            try? await Task.sleep(for: .seconds(1.5))
            NSLog("MacSnapshot: settings row sheet closed by Escape = %@", window.attachedSheet == nil ? "yes" : "no")
        }

        // The Appearance choice, written the way the control does, reaches both windows.
        UserDefaults.standard.set("appearance", forKey: "macSettingsTab")
        UserDefaults.standard.set("dark", forKey: "mirrorAppearanceMode")
        try? await Task.sleep(for: .seconds(2))
        capture(settingsWindow(), name: "5c-settings-chose-dark")
        capture(mainWindow(), name: "5d-main-chose-dark")
        UserDefaults.standard.set(Self.harnessAppearance, forKey: "mirrorAppearanceMode")
        switch Self.harnessAppearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": break
        default: NSApp.appearance = nil
        }

        // Close and reopen: the board's chrome must come back.
        settingsWindow()?.performClose(nil)
        try? await Task.sleep(for: .seconds(1.5))
        NSLog("MacSnapshot: settings closed = %@", settingsWindow() == nil ? "yes" : "no")
        await openSettings()
        capture(settingsWindow(), name: "5e-settings-reopened")
        NSLog("MacSnapshot: settings reopened title = %@", settingsWindow()?.title ?? "none")
    }

    @MainActor
    static func capture(_ window: NSWindow?, name: String) {
        applyOverrides()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Let activation land before the window-server capture, or the first capture of a run shows
        // inactive (grey) traffic lights.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        window?.displayIfNeeded()
        guard let window, let view = window.contentView?.superview ?? window.contentView else {
            NSLog("MacSnapshot: no window for %@", name)
            return
        }
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        // Window-server capture of our own window (shows vibrancy/sidebar content that
        // cacheDisplay can skip). Loaded dynamically because the symbol is deprecated.
        typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
            let fn = unsafeBitCast(sym, to: WindowImageFn.self)
            if let cg = fn(.null, 1 << 3, CGWindowID(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue() {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: outputDirectory.appendingPathComponent("\(name)-ws.png"))
                    NSLog("MacSnapshot: wrote %@-ws.png (%dx%d)", name, cg.width, cg.height)
                }
            }
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: outputDirectory.appendingPathComponent("\(name).png"))
            NSLog("MacSnapshot: wrote %@.png (%dx%d)", name, rep.pixelsWide, rep.pixelsHigh)
        }
    }

    /// Once per launch: a main window reopened mid-run (the check-in "reopen" case) appears again
    /// and would start a second run over the first.
    @MainActor private static var started = false

    @MainActor
    static func run(context: ModelContext) async {
        guard !started else { return }
        started = true
        if MacEditorSelfTest.isRequested {
            let lines = MacEditorSelfTest.run()
            try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            try? lines.joined(separator: "\n").write(to: outputDirectory.appendingPathComponent("editor-selftest.txt"), atomically: true, encoding: .utf8)
            for line in lines { NSLog("%@", line) }
            NSApp.terminate(nil)
            return
        }
        if (try? context.fetch(FetchDescriptor<UserProfile>()))?.isEmpty ?? true {
            let profile = UserProfile()
            profile.onboardingComplete = true
            context.insert(profile)
        }
        SampleData.seed(into: context)
        if CommandLine.arguments.contains("--macSnapshotStore") {
            // App Store captures: the French i18n test entries stay out, so an English listing's
            // "You also wrote" can't quote one of them.
            for entry in (try? context.fetch(FetchDescriptor<Entry>())) ?? [] where entry.tags.contains("i18n") {
                context.delete(entry)
            }
            try? context.save()
        }
        try? context.save()

        applyOverrides()
        UserDefaults.standard.set(Self.harnessAppearance, forKey: "mirrorAppearanceMode")

        func mainWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && abs($0.frame.width - 720) > 1 } ?? NSApp.windows.first { $0.isVisible }
        }
        func go(_ destination: String) {
            NotificationCenter.default.post(name: .mirrorMacNavigate, object: nil, userInfo: ["destination": destination])
        }

        try? await Task.sleep(for: .seconds(3))
        // The board's window size, regardless of any saved frame.
        mainWindow()?.setContentSize(NSSize(width: 1280, height: 800))
        try? await Task.sleep(for: .seconds(1))
        if CommandLine.arguments.contains("--macSnapshotFiltersOnly") {
            go("entries")
            try? await Task.sleep(for: .seconds(1))
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["filters": true])
            try? await Task.sleep(for: .seconds(1))
            capture(mainWindow()?.sheets.first ?? mainWindow(), name: "archive-filter-controls")
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil,
                                            userInfo: ["filters": false, "filterMoods": ["Content", "Anxious"]])
            try? await Task.sleep(for: .seconds(1))
            capture(mainWindow(), name: "archive-active-filters")
            NSApp.terminate(nil)
            return
        }
        // Entry links: the second-newest entry links to the newest, whose reader shows Linked from.
        if CommandLine.arguments.contains("--macSnapshotLinksOnly") {
            let all = (try? context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
            // The oldest entry links to the six newest and every pinned one, so whichever the list
            // opens first shows Linked from.
            if let source = all.last {
                let targets = (Array(all.prefix(6)) + all.filter(\.isPinned)).filter { $0.id != source.id }
                let length = (source.text as NSString).length
                let ranges = targets.enumerated().map { index, target in
                    InlineStyleRange(location: min(index, max(0, length - 1)), length: 1, bold: false, italic: false,
                                     underline: false, strikethrough: false, highlightIndex: nil,
                                     linkURL: EntryLinks.urlString(for: target.id))
                }
                source.inlineStyleData = try? JSONEncoder().encode(InlineStyleDocument(ranges: ranges))
                try? context.save()
                NSLog("MacSnapshot: links from 1 entry to %d", ranges.count)
            }
            go("entries")
            try? await Task.sleep(for: .seconds(1.5))
            NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
            try? await Task.sleep(for: .seconds(2.5))
            capture(mainWindow(), name: "links-target")
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // Patterns and Year in Review over the sample journal.
        if CommandLine.arguments.contains("--macSnapshotPatternsOnly") {
            go("patterns")
            try? await Task.sleep(for: .seconds(2.5))
            capture(mainWindow(), name: "patterns")
            go("review")
            try? await Task.sleep(for: .seconds(2.5))
            capture(mainWindow(), name: "review")
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // The check-in opening by itself (backlog 19, option C). Needs --testMoodCheckInPrompt.
        // Today's entries go into a kept-out collection and today's check-ins are removed, so no
        // mood is logged; the check-in time is set to the next minute. Cases: front (on Today at
        // the time: sheet), write (typing in Write: none, then leaving Write: sheet), back (hidden
        // at the time: none, then back: sheet), switch (another app in front, window visible: same),
        // reopen (main window closed: none, reopened: sheet), logged (a check-in today: none).
        if let scenario = CommandLine.arguments.first(where: { $0.hasPrefix("--macSnapshotCheckInOnly=") })?
            .split(separator: "=").last.map(String.init) {
            // The main window itself: after a reopen, mainWindow() can land on a small helper window.
            func checkInWindow() -> NSWindow? { MacMainWindow.existing ?? mainWindow() }
            // Closing the main window cancels this task, and a cancelled Task.sleep returns at once.
            func pause(_ seconds: Double) async {
                await withCheckedContinuation { done in
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() }
                }
            }
            let start = Calendar.current.startOfDay(for: Date())
            let today = (try? context.fetch(FetchDescriptor<Entry>(predicate: #Predicate { $0.createdAt >= start }))) ?? []
            if let kept = try? JournalOrganizationStore.createCollection(name: "Synthetic kept out", keepOutOfInsights: true, in: context) {
                try? JournalOrganizationStore.move(today, to: kept.id, in: context)
            }
            for checkIn in (try? context.fetch(FetchDescriptor<MoodCheckIn>(predicate: #Predicate { $0.createdAt >= start }))) ?? [] {
                context.delete(checkIn)
            }
            if scenario == "logged" { context.insert(MoodCheckIn(mood: "Content")) }
            try? context.save()
            NSUbiquitousKeyValueStore.default.removeObject(forKey: MoodCheckInShownDay.cloudKey)
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: MoodCheckInShownDay.key)
            defaults.removeObject(forKey: MoodCheckInShownDay.legacyKey)
            defaults.set(true, forKey: "moodCheckInEnabled")
            // The next whole minute, at least 20 s away.
            let fire = Calendar.current.nextDate(after: Date().addingTimeInterval(20), matching: DateComponents(second: 0),
                                                 matchingPolicy: .nextTime) ?? Date().addingTimeInterval(60)
            let parts = Calendar.current.dateComponents([.hour, .minute], from: fire)
            func report(_ label: String) {
                let main = checkInWindow()
                NSLog("CHECKIN %@ %@: sheet=%d active=%d key=%d bannerHeld=%d shown=%@", scenario, label,
                      main?.attachedSheet != nil ? 1 : 0, NSApp.isActive ? 1 : 0, main?.isKeyWindow == true ? 1 : 0,
                      MirrorNotificationDelegate.macCheckInHandledInApp ? 1 : 0,
                      MoodCheckInShownDay.isShownToday(shownAt: defaults.double(forKey: MoodCheckInShownDay.key),
                                                       legacyDay: nil, now: Date()) ? "today" : "-")
            }
            NSApp.activate(ignoringOtherApps: true)
            checkInWindow()?.makeKeyAndOrderFront(nil)
            go(scenario == "write" ? "write" : "today")
            await pause(2)
            if scenario == "write", let main = checkInWindow() {
                func editor(in view: NSView) -> NSTextView? {
                    if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
                    for sub in view.subviews { if let found = editor(in: sub) { return found } }
                    return nil
                }
                if let text = main.contentView.flatMap(editor) { main.makeFirstResponder(text) }
            }
            // Set the time only now, so the launch's own "coming back" check finds it not yet due.
            defaults.set(parts.hour ?? 9, forKey: "moodCheckInHour")
            defaults.set(parts.minute ?? 0, forKey: "moodCheckInMinute")
            report("before")
            if scenario == "back" {
                await pause(1)
                NSApp.hide(nil)
            }
            if scenario == "switch" {
                // Another app in front, MirrorNotes' window still on screen.
                await pause(1)
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
            }
            if scenario == "reopen" {
                await pause(1)
                checkInWindow()?.close()
            }
            await pause(max(1, fire.timeIntervalSinceNow) + 5)
            report("at-time")
            if scenario == "front" || scenario == "logged" {
                capture(checkInWindow()?.attachedSheet ?? checkInWindow(), name: "checkin-\(scenario)")
            }
            if scenario == "write" {
                go("today")
                await pause(4)
                report("left-write")
                capture(checkInWindow()?.attachedSheet ?? checkInWindow(), name: "checkin-write-after")
            }
            if scenario == "switch" {
                NSApp.activate(ignoringOtherApps: true)
                checkInWindow()?.makeKeyAndOrderFront(nil)
                await pause(5)
                report("came-back")
                capture(checkInWindow()?.attachedSheet ?? checkInWindow(), name: "checkin-switch")
            }
            if scenario == "reopen" {
                MacMainWindow.bringForward()
                await pause(1)
                MacMainWindow.existing?.makeKeyAndOrderFront(nil)
                await pause(5)
                report("reopened")
                capture(checkInWindow()?.attachedSheet ?? checkInWindow(), name: "checkin-reopen")
            }
            if scenario == "back" {
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                await pause(5)
                report("came-back")
                capture(checkInWindow()?.attachedSheet ?? checkInWindow(), name: "checkin-back")
            }
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // Collections and saved views in the sidebar (backlog 18): none yet (today's sidebar), then
        // three collections and two saved views (synthetic names), a collection and a view picked
        // from the sidebar, another page with them listed, and seven collections (it scrolls).
        if CommandLine.arguments.contains("--macSnapshotSidebarOnly") {
            go("today")
            try? await Task.sleep(for: .seconds(2.5))
            capture(mainWindow(), name: "sidebar-none-today")
            go("entries")
            try? await Task.sleep(for: .seconds(2))
            capture(mainWindow(), name: "sidebar-none-entries")
            var newest = FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            newest.fetchLimit = 60
            let recent = (try? context.fetch(newest)) ?? []
            var made: [JournalCollection] = []
            for (name, icon, color) in [("Synthetic trips", "airplane", 5), ("Work notes", "briefcase", 2), ("Reading", "books.vertical", 4)] {
                if let collection = try? JournalOrganizationStore.createCollection(name: name, icon: icon, colorIndex: color, in: context) {
                    made.append(collection)
                }
            }
            if made.count == 3, recent.count >= 54 {
                try? JournalOrganizationStore.move(Array(recent[0..<14]), to: made[0].id, in: context)
                try? JournalOrganizationStore.move(Array(recent[14..<45]), to: made[1].id, in: context)
                try? JournalOrganizationStore.move(Array(recent[45..<54]), to: made[2].id, in: context)
            }
            var hard = EntryFilterCriteria()
            hard.moods = ["Anxious", "Drained"]
            hard.dateScope = .thisMonth
            let hardDays = try? JournalOrganizationStore.saveView(
                .init(name: "Hard days this month", query: "", criteria: SavedCriteria(hard), sort: "Newest First"), in: context)
            _ = try? JournalOrganizationStore.saveView(
                .init(name: "Tagged walks", query: "walk", criteria: SavedCriteria(EntryFilterCriteria()), sort: "Newest First"), in: context)
            try? await Task.sleep(for: .seconds(2))
            // Live: stay open with the rows in place, for mouse checks (drag, right-click menus).
            if CommandLine.arguments.contains("--macSnapshotSidebarLive") { return }
            capture(mainWindow(), name: "sidebar-all")
            if let trips = made.first {
                MacEntriesScope.shared.pending = .scope(.collection(trips.id))
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "sidebar-trips")
            }
            if let hardDays {
                MacEntriesScope.shared.pending = .view(hardDays.id)
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "sidebar-view")
                // Leaving the view from the sidebar: Entries shows everything, no chips.
                MacEntriesScope.shared.pending = .scope(.all)
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "sidebar-view-to-entries")
                // View, then a collection row: the view's moods and date don't ride along.
                MacEntriesScope.shared.pending = .view(hardDays.id)
                try? await Task.sleep(for: .seconds(1.5))
                if let reading = made.last {
                    MacEntriesScope.shared.pending = .scope(.collection(reading.id))
                    try? await Task.sleep(for: .seconds(2))
                    capture(mainWindow(), name: "sidebar-view-to-reading")
                }
            }
            // A typed search, then a collection row, then Entries: the search stays.
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["search": "coffee"])
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "sidebar-search")
            if let trips = made.first {
                MacEntriesScope.shared.pending = .scope(.collection(trips.id))
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "sidebar-search-to-trips")
                MacEntriesScope.shared.pending = .scope(.all)
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "sidebar-search-to-entries")
            }
            // A search-only view opened from the sidebar.
            if let walks = ((try? context.fetch(FetchDescriptor<SavedEntryView>())) ?? []).first(where: { $0.payload?.name == "Tagged walks" }) {
                MacEntriesScope.shared.pending = .view(walks.id)
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "sidebar-walks")
            }
            go("today")
            try? await Task.sleep(for: .seconds(2))
            capture(mainWindow(), name: "sidebar-today-with-library")
            for (name, color) in [("Recipes", 6), ("Dreams", 7), ("Health", 1), ("Letters never sent", 3)] {
                _ = try? JournalOrganizationStore.createCollection(name: name, colorIndex: color, in: context)
            }
            go("entries")
            try? await Task.sleep(for: .seconds(2))
            capture(mainWindow(), name: "sidebar-many")
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // Today with the streak, the week's mood and Log mood (backlog 16): as the store has it,
        // then a grounded reflection about an earlier day plus synthetic check-ins, the inspector
        // beside and over the column, and the check-in sheet from the bar button.
        if CommandLine.arguments.contains("--macSnapshotTodayOnly") {
            go("today")
            try? await Task.sleep(for: .seconds(3))
            capture(mainWindow(), name: "today-store")
            for (mood, daysAgo) in [("Content", 0), ("Anxious", 2), ("Peaceful", 4)] {
                context.insert(MoodCheckIn(mood: mood, createdAt: Date().addingTimeInterval(-Double(daysAgo) * 86_400)))
            }
            let todayID = DateHelpers.dayIdentifier(for: Date())
            for stale in ((try? context.fetch(FetchDescriptor<Insight>())) ?? []) where stale.type == .dailyNudge && stale.periodIdentifier == todayID {
                context.delete(stale)
            }
            let quoted = Entry(text: "Slow day. Nothing went wrong and I still feel flat. I'm tired more than I'm upset.", mood: "Drained", source: .typed)
            quoted.createdAt = Date().addingTimeInterval(-86_400)
            quoted.weekIdentifier = DateHelpers.weekIdentifier(for: quoted.createdAt)
            context.insert(quoted)
            context.insert(Insight(
                type: .dailyNudge,
                content: "You wrote, \"I'm tired more than I'm upset.\" That sounds like a day that asked a lot of you.",
                periodIdentifier: todayID,
                generatedByEngine: .gemma
            ))
            try? context.save()
            go("entries")
            try? await Task.sleep(for: .seconds(1))
            go("today")
            try? await Task.sleep(for: .seconds(3))
            capture(mainWindow(), name: "today-loaded")
            NotificationCenter.default.post(name: .mirrorMacDebugToggleInspector, object: nil, userInfo: ["open": true])
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "today-inspector")
            mainWindow()?.setContentSize(NSSize(width: 980, height: 700))
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "today-inspector-narrow")
            NotificationCenter.default.post(name: .mirrorMacDebugToggleInspector, object: nil, userInfo: ["open": false])
            mainWindow()?.setContentSize(NSSize(width: 1280, height: 800))
            try? await Task.sleep(for: .seconds(1))
            MoodCheckInPresenter.shared.pending = true
            try? await Task.sleep(for: .seconds(2))
            capture(mainWindow(), name: "today-log-mood")
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // Your templates: the manager with one saved (sealed, this device), then its editor.
        if CommandLine.arguments.contains("--macSnapshotTemplatesOnly") {
            CustomTemplateStore.save([CustomTemplate(title: "Synthetic check-in", text: "How did today go?\n- ")])
            let host = NSHostingController(rootView: TemplateManagerView())
            let window = NSWindow(contentViewController: host)
            window.setContentSize(NSSize(width: 480, height: 460))
            window.center(); window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1.5))
            capture(window, name: "templates-manager")
            CustomTemplateStore.erase()
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // The Write screen's header (date title, option A).
        if CommandLine.arguments.contains("--macSnapshotWriteOnly") {
            go("write")
            try? await Task.sleep(for: .seconds(2))
            capture(mainWindow(), name: "write-header")
            // Focus mode: the text and the way out.
            if CommandLine.arguments.contains("--macSnapshotWriteFocus") {
                NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "focus"])
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow(), name: "write-focus")
                NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "focus"])
                try? await Task.sleep(for: .seconds(1))
            }
            // Time for an outside check (Writing Tools in the Edit menu, via System Events).
            if CommandLine.arguments.contains("--macSnapshotWriteHold") {
                NSLog("MacSnapshot: holding write")
                try? await Task.sleep(for: .seconds(40))
            }
            // The recorder the toolbar's mic opens (no recording: that would ask for the microphone).
            if CommandLine.arguments.contains("--macSnapshotRecorder") {
                NotificationCenter.default.post(name: .mirrorMacDebugWrite, object: nil, userInfo: ["action": "openRecorder"])
                for _ in 0..<20 where mainWindow()?.sheets.first == nil { try? await Task.sleep(for: .seconds(0.25)) }
                try? await Task.sleep(for: .seconds(1))
                capture(mainWindow()?.sheets.first ?? mainWindow(), name: "write-recorder")
                try? await Task.sleep(for: .seconds(1))
                capture(mainWindow()?.sheets.first ?? mainWindow(), name: "write-recorder-2")
            }
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // The small Still Open widget's "+" (backlog 15) on the Mac: its intent, run in the app as
        // WidgetKit runs it (openAppWhenRun), with the app on Entries and on another page. Esc
        // closes the first sheet; on the second a typed word shows the first line's checklist box.
        if CommandLine.arguments.contains("--macSnapshotPlusIntentOnly") {
            func editor(in view: NSView?) -> NSTextView? {
                guard let view else { return nil }
                if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
                for sub in view.subviews { if let found = editor(in: sub) { return found } }
                return nil
            }
            for page in ["entries", "mood"] {
                go(page)
                try? await Task.sleep(for: .seconds(1.5))
                NSLog("PLUS %@ before: sheet=%@", page, mainWindow()?.sheets.first == nil ? "no" : "yes")
                _ = try? await OpenMirrorLinkIntent(URL(string: "mirror://scratch-note?start=checklist")!).perform()  // StillOpenLink.checklist (private)
                for _ in 0..<20 where mainWindow()?.sheets.first == nil { try? await Task.sleep(for: .seconds(0.25)) }
                try? await Task.sleep(for: .seconds(1))
                let sheet = mainWindow()?.sheets.first
                var texts: [(text: String, frame: NSRect)] = []
                axItems(in: sheet?.contentView, into: &texts)
                NSLog("PLUS %@ after: sheet=%@ texts=%@", page, sheet == nil ? "no" : "yes",
                      texts.prefix(8).map(\.text).joined(separator: " | "))
                capture(sheet ?? mainWindow(), name: "plus-\(page)")
                guard let sheet else { continue }
                if page == "entries" {
                    key(53, "\u{1b}", to: sheet)
                    for _ in 0..<12 where mainWindow()?.sheets.first != nil { try? await Task.sleep(for: .seconds(0.25)) }
                    NSLog("PLUS %@ closed by Esc: %@", page, mainWindow()?.sheets.first == nil ? "yes" : "no")
                } else if let text = editor(in: sheet.contentView) {
                    sheet.makeFirstResponder(text)
                    text.insertText("Milk", replacementRange: text.selectedRange())
                    try? await Task.sleep(for: .seconds(1))
                    capture(sheet, name: "plus-\(page)-typed")
                }
            }
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // The quick note into Scratch: the sheet as File › New Scratch Note opens it, then saved.
        if CommandLine.arguments.contains("--macSnapshotScratchNoteOnly") {
            go("entries")
            try? await Task.sleep(for: .seconds(1))
            ScratchNotePresenter.shared.pending = true
            for _ in 0..<20 where mainWindow()?.sheets.first == nil { try? await Task.sleep(for: .seconds(0.25)) }
            try? await Task.sleep(for: .seconds(1))
            capture(mainWindow()?.sheets.first ?? mainWindow(), name: "scratch-note-sheet")
            try? await Task.sleep(for: .seconds(1))
            capture(mainWindow()?.sheets.first ?? mainWindow(), name: "scratch-note-sheet-2")
            let saved = try? ScratchNotes.save("Gate code 4412.", in: context)
            NSLog("MacSnapshot: scratch note saved = %@, in kept-out collection = %@", saved == nil ? "no" : "yes",
                  saved.map { InsightScope(context: context).includes($0) ? "no" : "yes" } ?? "n/a")
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // Organize with a kept-out collection (Scratch) and that collection's own page.
        if CommandLine.arguments.contains("--macSnapshotOrganizeOnly") {
            go("entries")
            try? await Task.sleep(for: .seconds(1))
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["organizer": true])
            for _ in 0..<20 where mainWindow()?.sheets.first == nil { try? await Task.sleep(for: .seconds(0.25)) }
            try? await Task.sleep(for: .seconds(1))
            capture(mainWindow()?.sheets.first ?? mainWindow(), name: "organize-before-scratch")
            // The sheet appears once the window is key, which the first capture makes it.
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow()?.sheets.first ?? mainWindow(), name: "organize-before-scratch-2")
            let scratch = try? JournalOrganizationStore.addScratchCollection(in: context)
            NSLog("MacSnapshot: scratch created = %@, kept out = %@", scratch == nil ? "no" : "yes",
                  scratch?.payload?.keepsOutOfInsights == true ? "yes" : "no")
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow()?.sheets.first ?? mainWindow(), name: "organize-after-scratch")
            // The row's own navigation (value link → navigationDestination) inside the sheet.
            if let scratch {
                NotificationCenter.default.post(name: .mirrorMacDebugOpenCollection, object: scratch.id)
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow()?.sheets.first ?? mainWindow(), name: "organize-pushed-scratch")
            }
            if let scratch {
                let host = NSHostingController(rootView: NavigationStack { CollectionSettingsView(collection: scratch) }
                    .environment(\.modelContext, context).modelContainer(context.container))
                let window = NSWindow(contentViewController: host)
                window.setContentSize(NSSize(width: 480, height: 420))
                window.center(); window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1.5))
                capture(window, name: "collection-settings-scratch")
                window.close()
            }
            // A coloured collection (3.1.10): its page with the picker, the New collection sheet,
            // and the Entries chip bar with it picked.
            if let trips = try? JournalOrganizationStore.createCollection(name: "Synthetic trips", icon: "airplane",
                                                                          colorIndex: 6, in: context) {
                let host = NSHostingController(rootView: NavigationStack { CollectionSettingsView(collection: trips) }
                    .environment(\.modelContext, context).modelContainer(context.container))
                let window = NSWindow(contentViewController: host)
                window.setContentSize(NSSize(width: 480, height: 760))
                window.center(); window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1.5))
                capture(window, name: "collection-settings-colored")
                window.close()
                let organize = NSWindow(contentViewController: NSHostingController(rootView: OrganizationManagerSheet()
                    .environment(\.modelContext, context).modelContainer(context.container)))
                organize.setContentSize(NSSize(width: 480, height: 560))
                organize.center(); organize.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1.5))
                capture(organize, name: "organize-colored")
                organize.close()
                let sheet = NSHostingController(rootView: NewCollectionSheet { _ in }
                    .environment(\.modelContext, context).modelContainer(context.container))
                let sheetWindow = NSWindow(contentViewController: sheet)
                sheetWindow.setContentSize(NSSize(width: 460, height: 640))
                sheetWindow.center(); sheetWindow.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1.5))
                capture(sheetWindow, name: "new-collection-sheet")
                sheetWindow.close()
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["organizer": false])
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["collection": trips.id])
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow(), name: "collections-bar-colored")
                // Ask inside one collection (backlog 13): the menu in Ask's title bar.
                SampleData.seedAskSample(into: context)
                go("ask")
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "ask-scope-all")
                NotificationCenter.default.post(name: .mirrorMacDebugAskScope, object: trips.id)
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow(), name: "ask-scope-trips")
            }
            NSApp.terminate(nil)
            // With the sheet's stack pushed, terminate didn't always end the run.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        if CommandLine.arguments.contains("--macSnapshotSearchOnly") {
            go("entries")
            try? await Task.sleep(for: .seconds(1))
            for (name, query) in [("archive-search", "coffee -zzzz"), ("archive-invalid-filter", "has:video")] {
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["search": query])
                try? await Task.sleep(for: .seconds(1))
                capture(mainWindow(), name: name)
            }
            // Reader opened from a word search: Best Match list, marked words and the match bar.
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["search": "coffee"])
            try? await Task.sleep(for: .seconds(1))
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["selectFirstResult": true])
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "archive-reader-matches")
            // Long synthetic entry whose first match is below the fold: the reader
            // must scroll to it, then step to the second one.
            let filler = (1...40).map { "Synthetic paragraph \($0) about an ordinary afternoon at home." }
            let lines = Array(filler[0..<25]) + ["The lighthouse was closed for the season."]
                + Array(filler[25...]) + ["Walked back past the lighthouse at dusk."]
            let long = Entry(text: lines.joined(separator: "\n"), mood: "Calm")
            long.createdAt = Date().addingTimeInterval(-30 * 86_400)
            context.insert(long)
            try? context.save()
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["search": "lighthouse"])
            try? await Task.sleep(for: .seconds(1))
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["selectFirstResult": true])
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "archive-reader-scrolled")
            NotificationCenter.default.post(name: .mirrorDebugReaderNextMatch, object: nil)
            try? await Task.sleep(for: .seconds(1))
            capture(mainWindow(), name: "archive-reader-next")
            // Search matches, filters hide everything: offer to search without filters.
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["filterMoods": ["Anxious"]])
            try? await Task.sleep(for: .seconds(1.5))
            capture(mainWindow(), name: "archive-relax-filters")
            // Collections: bar, active chip, filtered list, organizer sheet.
            NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil,
                                            userInfo: ["search": "", "filterMoods": [String]()])
            if let trips = try? JournalOrganizationStore.createCollection(name: "Synthetic trips", icon: "airplane", colorIndex: 6, in: context) {
                _ = try? JournalOrganizationStore.createCollection(name: "Work notes", icon: "briefcase", colorIndex: 2, in: context)
                let sample = Array(((try? context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []).prefix(2))
                try? JournalOrganizationStore.move(sample, to: trips.id, in: context)
                try? await Task.sleep(for: .seconds(1))
                capture(mainWindow(), name: "collections-bar")
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["collection": trips.id])
                try? await Task.sleep(for: .seconds(1))
                capture(mainWindow(), name: "collections-filtered")
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["organizer": true])
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow()?.sheets.first ?? mainWindow(), name: "collections-organizer")
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["organizer": false])
                // A saved word search with Newest First must open in Newest First (month
                // sections), not switch to Best Match.
                _ = try? JournalOrganizationStore.saveView(.init(name: "Coffee newest", query: "coffee",
                                                                  criteria: SavedCriteria(EntryFilterCriteria()), sort: "Newest First"), in: context)
                try? await Task.sleep(for: .seconds(1))
                NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["applySavedViewNamed": "Coffee newest"])
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow(), name: "saved-view-keeps-sort")
            }
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--macSnapshotQuickCaptureOnly") {
            await quickCapturePass(context: context)
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--macSnapshotNightlyCheck") {
            let cal = Calendar.current
            func at(_ h: Int, _ m: Int = 0, daysAgo: Int = 0) -> Date {
                let base = cal.date(byAdding: .day, value: -daysAgo, to: Date())!
                return cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            }
            let cases: [(String, Bool)] = [
                ("2am", mirrorApp.macNightlyIsDue(now: at(2), lastRun: nil)),
                ("3:30am never run", mirrorApp.macNightlyIsDue(now: at(3, 30), lastRun: nil)),
                ("3:30am ran yesterday", mirrorApp.macNightlyIsDue(now: at(3, 30), lastRun: at(4, daysAgo: 1))),
                ("4am already ran 3:10", mirrorApp.macNightlyIsDue(now: at(4), lastRun: at(3, 10))),
                ("5:59am not run today", mirrorApp.macNightlyIsDue(now: at(5, 59), lastRun: at(23, daysAgo: 1))),
                ("6am", mirrorApp.macNightlyIsDue(now: at(6), lastRun: nil)),
                ("2pm", mirrorApp.macNightlyIsDue(now: at(14), lastRun: nil)),
            ]
            for (name, due) in cases { NSLog("MacSnapshot: nightly due [%@] = %@", name, due ? "yes" : "no") }
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--macSnapshotOnboardingOnly") {
            let profiles = (try? context.fetch(FetchDescriptor<UserProfile>())) ?? []
            profiles.first?.onboardingComplete = false
            try? context.save()
            try? await Task.sleep(for: .seconds(2))
            for step in 0...3 {
                NotificationCenter.default.post(name: .mirrorMacDebugOnboardingStep, object: nil, userInfo: ["step": step])
                try? await Task.sleep(for: .seconds(1.2))
                let sheet = mainWindow()?.attachedSheet
                NSLog("MacSnapshot: onboarding step %d sheet = %@", step, NSStringFromSize(sheet?.frame.size ?? .zero))
                capture(sheet ?? mainWindow(), name: "14-onboarding-\(step)")
            }
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--macSnapshotParityOnly") {
            await parityPass(context: context, mainWindow: mainWindow, go: go)
            NSApp.terminate(nil)
            return
        }
        // Mouse and keys on the Insights pages (backlog 20): the Mood timeline chart under a real
        // pointer (moves the cursor: run only when the Mac is idle), its arrow keys, Esc and range
        // keys, Ask's Esc, and the hover tint on a Digest button.
        if CommandLine.arguments.contains("--macSnapshotInsightsInputOnly") {
            await insightsInputPass(context: context, mainWindow: mainWindow, go: go)
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // Tab order on the Insights pages (backlog 20), with Keyboard navigation on.
        if CommandLine.arguments.contains("--macSnapshotTabOnly") {
            await tabPass(context: context, mainWindow: mainWindow, go: go)
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        // One New Entry window (backlog 21): File > New Entry in New Window twice, then close and
        // once more. Logs how many New Entry windows are open after each step.
        if CommandLine.arguments.contains("--macSnapshotNewEntryOnly") {
            mainWindow()?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .seconds(2))
            func newEntryWindows() -> [NSWindow] {
                NSApp.windows.filter { $0.isVisible && $0.identifier?.rawValue.hasPrefix("new-entry") == true }
            }
            func choose() {
                guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
                      let index = file.items.firstIndex(where: { $0.title == "New Entry in New Window" }) else {
                    NSLog("NEWENTRY no menu item"); return
                }
                file.performActionForItem(at: index)
            }
            func saveEnabled() -> String {
                guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
                      let item = file.items.first(where: { $0.title == "Save Entry" }) else { return "missing" }
                file.update()
                return item.isEnabled ? "yes" : "no"
            }
            // Control: File > Save Entry with text in the main window's Write page.
            NotificationCenter.default.post(name: .mirrorMacNewEntrySeeded, object: nil, userInfo: ["text": "Synthetic main window text"])
            try? await Task.sleep(for: .seconds(2.5))
            NSLog("NEWENTRY main window save item enabled: %@ (key=%@)", saveEnabled(), NSApp.keyWindow === mainWindow() ? "main" : "other")
            choose()
            try? await Task.sleep(for: .seconds(2.5))
            NSLog("NEWENTRY after-first: %d", newEntryWindows().count)
            mainWindow()?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            choose()
            try? await Task.sleep(for: .seconds(2.5))
            let open = newEntryWindows()
            NSLog("NEWENTRY after-second: %d key=%@", open.count, open.first?.isKeyWindow == true ? "new-entry" : "other")
            let windowMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Window" })?.submenu
            NSLog("NEWENTRY window-menu-item: %@", windowMenu?.items.contains(where: { $0.title == "New Entry" }) == true ? "yes" : "no")
            open.first?.performClose(nil)
            try? await Task.sleep(for: .seconds(1.5))
            NSLog("NEWENTRY after-close: %d", newEntryWindows().count)
            choose()
            try? await Task.sleep(for: .seconds(2.5))
            NSLog("NEWENTRY after-reopen: %d", newEntryWindows().count)
            // Its draft: typed, closed, reopened = still there; saved (Command-Return), reopened = empty.
            func editorText(_ w: NSWindow?) -> String {
                var out: [(text: String, frame: NSRect)] = []
                axItems(in: w?.contentView, into: &out)
                return out.map(\.text).first(where: { $0.contains("Synthetic draft") }) ?? ""
            }
            if let w = newEntryWindows().first {
                w.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1))
                for ch in "Synthetic draft" { key(0, String(ch), to: w) }
                try? await Task.sleep(for: .seconds(1.5))
                NSLog("NEWENTRY typed: %@", editorText(w).isEmpty ? "no" : "yes")
                w.performClose(nil)
                try? await Task.sleep(for: .seconds(1.5))
                choose()
                try? await Task.sleep(for: .seconds(2.5))
                let back = newEntryWindows().first
                NSLog("NEWENTRY reopened has draft: %@", editorText(back).isEmpty ? "no" : "yes")
                if let back, let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
                   let save = file.items.firstIndex(where: { $0.title == "Save Entry" }) {
                    NSApp.activate(ignoringOtherApps: true)
                    back.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(1))
                    NSLog("NEWENTRY key is new entry: %@", NSApp.keyWindow === back ? "yes" : "no")
                    file.update()
                    NSLog("NEWENTRY save item enabled: %@", file.items[save].isEnabled ? "yes" : "no")
                    // Command-Return from the shell (a real key event, as a person would press it).
                    NSLog("NEWENTRY READY-SAVE")
                    try? await Task.sleep(for: .seconds(2))
                }
                try? await Task.sleep(for: .seconds(2.5))
                NSLog("NEWENTRY after save open: %d", newEntryWindows().count)
                if newEntryWindows().isEmpty { choose(); try? await Task.sleep(for: .seconds(2.5)) }
                NSLog("NEWENTRY after save reopened empty: %@", editorText(newEntryWindows().first).isEmpty ? "yes" : "no")
            }
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
            return
        }
        if CommandLine.arguments.contains("--macSnapshotMenusOnly") {
            await menusPass(mainWindow: mainWindow, go: go)
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--macSnapshotSettingsOnly") {
            await settingsPass(mainWindow: mainWindow)
            NSApp.terminate(nil)
            return
        }
        if CommandLine.arguments.contains("--macSnapshotUIPolishOnly") {
            for page in ["report", "mood"] {
                go(page)
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "6-\(page)")
                if page == "report", let window = mainWindow() {
                    window.makeKeyAndOrderFront(nil)
                    for (key, code) in [("\u{f702}", UInt16(123)), ("\u{f703}", UInt16(124))] {
                        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, characters: key, charactersIgnoringModifiers: key,
                                                       isARepeat: false, keyCode: code) {
                            // Use the application's normal dispatch path, like the Entries
                            // keyboard checks; calling NSWindow directly bypasses shortcuts.
                            NSApp.sendEvent(event)
                            try? await Task.sleep(for: .milliseconds(300))
                            capture(window, name: "6-report-key-\(code)")
                        }
                    }
                }
            }
            await settingsPass(mainWindow: mainWindow)
            NSApp.terminate(nil)
            return
        }
        capture(mainWindow(), name: "1-write")
        if CommandLine.arguments.contains("--macSnapshotPrefs") {
            await prefsPass(mainWindow: mainWindow, go: go)
            if CommandLine.arguments.contains("--macSnapshotPrefsOnly") { NSApp.terminate(nil); return }
        }
        if CommandLine.arguments.contains("--macSnapshotPanel") {
            NotificationCenter.default.post(name: .mirrorMacDebugOpenFormatPanel, object: nil)
            try? await Task.sleep(for: .seconds(1.5))
            for (index, window) in NSApp.windows.filter({ $0.isVisible && $0 !== mainWindow() }).enumerated() {
                capture(window, name: "1b-panel-\(index)")
            }
        }

        go("entries")
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "2-entries-list")

        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "3-entries-reader")

        NotificationCenter.default.post(name: .mirrorMacDebugOpenEditor, object: nil)
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "3b-editor")

        // Edge states of the Entries screen.
        let all = (try? context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
        if let first = all.first { first.isPinned = true; try? context.save() }
        NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["calendar": true])
        try? await Task.sleep(for: .seconds(1.5))
        capture(mainWindow(), name: "2b-pinned-calendar")
        NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["calendar": false, "search": "zzzzqq-no-match"])
        try? await Task.sleep(for: .seconds(1.5))
        capture(mainWindow(), name: "2c-no-results")
        NotificationCenter.default.post(name: .mirrorMacDebugEntriesState, object: nil, userInfo: ["search": ""])
        try? await Task.sleep(for: .seconds(1))

        // An entry removed behind the reader's back (another device's delete arriving by sync).
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(1.5))
        if let open = (try? context.fetch(FetchDescriptor<Entry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])))?.first {
            context.delete(open)
            try? context.save()
        }
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "3d-external-delete")
        NSLog("MacSnapshot: external delete survived")

        // Deleting the entry open in the reader must not crash or leave a stale reader.
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(1.5))
        let beforeCount = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? -1
        NotificationCenter.default.post(name: .mirrorMacDebugConfirmDelete, object: nil)
        try? await Task.sleep(for: .seconds(2))
        let afterCount = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? -1
        NSLog("MacSnapshot: delete check %d -> %d", beforeCount, afterCount)
        capture(mainWindow(), name: "3c-after-delete")

        // Today with whatever state the data so far produces (no reflection seeded yet).
        go("today")
        try? await Task.sleep(for: .seconds(3))
        capture(mainWindow(), name: "4a-insights-unseeded")

        // Today: a loaded reflection, past reflections, and the inspector.
        SampleData.seedTodayReflection(into: context)
        SampleData.seedPastNudges(into: context)
        // A grounded reflection (synthetic text) in the shape the Gemma path saves, with the entry it quotes.
        let todayID = DateHelpers.dayIdentifier(for: Date())
        for stale in ((try? context.fetch(FetchDescriptor<Insight>())) ?? []) where stale.type == .dailyNudge && stale.periodIdentifier == todayID {
            context.delete(stale)
        }
        let quoted = Entry(text: "Slow day. Nothing went wrong and I still feel flat. I'm tired more than I'm upset.", mood: "Drained", source: .typed)
        quoted.createdAt = Date().addingTimeInterval(-86_400)
        quoted.weekIdentifier = DateHelpers.weekIdentifier(for: quoted.createdAt)
        context.insert(quoted)
        context.insert(Insight(
            type: .dailyNudge,
            content: "You wrote, \"I'm tired more than I'm upset.\" That sounds like a day that asked a lot of you.",
            periodIdentifier: todayID,
            generatedByEngine: .gemma
        ))
        try? context.save()
        go("today")
        try? await Task.sleep(for: .seconds(3))
        capture(mainWindow(), name: "4-insights")
        NotificationCenter.default.post(name: .mirrorMacDebugToggleInspector, object: nil, userInfo: ["open": true])
        try? await Task.sleep(for: .seconds(1.5))
        capture(mainWindow(), name: "4b-inspector")
        mainWindow()?.setContentSize(NSSize(width: 980, height: 700))
        try? await Task.sleep(for: .seconds(1.5))
        capture(mainWindow(), name: "4c-inspector-narrow")
        mainWindow()?.setContentSize(NSSize(width: 1280, height: 800))
        // Inspector "Open" → Entries with that entry selected in the reader.
        NotificationCenter.default.post(name: .mirrorMacOpenEntry, object: nil, userInfo: ["id": quoted.id])
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "4d-open-from-inspector")
        // Follow-up chip → Write with the question already in the entry.
        NotificationCenter.default.post(name: .mirrorMacNewEntrySeeded, object: nil, userInfo: ["text": "Can you say more about \u{201C}Nothing went wrong and I still feel flat\u{201D}?\n"])
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "4e-chip-write")
        // The reader with the day's reflection and related entries (design review 2026-10-21):
        // the newest entry is the one the seeded reflection is about, so open it now that it exists.
        go("entries")
        try? await Task.sleep(for: .seconds(1.5))
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(3))
        capture(mainWindow(), name: "3e-reader-reflection")
        go("today")
        NotificationCenter.default.post(name: .mirrorMacDebugToggleInspector, object: nil, userInfo: ["open": false])
        try? await Task.sleep(for: .seconds(1))

        // Insights sub-pages (no boards: the shared title bar around the existing content).
        SampleData.seedWeeklyDigestSample(into: context)
        SampleData.seedPriorWeekDigestSample(into: context)
        SampleData.seedMonthlyReportSample(into: context)
        SampleData.seedAskSample(into: context)
        for page in ["digest", "report", "mood", "ask", "brain"] {
            go(page)
            try? await Task.sleep(for: .seconds(3))
            capture(mainWindow(), name: "6-\(page)")
            if page == "brain" {
                try? await Task.sleep(for: .seconds(2))
                capture(mainWindow(), name: "6-brain-3d-later")
                await brainInputChecks()
                NotificationCenter.default.post(name: .mirrorMacDebugBrainDimension, object: nil, userInfo: ["is3D": false])
                try? await Task.sleep(for: .seconds(1.5))
                capture(mainWindow(), name: "6-brain-2d")
            }
        }

        // The first capture of a run (1-write) is taken before macOS lets the app become the active app, so its
        // traffic lights are grey. Write again now that the app is active: this is the one for store screenshots.
        go("write")
        try? await Task.sleep(for: .seconds(2))
        capture(mainWindow(), name: "9-write-active")

        // Entries as a store screenshot: the seed also holds French voice-note samples (language tests) and
        // entries tagged with the sample marker, which would show as "#__sample__". Drop both, then show the
        // list with the newest entry open in the reader.
        let seeded = (try? context.fetch(FetchDescriptor<Entry>())) ?? []
        for entry in seeded {
            if entry.tags.contains("french") { context.delete(entry); continue }
            entry.tags.removeAll { $0 == SampleData.sampleTag }
        }
        try? context.save()
        go("entries")
        try? await Task.sleep(for: .seconds(2.5))
        NotificationCenter.default.post(name: .mirrorMacDebugSelectFirstEntry, object: nil)
        try? await Task.sleep(for: .seconds(2.5))
        capture(mainWindow(), name: "10-entries-store")

        // Go > Log Mood… presents the check-in sheet. Opt-in (--macSnapshotMood): it pops a modal
        // over the window, which is disruptive when the capture run is watched.
        if CommandLine.arguments.contains("--macSnapshotMood") {
            MoodCheckInPresenter.shared.pending = true
            try? await Task.sleep(for: .seconds(2))
            NSLog("MacSnapshot: mood sheet presented = %@", mainWindow()?.attachedSheet != nil ? "yes" : "no")
            capture(mainWindow()?.attachedSheet ?? mainWindow(), name: "4f-log-mood")
            if let sheet = mainWindow()?.attachedSheet { mainWindow()?.endSheet(sheet) }
            try? await Task.sleep(for: .seconds(1))
        }
        await settingsPass(mainWindow: mainWindow)

        if !CommandLine.arguments.contains("--macSnapshotHold") { NSApp.terminate(nil) }
    }
}

extension Notification.Name {
    /// userInfo["step"]: jumps the onboarding flow to that step.
    static let mirrorMacDebugOnboardingStep = Notification.Name("mirror.mac.debug.onboardingStep")
    /// userInfo["action"]: "openDate", "setDate" (+ "date"), "save". Drives Write from the harness.
    static let mirrorMacDebugWrite = Notification.Name("mirror.mac.debug.write")
    static let mirrorMacDebugBrainSheet = Notification.Name("mirror.mac.debug.brainSheet")
    static let mirrorMacDebugBrainDimension = Notification.Name("mirror.mac.debug.brainDimension")
    static let mirrorMacDebugToggleInspector = Notification.Name("mirror.mac.debug.toggleInspector")
    static let mirrorMacDebugConfirmDelete = Notification.Name("mirror.mac.debug.confirmDelete")
    static let mirrorMacDebugOpenFormatPanel = Notification.Name("mirror.mac.debug.openFormatPanel")
    static let mirrorMacDebugOpenEditor = Notification.Name("mirror.mac.debug.openEditor")
    static let mirrorMacDebugSelectFirstEntry = Notification.Name("mirror.mac.debug.selectFirstEntry")
}
#endif

#if os(macOS) && DEBUG
// MARK: - Editor self-test

/// Drives the real Mac editor (text view, coordinator, codec) through typing and commands and
/// checks the documents it would save. Run with `--macEditorSelfTest`; prints PASS/FAIL lines.
enum MacEditorSelfTest {
    static var isRequested: Bool { CommandLine.arguments.contains("--macEditorSelfTest") }

    private final class Box {
        var text: String
        var style: Data?
        var inline: Data?
        var canUndo = false
        var canRedo = false
        var active: NoteParagraphTextStyle = .body
        var flags = InlineStyleSet()
        var command: NoteTextCommand?
        var revision = 0
        /// Set to bind the editor the way Write does on Mac: the whole stored text here, the
        /// editor seeing its body (`NoteEditorCodec.editorBody`).
        var full: String?
        var lastSet: (text: String, body: String)?
        var photoCount = 0
        /// Pictures the editor handed to Write (drop, paste), one array per hand-off.
        var attached: [[Data]] = []
        init(text: String, style: Data? = nil, inline: Data? = nil) { self.text = text; self.style = style; self.inline = inline }
    }

    @MainActor
    private static func makeEditor(_ box: Box, takesPhotos: Bool = false) -> (MirrorNSTextView, NoteEditorTextView.Coordinator) {
        let view = NoteEditorTextView(
            text: Binding(
                get: { box.full.map { NoteEditorCodec.editorBody(of: $0, lastSet: box.lastSet) } ?? box.text },
                set: { body in
                    guard let full = box.full else { box.text = body; return }
                    let text = NoteEditorCodec.text(settingEditorBody: body, in: full, photoCount: box.photoCount)
                    box.lastSet = (text, body)
                    box.full = text
                }),
            textStyleData: Binding(get: { box.style }, set: { box.style = $0 }),
            inlineStyleData: Binding(get: { box.inline }, set: { box.inline = $0 }),
            photoDataArray: .constant([]),
            command: Binding(get: { box.command }, set: { box.command = $0 }),
            commandRevision: Binding(get: { box.revision }, set: { box.revision = $0 }),
            isFocused: .constant(false),
            activeParagraphStyle: Binding(get: { box.active }, set: { box.active = $0 }),
            activeInlineStyles: Binding(get: { box.flags }, set: { box.flags = $0 }),
            showFormattingPanel: .constant(false),
            canUndo: Binding(get: { box.canUndo }, set: { box.canUndo = $0 }),
            canRedo: Binding(get: { box.canRedo }, set: { box.canRedo = $0 }),
            fontChoiceRaw: .constant(WritingFontChoice.system.rawValue),
            panelState: FormattingPanelState(),
            onPhotoTapped: nil,
            onDropPhotos: takesPhotos ? { photos, _ in box.attached.append(photos) } : nil
        )
        let coordinator = NoteEditorTextView.Coordinator(parent: view)
        let textView = NoteEditorTextView.makeConfiguredTextView(coordinator: coordinator)
        // An undo manager needs a window.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = textView
        textView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        return (textView, coordinator)
    }

    private static func styles(_ data: Data?) -> [String] {
        NoteEditorCodec.decodeTextStyleDocument(data)?.paragraphStyles.map(\.rawValue) ?? []
    }
    private static func ranges(_ data: Data?) -> [InlineStyleRange] {
        NoteEditorCodec.decodeInlineStyleDocument(data)?.ranges ?? []
    }

    @MainActor
    static func run() -> [String] {
        var out: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            out.append("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : " — " + detail())")
        }

        // 1. A paragraph style applies to the selected paragraph and is saved.
        do {
            let box = Box(text: "Title line\nsecond")
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 2, length: 0))
            c.apply(.heading, to: tv)
            check("heading on first paragraph", styles(box.style) == ["heading", "body"], "\(styles(box.style))")
            check("text unchanged by styling", box.text == "Title line\nsecond", box.text)
        }

        // 1b. Dragging a checklist line (owner, 2026-11-06): down past the next line, then back up.
        do {
            let style = NoteEditorCodec.encodeTextStyleData(models: [
                .init(style: .checklistUnchecked), .init(style: .checklistUnchecked), .init(style: .checklistChecked),
            ], entryFont: .system)
            let box = Box(text: "Milk\nEggs\nBread", style: style)
            let (_, c) = makeEditor(box)
            c.moveParagraph(startingAt: 0, toParagraphAt: 11)          // Milk onto Bread's line
            check("drag moves the line down", box.text == "Eggs\nBread\nMilk", box.text)
            check("its checklist state moves with it", styles(box.style) == ["checklistUnchecked", "checklistChecked", "checklistUnchecked"], "\(styles(box.style))")
            c.moveParagraph(startingAt: 11, toParagraphAt: 0)          // and back to the top
            check("drag moves the line up", box.text == "Milk\nEggs\nBread", box.text)
            c.moveParagraph(startingAt: 0, toParagraphAt: 2)           // onto itself: nothing
            check("a drop on its own line changes nothing", box.text == "Milk\nEggs\nBread", box.text)
        }

        // 2. Inline bold on a selection is saved as a logical range; toggling again removes it.
        do {
            let box = Box(text: "Title line\nsecond")
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 11, length: 6))
            c.apply(.bold, to: tv)
            check("bold range", ranges(box.inline).map { [$0.location, $0.length] } == [[11, 6]] && ranges(box.inline).first?.bold == true, "\(ranges(box.inline))")
            c.apply(.bold, to: tv)
            check("bold toggles off", box.inline == nil, "\(ranges(box.inline))")
        }

        // 2b. Notes-like inline styling. A caret with no selection sets the style for what is typed
        // next; a second press stops it; the buttons' state follows the caret; mixed selections
        // go all-on; Undo reverts.
        do {
            // Bold with the caret only, then type.
            let box = Box(text: "plain ")
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 6, length: 0))
            c.apply(.bold, to: tv)
            check("caret bold: button reports on", box.flags.bold, "\(box.flags)")
            tv.insertText("abc", replacementRange: tv.selectedRange())
            check("caret bold: typed text is bold", ranges(box.inline).map { [$0.location, $0.length] } == [[6, 3]] && ranges(box.inline).first?.bold == true, "\(ranges(box.inline))")
            // Still bold while typing on; press again to stop, type plain.
            check("caret bold: still on after typing", box.flags.bold, "\(box.flags)")
            c.apply(.bold, to: tv)
            check("caret bold: second press reports off", !box.flags.bold, "\(box.flags)")
            tv.insertText("xyz", replacementRange: tv.selectedRange())
            check("caret bold: text after the second press is plain", ranges(box.inline).map { [$0.location, $0.length] } == [[6, 3]], "\(ranges(box.inline))")
            // The caret moving into bold text reports bold, and back out reports plain.
            tv.setSelectedRange(NSRange(location: 8, length: 0))
            check("caret inside bold text reports bold", box.flags.bold, "\(box.flags)")
            tv.setSelectedRange(NSRange(location: 2, length: 0))
            check("caret in plain text reports plain", !box.flags.bold, "\(box.flags)")
        }
        do {
            // Underline and italic with the caret only.
            let box = Box(text: "")
            let (tv, c) = makeEditor(box)
            c.apply(.underline, to: tv)
            check("caret underline: button reports on", box.flags.underline, "\(box.flags)")
            tv.insertText("under", replacementRange: tv.selectedRange())
            check("caret underline: typed text is underlined", ranges(box.inline).first?.underline == true && ranges(box.inline).first?.length == 5, "\(ranges(box.inline))")
            c.apply(.italic, to: tv)
            tv.insertText("both", replacementRange: tv.selectedRange())
            let last = ranges(box.inline).last
            check("caret italic stacks on underline", last?.italic == true && last?.underline == true, "\(ranges(box.inline))")
        }
        do {
            // A selection that is partly bold goes all bold on the first press, plain on the second, and Undo restores.
            let box = Box(text: "one two three")
            let (tv, c) = makeEditor(box)
            // One click is one undo step; the run loop does not turn over inside this test.
            func click(_ command: NoteTextCommand) {
                tv.undoManager?.beginUndoGrouping(); c.apply(command, to: tv); tv.undoManager?.endUndoGrouping()
            }
            tv.undoManager?.groupsByEvent = false
            tv.setSelectedRange(NSRange(location: 0, length: 3))
            click(.bold)
            tv.setSelectedRange(NSRange(location: 0, length: 7))
            click(.bold)
            check("mixed selection goes all bold", ranges(box.inline).map { [$0.location, $0.length] } == [[0, 7]], "\(ranges(box.inline))")
            click(.bold)
            check("all-bold selection goes plain", box.inline == nil, "\(ranges(box.inline))")
            c.apply(.undo, to: tv)
            check("undo brings the bold back", ranges(box.inline).map { [$0.location, $0.length] } == [[0, 7]], "\(ranges(box.inline))")
        }
        do {
            // Typing at the end of bold text continues it, like Notes.
            let box = Box(text: "bold")
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 0, length: 4))
            c.apply(.bold, to: tv)
            tv.setSelectedRange(NSRange(location: 4, length: 0))
            tv.insertText("er", replacementRange: tv.selectedRange())
            check("typing after bold text continues the bold", ranges(box.inline).map { [$0.location, $0.length] } == [[0, 6]], "\(ranges(box.inline))")
        }

        // 3. Return at the end of a styled paragraph continues that style; typing lands in it.
        do {
            let box = Box(text: "Title line\nsecond", style: try? JSONEncoder().encode(NoteTextStyleDocument(
                paragraphStyles: [.heading, .body], indentLevels: nil, fontChoices: ["system", "system"])))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 10, length: 0))
            tv.insertNewline(nil)
            tv.insertText("abc", replacementRange: tv.selectedRange())
            check("return continues heading", box.text == "Title line\nabc\nsecond", box.text)
            check("styles after return", styles(box.style) == ["heading", "heading", "body"], "\(styles(box.style))")
        }

        // 4. A list continues on Return, including an empty trailing item that iOS also stores.
        do {
            let box = Box(text: "one")
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 3, length: 0))
            c.apply(.bulletedList, to: tv)
            tv.setSelectedRange(NSRange(location: 3, length: 0))
            tv.insertNewline(nil)
            check("list text", box.text == "one\n", box.text.debugDescription)
            check("empty trailing list item stored", styles(box.style) == ["bulletedList", "bulletedList"], "\(styles(box.style))")
            tv.insertText("two", replacementRange: tv.selectedRange())
            check("typed second item", box.text == "one\ntwo" && styles(box.style) == ["bulletedList", "bulletedList"], "\(box.text.debugDescription) \(styles(box.style))")
        }

        // 5. Backspace joining two paragraphs keeps the preceding paragraph's style.
        do {
            let box = Box(text: "Head\nbody", style: try? JSONEncoder().encode(NoteTextStyleDocument(
                paragraphStyles: [.heading, .body], indentLevels: nil, fontChoices: ["system", "system"])))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 5, length: 0))
            tv.deleteBackward(nil)
            check("merged text", box.text == "Headbody", box.text)
            check("merge keeps preceding style", styles(box.style) == ["heading"], "\(styles(box.style))")
        }

        // 6. Undo reverses a formatting change.
        do {
            let box = Box(text: "undo me")
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 0, length: 4))
            c.apply(.italic, to: tv)
            check("italic applied", ranges(box.inline).first?.italic == true, "\(ranges(box.inline))")
            check("can undo", box.canUndo)
            c.apply(.undo, to: tv)
            check("undo removes italic", ranges(tv.textStorage.map { NoteEditorCodec.extractInlineStyleData(from: $0) } ?? nil).isEmpty)
        }

        // 7. Stored documents survive load → save unchanged (iOS-authored fixture).
        do {
            let styleDoc = try? JSONEncoder().encode(NoteTextStyleDocument(
                paragraphStyles: [.title, .body, .numberedList, .numberedList, .checklistUnchecked],
                indentLevels: [0, 0, 0, 1, 0], fontChoices: Array(repeating: "system", count: 5)))
            let inlineDoc = try? JSONEncoder().encode(InlineStyleDocument(ranges: [
                InlineStyleRange(location: 6, length: 4, bold: true, italic: false, underline: true, strikethrough: false, highlightIndex: 1, linkURL: nil, textColorIndex: nil)]))
            let box = Box(text: "Title\nbody text\nstep one\nsub step\ntodo", style: styleDoc, inline: inlineDoc)
            let (tv, c) = makeEditor(box)
            // Touch the document without changing it.
            tv.setSelectedRange(NSRange(location: 3, length: 0))
            tv.insertText("x", replacementRange: tv.selectedRange())
            tv.deleteBackward(nil)
            check("untouched documents round trip", box.style == styleDoc || styles(box.style) == styles(styleDoc), "\(styles(box.style)) vs \(styles(styleDoc))")
            check("indent preserved", NoteEditorCodec.decodeTextStyleDocument(box.style)?.indentLevels == [0, 0, 0, 1, 0], "\(String(describing: NoteEditorCodec.decodeTextStyleDocument(box.style)?.indentLevels))")
            check("inline preserved", ranges(box.inline).map { [$0.location, $0.length] } == [[6, 4]] && ranges(box.inline).first?.highlightIndex == 1, "\(ranges(box.inline))")
            _ = c
        }

        func doc(_ styles: [NoteParagraphTextStyle], indents: [Int]? = nil) -> Data? {
            try? JSONEncoder().encode(NoteTextStyleDocument(paragraphStyles: styles, indentLevels: indents, fontChoices: Array(repeating: "system", count: styles.count)))
        }

        // 9. Return on an empty list item leaves the list.
        do {
            let box = Box(text: "one\n", style: doc([.bulletedList, .bulletedList]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 4, length: 0))
            tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            check("return on empty item keeps text", box.text == "one\n", box.text.debugDescription)
            check("return on empty item exits the list", styles(box.style) == ["bulletedList"], "\(styles(box.style))")
        }

        // 10. Backspace at the start of a list item removes the list style first.
        do {
            let box = Box(text: "a\nb", style: doc([.bulletedList, .bulletedList]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 2, length: 0))
            tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            check("backspace keeps text", box.text == "a\nb", box.text)
            check("backspace turns the item into body", styles(box.style) == ["bulletedList", "body"], "\(styles(box.style))")
        }

        // 11. Tab and Shift-Tab change a list item's level.
        do {
            let box = Box(text: "a\nb", style: doc([.bulletedList, .bulletedList]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 3, length: 0))
            tv.doCommand(by: #selector(NSResponder.insertTab(_:)))
            check("tab indents", NoteEditorCodec.decodeTextStyleDocument(box.style)?.indentLevels == [0, 1], "\(String(describing: NoteEditorCodec.decodeTextStyleDocument(box.style)?.indentLevels))")
            tv.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
            check("shift-tab outdents", NoteEditorCodec.decodeTextStyleDocument(box.style)?.indentLevels == nil, "\(String(describing: NoteEditorCodec.decodeTextStyleDocument(box.style)?.indentLevels))")
        }

        // 12. Checklist commands.
        do {
            let box = Box(text: "a\nb\nc", style: doc([.checklistUnchecked, .checklistChecked, .checklistUnchecked]))
            let (tv, c) = makeEditor(box)
            c.apply(.checkAllItems, to: tv)
            check("check all", styles(box.style) == ["checklistChecked", "checklistChecked", "checklistChecked"], "\(styles(box.style))")
            c.apply(.uncheckAllItems, to: tv)
            check("uncheck all", styles(box.style) == ["checklistUnchecked", "checklistUnchecked", "checklistUnchecked"], "\(styles(box.style))")
        }
        do {
            // "c" is bold; it must stay bold at its new offset (audit item 3).
            let bold = InlineStyleRange(location: 4, length: 1, bold: true, italic: false, underline: false, strikethrough: false, highlightIndex: nil)
            let box = Box(text: "a\nb\nc", style: doc([.checklistUnchecked, .checklistChecked, .checklistUnchecked]),
                          inline: try? JSONEncoder().encode(InlineStyleDocument(ranges: [bold])))
            let (tv, c) = makeEditor(box)
            c.apply(.deleteCheckedItems, to: tv)
            check("delete checked removes the row", box.text == "a\nc" && styles(box.style) == ["checklistUnchecked", "checklistUnchecked"], "\(box.text.debugDescription) \(styles(box.style))")
            check("delete checked keeps bold on a kept row", ranges(box.inline).map { [$0.location, $0.length] } == [[2, 1]], "\(ranges(box.inline))")
        }
        do {
            // "x" is bold and moves to the bottom with its row.
            let bold = InlineStyleRange(location: 0, length: 1, bold: true, italic: false, underline: false, strikethrough: false, highlightIndex: nil)
            let box = Box(text: "x\ny\nz", style: doc([.checklistChecked, .checklistUnchecked, .checklistUnchecked]),
                          inline: try? JSONEncoder().encode(InlineStyleDocument(ranges: [bold])))
            let (tv, c) = makeEditor(box)
            c.apply(.sortCheckedToBottom, to: tv)
            check("sort checked to bottom", box.text == "y\nz\nx" && styles(box.style) == ["checklistUnchecked", "checklistUnchecked", "checklistChecked"], "\(box.text.debugDescription) \(styles(box.style))")
            check("sort checked moves bold with its row", ranges(box.inline).map { [$0.location, $0.length] } == [[4, 1]], "\(ranges(box.inline))")
        }

        // 16. VoiceOver: the checklist item at the caret has a "Mark as done" action.
        do {
            let box = Box(text: "milk\nnotes", style: doc([.checklistUnchecked, .body]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 2, length: 0))
            let names = (tv.accessibilityCustomActions() ?? []).map(\.name)
            check("VoiceOver offers Mark as done on a checklist item", names.contains("Mark as done"), "\(names)")
            _ = (tv.accessibilityCustomActions() ?? []).first { $0.name == "Mark as done" }?.handler?()
            check("the action checks the item", styles(box.style).first == "checklistChecked", "\(styles(box.style))")
            tv.setSelectedRange(NSRange(location: 8, length: 0))
            check("no checklist action outside a checklist item", !((tv.accessibilityCustomActions() ?? []).map(\.name).contains { $0.hasPrefix("Mark as") }))
        }

        // 15. Return after a checked item or a heading (audit item 13).
        do {
            let box = Box(text: "done", style: doc([.checklistChecked]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 4, length: 0))
            tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            tv.insertText("next", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("Return after a checked item starts unchecked", box.text == "done\nnext" && styles(box.style) == ["checklistChecked", "checklistUnchecked"],
                  "\(box.text.debugDescription) \(styles(box.style))")
        }
        do {
            let box = Box(text: "Title", style: doc([.heading]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 5, length: 0))
            tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            tv.insertText("body", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("Return at the end of a heading continues as body", box.text == "Title\nbody" && styles(box.style).first == "heading" && styles(box.style).dropFirst().allSatisfy { $0 == "body" },
                  "\(box.text.debugDescription) \(styles(box.style))")
        }
        do {
            let box = Box(text: "Title", style: doc([.heading]))
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 2, length: 0))
            tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            check("splitting a heading keeps the tail a heading", box.text == "Ti\ntle" && styles(box.style) == ["heading", "heading"],
                  "\(box.text.debugDescription) \(styles(box.style))")
        }

        // 14. Undo after a whole-document checklist command (audit item 6): Cmd-Z must restore the
        // document as it was, not replay an earlier typing step at stale offsets.
        do {
            let box = Box(text: "a\nb\nc", style: doc([.checklistChecked, .checklistUnchecked, .checklistUnchecked]))
            let (tv, c) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 1, length: 0))
            tv.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
            tv.undoManager?.endUndoGrouping(); tv.undoManager?.beginUndoGrouping()
            check("undo setup: typed", box.text == "aZ\nb\nc", box.text.debugDescription)
            c.apply(.sortCheckedToBottom, to: tv)
            check("undo setup: sorted", box.text == "b\nc\naZ", box.text.debugDescription)
            tv.undoManager?.endUndoGrouping()
            tv.undoManager?.undo()
            check("undo after Sort Done restores the order", box.text == "aZ\nb\nc" && styles(box.style) == ["checklistChecked", "checklistUnchecked", "checklistUnchecked"],
                  "\(box.text.debugDescription) \(styles(box.style))")
            tv.undoManager?.undo()
            check("a second undo removes the typing", box.text == "a\nb\nc", box.text.debugDescription)
        }
        do {
            let box = Box(text: "a\nb", style: doc([.checklistUnchecked, .checklistUnchecked]))
            let (tv, c) = makeEditor(box)
            c.apply(.checkAllItems, to: tv)
            tv.undoManager?.undo()
            check("undo after Check All unchecks again", styles(box.style) == ["checklistUnchecked", "checklistUnchecked"], "\(styles(box.style))")
            tv.undoManager?.redo()
            check("redo checks all again", styles(box.style) == ["checklistChecked", "checklistChecked"], "\(styles(box.style))")
        }

        // 13. Input-method composition (Japanese, Chinese, Korean): nothing is saved while text
        // is marked (NSTextView stores its underline on it), and the committed text is saved plain.
        do {
            let box = Box(text: "note")
            let (tv, _) = makeEditor(box)
            tv.setSelectedRange(NSRange(location: 4, length: 0))
            tv.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            check("composing: text not saved mid-composition", box.text == "note", box.text.debugDescription)
            tv.setMarkedText("かん", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            tv.insertText("漢", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("composing: committed text is saved", box.text == "note漢", box.text.debugDescription)
            check("composing: no underline saved from the marked text", ranges(box.inline).isEmpty, "\(ranges(box.inline))")
        }

        // 8. Pasting is plain text.
        do {
            let box = Box(text: "")
            let (tv, _) = makeEditor(box)
            NSPasteboard.general.clearContents()
            let rich = NSAttributedString(string: "rich", attributes: [.font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.red])
            NSPasteboard.general.writeObjects([rich])
            tv.paste(nil)
            check("paste inserts text", box.text == "rich", box.text)
            check("paste adds no inline styles", box.inline == nil, "\(ranges(box.inline))")
        }

        // 9. Photos between lines (Mac 1.1.9, owner option A): each is one character carrying
        // its number; words go around it, never on its line; it can't be deleted in the text.
        do {
            let text = "Lake\n[[mirror-photo-1]]\nSoup\n[[mirror-photo-0]]"
            var sized = InlineStyleRange(location: 5, length: 1, bold: false, italic: false, underline: false, strikethrough: false, highlightIndex: nil)
            sized.photoSize = "small"
            let bold = InlineStyleRange(location: 7, length: 4, bold: true, italic: false, underline: false, strikethrough: false, highlightIndex: nil)
            let box = Box(text: text, inline: try? JSONEncoder().encode(InlineStyleDocument(ranges: [sized, bold])))
            let (tv, _) = makeEditor(box)
            check("photos: one character each", tv.string == "Lake\n\u{FFFC}\nSoup\n\u{FFFC}", tv.string.debugDescription)
            check("photos: drawn as tiles", tv.textStorage?.attribute(.attachment, at: 5, effectiveRange: nil) is NSTextAttachment)
            tv.setSelectedRange(NSRange(location: 6, length: 0))
            tv.insertText("h", replacementRange: tv.selectedRange())
            check("photos: typing after one goes on a new line", box.text == "Lake\n[[mirror-photo-1]]\nh\nSoup\n[[mirror-photo-0]]", box.text.debugDescription)
            check("photos: size and bold keep their places", ranges(box.inline) == [sized, InlineStyleRange(location: 9, length: 4, bold: true, italic: false, underline: false, strikethrough: false, highlightIndex: nil)], "\(ranges(box.inline))")
            tv.undoManager?.undo()
            check("photos: undo takes it back", box.text == text, box.text.debugDescription)
            tv.setSelectedRange(NSRange(location: 5, length: 0))
            tv.insertText("x", replacementRange: tv.selectedRange())
            check("photos: typing before one goes on a new line above", box.text == "Lake\nx\n[[mirror-photo-1]]\nSoup\n[[mirror-photo-0]]", box.text.debugDescription)
            tv.undoManager?.undo()
            // Backspace at the start of "Soup" would join it to the photo's line: the caret moves.
            tv.setSelectedRange(NSRange(location: 7, length: 0))
            tv.deleteBackward(nil)
            check("photos: backspace into a photo's line moves the caret", box.text == text && tv.selectedRange().location == 6, "\(box.text.debugDescription) caret \(tv.selectedRange())")
            // The photo itself can't be deleted or typed over.
            tv.setSelectedRange(NSRange(location: 6, length: 0))
            tv.deleteBackward(nil)
            tv.setSelectedRange(NSRange(location: 2, length: 6))
            tv.insertText("z", replacementRange: tv.selectedRange())
            check("photos: a photo isn't deleted in the text", box.text == text, box.text.debugDescription)
            // Text typed after a photo carries none of its attributes.
            tv.setSelectedRange(NSRange(location: 13, length: 0))
            tv.insertText("q", replacementRange: tv.selectedRange())
            let typed = tv.textStorage.map { $0.attributes(at: 14, effectiveRange: nil) } ?? [:]
            check("photos: typed text carries no photo attributes", typed[.attachment] == nil && typed[NoteEditorCodec.photoNumberKey] == nil && typed[NoteEditorCodec.photoSizeKey] == nil, "\(typed.keys)")
            check("photos: numbers kept on save", box.text == "Lake\n[[mirror-photo-1]]\nSoup\n[[mirror-photo-0]]\nq", box.text.debugDescription)
        }

        // 9b. Bound as Write binds it (body of the stored text): emptying the line under a photo
        // between lines must not turn it into a trailing photo under the editor's feet.
        do {
            let box = Box(text: "")
            box.full = "words\n[[mirror-photo-0]]\nmore"
            box.photoCount = 1
            let (tv, c) = makeEditor(box)
            func update() { if c.needsReload(tv) { c.load(into: tv) } }   // what updateNSView does
            check("bound: photo between lines shown", tv.string == "words\n\u{FFFC}\nmore", tv.string.debugDescription)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            for _ in 0..<4 { tv.deleteBackward(nil); update() }
            check("bound: the photo stays in the text after its line below is emptied", tv.string == "words\n\u{FFFC}\n", tv.string.debugDescription)
            tv.insertText("new", replacementRange: tv.selectedRange()); update()
            check("bound: typing goes under the photo", box.full == "words\n[[mirror-photo-0]]\nnew", (box.full ?? "nil").debugDescription)
            check("bound: no second token", allPhotoTokens(in: box.full ?? "").count == 1, (box.full ?? "nil").debugDescription)
        }

        // 10. Pasting a picture (3.1.10). AppKit greyed Paste out for an image-only clipboard, so
        // ⌘V did nothing. A private pasteboard stands in for the clipboard. The Paste-is-on check
        // proves the override only when it fails: without it, AppKit answers from the real
        // clipboard, which may hold text.
        do {
            let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
                NSColor.systemTeal.setFill(); rect.fill(); return true
            }
            let png = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } ?? Data()
            let board = NSPasteboard(name: NSPasteboard.Name("org.mirrornotes.selftest.paste"))
            defer { board.releaseGlobally() }
            let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-paste-selftest-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let pngFile = folder.appendingPathComponent("lake.png"), textFile = folder.appendingPathComponent("notes.txt")
            try? png.write(to: pngFile)
            try? Data("words".utf8).write(to: textFile)

            func paste(_ fill: (NSPasteboard) -> Void, takesPhotos: Bool = true) -> (enabled: Bool, box: Box) {
                let box = Box(text: "Lake")
                let (tv, _) = makeEditor(box, takesPhotos: takesPhotos)
                tv.pastePasteboard = board
                board.clearContents()
                fill(board)
                let enabled = tv.validateUserInterfaceItem(pasteItem)
                tv.setSelectedRange(NSRange(location: 4, length: 0))
                tv.paste(nil)
                return (enabled, box)
            }

            let picture = paste { $0.setData(png, forType: .png) }
            check("paste: Paste is on for a copied picture", picture.enabled)
            check("paste: a copied picture is attached", picture.box.attached.map(\.count) == [1] && picture.box.attached.first?.first.flatMap(NSImage.init(data:)) != nil, "\(picture.box.attached.map(\.count))")
            check("paste: a copied picture leaves the text alone", picture.box.text == "Lake", picture.box.text.debugDescription)

            let withText = paste { $0.setString("caption", forType: .string); $0.setData(png, forType: .png) }
            check("paste: words with a picture paste as words, nothing attached", withText.box.attached.isEmpty, "\(withText.box.attached.map(\.count))")

            let finderImage = paste { $0.writeObjects([pngFile as NSURL]); $0.setString("lake.png", forType: .string) }
            check("paste: an image file copied in Finder is attached", finderImage.enabled && finderImage.box.attached.map(\.count) == [1], "enabled \(finderImage.enabled) \(finderImage.box.attached.map(\.count))")

            let finderText = paste { $0.writeObjects([textFile as NSURL]); $0.setString("notes.txt", forType: .string) }
            check("paste: a file that isn't a picture attaches nothing", finderText.box.attached.isEmpty, "\(finderText.box.attached.map(\.count))")

            // Whether Paste is on here is AppKit's call, made against the real clipboard.
            let scratch = paste({ $0.setData(png, forType: .png) }, takesPhotos: false)
            check("paste: an editor without photos attaches nothing", scratch.box.attached.isEmpty, "\(scratch.box.attached.map(\.count))")
        }

        return out
    }
}

// MARK: - Insights pages: pointer and keys (DEBUG, backlog 20)

extension MacSnapshot {
    /// Every accessibility label and value under `root`, with its screen frame.
    @MainActor
    private static func axItems(in root: Any?, depth: Int = 0, into out: inout [(text: String, frame: NSRect)]) {
        guard depth < 60, let element = root as? NSAccessibilityProtocol else { return }
        let frame = element.accessibilityFrame()
        if let label = element.accessibilityLabel(), !label.isEmpty { out.append((label, frame)) }
        if let value = element.accessibilityValue() as? String, !value.isEmpty { out.append((value, frame)) }
        var children = element.accessibilityChildren() ?? []
        if children.isEmpty, let view = root as? NSView { children = view.subviews }
        for child in children { axItems(in: child, depth: depth + 1, into: &out) }
    }

    @MainActor
    private static func axTexts(_ window: NSWindow?) -> [(text: String, frame: NSRect)] {
        var out: [(text: String, frame: NSRect)] = []
        axItems(in: window?.contentView, into: &out)
        return out
    }

    @MainActor
    private static func key(_ code: UInt16, _ chars: String, to window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                            isARepeat: false, keyCode: code) { window.sendEvent(event) }
        }
    }

    @MainActor
    static func insightsInputPass(context: ModelContext, mainWindow: () -> NSWindow?, go: (String) -> Void) async {
        // Pointer moves and clicks come from outside (scratchpad mac20i.sh runs cliclick on each
        // READY line, in top-left screen points): this unsigned copy can't post mouse events.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        func topLeft(_ p: NSPoint) -> String { String(format: "%.0f %.0f", p.x, primaryHeight - p.y) }
        mainWindow()?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        go("mood")
        try? await Task.sleep(for: .seconds(3))
        guard let window = mainWindow() else { NSLog("INPUT no window"); return }
        let away = NSPoint(x: window.frame.minX + 110, y: window.frame.minY + 120)
        func header() -> String {
            let texts = axTexts(window).map(\.text)
            if texts.contains(where: { $0.contains("Mood over time") }) { return "none" }
            return texts.first(where: { $0.contains(" · ") && !$0.hasPrefix("1 ·") && !$0.hasPrefix("5 ·") }) ?? "?"
        }
        NSLog("INPUT mood start: header=%@ active=%@", header(), NSApp.isActive ? "yes" : "no")
        if let title = axTexts(window).first(where: { $0.text.contains("Mood over time") })?.frame {
            let y = title.minY - 90
            NSLog("INPUT READY-HOVER %@ %@ %@", topLeft(NSPoint(x: title.minX + 40, y: y)), topLeft(NSPoint(x: title.minX + 560, y: y)), topLeft(away))
            var hits = 0, seen: Set<String> = []
            for i in 0..<24 {   // the runner moves across for ~5 s, then away
                try? await Task.sleep(for: .milliseconds(250))
                let h = header()
                if h != "none" { hits += 1; seen.insert(h) }
                if i == 9 { capture(window, name: "input-mood-hover") }
            }
            NSLog("INPUT mood hover: %d of 24 samples had a dot, %d different dots", hits, seen.count)
            try? await Task.sleep(for: .seconds(2))
            NSLog("INPUT mood pointer left: header=%@", header())
        } else {
            NSLog("INPUT mood: no chart on screen")
        }
        // Window-relative spots from a 1280 x 800 capture of these pages.
        func spot(_ x: CGFloat, _ yFromTop: CGFloat) -> String { topLeft(NSPoint(x: window.frame.minX + x, y: window.frame.maxY - yFromTop)) }
        // The pointer on the 90D button: the hover tint behind the label (capture).
        NSLog("INPUT READY-MOVE 1 %@", spot(755, 91))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-range-hover")
        key(124, "\u{F703}", to: window); try? await Task.sleep(for: .milliseconds(500))
        let first = header()
        NSLog("INPUT mood right: %@", first)
        key(124, "\u{F703}", to: window); try? await Task.sleep(for: .milliseconds(500))
        let second = header()
        NSLog("INPUT mood right again: %@ moved=%@", second, second != first ? "yes" : "no")
        capture(window, name: "input-mood-keys")
        key(123, "\u{F702}", to: window); try? await Task.sleep(for: .milliseconds(500))
        NSLog("INPUT mood left: back=%@", header() == first ? "yes" : "no")
        key(53, "\u{1b}", to: window); try? await Task.sleep(for: .milliseconds(500))
        NSLog("INPUT mood esc: %@", header())
        key(20, "3", to: window); try? await Task.sleep(for: .milliseconds(800))
        NSLog("INPUT mood 3: calendar=%@", axTexts(window).contains { $0.text.contains("Mood calendar") } ? "yes" : "no")
        key(18, "1", to: window); try? await Task.sleep(for: .milliseconds(800))
        NSLog("INPUT mood 1: chart=%@", axTexts(window).contains { $0.text.contains("Mood over time") } ? "yes" : "no")
        // A dot older than 30 days picked in 90D, then 30D: the selection goes with the range.
        key(19, "2", to: window); try? await Task.sleep(for: .milliseconds(800))
        key(124, "\u{F703}", to: window); try? await Task.sleep(for: .milliseconds(500))
        NSLog("INPUT mood 90D first dot: %@", header())
        key(18, "1", to: window); try? await Task.sleep(for: .milliseconds(800))
        NSLog("INPUT mood back to 30D: %@", header())
        capture(window, name: "input-range-switch")

        // Ask: type; the runner clicks the lightbulb; Esc closes the suggestions first, then clears.
        go("ask")
        try? await Task.sleep(for: .seconds(2.5))
        for ch in "abc" { key(0, String(ch), to: window) }
        try? await Task.sleep(for: .milliseconds(600))
        func fieldHas(_ text: String) -> Bool { axTexts(window).contains { $0.text == text } }
        NSLog("INPUT ask typed: %@", fieldHas("abc") ? "yes" : "no")
        let bulb = axTexts(window).first(where: { $0.text == "Suggested questions" })?.frame
            ?? NSRect(x: window.frame.maxX - 40, y: window.frame.maxY - 40, width: 28, height: 28)
        NSLog("INPUT READY-CLICK %@", topLeft(NSPoint(x: bulb.midX, y: bulb.midY)))
        try? await Task.sleep(for: .seconds(3))
        capture(window, name: "input-ask-suggestions")
        // Hover tint on a suggestion chip in the input bar (over the label).
        NSLog("INPUT READY-MOVE 2 %@", spot(527, 680))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-ask-chip-hover")
        let open = axTexts(window).count
        key(53, "\u{1b}", to: window); try? await Task.sleep(for: .milliseconds(800))
        capture(window, name: "input-ask-esc1")
        NSLog("INPUT ask esc 1: items %d -> %d, question kept=%@", open, axTexts(window).count, fieldHas("abc") ? "yes" : "no")
        key(53, "\u{1b}", to: window); try? await Task.sleep(for: .milliseconds(800))
        NSLog("INPUT ask esc 2: question cleared=%@", fieldHas("abc") ? "no" : "yes")
        // Hover tint over the label: a suggestion row.
        NSLog("INPUT READY-MOVE 3 %@", spot(755, 452))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-ask-row-hover")

        // Esc while a word is still being composed (Japanese, Chinese, Korean): the input method's,
        // so the question and its marked text stay. Marked text set on the field editor directly.
        for ch in "abc" { key(0, String(ch), to: window) }
        try? await Task.sleep(for: .milliseconds(500))
        if let editor = window.firstResponder as? NSTextView {
            editor.setMarkedText("\u{3042}", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            let marked = editor.hasMarkedText()
            key(53, "\u{1b}", to: window); try? await Task.sleep(for: .milliseconds(800))
            NSLog("INPUT ask esc composing: marked=%@ question kept=%@", marked ? "yes" : "no",
                  axTexts(window).contains { $0.text.hasPrefix("abc") } ? "yes" : "no")
            editor.unmarkText()
        } else {
            NSLog("INPUT ask esc composing: no field editor")
        }

        // Monthly report and Digest (seeded samples): ←/→ months, and the hover tint on their
        // buttons. Window spots from a 1280 x 800 capture of the seeded pages.
        SampleData.seedWeeklyDigestSample(into: context)
        SampleData.seedPriorWeekDigestSample(into: context)
        SampleData.seedMonthlyReportSample(into: context)
        try? context.save()
        go("report")
        try? await Task.sleep(for: .seconds(3))
        func month() -> String {
            axTexts(window).map(\.text).first { $0.range(of: #"^[A-Z][a-z]+ \d{4}$"#, options: .regularExpression) != nil } ?? "?"
        }
        let startMonth = month()
        capture(window, name: "input-report")
        NSLog("INPUT READY-MOVE 4 %@", spot(458, 108))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-report-prev-hover")
        NSLog("INPUT READY-MOVE 5 %@", spot(531, 357))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-report-numbers-hover")
        key(123, "\u{F702}", to: window); try? await Task.sleep(for: .milliseconds(800))
        let back = month()
        key(124, "\u{F703}", to: window); try? await Task.sleep(for: .milliseconds(800))
        NSLog("INPUT report keys: left %@ -> %@, right -> %@", startMonth, back, month())

        go("digest")
        try? await Task.sleep(for: .seconds(3))
        capture(window, name: "input-digest")
        NSLog("INPUT READY-MOVE 6 %@", spot(755, 530))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-digest-less-hover")
        NSLog("INPUT READY-MOVE 7 %@", spot(529, 617))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-digest-past-hover")
        // Pointer off the buttons: the same spots without the tint.
        NSLog("INPUT READY-MOVE 8 %@", spot(300, 700))
        try? await Task.sleep(for: .seconds(2))
        capture(window, name: "input-digest-rest")

        NSLog("INPUT DONE")
    }
}

// MARK: - Tab order on the Insights pages (DEBUG, backlog 20)

extension MacSnapshot {
    @MainActor
    static func tabPass(context: ModelContext, mainWindow: () -> NSWindow?, go: (String) -> Void) async {
        SampleData.seedWeeklyDigestSample(into: context)
        SampleData.seedPriorWeekDigestSample(into: context)
        SampleData.seedMonthlyReportSample(into: context)
        try? context.save()
        mainWindow()?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(for: .seconds(2))
        guard let window = mainWindow() else { NSLog("TAB no window"); return }
        NSLog("TAB keyboard navigation: %@", NSApp.isFullKeyboardAccessEnabled ? "on" : "off")
        // Keys come from the shell (scratchpad tab3.sh answers each READY line with cliclick); a
        // local monitor counts what actually arrives, so each reading follows its key.
        final class Counter { var keys = 0 }
        let counter = Counter()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            counter.keys += 1
            NSLog("TAB key %d flags %lu", Int(event.keyCode), event.modifierFlags.rawValue & NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue)
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        func press(_ what: String, _ tag: String) async {
            // In-app key events: cliclick's plain Tab and Space never reached this copy (Shift-Tab did).
            switch what {
            case "KEY": key(48, "\t", to: window)
            case "SPACE": key(49, " ", to: window)
            default:
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .shift,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: "\u{19}", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48) {
                        window.sendEvent(e)
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        func numbers() -> String {
            axTexts(window).map(\.text).filter { $0.range(of: #"^\d+(\.\d)?d?$"#, options: .regularExpression) != nil }.prefix(4).joined(separator: ",")
        }
        func month() -> String {
            axTexts(window).map(\.text).first { $0.range(of: #"^[A-Z][a-z]+ \d{4}$"#, options: .regularExpression) != nil } ?? "?"
        }
        // Action probes past the sidebar's 11 rows: Space on each page stop; a range button changes
        // the counts, a month arrow the month; the page's own focus does nothing.
        for page in ["mood", "report"] {
            go(page)
            try? await Task.sleep(for: .seconds(3))
            window.makeFirstResponder(nil)
            try? await Task.sleep(for: .seconds(1))
            for _ in 1...11 { await press("KEY", "\(page)-skip") }
            for stop in 12...17 {
                await press("KEY", "\(page)-probe")
                let before = page == "mood" ? numbers() : month()
                await press("SPACE", "\(page)-probe")
                try? await Task.sleep(for: .milliseconds(600))
                let after = page == "mood" ? numbers() : month()
                NSLog("TAB probe %@ stop %d: Space %@ -> %@", page, stop, before, after)
                capture(window, name: "tab-probe-\(page)-\(stop)")
            }
        }
        if CommandLine.arguments.contains("--tabProbeOnly") { NSLog("TAB DONE"); return }
        // The order: 14 Tabs from a cleared focus on each page, a capture after each.
        for page in ["mood", "report", "digest", "ask", "today"] {
            go(page)
            try? await Task.sleep(for: .seconds(3))
            window.makeFirstResponder(nil)
            NSLog("TAB READY-PAGE %@", page)
            try? await Task.sleep(for: .seconds(1))
            capture(window, name: "tab-\(page)-00")
            for step in 1...14 {
                await press("KEY", "\(page)-\(step)")
                capture(window, name: String(format: "tab-%@-%02d", page, step))
            }
            await press("SHIFT", page)
            capture(window, name: "tab-\(page)-shift")
        }
        NSLog("TAB DONE")
    }
}

// MARK: - Brain View input checks (DEBUG)

extension MacSnapshot {
    @MainActor
    private static func firstSCNView(in view: NSView?) -> SCNView? {
        guard let view else { return nil }
        if let scn = view as? SCNView { return scn }
        for sub in view.subviews { if let found = firstSCNView(in: sub) { return found } }
        return nil
    }

    @MainActor
    private static func send(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow, clicks: Int = 1) {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
        window.sendEvent(event)
    }

    /// Presses the first accessibility element whose label contains `text`, like assistive tech does.
    @MainActor
    private static func pressElement(labelContaining text: String, in root: Any?) -> Bool {
        guard let element = root as? NSAccessibilityProtocol else { return false }
        if let label = element.accessibilityLabel(), label.localizedCaseInsensitiveContains(text), element.accessibilityPerformPress() { return true }
        var children = element.accessibilityChildren() ?? []
        if children.isEmpty, let view = root as? NSView { children = view.subviews }
        for child in children where pressElement(labelContaining: text, in: child) { return true }
        return false
    }

    @MainActor
    private static func pngBytes(_ name: String) -> Data? {
        try? Data(contentsOf: outputDirectory.appendingPathComponent("\(name)-ws.png"))
    }

    @MainActor
    private static func sendEscape(to window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                           isARepeat: false, keyCode: 53) else { return }
        window.sendEvent(event)
    }

    /// Real mouse events into the 3D view, and the Escape key into each sheet Brain View can open.
    @MainActor
    static func brainInputChecks() async {
        func mainWindow() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && abs($0.frame.width - 720) > 1 } ?? NSApp.windows.first { $0.isVisible }
        }
        guard let window = mainWindow() else { return }
        NotificationCenter.default.post(name: .mirrorMacDebugBrainDimension, object: nil, userInfo: ["is3D": true])
        try? await Task.sleep(for: .seconds(1.5))
        guard let scn = firstSCNView(in: window.contentView) else { NSLog("MacSnapshot: brain input: no SCNView"); return }
        let center = scn.convert(NSPoint(x: scn.bounds.midX, y: scn.bounds.midY), to: nil)

        // Auto-rotate is running: two frames apart differ.
        capture(window, name: "7-brain-a"); try? await Task.sleep(for: .seconds(2)); capture(window, name: "7-brain-b")
        NSLog("MacSnapshot: brain input: auto-rotate moves frames = %@", pngBytes("7-brain-a") != pngBytes("7-brain-b") ? "yes" : "no")

        // A click on the hub turns auto-rotate off: later frames identical.
        send(.leftMouseDown, at: center, in: window); send(.leftMouseUp, at: center, in: window)
        try? await Task.sleep(for: .seconds(2)); capture(window, name: "7-brain-c")
        try? await Task.sleep(for: .seconds(2)); capture(window, name: "7-brain-d")
        NSLog("MacSnapshot: brain input: click stops auto-rotate = %@", pngBytes("7-brain-c") == pngBytes("7-brain-d") ? "yes" : "no")

        // Drag orbits, and the window must not move.
        let frameBefore = window.frame
        send(.leftMouseDown, at: center, in: window)
        for step in 1...12 {
            send(.leftMouseDragged, at: NSPoint(x: center.x + CGFloat(step) * 12, y: center.y + CGFloat(step) * 3), in: window)
        }
        send(.leftMouseUp, at: NSPoint(x: center.x + 144, y: center.y + 36), in: window)
        try? await Task.sleep(for: .seconds(1)); capture(window, name: "7-brain-e")
        NSLog("MacSnapshot: brain input: drag changes view = %@, window moved = %@", pngBytes("7-brain-d") != pngBytes("7-brain-e") ? "yes" : "no", window.frame == frameBefore ? "no" : "yes")

        // Double-click resets the camera (and the view changes back).
        send(.leftMouseDown, at: center, in: window, clicks: 2); send(.leftMouseUp, at: center, in: window, clicks: 2)
        try? await Task.sleep(for: .seconds(1)); capture(window, name: "7-brain-f")
        NSLog("MacSnapshot: brain input: double-click changes view = %@", pngBytes("7-brain-e") != pngBytes("7-brain-f") ? "yes" : "no")

        // Sheets: open, then Escape through the real key path.
        for kind in ["node", "ask"] {
            NotificationCenter.default.post(name: .mirrorMacDebugBrainSheet, object: nil, userInfo: ["kind": kind])
            try? await Task.sleep(for: .seconds(2))
            let sheet = window.attachedSheet
            NSLog("MacSnapshot: brain sheet %@ presented = %@", kind, sheet != nil ? "yes" : "no")
            capture(sheet ?? window, name: "7-brain-sheet-\(kind)")
            if let sheet { sendEscape(to: sheet) }
            try? await Task.sleep(for: .seconds(1.5))
            NSLog("MacSnapshot: brain sheet %@ closed by Escape = %@", kind, window.attachedSheet == nil ? "yes" : "no")
        }
    }
}
#endif
