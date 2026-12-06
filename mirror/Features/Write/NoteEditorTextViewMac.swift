#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// The Mac rich-text editor: an NSTextView whose text is the entry's logical text. Paragraph
// styles, indents and per-paragraph fonts live in custom attributes (see NoteEditorCodec) and
// list markers are drawn by `MirrorLayoutManager` in the left gutter, so the display text,
// the stored text and every stored offset are the same thing. iPhone and iPad read back exactly
// what this editor saves because both go through the same two JSON documents.
//
// Photos at the end show as thumbnails under the editor; a photo between lines (Mac 1.1.9) is one
// character drawn as a fixed tile, kept on a line of its own (`NoteEditorCodec.photoLineEdit`).
// Not supported (read-only on Mac, see `NoteEditorCodec.canEditOnMac`): a photo sharing its line
// with words or spaces, and the legacy "# " / "○ " prefix entries.
// List behaviors (Return continues or exits a list), indent and the checklist bulk commands
// are the next step.

// MARK: - Visual styling

enum MacEditorStyle {
    /// Settings > Appearance > Text size (the board's 18 pt by default).
    static var bodySize: CGFloat { MacPrefs.textSize }
    /// Spacing in the board's proportions at 18 pt, scaled with the chosen size.
    private static var scale: CGFloat { bodySize / 18 }
    /// Width reserved left of list text for the marker.
    static func gutter(for style: NoteParagraphTextStyle) -> CGFloat {
        style == .numberedList ? 24 : 28
    }
    static let indentStep: CGFloat = 20

    static func font(style: NoteParagraphTextStyle, choice: WritingFontChoice, bold: Bool, italic: Bool) -> NSFont {
        var size = bodySize
        var paragraphBold = false
        switch style {
        case .title: size = bodySize + 10; paragraphBold = true
        case .heading: size = bodySize + 4; paragraphBold = true
        case .subheading: paragraphBold = true
        default: break
        }

        var font: NSFont
        if style == .monospaced {
            font = NSFont.monospacedSystemFont(ofSize: bodySize - 2, weight: .regular)
        } else {
            let base = NSFont.systemFont(ofSize: size)
            if let descriptor = base.fontDescriptor.withDesign(choice.uiDesign), let designed = NSFont(descriptor: descriptor, size: size) {
                font = designed
            } else {
                font = base
            }
        }
        if bold || paragraphBold { font = font.withTrait(.traitBold, add: true) }
        if italic { font = font.withTrait(.traitItalic, add: true) }
        return font
    }

    static func foreground(style: NoteParagraphTextStyle) -> NSColor {
        switch style {
        case .subheading, .blockQuote: return .secondaryLabelColor
        case .checklistChecked: return .tertiaryLabelColor
        default: return .labelColor
        }
    }

    static func paragraphStyle(for model: NoteEditorCodec.ParagraphModel) -> NSParagraphStyle {
        let ps = NSMutableParagraphStyle()
        let offset = CGFloat(model.indent) * indentStep
        switch model.style {
        case .title: ps.lineSpacing = 3; ps.paragraphSpacing = 10
        case .heading: ps.lineSpacing = 4; ps.paragraphSpacing = 8
        case .subheading: ps.lineSpacing = 4; ps.paragraphSpacing = 6
        case .monospaced: ps.lineSpacing = 8; ps.paragraphSpacing = 10
        case .blockQuote:
            ps.lineSpacing = 5; ps.paragraphSpacing = 8
            ps.firstLineHeadIndent = 16; ps.headIndent = 16
        case .checklistUnchecked, .checklistChecked, .bulletedList, .dashedList, .numberedList:
            ps.lineSpacing = 10 * scale; ps.paragraphSpacing = 8
            // The marker is drawn in the gutter, so first and wrapped lines share one left edge.
            ps.firstLineHeadIndent = offset + gutter(for: model.style)
            ps.headIndent = offset + gutter(for: model.style)
        case .body:
            // The board's 18 pt / 1.78 line height with 20 pt between paragraphs.
            ps.lineSpacing = 10 * scale; ps.paragraphSpacing = 20 * scale
        }
        return ps
    }

    /// Everything the view needs for one run, derived from the model attributes alone.
    static func visualAttributes(
        model: NoteEditorCodec.ParagraphModel,
        bold: Bool, italic: Bool,
        highlightIndex: Int?, textColorIndex: Int?,
        entryFont: WritingFontChoice
    ) -> [NSAttributedString.Key: Any] {
        let choice = model.fontChoice ?? entryFont
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font(style: model.style, choice: choice, bold: bold, italic: italic),
            .foregroundColor: foreground(style: model.style),
            .paragraphStyle: paragraphStyle(for: model),
        ]
        if let idx = textColorIndex {
            let colors = TextColorPalette.colors
            if colors.indices.contains(idx) { attrs[.foregroundColor] = NSColor(colors[idx]) }
        }
        if let idx = highlightIndex {
            let colors = HighlightPalette.colors
            if colors.indices.contains(idx) { attrs[.backgroundColor] = NSColor(colors[idx]) }
        }
        return attrs
    }

    static func model(from attrs: [NSAttributedString.Key: Any]) -> NoteEditorCodec.ParagraphModel {
        var model = NoteEditorCodec.ParagraphModel()
        if let raw = attrs[NoteEditorCodec.paragraphStyleKey] as? String, let style = NoteParagraphTextStyle(rawValue: raw) {
            model.style = style
        }
        model.indent = attrs[NoteEditorCodec.indentLevelKey] as? Int ?? 0
        if let raw = attrs[NoteEditorCodec.fontChoiceKey] as? String { model.fontChoice = WritingFontChoice(rawValue: raw) }
        return model
    }

    /// Recomputes fonts, colors, paragraph styles and highlights for `range` from the model
    /// attributes. Call after any edit; it never changes the model attributes themselves.
    static func restyle(_ storage: NSMutableAttributedString, in range: NSRange, entryFont: WritingFontChoice) {
        let full = NSRange(location: 0, length: storage.length)
        let target = NSIntersectionRange(range, full)
        guard target.length > 0 else { return }

        var updates: [(NSRange, [NSAttributedString.Key: Any], Bool)] = []
        storage.enumerateAttributes(in: target, options: []) { attrs, run, _ in
            let highlight = attrs[NoteEditorCodec.highlightIndexKey] as? Int
            let visual = visualAttributes(
                model: model(from: attrs),
                bold: attrs[NoteEditorCodec.boldKey] as? Bool ?? false,
                italic: attrs[NoteEditorCodec.italicKey] as? Bool ?? false,
                highlightIndex: highlight,
                textColorIndex: attrs[NoteEditorCodec.textColorIndexKey] as? Int,
                entryFont: entryFont
            )
            updates.append((run, visual, highlight == nil))
        }
        for (run, visual, clearBackground) in updates {
            storage.addAttributes(visual, range: run)
            if clearBackground { storage.removeAttribute(.backgroundColor, range: run) }
        }
    }
}

// MARK: - Layout manager: list markers

final class MirrorLayoutManager: NSLayoutManager {
    /// Model of the empty paragraph after a final newline (it has no characters to carry one).
    var trailingModel = NoteEditorCodec.ParagraphModel() {
        didSet { if oldValue != trailingModel { invalidateDisplay(forCharacterRange: NSRange(location: 0, length: textStorage?.length ?? 0)) } }
    }

    private func paragraphModels() -> (starts: [Int], models: [NoteEditorCodec.ParagraphModel]) {
        guard let storage = textStorage else { return ([], []) }
        let text = storage.string as NSString
        let starts = NoteEditorCodec.paragraphStarts(in: text)
        let models = starts.map { start -> NoteEditorCodec.ParagraphModel in
            start >= text.length ? trailingModel : NoteEditorCodec.paragraphModel(at: start, in: storage)
        }
        return (starts, models)
    }

