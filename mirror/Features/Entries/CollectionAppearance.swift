import SwiftUI
import SwiftData

/// A collection's colour and the icons it can pick (backlog 12, owner 2026-12-06: picker on the
/// collection's page and when creating one; style 2 — the colour is on the icon, the picked
/// chip, Organize's tile and Write's label).
///
/// `JournalCollection.Payload.colorIndex` indexes `swatches`, and the index syncs, so the order
/// is frozen: 0 = no colour (the grey look collections had before 3.1.10), 1 Rose, 2 Sand,
/// 3 Olive, 4 Mint, 5 Aqua, 6 Sky, 7 Iris. New colours go on the end. An index past the end (a
/// later version's colour) draws as no colour and is kept unless the user picks again.
/// Versions before 3.1.10 sync the index and never draw it.
///
/// Picked away from the twelve mood colours and the plum accent (CIE76 ΔE ≥ 14.6 in both
/// themes). `color` is ≥ 4.5:1 on `inkRaised` and on its own `tint` in both themes; `tint` is
/// an opaque mix (18 % over inkBase dark, 14 % over inkRaised paper), so those figures hold.
enum CollectionAppearance {
    struct Swatch: Identifiable {
        let index: Int
        let name: LocalizedStringResource
        let color: Color
        let tint: Color
        var id: Int { index }
    }

    static let swatches: [Swatch] = [
        Swatch(index: 0, name: LocalizedStringResource("No color", comment: "Collection color: none"),
               color: MirrorTheme.textSecondary, tint: MirrorTheme.inkRaised),
        Swatch(index: 1, name: LocalizedStringResource("Rose", comment: "Collection color"),
               color: MirrorTheme.hex(0xE6A8A8, 0x861313), tint: MirrorTheme.hex(0x3A2B2D, 0xEBD9D5)),
        Swatch(index: 2, name: LocalizedStringResource("Sand", comment: "Collection color"),
               color: MirrorTheme.hex(0xDFCA9F, 0x825E17), tint: MirrorTheme.hex(0x39312B, 0xEBE3D6)),
        Swatch(index: 3, name: LocalizedStringResource("Olive", comment: "Collection color"),
               color: MirrorTheme.hex(0xE0EBAD, 0x5C6336), tint: MirrorTheme.hex(0x39372E, 0xE6E4DA)),
        Swatch(index: 4, name: LocalizedStringResource("Mint"),
               color: MirrorTheme.hex(0xC2F0C2, 0x366336), tint: MirrorTheme.hex(0x333832, 0xE0E4DA)),
        Swatch(index: 5, name: LocalizedStringResource("Aqua", comment: "Collection color"),
               color: MirrorTheme.hex(0x99E6E6, 0x366363), tint: MirrorTheme.hex(0x2C3738, 0xE0E4E1)),
        Swatch(index: 6, name: LocalizedStringResource("Sky", comment: "Collection color"),
               color: MirrorTheme.hex(0x9FBFDF, 0x174C82), tint: MirrorTheme.hex(0x2D3037, 0xDCE1E5)),
        Swatch(index: 7, name: LocalizedStringResource("Iris", comment: "Collection color"),
               color: MirrorTheme.hex(0xAA9FDF, 0x291782), tint: MirrorTheme.hex(0x2F2A37, 0xDED9E5)),
    ]

    /// The colour to draw, or nil for no colour (0, negative, or a later version's index).
    static func swatch(_ index: Int) -> Swatch? {
        index > 0 && index < swatches.count ? swatches[index] : nil
    }

    struct Icon: Identifiable {
        let symbol: String
        let name: LocalizedStringResource
        var id: String { symbol }
    }

