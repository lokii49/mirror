#if os(macOS)
import SwiftUI
import SwiftData

// Collections and saved views in the Mac sidebar (3.1.10, backlog 18; the owner picked option A
// on 2026-12-06): each collection is a row under Entries, then Unfiled, then a short Saved views
// section. They replace the chips over the Mac list; iPhone and iPad keep the chips.

/// What the sidebar asks the Entries page to show, and what the page shows now.
///
/// Only a sidebar click scopes Entries from outside: it leaves a request that the page applies
/// when it appears (it is rebuilt on every page switch) or when the request changes. Every other
/// way into Entries (Go menu, Find, links, Write's save) opens All entries, as before. The page
/// reports its collection and the saved view it matches, for the sidebar's highlight.
@MainActor @Observable
final class MacEntriesScope {
    static let shared = MacEntriesScope()

    enum Request: Equatable {
        case scope(EntryFilterCriteria.CollectionScope)
        case view(UUID)
    }

    var pending: Request?
    var shown: EntryFilterCriteria.CollectionScope = .all
    var activeViewID: UUID?
    var activeViewName: String?
    /// The saved view last opened from the sidebar, while the list still shows it unchanged.
    /// Only leaving that clears filters and search: a search typed by hand that happens to match
    /// a saved view is the user's own and carries into the next collection.
    var openedViewID: UUID?

    /// The page left the screen: nothing is highlighted inside Entries.
    func pageGone() {
        shown = .all
        activeViewID = nil
        activeViewName = nil
        openedViewID = nil
    }
}

/// Names and counts for the sidebar rows, read once per journal change (never in `body`: names
/// are sealed, and counting is a fetch).
struct MacSidebarLibrary: Equatable {
    struct CollectionRow: Identifiable, Equatable {
        let item: CollectionLookup.Item
        let count: Int
        var id: UUID { item.id }
    }

    struct ViewRow: Identifiable, Equatable {
        let id: UUID
        let name: String
    }

    var collections: [CollectionRow] = []
    var unfiled = 0
    var total = 0
    var views: [ViewRow] = []

