import CryptoKit
import Foundation

extension Notification.Name {
    /// Delete Everything removed stored drafts; open Write editors must drop what
    /// they hold too, or the next flush writes it back.
    static let mirrorDraftsErased = Notification.Name("mirror.draftsErased")
}

/// Encrypted, versioned storage for an unsaved Write draft's text and metadata.
///
/// Before 3.0.9 the draft lived in five UserDefaults keys: text and tags were
/// encrypted, but mood and the two style payloads (which can hold link URLs) were
/// stored as plaintext. Everything now goes into one sealed JSON blob per slot.
/// Legacy keys are migrated on first load and removed only after the replacement
/// blob has been written and read back.
///
/// Attachments stay in `DraftAttachmentStore` (they can be megabytes).
enum WriteDraftStore {

    struct Payload: Codable, Equatable {
        /// 2 (3.1.4): `collectionID` is stored. A version-1 draft has no say about the collection.
        static let currentVersion = 2

        var version: Int = Payload.currentVersion
        var text: String = ""
        var textStyleData: Data?
        var inlineStyleData: Data?
        var mood: String?
        var tags: [String] = []
        /// Edit drafts always. New-entry drafts only when the person picked a date (a draft
        /// started yesterday and finished today shouldn't come back dated yesterday).
        var entryDate: Date?
        /// `fingerprint` of the saved entry when editing started; a mismatch on
        /// restore means the entry changed since (e.g. on another device).
        var baseFingerprint: String?
        var savedAt: Date?
        /// The entry-wide font (`WritingFontChoice` raw value). nil in drafts written before
        /// 2026-10-09, which then keep whatever font the editor opened with.
        var fontChoice: String?
        /// `JournalCollection.id` picked in Write; nil is Unfiled. Absent before version 2.
        var collectionID: UUID?

        /// Whether `collectionID` was written by this draft (version 2+) rather than defaulted.
        var storesCollection: Bool { version >= 2 }

        var isEmpty: Bool {
            text.isEmpty && mood == nil && tags.isEmpty
        }
    }

    enum Slot: Equatable {
        case newEntry
        /// A Mac "New Entry in New Window" editor, kept apart from the main Write editor's.
        case newEntryWindow
        /// Unsaved edits to an existing entry. Never committed automatically.
        case entry(UUID)
        /// A new entry put aside in Drafts (`SavedDraftStore`).
        case saved(UUID)
        /// The quick note going into Scratch (`ScratchNoteSheet`), kept apart from Write's.
        case scratchNote
        /// A new entry opened with prompt text (the Prompt widget's sheet, a Mac prompt tile,
        /// "Write about this"), kept apart from Write's: sharing `.newEntry` replaced Write's
        /// unsaved draft and its Save deleted that draft's photos (audit W2, 2026-12-09).
        case promptEntry

        static let entryKeyPrefix = "mirror.writeDraft.v2.entry."
        static let savedKeyPrefix = "mirror.writeDraft.v2.saved."

        var key: String {
            switch self {
            case .newEntry: return "mirror.writeDraft.v2.new"
            case .newEntryWindow: return "mirror.writeDraft.v2.newWindow"
            case .entry(let id): return Self.entryKeyPrefix + id.uuidString
            case .saved(let id): return Self.savedKeyPrefix + id.uuidString
            case .scratchNote: return "mirror.writeDraft.v2.scratchNote"
            case .promptEntry: return "mirror.writeDraft.v2.prompt"
            }
        }

        /// Holds a blob that could not be decrypted when it was found, so a later
        /// save cannot overwrite it before its key arrives (e.g. via iCloud Keychain).
        var preservedKey: String { key + ".unreadable" }

        var isNewEntry: Bool { self == .newEntry || self == .newEntryWindow || self == .scratchNote || self == .promptEntry }
    }

    enum LoadResult: Equatable {
        case none
        /// A draft exists but cannot be read right now. Storage is left as is.
        case unavailable
        case payload(Payload)
    }

    /// Indirection so tests can simulate an unavailable key.
    struct Crypto {
        var seal: (Data) -> Data?
        var open: (Data) -> Data?
        /// Decrypts a legacy `mirror:v1:` string; plaintext passes through; nil when unreadable.
        var openLegacyString: (String) -> String?
        /// Encrypts to a `mirror:v1:` string; nil when the key is unavailable.
        var sealString: (String) -> String?

