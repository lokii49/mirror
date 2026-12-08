import SwiftUI
import SwiftData

/// Decrypted names for the list's chips and menus (memory only).
struct CollectionLookup {
    struct Item: Identifiable, Equatable {
        let id: UUID
        let name: String
        let icon: String
        var colorIndex: Int = 0
    }
    let items: [Item]

    init(_ collections: [JournalCollection]) {
        items = collections
            .sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
            .map { collection in
                let payload = collection.payload
                return Item(id: collection.id, name: payload?.name ?? String(localized: "Locked collection"),
                            icon: payload?.icon ?? "folder", colorIndex: payload?.colorIndex ?? 0)
            }
    }

    func name(for id: UUID) -> String? { items.first { $0.id == id }?.name }

    /// The collection a scope shows, if it is one that exists.
    func item(for scope: EntryFilterCriteria.CollectionScope) -> Item? {
        if case .collection(let id) = scope { return items.first { $0.id == id } }
        return nil
    }

    /// Chip label for a scope; a collection that no longer exists says so instead of
    /// silently showing everything.
    func label(for scope: EntryFilterCriteria.CollectionScope) -> String {
        switch scope {
        case .all: return String(localized: "All entries")
        case .unfiled: return String(localized: "Unfiled")
        case .collection(let id): return name(for: id) ?? String(localized: "Missing collection")
        }
    }
}

/// All · Unfiled · each collection, plus the manage button. Shown only once a
/// collection exists, so journals that don't use them look unchanged.
struct CollectionsBar: View {
    let lookup: CollectionLookup
    @Binding var scope: EntryFilterCriteria.CollectionScope
    let manage: () -> Void
    #if os(macOS)
    @Environment(\.modelContext) private var modelContext
    /// The chip an entry is being dragged over (Mac).
    @State private var dropTarget: EntryFilterCriteria.CollectionScope?
    #endif

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(.all, title: String(localized: "All entries"), icon: "tray.full")
                chip(.unfiled, title: String(localized: "Unfiled"), icon: "tray")
                ForEach(lookup.items) { item in
                    chip(.collection(item.id), title: item.name, icon: item.icon, colorIndex: item.colorIndex)
                }
                Button(action: manage) {
                    Image(systemName: "folder.badge.gearshape")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(MirrorTheme.textSecondary)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Manage collections and saved views")
                .accessibilityIdentifier("collections.manage")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        #if os(iOS)
        .background(MirrorTheme.bgBase)
        #endif
        // A new entry in Write starts in the collection being viewed here.
        .onChange(of: scope, initial: true) { _, scope in WriteCollectionDefault.viewed = scope }
    }

    private func chip(_ value: EntryFilterCriteria.CollectionScope, title: String, icon: String,
                      colorIndex: Int = 0) -> some View {
        let selected = scope == value
        let accent = CollectionAppearance.swatch(colorIndex)?.color ?? MirrorTheme.violetLight
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { scope = selected && value != .all ? .all : value }
        } label: {
            CollectionChipLabel(title: title, icon: icon, colorIndex: colorIndex, selected: selected)
                #if os(macOS)
                .overlay {
                    if dropTarget == value {
                        Capsule().stroke(accent, lineWidth: 2)
                    }
                }
                #endif
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        #if os(macOS)
        // Drop entries dragged from the list onto Unfiled or a collection to move them there.
        .modifier(CollectionDropTarget(value: value, target: $dropTarget, context: modelContext))
        #endif
    }
}

#if os(macOS)
private struct CollectionDropTarget: ViewModifier {
    let value: EntryFilterCriteria.CollectionScope
    @Binding var target: EntryFilterCriteria.CollectionScope?
    let context: ModelContext

    private var collectionID: UUID?? {
        switch value {
        case .unfiled: return .some(nil)
        case .collection(let id): return .some(id)
        default: return nil
        }
    }

    func body(content: Content) -> some View {
        if let collectionID {
            content.dropDestination(for: String.self) { payloads, _ in
                JournalOrganizationStore.moveDropped(payloads, to: collectionID, in: context) > 0
            } isTargeted: { targeted in
                if targeted { target = value } else if target == value { target = nil }
            }
        } else {
            content
        }
    }
}
#endif

