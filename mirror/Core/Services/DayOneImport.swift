import CryptoKit
import Foundation

/// Reads an unzipped Day One JSON export (one `<journal>.json` per journal, with `photos/` and
/// `audios/` beside it) into `ArchivePackage.ArchiveEntry` values, so the archive import's preview,
/// single save, re-import check and undo serve it too.
///
/// Everything in the folder is untrusted: media is found by listing the folders, never by building
/// a path from the JSON; symlinks are ignored; the archive import's size limits apply; nothing is
/// fetched. Entry text is never logged.
///
/// Not imported: videos, PDFs, locations, weather and activity. Bold, italic and links keep their
/// words only. Moods stay empty: Day One has none, and a guessed one would feed mood features.
nonisolated enum DayOneImport {
    /// What the preview says was left out.
    struct Skipped: Equatable, Sendable {
        var videos = 0
        var documents = 0
        /// Photos and recordings the export names but doesn't hold, or that can't be opened.
        var missingMedia = 0
        /// Entries with nothing this app can keep (empty, or only a video).
        var emptyEntries = 0
        /// Entries without a readable date.
        var unreadableEntries = 0
        /// Entries dated after today (Day One allows them). Here they would count as this week's
        /// writing in moods and reflections, for years.
        var futureEntries = 0
    }

    struct Result: Sendable {
        var entries: [ArchivePackage.ArchiveEntry] = []
        /// One per journal when the export holds several.
        var collections: [ArchivePackage.Manifest.CollectionRecord] = []
        var skipped = Skipped()
    }

    // MARK: - Reading

    static func read(from folder: URL, limits: ArchivePackage.Limits = .standard, now: Date = Date()) throws -> Result {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let journals = try journalFiles(in: folder, limits: limits)
        guard !journals.isEmpty else { throw ArchivePackage.PackageError.notAPackage }
        var result = Result()
        var seen = Set<UUID>()
        var mediaBytes: Int64 = 0
        let severalJournals = journals.filter { !$0.entries.isEmpty }.count > 1
        for journal in journals where !journal.entries.isEmpty {
            var collectionID: UUID?
            if severalJournals {
                let id = stableID("dayone-journal", journal.name)
                collectionID = id
                result.collections.append(.init(id: id, name: journal.name, icon: "book", colorIndex: result.collections.count % 6))
            }
            let photos = mediaFiles(in: journal.folder.appendingPathComponent("photos", isDirectory: true))
            let audios = mediaFiles(in: journal.folder.appendingPathComponent("audios", isDirectory: true))
            for lossy in journal.entries {
                try Task.checkCancellation()
                guard let raw = lossy.value, let createdAt = date(of: raw) else {
                    result.skipped.unreadableEntries += 1
                    continue
                }
                guard createdAt < tomorrow else {
                    result.skipped.futureEntries += 1
                    continue
                }
                let id = entryID(raw, journal: journal.name)
                // The same entry can be in two journals' files; one id must stay one entry.
                guard seen.insert(id).inserted else { continue }
                guard result.entries.count < limits.maxEntries else { throw ArchivePackage.PackageError.tooLarge }

                func load(_ media: RawMedia, from files: [String: URL], prepare: (Data) -> Data?) throws -> Data? {
                    guard let md5 = media.md5?.lowercased(), let url = files[md5] else { return nil }
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    guard size > 0, size <= limits.maxTotalBytes else { return nil }
                    // The prepared photo is what stays in memory, not the original.
                    let data: Data? = autoreleasepool { (try? Data(contentsOf: url)).flatMap(prepare) }
                    mediaBytes += Int64(data?.count ?? 0)
                    guard mediaBytes <= limits.maxTotalBytes else { throw ArchivePackage.PackageError.tooLarge }
                    return data
                }

                var photoData: [String: Data] = [:]
                var photoOrder: [String] = []
                for photo in raw.photos?.compactMap(\.value) ?? [] {
                    guard let identifier = photo.identifier, photoData[identifier] == nil else { continue }
                    guard let data = try load(photo, from: photos, prepare: preparedPhoto) else {
                        result.skipped.missingMedia += 1
                        continue
                    }
                    photoData[identifier] = data
                    photoOrder.append(identifier)
                }
                var notes: [ArchivePackage.VoiceNote] = []
                for audio in raw.audios?.compactMap(\.value) ?? [] {
                    guard let data = try load(audio, from: audios, prepare: { $0 }) else {
                        result.skipped.missingMedia += 1
                        continue
                    }
                    notes.append(.init(data: data, duration: max(0, audio.duration ?? 0)))
                }
                result.skipped.videos += raw.videos?.count ?? 0
                result.skipped.documents += raw.pdfAttachments?.count ?? 0

                let body = convert(markdown: raw.markdown, photos: photoOrder)
                guard !body.text.isEmpty || !notes.isEmpty else {
                    result.skipped.emptyEntries += 1
                    continue
                }
                result.entries.append(.init(
                    id: id, createdAt: createdAt, text: body.text, textStyleData: body.styleData, inlineStyleData: nil,
                    mood: nil, tags: tags(raw.tags ?? []), fontChoice: nil, isPinned: raw.isPinned ?? false,
                    source: "typed", photos: body.photoOrder.compactMap { photoData[$0] }, voiceNotes: notes,
                    collectionID: collectionID
                ))
            }
        }
        return result
    }

    private struct JournalFile {
        var name: String
        var folder: URL
        var entries: [Lossy<RawEntry>]
    }

    /// The export's JSON files: in the chosen folder, or one level down (some unzip tools wrap the
    /// export in a folder of its own). Other JSON files are ignored.
    private static func journalFiles(in folder: URL, limits: ArchivePackage.Limits) throws -> [JournalFile] {
        func load(_ directory: URL) throws -> [JournalFile] {
            try contents(of: directory)
                .filter { $0.pathExtension.lowercased() == "json" && isRegularFile($0) }
                .compactMap { url in
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard size <= limits.maxManifestBytes else { throw ArchivePackage.PackageError.tooLarge }
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                          let journal = try? JSONDecoder().decode(RawJournal.self, from: data) else { return nil }
                    return JournalFile(name: url.deletingPathExtension().lastPathComponent, folder: directory, entries: journal.entries)
                }
        }
        let here = try load(folder)
        if !here.isEmpty { return here }
        return try contents(of: folder).filter(isRealFolder).flatMap(load)
    }

    private static func contents(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: .skipsHiddenFiles)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    private static func isRealFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    /// Files by name without extension, which Day One makes the file's md5. (The JSON's `type` or
    /// `format` isn't always the extension: a recording says "aac" and is an .m4a.)
    private static func mediaFiles(in folder: URL) -> [String: URL] {
        guard isRealFolder(folder) else { return [:] }
        var files: [String: URL] = [:]
        for url in contents(of: folder) where isRegularFile(url) {
            files[url.deletingPathExtension().lastPathComponent.lowercased()] = url
        }
        return files
    }

    /// Sized as the editor sizes a photo added in Write.
    private static func preparedPhoto(_ data: Data) -> Data? {
        let prepared = preparedInlinePhotoData(from: data)
        return isRenderableImageData(prepared) ? prepared : nil
    }

    // MARK: - Day One's JSON

    /// One malformed entry must not lose the rest.
    struct Lossy<Value: Decodable & Sendable>: Decodable, Sendable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    struct RawJournal: Decodable, Sendable {
        var entries: [Lossy<RawEntry>]
    }

    struct RawMedia: Decodable, Sendable {
        var identifier: String?
        var md5: String?
        var duration: Double?
    }

    struct RawEntry: Decodable, Sendable {
        var uuid: String?
        var creationDate: String
        var timeZone: String?
        var isAllDay: Bool?
        var isPinned: Bool?
        var text: String?
        var richText: String?
        var tags: [String]?
        var photos: [Lossy<RawMedia>]?
        var audios: [Lossy<RawMedia>]?
        var videos: [Lossy<RawMedia>]?
        var pdfAttachments: [Lossy<RawMedia>]?

        /// `text` is Markdown. An entry without it may still hold its words in `richText`.
        var markdown: String {
            if let text, !text.isEmpty { return text }
            guard let richText, let document = try? JSONDecoder().decode(RichText.self, from: Data(richText.utf8)) else { return "" }
            return document.contents.map { part in
                let words = (part.text ?? "").map { $0.isASCII && ($0.isPunctuation || $0.isSymbol) ? "\\\($0)" : String($0) }.joined()
                let photos = (part.embeddedObjects ?? []).compactMap { object in
                    object.type == "photo" ? object.identifier.map { "\n![](dayone-moment://\($0))\n" } : nil
                }
                return words + photos.joined()
            }.joined()
        }
    }

    private struct RichText: Decodable {
        struct Part: Decodable {
            struct Object: Decodable { var type: String?; var identifier: String? }
            var text: String?
            var embeddedObjects: [Object]?
        }
        var contents: [Part]
    }

    // MARK: - Fields

    /// An all-day entry is stamped midnight where it was written. The app's day starts at 4 AM, so
    /// midnight would file it under the day before: it becomes noon of the same date here.
    static func date(of raw: RawEntry, calendar: Calendar = .current) -> Date? {
        let formatter = ISO8601DateFormatter()
        var parsed = formatter.date(from: raw.creationDate)
        if parsed == nil {
            formatter.formatOptions.insert(.withFractionalSeconds)
            parsed = formatter.date(from: raw.creationDate)
        }
        guard let parsed else { return nil }
        guard raw.isAllDay == true else { return parsed }
        var written = Calendar(identifier: .gregorian)
        written.timeZone = raw.timeZone.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
        var day = written.dateComponents([.year, .month, .day], from: parsed)
        day.hour = 12
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        return local.date(from: day) ?? parsed
    }

    /// Day One's own id (32 hex digits), so importing the same export again finds the same entries.
    static func entryID(_ raw: RawEntry, journal: String) -> UUID {
        if let uuid = raw.uuid {
            if let id = UUID(uuidString: uuid) { return id }
            let hex = Array(uuid)
            if hex.count == 32, hex.allSatisfy(\.isHexDigit) {
                let parts = [hex[0..<8], hex[8..<12], hex[12..<16], hex[16..<20], hex[20..<32]].map { String($0) }
                if let id = UUID(uuidString: parts.joined(separator: "-")) { return id }
            }
        }
        return stableID("dayone-entry", journal, raw.uuid ?? "", raw.creationDate, raw.text ?? "")
    }

    private static func stableID(_ parts: String...) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The form Write gives a typed tag (`WriteView.normalizedTags`).
    static func tags(_ raw: [String]) -> [String] {
        var tags: [String] = []
        for value in raw {
            let tag = value.drop { $0 == "#" || $0.isWhitespace }.lowercased()
                .split { $0.isWhitespace || $0 == "," || $0 == ";" }.joined(separator: "-")
            if !tag.isEmpty, !tags.contains(tag) { tags.append(tag) }
        }
        return tags
    }

    // MARK: - Text

    struct Body: Equatable {
        var text: String
        var styleData: Data?
        /// Photo identifiers in token order: `[[mirror-photo-N]]` is `photoOrder[N]`.
        var photoOrder: [String]
    }

    /// Day One Markdown to the editor's plain text and paragraph styles. A photo keeps its place on
    /// a line of its own; ones the text doesn't mention go at the end. `photos`: the loaded ones.
    static func convert(markdown: String, photos: [String]) -> Body {
        var lines: [(text: String, style: NoteParagraphTextStyle, level: Int)] = []
        var order: [String] = []
        func addPhoto(_ identifier: String) {
            guard photos.contains(identifier), !order.contains(identifier) else { return }
            lines.append((inlinePhotoToken(at: order.count), .body, 0))
            order.append(identifier)
        }
        let source = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "[\r\u{2028}\u{2029}]", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\u{FFFC}", with: "")
        var inCode = false
        for line in source.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCode.toggle()
                continue
            }
            if inCode {
                lines.append((withoutPhotoTokens(line), .monospaced, 0))
                continue
            }
            let ns = line as NSString
            var cursor = 0
            var hadMedia = false
            for match in momentPattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                hadMedia = true
                let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                if !before.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(paragraph(before)) }
                if match.range(at: 1).location == NSNotFound { addPhoto(ns.substring(with: match.range(at: 2))) }
                cursor = NSMaxRange(match.range)
            }
            let rest = ns.substring(from: cursor)
            if !hadMedia || !rest.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(paragraph(rest)) }
        }
        photos.forEach(addPhoto)

        // No blank lines at either end, and never two in a row.
        var kept: [(text: String, style: NoteParagraphTextStyle, level: Int)] = []
        for line in lines {
            let isBlank = line.text.isEmpty && line.style == .body
            if isBlank, kept.last.map({ $0.text.isEmpty && $0.style == .body }) ?? true { continue }
            kept.append(line)
        }
        while let last = kept.last, last.text.isEmpty { kept.removeLast() }

        var styleData: Data?
        if kept.contains(where: { $0.style != .body }) {
            let levels = kept.map(\.level)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys  // the same bytes each time: they are part of the digest
            styleData = try? encoder.encode(NoteTextStyleDocument(
                paragraphStyles: kept.map(\.style), indentLevels: levels.contains { $0 > 0 } ? levels : nil))
        }
        return Body(text: kept.map(\.text).joined(separator: "\n"), styleData: styleData, photoOrder: order)
    }

    /// `![](dayone-moment://ID)` is a photo; `dayone-moment:/video/ID` and the like name their kind.
    private static let momentPattern = try! NSRegularExpression(
        pattern: #"!\[[^\]]*\]\(dayone-moment:/+(?:([A-Za-z]+)/)?([0-9A-Za-z-]+)\)"#)
    private static let blockPatterns: [(NSRegularExpression, NoteParagraphTextStyle)] = [
        (#"^( {0,3})# +(.*)$"#, .title),
        (#"^( {0,3})## +(.*)$"#, .heading),
        (#"^( {0,3})#{3,6} +(.*)$"#, .subheading),
        (#"^( {0,3})> ?(.*)$"#, .blockQuote),
        (#"^([ \t]*)[-*+] \[ \] ?(.*)$"#, .checklistUnchecked),
        (#"^([ \t]*)[-*+] \[[xX]\] ?(.*)$"#, .checklistChecked),
        (#"^([ \t]*)[-*+] +(.*)$"#, .bulletedList),
        (#"^([ \t]*)\d{1,4}[.)] +(.*)$"#, .numberedList),
    ].map { (entry: (String, NoteParagraphTextStyle)) in (try! NSRegularExpression(pattern: entry.0), entry.1) }

    private static func paragraph(_ line: String) -> (text: String, style: NoteParagraphTextStyle, level: Int) {
        if line.range(of: #"^\s*([-*_])( ?\1){2,}\s*$"#, options: .regularExpression) != nil { return ("", .body, 0) }
        let ns = line as NSString
        for (pattern, style) in blockPatterns {
            guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let lead = ns.substring(with: match.range(at: 1))
            let isList = [.checklistUnchecked, .checklistChecked, .bulletedList, .numberedList].contains(style)
            let level = isList ? min(3, lead.filter { $0 == "\t" }.count + (lead.filter { $0 == " " }.count + 2) / 4) : 0
            return (words(ns.substring(with: match.range(at: 2))), style, level)
        }
        return (words(line), .body, 0)
    }

    /// Inline Markdown to its words: `\.` is a full stop, `**bold**` is "bold", a link keeps its
    /// address after its words.
    static func words(_ markdown: String) -> String {
        // An escaped character is set aside (as a private-use one) so it can't start any markup.
        var out = ""
        var escaping = false
        for character in markdown {
            if escaping {
                escaping = false
                if let ascii = character.asciiValue, character.isPunctuation || character.isSymbol {
                    out.unicodeScalars.append(Unicode.Scalar(0xE000 + UInt32(ascii))!)
                    continue
                }
                out.append("\\")
            }
            if character == "\\" { escaping = true } else { out.append(character) }
        }
        if escaping { out.append("\\") }
        for (pattern, replacement) in inlinePatterns {
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: replacement)
        }
        var plain = String.UnicodeScalarView()
        for scalar in out.unicodeScalars {
            plain.append((0xE000...0xE07F).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0xE000)! : scalar)
        }
        return withoutPhotoTokens(String(plain)).trimmingCharacters(in: .whitespaces)
    }

    /// Typed words must never read as one of our photo tokens.
    private static func withoutPhotoTokens(_ text: String) -> String {
        text.replacingOccurrences(of: "[[mirror-photo", with: "[ [mirror-photo")
    }

    private static let inlinePatterns: [(NSRegularExpression, String)] = [
        (#"`([^`]+)`"#, "$1"),
        (#"!?\[([^\]]+)\]\(\1\)"#, "$1"),
        (#"!?\[([^\]]+)\]\(([^)\s]+)\)"#, "$1 ($2)"),
        (#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#, "$1"),
        (#"(?<![\w*])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![\w*])"#, "$1"),
        (#"(?<!\w)__(?=\S)(.+?)(?<=\S)__(?!\w)"#, "$1"),
        (#"(?<!\w)_(?=\S)(.+?)(?<=\S)_(?!\w)"#, "$1"),
        (#"~~(?=\S)(.+?)(?<=\S)~~"#, "$1"),
    ].map { (entry: (String, String)) in (try! NSRegularExpression(pattern: entry.0), entry.1) }
}
