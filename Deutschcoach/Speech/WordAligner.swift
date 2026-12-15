import Foundation

/// Word-level alignment of a recognized utterance against a target sentence (DESIGN.md §3.4).
nonisolated struct Alignment: Sendable, Equatable {
    enum Status: Sendable, Equatable {
        case match
        /// The word was read as something else.
        case substituted(heard: String)
        /// The word was not heard at all.
        case missing
        /// A foreign name, which is not checked (DESIGN.md §3.4). The last word of a run of
        /// names carries what was heard in place of the whole run; the others carry nil.
        case name(heard: String?)
        /// A word the user excluded from checking (DESIGN.md §3.4), aligned like a foreign name.
        case excluded(heard: String?)
        /// The word was heard with other word boundaries (DESIGN.md §3.4): split into several
        /// heard words ("Herz Lichen"), or joined with its neighbors into one ("zuhause"). The
        /// last word of a joined run carries what was heard; the others carry nil.
        case joined(heard: String?)

        /// Whether the word counts as correct.
        var isAccepted: Bool {
            switch self {
            case .match, .name, .excluded, .joined: true
            case .substituted, .missing: false
            }
        }
    }

    struct Word: Sendable, Equatable {
        /// Index into the target token array (the LLM `words` index in later milestones).
        var index: Int
        var text: String
        var status: Status
        /// The annotation token this word stands for, when it has one (set by `AnswerMatcher`).
        var token: Int? = nil
    }

    /// One entry per target token that contains a word; punctuation tokens are skipped.
    var words: [Word]
    /// Heard words that do not correspond to any target word.
    var extra: [String]

    /// Whether every word is correct (foreign names count as correct).
    var allMatched: Bool { words.allSatisfy(\.status.isAccepted) }
    var matchedCount: Int { words.filter(\.status.isAccepted).count }
}

