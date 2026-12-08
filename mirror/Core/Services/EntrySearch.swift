import Foundation
import NaturalLanguage

/// Archive-only search. Immutable values can be searched off the model context's actor.
/// Decrypted documents remain in memory; they must never be persisted or logged.
nonisolated struct EntrySearchDocument: Sendable {
    struct Passage: Sendable {
        enum Source: Sendable { case body, transcript(Int), translation(Int) }
        let text: String
        let source: Source
        let folded: String

        init(_ text: String, source: Source) {
            self.text = text
            self.source = source
            self.folded = EntrySearch.fold(text)
        }
    }

    let passages: [Passage]
    let tags: [String]
    let moods: [String]
    let createdAt: Date
    let hasPhoto: Bool
    let hasAudio: Bool
    let isPinned: Bool
    let isReadable: Bool
    var collectionID: UUID? = nil

    func resolvingCollection(_ known: Set<UUID>?) -> EntrySearchDocument {
        guard let known, let id = collectionID, !known.contains(id) else { return self }
        var copy = self
        copy.collectionID = nil
        return copy
    }
}

nonisolated struct EntrySearchQuery: Sendable {
    enum Condition: Sendable {
        case text(String), tag(String), mood(String)
        case after(Date), before(Date), photo, audio, pinned
    }
    struct Term: Sendable {
        let condition: Condition
        let excluded: Bool
        /// A word typed with no spaces in Japanese or Chinese, split into its words (folded):
        /// the entry matches the whole string, or every one of these anywhere in it
        /// (`EntrySearch.words(in:)`). Empty for every other term.
        var parts: [String] = []
    }
    enum Problem: Error, Sendable {
        case unfinishedQuote, missingValue, unknownFilter, invalidDate, invalidValue
    }
    let terms: [Term]
    let problem: Problem?
    var isEmpty: Bool { terms.isEmpty && problem == nil }
    /// True when the query searches for words (not only tag/mood/date/media filters).
    /// The words a reader or excerpt highlights: each text term, excluded ones left out.
    var textWords: [EntrySearch.Word] {
        terms.compactMap { term in
            guard !term.excluded, case .text(let value) = term.condition else { return nil }
            return EntrySearch.Word(phrase: value, parts: term.parts)
        }
    }
    var hasTextTerms: Bool {
        terms.contains { term in
            if !term.excluded, case .text = term.condition { return true }
            return false
        }
    }

    /// Quotes can follow a field name (tag:"work trip"). A backslash escapes a
    /// quote or backslash inside quotes. Operators are literal ASCII in all locales.
    static func parse(_ input: String, calendar: Calendar = .current) -> Self {
        var tokens: [(value: String, literal: Bool, excluded: Bool)] = []
        var token = ""
        var quoted = false
        var escaped = false
        var literal = false
        var excluded = false
        for character in input {
            if escaped { token.append(character); escaped = false; continue }
            if quoted && character == "\\" { escaped = true; continue }
            if character == "\"" {
                if !quoted && token.isEmpty { literal = true }
                quoted.toggle()
                continue
            }
            if character.isWhitespace && !quoted {
                if !token.isEmpty || literal || excluded { tokens.append((token, literal, excluded)) }
                token = ""; literal = false; excluded = false
            } else if character == "-", token.isEmpty, !quoted, !excluded, !literal {
                excluded = true
            } else { token.append(character) }
        }
        guard !quoted && !escaped else { return Self(terms: [], problem: .unfinishedQuote) }
        if !token.isEmpty || literal || excluded { tokens.append((token, literal, excluded)) }
        var terms: [Term] = []
        do {
            for token in tokens {
                var value = token.value
                let excluded = token.excluded
                guard !value.isEmpty else { throw Problem.missingValue }
                let condition: Condition
                if !token.literal, value.hasPrefix("#") {
                    value.removeFirst()
                    guard !value.isEmpty else { throw Problem.missingValue }
                    condition = .tag(EntrySearch.fold(value))
                } else if !token.literal, let colon = value.firstIndex(of: ":") {
                    let field = value[..<colon].lowercased()
                    value = String(value[value.index(after: colon)...])
                    guard !value.isEmpty else { throw Problem.missingValue }
                    switch field {
                    case "tag": condition = .tag(EntrySearch.fold(value))
                    case "mood": condition = .mood(EntrySearch.fold(value))
                    case "after", "before":
                        guard let day = parseDay(value, calendar: calendar) else { throw Problem.invalidDate }
                        if field == "after" {
                            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { throw Problem.invalidDate }
                            // A DST change can make the named day's first instant
                            // 01:00. Adding a day alone would then omit an hour.
                            condition = .after(calendar.startOfDay(for: next))
                        } else { condition = .before(day) }
                    case "has":
                        switch value.lowercased() {
                        case "photo": condition = .photo
                        case "audio": condition = .audio
                        default: throw Problem.invalidValue
                        }
                    case "is":
                        guard value.lowercased() == "pinned" else { throw Problem.invalidValue }
                        condition = .pinned
                    default: throw Problem.unknownFilter
                    }
                } else {
                    guard !value.isEmpty else { throw Problem.missingValue }
                    condition = .text(EntrySearch.fold(value))
                    // Quoted words stay exact; an excluded word leaves out the whole string only.
                    if !token.literal, !excluded {
                        terms.append(Term(condition: condition, excluded: excluded,
                                          parts: EntrySearch.words(in: value).map(EntrySearch.fold)))
                        continue
                    }
                }
                terms.append(Term(condition: condition, excluded: excluded))
            }
            return Self(terms: terms, problem: nil)
        } catch let problem as Problem { return Self(terms: [], problem: problem) }
        catch { return Self(terms: [], problem: .invalidValue) }
    }

    private static func parseDay(_ value: String, calendar: Calendar) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy({ $0.isASCII && $0.isNumber }) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        // Query syntax uses Gregorian dates, with the user's timezone (including DST).
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: day)),
              gregorian.component(.year, from: date) == year,
              gregorian.component(.month, from: date) == month,
              gregorian.component(.day, from: date) == day else { return nil }
        return gregorian.startOfDay(for: date)
    }
}