    /// Line rect (container coordinates) of the first line of the paragraph starting at `start`.
    private func firstLineRect(forParagraphAt start: Int) -> NSRect? {
        guard let storage = textStorage else { return nil }
        if start >= storage.length {
            let extra = extraLineFragmentRect
            return extra.isEmpty ? nil : extra
        }
        let glyph = glyphIndexForCharacter(at: start)
        return lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }

    /// Rect of a checklist box for hit testing and drawing, in container coordinates.
    func markerRect(forParagraphAt start: Int, model: NoteEditorCodec.ParagraphModel) -> NSRect? {
        guard let line = firstLineRect(forParagraphAt: start) else { return nil }
        let x = line.minX + CGFloat(model.indent) * MacEditorStyle.indentStep
        let box: CGFloat = 18
        let textHeight = MacEditorStyle.font(style: model.style, choice: model.fontChoice ?? .system, bold: false, italic: false).boundingRectForFont.height
        return NSRect(x: x + 1, y: line.minY + max(0, (textHeight - box) / 2) + 1, width: box, height: box)
    }

    /// The paragraph start of the checklist box under `point` (container coordinates), if any.
    func checklistParagraphStart(at point: NSPoint) -> Int? {
        let (starts, models) = paragraphModels()
        for (index, start) in starts.enumerated() {
            let model = models[index]
            guard model.style == .checklistUnchecked || model.style == .checklistChecked,
                  let rect = markerRect(forParagraphAt: start, model: model) else { continue }
            if rect.insetBy(dx: -4, dy: -4).contains(point) { return start }
        }
        return nil
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage else { return }

        let visibleChars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let (starts, models) = paragraphModels()
        let numbers = NoteEditorCodec.numberedIndices(for: models)

        for (index, start) in starts.enumerated() {
            let model = models[index]
            guard NoteEditorCodec.isListStyle(model.style) else { continue }
            let isTrailing = start >= storage.length
            if !isTrailing && !(NSLocationInRange(start, visibleChars) || start == NSMaxRange(visibleChars)) { continue }
            guard let line = firstLineRect(forParagraphAt: start) else { continue }
            drawMarker(model: model, number: numbers[index], paragraphStart: start, line: line, origin: origin)
        }
    }

    private func drawMarker(model: NoteEditorCodec.ParagraphModel, number: Int?, paragraphStart: Int, line: NSRect, origin: NSPoint) {
        let level = model.indent
        let x = origin.x + line.minX + CGFloat(level) * MacEditorStyle.indentStep
        let font = MacEditorStyle.font(style: model.style, choice: model.fontChoice ?? .system, bold: false, italic: false)
        let textTop = origin.y + line.minY

        switch model.style {
        case .checklistUnchecked, .checklistChecked:
            guard let rect = markerRect(forParagraphAt: paragraphStart, model: model) else { return }
            let symbol = model.style == .checklistChecked ? "checkmark.circle.fill" : "circle"
            let tint: NSColor = model.style == .checklistChecked ? .controlAccentColor : .secondaryLabelColor
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular).applying(.init(paletteColors: [tint]))
            // Own keys: "Done" alone is the finish-button label (German "Fertig", not "Erledigt").
            let description = model.style == .checklistChecked ? String(localized: "Checklist item done") : String(localized: "Checklist item not done")
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?.withSymbolConfiguration(config) {
                image.draw(in: rect.offsetBy(dx: origin.x, dy: origin.y))
            }
        default:
            let marker: String
            switch model.style {
            case .bulletedList: marker = level == 0 ? "•" : (level == 1 ? "◦" : "▸")
            case .dashedList: marker = level == 1 ? "·" : "–"
            case .numberedList: marker = "\(number ?? 1)."
            default: return
            }
            let attributed = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
            attributed.draw(at: NSPoint(x: x, y: textTop))
        }
    }
}

// MARK: - Text view

final class MirrorNSTextView: NSTextView {
    var placeholder = String(localized: "What's on your mind?")
    var onToggleChecklist: ((Int) -> Void)?
    /// Dragging a checklist circle moves its line (owner, 2026-11-06: as on iPhone): the
    /// paragraph start, and the character index under the pointer on release.
    var onMoveChecklist: ((Int, Int) -> Void)?
    /// Where a dragged line would land, drawn as an accent line.
    private var dropIndicatorY: CGFloat?
    /// The checklist item at the caret (its paragraph start and whether it is checked), if any.
    var checklistItemAtCaret: (() -> (start: Int, checked: Bool)?)?