/// "Move to" for one entry: Unfiled, each collection, or a new one.
struct MoveToCollectionMenu: View {
    let entry: Entry
    let lookup: CollectionLookup
    let newCollection: () -> Void
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        Menu {
            Button {
                try? JournalOrganizationStore.move([entry], to: nil, in: modelContext)
            } label: {
                Label("Unfiled", systemImage: entry.collectionID == nil ? "checkmark" : "tray")
            }
            ForEach(lookup.items) { item in
                Button {
                    try? JournalOrganizationStore.move([entry], to: item.id, in: modelContext)
                } label: {
                    Label(item.name, systemImage: entry.collectionID == item.id ? "checkmark" : item.icon)
                }
            }
            Divider()
            Button("New collection…", systemImage: "folder.badge.plus", action: newCollection)
        } label: {
            Label("Move to", systemImage: "folder")
        }
    }
}

/// Saved views: open one, save what is on screen, or manage them.
struct SavedViewsMenu<Label: View>: View {
    let views: [SavedEntryView]
    let canSaveCurrent: Bool
    let open: (SavedEntryView.Payload) -> Void
    let saveCurrent: () -> Void
    let manage: () -> Void
    var openLibrary: (LibraryPage) -> Void = { _ in }
    /// Select mode in the list (iPhone/iPad); nil where the list has no select mode.
    var select: (() -> Void)? = nil
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            let sorted = views.sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
            ForEach(sorted) { view in
                if let payload = view.payload {
                    Button(payload.name, systemImage: "bookmark") { open(payload) }
                }
            }
            if !sorted.isEmpty { Divider() }
            Button("New Scratch Note", systemImage: JournalOrganizationStore.scratchIcon) {
                ScratchNotePresenter.shared.pending = true
            }
            Divider()
            Button("Save current view…", systemImage: "bookmark.badge.plus", action: saveCurrent)
                .disabled(!canSaveCurrent)
            Button("Manage collections and views…", systemImage: "slider.horizontal.3", action: manage)
            if let select {
                Button(action: select) { SwiftUI.Label("Select Entries", systemImage: "checkmark.circle") }
            }
            Divider()
            ForEach(LibraryPage.allCases) { page in
                Button { openLibrary(page) } label: { SwiftUI.Label(page.title, systemImage: page.icon) }
            }
        } label: {
            label()
        }
        .accessibilityIdentifier("savedViews.menu")
    }
}

