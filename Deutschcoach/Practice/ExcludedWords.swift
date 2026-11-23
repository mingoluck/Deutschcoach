import Foundation

/// Which words of a sentence the user may exclude from checking, and how annotation tokens map
/// to the words of a reading (DESIGN.md §3.4).
nonisolated enum ExcludedWords {
    /// Content words; function words carry the case and agreement practice is about.
    static let excludablePartsOfSpeech: Set<String> = [
        PartOfSpeech.noun.rawValue, PartOfSpeech.propn.rawValue, PartOfSpeech.adj.rawValue,
        PartOfSpeech.adv.rawValue, PartOfSpeech.verb.rawValue,
    ]

    /// Whether the annotation token may be excluded: a content word that is not one of the
    /// sentence's entries (`entryTokens`, the cloze blanks), in any mode.
    static func canExclude(_ token: Int, in annotation: SentenceAnnotation, entryTokens: Set<Int>) -> Bool {
        guard annotation.words.indices.contains(token), !entryTokens.contains(token) else { return false }
        let word = annotation.words[token]
        return excludablePartsOfSpeech.contains(word.pos) && !WordAligner.normalize(word.form).isEmpty
    }

    /// Maps the words of `reading` (indices as in `WordAligner.align(expected:)`) to annotation
    /// tokens: the n-th occurrence of a normalized form in the reading stands for its n-th
    /// occurrence among the tokens. Words without such a token (e.g. a number written out in
    /// `spoken`) are left out.
    static func tokens(of reading: String, in annotation: SentenceAnnotation) -> [Int: Int] {
        var tokensByKey: [String: [Int]] = [:]
        for (index, word) in annotation.words.enumerated() {
            let key = WordAligner.normalize(word.form)
            if !key.isEmpty { tokensByKey[key, default: []].append(index) }
        }
        var seen: [String: Int] = [:]
        var result: [Int: Int] = [:]
        for (index, key) in WordAligner.words(in: reading).enumerated() {
            let occurrence = seen[key, default: 0]
            seen[key] = occurrence + 1
            if let tokens = tokensByKey[key], occurrence < tokens.count {
                result[index] = tokens[occurrence]
            }
        }
        return result
    }

    /// The words of `reading` that stand for the given annotation tokens.
    static func readingIndices(of tokens: Set<Int>, in reading: String, annotation: SentenceAnnotation) -> Set<Int> {
        guard !tokens.isEmpty else { return [] }
        return Set(self.tokens(of: reading, in: annotation).filter { tokens.contains($0.value) }.keys)
    }
}
