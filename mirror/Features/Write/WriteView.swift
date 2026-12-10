import SwiftUI
import SwiftData
import Combine
import Photos
import PhotosUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import ImageIO
import UniformTypeIdentifiers

struct DraftUndoSnapshot {
    var text: String = ""
    var textStyleData: Data? = nil
    var inlineStyleData: Data? = nil
    var photos: [Data] = []
    var mood: String? = nil
    var tags: [String] = []
    var entryDate: Date = Date()
    var entryDateChosen = false
    var voiceNoteData: Data? = nil
    var voiceNoteDuration: TimeInterval = 0
    var voiceNoteTranscript: String? = nil
    var additionalVoiceNoteData: [Data] = []
    var additionalVoiceNoteDurations: [TimeInterval] = []
    var additionalVoiceNoteTranscripts: [String] = []
    // Undo used to bring a discarded Scratch note back Unfiled, where saving it fed reflections,
    // and voice notes without their language (audit W5).
    var collectionID: UUID? = nil
    var voiceNoteLanguageCode: String? = nil
    var voiceNoteLanguageName: String? = nil
    var voiceNoteEnglishTranslation: String? = nil
    var additionalVoiceNoteLanguageCodes: [String] = []
    var additionalVoiceNoteLanguageNames: [String] = []
    var additionalVoiceNoteEnglishTranslations: [String] = []
}