        static let live = Crypto(
            seal: { MirrorEncryption.sealData($0) },
            open: { MirrorEncryption.openData($0) },
            openLegacyString: { MirrorEncryption.decryptOptionalStringValue($0) },
            sealString: { MirrorEncryption.encryptStringStrict($0) }
        )
    }

    #if DEBUG
    /// DEBUG `--demoSuggestion=…` launches start from an empty scratch draft, so each capture shows
    /// one suggestion and nothing left from the run before. Never touches the real draft.
    static func wipeScratchForDemo() {
        guard CommandLine.arguments.contains("--scratchDraftStorage") else { return }
        UserDefaults(suiteName: "mirror.scratchDrafts")?.removePersistentDomain(forName: "mirror.scratchDrafts")
        let fm = FileManager.default
        guard let dir = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
              let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in files where name.hasPrefix("scratch-mirror-") { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
    }
    #endif

    /// Where drafts live. DEBUG `--scratchDraftStorage` (synthetic perf-seed runs)
    /// uses its own suite so a restart check never touches the real draft.
    static var storage: UserDefaults {
        #if DEBUG
        if CommandLine.arguments.contains("--scratchDraftStorage") {
            return UserDefaults(suiteName: "mirror.scratchDrafts") ?? .standard
        }
        #endif
        return .standard
    }

    // Pre-3.0.9 keys. Only read for migration and always removed by `clear`.
    static let legacyTextKey = "mirror.writeDraft.text"
    static let legacyTextStyleKey = "mirror.writeDraft.textStyleData"
    static let legacyInlineStyleKey = "mirror.writeDraft.inlineStyleData"
    static let legacyMoodKey = "mirror.writeDraft.mood"
    static let legacyTagsKey = "mirror.writeDraft.tags"
    static let legacyKeys = [legacyTextKey, legacyTextStyleKey, legacyInlineStyleKey, legacyMoodKey, legacyTagsKey]

    // MARK: - Save

    /// Seals and stores the payload. Returns false (and leaves the stored draft
    /// untouched) when encryption fails. An empty payload clears the slot.
    @discardableResult
    static func save(
        _ payload: Payload,
        slot: Slot = .newEntry,
        defaults: UserDefaults = WriteDraftStore.storage,
        crypto: Crypto = .live
    ) -> Bool {
        // An emptied *existing* entry is a real edit; only a new-entry draft with
        // nothing in it means "no draft".
        if payload.isEmpty, slot.isNewEntry {
            clear(slot: slot, defaults: defaults, crypto: crypto)
            return true
        }
        guard let encoded = try? JSONEncoder().encode(payload),
              let sealed = crypto.seal(encoded) else { return false }
        defaults.set(sealed, forKey: slot.key)
        if slot == .newEntry { removeLegacyKeysIfReadable(defaults, crypto: crypto) }
        return true
    }

    // MARK: - Load

    static func load(
        slot: Slot = .newEntry,
        defaults: UserDefaults = WriteDraftStore.storage,
        crypto: Crypto = .live
    ) -> LoadResult {
        if let sealed = defaults.data(forKey: slot.key) {
            guard let payload = decode(sealed, crypto: crypto) else {
                preserveUnreadable(sealed, slot: slot, defaults: defaults)
                return .unavailable
            }
            // A crash between writing the blob and deleting the legacy keys leaves
            // both; the blob is newer, so it wins. Legacy keys that can't be read
            // yet stay, and migrate once this draft is saved or cleared.
            if slot == .newEntry { removeLegacyKeysIfReadable(defaults, crypto: crypto) }
            return .payload(payload)
        }

        if slot == .newEntry, hasLegacyDraft(defaults) {
            return migrateLegacy(defaults: defaults, crypto: crypto)
        }

        // A previously unreadable draft whose key has since arrived.
        if let preserved = defaults.data(forKey: slot.preservedKey),
           let payload = decode(preserved, crypto: crypto) {
            defaults.set(preserved, forKey: slot.key)
            defaults.removeObject(forKey: slot.preservedKey)
            return .payload(payload)
        }
        return .none
    }

    // MARK: - Clear

    /// Removes the slot's draft. Anything that can't be decrypted right now (a
    /// preserved blob, or legacy keys whose key hasn't arrived) is kept:
    /// discarding the draft on screen is not a decision about a different draft
    /// the user has not seen yet.
    static func clear(slot: Slot = .newEntry, defaults: UserDefaults = WriteDraftStore.storage, crypto: Crypto = .live) {
        defaults.removeObject(forKey: slot.key)
        if slot == .newEntry { removeLegacyKeysIfReadable(defaults, crypto: crypto) }
    }

    /// Delete Everything and test-state reset: removes every draft for the slot,
    /// readable or not.
    static func clearIncludingPreserved(slot: Slot = .newEntry, defaults: UserDefaults = WriteDraftStore.storage) {
        defaults.removeObject(forKey: slot.key)
        defaults.removeObject(forKey: slot.preservedKey)
        if slot == .newEntry { removeLegacyKeys(defaults) }
    }

    /// Delete Everything: every edit draft, readable or not.
    static func clearAllEntryDrafts(defaults: UserDefaults = WriteDraftStore.storage) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Slot.entryKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Stable across launches (unlike `Hasher`), so an edit draft can tell whether
    /// the entry changed after editing started.
    static func fingerprint(text: String, mood: String?, tags: [String], textStyleData: Data?,
                            inlineStyleData: Data?, createdAt: Date) -> String {
        var data = Data()
        for part in [text, mood ?? "\u{0}", tags.joined(separator: "\u{1F}")] {
            data.append(Data(part.utf8))
            data.append(0x1E)
        }
        data.append(textStyleData ?? Data())
        data.append(0x1E)
        data.append(inlineStyleData ?? Data())
        data.append(0x1E)
        data.append(Data(String(createdAt.timeIntervalSinceReferenceDate).utf8))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private

    private static func decode(_ sealed: Data, crypto: Crypto) -> Payload? {
        guard let opened = crypto.open(sealed) else { return nil }
        return try? JSONDecoder().decode(Payload.self, from: opened)
    }

    private static func preserveUnreadable(_ sealed: Data, slot: Slot, defaults: UserDefaults) {
        // Keep the first unreadable blob; never replace one we are already holding.
        guard defaults.data(forKey: slot.preservedKey) == nil else { return }
        defaults.set(sealed, forKey: slot.preservedKey)
        defaults.removeObject(forKey: slot.key)
    }

    private static func hasLegacyDraft(_ defaults: UserDefaults) -> Bool {
        legacyKeys.contains { defaults.object(forKey: $0) != nil }
    }

    private static func removeLegacyKeys(_ defaults: UserDefaults) {
        for key in legacyKeys { defaults.removeObject(forKey: key) }
    }

    private static func removeLegacyKeysIfReadable(_ defaults: UserDefaults, crypto: Crypto) {
        guard hasLegacyDraft(defaults), legacyIsReadable(defaults, crypto: crypto) else { return }
        removeLegacyKeys(defaults)
    }

    private static func legacyIsReadable(_ defaults: UserDefaults, crypto: Crypto) -> Bool {
        if let text = defaults.string(forKey: legacyTextKey), !text.isEmpty, crypto.openLegacyString(text) == nil {
            return false
        }
        if let tagsData = defaults.data(forKey: legacyTagsKey),
           let tags = try? JSONDecoder().decode([String].self, from: tagsData),
           tags.contains(where: { crypto.openLegacyString($0) == nil }) {
            return false
        }
        return true
    }

    private static func migrateLegacy(defaults: UserDefaults, crypto: Crypto) -> LoadResult {
        var payload = Payload()
        if let storedText = defaults.string(forKey: legacyTextKey), !storedText.isEmpty {
            guard let text = crypto.openLegacyString(storedText) else { return .unavailable }
            payload.text = text
        }
        if let tagsData = defaults.data(forKey: legacyTagsKey) {
            let stored = (try? JSONDecoder().decode([String].self, from: tagsData)) ?? []
            var tags: [String] = []
            for value in stored {
                guard let tag = crypto.openLegacyString(value) else { return .unavailable }
                tags.append(tag)
            }
            payload.tags = tags
        }
        payload.textStyleData = defaults.data(forKey: legacyTextStyleKey)
        payload.inlineStyleData = defaults.data(forKey: legacyInlineStyleKey)
        payload.mood = defaults.string(forKey: legacyMoodKey)

        if payload.isEmpty {
            removeLegacyKeys(defaults)
            return .none
        }

        // Write the replacement, read it back, and only then drop the originals.
        guard let encoded = try? JSONEncoder().encode(payload),
              let sealed = crypto.seal(encoded) else { return .payload(payload) }
        defaults.set(sealed, forKey: Slot.newEntry.key)
        if let stored = defaults.data(forKey: Slot.newEntry.key), decode(stored, crypto: crypto) == payload {
            removeLegacyKeys(defaults)
        } else {
            defaults.removeObject(forKey: Slot.newEntry.key)
        }
        return .payload(payload)
    }
}
