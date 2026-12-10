import Foundation

/// An edit draft keeps text, not photos: restoring it puts its text back over the entry's stored
/// photos. Its tokens were numbered for the photos in the editor, so after removing or adding a
/// photo, token 0 drew the photo that had been deleted (audit W6). The draft's tokens are
/// renumbered to the stored photos; a photo added in the edit has none, so its token goes, with
/// the inline styles after it moved back by its one character.
nonisolated enum EditDraftPhotos {
    static func mapped(text: String, inlineStyleData: Data?, current: [Data], stored: [Data])
        -> (text: String, inlineStyleData: Data?) {
        let tokens = allPhotoTokens(in: text)
        guard !tokens.isEmpty else { return (text, inlineStyleData) }
        var used = Set<Int>()
        var replacements: [(range: Range<String.Index>, with: String)] = []
        var removedPositions: [Int] = []   // in inline units (a photo counts as one character)
        var tokenExtra = 0
        for (range, index) in tokens {
            let start = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
            let tokenLength = text.utf16.distance(from: range.lowerBound, to: range.upperBound)
            let position = start - tokenExtra
            tokenExtra += tokenLength - 1
            let original: Int? = index < current.count
                ? stored.indices.first { !used.contains($0) && stored[$0] == current[index] }
                : nil
            if let original {
                used.insert(original)
                replacements.append((range, "[[mirror-photo-\(original)]]"))
            } else {
                replacements.append((range, ""))
                removedPositions.append(position)
            }
        }
        var result = text
        for replacement in replacements.reversed() { result.replaceSubrange(replacement.range, with: replacement.with) }

        guard !removedPositions.isEmpty, let data = inlineStyleData,
              var doc = try? JSONDecoder().decode(InlineStyleDocument.self, from: data) else {
            return (result, inlineStyleData)
        }
        for position in removedPositions.reversed() {
            doc.ranges = doc.ranges.compactMap { range in
                var r = range
                if r.location > position {
                    r.location -= 1
                } else if position < r.location + r.length {
                    r.length -= 1
                }
                return r.length > 0 ? r : nil
            }
        }
        return (result, doc.ranges.isEmpty ? nil : try? JSONEncoder().encode(doc))
    }
}
