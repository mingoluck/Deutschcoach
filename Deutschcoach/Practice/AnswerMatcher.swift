import Foundation

/// Scores a spoken answer by exact match after normalization (DESIGN.md §3.4), the same rule in
/// all three modes.
nonisolated enum AnswerMatcher {
    struct Result: Sendable, Equatable {
        var outcome: PracticeOutcome
        var reason: NotAttemptedReason?
        /// The comparison shown on the answer; nil when nothing was heard or the user skipped.
        var alignment: Alignment?

        /// Indices of the words of the compared reading that did not match.
        var mismatched: [Int] {
            alignment?.words.filter { !$0.status.isAccepted }.map(\.index) ?? []
        }
    }

    /// `heard` is the final transcription, nil when skipped. `names` are the sentence's foreign
    /// names (`SentenceAnnotation.foreignNames`), which are not checked. With the sentence's
    /// `annotation`, compared words carry their annotation token, and the tokens in `excluded`
    /// (words the user excluded) are not checked.
    static func score(de: String, spoken: String?, heard: String?, skipped: Bool = false,
                      names: Set<String> = [], annotation: SentenceAnnotation? = nil,
                      excluded: Set<Int> = []) -> Result {
        if skipped { return Result(outcome: .notAttempted, reason: .skipped) }
        guard let heard, hasSpeech(heard) else { return Result(outcome: .notAttempted, reason: .noSpeech) }

        // The answer may match the reading in words (`spoken`) or the written form with digits
        // (`de`); digits are expanded the same way on both sides.
        let readings = [spoken, de].compactMap { $0 }
        let alignments = readings.map {
            align($0, heard: heard, names: names, annotation: annotation, excluded: excluded)
        }
        if let exact = alignments.first(where: isExact) {
            return Result(outcome: .pass, alignment: exact)
        }
        let best = alignments.min { errors($0) < errors($1) }
        return Result(outcome: .fail, alignment: best)
    }

    /// Scores a recognized answer, choosing among the recognizer's alternatives (DESIGN.md
    /// §3.4). `transcript` is nil when skipped. "No speech" is judged on the first choice.
    static func score(de: String, spoken: String?, transcript: Transcript?, skipped: Bool = false,
                      names: Set<String> = [], annotation: SentenceAnnotation? = nil,
                      excluded: Set<Int> = []) -> ScoredAnswer {
        guard !skipped, let transcript, hasSpeech(transcript.text) else {
            let heard = skipped ? nil : transcript?.text
            return ScoredAnswer(heard: heard, result: score(de: de, spoken: spoken, heard: heard, skipped: skipped,
                                                            names: names, annotation: annotation, excluded: excluded))
        }
        let heard = choose(transcript.segments, de: de, spoken: spoken, names: names,
                           annotation: annotation, excluded: excluded) ?? transcript.text
        return ScoredAnswer(heard: heard, top: heard == transcript.text ? nil : transcript.text,
                            result: score(de: de, spoken: spoken, heard: heard, names: names,
                                          annotation: annotation, excluded: excluded))
    }

    /// The transcript to score, built from the segments' alternatives: segment by segment, in
    /// order, each takes the alternative with the fewest differences against the better reading,
    /// given the earlier segments as chosen and the later ones at their first alternative; ties
    /// keep the higher-ranked one. Nil when there are no segments.
    static func choose(_ segments: [[String]], de: String, spoken: String?, names: Set<String> = [],
                       annotation: SentenceAnnotation? = nil, excluded: Set<Int> = []) -> String? {
        guard !segments.isEmpty else { return nil }
        let readings = [spoken, de].compactMap { $0 }
        let unchecked = readings.map { unchecked(excluded, in: $0, annotation: annotation) }
        func differences(_ pieces: [String]) -> Int {
            let heard = pieces.joined()
            return zip(readings, unchecked).map {
                errors(WordAligner.align(expected: $0, heard: heard, names: names, unchecked: $1))
            }.min() ?? 0
        }
        var chosen = segments.map { $0.first ?? "" }
        for k in segments.indices where segments[k].count > 1 {
            var best = (index: 0, differences: Int.max)
            for (index, alternative) in segments[k].enumerated() {
                var trial = chosen
                trial[k] = alternative
                let count = differences(trial)
                if count < best.differences { best = (index, count) }
            }
            chosen[k] = segments[k][best.index]
        }
        return chosen.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Aligns one reading; words carry their annotation token when the annotation is known.
    private static func align(_ reading: String, heard: String, names: Set<String>,
                              annotation: SentenceAnnotation?, excluded: Set<Int>) -> Alignment {
        var alignment = WordAligner.align(expected: reading, heard: heard, names: names,
                                          unchecked: unchecked(excluded, in: reading, annotation: annotation))
        if let annotation {
            let tokens = ExcludedWords.tokens(of: reading, in: annotation)
            for offset in alignment.words.indices {
                alignment.words[offset].token = tokens[alignment.words[offset].index]
            }
        }
        return alignment
    }

    private static func unchecked(_ excluded: Set<Int>, in reading: String, annotation: SentenceAnnotation?) -> Set<Int> {
        guard let annotation else { return [] }
        return ExcludedWords.readingIndices(of: excluded, in: reading, annotation: annotation)
    }

    static func hasSpeech(_ heard: String) -> Bool {
        !WordAligner.words(in: heard).isEmpty
    }

    static func isExact(_ alignment: Alignment) -> Bool {
        alignment.allMatched && alignment.extra.isEmpty
    }

    private static func errors(_ alignment: Alignment) -> Int {
        alignment.words.count - alignment.matchedCount + alignment.extra.count
    }
}

/// An answer and its score, as shown on the result step and in the history.
nonisolated struct ScoredAnswer: Sendable, Equatable {
    /// The scored transcript (chosen among the alternatives).
    var heard: String?
    /// The recognizer's first choice, when it differs from `heard`.
    var top: String? = nil
    var result: AnswerMatcher.Result
}
