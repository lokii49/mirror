import SwiftUI
import SwiftData

/// The bottom bar while selecting entries in the list: count, Select All, Move to…, Delete, Done.
/// Delete moves them to Recently Deleted (with the app's Undo toast).
struct EntrySelectionBar: View {
    let count: Int
    let lookup: CollectionLookup
    let allSelected: Bool
    let toggleAll: () -> Void
    let move: (UUID?) -> Void
    let delete: () -> Void
    let done: () -> Void

    @State private var creating = false

    private var accent: Color { Color.accentColor }

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(MirrorTheme.inkBorder)
            HStack(spacing: 16) {
                Button(allSelected ? "Deselect All" : "Select All", action: toggleAll)
                    .scaledFont(15, weight: .medium)
                Spacer(minLength: 4)
                Text(count == 0 ? String(localized: "Select entries") : String(localized: "\(count) selected"))
                    .scaledFont(14, weight: .semibold, design: .default)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                Menu {
                    Button("Unfiled", systemImage: "tray") { move(nil) }
                    ForEach(lookup.items) { item in
                        Button(item.name, systemImage: item.icon) { move(item.id) }
                    }
                    Divider()
                    Button("New collection…", systemImage: "folder.badge.plus") {
                        creating = true
                    }
                } label: {
                    Image(systemName: "folder")
                        .scaledFont(18, weight: .semibold)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .disabled(count == 0)
                .accessibilityLabel("Move to")
                Button(role: .destructive, action: delete) {
                    Image(systemName: "trash")
                        .scaledFont(18, weight: .semibold)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .disabled(count == 0)
                .accessibilityLabel("Delete")
                Button("Done", action: done)
                    .scaledFont(15, weight: .semibold)
            }
            .tint(accent)
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .sheet(isPresented: $creating) {
            NewCollectionSheet(confirmTitle: "Create and move") { move($0.id) }
        }
    }
}

/// The row's selection mark while selecting.
struct EntrySelectionMark: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .scaledFont(22)
            .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}
