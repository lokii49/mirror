import Foundation

/// Persists a new entry's photo + voice-note attachments alongside the text
/// draft. `saveDraftToStorage` only ever kept text/style/mood/tags in
/// UserDefaults, so an unsaved draft with a photo or a voice memo lost the
/// attachment on app kill with no trace. Blobs (a voice note can be several MB)
/// go to a file in Application Support, not UserDefaults; contents are encrypted
/// with the same key as the entry itself.
///
/// Same rule as `WriteDraftStore`: nothing that can't be decrypted right now is
/// ever overwritten or deleted, except by Delete Everything.
enum DraftAttachmentStore {

    struct Payload: Codable {
        var photos: [Data] = []            // encrypted blobs, insertion order
        var voiceNotes: [VoiceNote] = []
    }

    struct VoiceNote: Codable {
        var data: Data                     // encrypted
        var duration: TimeInterval
        var transcript: String?            // encrypted string, nil if none
        var languageCode: String?          // encrypted string (plaintext before 3.0.9)
        var languageName: String?          // encrypted string (plaintext before 3.0.9)
        var englishTranslation: String?    // encrypted string
    }

    typealias Attachments = (photos: [Data], voiceNotes: [VoiceNote])

    enum LoadResult {
        case none
        /// A file exists but can't be decrypted right now; it has been set aside.
        case unavailable
        case attachments(Attachments)
    }

    struct Location {
        var file: URL
        /// Holds a file that couldn't be decrypted when found, until its key arrives.
        var preserved: URL

        static var live: Location? { named("mirror-draft-attachments") }
        /// A Mac "New Entry in New Window" editor's attachments, apart from the main editor's.
        static var window: Location? { named("mirror-draft-attachments-window") }
        /// A prompt-opened editor's attachments (`WriteDraftStore.Slot.promptEntry`).
        static var prompt: Location? { named("mirror-draft-attachments-prompt") }
        /// A draft kept in Drafts (`SavedDraftStore`).
        static func saved(_ id: UUID) -> Location? { named("mirror-saved-draft-" + id.uuidString) }