/// Create, rename, reorder and delete collections and saved views. Deleting a
/// collection asks first and moves its entries to Unfiled; deleting a view
/// never touches entries.
struct OrganizationManagerSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var collections: [JournalCollection]
    @Query private var views: [SavedEntryView]

    @State private var renamingCollection: JournalCollection?
    @State private var renamingView: SavedEntryView?
    @State private var nameDraft = ""
    @State private var creatingCollection = false
    @State private var pendingDelete: JournalCollection?
    @State private var errorMessage: String?
    /// Collections pushed by id (a row's link, or the Mac harness).
    @State private var path: [UUID] = []

    private var sortedCollections: [JournalCollection] {
        collections.sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
    }
    /// A footer on iOS; a row on Mac, where a list footer keeps one line's height and a longer
    /// text ran into the row above.
    private var collectionsFooter: some View {
        Text("An entry can be in one collection. Deleting a collection keeps its entries; they move to Unfiled. Reflections read every collection except the ones kept out of them.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Offer Scratch only until some collection is kept out of reflections.
    private var hasKeptOutCollection: Bool {
        collections.contains { $0.payload?.keepsOutOfInsights == true }
    }
    private var sortedViews: [SavedEntryView] {
        views.sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
    }

    var body: some View {
        // A real stack on Mac too (PlatformNavigationStack leaves it out there): the rows below push
        // the library pages and a collection's own page, and without a stack the Mac showed them
        // greyed out and did nothing on click.
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(LibraryPage.allCases) { page in
                        NavigationLink {
                            page.destination
                        } label: {
                            SwiftUI.Label(page.title, systemImage: page.icon)
                        }
                    }
                }

                Section {
                    ForEach(sortedCollections) { collection in
                        NavigationLink(value: collection.id) {
                            HStack {
                                let payload = collection.payload
                                Label {
                                    Text(verbatim: payload?.name ?? String(localized: "Locked collection"))
                                } icon: {
                                    CollectionTile(icon: payload?.icon ?? "folder", colorIndex: payload?.colorIndex ?? 0)
                                }
                                Spacer()
                                if payload?.keepsOutOfInsights == true {
                                    Image(systemName: "eye.slash")
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel("Kept out of reflections")
                                }
                                Text("\(JournalOrganizationStore.entryCount(in: collection.id, context: modelContext))")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { startRename(collection) }
                            Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = collection }
                        }
                        // Explicit tints: the app's accent otherwise paints Delete purple too.
                        .swipeActions {
                            Button("Delete", role: .destructive) { pendingDelete = collection }
                                .tint(.red)
                            Button("Rename") { startRename(collection) }
                                .tint(.gray)
                        }
                    }
                    .onMove { from, to in
                        var ordered = sortedCollections
                        ordered.move(fromOffsets: from, toOffset: to)
                        try? JournalOrganizationStore.reorderCollections(ordered, in: modelContext)
                    }
                    Button("New collection…", systemImage: "folder.badge.plus") {
                        creatingCollection = true
                    }
                    if !hasKeptOutCollection {
                        Button {
                            perform { try JournalOrganizationStore.addScratchCollection(in: modelContext) }
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Add Scratch for quick notes")
                                    Text("Lists, numbers and reminders that reflections won't read.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: JournalOrganizationStore.scratchIcon)
                            }
                        }
                        .accessibilityIdentifier("collections.addScratch")
                    }
                    #if os(macOS)
                    collectionsFooter
                    #endif
                } header: {
                    Text("Collections")
                } footer: {
                    #if os(iOS)
                    collectionsFooter
                    #endif
                }

                Section {
                    if sortedViews.isEmpty {
                        Text("Search or filter your entries, then choose Save current view.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sortedViews) { view in
                        Label(view.payload?.name ?? String(localized: "Locked view"), systemImage: "bookmark")
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { startRename(view) }
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    try? JournalOrganizationStore.delete(view, in: modelContext)
                                }
                            }
                            .swipeActions {
                                Button("Delete", role: .destructive) { try? JournalOrganizationStore.delete(view, in: modelContext) }
                                    .tint(.red)
                                Button("Rename") { startRename(view) }
                                    .tint(.gray)
                            }
                    }
                    .onMove { from, to in
                        var ordered = sortedViews
                        ordered.move(fromOffsets: from, toOffset: to)
                        try? JournalOrganizationStore.reorderViews(ordered, in: modelContext)
                    }
                } header: {
                    Text("Saved views")
                } footer: {
                    Text("A saved view keeps a search and its filters. Deleting it never deletes entries.")
                }
            }
            .navigationTitle("Organize")
            .navigationDestination(for: UUID.self) { id in
                if let collection = collections.first(where: { $0.id == id }) {
                    CollectionSettingsView(collection: collection)
                }
            }
            #if os(macOS) && DEBUG
            .onReceive(NotificationCenter.default.publisher(for: .mirrorMacDebugOpenCollection)) { note in
                if let id = note.object as? UUID { path = [id] }
            }
            #endif
            #if os(macOS)
            .frame(minWidth: 440, idealWidth: 480, minHeight: 480, idealHeight: 560)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                #endif
            }
            .sheet(isPresented: $creatingCollection) {
                NewCollectionSheet { _ in }
            }
            .alert("Rename", isPresented: Binding(get: { renamingCollection != nil || renamingView != nil },
                                                  set: { if !$0 { renamingCollection = nil; renamingView = nil } })) {
                TextField("Name", text: $nameDraft)
                Button("Save") { commitRename() }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(deleteTitle, isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible) {
                Button("Delete collection", role: .destructive) {
                    if let pendingDelete { perform { try JournalOrganizationStore.delete(pendingDelete, in: modelContext) } }
                    pendingDelete = nil
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteMessage)
            }
            .alert("Couldn't save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var deleteTitle: String {
        String(localized: "Delete “\(pendingDelete?.payload?.name ?? "")”?")
    }

    private var deleteMessage: String {
        let count = pendingDelete.map { JournalOrganizationStore.entryCount(in: $0.id, context: modelContext) } ?? 0
        return String(localized: "Its \(count) entries stay in your journal and move to Unfiled.")
    }

    private func startRename(_ collection: JournalCollection) {
        nameDraft = collection.payload?.name ?? ""
        renamingCollection = collection
    }

    private func startRename(_ view: SavedEntryView) {
        nameDraft = view.payload?.name ?? ""
        renamingView = view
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

/// One collection: its name, whether reflections and insights read it, and delete.
struct CollectionSettingsView: View {
    let collection: JournalCollection
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var keepOut = false
    @State private var icon = "folder"
    @State private var colorIndex = 0
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .onSubmit(saveName)
            } header: {
                // The Mac form already labels the field.
                #if os(iOS)
                Text("Name")
                #endif
            }
            CollectionAppearancePicker(name: name, icon: Binding(get: { icon }, set: { setAppearance(icon: $0) }),
                                       colorIndex: Binding(get: { colorIndex }, set: { setAppearance(colorIndex: $0) }))
            Section {
                Toggle("Keep out of reflections", isOn: Binding(get: { keepOut }, set: setKeepOut))
                    .accessibilityIdentifier("collection.keepOut")
            } footer: {
                Text("Entries here stay in your journal, search and streaks, but reflections, digests, reports, Ask, mood charts and mood alerts don't read them, and no mood is detected for them. Reflections already made don't change.")
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button("Delete collection", role: .destructive) { confirmDelete = true }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(name.isEmpty ? String(localized: "Collection") : name)
        .onAppear {
            name = collection.payload?.name ?? ""
            keepOut = collection.payload?.keepsOutOfInsights ?? false
            icon = collection.payload?.icon ?? "folder"
            colorIndex = collection.payload?.colorIndex ?? 0
        }
        .onDisappear(perform: saveName)
        .confirmationDialog(String(localized: "Delete “\(collection.payload?.name ?? "")”?"), isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Delete collection", role: .destructive) {
                perform { try JournalOrganizationStore.delete(collection, in: modelContext) }
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its \(JournalOrganizationStore.entryCount(in: collection.id, context: modelContext)) entries stay in your journal and move to Unfiled.")
        }
        .alert("Couldn't save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func setKeepOut(_ value: Bool) {
        perform {
            try JournalOrganizationStore.setKeepsOutOfInsights(collection, value, in: modelContext)
            keepOut = value
        }
    }

    /// Saved on each tap, like the toggle.
    private func setAppearance(icon newIcon: String? = nil, colorIndex newIndex: Int? = nil) {
        guard collection.modelContext != nil, !collection.isDeleted else { return }
        let nextIcon = newIcon ?? icon, nextIndex = newIndex ?? colorIndex
        perform {
            try JournalOrganizationStore.setAppearance(collection, icon: nextIcon, colorIndex: nextIndex, in: modelContext)
            icon = nextIcon
            colorIndex = nextIndex
        }
    }

    private func saveName() {
        // Deleted from here, or never readable: nothing to rename.
        guard collection.modelContext != nil, !collection.isDeleted, let current = collection.payload?.name else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != current else { return }
        perform { try JournalOrganizationStore.rename(collection, to: trimmed, in: modelContext) }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch {
            errorMessage = String(localized: "This device can't encrypt right now. Try again once it's unlocked.")
        }
    }
}

/// Name prompts the list needs (new collection from "Move to", save current view).
struct OrganizationPrompts: ViewModifier {
    @Binding var newCollectionFor: Entry?
    @Binding var savingView: Bool
    let saveView: (String) -> Void
    @Environment(\.modelContext) private var modelContext
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { newCollectionFor != nil }, set: { if !$0 { newCollectionFor = nil } })) {
                NewCollectionSheet(confirmTitle: "Create and move") { collection in
                    if let entry = newCollectionFor {
                        try? JournalOrganizationStore.move([entry], to: collection.id, in: modelContext)
                    }
                }
            }
            .alert("Save current view", isPresented: $savingView) {
                TextField("Name", text: $name)
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { saveView(trimmed) }
                    name = ""
                }
                Button("Cancel", role: .cancel) { name = "" }
            } message: {
                Text("Saves the search, filters and sort. Relative dates such as This month update when you open it.")
            }
    }
}

#if os(macOS) && DEBUG
extension Notification.Name {
    /// Snapshot mode only: pushes the collection whose id is the object, as a row click does.
    static let mirrorMacDebugOpenCollection = Notification.Name("mirror.mac.debug.openCollection")
}
#endif
