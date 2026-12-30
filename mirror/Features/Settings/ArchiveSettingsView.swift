import SwiftUI
import SwiftData
import CloudKit
import UniformTypeIdentifiers

/// "Your Data" — export, import, iCloud
/// status, and destructive delete. Split out of the old single-screen
/// Settings so destructive actions aren't sitting one scroll away from
/// everything else.
struct ArchiveSettingsView: View {
    @Query(sort: \Entry.createdAt, order: .reverse) private var entries: [Entry]
    @Query private var collections: [JournalCollection]
    @Query private var savedViews: [SavedEntryView]
    @Environment(\.modelContext) private var modelContext

    @State private var iCloudStatus: ICloudStatus = .checking
    @State private var showDeleteConfirmation = false
    /// Delete Everything's iCloud result, shown after the erase and as a row while it failed.
    @State private var wipeMessage: String?
    @State private var showImportPicker = false
    @State private var importResultMessage: String?
    @State private var showImportResult = false
    /// The one file importer serves every import.
    private enum ImportKind { case plainText, archive, dayOne }
    @State private var importKind = ImportKind.plainText
    /// Reading the chosen folder; a large journal's photos take a while.
    @State private var isPlanningImport = false
    @State private var exportProgress: Double?
    @State private var exportTask: Task<Void, Never>?
    @State private var exportedArchive: ArchiveTransfer.ExportResult?
    @State private var archiveMessage: String?
    @State private var importPlan: ArchiveTransfer.ImportPlan?
    @State private var importChangedAsCopies = false
    @State private var lastImportBatch: ArchiveTransfer.ImportBatch?
    /// The import's own result: "Undo import" is offered on it only, never on a later
    /// Archive alert such as an export's (audit H5).
    @State private var undoableMessage: String?

    // `exportedText` decrypts every entry's text on every body re-eval, but was
    // read directly in `body` via `ShareLink(item:)` — so every unrelated @State
    // change in this view (delete confirmation, import picker/result, iCloud
    // status) re-decrypted the full history. Cached via `.task(id:)`, matching
    // the CalendarHeatmap/MoodTimelineView precedent. Keyed on the raw
    // `encryptedText`/`encryptedMood` fields (not the decrypted `text`/`mood`),
    // so computing the key itself never triggers decryption.
    @State private var cachedExportedText: String = ""

    private var iCloudStatusColor: Color { iCloudStatus.color }

    /// "Last upload 10:42" once this device has finished an upload to iCloud; else the status.
    private var iCloudSyncDetail: Text {
        guard iCloudStatus == .active, let last = JournalSafety.shared.lastExportSucceededStart else {
            return Text(iCloudStatus.label)
        }
        return Text("Last upload \(Self.moment(last))", comment: "Your Data: when this device last finished uploading to iCloud")
    }

    /// "Device backup: 09:10, 214 entries": the on-device copy `LocalJournalBackup` keeps.
    private var deviceBackupLine: String? {
        let state = LocalJournalBackup.loadState()
        guard let at = state.snapshotAt, state.entryCount > 0 else { return nil }
        let moment = Self.moment(at)
        return state.entryCount == 1
            ? String(localized: "Device backup: \(moment), 1 entry")
            : String(localized: "Device backup: \(moment), \(state.entryCount) entries")
    }

    /// The time alone today, else the date and time.
    static func moment(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }

    /// The journal revision, not a hash of every entry's stored fields read in `body` on each
    /// update ("Noticing journal changes", audit gap 9).
    private var exportCacheKey: JournalCacheKey {
        JournalCacheKey(entries: entries.count, checkIns: 0, revision: JournalRevision.shared.value)
    }