nonisolated enum EntrySearch {
    /// A search word and, for Japanese or Chinese typed without spaces, its words.
    struct Word: Hashable, Sendable {
        let phrase: String
        var parts: [String] = []
    }

    /// Japanese and Chinese are written without spaces, so 東京旅行 typed in one go used to
    /// find only those four characters together, never 東京への旅行. Such a word is split with
    /// NLTokenizer (東京|旅行). Single hiragana (の, を, た) and Chinese function characters
    /// (很, 的, 了 …) are left out: they are in almost every entry and would only highlight
    /// noise. Fewer than two words left means no split. Only text with kanji, kana or hanzi
    /// reaches the tokenizer; other languages keep spaces between words.
    static func words(in text: String) -> [String] {
        guard text.unicodeScalars.contains(where: isSpacelessScript) else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var seen = Set<String>()
        let words = tokenizer.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }.filter { word in
            if word.count == 1, word.unicodeScalars.allSatisfy({ (0x3040...0x309F).contains($0.value) }) || functionCharacters.contains(word) {
                return false
            }
            return seen.insert(word).inserted
        }
        return words.count > 1 ? words : []
    }

    private static let functionCharacters: Set<String> = ["很", "的", "了", "是", "在", "和", "也", "都", "就", "又", "还", "吗", "呢", "吧", "啊", "与", "及"]

    private static func isSpacelessScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F: return true
        default: return false
        }
    }

    /// What to highlight for each word in these texts: the whole phrase where it appears,
    /// otherwise its parts.
    /// Folds the texts only when a word has parts: every matching entry's excerpt calls this, so a
    /// search with no Japanese or Chinese word doesn't fold whole entries a second time.
    static func values(of words: [Word], in texts: [String]) -> [String] {
        guard words.contains(where: { !$0.parts.isEmpty }) else { return words.map(\.phrase) }
        let folded = texts.map(fold)
        return words.flatMap { word -> [String] in
            word.parts.isEmpty || folded.contains(where: { $0.contains(word.phrase) }) ? [word.phrase] : word.parts
        }
    }
    struct Results: Sendable {
        var ids: Set<UUID> = []
        var excerpts: [UUID: Excerpt] = [:]
        /// Best Match scores; only filled when the query has words to search for.
        var scores: [UUID: Int] = [:]
        /// When nothing matched both, how many entries match the search alone.
        /// Lets the empty state offer to drop the filters. Nil when not computed.
        var matchesWithoutFilters: Int?
    }

    /// `knownCollections`: an entry whose collection isn't known here (deleted on
    /// another device, entries' update not synced yet) counts as Unfiled rather
    /// than disappearing from every view.
    static func evaluate(_ documents: [(UUID, EntrySearchDocument)], query: EntrySearchQuery,
                         filters: EntryFilterCriteria = EntryFilterCriteria(), now: Date = Date(),
                         calendar: Calendar = .current, knownCollections: Set<UUID>? = nil) -> Results {
        var results = Results()
        let ranks = query.hasTextTerms
        for (id, original) in documents {
            guard !Task.isCancelled else { return Results() }
            let document = original.resolvingCollection(knownCollections)
            guard filters.matches(document, now: now, calendar: calendar), matches(document, query: query) else { continue }
            results.ids.insert(id)
            results.excerpts[id] = excerpt(document, query: query)
            if ranks { results.scores[id] = relevance(document, query: query) }
        }
        if results.ids.isEmpty, filters.isActive, !query.isEmpty, query.problem == nil {
            var count = 0
            for (_, document) in documents {
                guard !Task.isCancelled else { return Results() }
                if matches(document, query: query) { count += 1 }
            }
            results.matchesWithoutFilters = count
        }
        return results
    }

    /// Best Match: words in the entry's own text rank above voice transcripts,
    /// then English translations, then tag/mood-only matches. A match at the
    /// start of a word counts a little more than one inside a word. Callers
    /// break ties newest first. Deterministic; no model involved.
    static func relevance(_ document: EntrySearchDocument, query: EntrySearchQuery) -> Int {
        var score = 0
        for term in query.terms where !term.excluded {
            guard case .text(let value) = term.condition else { continue }
            var best = weight(of: value, in: document)
            // Found only as separate words: below the same place's whole-phrase match.
            if best == 0, !term.parts.isEmpty {
                let weights = term.parts.map { weight(of: $0, in: document, wordStart: false) }
                if let lowest = weights.min(), lowest > 0 { best = max(1, lowest - 2) }
            }
            score += best
        }
        return score
    }

    private static func weight(of value: String, in document: EntrySearchDocument, wordStart: Bool = true) -> Int {
        var best = 0
        for passage in document.passages {
            guard let range = passage.folded.range(of: value) else { continue }
            var weight: Int
            switch passage.source {
            case .body: weight = 6
            case .transcript: weight = 4
            case .translation: weight = 2
            }
            if wordStart, range.lowerBound == passage.folded.startIndex
                || !passage.folded[passage.folded.index(before: range.lowerBound)].isLetter {
                weight += 1
            }
            best = max(best, weight)
        }
        if best == 0, document.tags.contains(where: { $0.contains(value) }) || document.moods.contains(where: { $0.contains(value) }) {
            best = 1
        }
        return best
    }

    struct Excerpt: Sendable {
        let text: String
        let highlights: [NSRange]
        let source: EntrySearchDocument.Passage.Source
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func matches(_ document: EntrySearchDocument, query: EntrySearchQuery) -> Bool {
        guard query.problem == nil else { return false }
        guard !query.isEmpty else { return true }
        // Do not treat an unavailable key as an empty document satisfying exclusions.
        guard document.isReadable else { return false }
        return query.terms.allSatisfy { term in
            let found: Bool
            switch term.condition {
            case .text(let value):
                func has(_ value: String) -> Bool {
                    document.passages.contains { $0.folded.contains(value) }
                        || document.tags.contains { $0.contains(value) }
                        || document.moods.contains { $0.contains(value) }
                }
                found = has(value) || (!term.parts.isEmpty && term.parts.allSatisfy(has))
            case .tag(let value): found = document.tags.contains(value)
            case .mood(let value): found = document.moods.contains(value)
            case .after(let date): found = document.createdAt >= date
            case .before(let date): found = document.createdAt < date
            case .photo: found = document.hasPhoto
            case .audio: found = document.hasAudio
            case .pinned: found = document.isPinned
            }
            return term.excluded ? !found : found
        }
    }

    /// Ranges are calculated in the original text, so accents and surrogate pairs
    /// retain their original coordinates. Excerpts never show AI context labels.
    static func excerpt(_ document: EntrySearchDocument, query: EntrySearchQuery, radius: Int = 70) -> Excerpt? {
        let values = EntrySearch.values(of: query.textWords, in: document.passages.map(\.text))
        guard !values.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let locale = Locale(identifier: "en_US_POSIX")
        for passage in document.passages {
            guard let found = values.compactMap({ passage.text.range(of: $0, options: options, locale: locale) })
                .min(by: { $0.lowerBound < $1.lowerBound }),
                  let first = Range((passage.text as NSString).rangeOfComposedCharacterSequences(
                    for: NSRange(found, in: passage.text)), in: passage.text) else { continue }
            // Put the match near the beginning so a compact archive row does not
            // truncate the very word the user searched for.
            let start = passage.text.index(first.lowerBound, offsetBy: -min(radius, 20), limitedBy: passage.text.startIndex) ?? passage.text.startIndex
            let end = passage.text.index(first.upperBound, offsetBy: radius, limitedBy: passage.text.endIndex) ?? passage.text.endIndex
            let snippet = (start > passage.text.startIndex ? "…" : "")
                + String(passage.text[start..<end]) + (end < passage.text.endIndex ? "…" : "")
            var ranges: [NSRange] = []
            for value in values {
                var cursor = snippet.startIndex
                while cursor < snippet.endIndex,
                      let range = snippet.range(of: value, options: options, range: cursor..<snippet.endIndex, locale: locale) {
                    ranges.append((snippet as NSString).rangeOfComposedCharacterSequences(for: NSRange(range, in: snippet)))
                    cursor = range.upperBound
                }
            }
            return Excerpt(text: snippet, highlights: ranges, source: passage.source)
        }
        return nil
    }
}