    /// Checkboxes are drawn, not views, so VoiceOver can neither read their state nor press them.
    /// The item at the caret gets a custom action named for what it does.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions = super.accessibilityCustomActions() ?? []
        if let item = checklistItemAtCaret?() {
            let name = item.checked ? String(localized: "Mark as not done") : String(localized: "Mark as done")
            actions.append(NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.onToggleChecklist?(item.start)
                return true
            })
        }
        return actions
    }
    /// Lets the editor take focus once the view is actually in a window.
    var onAttachToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onAttachToWindow?() }
    }

    /// Pictures dropped on the text (3.1.9): handed to Write, which attaches them like a pasted
    /// photo. Nil (Scratch Note, the reader's editor) keeps drops text-only.
    var onDropImages: (([Data]) -> Void)? {
        didSet {
            var types: [NSPasteboard.PasteboardType] = [.string]
            if onDropImages != nil { types += [.tiff, .png, .fileURL] }
            registerForDraggedTypes(types)
        }
    }

    private static let imageFileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]
    private static let imageDataTypes: [NSPasteboard.PasteboardType] = [
        .tiff, .png, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    private func imageFiles(from pasteboard: NSPasteboard) -> [Data] {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: Self.imageFileOptions) as? [URL] else { return [] }
        return urls.compactMap { url in (try? Data(contentsOf: url)).flatMap { NSImage(data: $0) != nil ? $0 : nil } }
    }

    private func imageData(from pasteboard: NSPasteboard) -> [Data] {
        (pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.compactMap(\.tiffRepresentation) ?? []
    }

    private func droppedImages(from pasteboard: NSPasteboard) -> [Data] {
        guard onDropImages != nil else { return [] }
        let files = imageFiles(from: pasteboard)
        return files.isEmpty ? imageData(from: pasteboard) : files
    }

    /// Image files (Finder), or image data (Photos, Safari). Finder and Safari also put a string
    /// (a path, a URL) on the pasteboard, so the string doesn't decide; text dragged from a page
    /// carries no image data.
    private func hasDroppableImages(_ pasteboard: NSPasteboard) -> Bool {
        guard onDropImages != nil else { return false }
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: Self.imageFileOptions) { return true }
        return pasteboard.availableType(from: Self.imageDataTypes) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasDroppableImages(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasDroppableImages(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard hasDroppableImages(sender.draggingPasteboard) else { return super.performDragOperation(sender) }
        let images = droppedImages(from: sender.draggingPasteboard)
        guard !images.isEmpty else { return false }
        onDropImages?(images)
        return true
    }

    /// Where Paste reads from; the editor self-test sets a private pasteboard.
    var pastePasteboard: NSPasteboard = .general

    /// Pictures on the clipboard, in an editor that takes them (Write): image files (Finder's
    /// Copy, which also carries the file name as text), or image data with no text beside it (a
    /// copied picture), as on iPhone. Anything else pastes as text.
    private func hasPastableImages(_ pasteboard: NSPasteboard) -> Bool {
        guard onDropImages != nil else { return false }
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: Self.imageFileOptions) { return true }
        return pasteboard.string(forType: .string) == nil && pasteboard.availableType(from: Self.imageDataTypes) != nil
    }

    private func pastedImages(from pasteboard: NSPasteboard) -> [Data] {
        guard hasPastableImages(pasteboard) else { return [] }
        let files = imageFiles(from: pasteboard)
        if !files.isEmpty { return files }
        return pasteboard.string(forType: .string) == nil ? imageData(from: pasteboard) : []
    }

    /// Paste stays on for a picture (3.1.10): the editor is rich text with `importsGraphics`
    /// off, so AppKit found no type it reads in an image-only clipboard and greyed Paste out,
    /// and ⌘V never reached `paste(_:)`.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), hasPastableImages(pastePasteboard) { return true }
        return super.validateUserInterfaceItem(item)
    }

    /// Pictures attach to this editor's entry (`onDropImages`, as a drop does). Anything else
    /// pasted is plain text: rich pasteboard content would bring fonts, colors and attachments
    /// that bypass the model attributes and would never survive a save.
    override func paste(_ sender: Any?) {
        let images = pastedImages(from: pastePasteboard)
        if !images.isEmpty {
            onDropImages?(images)
            return
        }
        // The system's paste reads the clipboard; the self-test's private board never reaches it.
        if pastePasteboard == .general { pasteAsPlainText(sender) }
    }

    override func mouseDown(with event: NSEvent) {
        if let layout = layoutManager as? MirrorLayoutManager {
            let local = convert(event.locationInWindow, from: nil)
            let point = NSPoint(x: local.x - textContainerOrigin.x, y: local.y - textContainerOrigin.y)
            if let start = layout.checklistParagraphStart(at: point) {
                // A click ticks it; a drag of a few points moves the line instead.
                var dragging = false
                while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                    let location = convert(next.locationInWindow, from: nil)
                    if next.type == .leftMouseDragged {
                        if !dragging, abs(location.y - local.y) > 6 {
                            dragging = true
                            NSCursor.closedHand.push()
                        }
                        if dragging {
                            dropIndicatorY = dropLineY(at: location, from: start)
                            needsDisplay = true
                            autoscroll(with: next)
                        }
                    } else {
                        if dragging {
                            NSCursor.pop()
                            dropIndicatorY = nil
                            needsDisplay = true
                            onMoveChecklist?(start, characterIndexForInsertion(at: location))
                        } else {
                            onToggleChecklist?(start)
                        }
                        break
                    }
                }
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// Where the dragged line starting at `sourceStart` would land if dropped at `point`, as
    /// `Coordinator.moveParagraph` places it: moving up, above the line under the pointer; moving
    /// down, below it. Nil over the dragged line itself (dropping there moves nothing).
    private func dropLineY(at point: NSPoint, from sourceStart: Int) -> CGFloat? {
        guard let layoutManager, let textContainer else { return nil }
        let index = characterIndexForInsertion(at: point)
        let text = string as NSString
        guard text.length > 0 else { return nil }
        let paragraph = text.paragraphRange(for: NSRange(location: min(index, text.length - 1), length: 0))
        guard paragraph.location != sourceStart else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: paragraph, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        return (paragraph.location > sourceStart ? rect.maxY : rect.minY) + textContainerOrigin.y
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let dropIndicatorY {
            NSColor.controlAccentColor.setFill()
            NSRect(x: textContainerOrigin.x, y: dropIndicatorY - 1, width: bounds.width - textContainerOrigin.x * 2, height: 2).fill()
        }
        guard string.isEmpty else { return }
        let origin = textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: typingAttributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: MacEditorStyle.bodySize),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let indent = (typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
        placeholder.draw(at: NSPoint(x: origin.x + textContainer!.lineFragmentPadding + indent, y: origin.y), withAttributes: attributes)
    }
}

// MARK: - SwiftUI wrapper

struct NoteEditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var textStyleData: Data?
    @Binding var inlineStyleData: Data?
    @Binding var photoDataArray: [Data]
    @Binding var command: NoteTextCommand?
    @Binding var commandRevision: Int
    @Binding var isFocused: Bool
    @Binding var activeParagraphStyle: NoteParagraphTextStyle
    @Binding var activeInlineStyles: InlineStyleSet
    @Binding var showFormattingPanel: Bool
    @Binding var canUndo: Bool
    @Binding var canRedo: Bool
    @Binding var fontChoiceRaw: String
    var panelState: FormattingPanelState
    /// Shared with iOS's call site; the Mac always shows the popover.
    var panelAsPopover = true
    var onPhotoTapped: ((Int) -> Void)?
    /// The hint on an empty editor; Write's "What's on your mind?" when nil (Scratch has its own).
    var placeholder: String? = nil
    /// Pictures dropped on the text (3.1.9). On Mac they join the photos under the editor; the
    /// paragraph is always nil.
    var onDropPhotos: (([Data], Int?) -> Void)? = nil
    /// iPhone and iPad only (`PhotoFragment`); here so Write's one call site serves both editors.
    var onPasteFragment: ((PhotoFragment, Int?) -> Void)? = nil
    /// Not read: it makes SwiftUI call `updateNSView` when Text size changes in Settings.
    @AppStorage(MacPrefs.sizeKey) var textSizePreference: Double = MacPrefs.defaultSize

    private static let minHeight: CGFloat = 60
    /// The laid-out text height, set by the coordinator after every edit. SwiftUI kept an old
    /// sizeThatFits answer while the vertically resizable NSTextView grew its own frame, so new
    /// lines drew under the mood and tag chips; a state change forces a new measurement.
    @State private var contentHeight: CGFloat = 0

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> MirrorNSTextView {
        let textView = Self.makeConfiguredTextView(coordinator: context.coordinator)
        if let placeholder { textView.placeholder = placeholder }
        return textView
    }

    /// Builds the text view the way the app does; also used by the DEBUG editor self-test.
    static func makeConfiguredTextView(coordinator: Coordinator) -> MirrorNSTextView {
        let storage = NSTextStorage()
        let layout = MirrorLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)

        // A TextKit 1 text view (explicit layout manager), which the marker drawing relies on.
        let textView = MirrorNSTextView(frame: .zero, textContainer: container)
        // VoiceOver names the field before reading it, as on iPhone (accessibility audit, 2026-11-07).
        textView.setAccessibilityLabel(String(localized: "Entry"))
        textView.isRichText = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesInspectorBar = false
        textView.usesRuler = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.allowsImageEditing = false
        textView.isGrammarCheckingEnabled = false
        textView.registerForDraggedTypes([.string])
        if coordinator.parent.onDropPhotos != nil {
            textView.onDropImages = { [weak coordinator] images in coordinator?.parent.onDropPhotos?(images, nil) }
        }
        textView.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
        textView.delegate = coordinator
        storage.delegate = coordinator
        // Writing Tools in its panel, plain-text results, photos left alone (WritingToolsGuard).
        if #available(macOS 15.0, *) {
            textView.writingToolsBehavior = .limited
            textView.allowedWritingToolsResultOptions = [.plainText]
        }
        textView.onToggleChecklist = { [weak coordinator] start in coordinator?.toggleChecklist(at: start) }
        textView.onMoveChecklist = { [weak coordinator] start, target in coordinator?.moveParagraph(startingAt: start, toParagraphAt: target) }
        textView.checklistItemAtCaret = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return nil }
            return coordinator.checklistItemAtCaret(in: textView)
        }
        textView.onAttachToWindow = { [weak coordinator, weak textView] in
            guard let coordinator, let textView, coordinator.parent.isFocused else { return }
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }

        coordinator.textView = textView
        coordinator.load(into: textView)
        return textView
    }

    func updateNSView(_ textView: MirrorNSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if coordinator.needsReload(textView) {
            let selection = textView.selectedRange()
            coordinator.load(into: textView)
            textView.setSelectedRange(coordinator.clamped(selection, in: textView))
        }

        if let command, coordinator.lastAppliedCommandRevision != commandRevision {
            coordinator.lastAppliedCommandRevision = commandRevision
            coordinator.apply(command, to: textView)
            DispatchQueue.main.async { self.command = nil }
        }

        if isFocused, textView.window?.firstResponder !== textView {
            // Same rule as iOS: the first programmatic focus starts at the end of the text.
            if !coordinator.placedInitialCaret {
                coordinator.placedInitialCaret = true
                textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
            }
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    /// The editor grows with its text; WriteView's ScrollView scrolls.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MirrorNSTextView, context: Context) -> CGSize? {
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        let width = proposal.width ?? 600
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + nsView.textContainerInset.height * 2
        return CGSize(width: width, height: max(Self.minHeight, ceil(height), contentHeight))
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: NoteEditorTextView
        weak var textView: MirrorNSTextView?
        var lastAppliedCommandRevision = 0
        /// Set once the first programmatic focus placed the caret at the end (or the person
        /// focused the editor themselves, which keeps their caret).
        var placedInitialCaret = false

        private var isApplying = false
        /// Paragraphs edited while an input method was composing; restyled once it commits.
        private var composedRange: NSRange?
        private var lastStyleData: Data?
        private var lastInlineData: Data?
        /// The stored text this editor last showed or wrote. The view's own string differs from
        /// it when photos sit between lines (each is one U+FFFC there, a token in the text).
        private var lastText = ""
        /// Set while the photo-line rule makes its own edit (`photoLineEdit`).
        private var isRedirectingPhotoEdit = false
        /// Photo tiles drawn in the text, by photo number, with the data size they were made from.
        private var photoTiles: [Int: (bytes: Int, image: NSImage)] = [:]
        /// The photo count the tiles were made for: Remove shifts numbers, so they're redrawn.
        private var photoTilesCount = -1
        static let photoTileSide: CGFloat = 120
        private var lastFontChoiceRaw = ""
        private var lastTextSize: CGFloat = 0
        private var trailing = NoteEditorCodec.ParagraphModel()

        init(parent: NoteEditorTextView) { self.parent = parent }

        private var entryFont: WritingFontChoice { WritingFontChoice(rawValue: parent.fontChoiceRaw) ?? .system }
        private var layout: MirrorLayoutManager? { textView?.layoutManager as? MirrorLayoutManager }

        func clamped(_ range: NSRange, in textView: NSTextView) -> NSRange {
            let length = (textView.string as NSString).length
            let location = min(max(0, range.location), length)
            return NSRange(location: location, length: min(range.length, length - location))
        }

        // MARK: Loading

        /// True when the bound values differ from what the view shows and from what this editor
        /// last wrote — an outside change (template, Talk it out, a newly opened entry).
        func needsReload(_ textView: NSTextView) -> Bool {
            parent.text != lastText
                || parent.textStyleData != lastStyleData
                || parent.inlineStyleData != lastInlineData
                || parent.fontChoiceRaw != lastFontChoiceRaw
                || lastTextSize != MacEditorStyle.bodySize
        }

        /// Shows the stored documents. `undoable`: a command's whole-document change (checklist
        /// Check All, Sort Done, Delete Done), recorded by NSTextView as one undo step with the old
        /// text and attributes. Otherwise an outside reload (opening an entry, a restored draft),
        /// which drops the undo steps: they point into text that is gone, and Cmd-Z replayed them
        /// at stale offsets (deleting the wrong character).
        func load(into textView: MirrorNSTextView, undoable: Bool = false) {
            guard let storage = textView.textStorage else { return }
            let rendered = NoteEditorCodec.render(
                text: parent.text, textStyleData: parent.textStyleData,
                inlineStyleData: parent.inlineStyleData, entryFont: entryFont
            )
            MacEditorStyle.restyle(rendered.attributed, in: NSRange(location: 0, length: rendered.attributed.length),
                                   entryFont: entryFont)
            attachPhotoTiles(to: rendered.attributed)
            isApplying = true
            if undoable {
                let whole = NSRange(location: 0, length: storage.length)
                textView.breakUndoCoalescing()
                if textView.shouldChangeText(in: whole, replacementString: rendered.attributed.string) {
                    storage.replaceCharacters(in: whole, with: rendered.attributed)
                    textView.didChangeText()
                }
                textView.breakUndoCoalescing()
            } else {
                storage.setAttributedString(rendered.attributed)
                textView.undoManager?.removeAllActions(withTarget: textView)
                textView.undoManager?.removeAllActions(withTarget: storage)
            }
            trailing = rendered.trailing
            layout?.trailingModel = rendered.trailing
            isApplying = false
            lastText = parent.text
            lastStyleData = parent.textStyleData
            lastInlineData = parent.inlineStyleData
            lastFontChoiceRaw = parent.fontChoiceRaw
            lastTextSize = MacEditorStyle.bodySize
            refreshTypingAttributes(in: textView)
            textView.needsDisplay = true
        }

        // MARK: Photos between lines (Mac 1.1.9, owner option A)

        /// Each photo character drawn as a fixed square tile of its picture. Size and Remove stay
        /// in the photo strip under the editor; the tile only shows where the photo sits.
        private func attachPhotoTiles(to attributed: NSMutableAttributedString) {
            let ns = attributed.string as NSString
            guard ns.range(of: "\u{FFFC}").location != NSNotFound else { return }
            if photoTilesCount != parent.photoDataArray.count {
                photoTiles = [:]
                photoTilesCount = parent.photoDataArray.count
            }
            let side = Self.photoTileSide
            for i in 0..<ns.length where ns.character(at: i) == 0xFFFC {
                guard let number = attributed.attribute(NoteEditorCodec.photoNumberKey, at: i, effectiveRange: nil) as? Int else { continue }
                let attachment = NSTextAttachment()
                attachment.image = photoTile(number: number, side: side)
                attachment.bounds = CGRect(x: 0, y: -4, width: side, height: side)
                attributed.addAttribute(.attachment, value: attachment, range: NSRange(location: i, length: 1))
            }
        }

        private func photoTile(number: Int, side: CGFloat) -> NSImage {
            let photos = parent.photoDataArray
            let data = photos.indices.contains(number) ? photos[number] : Data()
            if let cached = photoTiles[number], cached.bytes == data.count { return cached.image }
            let source = NSImage(data: data)
            let tile = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
                let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
                path.addClip()
                if let source, source.size.width > 0, source.size.height > 0 {
                    // Square crop from the middle, as the iPhone's tiles.
                    let scale = max(rect.width / source.size.width, rect.height / source.size.height)
                    let drawn = NSSize(width: source.size.width * scale, height: source.size.height * scale)
                    source.draw(in: NSRect(x: (rect.width - drawn.width) / 2, y: (rect.height - drawn.height) / 2,
                                           width: drawn.width, height: drawn.height))
                } else {
                    NSColor.quaternaryLabelColor.setFill()
                    rect.fill()
                }
                return true
            }
            photoTiles[number] = (data.count, tile)
            return tile
        }

        /// Keeps each photo on a line of its own and in the text (`NoteEditorCodec.photoLineEdit`).
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard !isApplying, !isRedirectingPhotoEdit, let replacement = replacementString,
                  let storage = textView.textStorage, !textView.hasMarkedText() else { return true }
            let display = storage.string
            let hasPhotoCharacter = replacement.contains("\u{FFFC}")
            guard hasPhotoCharacter || (display as NSString).range(of: "\u{FFFC}").location != NSNotFound else { return true }
            // A pasted or dropped picture character has no photo behind it here: dropped.
            let clean = replacement.replacingOccurrences(of: "\u{FFFC}", with: "")
            // Composing keyboards (Japanese, Chinese, Korean) build the word in place; moving their
            // first keystroke onto a new line would commit it unfinished. As on iPhone, they keep
            // only the rule that a photo isn't deleted or typed over.
            if Self.isComposingInputSource(textView) {
                let removed = (display as NSString).substring(with: NSIntersectionRange(range, NSRange(location: 0, length: (display as NSString).length)))
                if removed.contains("\u{FFFC}") { NSSound.beep(); return false }
                return !hasPhotoCharacter
            }
            switch NoteEditorCodec.photoLineEdit(display: display, range: range, replacement: clean) {
            case .asIs:
                if !hasPhotoCharacter { return true }
                applyPhotoLineEdit(clean, in: range, caret: range.location + (clean as NSString).length, textView: textView)
                return false
            case .replace(let fixed, let caret):
                applyPhotoLineEdit(fixed, in: range, caret: caret, textView: textView)
                return false
            case .moveCaret(let location):
                textView.setSelectedRange(NSRange(location: location, length: 0))
                return false
            case .refuse:
                NSSound.beep()
                return false
            }
        }

        private func applyPhotoLineEdit(_ text: String, in range: NSRange, caret: Int, textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            isRedirectingPhotoEdit = true
            defer { isRedirectingPhotoEdit = false }
            if textView.shouldChangeText(in: range, replacementString: text) {
                storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: Self.withoutPhotoAttributes(textView.typingAttributes)))
                textView.didChangeText()
            }
            textView.setSelectedRange(NSRange(location: min(caret, storage.length), length: 0))
        }

        static func isComposingInputSource(_ textView: NSTextView) -> Bool {
            guard let source = textView.inputContext?.selectedKeyboardInputSource else { return false }
            return ["Kotoeri", "Japanese", "SCIM", "TCIM", "Korean", "Cantonese", "Zhuyin", "Pinyin", "Wubi"].contains { source.contains($0) }
        }

        static func withoutPhotoAttributes(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            var clean = attributes
            clean[.attachment] = nil
            clean[NoteEditorCodec.photoNumberKey] = nil
            clean[NoteEditorCodec.photoSizeKey] = nil
            return clean
        }

        /// Text typed right after a photo never takes its number, size or picture.
        func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any] = [:],
                      toAttributes newTypingAttributes: [NSAttributedString.Key: Any] = [:]) -> [NSAttributedString.Key: Any] {
            Self.withoutPhotoAttributes(newTypingAttributes)
        }

        // MARK: Keeping paragraphs consistent while editing

        /// After a character edit, every paragraph it touched takes the model of its first
        /// character (a merged paragraph keeps the preceding paragraph's style) and is restyled.
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
            // Any edit (typing, a load, a command) re-measures; see `contentHeight`.
            scheduleRemeasure()
            guard !isApplying, editedMask.contains(.editedCharacters), textStorage.length > 0 else { return }
            let text = textStorage.string as NSString
            let probe = NSRange(location: min(editedRange.location, text.length), length: min(editedRange.length, max(0, text.length - editedRange.location)))
            let paragraphs = text.paragraphRange(for: probe)
            guard paragraphs.length > 0 else { return }
            // While an input method composes (Japanese, Chinese, Korean), NSTextView keeps the
            // marked text's own attributes in the storage; restyling would strip them. Restyle
            // these paragraphs once the composition is committed (textDidChange).
            if let textView, textView.hasMarkedText() {
                composedRange = composedRange.map { NSUnionRange($0, paragraphs) } ?? paragraphs
                return
            }

            var cursor = paragraphs.location
            while cursor < NSMaxRange(paragraphs) {
                let one = text.paragraphRange(for: NSRange(location: cursor, length: 0))
                let model = NoteEditorCodec.paragraphModel(at: one.location, in: textStorage)
                textStorage.removeAttribute(NoteEditorCodec.paragraphStyleKey, range: one)
                textStorage.removeAttribute(NoteEditorCodec.indentLevelKey, range: one)
                textStorage.removeAttribute(NoteEditorCodec.fontChoiceKey, range: one)
                textStorage.addAttributes(model.attributes, range: one)
                MacEditorStyle.restyle(textStorage, in: one, entryFont: entryFont)
                cursor = max(NSMaxRange(one), cursor + 1)
            }
        }

        /// Publishes the text's laid-out height once layout has caught up with the edit.
        private func scheduleRemeasure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let textView = self.textView,
                      let container = textView.textContainer, let layout = textView.layoutManager,
                      container.containerSize.width > 0 else { return }
                layout.ensureLayout(for: container)
                let height = ceil(layout.usedRect(for: container).height + textView.textContainerInset.height * 2)
                if abs(height - self.parent.contentHeight) > 0.5 { self.parent.contentHeight = height }
            }
        }

        // MARK: Emitting changes

        @available(macOS 15.0, *)
        func textView(_ textView: NSTextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
            WritingToolsGuard.ignoredRanges(in: textView.string, enclosing: enclosingRange).map { NSValue(range: $0) }
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplying, let textView, let storage = textView.textStorage else { return }
            // Mid-composition the marked text carries NSTextView's underline, which would be
            // saved as the person's own underline. Save once the composition is committed.
            guard !textView.hasMarkedText() else { return }
            if let composed = composedRange {
                composedRange = nil
                let text = storage.string as NSString
                let range = text.paragraphRange(for: NSIntersectionRange(composed, NSRange(location: 0, length: text.length)))
                if range.length > 0 {
                    storage.beginEditing()
                    MacEditorStyle.restyle(storage, in: range, entryFont: entryFont)
                    storage.endEditing()
                }
            }
            captureTrailingModel(from: textView)
            emit(storage: storage, textView: textView)
        }

        private func emit(storage: NSTextStorage, textView: NSTextView) {
            let style = NoteEditorCodec.extractTextStyleData(from: storage, trailing: trailing, entryFont: entryFont)
            // The trailing photos' ranges (a size, a link) aren't in the editor's text: carry them
            // past the edited body.
            let photoRanges = NoteEditorCodec.trailingPhotoRanges(in: parent.inlineStyleData, bodyLength: NoteEditorCodec.displayLength(parent.text))
            let inline = NoteEditorCodec.addingTrailingPhotoRanges(photoRanges, to: NoteEditorCodec.extractInlineStyleData(from: storage),
                                                                   bodyLength: (textView.string as NSString).length)
            // Photos between lines go back to their tokens, numbers kept.
            let text = NoteEditorCodec.textFromEditor(storage)
            lastStyleData = style
            lastInlineData = inline
            lastText = text
            parent.text = text
            parent.textStyleData = style
            parent.inlineStyleData = inline
            publishActiveState(in: textView)
            parent.canUndo = textView.undoManager?.canUndo ?? false
            parent.canRedo = textView.undoManager?.canRedo ?? false
            textView.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplying, let textView else { return }
            if parent.panelState.hasTextSelection != (textView.selectedRange().length > 0) {
                parent.panelState.hasTextSelection = textView.selectedRange().length > 0
            }
            captureTrailingModel(from: textView)
            publishActiveState(in: textView)
            if textView.window?.firstResponder === textView, !parent.isFocused {
                placedInitialCaret = true   // focused by a click; keep that caret
                parent.isFocused = true
            }
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        func textDidEndEditing(_ notification: Notification) {
            if parent.isFocused { parent.isFocused = false }
        }

        /// The paragraph after a final newline has no characters; its model is whatever the caret
        /// there would type with. Remember it while the caret sits in it.
        private func captureTrailingModel(from textView: NSTextView) {
            let length = (textView.string as NSString).length
            let atEnd = textView.selectedRange().location >= length
            let endsWithBreak = length == 0 || (textView.string as NSString).character(at: length - 1) == 10
            guard atEnd, endsWithBreak else { return }
            trailing = MacEditorStyle.model(from: textView.typingAttributes)
            layout?.trailingModel = trailing
        }

        private func caretModel(in textView: NSTextView) -> (NoteEditorCodec.ParagraphModel, attrsLocation: Int?) {
            guard let storage = textView.textStorage else { return (NoteEditorCodec.ParagraphModel(), nil) }
            let length = storage.length
            let selection = textView.selectedRange()
            let paragraphIsTrailing = selection.location >= length && (length == 0 || (storage.string as NSString).character(at: length - 1) == 10)
            if paragraphIsTrailing { return (trailing, nil) }
            let location = min(selection.location, max(0, length - 1))
            return (NoteEditorCodec.paragraphModel(at: location, in: storage), location)
        }

        private func publishActiveState(in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let (model, location) = caretModel(in: textView)
            var flags = InlineStyleSet()
            let selection = textView.selectedRange()
            // A caret reports what typing would produce (the typing style: what a press of Bold just
            // set, or what the text before the caret carries); a selection reports its first character.
            let sample: Int? = selection.length > 0 ? selection.location : nil
            if let sample, sample < storage.length {
                let attrs = storage.attributes(at: sample, effectiveRange: nil)
                flags.bold = attrs[NoteEditorCodec.boldKey] as? Bool ?? false
                flags.italic = attrs[NoteEditorCodec.italicKey] as? Bool ?? false
                flags.underline = attrs[.underlineStyle] != nil
                flags.strikethrough = attrs[.strikethroughStyle] != nil
            } else {
                let typing = textView.typingAttributes
                flags.bold = typing[NoteEditorCodec.boldKey] as? Bool ?? false
                flags.italic = typing[NoteEditorCodec.italicKey] as? Bool ?? false
                flags.underline = typing[.underlineStyle] != nil
                flags.strikethrough = typing[.strikethroughStyle] != nil
            }
            if parent.activeParagraphStyle != model.style { parent.activeParagraphStyle = model.style }
            if parent.activeInlineStyles != flags { parent.activeInlineStyles = flags }
            let choice = model.fontChoice ?? entryFont
            if parent.panelState.activeFontChoice != choice { parent.panelState.activeFontChoice = choice }
            if parent.panelState.activeParagraphStyle != model.style { parent.panelState.activeParagraphStyle = model.style }
        }

        /// Typing attributes for the caret: the model of its paragraph plus the visual attributes.
        private func refreshTypingAttributes(in textView: NSTextView) {
            let (model, _) = caretModel(in: textView)
            var attrs = MacEditorStyle.visualAttributes(
                model: model, bold: false, italic: false, highlightIndex: nil, textColorIndex: nil,
                entryFont: entryFont
            )
            for (key, value) in model.attributes { attrs[key] = value }
            textView.typingAttributes = attrs
        }

        // MARK: List behaviors

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard textView.selectedRange().length == 0 else { return false }
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                return exitEmptyListItem(in: textView) || continueAfterReturn(in: textView)
            case #selector(NSResponder.deleteBackward(_:)):
                return leaveListAtParagraphStart(in: textView)
            case #selector(NSResponder.insertTab(_:)):
                return changeIndent(by: +1, in: textView)
            case #selector(NSResponder.insertBacktab(_:)):
                return changeIndent(by: -1, in: textView)
            default:
                return false
            }
        }

        /// The caret's paragraph: its range, its model and whether it is the empty one after a final newline.
        private func caretParagraph(in textView: NSTextView) -> (range: NSRange, model: NoteEditorCodec.ParagraphModel, isTrailing: Bool)? {
            guard let storage = textView.textStorage else { return nil }
            let text = storage.string as NSString
            let caret = textView.selectedRange().location
            if caret >= text.length, text.length == 0 || text.character(at: text.length - 1) == 10 {
                return (NSRange(location: text.length, length: 0), trailing, true)
            }
            let range = text.paragraphRange(for: NSRange(location: min(caret, text.length), length: 0))
            return (range, NoteEditorCodec.paragraphModel(at: range.location, in: storage), false)
        }

        private func setModel(_ model: NoteEditorCodec.ParagraphModel, forParagraph range: NSRange, isTrailing: Bool, in textView: NSTextView) {
            if isTrailing {
                trailing = model
                layout?.trailingModel = model
                refreshTypingAttributes(in: textView)
                if let storage = textView.textStorage { emit(storage: storage, textView: textView) }
                return
            }
            mutate(textView, range: range) { storage in
                storage.removeAttribute(NoteEditorCodec.paragraphStyleKey, range: range)
                storage.removeAttribute(NoteEditorCodec.indentLevelKey, range: range)
                storage.addAttributes(model.attributes.filter { $0.key != NoteEditorCodec.fontChoiceKey }, range: range)
            }
            refreshTypingAttributes(in: textView)
        }

        /// Return on an empty list item leaves the list instead of adding another empty item.
        private func exitEmptyListItem(in textView: NSTextView) -> Bool {
            guard let (range, model, isTrailing) = caretParagraph(in: textView), NoteEditorCodec.isListStyle(model.style) else { return false }
            let text = textView.string as NSString
            let isEmpty = isTrailing || range.length == 0 || (range.length == 1 && text.character(at: range.location) == 10)
            guard isEmpty else { return false }
            var plain = model
            plain.style = .body
            plain.indent = 0
            setModel(plain, forParagraph: range, isTrailing: isTrailing, in: textView)
            return true
        }

        /// Return after a checked item starts an unchecked one; Return at the end of a title,
        /// heading, subheading, monospaced or quote line continues as body (as on iOS). NSTextView's
        /// own newline carried the paragraph's attributes over, so both continued as they were.
        /// Splitting such a line in the middle keeps the tail in its style, as on iOS.
        private func continueAfterReturn(in textView: NSTextView) -> Bool {
            guard let (range, model, isTrailing) = caretParagraph(in: textView), !isTrailing else { return false }
            let text = textView.string as NSString
            let contentEnd = NSMaxRange(range) - (NSMaxRange(range) > range.location && text.character(at: NSMaxRange(range) - 1) == 10 ? 1 : 0)
            let atEnd = textView.selectedRange().location >= contentEnd
            let next: NoteParagraphTextStyle
            switch model.style {
            case .checklistChecked: next = .checklistUnchecked
            case .title, .heading, .subheading, .monospaced, .blockQuote:
                guard atEnd else { return false }
                next = .body
            default: return false
            }
            textView.undoManager?.beginUndoGrouping()
            textView.insertNewline(nil)
            if let (newRange, current, newIsTrailing) = caretParagraph(in: textView) {
                var newModel = current
                newModel.style = next
                setModel(newModel, forParagraph: newRange, isTrailing: newIsTrailing, in: textView)
            }
            textView.undoManager?.endUndoGrouping()
            return true
        }

        /// The checklist item the caret is in (for the VoiceOver action).
        func checklistItemAtCaret(in textView: NSTextView) -> (start: Int, checked: Bool)? {
            guard let (range, model, isTrailing) = caretParagraph(in: textView), !isTrailing else { return nil }
            switch model.style {
            case .checklistChecked: return (range.location, true)
            case .checklistUnchecked: return (range.location, false)
            default: return nil
            }
        }

        /// Backspace at the start of a list item turns it into a plain paragraph first.
        private func leaveListAtParagraphStart(in textView: NSTextView) -> Bool {
            guard let (range, model, isTrailing) = caretParagraph(in: textView), NoteEditorCodec.isListStyle(model.style) else { return false }
            guard textView.selectedRange().location == range.location else { return false }
            var plain = model
            plain.style = .body
            plain.indent = 0
            setModel(plain, forParagraph: range, isTrailing: isTrailing, in: textView)
            return true
        }

        /// Tab and Shift-Tab indent and outdent a list item (levels 0 to 4, as on iOS).
        private func changeIndent(by delta: Int, in textView: NSTextView) -> Bool {
            guard let (range, model, isTrailing) = caretParagraph(in: textView), NoteEditorCodec.isListStyle(model.style) else { return false }
            let level = max(0, min(4, model.indent + delta))
            guard level != model.indent else { return true }
            var next = model
            next.indent = level
            setModel(next, forParagraph: range, isTrailing: isTrailing, in: textView)
            return true
        }

        // MARK: Checklist commands (whole document, like the iOS editor)

        /// Every paragraph as text plus model, trailing empty paragraph included.
        private func paragraphRows(in textView: NSTextView) -> [(text: String, model: NoteEditorCodec.ParagraphModel)]? {
            guard let storage = textView.textStorage else { return nil }
            let text = storage.string as NSString
            let starts = NoteEditorCodec.paragraphStarts(in: text)
            var rows: [(String, NoteEditorCodec.ParagraphModel)] = []
            for (index, start) in starts.enumerated() {
                let end = index + 1 < starts.count ? starts[index + 1] - 1 : text.length
                let content = NoteEditorCodec.textFromEditor(storage.attributedSubstring(from: NSRange(location: start, length: max(0, end - start))))
                let model = start >= text.length ? trailing : NoteEditorCodec.paragraphModel(at: start, in: storage)
                rows.append((content, model))
            }
            return rows
        }

        /// Replaces the document with `rows`. `rowOrder[i]` is the current paragraph index of new
        /// row `i`; inline ranges move with their rows, as on iOS.
        private func replaceDocument(with rows: [(text: String, model: NoteEditorCodec.ParagraphModel)], rowOrder: [Int], in textView: MirrorNSTextView) {
            guard !rows.isEmpty, let storage = textView.textStorage else { return }
            let photoRanges = NoteEditorCodec.trailingPhotoRanges(in: parent.inlineStyleData, bodyLength: (storage.string as NSString).length)
            let newText = rows.map(\.text).joined(separator: "\n")
            parent.inlineStyleData = NoteEditorCodec.addingTrailingPhotoRanges(photoRanges, to: NoteEditorCodec.remapInlineStyles(
                NoteEditorCodec.extractInlineStyleData(from: storage), in: storage.string, rowOrder: rowOrder),
                bodyLength: NoteEditorCodec.displayLength(newText))
            parent.text = newText
            // The stored document lists the empty last paragraph only when it is a list item.
            var models = rows.map(\.model)
            if let tail = rows.last, tail.text.isEmpty, !NoteEditorCodec.isListStyle(tail.model.style) { models.removeLast() }
            parent.textStyleData = NoteEditorCodec.encodeTextStyleData(models: models, entryFont: entryFont)
            load(into: textView, undoable: true)
            publishActiveState(in: textView)
        }

        private func setAllChecklistItems(checked: Bool, in textView: MirrorNSTextView) {
            guard var rows = paragraphRows(in: textView) else { return }
            var changed = false
            for index in rows.indices {
                let style = rows[index].model.style
                guard style == .checklistChecked || style == .checklistUnchecked else { continue }
                let target: NoteParagraphTextStyle = checked ? .checklistChecked : .checklistUnchecked
                if style != target { rows[index].model.style = target; changed = true }
            }
            guard changed else { return }
            let selection = textView.selectedRange()
            applyRowsKeepingInline(rows, in: textView)
            textView.setSelectedRange(clamped(selection, in: textView))
        }

        /// Style-only changes keep the text and the inline ranges.
        private func applyRowsKeepingInline(_ rows: [(text: String, model: NoteEditorCodec.ParagraphModel)], in textView: MirrorNSTextView) {
            var models = rows.map(\.model)
            if let tail = rows.last, tail.text.isEmpty, !NoteEditorCodec.isListStyle(tail.model.style) { models.removeLast() }
            parent.textStyleData = NoteEditorCodec.encodeTextStyleData(models: models, entryFont: entryFont)
            load(into: textView, undoable: true)
            publishActiveState(in: textView)
        }

        private func deleteCheckedItems(in textView: MirrorNSTextView) {
            guard let rows = paragraphRows(in: textView) else { return }
            let keptRows = rows.indices.filter { rows[$0].model.style != .checklistChecked }
            guard keptRows.count < rows.count, !keptRows.isEmpty else {
                if keptRows.isEmpty, !rows.isEmpty { replaceDocument(with: [("", NoteEditorCodec.ParagraphModel())], rowOrder: [], in: textView) }
                return
            }
            replaceDocument(with: keptRows.map { rows[$0] }, rowOrder: keptRows, in: textView)
        }

        /// Within each run of checklist items, unchecked ones come first (stable).
        private func sortCheckedToBottom(in textView: MirrorNSTextView) {
            guard let rows = paragraphRows(in: textView) else { return }
            func isChecklist(_ index: Int) -> Bool { rows[index].model.style == .checklistChecked || rows[index].model.style == .checklistUnchecked }
            func isChecked(_ index: Int) -> Bool { rows[index].model.style == .checklistChecked }
            var order = Array(rows.indices)
            var changed = false
            var i = 0
            while i < order.count {
                guard isChecklist(order[i]) else { i += 1; continue }
                var j = i
                while j < order.count, isChecklist(order[j]) { j += 1 }
                let block = Array(order[i..<j])
                let sorted = block.filter { !isChecked($0) } + block.filter { isChecked($0) }
                if sorted.map(isChecked) != block.map(isChecked) {
                    changed = true
                    order.replaceSubrange(i..<j, with: sorted)
                }
                i = j
            }
            if changed { replaceDocument(with: order.map { rows[$0] }, rowOrder: order, in: textView) }
        }

        // MARK: Commands

        /// Runs a change as one undoable edit and restyles what it touched.
        private func mutate(_ textView: NSTextView, range: NSRange, _ change: (NSTextStorage) -> Void) {
            guard let storage = textView.textStorage, textView.shouldChangeText(in: range, replacementString: nil) else { return }
            storage.beginEditing()
            change(storage)
            MacEditorStyle.restyle(storage, in: range, entryFont: entryFont)
            storage.endEditing()
            textView.didChangeText()
        }

        private func selectedParagraphRange(in textView: NSTextView) -> NSRange {
            let text = textView.string as NSString
            let sel = textView.selectedRange()
            return text.paragraphRange(for: NSRange(location: min(sel.location, text.length), length: sel.length))
        }

        func apply(_ command: NoteTextCommand, to textView: MirrorNSTextView) {
            switch command {
            case .title, .heading, .subheading, .body, .monospaced, .blockQuote,
                 .checklist, .bulletedList, .dashedList, .numberedList:
                setParagraphStyle(for: command, in: textView)
            case .bold: toggleFlag(NoteEditorCodec.boldKey, in: textView)
            case .italic: toggleFlag(NoteEditorCodec.italicKey, in: textView)
            case .underline: toggleUnderlineLike(.underlineStyle, in: textView)
            case .strikethrough: toggleUnderlineLike(.strikethroughStyle, in: textView)
            case .highlight(let index): setIndexAttribute(NoteEditorCodec.highlightIndexKey, to: index, in: textView)
            case .textColor(let index): setIndexAttribute(NoteEditorCodec.textColorIndexKey, to: index, in: textView)
            case .link(let url): setLink(url, in: textView)
            case .clearFormatting: clearFormatting(in: textView)
            case .fontFamily(let choice): setFont(choice, in: textView)
            case .undo:
                textView.undoManager?.undo()
                DispatchQueue.main.async { self.syncUndoState(textView) }
            case .redo:
                textView.undoManager?.redo()
                DispatchQueue.main.async { self.syncUndoState(textView) }
            case .moveCursor(let location):
                textView.setSelectedRange(clamped(NSRange(location: location, length: 0), in: textView))
                refreshTypingAttributes(in: textView)
            case .indentMore: _ = changeIndent(by: +1, in: textView)
            case .indentLess: _ = changeIndent(by: -1, in: textView)
            case .checkAllItems: setAllChecklistItems(checked: true, in: textView)
            case .uncheckAllItems: setAllChecklistItems(checked: false, in: textView)
            case .deleteCheckedItems: deleteCheckedItems(in: textView)
            case .sortCheckedToBottom: sortCheckedToBottom(in: textView)
            }
        }

        private func syncUndoState(_ textView: NSTextView) {
            parent.canUndo = textView.undoManager?.canUndo ?? false
            parent.canRedo = textView.undoManager?.canRedo ?? false
        }

        private func targetStyle(for command: NoteTextCommand, current: NoteParagraphTextStyle) -> NoteParagraphTextStyle {
            switch command {
            case .title: return .title
            case .heading: return .heading
            case .subheading: return .subheading
            case .monospaced: return .monospaced
            case .blockQuote: return .blockQuote
            case .checklist:
                return (current == .checklistUnchecked || current == .checklistChecked) ? .body : .checklistUnchecked
            case .bulletedList: return current == .bulletedList ? .body : .bulletedList
            case .dashedList: return current == .dashedList ? .body : .dashedList
            case .numberedList: return current == .numberedList ? .body : .numberedList
            default: return .body
            }
        }

        private func setParagraphStyle(for command: NoteTextCommand, in textView: NSTextView) {
            let (current, _) = caretModel(in: textView)
            let target = targetStyle(for: command, current: current.style)
            let indent = NoteEditorCodec.isListStyle(target) ? current.indent : 0
            let range = selectedParagraphRange(in: textView)

            if range.length == 0 {
                // The empty paragraph after a final newline: only its model changes.
                trailing.style = target
                trailing.indent = indent
                layout?.trailingModel = trailing
                refreshTypingAttributes(in: textView)
                emit(storage: textView.textStorage!, textView: textView)
                return
            }

            mutate(textView, range: range) { storage in
                (storage.string as NSString).enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, _, enclosing, _ in
                    storage.removeAttribute(NoteEditorCodec.paragraphStyleKey, range: enclosing)
                    storage.removeAttribute(NoteEditorCodec.indentLevelKey, range: enclosing)
                    if target != .body { storage.addAttribute(NoteEditorCodec.paragraphStyleKey, value: target.rawValue, range: enclosing) }
                    if indent > 0 { storage.addAttribute(NoteEditorCodec.indentLevelKey, value: indent, range: enclosing) }
                }
            }
            refreshTypingAttributes(in: textView)
        }

        private func toggleFlag(_ key: NSAttributedString.Key, in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let selection = textView.selectedRange()
            if selection.length == 0 {
                var typing = textView.typingAttributes
                let on = !(typing[key] as? Bool ?? false)
                if on { typing[key] = true } else { typing.removeValue(forKey: key) }
                let model = MacEditorStyle.model(from: typing)
                let visual = MacEditorStyle.visualAttributes(
                    model: model, bold: typing[NoteEditorCodec.boldKey] as? Bool ?? false,
                    italic: typing[NoteEditorCodec.italicKey] as? Bool ?? false,
                    highlightIndex: typing[NoteEditorCodec.highlightIndexKey] as? Int,
                    textColorIndex: typing[NoteEditorCodec.textColorIndexKey] as? Int,
                    entryFont: entryFont)
                for (k, v) in visual { typing[k] = v }
                textView.typingAttributes = typing
                publishActiveState(in: textView)
                return
            }
            var allOn = true
            storage.enumerateAttribute(key, in: selection) { value, _, stop in
                if !(value as? Bool ?? false) { allOn = false; stop.pointee = true }
            }
            mutate(textView, range: selection) { storage in
                if allOn { storage.removeAttribute(key, range: selection) } else { storage.addAttribute(key, value: true, range: selection) }
            }
        }

        private func toggleUnderlineLike(_ key: NSAttributedString.Key, in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let selection = textView.selectedRange()
            if selection.length == 0 {
                var typing = textView.typingAttributes
                if typing[key] != nil { typing.removeValue(forKey: key) } else { typing[key] = NSUnderlineStyle.single.rawValue }
                textView.typingAttributes = typing
                publishActiveState(in: textView)
                return
            }
            var allOn = true
            storage.enumerateAttribute(key, in: selection) { value, _, stop in
                if value == nil { allOn = false; stop.pointee = true }
            }
            mutate(textView, range: selection) { storage in
                if allOn { storage.removeAttribute(key, range: selection) } else { storage.addAttribute(key, value: NSUnderlineStyle.single.rawValue, range: selection) }
            }
        }

        private func setIndexAttribute(_ key: NSAttributedString.Key, to index: Int?, in textView: NSTextView) {
            let selection = textView.selectedRange()
            guard selection.length > 0 else {
                var typing = textView.typingAttributes
                if let index { typing[key] = index } else { typing.removeValue(forKey: key) }
                textView.typingAttributes = typing
                return
            }
            mutate(textView, range: selection) { storage in
                if let index { storage.addAttribute(key, value: index, range: selection) } else { storage.removeAttribute(key, range: selection) }
            }
        }

        private func setLink(_ urlString: String?, in textView: NSTextView) {
            let selection = textView.selectedRange()
            guard selection.length > 0 else { return }
            mutate(textView, range: selection) { storage in
                if let url = validatedLinkURL(from: urlString) {
                    storage.addAttribute(.link, value: url, range: selection)
                } else {
                    storage.removeAttribute(.link, range: selection)
                }
            }
        }

        private func clearFormatting(in textView: NSTextView) {
            let selection = textView.selectedRange()
            guard selection.length > 0 else { return }
            mutate(textView, range: selection) { storage in
                for key in [NoteEditorCodec.boldKey, NoteEditorCodec.italicKey, .underlineStyle, .strikethroughStyle,
                            NoteEditorCodec.highlightIndexKey, NoteEditorCodec.textColorIndexKey, .link] {
                    storage.removeAttribute(key, range: selection)
                }
            }
        }

        private func setFont(_ choice: WritingFontChoice, in textView: NSTextView) {
            let range = selectedParagraphRange(in: textView)
            let override: WritingFontChoice? = choice == entryFont ? nil : choice
            if range.length == 0 {
                trailing.fontChoice = override
                layout?.trailingModel = trailing
                refreshTypingAttributes(in: textView)
                emit(storage: textView.textStorage!, textView: textView)
                return
            }
            mutate(textView, range: range) { storage in
                storage.removeAttribute(NoteEditorCodec.fontChoiceKey, range: range)
                if let override { storage.addAttribute(NoteEditorCodec.fontChoiceKey, value: override.rawValue, range: range) }
            }
            refreshTypingAttributes(in: textView)
        }

        /// Clicking a checklist box flips that item between unchecked and checked.
        /// Moves the paragraph that starts at `sourceStart` to the place of the paragraph containing
        /// `targetLocation` (above it moving up, below it moving down). One undo step; inline styles
        /// move with the line (`replaceDocument`).
        func moveParagraph(startingAt sourceStart: Int, toParagraphAt targetLocation: Int) {
            guard let textView, let storage = textView.textStorage, let rows = paragraphRows(in: textView) else { return }
            let text = storage.string as NSString
            let starts = NoteEditorCodec.paragraphStarts(in: text)
            guard let from = starts.firstIndex(of: sourceStart) else { return }
            var to = starts.lastIndex(where: { $0 <= targetLocation }) ?? 0
            // Never below an empty last paragraph that isn't a list item (it has no line to hold).
            if let last = rows.indices.last, to == last, rows[last].text.isEmpty, !NoteEditorCodec.isListStyle(rows[last].model.style) {
                to = max(0, last - 1)
            }
            guard from != to, rows.indices.contains(to) else { return }
            var order = Array(rows.indices)
            let moved = order.remove(at: from)
            order.insert(moved, at: to)
            replaceDocument(with: order.map { rows[$0] }, rowOrder: order, in: textView)
        }

        func toggleChecklist(at paragraphStart: Int) {
            guard let textView, let storage = textView.textStorage else { return }
            let text = storage.string as NSString
            if paragraphStart >= text.length {
                trailing.style = trailing.style == .checklistChecked ? .checklistUnchecked : .checklistChecked
                layout?.trailingModel = trailing
                refreshTypingAttributes(in: textView)
                emit(storage: storage, textView: textView)
                if trailing.style == .checklistChecked { parent.panelState.onChecklistItemChecked?() }
                return
            }
            let range = text.paragraphRange(for: NSRange(location: paragraphStart, length: 0))
            let current = NoteEditorCodec.paragraphModel(at: paragraphStart, in: storage).style
            let next: NoteParagraphTextStyle = current == .checklistChecked ? .checklistUnchecked : .checklistChecked
            mutate(textView, range: range) { storage in
                storage.addAttribute(NoteEditorCodec.paragraphStyleKey, value: next.rawValue, range: range)
            }
            // Same as iPhone: the first check asks about sorting, then checked items move down if
            // the person chose that (owner, 2026-11-06: Mac like iOS).
            if next == .checklistChecked { parent.panelState.onChecklistItemChecked?() }
        }
    }
}
#endif