    var body: some View {
        SettingsScroll {
            VStack(spacing: 14) {
                AppLockSettingsGroup()

                SettingsGroup(title: "Your Data") {
                    ShareLink(
                        item: cachedExportedText,
                        subject: Text("MirrorNotes Export"),
                        message: Text("My journal entries from Mirror")
                    ) {
                        HStack {
                            SettingsRowLabel(title: "Export all entries", systemImage: "square.and.arrow.up", iconColor: .green)
                            Spacer()
                            SettingsChevron()
                        }
                    }
                    .buttonStyle(.plain)

                    SettingsDivider()

                    ShareLink(
                        item: exportedMarkdown,
                        subject: Text("MirrorNotes Export (Markdown)"),
                        message: Text("My journal entries from Mirror, with formatting")
                    ) {
                        HStack {
                            SettingsRowLabel(title: "Export as Markdown", systemImage: "doc.richtext", iconColor: .purple)
                            Spacer()
                            SettingsChevron()
                        }
                    }
                    .buttonStyle(.plain)

                    SettingsDivider()

                    Button { startArchiveExport() } label: {
                        HStack {
                            SettingsRowLabel(title: "Export complete archive", systemImage: "archivebox", iconColor: .orange)
                            Spacer()
                            if let exportProgress {
                                ProgressView(value: exportProgress).frame(width: 60)
                            } else {
                                SettingsChevron()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(exportProgress != nil)
                    .accessibilityIdentifier("archive.export")
                    if exportProgress != nil {
                        Button("Cancel export", role: .cancel) { exportTask?.cancel() }
                            .scaledFont(13, weight: .medium)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }

                    SettingsDivider()

                    Button { importKind = .plainText; showImportPicker = true } label: {
                        HStack {
                            SettingsRowLabel(title: "Import entries", systemImage: "square.and.arrow.down", iconColor: .blue)
                            Spacer()
                            SettingsChevron()
                        }
                    }
                    .buttonStyle(.plain)

                    SettingsDivider()

                    Button { importKind = .archive; showImportPicker = true } label: {
                        HStack {
                            SettingsRowLabel(title: "Import archive folder", systemImage: "folder.badge.plus", iconColor: .blue)
                            Spacer()
                            SettingsChevron()
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("archive.import")

                    SettingsDivider()

                    Button { importKind = .dayOne; showImportPicker = true } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                SettingsRowLabel(title: "Import from Day One", systemImage: "book", iconColor: .blue)
                                Spacer()
                                if isPlanningImport {
                                    ProgressView().controlSize(.small)
                                } else {
                                    SettingsChevron()
                                }
                            }
                            Text("In Day One, export as JSON and unzip the file. Then choose the unzipped folder.")
                                .scaledFont(12, weight: .regular, design: .default)
                                .foregroundStyle(MirrorTheme.textTertiary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isPlanningImport)
                    .accessibilityIdentifier("dayone.import")

                    SettingsDivider()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            SettingsRowLabel(title: "iCloud sync", systemImage: "icloud.fill", iconColor: .blue)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(iCloudStatusColor)
                                    .frame(width: 7, height: 7)
                                iCloudSyncDetail
                                    .scaledFont(13, weight: .regular, design: .default)
                                    .foregroundStyle(MirrorTheme.textSecondary)
                            }
                        }
                        // So people can see they're protected before turning iCloud off (UI 10).
                        if let deviceBackupLine {
                            Text(deviceBackupLine)
                                .scaledFont(12, weight: .regular, design: .default)
                                .foregroundStyle(MirrorTheme.textTertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    SettingsDivider()

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        SettingsRowLabel(title: "Delete all data", systemImage: "trash.fill", iconColor: .red)
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog(
                        "Delete all journal data?",
                        isPresented: $showDeleteConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button("Delete Everything", role: .destructive) { deleteAllData() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Deletes all entries, check-ins and insights from this device and from iCloud. Keep MirrorNotes open until it's done. Your other devices remove them when they next connect. This can't be undone.")
                    }

                    if let line = JournalCloudWipe.line() {
                        SettingsDivider()
                        HStack(spacing: 8) {
                            switch line {
                            case .clearing:
                                ProgressView().controlSize(.small)
                            case .blocked:
                                Image(systemName: "icloud.slash")
                                    .foregroundStyle(MirrorTheme.textSecondary)
                                    .accessibilityHidden(true)
                            case .cleared:
                                Image(systemName: "checkmark")
                                    .foregroundStyle(MirrorTheme.primary)
                                    .accessibilityHidden(true)
                            }
                            Group {
                                switch line {
                                case .clearing: Text("iCloud is still being cleared. Keep MirrorNotes open until it's done.")
                                case .blocked: Text("iCloud isn't cleared yet. MirrorNotes will finish when it can reach iCloud.")
                                case .cleared: Text("Deleted from iCloud too.")
                                }
                            }
                                .scaledFont(13, weight: .regular, design: .default)
                                .foregroundStyle(MirrorTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(16)
            .padding(.bottom, 24)
        }
        .background(MirrorTheme.bgBase)
        .settingsNavigationTitle("Your Data")
        .navigationBarTitleDisplayMode(.large)
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: importKind == .plainText ? [.plainText] : [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls) where importKind != .plainText:
                if let url = urls.first { planArchiveImport(url, dayOne: importKind == .dayOne) }
            case .success(let urls):
                guard let url = urls.first else { return }
                let count = importEntries(from: url)
                if count < 0 {
                    importResultMessage = String(localized: "The import failed and nothing was added.")
                } else if count > 0 {
                    importResultMessage = count == 1
                        ? String(localized: "Imported 1 entry.")
                        : String(localized: "Imported \(count) entries.")
                } else {
                    importResultMessage = String(localized: "No entries found in file.")
                }
                showImportResult = true
            case .failure:
                importResultMessage = String(localized: "Could not read file.")
                showImportResult = true
            }
        }
        .alert("Delete Everything", isPresented: Binding(get: { wipeMessage != nil }, set: { if !$0 { wipeMessage = nil } })) {
            Button("OK") { wipeMessage = nil }
        } message: {
            Text(wipeMessage ?? "")
        }
        .alert("Import", isPresented: $showImportResult) {
            Button("OK") { importResultMessage = nil }
        } message: {
            Text(importResultMessage ?? "")
        }
        .modifier(ArchiveTransferAlerts(
            message: $archiveMessage,
            plan: $importPlan,
            importChangedAsCopies: $importChangedAsCopies,
            isImport: importKind == .dayOne,
            canUndo: lastImportBatch != nil && archiveMessage != nil && archiveMessage == undoableMessage,
            apply: applyArchiveImport,
            undo: undoArchiveImport
        ))
        #if os(iOS)
        .sheet(isPresented: Binding(get: { exportedArchive != nil }, set: { if !$0 { finishExport(saved: false) } })) {
            if let exportedArchive {
                ArchiveExportPicker(url: exportedArchive.zipURL) { saved in finishExport(saved: saved) }
            }
        }
        #endif
        .task { await checkiCloudStatus() }
        .task(id: exportCacheKey) { recomputeExportedText() }
    }

    // MARK: - Complete archive

    private func startArchiveExport() {
        importKind = .archive
        exportProgress = 0
        let snapshot = entries
        let collectionSnapshot = collections
        let viewSnapshot = savedViews
        exportTask = Task {
            do {
                let result = try await ArchiveTransfer.exportArchive(entries: snapshot, collections: collectionSnapshot, savedViews: viewSnapshot) { value in
                    exportProgress = value
                }
                exportProgress = nil
                #if os(macOS)
                exportedArchive = result
                finishExport(saved: ArchiveExportPicker.save(result.zipURL))
                #else
                exportedArchive = result
                #endif
            } catch is CancellationError {
                exportProgress = nil
            } catch {
                exportProgress = nil
                archiveMessage = String(localized: "The archive could not be created. Nothing was exported.")
            }
        }
    }

    private func finishExport(saved: Bool) {
        guard let result = exportedArchive else { return }
        exportedArchive = nil
        ArchiveTransfer.discardExport(result.zipURL)
        guard saved else { return }
        if result.unreadable > 0 {
            archiveMessage = String(localized: "Exported \(result.exported) entries. \(result.unreadable) entries can't be read on this device yet and were not included; export again once they open.")
        } else {
            archiveMessage = String(localized: "Exported \(result.exported) entries with their photos and voice notes.")
        }
    }

    private func planArchiveImport(_ folder: URL, dayOne: Bool) {
        let existing = entries
        let knownCollections = Set(collections.map(\.id))
        let knownViews = Set(savedViews.map(\.id))
        isPlanningImport = true
        Task {
            defer { isPlanningImport = false }
            do {
                importChangedAsCopies = false
                importPlan = dayOne
                    ? try await ArchiveTransfer.planDayOneImport(folder: folder, existing: existing, knownCollections: knownCollections)
                    : try await ArchiveTransfer.planImport(folder: folder, existing: existing, knownCollections: knownCollections,
                                                           knownSavedViews: knownViews)
            } catch ArchivePackage.PackageError.tooLarge {
                archiveMessage = String(localized: "This archive is too large to import on this device in one go (over 750 MB of photos and recordings). Nothing was imported.")
            } catch where dayOne {
                archiveMessage = String(localized: "This folder isn't an unzipped Day One JSON export. Nothing was imported.")
            } catch {
                archiveMessage = String(localized: "This folder isn't a MirrorNotes archive, or it is damaged. Nothing was imported.")
            }
        }
    }

    private func applyArchiveImport() {
        guard let plan = importPlan else { return }
        importPlan = nil
        do {
            let batch = try ArchiveTransfer.applyImport(plan, importChangedAsCopies: importChangedAsCopies, context: modelContext)
            lastImportBatch = batch
            if batch.digests.isEmpty, batch.hasOrganization {
                // A package with nothing new but its collections and saved views.
                archiveMessage = String(localized: "Imported \(batch.createdCollections.count) collections and \(batch.createdSavedViews.count) saved views.")
            } else {
                archiveMessage = String(localized: "Imported \(batch.digests.count) entries.")
            }
            undoableMessage = archiveMessage
        } catch {
            archiveMessage = String(localized: "The import failed and nothing was added.")
        }
    }

    private func undoArchiveImport() {
        guard let batch = lastImportBatch else { return }
        lastImportBatch = nil
        undoableMessage = nil
        guard let result = try? ArchiveTransfer.undoImport(batch, context: modelContext) else { return }
        let done: String
        if batch.digests.isEmpty, batch.hasOrganization {
            done = String(localized: "Removed the imported collections and saved views.")
        } else if result.kept > 0 {
            done = String(localized: "Removed \(result.removed) imported entries. \(result.kept) edited since the import were kept.")
        } else {
            done = String(localized: "Removed \(result.removed) imported entries.")
        }
        // Undo is a button of the alert that shows this message: closing it clears the message, so
        // the result has to wait until it has gone (it never showed before 3.1.14).
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            archiveMessage = done
        }
    }

    private func recomputeExportedText() {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        cachedExportedText = entries.map { entry in
            var block = "[\(formatter.string(from: entry.createdAt))]"
            if let mood = entry.mood { block += "\n[Mood: \(mood)]" }
            let text = entry.textDecryptionFailed ? "[Encrypted entry unavailable]" : entry.text
            block += "\n\(textWithPhotoTokensReplaced(text))"
            return block
        }
        .joined(separator: "\n\n---\n\n")
    }

    private var exportedMarkdown: String {
        MarkdownExportService.export(entries: entries)
    }

    private func deleteAllData() {
        let erasedAt = JournalErase.eraseEverything(context: modelContext)
        // The erase's deletions sync like any other; the message says whether iCloud is clear
        // yet, checked in iCloud itself (owner, 2026-12-09). Never deletes the CloudKit zone:
        // see JournalCloudWipe.
        Task { @MainActor in
            let outcome = await JournalCloudWipe.confirm(erasedAt: erasedAt)
            wipeMessage = JournalCloudWipe.message(for: outcome, blocked: JournalCloudWipe.line() == .blocked)
        }
    }

    private func checkiCloudStatus() async {
        #if DEBUG
        // The screenshot harness and perf/test runs (scratch journal) may run a build with no
        // iCloud container, where CKContainer.default() raises an Objective-C exception.
        if ProcessInfo.processInfo.arguments.contains("--macSnapshot") || PerfSeed.isRequested {
            iCloudStatus = .unknown
            return
        }
        #endif
        do {
            let status = try await CKContainer.default().accountStatus()
            await MainActor.run {
                switch status {
                case .available: iCloudStatus = .active
                case .noAccount: iCloudStatus = .noAccount
                case .restricted: iCloudStatus = .restricted
                case .temporarilyUnavailable: iCloudStatus = .unavailable
                default: iCloudStatus = .unknown
                }
            }
        } catch {
            await MainActor.run { iCloudStatus = .error }
        }
    }

    /// The number of entries added, or -1 when nothing was: the content key can't be read (an
    /// entry would be stored and synced unencrypted, since `encryptString` fails open) or the
    /// save failed. All or nothing (audit gap 6).
    @discardableResult
    private func importEntries(from url: URL) -> Int {
        guard url.startAccessingSecurityScopedResource() else { return 0 }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        guard MirrorEncryption.canEncrypt(creatingIfNeeded: true) else { return -1 }

        let separator = "\n\n---\n\n"
        var count = 0

        if raw.contains(separator) {
            let blocks = raw.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for block in blocks {
                if insertEntry(fromBlock: block) { count += 1 }
            }
        } else {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let entry = Entry(text: trimmed, source: .typed)
                modelContext.insert(entry)
                count = 1
            }
        }

        guard count > 0 else { return 0 }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            return -1
        }
        return count
    }

    private func insertEntry(fromBlock block: String) -> Bool {
        var lines = block.components(separatedBy: "\n")
        var date = Date()
        var mood: String? = nil

        if let header = lines.first, header.hasPrefix("["), header.hasSuffix("]") {
            let inner = String(header.dropFirst().dropLast())
            if !inner.hasPrefix("Mood:") {
                date = parseMirrorDate(inner) ?? Date()
                lines.removeFirst()
            }
        }

        if let moodLine = lines.first,
           moodLine.hasPrefix("[Mood: "), moodLine.hasSuffix("]") {
            let moodStr = String(moodLine.dropFirst("[Mood: ".count).dropLast())
            if MirrorTheme.moodOptions.contains(moodStr) {
                mood = moodStr
                lines.removeFirst()
            }
        }

        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let entry = Entry(text: text, mood: mood, source: .typed)
        entry.createdAt = date
        entry.weekIdentifier = DateHelpers.weekIdentifier(for: date)
        modelContext.insert(entry)
        return true
    }

    private func parseMirrorDate(_ string: String) -> Date? {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        return formatter.date(from: string)
    }
}
