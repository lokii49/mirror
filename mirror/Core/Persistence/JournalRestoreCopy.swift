import CryptoKit
import Foundation
import SwiftData

/// Field-for-field copies used when restoring from `LocalJournalBackup`. Ciphertext is copied
/// as-is — never decrypted and re-encrypted — so a restored entry is byte-identical to the
/// backed-up one and reads under whichever key the original was sealed with.
///
/// `copiedProperties` must name every stored property; `JournalRestoreCopyTests` fails when
/// the model gains a property this file doesn't copy.
extension Entry {
    static let copiedProperties: Set<String> = [
        "id", "encryptedText", "encryptedTextStyleData", "encryptedInlineStyleData", "createdAt",
        "wordCount", "encryptedMood", "source", "encryptedPhotoData", "encryptedAdditionalPhotoDataStorage",
        "encryptedVoiceNoteData", "voiceNoteDuration", "encryptedVoiceNoteTranscript",
        "encryptedVoiceNoteLanguageCode", "encryptedVoiceNoteLanguageName",
        "encryptedVoiceNoteEnglishTranslation", "encryptedAdditionalVoiceNoteDataStorage",
        "additionalVoiceNoteDurationsStorage", "encryptedAdditionalVoiceNoteTranscriptsStorage",
        "encryptedAdditionalVoiceNoteLanguageCodesStorage", "encryptedAdditionalVoiceNoteLanguageNamesStorage",
        "encryptedAdditionalVoiceNoteEnglishTranslationsStorage", "weekIdentifier",
        "voiceNoteTranscriptionFailed", "encryptedTagsStorage", "fontChoice", "isPinned", "collectionID",
    ]

    static func restoredCopy(of other: Entry) -> Entry {
        let copy = Entry(text: "")
        copy.id = other.id
        copy.encryptedText = other.encryptedText
        copy.encryptedTextStyleData = other.encryptedTextStyleData
        copy.encryptedInlineStyleData = other.encryptedInlineStyleData
        copy.createdAt = other.createdAt
        copy.wordCount = other.wordCount
        copy.encryptedMood = other.encryptedMood
        copy.source = other.source
        copy.encryptedPhotoData = other.encryptedPhotoData
        copy.encryptedAdditionalPhotoDataStorage = other.encryptedAdditionalPhotoDataStorage
        copy.encryptedVoiceNoteData = other.encryptedVoiceNoteData
        copy.voiceNoteDuration = other.voiceNoteDuration
        copy.encryptedVoiceNoteTranscript = other.encryptedVoiceNoteTranscript
        copy.encryptedVoiceNoteLanguageCode = other.encryptedVoiceNoteLanguageCode
        copy.encryptedVoiceNoteLanguageName = other.encryptedVoiceNoteLanguageName
        copy.encryptedVoiceNoteEnglishTranslation = other.encryptedVoiceNoteEnglishTranslation
        copy.encryptedAdditionalVoiceNoteDataStorage = other.encryptedAdditionalVoiceNoteDataStorage
        copy.additionalVoiceNoteDurationsStorage = other.additionalVoiceNoteDurationsStorage
        copy.encryptedAdditionalVoiceNoteTranscriptsStorage = other.encryptedAdditionalVoiceNoteTranscriptsStorage
        copy.encryptedAdditionalVoiceNoteLanguageCodesStorage = other.encryptedAdditionalVoiceNoteLanguageCodesStorage
        copy.encryptedAdditionalVoiceNoteLanguageNamesStorage = other.encryptedAdditionalVoiceNoteLanguageNamesStorage
        copy.encryptedAdditionalVoiceNoteEnglishTranslationsStorage = other.encryptedAdditionalVoiceNoteEnglishTranslationsStorage
        copy.weekIdentifier = other.weekIdentifier
        copy.voiceNoteTranscriptionFailed = other.voiceNoteTranscriptionFailed
        copy.encryptedTagsStorage = other.encryptedTagsStorage
        copy.fontChoice = other.fontChoice
        copy.isPinned = other.isPinned
        copy.collectionID = other.collectionID
        return copy
    }

    /// A hash of every stored field but `id`, ciphertext as stored (nothing is decrypted). It
    /// changes on any edit, since each save re-seals with a new nonce, and on app rewrites
    /// (photo-marker repair, mood detection); `JournalSafety` then compares readable content
    /// before deciding anything. Kept on this device only (audit H4).
    var restoreFingerprint: String {
        var hasher = SHA256()
        func add(_ data: Data?) {
            var length = UInt64(data?.count ?? 0).littleEndian
            hasher.update(data: Data(bytes: &length, count: 8))
            hasher.update(data: Data([data == nil ? 0 : 1]))
            if let data { hasher.update(data: data) }
        }
        func add(_ string: String?) { add(string.map { Data($0.utf8) }) }
        add(encryptedText); add(encryptedTextStyleData); add(encryptedInlineStyleData)
        add(String(createdAt.timeIntervalSinceReferenceDate)); add(String(wordCount)); add(encryptedMood)
        add(source.rawValue); add(encryptedPhotoData); add(encryptedAdditionalPhotoDataStorage)
        add(encryptedVoiceNoteData); add(String(voiceNoteDuration)); add(encryptedVoiceNoteTranscript)
        add(encryptedVoiceNoteLanguageCode); add(encryptedVoiceNoteLanguageName)
        add(encryptedVoiceNoteEnglishTranslation); add(encryptedAdditionalVoiceNoteDataStorage)
        add(additionalVoiceNoteDurationsStorage); add(encryptedAdditionalVoiceNoteTranscriptsStorage)
        add(encryptedAdditionalVoiceNoteLanguageCodesStorage); add(encryptedAdditionalVoiceNoteLanguageNamesStorage)
        add(encryptedAdditionalVoiceNoteEnglishTranslationsStorage); add(weekIdentifier)
        add(String(voiceNoteTranscriptionFailed)); add(encryptedTagsStorage); add(fontChoice)
        add(String(isPinned)); add(collectionID?.uuidString)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension JournalCollection {
    static let copiedProperties: Set<String> = ["id", "createdAt", "sortIndex", "encryptedPayload"]

    static func restoredCopy(of other: JournalCollection) -> JournalCollection {
        let copy = JournalCollection(id: other.id, payload: .init(name: ""), sortIndex: other.sortIndex)
        copy.createdAt = other.createdAt
        copy.encryptedPayload = other.encryptedPayload
        return copy
    }
}

extension SavedEntryView {
    static let copiedProperties: Set<String> = ["id", "createdAt", "sortIndex", "encryptedPayload"]

    static func restoredCopy(of other: SavedEntryView) -> SavedEntryView {
        let copy = SavedEntryView(id: other.id, payload: .init(name: "", query: "", criteria: SavedCriteria(EntryFilterCriteria()), sort: ""),
                                  sortIndex: other.sortIndex)
        copy.createdAt = other.createdAt
        copy.encryptedPayload = other.encryptedPayload
        return copy
    }
}

extension MoodCheckIn {
    static let copiedProperties: Set<String> = ["id", "encryptedMood", "createdAt"]

    static func restoredCopy(of other: MoodCheckIn) -> MoodCheckIn {
        let copy = MoodCheckIn(id: other.id, mood: "", createdAt: other.createdAt)
        copy.encryptedMood = other.encryptedMood
        return copy
    }
}