        private static func named(_ base: String) -> Location? {
            guard let dir = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            ) else { return nil }
            var name = base
            #if DEBUG
            if CommandLine.arguments.contains("--scratchDraftStorage") { name = "scratch-" + name }
            #endif
            return Location(
                file: dir.appendingPathComponent(name + ".json"),
                preserved: dir.appendingPathComponent(name + ".unreadable.json")
            )
        }
    }

    // MARK: - Serial access

    /// Every read and write of the store runs here, in call order. A photo save (20–134 ms on an
    /// iPhone 14 Pro for 1–5 camera photos) runs off the main thread via `saveInBackground`, and
    /// a clear or load called afterwards waits for it, so an older save can never land after the
    /// draft was cleared (a saved entry's photos would come back as a draft).
    private static let queueKey = DispatchSpecificKey<Void>()
    private static let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "com.mirror.draft-attachments", qos: .userInitiated)
        queue.setSpecific(key: queueKey, value: ())
        return queue
    }()

    private static func serialized<T>(_ work: () -> T) -> T {
        DispatchQueue.getSpecific(key: queueKey) != nil ? work() : queue.sync(execute: work)
    }

    /// `save` off the main thread; `completion` gets its result on the main actor.
    static func saveInBackground(photos: [Data], voiceNotes: [VoiceNote],
                                 at location: Location? = .live, crypto: WriteDraftStore.Crypto = .live,
                                 completion: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            let saved = save(photos: photos, voiceNotes: voiceNotes, at: location, crypto: crypto)
            Task { @MainActor in completion(saved) }
        }
    }

    // MARK: - Save

    /// Encrypts every blob or writes nothing: if the key is unavailable a partial
    /// payload must never replace an earlier complete file. Returns whether the
    /// current attachments are stored.
    @discardableResult
    static func save(photos: [Data], voiceNotes: [VoiceNote],
                     at location: Location? = .live, crypto: WriteDraftStore.Crypto = .live) -> Bool {
        serialized { saveNow(photos: photos, voiceNotes: voiceNotes, at: location, crypto: crypto) }
    }

    private static func saveNow(photos: [Data], voiceNotes: [VoiceNote],
                                at location: Location?, crypto: WriteDraftStore.Crypto) -> Bool {
        guard let location else { return false }
        if photos.isEmpty && voiceNotes.isEmpty {
            clear(at: location, crypto: crypto)
            return true
        }
        // A file this launch couldn't read is moved aside before anything replaces it.
        if FileManager.default.fileExists(atPath: location.file.path), read(location.file, crypto: crypto) == nil {
            preserve(location)
        }
        guard let payload = sealed(photos: photos, voiceNotes: voiceNotes, crypto: crypto),
              let encoded = try? JSONEncoder().encode(payload) else { return false }
        do {
            try encoded.write(to: location.file, options: [.atomic, .completeFileProtection])
            return true
        } catch {
            return false
        }
    }

    static func sealed(photos: [Data], voiceNotes: [VoiceNote], crypto: WriteDraftStore.Crypto = .live) -> Payload? {
        var payload = Payload()
        for photo in photos {
            guard let blob = crypto.seal(photo) else { return nil }
            payload.photos.append(blob)
        }
        for note in voiceNotes {
            guard let audio = crypto.seal(note.data),
                  let transcript = strictString(note.transcript, crypto),
                  let languageCode = strictString(note.languageCode, crypto),
                  let languageName = strictString(note.languageName, crypto),
                  let translation = strictString(note.englishTranslation, crypto) else { return nil }
            payload.voiceNotes.append(VoiceNote(
                data: audio,
                duration: note.duration,
                transcript: transcript.value,
                languageCode: languageCode.value,
                languageName: languageName.value,
                englishTranslation: translation.value
            ))
        }
        return payload
    }

    // MARK: - Load

    /// A file that won't decrypt is set aside (never returned partially: a partial
    /// restore would be saved back over the complete original) and offered again
    /// on a later launch once no newer attachment draft exists.
    static func load(at location: Location?, crypto: WriteDraftStore.Crypto = .live) -> LoadResult {
        serialized { loadNow(at: location, crypto: crypto) }
    }

    private static func loadNow(at location: Location?, crypto: WriteDraftStore.Crypto) -> LoadResult {
        guard let location else { return .none }
        let fm = FileManager.default
        if fm.fileExists(atPath: location.file.path) {
            guard let attachments = read(location.file, crypto: crypto) else {
                preserve(location)
                return .unavailable
            }
            return .attachments(attachments)
        }
        if fm.fileExists(atPath: location.preserved.path), let attachments = read(location.preserved, crypto: crypto) {
            try? fm.moveItem(at: location.preserved, to: location.file)
            return .attachments(attachments)
        }
        return .none
    }

    static func opened(_ payload: Payload, crypto: WriteDraftStore.Crypto = .live) -> Attachments? {
        var photos: [Data] = []
        for blob in payload.photos {
            guard let decrypted = crypto.open(blob) else { return nil }
            photos.append(decrypted)
        }
        var notes: [VoiceNote] = []
        for note in payload.voiceNotes {
            guard let audio = crypto.open(note.data),
                  let transcript = openString(note.transcript, crypto),
                  let languageCode = openString(note.languageCode, crypto),
                  let languageName = openString(note.languageName, crypto),
                  let translation = openString(note.englishTranslation, crypto) else { return nil }
            notes.append(VoiceNote(
                data: audio,
                duration: note.duration,
                transcript: transcript.value,
                languageCode: languageCode.value,
                languageName: languageName.value,
                englishTranslation: translation.value
            ))
        }
        return (photos, notes)
    }

    // MARK: - Clear

    /// Removes the current attachment draft if it can be read (or is corrupt
    /// JSON). A file that only lacks its key is set aside instead.
    static func clear(at location: Location? = .live, crypto: WriteDraftStore.Crypto = .live) {
        serialized { clearNow(at: location, crypto: crypto) }
    }

    private static func clearNow(at location: Location?, crypto: WriteDraftStore.Crypto) {
        guard let location, FileManager.default.fileExists(atPath: location.file.path) else { return }
        if isUndecodable(location.file) || read(location.file, crypto: crypto) != nil {
            try? FileManager.default.removeItem(at: location.file)
        } else {
            preserve(location)
        }
    }

    /// Moves a draft's attachment file (still sealed, never opened) to another location,
    /// replacing what was there. After any save queued before it. False when nothing moved.
    @discardableResult
    static func move(from source: Location?, to destination: Location?) -> Bool {
        serialized {
            guard let source, let destination else { return false }
            let fm = FileManager.default
            let from = fm.fileExists(atPath: source.file.path) ? source.file
                : (fm.fileExists(atPath: source.preserved.path) ? source.preserved : nil)
            guard let from else { return false }
            try? fm.removeItem(at: destination.file)
            return (try? fm.moveItem(at: from, to: destination.file)) != nil
        }
    }

    /// Delete Everything and test-state reset: removes readable and unreadable files.
    static func clearIncludingPreserved(at location: Location? = .live) {
        serialized {
            guard let location else { return }
            try? FileManager.default.removeItem(at: location.file)
            try? FileManager.default.removeItem(at: location.preserved)
        }
    }

    // MARK: - Private

    private static func read(_ url: URL, crypto: WriteDraftStore.Crypto) -> Attachments? {
        guard let raw = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(Payload.self, from: raw) else { return nil }
        return opened(payload, crypto: crypto)
    }

    private static func isUndecodable(_ url: URL) -> Bool {
        guard let raw = try? Data(contentsOf: url) else { return false }
        return (try? JSONDecoder().decode(Payload.self, from: raw)) == nil
    }

    /// Keeps the first unreadable file; never replaces one already held.
    private static func preserve(_ location: Location) {
        let fm = FileManager.default
        if fm.fileExists(atPath: location.preserved.path) {
            try? fm.removeItem(at: location.file)
        } else {
            try? fm.moveItem(at: location.file, to: location.preserved)
        }
    }

    /// Wrapped so "no value" (nil inside) is distinct from "encryption failed" (nil outside).
    private struct Box { var value: String? }

    private static func strictString(_ value: String?, _ crypto: WriteDraftStore.Crypto) -> Box? {
        guard let value else { return Box(value: nil) }
        guard let encrypted = crypto.sealString(value) else { return nil }
        return Box(value: encrypted)
    }

    /// Pre-3.0.9 files stored language code/name as plaintext; those pass through.
    private static func openString(_ value: String?, _ crypto: WriteDraftStore.Crypto) -> Box? {
        guard let value else { return Box(value: nil) }
        guard let decrypted = crypto.openLegacyString(value) else { return nil }
        return Box(value: decrypted)
    }
}