nonisolated enum WordAligner {
    // MARK: - Normalization

    /// Normalizes a single token: lowercase, ß → ss, punctuation removed, digits spelled out in
    /// German (`3` → `drei`). Returns an empty string for tokens without letters or digits.
    static func normalize(_ token: String) -> String {
        let lowered = token.lowercased(with: german).replacingOccurrences(of: "ß", with: "ss")
        let kept = String(lowered.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        if !kept.isEmpty, kept.allSatisfy(\.isASCIIDigit), let number = Int(kept) {
            // A lone 1 stands for any form of "ein" (1 km = einen Kilometer); see `matches`.
            return number == 1 && kept == "1" ? digitOne : spellOut(number)
        }
        return unitWords[kept] ?? canonicalNumber(kept)
    }

    /// A number may be said in more than one way; the key is one of them. "hundert" and
    /// "tausend" may be said with or without a leading "ein" (101 = einhunderteins or
    /// hunderteins), and 1100 to 1999 also as hundreds (1980 = neunzehnhundertachtzig =
    /// tausendneunhundertachtzig); the key drops the "ein" and uses "tausend".
    private static func canonicalNumber(_ key: String) -> String {
        var key = key
        for (teen, hundreds) in teenHundreds where key.hasPrefix(teen + "hundert") {
            key = "tausend" + hundreds + key.dropFirst(teen.count)
            break
        }
        key = key.replacingOccurrences(of: "tausendeinhundert", with: "tausendhundert")
        if key.hasPrefix("einhundert") || key.hasPrefix("eintausend") { key.removeFirst(3) }
        return key
    }

    /// The first word of 1100 to 1999 said as hundreds, and the hundreds digit after "tausend".
    private static let teenHundreds: [(String, String)] = [
        ("elf", "ein"), ("zwölf", "zwei"), ("dreizehn", "drei"), ("vierzehn", "vier"), ("fünfzehn", "fünf"),
        ("sechzehn", "sechs"), ("siebzehn", "sieben"), ("achtzehn", "acht"), ("neunzehn", "neun"),
    ]

    /// Key of the digit 1 written by the recognizer. It is not a German word, and normalizing it
    /// again leaves it unchanged.
    static let digitOne = "einziffer"
    /// The forms the digit 1 can stand for.
    private static let einForms: Set = ["ein", "eine", "einen", "einem", "einer", "eines", "eins"]

    /// Unit abbreviations the recognizer writes, and the word said (keys, lower case).
    /// "Kilogramm" and "Kilo" are the same word for matching.
    static let unitWords: [String: String] = [
        "km": "kilometer", "m": "meter", "cm": "zentimeter", "m²": "quadratmeter", "qm": "quadratmeter",
        "kg": "kilo", "kilogramm": "kilo", "g": "gramm", "l": "liter",
    ]

    /// Whether a target key and a heard key are the same word. Only the digit 1 is lenient:
    /// the word "eine" said for "einen" is still a mismatch.
    static func matches(_ target: String, _ heard: String) -> Bool {
        if target == heard { return true }
        if heard == digitOne { return einForms.contains(target) }
        if target == digitOne { return einForms.contains(heard) }
        return false
    }

    /// Splits free text (a transcription) into normalized words.
    static func words(in text: String) -> [String] {
        heardTokens(text).map(\.key)
    }

    /// The recognizer writes clock times in digits ("8:00", "8.15 Uhr", sometimes with seconds:
    /// "2:30:30") although the learner says them in words: "8:00" → "acht" "uhr",
    /// "8:15" → "acht" "uhr" "fünfzehn". Seconds are not said and are dropped.
    static func expandClockTime(_ token: String) -> [String]? {
        clockTime(token).map { formalReading(hour: $0.hour, minute: $0.minute) }
    }

    private static func clockTime(_ token: String) -> (hour: Int, minute: Int)? {
        let core = token.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: ":.")))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let match = core.wholeMatch(of: /(\d{1,2})(?::(\d{2})(?::\d{2})?|\.(\d{2}))/),
              let hour = Int(match.1), let minute = Int(match.2 ?? match.3 ?? ""), hour <= 24, minute < 60
        else { return nil }
        return (hour, minute)
    }

    /// "acht uhr fünfzehn"; one o'clock is "ein uhr".
    private static func formalReading(hour: Int, minute: Int) -> [String] {
        [hour == 1 ? "ein" : spellOut(hour), "uhr"] + (minute == 0 ? [] : [spellOut(minute)])
    }

    /// Every way a clock time may be said: the formal reading first, then the colloquial ones on
    /// the 12-hour clock (2:30 and 14:30 = halb drei, 2:15 = viertel nach zwei, 2:45 = viertel
    /// vor drei = dreiviertel drei, 2:10 = zehn nach zwei = zehn Minuten nach zwei, 2:25 = fünf
    /// vor halb drei, …).
    static func clockReadings(_ token: String) -> [[String]]? {
        guard let (hour, minute) = clockTime(token) else { return nil }
        func twelve(_ h: Int) -> String { spellOut(h % 12 == 0 ? 12 : h % 12) }
        let current = twelve(hour), next = twelve(hour + 1)
        var readings = [formalReading(hour: hour, minute: minute)]
        switch minute {
        case 0: readings.append([current])
        case 1...20: readings.append([spellOut(minute), "nach", current])
        case 21...29: readings.append([spellOut(30 - minute), "vor", "halb", next])
        case 30: readings.append(["halb", next])
        case 31...39: readings.append([spellOut(minute - 30), "nach", "halb", next])
        default: readings.append([spellOut(60 - minute), "vor", next])
        }
        // "fünf nach eins" may also be said "fünf Minuten nach eins" ("eine Minute vor drei").
        if let counted = readings.last, counted.count >= 3, ["nach", "vor"].contains(counted[1]) {
            let minutes = counted[0] == spellOut(1) ? ["eine", "minute"] : [counted[0], "minuten"]
            readings.append(minutes + counted.dropFirst())
        }
        if minute == 15 { readings.append(["viertel", "nach", current]) }
        if minute == 45 { readings += [["viertel", "vor", next], ["dreiviertel", next]] }
        return readings
    }

    /// Symbols the recognizer writes for words the learner says (`20 €` for "zwanzig Euro").
    /// They become separate words before tokenizing, on both sides of a comparison.
    static let symbolWords: [(symbol: String, word: String)] = [
        ("€", "Euro"), ("$", "Dollar"), ("£", "Pfund"), ("%", "Prozent"), ("°", "Grad"), ("&", "und"),
    ]

    private static func expandSymbols(_ text: String) -> String {
        // Prices: "2,80 €" / "2,80 Euro" are said "zwei Euro achtzig"; "5,00 €" is "fünf Euro".
        var text = text.replacing(/(\d+),(\d{2})\s*(€|Euro\b)/) { match in
            match.2 == "00" ? "\(match.1) Euro" : "\(match.1) Euro \(match.2)"
        }
        for (symbol, word) in symbolWords where text.contains(symbol) {
            text = text.replacingOccurrences(of: symbol, with: " \(word) ")
        }
        return text
    }

    /// Heard tokens with their original spelling (for display) and normalized key. A clock time
    /// becomes its formal reading.
    private static func heardTokens(_ text: String) -> [(text: String, key: String)] {
        heardVariants(text, limit: 1)[0]
    }

    /// The heard tokens once for each combination of the ways its clock times may be said (at most
    /// `limit` variants), the formal readings first.
    private static func heardVariants(_ text: String, limit: Int = 64) -> [[(text: String, key: String)]] {
        var variants: [[(text: String, key: String)]] = [[]]
        var afterClockTime = false
        for raw in expandSymbols(text).split(whereSeparator: \.isWhitespace).map(String.init) {
            if let readings = clockReadings(raw) {
                // A following "Uhr" ("8:00 Uhr") is already part of the reading.
                variants = variants.flatMap { variant in
                    readings.map { variant + $0.map { (text: raw, key: $0) } }
                }
                variants = Array(variants.prefix(limit))
                afterClockTime = true
                continue
            }
            let key = normalize(raw)
            if key == "uhr", afterClockTime { afterClockTime = false; continue }
            if !key.isEmpty {
                variants = variants.map { $0 + [(raw, key)] }
                afterClockTime = false
            }
        }
        return variants
    }

    // MARK: - Alignment

    /// Aligns `heard` against target tokens. Tokens that normalize to nothing (punctuation) are
    /// not part of the result. Target words whose key is in `names` are foreign names: a run of
    /// them matches any 1 to 2×(run length) heard words (DESIGN.md §3.4), except words of the
    /// sentence itself, which keeps a run from taking over a neighbor's word. Target words whose
    /// index is in `unchecked` (words the user excluded) are aligned the same way and join a run
    /// with adjacent names.
    /// A clock time in `heard` may be said in several ways (`clockReadings`); the reading that
    /// fits the target best is used.
    static func align(target tokens: [String], heard: String, names: Set<String> = [],
                      unchecked: Set<Int> = []) -> Alignment {
        let target: [(index: Int, text: String, key: String)] = tokens.enumerated().compactMap { index, token in
            let key = normalize(token)
            return key.isEmpty ? nil : (index, token, key)
        }
        var best: (alignment: Alignment, cost: Int)?
        for variant in heardVariants(heard) {
            let result = align(target: target, heardTokens: variant, names: names, unchecked: unchecked)
            if best == nil || result.cost < best!.cost { best = result }
        }
        return best!.alignment
    }

    private static func align(target: [(index: Int, text: String, key: String)],
                              heardTokens: [(text: String, key: String)], names: Set<String>,
                              unchecked: Set<Int>) -> (alignment: Alignment, cost: Int) {

        // Alignment units: a single word, or a run of consecutive foreign names / excluded words.
        func isUnchecked(_ t: Int) -> Bool { names.contains(target[t].key) || unchecked.contains(target[t].index) }
        var units: [(range: Range<Int>, isName: Bool)] = []
        var start = 0
        while start < target.count {
            var end = start + 1
            let isName = isUnchecked(start)
            if isName {
                while end < target.count, isUnchecked(end) { end += 1 }
            }
            units.append((start..<end, isName))
            start = end
        }

        let n = units.count, m = heardTokens.count
        let sentenceWords = Set(target.indices.filter { !isUnchecked($0) }.map { target[$0].key })
        // Heard words a run of names may stand for.
        func nameLengths(_ u: Int, from j: Int) -> Range<Int> {
            var longest = 0
            while longest < min(2 * units[u].range.count, m - j),
                  !sentenceWords.contains(heardTokens[j + longest].key) { longest += 1 }
            return 1..<longest + 1
        }
        // One target word heard as k > 1 adjacent words ("Herzlichen" as "Herz Lichen").
        func splitLengths(_ u: Int, from j: Int) -> [Int] {
            guard m - j >= 2 else { return [] }
            let key = target[units[u].range.lowerBound].key
            return (2...min(maxJoin, m - j)).filter { k in
                matches(key, normalize(heardTokens[j..<j + k].map(\.key).joined()))
            }
        }
        // k > 1 adjacent target words heard as one word ("zu Hause" as "zuhause").
        func joinLengths(_ u: Int, from j: Int) -> [Int] {
            var lengths: [Int] = []
            var joined = target[units[u].range.lowerBound].key
            var k = 1
            while k < maxJoin, u + k < n, !units[u + k].isName {
                joined += target[units[u + k].range.lowerBound].key
                k += 1
                if matches(normalize(joined), heardTokens[j].key) { lengths.append(k) }
            }
            return lengths
        }
        // cost[u][j] = edit distance between units[u...] and heard[j...]; a missing unit costs
        // one per word.
        var cost = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for u in stride(from: n, through: 0, by: -1) {
            for j in stride(from: m, through: 0, by: -1) {
                if u == n { cost[u][j] = m - j; continue }
                let missing = cost[u + 1][j] + units[u].range.count
                if j == m { cost[u][j] = missing; continue }
                var best = min(missing, cost[u][j + 1] + 1)  // unit missing / extra heard word
                if units[u].isName {
                    for k in nameLengths(u, from: j) { best = min(best, cost[u + 1][j + k]) }
                } else {
                    let same = matches(target[units[u].range.lowerBound].key, heardTokens[j].key)
                    best = min(best, cost[u + 1][j + 1] + (same ? 0 : 1))  // match / substitution
                    for k in splitLengths(u, from: j) { best = min(best, cost[u + 1][j + k]) }
                    for k in joinLengths(u, from: j) { best = min(best, cost[u + k][j + 1]) }
                }
                cost[u][j] = best
            }
        }

        var words: [Alignment.Word] = []
        var extra: [String] = []
        var u = 0, j = 0
        traceback: while u < n || j < m {
            if u < n, j < m {
                let range = units[u].range
                if units[u].isName {
                    for k in nameLengths(u, from: j) where cost[u][j] == cost[u + 1][j + k] {
                        let said = heardTokens[j..<j + k]
                        let exact = said.map(\.key) == target[range].map(\.key)
                        let heardText = said.map(\.text).joined(separator: " ")
                        for t in range {
                            let shown = t == range.upperBound - 1 ? heardText : nil
                            let status: Alignment.Status = exact ? .match
                                : unchecked.contains(target[t].index) ? .excluded(heard: shown) : .name(heard: shown)
                            words.append(.init(index: target[t].index, text: target[t].text, status: status))
                        }
                        u += 1; j += k
                        continue traceback
                    }
                } else {
                    let word = target[range.lowerBound]
                    let same = matches(word.key, heardTokens[j].key)
                    if cost[u][j] == cost[u + 1][j + 1] + (same ? 0 : 1) {
                        let status: Alignment.Status = same ? .match : .substituted(heard: heardTokens[j].text)
                        words.append(.init(index: word.index, text: word.text, status: status))
                        u += 1; j += 1
                        continue
                    }
                    for k in splitLengths(u, from: j) where cost[u][j] == cost[u + 1][j + k] {
                        let heardText = heardTokens[j..<j + k].map(\.text).joined(separator: " ")
                        words.append(.init(index: word.index, text: word.text, status: .joined(heard: heardText)))
                        u += 1; j += k
                        continue traceback
                    }
                    for k in joinLengths(u, from: j) where cost[u][j] == cost[u + k][j + 1] {
                        for offset in 0..<k {
                            let t = target[units[u + offset].range.lowerBound]
                            let shown = offset == k - 1 ? heardTokens[j].text : nil
                            words.append(.init(index: t.index, text: t.text, status: .joined(heard: shown)))
                        }
                        u += k; j += 1
                        continue traceback
                    }
                }
            }
            if u < n, cost[u][j] == cost[u + 1][j] + units[u].range.count {
                for t in units[u].range {
                    words.append(.init(index: target[t].index, text: target[t].text, status: .missing))
                }
                u += 1
            } else {
                extra.append(heardTokens[j].text)
                j += 1
            }
        }
        return (Alignment(words: words, extra: extra), cost[0][0])
    }

    /// Aligns two texts that are tokenized the same way, digits and clock times included, so that
    /// `um 15.30 Uhr` in a sentence matches `um 15:30 Uhr` or `um fünfzehn Uhr dreißig` heard
    /// (DESIGN.md §3.4). Word indices refer to the expanded words of `expected`.
    static func align(expected: String, heard: String, names: Set<String> = [],
                      unchecked: Set<Int> = []) -> Alignment {
        let expectedWords = heardTokens(expected)
        var alignment = align(target: expectedWords.map(\.key), heard: heard, names: names, unchecked: unchecked)
        // Show the words as written in `expected` (an expanded number shows its spelled-out word).
        for offset in alignment.words.indices {
            let word = alignment.words[offset]
            let original = expectedWords[word.index]
            if expandClockTime(original.text) == nil && !original.text.contains(where: \.isNumber) {
                alignment.words[offset].text = original.text
            }
        }
        return alignment
    }

    /// Convenience for a plain sentence: tokens are split on whitespace.
    static func align(sentence: String, heard: String) -> Alignment {
        align(target: sentence.split(whereSeparator: \.isWhitespace).map(String.init), heard: heard)
    }

    // MARK: - Private

    /// The most words that one word may be heard as, or joined from (DESIGN.md §3.4).
    private static let maxJoin = 3

    private static let german = Locale(identifier: "de_DE")

    private static func spellOut(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = german
        formatter.numberStyle = .spellOut
        let spelled = formatter.string(from: NSNumber(value: number)) ?? String(number)
        // Spelled-out numbers may contain soft hyphens or spaces; compare letters only.
        return canonicalNumber(normalizeLetters(spelled))
    }

    private static func normalizeLetters(_ text: String) -> String {
        let lowered = text.lowercased(with: german).replacingOccurrences(of: "ß", with: "ss")
        return String(lowered.unicodeScalars.filter { CharacterSet.letters.contains($0) }.map(Character.init))
    }
}

private extension Character {
    nonisolated var isASCIIDigit: Bool { isASCII && isNumber }
}
