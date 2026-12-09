#if os(macOS)
import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers
import ImageIO

// The Mac Write screen's chrome, built to the approved design: a 52 pt toolbar, a 680 pt
// editor column with the date line above and mood/tag chips below, and a status bar. The
// behavior behind every control is WriteView's existing logic.

extension WriteView {

    // MARK: - Entry date

    /// The date and time of the entry. Changes apply as they are made, through the same
    /// `entryDate` the save reads.
    var macDatePopover: some View {
        MacEntryDatePopover(date: chosenEntryDate) { showDatePicker = false }
    }

    // MARK: - Toolbar

    var macToolbar: some View {
        HStack(spacing: 6) {
            if entry != nil {
                // Editing an existing entry in the reader pane: the way back to the reader.
                macIconButton("chevron-left", label: "Back") { saveAndDismiss() }
                    .disabled(pendingDelete)   // saves; nothing to save while Delete counts down
                    .help("Back to the entry. Saves your changes (Esc leaves without saving).")
            } else if macStandaloneWindow {
                // A window of its own: room for the traffic lights instead of a sidebar button.
                Color.clear.frame(width: 56, height: 1)
            } else {
                macIconButton("sidebar", label: "Hide sidebar") {
                    NotificationCenter.default.post(name: .mirrorMacToggleSidebar, object: nil)
                }
            }

            Button { showDatePicker = true } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry == nil ? LocalizedStringKey("New entry") : LocalizedStringKey("Edit entry"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MacTokens.ink)
                        .lineLimit(1)
                    // In the reader pane there is no room for the date; the line above the text shows it.
                    if entry == nil {
                        Text(noteDate, format: .dateTime.weekday(.wide).day().month(.wide))
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTokens.secondaryInk)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Change date")
            .help("Change the entry's date and time")
            .popover(isPresented: $showDatePicker, arrowEdge: .bottom) { macDatePopover }

            Spacer(minLength: 4)

            // Focus mode leaves the text: the formatting, mood, tag, collection, drafts and Talk it out
            // groups step aside, as on iPhone and iPad (owner, 2026-11-06). Save stays: ⌘↩ is the Mac habit.
            if !focusMode {
                // Notes-style capsule groups. B / I / U live in the Aa popover, as in Notes; ⌘B / ⌘I / ⌘U and
                // the Format menu still apply them directly.
                HStack(spacing: 2) {
                    macToolbarButton(label: "Text formatting", isOn: showFormattingPanel) {
                        showFormattingPanel.toggle()
                    } content: {
                        Text("Aa").font(.system(size: 15, weight: .medium))
                    }
                    .popover(isPresented: $showFormattingPanel, arrowEdge: .bottom) {
                        MacNotesFormatPopover(state: panelState, dismiss: { showFormattingPanel = false })
                    }
                    macToolbarButton(label: "Checklist", isOn: panelState.activeParagraphStyle == .checklistUnchecked
                                     || panelState.activeParagraphStyle == .checklistChecked) {
                        applyTextCommand(.checklist)
                    } content: {
                        Image(systemName: "checklist").font(.system(size: 15))
                    }
                    macToolbarButton(label: "Add photo", isOn: false) { macChoosePhoto() } content: {
                        MacIcon(name: "image", size: 17)
                    }
                    // The recorder iOS opens from Record Audio: pause, listen back, then add (owner,
                    // 2026-11-06). It replaces the inline recording row on the Mac.
                    macToolbarButton(label: "Record voice note", isOn: showRecorderSheet) { showRecorderSheet = true } content: {
                        MacIcon(name: "mic", size: 17)
                    }
                }
                .modifier(MacToolbarCapsule())

                HStack(spacing: 2) {
                    Menu {
                        macMoodMenuItems
                    } label: {
                        // The chosen mood is named in the bar (design review 2026-10-21: one action
                        // bar holds formatting, mood, tags and Save); the smile stands in until then.
                        if let mood = viewModel.selectedMood {
                            HStack(spacing: 6) {
                                Circle().fill(MirrorTheme.moodColor(for: mood)).frame(width: 7, height: 7)
                                Text(MirrorTheme.localizedMoodName(for: mood))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                        } else {
                            MacIcon(name: "smile", size: 17)
                                .frame(width: 34, height: 30)
                                .contentShape(Rectangle())
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .foregroundStyle(viewModel.selectedMood == nil ? MacTokens.controlInk : MacTokens.accent)
                    .accessibilityLabel("Mood")
                    .help("Mood")
                    macToolbarButton(label: "Add tag", isOn: false) { showTagInput = true } content: {
                        MacIcon(name: "tag", size: 17)
                    }
                    WriteCollectionPicker(selection: $entryCollectionID, style: .macToolbar)
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .foregroundStyle(entryCollectionID == nil ? MacTokens.controlInk : MacTokens.accent)
                        .help("Collection")
                    if takesSavedDrafts {
                        WriteDraftsMenu(style: .macToolbar, canSave: hasDraftContent, save: saveToDrafts,
                                        resume: continueSavedDraft)
                            .menuStyle(.button)
                            .buttonStyle(.plain)
                            .foregroundStyle(MacTokens.controlInk)
                            .help("Drafts")
                    }
                }
                .modifier(MacToolbarCapsule())

                if SubscriptionService.offersTalkItOut(for: SubscriptionService.shared.tier) {
                    Button { presentTalkItOut() } label: {
                        Text("Talk it out")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(MacTokens.accentInk)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(MacTokens.surface, in: Capsule())
                            .overlay { Capsule().stroke(MacTokens.controlBorder, lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .disabled(draftIsKeptOut)
                    .padding(.leading, 6)
                    .fixedSize()
                    .help(draftIsKeptOut ? Text("Off for notes kept out of reflections") : Text("Talk it out"))
                }
            }

            macToolbarButton(label: focusMode ? "Exit focus mode" : "Focus mode", isOn: focusMode) {
                withAnimation(.easeInOut(duration: 0.2)) { focusMode.toggle() }
            } content: {
                Image(systemName: focusMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .medium))
            }
            .keyboardShortcut(focusMode ? KeyboardShortcut(.escape, modifiers: []) : nil)

            // Save sits at the end of the one bar; the bottom edge of the window is free. ⌘↩ is
            // the File menu's Save Entry (MacCommands), which calls the same save.
            Button {
                if entry == nil { saveDraft() } else { saveAndDismiss() }
            } label: {
                Text("Save entry")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(MirrorTheme.buttonFill, in: Capsule())
                    .opacity(hasDraftContent ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .fixedSize()
            .disabled(!hasDraftContent)
            .accessibilityLabel("Save entry")
            .help("⌘↩ to save")
        }
        .padding(.horizontal, 16)
        .frame(height: MacTokens.chromeHeight)
        .background(MacTokens.windowBackground)
        // Add Link › Link to an Entry… (the Mac's toolbar hosts it, as iOS's More menu does).
        .sheet(isPresented: $showEntryLinkPicker) {
            EntryLinkPicker(excluding: entry?.id) { applyTextCommand(.link(url: EntryLinks.urlString(for: $0))) }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(MacTokens.divider).frame(height: 1) }
    }

    private func macIconButton(_ icon: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MacIcon(name: icon, size: 17)
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(MacHoverButtonStyle())
        .foregroundStyle(MacTokens.controlInk)
        .accessibilityLabel(label)
        .help(label)
    }

    /// A button inside one of the Notes-style capsule groups.
    private func macToolbarButton<Content: View>(label: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void,
                                                @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .foregroundStyle(isOn ? MacTokens.accent : MacTokens.controlInk)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(MacHoverButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(label)
    }

    @ViewBuilder
    private var macMoodMenuItems: some View {
        Button {
            detectMoodWithMirror()
        } label: {
            Label(isDetectingMood ? "Detecting..." : "Mirror suggests", systemImage: "sparkles")
            if !canSuggestMood { Text("Core required") } else if draftIsKeptOut { Text("Off for notes kept out of reflections") }
        }
        .disabled(viewModel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isDetectingMood || !canSuggestMood || draftIsKeptOut)
        Divider()
        ForEach(MirrorTheme.moodOptions, id: \.self) { mood in
            Button {
                moodWasSuggested = false
                viewModel.selectedMood = viewModel.selectedMood == mood ? nil : mood
            } label: {
                Text(MirrorTheme.localizedMoodName(for: mood))
            }
        }
        if viewModel.selectedMood != nil {
            Divider()
            Button("Clear mood") {
                moodWasSuggested = false
                viewModel.selectedMood = nil
            }
        }
    }

    // MARK: - Editor column

    /// "Wednesday" over "30 September · 9:42 AM": the iPhone's date title (option A, owner
    /// 2026-11-06). The toolbar's date button changes it, so no chevron here.
    var macDateLine: some View {
        WriteDateTitle(date: noteDate, showsChevron: false, primary: MacTokens.ink, secondary: MacTokens.secondaryInk,
                       isNow: entry == nil && !entryDateChosen)
            .padding(.horizontal, 20)
            .padding(.top, 56)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Mood chip, tag chips and the suggestion hint, under the text.
    var macChipsRow: some View {
        ViewThatFits(in: .horizontal) {
            macChips
            ScrollView(.horizontal) { macChips }
                .scrollIndicators(.hidden)
                .frame(height: 26)
        }
        .padding(.horizontal, 20)
        .padding(.top, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var macChips: some View {
        HStack(spacing: 10) {
            // The mood is named in the toolbar's mood control; here only the tags and the hint.
            ForEach(entryTags, id: \.self) { tag in
                HStack(spacing: 4) {
                    Text("#\(MirrorTheme.localizedTagName(for: tag))")
                        .font(.system(size: 12.5))
                    Button {
                        entryTags.removeAll { $0 == tag }
                        if entry == nil { saveDraftToStorage() }
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove tag")
                }
                .foregroundStyle(MacTokens.controlInk)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(MacTokens.surface, in: Capsule())
                .overlay { Capsule().stroke(MacTokens.controlBorder, lineWidth: 1) }
            }
            if showTagInput {
                TextField("tag", text: $tagText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .frame(width: 90)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(MacTokens.surface, in: Capsule())
                    .overlay { Capsule().stroke(MacTokens.accent, lineWidth: 1) }
                    .onSubmit {
                        commitTag()
                        showTagInput = false
                    }
                    .focused($tagFieldFocused)
                    .onAppear { DispatchQueue.main.async { tagFieldFocused = true } }
                // The tags already used in the journal, as iPhone offers them (owner, 2026-11-06).
                ForEach(filteredTagSuggestions.prefix(6), id: \.self) { tag in
                    Button {
                        entryTags.append(tag)
                        tagText = ""
                        showTagInput = false
                        if entry == nil { saveDraftToStorage() }
                    } label: {
                        Text("#\(MirrorTheme.localizedTagName(for: tag))")
                            .font(.system(size: 12.5))
                            .foregroundStyle(MacTokens.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(MacTokens.accent.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Add this tag")
                }
            }
            if viewModel.selectedMood != nil, moodWasSuggested {
                Text("Mood suggested from your entry. Change it any time.")
                    .font(.system(size: 12))
                    .foregroundStyle(MacTokens.secondaryInk)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Photos

    /// Thumbnails of the attached photos and the drop zone, under the chips.
    var macPhotosRow: some View {
        let photos = photoDataArray
        let placements = PhotoPlacement.byPhoto(PhotoPlacement.placements(
            text: viewModel.text, inlineStyleData: inlineStyleData, hasPicture: { $0 < photos.count },
            isLandscape: { $0 < photos.count && PhotoRuns.isLandscape(photos[$0]) }))
        return ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(photoDataArray.indices, id: \.self) { index in
                    MacPhotoTile(
                        data: photoDataArray[index],
                        // How the reader draws it and what each size stores (`PhotoPlacement`).
                        placement: placements[index],
                        onOpen: { fullscreenPhotoIndex = index },
                        onRemove: { macRemovePhoto(at: index) },
                        onSize: { macSetPhotoSize(stored: $0, at: index) }
                    )
                }
                MacPhotoDropZone(onChoose: { macChoosePhoto() }, onData: { macAttachPhoto(data: $0) })
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: 92)
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Opens a file chooser and attaches the chosen image, the same way the iOS picker does.
    func macChoosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(url.pathExtension.isEmpty ? "image" : url.pathExtension)
            try FileManager.default.copyItem(at: url, to: tempURL)
            handlePickedPhoto(.success(tempURL))
        } catch {
            handlePickedPhoto(.failure(error))
        }
    }

    /// Attaches image data that arrived by drop or paste.
    func macAttachPhoto(data: Data) {
        isAttachingPhoto = true
        Task {
            let prepared = await Task.detached(priority: .userInitiated) { preparedInlinePhotoData(from: data) }.value
            let index = photoDataArray.count
            photoDataArray.append(prepared)
            viewModel.text = textWithInlinePhotoToken(viewModel.text, at: index)
            isAttachingPhoto = false
        }
    }

    func macRemovePhoto(at index: Int) {
        guard photoDataArray.indices.contains(index) else { return }
        let oldText = viewModel.text
        let oldPhotos = photoDataArray
        // How the reader drew each photo before, in text order.
        let before = PhotoPlacement.placements(
            text: oldText, inlineStyleData: inlineStyleData, hasPicture: { $0 < oldPhotos.count },
            isLandscape: { $0 < oldPhotos.count && PhotoRuns.isLandscape(oldPhotos[$0]) })
        // Its token, its line, its styles go; higher photo numbers move down by one, wherever
        // their tokens are (at the end, or between lines since Mac 1.1.9).
        guard let removed = NoteEditorCodec.removingPhoto(
            number: index, text: oldText, textStyleData: viewModel.textStyleData, inlineStyleData: inlineStyleData) else { return }
        photoDataArray.remove(at: index)
        viewModel.text = removed.text
        viewModel.textStyleData = removed.textStyleData
        // The other photos keep their sizes (and links), and a tile whose row just lost this
        // photo stays a tile (`PhotoPlacement.keepingTiles`).
        let photos = photoDataArray
        let wasTile: [Bool?] = before.filter { $0.photoIndex != index }.map(\.isTile)
        inlineStyleData = PhotoPlacement.keepingTiles(
            wasTile: wasTile, text: viewModel.text, inlineStyleData: removed.inlineStyleData,
            hasPicture: { $0 < photos.count }, isLandscape: { $0 < photos.count && PhotoRuns.isLandscape(photos[$0]) })
        if entry == nil { saveDraftToStorage() }
    }

    /// Small / Medium / Full from a thumbnail's menu: how the photo reads in the entry (the
    /// reader on every device, and the iPhone and iPad editor). Mac's editor keeps thumbnails.
    func macSetPhotoSize(stored: String?, at index: Int) {
        guard let offset = PhotoSizes.inlineOffsets(in: viewModel.text).first(where: { $0.photoIndex == index })?.offset else { return }
        inlineStyleData = PhotoSizes.setting(stored: stored, atInlineOffset: offset, in: inlineStyleData)
        if entry == nil { saveDraftToStorage() }
    }

    // MARK: - Status line

    /// Word count and the draft's save state, under the chips in the column. This was a bar
    /// along the bottom of the window with the Save button; Save moved into the toolbar
    /// (design review 2026-10-21), so the bottom edge is free and the status reads with the text.
    var macStatusLine: some View {
        HStack(spacing: 14) {
            // Toward the daily word goal, as on iPhone: a ring once it's in sight, a check at it.
            HStack(spacing: 5) {
                if viewModel.wordCount >= dailyWordGoal {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MirrorTheme.green)
                } else if viewModel.wordCount >= 50 {
                    WordGoalRing(progress: Double(viewModel.wordCount) / Double(max(dailyWordGoal, 1)))
                }
                Text(viewModel.wordCount == 1 ? "1 word" : "\(viewModel.wordCount) words")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(viewModel.wordCount >= dailyWordGoal ? AnyShapeStyle(MirrorTheme.green) : AnyShapeStyle(MacTokens.secondaryInk))
                if viewModel.wordCount >= 50 && viewModel.wordCount < dailyWordGoal {
                    Text("/ \(dailyWordGoal)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(MacTokens.secondaryInk.opacity(0.7))
                }
            }
            .accessibilityElement(children: .combine)
            DraftSaveStatusLabel(state: draftSaveState, retry: retryDraftSave)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Continuity Camera into the entry: each image from File › Import from iPhone (Take Photo, Scan
/// Documents) becomes a photo.
struct MacContinuityCameraImport: ViewModifier {
    let attach: (Data) -> Void

    func body(content: Content) -> some View {
        content.importableFromServices(for: NSImage.self) { images in
            let photos = images.compactMap { image -> Data? in
                guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
                return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
            }
            photos.forEach(attach)
            return !photos.isEmpty
        }
    }
}

/// The system draws a soft band under a bar that overlaps scrolling content (macOS 26). The board
/// has a flat toolbar over a flat background, so the effect is turned off.
struct MacNoScrollEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
    }
}

/// Centers the scrolling content in the board's 680 pt column (plus the 20 pt side padding
/// every child already has).
struct MacEditorColumn: ViewModifier {
    @AppStorage(MacPrefs.widthKey) private var lineWidth = MacPrefs.LineWidth.comfortable.rawValue

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: MacPrefs.lineWidth(lineWidth).column + 40)
            .frame(maxWidth: .infinity)
    }
}

/// One attached photo: a 132 x 92 thumbnail, opened on click, removable from its menu or the
/// hover button.
struct MacPhotoTile: View {
    let data: Data
    /// How the reader draws this photo and what each size stores; nil when its token is missing.
    var placement: PhotoPlacement? = nil
    let onOpen: () -> Void
    let onRemove: () -> Void
    var onSize: (String?) -> Void = { _ in }
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    MacTokens.surface
                }
            }
            .frame(width: 132, height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(MacTokens.controlBorder, lineWidth: 1) }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)

            if hovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .accessibilityLabel("Remove photo")
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            // The tick is what the reader draws; each choice stores what `PhotoPlacement` says (the
            // one rule the iPhone editor, its menu and the reader share).
            if let placement {
                Picker("Photo Size", selection: Binding(get: { placement.tick }, set: { onSize(placement.storedValue(for: $0)) })) {
                    ForEach(placement.options, id: \.self) { option in
                        switch option {
                        case .thumbnail: Text("Thumbnail").tag(option)
                        case .small: Text("Small").tag(option)
                        case .medium: Text("Medium").tag(option)
                        case .full: Text("Full Width").tag(option)
                        }
                    }
                }
                .pickerStyle(.inline)
                Divider()
            }
            Button("Remove photo", role: .destructive, action: onRemove)
        }
        .task(id: data.count) { image = Self.thumbnail(from: data) }
        .accessibilityLabel("Photo")
        .accessibilityAddTraits(.isButton)
    }

    private static func thumbnail(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}

/// "Drop a photo or paste one": a dashed tile that also opens the file chooser on click.
struct MacPhotoDropZone: View {
    let onChoose: () -> Void
    let onData: (Data) -> Void
    @State private var targeted = false

    var body: some View {
        Button(action: onChoose) {
            Text("Drop a photo\nor paste one")
                .font(.system(size: 11.5))
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .foregroundStyle(MacTokens.secondaryInk)
                .frame(width: 132, height: 92)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(targeted ? MacTokens.accent : MacTokens.controlBorder,
                                      style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDrop(of: [.image, .fileURL], isTargeted: $targeted) { providers in
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                        if let data { DispatchQueue.main.async { onData(data) } }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url, let data = try? Data(contentsOf: url), NSImage(data: data) != nil {
                            DispatchQueue.main.async { onData(data) }
                        }
                    }
                }
            }
            return true
        }
        .accessibilityLabel("Add a photo")
    }
}

/// A month calendar in the app's own style for choosing an entry's day and time: quick chips for
/// today and yesterday, a dot under every day that already has an entry, future days off, and a
/// time field with a way back to now. The day keeps the time already chosen, and the result never
/// lands in the future.
struct MacEntryDatePopover: View {
    @Binding var date: Date
    let onDone: () -> Void

    @Query(sort: \Entry.createdAt, order: .reverse) private var entries: [Entry]
    @State private var month: Date
    @State private var daysWithEntries: Set<Date> = []
    @FocusState private var doneFocused: Bool
    private let calendar = Calendar.current

    init(date: Binding<Date>, onDone: @escaping () -> Void) {
        _date = date
        self.onDone = onDone
        _month = State(initialValue: Self.startOfMonth(date.wrappedValue))
    }

    static func startOfMonth(_ day: Date, calendar: Calendar = .current) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: day)) ?? day
    }

    /// `day`'s date with `time`'s hour and minute, held back to `now` if that is later.
    static func combining(day: Date, time: Date, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let t = calendar.dateComponents([.hour, .minute], from: time)
        let merged = calendar.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: day) ?? day
        return min(merged, now)
    }

    private var today: Date { calendar.startOfDay(for: Date()) }
    private var canGoForward: Bool { Self.startOfMonth(today) > month }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            quickChips
            VStack(spacing: 4) {
                weekdayRow
                dayGrid
            }
            Rectangle().fill(MacTokens.divider).frame(height: 1)
            timeRow
            HStack {
                Spacer()
                Button(action: onDone) {
                    Text("Done")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18)
                        .frame(height: 28)
                        .background(MacTokens.accentFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .focused($doneFocused)
            }
        }
        .padding(16)
        .frame(width: 300)
        // Without this the popover opens with the hour field selected, which looks like an edit in progress.
        .onAppear {
            doneFocused = true
            DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
        .background(MacTokens.surface)
        .task(id: entries.count) {
            daysWithEntries = Set(entries.map { calendar.startOfDay(for: $0.createdAt) })
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 4) {
            Text(month.formatted(.dateTime.month(.wide).year()))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MacTokens.ink)
            Spacer()
            navButton("chevron-left", label: "Previous month", enabled: true) {
                month = calendar.date(byAdding: .month, value: -1, to: month) ?? month
            }
            navButton("chevron", label: "Next month", enabled: canGoForward) {
                month = calendar.date(byAdding: .month, value: 1, to: month) ?? month
            }
        }
    }

    private func navButton(_ icon: String, label: LocalizedStringKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MacIcon(name: icon, size: 14)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? MacTokens.controlInk : MacTokens.secondaryInk.opacity(0.4))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }

    private var quickChips: some View {
        HStack(spacing: 8) {
            chip("Today", day: today)
            chip("Yesterday", day: calendar.date(byAdding: .day, value: -1, to: today) ?? today)
            Spacer(minLength: 0)
        }
    }

    private func chip(_ title: LocalizedStringKey, day: Date) -> some View {
        let selected = calendar.isDate(date, inSameDayAs: day)
        return Button { pick(day) } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? MacTokens.accentInk : MacTokens.controlInk)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(selected ? MacTokens.toggleActiveFill : Color.clear, in: Capsule())
                .overlay { if !selected { Capsule().stroke(MacTokens.controlBorder, lineWidth: 1) } }
        }
        .buttonStyle(.plain)
    }

    private var weekdayRow: some View {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                Text(symbols[(first + i) % 7])
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacTokens.secondaryInk)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// Six weeks, leading and trailing days of neighbouring months left blank.
    private var weeks: [[Date?]] {
        guard let range = calendar.range(of: .day, in: .month, for: month) else { return [] }
        let lead = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        for day in range { cells.append(calendar.date(byAdding: .day, value: day - 1, to: month)) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }

    private var dayGrid: some View {
        VStack(spacing: 2) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { i in
                        dayCell(week[i])
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dayCell(_ day: Date?) -> some View {
        if let day {
            let isFuture = day > today
            let isSelected = calendar.isDate(day, inSameDayAs: date)
            let isToday = calendar.isDate(day, inSameDayAs: today)
            let hasEntry = daysWithEntries.contains(calendar.startOfDay(for: day))
            Button { pick(day) } label: {
                VStack(spacing: 2) {
                    Text("\(calendar.component(.day, from: day))")
                        .font(.system(size: 13, weight: isSelected || isToday ? .semibold : .regular))
                        .monospacedDigit()
                    Circle()
                        .fill(hasEntry ? (isSelected ? Color.white : MacTokens.accent) : Color.clear)
                        .frame(width: 4, height: 4)
                }
                .foregroundStyle(isSelected ? Color.white : (isFuture ? MacTokens.secondaryInk.opacity(0.4) : MacTokens.ink))
                .frame(width: 34, height: 36)
                .background(isSelected ? MacTokens.accentFill : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if isToday && !isSelected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(MacTokens.accent.opacity(0.6), lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isFuture)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            Color.clear.frame(maxWidth: .infinity).frame(height: 36)
        }
    }

    private var timeRow: some View {
        HStack(spacing: 10) {
            Text("Time")
                .font(.system(size: 12.5))
                .foregroundStyle(MacTokens.secondaryInk)
            DatePicker("Entry time", selection: Binding(
                get: { date },
                set: { date = Self.combining(day: date, time: $0) }
            ), displayedComponents: .hourAndMinute)
                .datePickerStyle(.stepperField)
                .labelsHidden()
                .fixedSize()
            Spacer(minLength: 0)
            Button {
                date = Date()
                month = Self.startOfMonth(date)
            } label: {
                Text("Now")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacTokens.accentInk)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .overlay { Capsule().stroke(MacTokens.controlBorder, lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .help("Set the entry to the current date and time")
        }
    }

    private func pick(_ day: Date) {
        date = Self.combining(day: day, time: date)
        month = Self.startOfMonth(day)
    }
}
/// The rounded group around related toolbar buttons, as in Notes on the Mac: Liquid Glass on macOS 26,
/// a plain bordered capsule before that (the Mac target supports macOS 14).
struct MacToolbarCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .padding(.horizontal, 4)
                .glassEffect(.regular, in: Capsule())
        } else {
            content
                .padding(.horizontal, 4)
                .background(MacTokens.surface, in: Capsule())
                .overlay { Capsule().stroke(MacTokens.controlBorder, lineWidth: 1) }
        }
    }
}
#endif

/// The body the Mac editor last set, and the stored text that produced.
struct MacEditorBody: Equatable {
    var text: String
    var body: String
}
