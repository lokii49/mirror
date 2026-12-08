import SwiftUI
import SwiftData

/// Which collection the entry goes in: Unfiled, an existing one, or a new one made here.
/// Its own view with its own query, so `WriteView.body` gains no modifiers (Debug stack limit).
struct WriteCollectionPicker: View {
    enum Style { case chip, macToolbar }

    @Binding var selection: UUID?
    var style: Style = .chip
    /// Called after the selection changes, so the editor can save its draft.
    var onChange: () -> Void = {}

    @Query private var collections: [JournalCollection]
    @State private var creating = false

    private var lookup: CollectionLookup { CollectionLookup(collections) }

    /// A collection deleted (or not synced yet) reads as Unfiled; the id is kept until changed.
    private var selectedItem: CollectionLookup.Item? {
        selection.flatMap { id in lookup.items.first { $0.id == id } }
    }

    var body: some View {
        Menu {
            Button {
                select(nil)
            } label: {
                Label("Unfiled", systemImage: selectedItem == nil ? "checkmark" : "tray")
            }
            ForEach(lookup.items) { item in
                Button {
                    select(item.id)
                } label: {
                    Label(item.name, systemImage: selectedItem?.id == item.id ? "checkmark" : item.icon)
                }
            }
            Divider()
            Button("New collection…", systemImage: "folder.badge.plus") {
                creating = true
            }
        } label: {
            label
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Collection")
        .accessibilityValue(selectedItem?.name ?? String(localized: "Unfiled"))
        .accessibilityIdentifier("write.collection")
        // On a background view, not the Menu: on the Mac a sheet attached to the Menu itself never
        // presented (the menu is AppKit-hosted), so "New collection…" did nothing there.
        .background {
            Color.clear.sheet(isPresented: $creating) {
                NewCollectionSheet(message: "This entry goes in it when you save.") { select($0.id) }
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        switch style {
        case .chip:
            // Option A (owner 2026-11-06): the collection by name, as quiet text like Add tag.
            WriteHeaderTextLabel(title: "Unfiled",
                                 systemImage: selectedItem?.icon ?? "folder",
                                 isVerbatim: selectedItem != nil,
                                 verbatim: selectedItem?.name,
                                 tint: selectedItem.map { CollectionAppearance.swatch($0.colorIndex)?.color ?? MirrorTheme.violet })
        case .macToolbar:
            Image(systemName: selectedItem == nil ? "folder" : "folder.fill")
                .scaledFont(15)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
    }

    private func select(_ id: UUID?) {
        selection = id
        onChange()
    }
}

/// The collection Entries is showing, so a new entry in Write can start there. Per device.
enum WriteCollectionDefault {
    private static let key = "mirror.write.viewedCollection"

    static var viewed: EntryFilterCriteria.CollectionScope {
        get {
            UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)).map { .collection($0) } ?? .all
        }
        set {
            if case .collection(let id) = newValue {
                UserDefaults.standard.set(id.uuidString, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// The viewed collection's id if it still exists.
    @MainActor
    static func collectionForNewEntry(in context: ModelContext) -> UUID? {
        guard case .collection(let id) = viewed else { return nil }
        var descriptor = FetchDescriptor<JournalCollection>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0 ? id : nil
    }
}

/// A quiet text button in the Write header's second row (collection, Add tag): icon and
/// words in the secondary colour, no pill, a 32 pt target.
struct WriteHeaderTextLabel: View {
    var title: LocalizedStringKey
    var systemImage: String
    var isVerbatim = false
    /// The user's own text (a collection name), shown as typed.
    var verbatim: String? = nil
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .scaledFont(13, weight: .semibold)
            Group {
                if isVerbatim, let verbatim {
                    Text(verbatim)
                } else {
                    Text(title)
                }
            }
            .scaledFont(14, weight: .medium, design: .default)
            .textCase(nil)
            .kerning(0)
            .lineLimit(1)
        }
        .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(MirrorTheme.textSecondary))
        .frame(minHeight: 32)
        .contentShape(Rectangle())
    }
}