    @MainActor
    static func load(collections: [JournalCollection], views: [SavedEntryView], context: ModelContext) -> MacSidebarLibrary {
        var library = MacSidebarLibrary()
        library.collections = CollectionLookup(collections).items.map {
            CollectionRow(item: $0, count: JournalOrganizationStore.entryCount(in: $0.id, context: context))
        }
        guard !library.collections.isEmpty || !views.isEmpty else { return library }
        library.total = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? 0
        library.unfiled = (try? context.fetchCount(FetchDescriptor<Entry>(predicate: #Predicate { $0.collectionID == nil }))) ?? 0
        library.views = views
            .sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
            .map { ViewRow(id: $0.id, name: $0.payload?.name ?? String(localized: "Locked view")) }
        return library
    }
}

/// One row in the sidebar's style (the same as `MacSidebar.row`), with a drop target for entries
/// where it moves them.
struct MacSidebarLibraryRow<Icon: View>: View {
    let title: String
    let count: Int?
    let isSelected: Bool
    var indent: CGFloat = 0
    /// Entries dropped here move to this collection (`.some(nil)` = Unfiled); nil = no drop.
    var dropTo: UUID?? = nil
    var dropColor: Color = MacTokens.accent
    let action: () -> Void
    @ViewBuilder let icon: (_ selected: Bool) -> Icon
    @Environment(\.modelContext) private var modelContext
    @State private var targeted = false

    var body: some View {
        let row = Button(action: action) {
            HStack(spacing: 9) {
                icon(isSelected)
                    .frame(width: 16, height: 16)
                Text(verbatim: title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacTokens.secondaryInk)
                }
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 10)
            .frame(height: 28)
            .foregroundStyle(isSelected ? Color.white : MacTokens.ink)
            .background(isSelected ? MacTokens.accentFill : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(dropColor, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MacHoverButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(Text(verbatim: title))

        if let dropTo {
            row.dropDestination(for: String.self) { payloads, _ in
                JournalOrganizationStore.moveDropped(payloads, to: dropTo, in: modelContext) > 0
            } isTargeted: { targeted = $0 }
        } else {
            row
        }
    }
}

/// The rows themselves: collections and Unfiled under Entries, then Saved views. Right-click a
/// collection for Rename, Settings… (icon, colour, keep out of reflections, delete) and Delete; a
/// saved view for Rename and Delete. Hidden while App Lock covers the journal (names are sealed).
struct MacSidebarLibrarySection: View {
    @Binding var selection: MacDestination
    let library: MacSidebarLibrary
    @Environment(\.modelContext) private var modelContext
    @Query private var collections: [JournalCollection]
    @Query private var views: [SavedEntryView]
    @State private var scope = MacEntriesScope.shared

    @State private var renamingCollection: JournalCollection?
    @State private var renamingView: SavedEntryView?
    @State private var nameDraft = ""
    @State private var settingsFor: JournalCollection?
    @State private var pendingDelete: JournalCollection?
    /// This section told `MoodCheckInPresenter` a sheet or dialog of its is up.
    @State private var reportedSheet = false
    @State private var errorMessage: String?

    private var onEntries: Bool { selection == .entries }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(library.collections) { row in
                let swatch = CollectionAppearance.swatch(row.item.colorIndex)?.color
                MacSidebarLibraryRow(
                    title: row.item.name, count: row.count,
                    isSelected: onEntries && scope.activeViewID == nil && scope.shown == .collection(row.id),
                    indent: 14, dropTo: .some(row.id), dropColor: swatch ?? MacTokens.accent,
                    action: { show(.scope(.collection(row.id))) }
                ) { selected in
                    Image(systemName: row.item.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? Color.white : (swatch ?? MacTokens.ink))
                }
                .contextMenu { collectionMenu(row.id) }
            }
            MacSidebarLibraryRow(
                title: String(localized: "Unfiled"), count: library.unfiled,
                isSelected: onEntries && scope.activeViewID == nil && scope.shown == .unfiled,
                indent: 14, dropTo: .some(nil),
                action: { show(.scope(.unfiled)) }
            ) { _ in
                Image(systemName: "tray").font(.system(size: 12, weight: .medium))
            }

            if !library.views.isEmpty {
                Text("Saved views")
                    .textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.66)
                    .foregroundStyle(MacTokens.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.top, 16)
                    .padding(.bottom, 4)
                ForEach(library.views) { row in
                    MacSidebarLibraryRow(
                        title: row.name, count: nil,
                        isSelected: onEntries && scope.activeViewID == row.id,
                        action: { show(.view(row.id)) }
                    ) { _ in
                        Image(systemName: "bookmark").font(.system(size: 12, weight: .medium))
                    }
                    .contextMenu { viewMenu(row.id) }
                }
            }
        }
        .onChange(of: settingsFor != nil || renamingCollection != nil || renamingView != nil || pendingDelete != nil) { _, up in
            MoodCheckInPresenter.shared.blockedByOtherSheet = up
            reportedSheet = up
        }
        // The section can go (App Lock, the last collection deleted elsewhere) with its sheet up;
        // the flag must not stay set for the rest of the session.
        .onDisappear {
            if reportedSheet { MoodCheckInPresenter.shared.blockedByOtherSheet = false }
            reportedSheet = false
        }
        .sheet(item: $settingsFor) { collection in
            NavigationStack {
                CollectionSettingsView(collection: collection)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { settingsFor = nil } }
                    }
            }
            .frame(minWidth: 440, idealWidth: 480, minHeight: 480, idealHeight: 560)
        }
        .alert("Rename", isPresented: Binding(get: { renamingCollection != nil || renamingView != nil },
                                              set: { if !$0 { renamingCollection = nil; renamingView = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("Save") { commitRename() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(String(localized: "Delete “\(pendingDelete?.payload?.name ?? "")”?"),
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete collection", role: .destructive) {
                // Showing it: MacSidebar's library load puts Entries back on All entries.
                if let pendingDelete { perform { try JournalOrganizationStore.delete(pendingDelete, in: modelContext) } }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its \(pendingDelete.map { JournalOrganizationStore.entryCount(in: $0.id, context: modelContext) } ?? 0) entries stay in your journal and move to Unfiled.")
        }
        .alert("Couldn't save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func show(_ request: MacEntriesScope.Request) {
        selection = .entries
        scope.pending = request
    }

    @ViewBuilder
    private func collectionMenu(_ id: UUID) -> some View {
        if let collection = collections.first(where: { $0.id == id }) {
            Button("Rename") {
                nameDraft = collection.payload?.name ?? ""
                renamingCollection = collection
            }
            Button("Settings…") { settingsFor = collection }
            Divider()
            Button("Delete", role: .destructive) { pendingDelete = collection }
        }
    }

    @ViewBuilder
    private func viewMenu(_ id: UUID) -> some View {
        if let view = views.first(where: { $0.id == id }) {
            Button("Rename") {
                nameDraft = view.payload?.name ?? ""
                renamingView = view
            }
            Button("Delete", role: .destructive) {
                try? JournalOrganizationStore.delete(view, in: modelContext)
            }
        }
    }

    private func commitRename() {
        let name = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let renamingCollection { perform { try JournalOrganizationStore.rename(renamingCollection, to: name, in: modelContext) } }
        if let renamingView { perform { try JournalOrganizationStore.rename(renamingView, to: name, in: modelContext) } }
        renamingCollection = nil
        renamingView = nil
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch {
            errorMessage = String(localized: "This device can't encrypt right now. Try again once it's unlocked.")
        }
    }
}
#endif