struct WriteView: View {
    @Environment(\.modelContext) var modelContext
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.horizontalSizeClass) var horizontalSizeClass

    /// There is no keyboard to appear on Mac, and the row must stay put while a button is clicked.
    var toolRowAlwaysVisible: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// The text the editor shows and edits. On Mac the photo tokens at the end of the stored text
    /// are kept out of the editor (the photos show as thumbnails under it) and put back on save.
    var editorTextBinding: Binding<String> {
        #if os(macOS)
        Binding(
            get: { NoteEditorCodec.editorBody(of: viewModel.text, lastSet: macEditorBody.map { ($0.text, $0.body) }) },
            set: { body in
                // The photos at the end keep their numbers (they aren't 0…n-1 once a photo sits
                // between lines or the iPhone reordered a row).
                let text = NoteEditorCodec.text(settingEditorBody: body, in: viewModel.text, photoCount: photoDataArray.count)
                macEditorBody = MacEditorBody(text: text, body: body)
                viewModel.text = text
            }
        )
        #else
        $viewModel.text
        #endif
    }

    var usesPopoverPanel: Bool {
        #if os(iOS)
        // Where there's room (iPad, an opened iPhone Duo) the panel is a popover off the Aa
        // button; a compact width swaps it in for the keyboard. Keyed off the width class, not
        // the idiom: an opened Duo is a phone idiom with regular width. Test `.regular`, so an
        // unknown class takes the compact path. (The old note about iPad reporting `.compact`
        // applied to the NavigationSplitView detail, which iOS 18+ no longer uses.)
        horizontalSizeClass == .regular
        #else
        true
        #endif
    }

    var entry: Entry? = nil
    var autoFocus: Bool = false
    var showsBackButton: Bool = false
    var initialText: String = ""
    var onSaveComplete: (() -> Void)? = nil
    /// Set by the reader that pushed this editor: Delete leaves the reader (and this editor with
    /// it) first, then trashes the entry. Popping back to the reader would render a deleted
    /// model (audit W8).
    var onDeleteEntry: (() -> Void)? = nil

    @State var viewModel = WriteViewModel()
    @State var isKeyboardVisible = false
    /// A hardware keyboard is typing: iOS put up only its short shortcuts bar.
    @State var keyboardIsShortcutsBarOnly = false

    /// How much of the keyboard a keyboard notification leaves on screen, in points. The Mac
    /// gets no keyboard notifications (PlatformCompat's names are never posted there).
    static func visibleKeyboardHeight(_ note: Notification) -> CGFloat {
        #if os(iOS)
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return 0 }
        let screenHeight = (note.object as? UIScreen)?.bounds.height ?? frame.maxY
        return max(0, min(frame.height, screenHeight - frame.minY))
        #else
        return 0
        #endif
    }
    @State var showSaved = false
    /// The toast says "Saved to Drafts" instead of "Saved".
    @State var savedToastIsDraft = false
    /// Save found an entry with the same text: its date, while asking "Save anyway?".
    @State var duplicateOfDate: Date? = nil
    /// Which save asked: the main editor's (stays open) or a sheet's (dismisses).
    @State var duplicateSaveDismisses = false
    @State var showDeleteConfirm = false
    @State var showDiscardConfirm = false
    @State var showDeleteCheckedConfirm = false
    /// Asked once, on the first checkbox tap, as Notes asks: move checked items to the bottom?
    @State var showChecklistSortPrompt = false
    @AppStorage(ChecklistSorting.storageKey) var checklistSortingRaw = ""
    @State var pendingDelete = false
    @State var deleteUndoTask: Task<Void, Never>? = nil
    @State var deleteCountdown: Int = 10
    @State var undoSnapshot = DraftUndoSnapshot()
    @State var draftSaveTask: Task<Void, Never>? = nil
    // "Keep writing" follow-up (writing-roadmap.md 1.2) — entirely ephemeral, never
    // persisted, never part of the draft/entry text unless the user explicitly taps it in.
    @State var followUpTask: Task<Void, Never>? = nil
    @State var followUpQuestion: String? = nil
    @State var followUpEngine: LLMEngine? = nil
    @State var followUpWordCountAtLastCheckpoint: Int = 0
    /// Hash of an existing entry's content as loaded, so saveAndDismiss can skip
    /// the write (and CloudKit modification) when the entry was only opened to read.
    @State var loadedContentHash: Int = 0
    /// The entry's photos as opened, for its edit draft's tokens (`EditDraftPhotos`, audit W6).
    @State var loadedPhotoDataArray: [Data] = []
    /// Goes up each time the editor is cleared (save, discard): a mood suggestion still running
    /// for the previous draft must not land on the next one (audit W7).
    @State var draftGeneration = 0
    /// What the draft store actually holds for this editor (shown as a status label).
    @State var draftSaveState: DraftSaveState = .idle
    @State var attachmentsSaved = true
    /// Bumped by every draft-attachment save and clear; a background save's result is applied
    /// only if nothing newer happened meanwhile.
    @State var attachmentSaveGeneration = 0
    /// Existing entry as it was saved when editing started (see WriteDraftStore.fingerprint).
    @State var editBaseFingerprint: String? = nil
    /// Unsaved edits found for this entry from an earlier session, awaiting Restore/Discard.
    @State var pendingEditDraft: WriteDraftStore.Payload? = nil
    /// Saved or deleted: stop writing edit drafts for this editor.
    @State var editCommitted = false
    @State var entrySaveFailed = false
    @State var voiceRecorder = VoiceInputManager()
    @State var isRecordingInline = false
    @State var recordingPermissionDenied = false
    @State var showPhotoPicker = false
    /// Apple's Journaling Suggestions sheet, from the paperclip menu (the chip has its own).
    @State var showSuggestionsPicker = false
    @State var showRecorderSheet = false
    @State var showCameraPicker = false
    @State var photoAttachError: String? = nil
    @State var showDocumentScanner = false
    @State var isScanningText = false
    @State var textScanError: String? = nil
    @State var showTalkItOut = false
    @State var showTalkItOutPaywall = false
    @State var showTalkItOutModelNeeded = false
    @State var isAttachingPhoto = false
    @State var photoDataArray: [Data] = []
    @State var inlineStyleData: Data? = nil
    #if os(macOS)
    /// The body the Mac editor last set and the text it produced (`NoteEditorCodec.editorBody`).
    @State var macEditorBody: MacEditorBody? = nil
    #endif
    @State var activeInlineStyles = InlineStyleSet()
    @State var showFormattingPanel = false
    /// Long-press on the mic button (audit 2.3) — the app's own mic only
    /// leads to a post-hoc-transcribed voice memo; live word-by-word
    /// dictation exists (the system keyboard's mic key) but nothing in the
    /// app ever points to it. Rather than inventing a new coach-mark system
    /// for one button, or building in-app streaming recognition (the L-effort
    /// option), this makes the existing distinction discoverable in place.
    @State var canUndo = false
    @State var canRedo = false
    /// Toolbar icons follow the person's text size (capped so they stay inside 44 pt buttons).
    @ScaledMetric(relativeTo: .title3) var toolbarIconMetric: CGFloat = 20
    @State var panelState = FormattingPanelState()
    /// Taps per keyboard-bar button id; each new tap bounces that button's glyph once.
    @State var barGlyphTaps: [String: Int] = [:]
    /// Bumped when the first words make a new entry saveable; bounces the save checkmark.
    @State var saveGlyphBounces = 0
    /// `hasDraftContent` as `noteSaveability()` last saw it.
    @State var wasSaveable = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var fullscreenPhotoIndex: Int? = nil
    @State var voiceNoteData: Data? = nil
    /// `Entry.contentDecryptionFailed`, checked once when the entry loads (it opens every
    /// photo and recording). Gates saving and edit drafts like `textDecryptionFailed` does.
    @State var entryContentUnreadable = false
    @State var voiceNoteDuration: TimeInterval = 0
    @State var voiceNoteTranscript: String? = nil
    @State var voiceNoteLanguageCode: String? = nil
    @State var voiceNoteLanguageName: String? = nil
    @State var voiceNoteEnglishTranslation: String? = nil
    @State var additionalVoiceNoteData: [Data] = []
    @State var additionalVoiceNoteDurations: [TimeInterval] = []
    @State var additionalVoiceNoteTranscripts: [String] = []
    @State var additionalVoiceNoteLanguageCodes: [String] = []
    @State var additionalVoiceNoteLanguageNames: [String] = []
    @State var additionalVoiceNoteEnglishTranslations: [String] = []
    @State var transcribingVoiceNoteIndexes: Set<Int> = []
    @State var failedTranscriptionIndexes: Set<Int> = []
    /// Why each index in `failedTranscriptionIndexes` failed — e.g. "This
    /// language isn't available for offline transcription on this device."
    /// vs. a generic "Transcription failed." Absent for an index means either
    /// it hasn't failed, or it was inferred as failed on reopen
    /// (`markPendingNotesForRetry()`) with no real error to report — falls
    /// back to the existing generic copy in that case (audit 2.4).
    @State var transcriptionFailureMessages: [Int: String] = [:]
    @State var transcriptionTasks: [Int: Task<Void, Never>] = [:]
    @AppStorage("transcriptionLanguage") var transcriptionLanguage: String = ""
    @State var isDetectingMood = false
    /// Briefly shown when "Mirror suggests" found no mood.
    @State var showMoodSuggestionFailed = false
    /// True while the selected mood came from "Mirror suggests" rather than a manual pick.
    @State var moodWasSuggested = false
    @State var pendingTextCommand: NoteTextCommand?
    @State var textCommandRevision = 0
    @State var activeParagraphStyle: NoteParagraphTextStyle = .body
    @State var entryDate: Date = Date()
    /// True once the person picked the date for a new entry, so the draft keeps it (2026-10-09:
    /// a back-dated draft came back dated today after a tab switch or app kill).
    @State var entryDateChosen = false
    @State var showDatePicker = false
    @State var focusMode = WriteView.startsInFocusMode
    @State var entryTags: [String] = []
    /// `JournalCollection.id` picked in Write; nil is Unfiled.
    @State var entryCollectionID: UUID? = nil
    @State var entryFontChoiceRaw: String = WritingFontChoice.system.rawValue
    @State var tagText: String = ""
    @State var showTagInput = false
    @State var existingTagSuggestions: [String] = []
    @State var showLinkEditor = false
    /// "Link to an Entry…" from Add Link; the picker is hosted by the toolbar (no new body modifier).
    @State var showEntryLinkPicker = false
    @State var linkEditorURLText = ""
    @State var linkEditorHasExisting = false
    @AppStorage("dailyWordGoal") var dailyWordGoal: Int = 200
    /// Whether the editor has the keyboard. Plain state, not `@FocusState`: the editor is a
    /// UIKit/AppKit text view that takes focus from this binding (`becomeFirstResponder`) and
    /// writes it back on begin/end editing. As a `@FocusState` with no `.focused` view, every
    /// assignment was dropped, so `autoFocus` never opened the keyboard (fixed 2026-10-09).
    @State var editorFocused = false
    @FocusState var tagFieldFocused: Bool

    /// Drives the inline voice-recording timer; the handler no-ops unless
    /// `isRecordingInline`.
    let recElapsedTimer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    var noteDate: Date { entryDate }
    #if os(macOS)
    @Environment(\.macStandaloneWindow) var macStandaloneWindow
    #endif

    var hasDraftContent: Bool {
        viewModel.hasContent || !photoDataArray.isEmpty || !draftVoiceNotes.isEmpty
    }
    var isTranscribingVoiceNotes: Bool {
        !transcribingVoiceNoteIndexes.isEmpty
    }
    var draftVoiceNotes: [(data: Data, duration: TimeInterval, transcript: String?, languageName: String?, englishTranslation: String?, languageCode: String?)] {
        var notes: [(Data, TimeInterval, String?, String?, String?, String?)] = []
        if let voiceNoteData {
            notes.append((
                voiceNoteData,
                voiceNoteDuration,
                voiceNoteTranscript,
                voiceNoteLanguageName,
                voiceNoteEnglishTranslation,
                voiceNoteLanguageCode
            ))
        }
        for (index, data) in additionalVoiceNoteData.enumerated() {
            let duration = index < additionalVoiceNoteDurations.count ? additionalVoiceNoteDurations[index] : 0
            let transcript = index < additionalVoiceNoteTranscripts.count ? additionalVoiceNoteTranscripts[index] : nil
            let languageName = index < additionalVoiceNoteLanguageNames.count ? additionalVoiceNoteLanguageNames[index] : nil
            let translation = index < additionalVoiceNoteEnglishTranslations.count ? additionalVoiceNoteEnglishTranslations[index] : nil
            let languageCode = index < additionalVoiceNoteLanguageCodes.count ? additionalVoiceNoteLanguageCodes[index] : nil
            notes.append((
                data,
                duration,
                transcript,
                languageName,
                translation,
                languageCode
            ))
        }
        return notes
    }

    var body: some View {
        ZStack(alignment: .top) {
            #if os(macOS)
            MacTokens.windowBackground.ignoresSafeArea()
            #else
            MirrorTheme.inkMid.ignoresSafeArea()
            #endif

            // Date/word-count/mood and tags are a fixed header, not scroll content —
            // only the area between them and the keyboard (voice notes, starter chip,
            // the editor) scrolls. A VStack, not .safeAreaInset(edge: .top): safeAreaInset
            // floats the header over the scroll content and lets it bleed through
            // underneath, which is exactly the ghosting this replaced.
            VStack(spacing: 0) {
                #if os(macOS)
                // The Mac screen has its own toolbar and puts the date and chips in the column.
                Color.clear.frame(height: 0)
                #else
                if !focusMode {
                    dateHeader
                    tagsBar
                } else {
                    // Keeps the ScrollView's top edge off the nav bar safe area — flush
                    // against it, SwiftUI extends scroll content under the glass bar,
                    // same bleed-through dateHeader/tagsBar exist to prevent above.
                    Color.clear.frame(height: 8)
                }
                #endif

                ScrollView {
                    VStack(spacing: 0) {
                        #if os(macOS)
                        if !focusMode { macDateLine } else { Color.clear.frame(height: 40) }
                        #endif
                        if !draftVoiceNotes.isEmpty {
                            VStack(spacing: 8) {
                                ForEach(draftVoiceNotes.indices, id: \.self) { index in
                                    let note = draftVoiceNotes[index]
                                    VoiceNoteAttachmentView(
                                        data: note.data,
                                        duration: note.duration,
                                        title: String(localized: "Voice note \(index + 1)"),
                                        transcript: note.transcript,
                                        languageName: note.languageName,
                                        isTranscribing: transcribingVoiceNoteIndexes.contains(index),
                                        transcriptionFailed: failedTranscriptionIndexes.contains(index),
                                        transcriptionFailureMessage: transcriptionFailureMessages[index],
                                        onDelete: { removeVoiceNote(at: index) },
                                        onRetryTranscription: { transcribeVoiceNote(data: note.data, index: index) }
                                    )
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if isRecordingInline {
                            InlineRecordingRow(
                                elapsed: voiceRecorder.elapsed,
                                onStop: { finishInlineRecording() },
                                onCancel: { cancelInlineRecording() }
                            )
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if recordingPermissionDenied {
                            MicPermissionNotice { recordingPermissionDenied = false }
                                .padding(.horizontal, 20)
                                .padding(.top, 8)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        // Writing starter (writing-roadmap.md Tier 2 + 0.2) — only on a genuinely
                        // blank new entry. Disappears the instant there's any content, since at
                        // that point the user is already writing and doesn't need a starter.
                        // Not in focus mode, which is the text alone.
                        if entry == nil && !hasDraftContent && !focusMode {
                            WritingStarterChip(
                                showsTalkItOut: SubscriptionService.offersTalkItOut(for: SubscriptionService.shared.tier),
                                talkItOutKeptOut: draftIsKeptOut,
                                onTalkItOut: { presentTalkItOut() },
                                onUseTemplate: { text, cursorOffset in
                                    viewModel.text = text
                                    applyTextCommand(.moveCursor(location: cursorOffset))
                                },
                                onSuggestion: { applySuggestion($0) }
                            )
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                            .transition(.opacity)
                        }

                        NoteEditorTextView(
                            text: editorTextBinding,
                            textStyleData: $viewModel.textStyleData,
                            inlineStyleData: $inlineStyleData,
                            photoDataArray: $photoDataArray,
                            command: $pendingTextCommand,
                            commandRevision: $textCommandRevision,
                            isFocused: Binding(
                                get: { editorFocused },
                                set: { editorFocused = $0 }
                            ),
                            activeParagraphStyle: $activeParagraphStyle,
                            activeInlineStyles: $activeInlineStyles,
                            showFormattingPanel: $showFormattingPanel,
                            canUndo: $canUndo,
                            canRedo: $canRedo,
                            fontChoiceRaw: $entryFontChoiceRaw,
                            panelState: panelState,
                            panelAsPopover: usesPopoverPanel,
                            onPhotoTapped: { idx in fullscreenPhotoIndex = idx },
                            onDropPhotos: { photos, paragraph in
                                #if os(macOS)
                                photos.forEach { macAttachPhoto(data: $0) }
                                #else
                                insertDroppedPhotos(photos, afterParagraph: paragraph)
                                #endif
                            },
                            onPasteFragment: { fragment, paragraph in pastePhotoFragment(fragment, afterParagraph: paragraph) }
                        )
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity)

                        #if os(macOS)
                        // Focus mode is the text (owner, 2026-11-06: as on iPhone and iPad).
                        if !focusMode {
                            macChipsRow
                            macPhotosRow
                            macStatusLine
                        }
                        #endif
                    }
                    #if os(macOS)
                    .modifier(MacEditorColumn())
                    #endif
                }
                .scrollDismissesKeyboard(.interactively)
                #if os(iOS)
                // Always bounces, as Notes' editor does: a short entry otherwise can't be dragged,
                // so swiping down never dismissed the keyboard, and the bar has no hide button.
                .scrollBounceBehavior(.always, axes: .vertical)
                #else
                .scrollBounceBehavior(.basedOnSize)
                #endif
                #if os(macOS)
                .modifier(MacNoScrollEdgeEffect())
                #endif

            }
            #if os(iOS)
            // A readable column where there's room (iPad, an opened iPhone Duo), like the Mac's
            // MacEditorColumn. Only the width limit changes with the size class, never the views,
            // so a fold keeps the editor (and its undo history). Half-folded on the iPhone Duo the
            // column moves to one side of the fold instead of sitting across it.
            .frame(maxWidth: horizontalSizeClass == .regular ? 680 : .infinity)
            .avoidingFold()
            #endif

            if showSaved {
                Label(savedToastIsDraft ? "Saved to Drafts" : "Saved", systemImage: savedToastIsDraft ? "doc.text.fill" : "checkmark.circle.fill")
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(MirrorTheme.green)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(MirrorTheme.inkMid, in: Capsule())
                    .overlay { Capsule().stroke(MirrorTheme.inkBorder, lineWidth: 1) }
                    .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
                    .transition(.scale(scale: 0.85).combined(with: .opacity).animation(.spring(response: 0.35, dampingFraction: 0.7)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }

            if showMoodSuggestionFailed {
                Label("Couldn't suggest a mood", systemImage: "sparkles")
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(MirrorTheme.inkMid, in: Capsule())
                    .overlay { Capsule().stroke(MirrorTheme.inkBorder, lineWidth: 1) }
                    .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
                    .transition(.scale(scale: 0.85).combined(with: .opacity).animation(.spring(response: 0.35, dampingFraction: 0.7)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .accessibilityAddTraits(.updatesFrequently)
            }

            if isAttachingPhoto {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(.secondary)
                    Text("Attaching photo…")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(MirrorTheme.inkMid, in: Capsule())
                .overlay { Capsule().stroke(MirrorTheme.inkBorder, lineWidth: 1) }
                .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }

            if isScanningText {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(.secondary)
                    Text("Recognizing text…")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(MirrorTheme.inkMid, in: Capsule())
                .overlay { Capsule().stroke(MirrorTheme.inkBorder, lineWidth: 1) }
                .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }

            if pendingDelete {
                HStack(spacing: 12) {
                    Image(systemName: "trash")
                        .scaledFont(14, weight: .medium)
                        .foregroundStyle(.secondary)
                    // A never-saved draft is discarded, not deleted (audit polish, 2026-12-09).
                    (entry == nil ? Text("Draft discarded") : Text("Entry will be deleted"))
                        .scaledFont(14, weight: .medium)
                    Spacer()
                    Text("\(deleteCountdown)s")
                        .scaledFont(13, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.easeInOut(duration: 0.3), value: deleteCountdown)
                    Button("Undo") {
                        cancelPendingDelete()
                    }
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(MirrorTheme.inkMid, in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(MirrorTheme.inkBorder, lineWidth: 1)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let followUpQuestion, !focusMode, !pendingDelete, !showSaved, !isAttachingPhoto, !isScanningText, !showFormattingPanel {
                FollowUpChip(
                    question: followUpQuestion,
                    engine: followUpEngine,
                    onUse: { useFollowUpQuestion() },
                    onDismiss: { dismissFollowUp() }
                )
                .padding(.horizontal, 16)
                // Half-folded iPhone Duo: on the same side of the fold as the writing column.
                .avoidingFold()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            #if os(iOS)
            // Shown once, the first time the keyboard comes up; same slot as the chip above.
            // No `if` or modifiers here: each adds Debug stack under WriteView.body, and one
            // `if` plus four modifiers crashed launch on the 14 Pro (2026-11-03).
            KeyboardDismissHint(isKeyboardVisible: isKeyboardVisible, isBlocked: keyboardHintBlocked)
            #endif
        }
        .navigationBarBackButtonHidden(true)
        #if os(macOS)
        // Hidden title bar, but the Window menu shows the title.
        .navigationTitle(macStandaloneWindow ? String(localized: "New Entry") : (entry == nil ? String(localized: "Write") : String(localized: "Entries")))
        #else
        .navigationTitle("")
        #endif
        .navigationBarTitleDisplayMode(.inline)
        #if os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) { macToolbar }
        // File › Import from iPhone (Take Photo, Scan Documents): Continuity Camera, the Mac's
        // camera and document scanner (owner, 2026-11-06: Mac like iOS). Each image becomes a photo.
        .modifier(MacContinuityCameraImport { macAttachPhoto(data: $0) })
        // Escape leaves the editor of an existing entry without saving (the design has no back button).
        .onExitCommand { if entry != nil { dismiss() } }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacDebugOpenFormatPanel)) { _ in showFormattingPanel = true }
        .onReceive(NotificationCenter.default.publisher(for: .mirrorMacDebugWrite)) { note in
            switch note.userInfo?["action"] as? String {
            case "openDate": showDatePicker = true
            case "openPhoto": if !photoDataArray.isEmpty { fullscreenPhotoIndex = 0 }
            case "setDate": if let date = note.userInfo?["date"] as? Date { chosenEntryDate.wrappedValue = date }
            case "save": if entry == nil { saveDraft() } else { saveAndDismiss() }
            case "appendText": if let text = note.userInfo?["text"] as? String { viewModel.text += text }
            case "restoreDraft": if let draft = pendingEditDraft { restoreEditDraft(draft) }
            case "discardDraft": discardEditDraft()
            case "openRecorder": showRecorderSheet = true
            case "focus": focusMode.toggle()
            default: break
            }
        }
        #endif
        .focusedSceneValue(\.macEditorActions, MacEditorActions(
            canSave: hasDraftContent,
            save: { if entry == nil { saveDraft() } else { saveAndDismiss() } },
            apply: { applyTextCommand($0) },
            inline: activeInlineStyles,
            paragraph: activeParagraphStyle
        ))
        #else
        .toolbar { toolbarItems }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Only with the keyboard up: with it down there is no bar (owner, 2026-10-16; the
            // short checklist/attach/record bar is gone). Hidden while the Aa panel stands in for
            // the keyboard, as Notes hides its bar. Animated on this one value only, so the Aa
            // panel hiding the bar still snaps.
            ZStack(alignment: .bottomLeading) {
                if showsOpenBar && !(showFormattingPanel && !usesPopoverPanel) { toolRow }
            }
            .animation(.spring(duration: 0.3, bounce: 0), value: showsOpenBar)
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            // An on-screen keyboard (or the Aa panel in its place) is a full keyboard's height;
            // with a hardware keyboard iOS sends this for the short shortcuts bar it leaves.
            let height = Self.visibleKeyboardHeight(note)
            isKeyboardVisible = height > 120
            keyboardIsShortcutsBarOnly = height > 0 && height <= 120
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
            keyboardIsShortcutsBarOnly = false
        }
        .onAppear {
            viewModel.configure(entry: entry)
            if let entry {
                entryContentUnreadable = entry.contentDecryptionFailed
                photoDataArray = entry.photoDataArray
                loadedPhotoDataArray = photoDataArray
                inlineStyleData = entry.inlineStyleData
                voiceNoteData = entry.voiceNoteData
                voiceNoteDuration = entry.voiceNoteDuration
                voiceNoteTranscript = entry.voiceNoteTranscript
                voiceNoteLanguageCode = entry.voiceNoteLanguageCode
                voiceNoteLanguageName = entry.voiceNoteLanguageName
                voiceNoteEnglishTranslation = entry.voiceNoteEnglishTranslation
                additionalVoiceNoteData = entry.additionalVoiceNoteData
                additionalVoiceNoteDurations = entry.additionalVoiceNoteDurations
                additionalVoiceNoteTranscripts = entry.additionalVoiceNoteTranscripts
                additionalVoiceNoteLanguageCodes = entry.additionalVoiceNoteLanguageCodes
                additionalVoiceNoteLanguageNames = entry.additionalVoiceNoteLanguageNames
                additionalVoiceNoteEnglishTranslations = entry.additionalVoiceNoteEnglishTranslations
            }
            entryDate = entry?.createdAt ?? Date()
            entryDateChosen = false
            entryTags = entry?.tags ?? []
            entryCollectionID = entry?.collectionID
            #if os(macOS)
            // The Mac design sets body text in a serif face; new entries start there.
            // New entries start in the font chosen in Settings (Serif unless changed).
            entryFontChoiceRaw = entry?.fontChoice ?? MacPrefs.writingFont.rawValue
            #else
            entryFontChoiceRaw = entry?.fontChoice ?? WritingFontChoice.system.rawValue
            #endif
            #if DEBUG && os(macOS)
            if MacSnapshot.isRequested, entry == nil, viewModel.text.isEmpty, initialText.isEmpty {
                // Snapshot mode only: the board's sample entry, so the screen can be compared.
                viewModel.text = "Slow morning. I made coffee and sat on the balcony without my phone for the first hour, which I haven't done in weeks. The street was quiet except for a delivery van and someone watering plants two floors down.\nI keep circling back to the conversation from yesterday. I said I was fine with the new schedule, and I'm not sure that's true. Writing it here makes it easier to see: I'm tired more than I'm upset."
                viewModel.selectedMood = "Drained"
                moodWasSuggested = true
                entryTags = ["morning", "work"]
                let size = NSSize(width: 480, height: 340)
                let sample = NSImage(size: size, flipped: false) { rect in
                    NSGradient(colors: [NSColor(srgbRed: 0.42, green: 0.55, blue: 0.78, alpha: 1), NSColor(srgbRed: 0.93, green: 0.78, blue: 0.62, alpha: 1)])?.draw(in: rect, angle: 60)
                    return true
                }
                if let tiff = sample.tiffRepresentation, let jpeg = NSBitmapImageRep(data: tiff)?.representation(using: .jpeg, properties: [:]) {
                    photoDataArray = [jpeg]
                    viewModel.text = NoteEditorCodec.appendingPhotoTokens(to: viewModel.text, count: 1)
                }
            }
            #endif
            if entry == nil {
                // Real bug, found on-device (0.1's widget prompt, 0.2's templates, and Tier 2's
                // "Talk it out" all hit this): restoring an unrelated leftover autosaved draft
                // used to run unconditionally, before this check — so any stale draft sitting
                // in UserDefaults from an earlier, unrelated Write session silently won over an
                // explicit initialText request, sometimes producing a blank/wrong editor for no
                // visible reason ("sometimes seeing blank screen after talk it out questions").
                // When a caller explicitly asks for specific starting text, that intent wins
                // outright — the stale draft is left untouched in storage (not cleared, no data
                // loss), just not loaded into this particular prefilled session.
                // Not while a discard waits on Undo: storage still holds the discarded draft until
                // the countdown ends, and coming back to Write brought it back.
                if initialText.isEmpty, !pendingDelete {
                    if takesSavedDrafts { Self.movePromptDraftToDrafts() }
                    resumePendingSavedDraft(flushingEditor: false)
                    restoreDraftFromStorage()
                    prefillCollectionFromEntries()
                } else if viewModel.text.isEmpty {
                    if isPromptEditor { Self.movePromptDraftToDrafts() }   // an earlier prompt's writing
                    viewModel.text = initialText
                }
                // A restored draft only persists audio, not transcripts — decode
                // anything still missing one. Rare, and there's no saved entry to
                // spuriously dirty.
                rekickPendingTranscriptions()
            } else {
                // Opening a saved entry: surface a Retry for any note with audio
                // but no transcript (including notes that failed on an older
                // build, where only the first note's failure was recorded).
                // Don't auto-decode here — that would set isTranscribingVoiceNotes
                // and disable Save on every open.
                markPendingNotesForRetry()
            }
            loadedContentHash = currentContentHash()
            checkForEditDraft()
            panelState.onCommand = { cmd in applyTextCommand(cmd) }
            panelState.onChecklistItemChecked = { checklistItemChecked() }
            panelState.onRequestLinkEditor = {
                linkEditorURLText = panelState.activeLinkURL ?? ""
                linkEditorHasExisting = panelState.activeLinkURL != nil
                showLinkEditor = true
            }
            if autoFocus || entry != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    editorFocused = true
                }
            }
        }
        .sheet(isPresented: $showPhotoPicker) {
            NativePhotoPicker { result in
                handlePickedPhoto(result)
            }
            .ignoresSafeArea()
        }
        .modifier(SuggestionsPickerPresenter(isPresented: $showSuggestionsPicker, isAdding: $isAttachingPhoto) { applySuggestion($0) })
        .sheet(isPresented: $showCameraPicker) {
            CameraPickerController { result in
                handlePickedPhoto(result)
            }
            .ignoresSafeArea()
        }
        // Record Audio on iOS and the Mac toolbar's mic (Mac since 3.1.8, owner 2026-11-06).
        .sheet(isPresented: $showRecorderSheet) {
            VoiceRecorderSheet { data, duration in
                appendVoiceNote(data: data, duration: duration)
            }
        }
        .sheet(isPresented: $showDocumentScanner) {
            DocumentScannerController { result in
                handleScannedPages(result)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showTalkItOut) {
            NavigationStack {
                TalkItOutView(
                    onFinish: { composed in
                        appendTalkItOutText(composed)
                        showTalkItOut = false
                    },
                    onCancel: { showTalkItOut = false }
                )
                .navigationTitle("Talk it out")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showTalkItOut = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showTalkItOutPaywall) {
            PaywallView(initialTier: .core)
        }
        // Replaces the old OK-only "try again in a moment" alert, which gave no way to act on
        // the actual cause. ModelNotInstalledCard is the same reusable download-state UI
        // AskView/MonthlyReportView already show for this exact condition (not installed,
        // downloading with live progress, paused, verifying, or failed) — reusing it here means
        // tapping "Download Model" actually starts ModelDownloadManager instead of just closing
        // a dialog and leaving the user to guess where to go.
        .sheet(isPresented: $showTalkItOutModelNeeded) {
            NavigationStack {
                ScrollView {
                    ModelNotInstalledCard()
                        .padding(20)
                }
                .navigationTitle("Talk it out")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { showTalkItOutModelNeeded = false }
                    }
                }
            }
        }
        .fullScreenCover(item: Binding(
            get: { fullscreenPhotoIndex.map { IdentifiableIndex(value: $0) } },
            set: { fullscreenPhotoIndex = $0?.value }
        )) { item in
            if item.value < photoDataArray.count {
                FullscreenPhotoView(photoData: photoDataArray[item.value])
            }
        }
        .alert("Photo not attached", isPresented: Binding(
            get: { photoAttachError != nil },
            set: { if !$0 { photoAttachError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(photoAttachError ?? "")
        }
        .alert("Scan not added", isPresented: Binding(
            get: { textScanError != nil },
            set: { if !$0 { textScanError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(textScanError ?? "")
        }
        .alert("Enable Automatic Sorting?", isPresented: $showChecklistSortPrompt) {
            Button("Enable Sorting") {
                checklistSortingRaw = ChecklistSorting.on
                sendTextCommand(.sortCheckedToBottom)
            }
            Button("Not Now", role: .cancel) { checklistSortingRaw = ChecklistSorting.off }
        } message: {
            Text("Would you like checked items to move to the bottom of your lists automatically? You can change this later in Settings.")
        }
        .alert("Delete checked items?", isPresented: $showDeleteCheckedConfirm) {
            Button("Delete", role: .destructive) { sendTextCommand(.deleteCheckedItems) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Checked items are removed from this entry.")
        }
        .alert(linkEditorHasExisting ? "Edit Link" : "Add Link", isPresented: $showLinkEditor) {
            if linkEditorHasExisting || panelState.hasTextSelection {
            TextField("https://example.com", text: $linkEditorURLText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") { applyTextCommand(.link(url: linkEditorURLText)) }
            Button("Link to an Entry…") {
                // After the alert has gone, or the sheet is dropped.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showEntryLinkPicker = true }
            }
            if linkEditorHasExisting {
                Button("Remove Link", role: .destructive) { applyTextCommand(.link(url: nil)) }
            }
            Button("Cancel", role: .cancel) {}
            } else {
                // Nothing to put the link on: it used to save and silently do nothing.
                Button("OK", role: .cancel) {}
            }
        } message: {
            if !(linkEditorHasExisting || panelState.hasTextSelection) {
                Text("Select the words to link first.")
            }
        }
        .onReceive(recElapsedTimer) { _ in
            if isRecordingInline { voiceRecorder.refreshElapsed() }
        }
        .onChange(of: voiceRecorder.isRecording) { _, recording in
            // Recorder stopped itself (interruption, route change, 10-min cap) —
            // finalize the note we have.
            if !recording && isRecordingInline { finishInlineRecording() }
        }
        #if os(iOS)
        .sheet(isPresented: $showDatePicker) {
            NavigationStack {
                VStack(spacing: 0) {
                    DatePicker(
                        "Entry date",
                        selection: chosenEntryDate,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    .datePickerStyle(.graphical)
                    .padding(.horizontal)
                    Divider()
                    DatePicker(
                        "Entry time",
                        selection: chosenEntryDate,
                        in: ...Date(),
                        displayedComponents: .hourAndMinute
                    )
                    .platformWheelDatePicker()
                    .labelsHidden()
                    .padding(.horizontal)
                }
                .navigationTitle("Entry Date & Time")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        // Back to the default (now), like the Mac date popover's "Now".
                        Button("Now") {
                            entryDate = Date()
                            entryDateChosen = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showDatePicker = false }
                    }
                }
            }
            .presentationDetents([.large])
        }
        #endif
        .onChange(of: viewModel.text) { _, _ in
            scheduleDraftSave()
            scheduleFollowUpCheck()
        }
        // Formatting, tags and the entry date are part of the draft too. A change to only one
        // of them starts the same debounced save as typing (before 2026-10-09 only `text` did,
        // so a bold-only or heading-only edit was lost if the app was killed before the next
        // keystroke).
        .onChange(of: draftChangeKey) { _, _ in
            scheduleDraftSave()
        }
        .onChange(of: showTagInput) { _, open in
            if open { computeTagSuggestions() }
        }
        .onChange(of: editorFocused) { _, focused in
            // When the editor fully loses focus (keyboard/panel dismissed), drop
            // the panel state so it doesn't reopen on the next focus. iPhone only: there the panel
            // is the editor's input view and goes with the focus. The iPad popover closes itself,
            // and closing it here could shut it as it opens if presenting it took the focus
            // (this handler never ran before 2026-10-09, while editorFocused was an unbound @FocusState).
            if !focused, !usesPopoverPanel { showFormattingPanel = false }
        }
        .onChange(of: viewModel.selectedMood) { _, _ in
            flushDraftSave()
        }
        .onChange(of: photoDataArray) { _, _ in
            if entry == nil { saveDraftAttachments() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { flushDraftSave() }
            // The header shows the date a save would use (audit W4).
            if phase == .active, entry == nil, !entryDateChosen { entryDate = Date() }
        }
        .modifier(OnDraftsErased(perform: handleDraftsErased, resume: { resumePendingSavedDraft(flushingEditor: true) }))
        .modifier(DraftRecoveryAlerts(
            pendingEditDraft: $pendingEditDraft,
            entryChangedSinceDraft: pendingEditDraft.map { $0.baseFingerprint != editBaseFingerprint } ?? false,
            entrySaveFailed: $entrySaveFailed,
            restore: restoreEditDraft,
            discard: discardEditDraft,
            duplicateOfDate: $duplicateOfDate,
            saveDuplicate: {
                if duplicateSaveDismisses { saveAndDismiss(skipDuplicateCheck: true) } else { saveDraft(skipDuplicateCheck: true) }
            }
        ))
        .onDisappear {
            // Unsaved edits to an existing entry are kept for next time. A new-entry draft whose
            // debounced write is still pending is written now: cancelling it lost the last second
            // of typing, because coming back restores the stored (older) draft over the editor.
            if entry != nil || draftSaveTask != nil { flushDraftSave() }
            cancelDraftSave()
            followUpTask?.cancel()
            followUpTask = nil
            if isRecordingInline { voiceRecorder.discardRecording() }
        }
    }

}

#Preview {
    NavigationStack {
        WriteView()
            .modelContainer(for: Entry.self, inMemory: true)
    }
}