    static let icons: [Icon] = [
        Icon(symbol: "folder", name: LocalizedStringResource("Folder", comment: "Collection icon")),
        Icon(symbol: "book", name: LocalizedStringResource("Book", comment: "Collection icon")),
        Icon(symbol: "heart", name: LocalizedStringResource("Heart", comment: "Collection icon")),
        Icon(symbol: "briefcase", name: LocalizedStringResource("Briefcase", comment: "Collection icon")),
        Icon(symbol: "airplane", name: LocalizedStringResource("Airplane", comment: "Collection icon")),
        Icon(symbol: "house", name: LocalizedStringResource("House", comment: "Collection icon")),
        Icon(symbol: "leaf", name: LocalizedStringResource("Leaf", comment: "Collection icon")),
        Icon(symbol: "star", name: LocalizedStringResource("Star", comment: "Collection icon")),
        Icon(symbol: "moon", name: LocalizedStringResource("Moon", comment: "Collection icon")),
        Icon(symbol: "sun.max", name: LocalizedStringResource("Sun", comment: "Collection icon")),
        Icon(symbol: "music.note", name: LocalizedStringResource("Music", comment: "Collection icon")),
        Icon(symbol: "camera", name: LocalizedStringResource("Camera", comment: "Collection icon")),
        Icon(symbol: "pencil", name: LocalizedStringResource("Pencil", comment: "Collection icon")),
        Icon(symbol: "cup.and.saucer", name: LocalizedStringResource("Cup", comment: "Collection icon")),
        Icon(symbol: "dumbbell", name: LocalizedStringResource("Dumbbell", comment: "Collection icon")),
        Icon(symbol: "graduationcap", name: LocalizedStringResource("Graduation cap", comment: "Collection icon")),
        Icon(symbol: "person.2", name: LocalizedStringResource("People", comment: "Collection icon")),
        Icon(symbol: "lightbulb", name: LocalizedStringResource("Light bulb", comment: "Collection icon")),
        Icon(symbol: JournalOrganizationStore.scratchIcon, name: LocalizedStringResource("Note")),
        Icon(symbol: "mappin", name: LocalizedStringResource("Map pin", comment: "Collection icon")),
        Icon(symbol: "gift", name: LocalizedStringResource("Gift", comment: "Collection icon")),
        Icon(symbol: "pawprint", name: LocalizedStringResource("Paw print", comment: "Collection icon")),
        Icon(symbol: "fork.knife", name: LocalizedStringResource("Fork and knife", comment: "Collection icon")),
        Icon(symbol: "sparkles", name: LocalizedStringResource("Sparkles", comment: "Collection icon")),
    ]
}

/// A collection chip as the Entries bar draws it. Picked: the collection's tint with its colour
/// (plum, as before, when it has none). Not picked: the icon in its colour, the name grey.
struct CollectionChipLabel: View {
    let title: String
    let icon: String
    var colorIndex: Int = 0
    let selected: Bool

    var body: some View {
        let swatch = CollectionAppearance.swatch(colorIndex)
        let text = selected ? (swatch?.color ?? MirrorTheme.violetLight) : MirrorTheme.textSecondary
        let iconColor = selected ? text : (swatch?.color ?? MirrorTheme.textSecondary)
        let fill = selected ? (swatch?.tint ?? MirrorTheme.violetDim) : MirrorTheme.inkRaised
        // An HStack, not a Label: inside a Form (the Preview row) a Label takes the list's wide
        // icon column.
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            Text(verbatim: title)
        }
        .scaledFont(12, weight: .medium, design: .default)
        .textCase(nil)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(fill, in: Capsule())
        .foregroundStyle(text)
    }
}

/// Organize's row icon: a filled tile in the collection's colour (grey when it has none).
struct CollectionTile: View {
    let icon: String
    let colorIndex: Int

    // The Mac list's icon slot is narrower; a 28 pt tile ran into the name there.
    #if os(macOS)
    private let side: CGFloat = 20, corner: CGFloat = 5, glyph: CGFloat = 11
    #else
    private let side: CGFloat = 28, corner: CGFloat = 7, glyph: CGFloat = 14
    #endif

    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(CollectionAppearance.swatch(colorIndex)?.color ?? MirrorTheme.textSecondary)
            .frame(width: side, height: side)
            .overlay {
                Image(systemName: icon)
                    .font(.system(size: glyph, weight: .semibold))
                    .foregroundStyle(MirrorTheme.hex(0x141012, 0xFFFFFF))
            }
            .accessibilityHidden(true)
    }
}

