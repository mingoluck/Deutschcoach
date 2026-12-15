import Testing
@testable import Deutschcoach

struct WordAlignerNormalizationTests {
    @Test(arguments: [
        ("Apfel.", "apfel"),
        ("Kindern,", "kindern"),
        ("ICH", "ich"),
        ("Straße", "strasse"),
        ("geht's", "gehts"),
        ("E-Mail", "email"),
        ("Äpfel", "äpfel"),
        ("3", "drei"),
        ("23", "dreiundzwanzig"),
        ("?", ""),
    ])
    func normalize(input: String, expected: String) {
        #expect(WordAligner.normalize(input) == expected)
    }

    @Test func spelledNumberMatchesDigits() {
        #expect(WordAligner.normalize("drei") == WordAligner.normalize("3"))
        #expect(WordAligner.normalize("Dreiundzwanzig") == WordAligner.normalize("23"))
    }
}

struct WordAlignerClockTimeTests {
    @Test func clockTimesInDigitsMatchSpokenWords() {
        // The recognizer writes "8:00" for spoken "acht Uhr".
        #expect(WordAligner.align(sentence: "Wir essen um acht Uhr.", heard: "Wir essen um 8:00").allMatched)
        #expect(WordAligner.align(sentence: "Wir essen um acht Uhr.", heard: "wir essen um 8:00 Uhr").allMatched)
        #expect(WordAligner.align(sentence: "Der Zug kommt um acht Uhr fünfzehn.", heard: "der Zug kommt um 8.15").allMatched)
        #expect(WordAligner.words(in: "um 20:30.") == ["um", "zwanzig", "uhr", "dreissig"])
    }

    @Test func clockTimesInDigitsMatchColloquialReadings() {
        // The recognizer writes "2:30:30 Uhr" for spoken "halb drei".
        #expect(WordAligner.align(sentence: "Es ist halb drei.", heard: "Es ist 2:30:30 Uhr.").allMatched)
        #expect(WordAligner.align(sentence: "Es ist halb drei.", heard: "es ist 14:30").allMatched)
        #expect(WordAligner.align(sentence: "Es ist Viertel nach zwei.", heard: "Es ist 2:15 Uhr").allMatched)
        #expect(WordAligner.align(sentence: "Es ist Viertel vor drei.", heard: "Es ist 2:45").allMatched)
        #expect(WordAligner.align(sentence: "Es ist zehn vor drei.", heard: "Es ist 2:50").allMatched)
        #expect(WordAligner.align(sentence: "Es ist fünf vor halb drei.", heard: "Es ist 2:25").allMatched)
        #expect(WordAligner.align(sentence: "Es ist fünf nach halb eins.", heard: "Es ist 12:35").allMatched)
        #expect(WordAligner.align(sentence: "Wir essen um ein Uhr.", heard: "wir essen um 1:00 Uhr").allMatched)
        // The minutes may be counted in words.
        #expect(WordAligner.align(sentence: "Es ist fünf Minuten nach eins.", heard: "Es ist 1:05 Uhr.").allMatched)
        #expect(WordAligner.align(sentence: "Es ist zehn Minuten vor drei.", heard: "Es ist 2:50").allMatched)
        #expect(WordAligner.align(sentence: "Es ist fünf Minuten vor halb drei.", heard: "Es ist 2:25").allMatched)
        #expect(WordAligner.align(sentence: "Es ist eine Minute nach zwei.", heard: "Es ist 2:01").allMatched)
        #expect(!WordAligner.align(sentence: "Es ist fünf Minuten nach eins.", heard: "Es ist 5:20 Uhr.").allMatched)
        // A different time is still wrong.
        #expect(!WordAligner.align(sentence: "Es ist halb drei.", heard: "Es ist 3:30").allMatched)
        #expect(WordAligner.align(expected: "Es ist halb drei.", heard: "Es ist 2:30").allMatched)
    }

    @Test func otherNumbersAreUnchanged() {
        #expect(WordAligner.expandClockTime("8") == nil)
        #expect(WordAligner.expandClockTime("3.500") == nil)
        #expect(WordAligner.expandClockTime("25:00") == nil)
    }
}

struct WordAlignerAlignmentTests {
    let sentence = "Ich gebe den Kindern einen Apfel."

    @Test func exactMatchIgnoresCaseAndPunctuation() {
        let result = WordAligner.align(sentence: sentence, heard: "ich gebe den kindern einen apfel")
        #expect(result.allMatched)
        #expect(result.words.count == 6)
        #expect(result.extra.isEmpty)
    }