/// Preview, Color and Icon sections for a collection's page and the New collection sheet.
/// Each tap changes the bindings at once; the caller decides when to save.
struct CollectionAppearancePicker: View {
    let name: String
    @Binding var icon: String
    @Binding var colorIndex: Int

    private let cells = [GridItem(.adaptive(minimum: 44, maximum: 56), spacing: 6)]

    var body: some View {
        Section {
            HStack {
                CollectionChipLabel(title: name.isEmpty ? String(localized: "New collection") : name,
                                    icon: icon, colorIndex: colorIndex, selected: true)
                CollectionChipLabel(title: name.isEmpty ? String(localized: "New collection") : name,
                                    icon: icon, colorIndex: colorIndex, selected: false)
            }
            .accessibilityHidden(true)
        } header: {
            Text("Preview")
        }
        Section {
            LazyVGrid(columns: cells, spacing: 6) {
                ForEach(CollectionAppearance.swatches) { swatch in
                    swatchButton(swatch)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Color")
        } footer: {
            Text(CollectionAppearance.swatch(colorIndex)?.name ?? CollectionAppearance.swatches[0].name)
        }
        Section {
            LazyVGrid(columns: cells, spacing: 6) {
                ForEach(CollectionAppearance.icons) { item in
                    iconButton(item)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Icon")
        }
    }

    private func swatchButton(_ swatch: CollectionAppearance.Swatch) -> some View {
        let selected = (CollectionAppearance.swatch(colorIndex)?.index ?? 0) == swatch.index
        return Button {
            colorIndex = swatch.index
        } label: {
            ZStack {
                if swatch.index == 0 {
                    Image(systemName: "circle.slash")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(MirrorTheme.textSecondary)
                } else {
                    Circle().fill(swatch.color).frame(width: 28, height: 28)
                }
                if selected {
                    Circle().stroke(MirrorTheme.textPrimary, lineWidth: 2).frame(width: 38, height: 38)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(swatch.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("collection.color.\(swatch.index)")
    }

    private func iconButton(_ item: CollectionAppearance.Icon) -> some View {
        let selected = icon == item.symbol
        let swatch = CollectionAppearance.swatch(colorIndex)
        return Button {
            icon = item.symbol
        } label: {
            Image(systemName: item.symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(selected ? (swatch?.color ?? MirrorTheme.violetLight) : MirrorTheme.textSecondary)
                .frame(width: 44, height: 44)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(swatch?.tint ?? MirrorTheme.violetDim)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.name))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("collection.icon.\(item.symbol)")
    }
}

/// Name, colour and icon for a new collection. Every "New collection…" opens this (Organize,
/// Write's collection menu, Move to, the selection bar); the caller gets the saved collection.
struct NewCollectionSheet: View {
    var confirmTitle: LocalizedStringKey = "Create"
    var message: LocalizedStringKey? = nil
    let onCreate: (JournalCollection) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var icon = "folder"
    @State private var colorIndex = 0
    @State private var failed = false
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        // iPhone/iPad: return only puts the keyboard away, so a colour and icon can
                        // still be picked; Create saves. Mac: Return creates, as in a dialog.
                        #if os(macOS)
                        .onSubmit(create)
                        #else
                        .onSubmit { nameFocused = false }
                        #endif
                        .accessibilityIdentifier("collection.new.name")
                } footer: {
                    if let message { Text(message) }
                }
                CollectionAppearancePicker(name: trimmed, icon: $icon, colorIndex: $colorIndex)
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 420, idealWidth: 460, minHeight: 520, idealHeight: 600)
            #endif
            .navigationTitle("New collection")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: create)
                        .disabled(trimmed.isEmpty)
                        .accessibilityIdentifier("collection.new.create")
                }
            }
            .onAppear { nameFocused = true }
            .alert("Couldn't save", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("This device can't encrypt right now. Try again once it's unlocked.")
            }
        }
    }

    private func create() {
        guard !trimmed.isEmpty else { return }
        do {
            let collection = try JournalOrganizationStore.createCollection(name: trimmed, icon: icon,
                                                                           colorIndex: colorIndex, in: modelContext)
            onCreate(collection)
            dismiss()
        } catch {
            failed = true
        }
    }
}