    @Test func substitution() {
        let result = WordAligner.align(sentence: sentence, heard: "Ich gebe den Kinder einen Apfel")
        #expect(result.words[3].status == .substituted(heard: "Kinder"))
        #expect(result.matchedCount == 5)
    }

    @Test func missingWord() {
        let result = WordAligner.align(sentence: sentence, heard: "Ich gebe Kindern einen Apfel")
        #expect(result.words[2] == .init(index: 2, text: "den", status: .missing))
        #expect(result.matchedCount == 5)
        #expect(result.extra.isEmpty)
    }

    @Test func extraWord() {
        let result = WordAligner.align(sentence: sentence, heard: "Ich gebe den Kindern heute einen Apfel")
        #expect(result.allMatched)
        #expect(result.extra == ["heute"])
    }

    @Test func nothingHeard() {
        let result = WordAligner.align(sentence: sentence, heard: "")
        #expect(result.words.allSatisfy { $0.status == .missing })
    }

    @Test func eszettAndNumbers() {
        let result = WordAligner.align(sentence: "Die Straße hat 3 Häuser.", heard: "die Strasse hat drei Häuser")
        #expect(result.allMatched)
    }

    @Test func indicesSkipPunctuationTokens() {
        // Token layout as produced by the LLM: punctuation is a separate token.
        let tokens = ["Ich", "gebe", "den", "Kindern", "einen", "Apfel", "."]
        let result = WordAligner.align(target: tokens, heard: "Ich gebe den Kindern einen Birne")
        #expect(result.words.map(\.index) == [0, 1, 2, 3, 4, 5])
        #expect(result.words[5].status == .substituted(heard: "Birne"))
    }
}

struct WordAlignerWordBoundaryTests {
    @Test func wordHeardSplit() {
        let result = WordAligner.align(sentence: "Herzlichen Glückwunsch zum Geburtstag!",
                                       heard: "Herz Lichen Glückwunsch zum Geburtstag.")
        #expect(result.allMatched)
        #expect(result.extra.isEmpty)
        #expect(result.words[0].status == .joined(heard: "Herz Lichen"))
        #expect(result.words[1].status == .match)
    }

    @Test func wordHeardSplitInThree() {
        let result = WordAligner.align(sentence: "Ich mache Hausaufgaben.", heard: "Ich mache Haus auf Gaben")
        #expect(result.allMatched)
        #expect(result.extra.isEmpty)
        #expect(result.words[2].status == .joined(heard: "Haus auf Gaben"))
    }

    @Test func wordsHeardJoined() {
        let result = WordAligner.align(sentence: "Ich bin zu Hause.", heard: "Ich bin zuhause")
        #expect(result.allMatched)
        #expect(result.extra.isEmpty)
        #expect(result.words.map(\.status) == [.match, .match, .joined(heard: nil), .joined(heard: "zuhause")])
    }

    @Test func splitNumberIsNormalizedAgain() {
        // "ein hundert" joins to "einhundert", which equals "hundert" (the ein is optional).
        #expect(WordAligner.align(sentence: "Das kostet hundert Euro.", heard: "Das kostet ein hundert Euro").allMatched)
        #expect(WordAligner.align(sentence: "Das kostet 23 Euro.", heard: "Das kostet drei und zwanzig Euro").allMatched)
    }

    @Test func joinMustBeExact() {
        // A wrong ending is still a mistake, however the word was split.
        let result = WordAligner.align(sentence: "Herzlichen Glückwunsch!", heard: "Herz Liche Glückwunsch")
        #expect(!result.allMatched || !result.extra.isEmpty)
        #expect(!WordAligner.align(sentence: "Ich bin zu Hause.", heard: "Ich bin zuhaus").allMatched)
    }

    @Test func separateWordsStillMatchOneByOne() {
        let result = WordAligner.align(sentence: "Ich bin zu Hause.", heard: "Ich bin zu Hause")
        #expect(result.words.allSatisfy { $0.status == .match })
    }

    @Test func namesDoNotJoin() {
        let result = WordAligner.align(target: ["Ich", "heiße", "José", "Ramón"], heard: "Ich heiße Jose Ramon",
                                       names: ["josé", "ramón"])
        #expect(result.allMatched)
        #expect(result.words[2].status == .name(heard: nil))
    }
}
