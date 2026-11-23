import Foundation
import GRDB
import Testing
@testable import Deutschcoach

/// A settable clock for stores under test.
final class TestClock: @unchecked Sendable {
    var seconds: Double
    init(_ seconds: Double = 0) { self.seconds = seconds }
    var date: Date { Date(timeIntervalSince1970: seconds) }
}

/// Deterministic random source for tests.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Mastery rules (DESIGN.md §3.5)

struct MasteryRulesTests {
    @Test func newSentenceStartsAtTwoPassUpFailDown() {
        #expect(MasteryRules.level(after: []) == 2)
        #expect(MasteryRules.level(after: [.pass]) == 3)
        #expect(MasteryRules.level(after: [.pass, .pass, .fail]) == 3)
        #expect(MasteryRules.level(after: [.pass, .notAttempted, .pass]) == 4)
    }

    @Test func levelsStayWithinOneToSeven() {
        #expect(MasteryRules.level(after: [.fail, .fail, .fail]) == 1)
        #expect(MasteryRules.level(after: Array(repeating: .pass, count: 9)) == 7)
    }

    @Test func modeByLevel() {
        #expect([1, 2].map(MasteryRules.mode(level:)) == [.shadow, .shadow])
        #expect([3, 4].map(MasteryRules.mode(level:)) == [.cloze, .cloze])
        #expect([5, 6, 7].map(MasteryRules.mode(level:)) == [.recall, .recall, .recall])
        // One passed shadowing takes a new sentence to cloze; a failed cloze goes back (§3.5).
        #expect(MasteryRules.mode(level: MasteryRules.level(after: [.pass])) == .cloze)
        #expect(MasteryRules.mode(level: MasteryRules.level(after: [.pass, .fail])) == .shadow)
        #expect(MasteryRules.mode(level: MasteryRules.level(after: [.pass, .pass, .pass, .fail])) == .cloze)
    }
}

// MARK: - Scoring (DESIGN.md §3.4)

struct AnswerMatcherTests {
    private func score(_ de: String, spoken: String? = nil, _ heard: String?, skipped: Bool = false) -> AnswerMatcher.Result {
        AnswerMatcher.score(de: de, spoken: spoken, heard: heard, skipped: skipped)
    }

    @Test func caseAndPunctuationDoNotMatter() {
        #expect(score("Das Auto ist rot.", "das auto ist rot").outcome == .pass)
        #expect(score("Rauchen Sie? – Manchmal.", "Rauchen Sie manchmal").outcome == .pass)
        #expect(score("Er ist groß.", "Er ist gross").outcome == .pass)
    }

    @Test func anyDifferenceFails() {
        let wrong = score("Das Auto ist rot.", "Das Auto ist rat")
        #expect(wrong.outcome == .fail)
        #expect(wrong.mismatched == [3])

        let extra = score("Das Auto ist rot.", "Das Auto ist sehr rot")
        #expect(extra.outcome == .fail)
        #expect(extra.alignment?.extra == ["sehr"])
        #expect(extra.mismatched.isEmpty)

        let missing = score("Das Auto ist rot.", "Das Auto rot")
        #expect(missing.outcome == .fail)
        #expect(missing.mismatched == [2])
    }

    @Test func digitsMatchWordsAndDigits() {
        let de = "Wir fahren um 12 Uhr ab."
        let spoken = "Wir fahren um zwölf Uhr ab."
        #expect(score(de, spoken: spoken, "Wir fahren um zwölf Uhr ab").outcome == .pass)
        #expect(score(de, spoken: spoken, "Wir fahren um 12 Uhr ab").outcome == .pass)
        #expect(score(de, spoken: spoken, "Wir fahren um 12:00 Uhr ab").outcome == .pass)
        #expect(score(de, spoken: spoken, "Wir fahren um elf Uhr ab").outcome == .fail)
    }

    @Test func currencyAndUnitSymbolsAreWords() {
        let de = "Das kostet 20 Euro."
        let spoken = "Das kostet zwanzig Euro."
        #expect(score(de, spoken: spoken, "Das kostet 20 €.").outcome == .pass)
        #expect(score(de, spoken: spoken, "Das kostet 20€").outcome == .pass)
        #expect(score(de, spoken: spoken, "Das kostet zwanzig Euro").outcome == .pass)
        #expect(score(de, spoken: spoken, "Das kostet 20 $").outcome == .fail)
        #expect(score("Es sind 30 Prozent.", spoken: "Es sind dreißig Prozent.", "Es sind 30 %").outcome == .pass)
        #expect(score("Heute sind es 25 Grad.", spoken: "Heute sind es fünfundzwanzig Grad.", "Heute sind es 25°").outcome == .pass)
    }

    @Test func pricesWithCents() {
        let de = "Das macht zusammen 2 Euro 80."
        let spoken = "Das macht zusammen zwei Euro achtzig."
        #expect(score(de, spoken: spoken, "Das macht zusammen 2,80 €").outcome == .pass)
        #expect(score(de, spoken: spoken, "Das macht zusammen 2,80 Euro").outcome == .pass)
        #expect(score(de, spoken: spoken, "Das macht zusammen zwei Euro achtzig").outcome == .pass)
        #expect(score(de, spoken: spoken, "Das macht zusammen 2,90 €").outcome == .fail)
        #expect(score("Das kostet 5 Euro.", spoken: "Das kostet fünf Euro.", "Das kostet 5,00 €").outcome == .pass)
    }

    @Test func unitsAndTheDigitOne() {
        let de = "Ich schwimme jeden Tag einen Kilometer."
        #expect(score(de, "Ich schwimme jeden Tag 1 km").outcome == .pass)
        #expect(score(de, "Ich schwimme jeden Tag einen Kilometer").outcome == .pass)
        // Only the digit is lenient: a wrong article said as a word still fails.
        #expect(score(de, "Ich schwimme jeden Tag eine Kilometer").outcome == .fail)
        #expect(score("Ich brauche ein Kilo Kartoffeln.", "Ich brauche 1 kg Kartoffeln").outcome == .pass)
        #expect(score("Ich möchte zweihundert Gramm Käse.", "Ich möchte 200 g Käse").outcome == .pass)
        // "ein" before hundert / tausend is optional.
        #expect(score("Ich wohne in Zimmer hunderteins.", "Ich wohne in Zimmer 101.").outcome == .pass)
        #expect(score("Ich wohne in Zimmer einhunderteins.", "Ich wohne in Zimmer hunderteins").outcome == .pass)
        #expect(score("Das kostet tausendeinhundert Euro.", "Das kostet 1100 €").outcome == .pass)
        #expect(score("Das kostet tausendhundert Euro.", "Das kostet eintausendeinhundert Euro").outcome == .pass)
        #expect(score("Das kostet zweitausendhundert Euro.", "Das kostet 2100 €").outcome == .pass)
        #expect(score("Ich wohne in Zimmer hunderteins.", "Ich wohne in Zimmer 102").outcome == .fail)
        // Years from 1100 to 1999 said as hundreds.
        #expect(score("Ich bin neunzehnhundertneunundneunzig geboren.", "Ich bin 1999 geboren").outcome == .pass)
        #expect(score("Wir haben 1980 geheiratet.", spoken: "Wir haben neunzehnhundertachtzig geheiratet.",
                      "Wir haben tausendneunhundertachtzig geheiratet").outcome == .pass)
        #expect(score("Das kostet elfhundert Euro.", "Das kostet 1100 €").outcome == .pass)
        #expect(score("Ich bin neunzehnhundertneunundneunzig geboren.", "Ich bin 1899 geboren").outcome == .fail)
        #expect(score("Ich trinke jeden Tag zwei Liter Wasser.", "Ich trinke jeden Tag 2 l Wasser").outcome == .pass)
        #expect(score("Der Tisch ist zwei Meter lang.", "Der Tisch ist 2 m lang").outcome == .pass)
        #expect(score("Ich brauche ein Kilogramm Mehl.", "Ich brauche ein Kilo Mehl").outcome == .pass)
        #expect(score("Das kostet elf Euro.", "Das kostet 11 Euro").outcome == .pass)
    }

    @Test func clockTimesAndDecimals() {
        let time = "Das Spiel beginnt um 15.30 Uhr."
        let timeSpoken = "Das Spiel beginnt um fünfzehn Uhr dreißig."
        #expect(score(time, spoken: timeSpoken, "Das Spiel beginnt um 15:30 Uhr").outcome == .pass)
        #expect(score(time, spoken: timeSpoken, "das Spiel beginnt um fünfzehn Uhr dreißig").outcome == .pass)

        let height = "Er ist 1,80 Meter groß."
        let heightSpoken = "Er ist eins achtzig groß."
        #expect(score(height, spoken: heightSpoken, "Er ist 1,80 Meter groß").outcome == .pass)
        #expect(score(height, spoken: heightSpoken, "Er ist eins achtzig groß").outcome == .pass)
    }

    @Test func skippedAndNoSpeechAreNotAttempted() {
        #expect(score("Das Auto ist rot.", nil, skipped: true) == .init(outcome: .notAttempted, reason: .skipped))
        #expect(score("Das Auto ist rot.", nil) == .init(outcome: .notAttempted, reason: .noSpeech))
        #expect(score("Das Auto ist rot.", " . ") == .init(outcome: .notAttempted, reason: .noSpeech))
    }

    @Test func failureShowsTheCloserReading() {
        let result = score("Wir fahren um 12 Uhr ab.", spoken: "Wir fahren um zwölf Uhr ab.", "Wir fahren um zwölf Uhr los")
        #expect(result.outcome == .fail)
        #expect(result.alignment?.words.map(\.text) == ["Wir", "fahren", "um", "zwölf", "Uhr", "ab."])
        #expect(result.mismatched == [5])
    }
}

// MARK: - Alternative transcriptions (DESIGN.md §3.4)

struct AlternativesTests {
    private func transcript(_ segments: [[String]]) -> Transcript {
        let text = segments.map { $0[0] }.joined().trimmingCharacters(in: .whitespaces)
        return Transcript(text: text, words: [], engine: "test", segments: segments)
    }

    private func score(_ de: String, spoken: String? = nil, _ segments: [[String]]) -> ScoredAnswer {
        AnswerMatcher.score(de: de, spoken: spoken, transcript: transcript(segments))
    }

    @Test func aLowerRankedAlternativePasses() {
        let scored = score("Familie Szymanski wohnt in Itzehoe.",
                           [["Familie Szymanski"], [" wohnt in"], [" Itzeho", " Itzehoe"]])
        #expect(scored.result.outcome == .pass)
        #expect(scored.heard == "Familie Szymanski wohnt in Itzehoe")
        #expect(scored.top == "Familie Szymanski wohnt in Itzeho")
    }

    @Test func eachSegmentChoosesItsOwnAlternative() {
        let scored = score("Er hat Kopfschmerzen und geht zum Zahnarzt.",
                           [["Er hat Kopfweh", "Er hat Kopfschmerzen"], [" und zum Zahnarzt.", " und geht zum Zahnarzt."]])
        #expect(scored.result.outcome == .pass)
        #expect(scored.heard == "Er hat Kopfschmerzen und geht zum Zahnarzt.")
    }

    @Test func theFirstChoiceIsKeptWhenItIsBestOrTied() {
        let exact = score("Das Auto ist rot.", [["Das Auto ist rot.", "Das Auto ist rat."]])
        #expect(exact.result.outcome == .pass && exact.top == nil)
        // Both alternatives have one difference: the higher-ranked one stays.
        let tied = score("Das Auto ist rot.", [["Das Auto ist rat.", "Das Auto ist rut."]])
        #expect(tied.result.outcome == .fail)
        #expect(tied.heard == "Das Auto ist rat." && tied.top == nil)
    }

    @Test func withoutAMatchTheClosestAlternativeIsShown() {
        let scored = score("Ich gebe dem Kind den Ball.", [["Ich gebe"], [" Kind Ball", " dem Kind Ball"]])
        #expect(scored.result.outcome == .fail)
        #expect(scored.heard == "Ich gebe dem Kind Ball")
        #expect(scored.result.mismatched == [4])
    }

    @Test func alternativesMatchTheSpokenReading() {
        let scored = score("Wir fahren um 12 Uhr ab.", spoken: "Wir fahren um zwölf Uhr ab.",
                           [["Wir fahren um"], [" zwölfe Uhr ab", " zwölf Uhr ab"]])
        #expect(scored.result.outcome == .pass)
    }

    @Test func noSpeechAndSkipIgnoreAlternatives() {
        let silent = AnswerMatcher.score(de: "Das Auto ist rot.", spoken: nil,
                                         transcript: Transcript(text: "", words: [], engine: "test", segments: [[""]]))
        #expect(silent.result.reason == .noSpeech)
        let skipped = AnswerMatcher.score(de: "Das Auto ist rot.", spoken: nil, transcript: nil, skipped: true)
        #expect(skipped.result.reason == .skipped && skipped.heard == nil)
    }

    @Test func aPlainTranscriptIsScoredAsIs() {
        let scored = AnswerMatcher.score(de: "Das Auto ist rot.", spoken: nil,
                                         transcript: Transcript(text: "Das Auto ist rot", words: [], engine: "test"))
        #expect(scored.result.outcome == .pass && scored.heard == "Das Auto ist rot" && scored.top == nil)
    }
}

// MARK: - Foreign names (DESIGN.md §3.4)

struct ForeignNameTests {
    private let sentence = "Meine Familiennamen sind García González."
    private let names: Set = ["garcía", "gonzález"]

    private func score(_ heard: String?) -> AnswerMatcher.Result {
        AnswerMatcher.score(de: sentence, spoken: nil, heard: heard, names: names)
    }

    @Test func onlyProperNounsWithNonGermanLettersAreForeignNames() {
        let token = { (form: String, pos: String) in AnnotationToken(form: form, lemma: form, pos: pos, feature: "") }
        #expect(token("García", "PROPN").isForeignName)
        #expect(token("José", "PROPN").isForeignName)
        #expect(token("Özgen", "PROPN").isForeignName == false)
        #expect(token("Müller", "PROPN").isForeignName == false)
        #expect(token("Watanabe", "PROPN").isForeignName == false)
        #expect(token("Café", "NOUN").isForeignName == false)
        let annotation = SentenceAnnotation(
            words: [token("Ich", "PRON"), token("heiße", "VERB"), token("José", "PROPN"), token(".", "PUNCT")], spans: [])
        #expect(annotation.foreignNames == ["josé"])
    }

    @Test func misheardNamesPass() {
        #expect(score("Meine Familiennamen sind Cassia Casalez").outcome == .pass)
        // A name may be heard as more or fewer words.
        #expect(score("meine Familiennamen sind Garsia").outcome == .pass)
        #expect(score("Meine Familiennamen sind Gar sie a Gonsales").outcome == .pass)
        #expect(score("Meine Familiennamen sind García González").outcome == .pass)
    }

    @Test func otherWordsAreStillChecked() {
        let result = score("Meine Familieamen sind Cassia Casalez.")
        #expect(result.outcome == .fail)
        #expect(result.mismatched == [1])
        #expect(result.alignment?.words.map(\.status) == [
            .match, .substituted(heard: "Familieamen"), .match, .name(heard: nil), .name(heard: "Cassia Casalez."),
        ])
    }

    @Test func namesHeardRightAreMatches() {
        let result = score("Meine Familienamen sind García González")
        #expect(result.alignment?.words.suffix(2).map(\.status) == [.match, .match])
    }

    @Test func unsaidNamesAreMissing() {
        let result = score("Meine Familiennamen sind")
        #expect(result.outcome == .fail)
        #expect(result.mismatched == [3, 4])
    }

    @Test func aNameRunTakesAtMostTwiceItsLength() {
        let result = AnswerMatcher.score(de: "Das ist José.", spoken: nil, heard: "Das ist Ho se und so", names: ["josé"])
        #expect(result.outcome == .fail)
        #expect(result.alignment?.extra == ["und", "so"])
    }

    @Test func properNounsWithGermanLettersAreChecked() {
        #expect(AnswerMatcher.score(de: "Ich wohne in Berlin.", spoken: nil, heard: "Ich wohne in Bern").outcome == .fail)
    }
}

// MARK: - Session building (DESIGN.md §3.2)

struct SessionBuilderTests {
    private typealias Candidate = SessionBuilder.Candidate

    private func candidate(_ id: Int64, entries: [Int64]? = nil,
                           level: Int? = nil, seenDaysAgo: Double? = nil) -> Candidate {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        return Candidate(
            sentenceId: id,
            entries: entries ?? [id],
            progress: level,
            lastSeenAt: seenDaysAgo.map { Int64(now.timeIntervalSince1970 - $0 * 86_400) }
        )
    }

    private let now = Date(timeIntervalSince1970: 1_000_000_000)

    @Test func atMostFiveNewWhenThereIsEnoughReview() {
        let pool = (1...8).map { candidate($0) } + (11...16).map { candidate($0, level: 2, seenDaysAgo: 1) }
        for seed in 0..<20 {
            var rng = SplitMix64(seed: UInt64(seed))
            let picks = SessionBuilder.pick(from: pool, now: now, using: &rng)
            #expect(picks.count == 10)
            #expect(picks.filter { $0.sentenceId <= 8 }.count <= 5)
            #expect(Set(picks.map(\.sentenceId)).count == picks.count)
        }
    }

    @Test func windowWidensWhenReviewRunsOut() {
        let pool = (1...12).map { candidate($0) }
        var rng = SplitMix64(seed: 1)
        #expect(SessionBuilder.pick(from: pool, now: now, using: &rng).count == 10)
    }

    @Test func onePerEntryUnlessThereIsNoOtherChoice() {
        // Sentences 1–3 share entry 100; ten others have their own entries.
        let shared = (1...3).map { candidate($0, entries: [100]) }
        let others = (11...20).map { candidate($0, level: 2, seenDaysAgo: 2) }
        for seed in 0..<20 {
            var rng = SplitMix64(seed: UInt64(seed))
            let picks = SessionBuilder.pick(from: shared + others, now: now, using: &rng)
            #expect(picks.filter { $0.sentenceId <= 3 }.count <= 1)
        }
        // With nothing else, several sentences of one entry are allowed.
        var rng = SplitMix64(seed: 3)
        #expect(SessionBuilder.pick(from: shared, now: now, using: &rng).count == 3)
    }

    @Test func fewCandidatesGiveAShortSessionWithoutRepeats() {
        let pool = (1...4).map { candidate($0) }
        var rng = SplitMix64(seed: 7)
        let picks = SessionBuilder.pick(from: pool, now: now, using: &rng)
        #expect(picks.map(\.sentenceId).sorted() == [1, 2, 3, 4])
    }

    @Test func modeFollowsTheSentenceLevel() {
        let pool = [
            candidate(1, level: 2, seenDaysAgo: 1),
            candidate(2, entries: [20, 21], level: 3, seenDaysAgo: 1),
            candidate(3, level: 5, seenDaysAgo: 1),
            candidate(4),
        ]
        var rng = SplitMix64(seed: 5)
        let picks = Dictionary(uniqueKeysWithValues: SessionBuilder.pick(from: pool, now: now, using: &rng).map { ($0.sentenceId, $0.mode) })
        #expect(picks == [1: .shadow, 2: .cloze, 3: .recall, 4: .shadow])
    }

    @Test func weakAndStaleSentencesWeighMore() {
        var rng = SplitMix64(seed: 1)
        func average(_ candidate: Candidate) -> Double {
            (0..<200).map { _ in SessionBuilder.weight(of: candidate, now: now, using: &rng) }.reduce(0, +) / 200
        }
        let weakStale = average(candidate(1, level: 1, seenDaysAgo: 14))
        let masteredFresh = average(candidate(2, level: 7, seenDaysAgo: 0))
        let newOne = average(candidate(3))
        let secondStepStale = average(candidate(4, level: 2, seenDaysAgo: 14))
        #expect(weakStale > masteredFresh * 10)
        #expect(abs(newOne - secondStepStale) / secondStepStale < 0.1)
    }

    @Test func baseWeightIsHighOnTheFirstStepOfEachModeAndLowWhenMastered() {
        #expect((1...7).map(SessionBuilder.baseWeight(level:)) == [9, 4, 9, 4, 9, 4, 1])
    }
}

// MARK: - Store (DESIGN.md §2.3, §3.4)

private func seededDatabase() async throws -> AppDatabase {
    let database = try AppDatabase.inMemory()
    try await SeedImporter.importSeed(try Fixture.seed(), origin: .bundled, into: database)
    return database
}

private func sentenceId(_ key: String, in database: AppDatabase) async throws -> Int64 {
    try await database.writer.read { db throws in
        try #require(try Int64.fetchOne(db, sql: "SELECT id FROM sentence WHERE key = ?", arguments: [key]))
    }
}

struct PracticeStoreTests {
    @Test func sessionItemsLoadWithClozeBlanks() async throws {
        let database = try await seededDatabase()
        let store = PracticeStore(database: database)
        let sentence = try await sentenceId("a1.dbg_abfahren.1", in: database)
        let id = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: [
            .init(sentenceId: sentence, mode: .cloze),
        ]))
        let item = try #require(try await store.nextItem(inSession: id))
        // §3.2: every linked entry is blanked: abfahren (fahren … ab) and Uhr.
        #expect(item.mode == .cloze && item.blanks == [1, 4, 5])
        #expect(item.sentence.key == "a1.dbg_abfahren.1")
        #expect(item.translation(for: "en") == "We leave at twelve o'clock.")
        #expect(item.regional.isEmpty)
        #expect(try await store.progress(ofSession: id) == (0, 1))
        #expect(try await store.createSession(seedIds: [Fixture.seedId], picks: []) == nil)
        #expect(try await database.writer.read { db in try Session.fetchAll(db).map(\.seedIds) } == [[Fixture.seedId]])
    }

    @Test func regionalSentencesCarryTheirEntries() async throws {
        let database = try await seededDatabase()
        let store = PracticeStore(database: database)
        let sentence = try await sentenceId("a1.dbg_parkieren.1", in: database)
        let id = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: [.init(sentenceId: sentence, mode: .recall)]))
        let item = try #require(try await store.nextItem(inSession: id))
        #expect(item.regional == [RegionalEntry(region: .ch, headword: "parkieren (CH) → D, A: parken")])
        #expect(item.blanks.isEmpty)
    }

    @Test func endingTheActiveSessionKeepsAnsweredItemsOnly() async throws {
        let database = try await seededDatabase()
        let store = PracticeStore(database: database)
        let ids = try await [sentenceId("a1.dbg_rot.1", in: database), sentenceId("a1.dbg_kaffee.1", in: database)]
        let picks: [SessionBuilder.Pick] = ids.map { .init(sentenceId: $0, mode: .shadow) }

        let answered = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: picks))
        try await store.record(.init(outcome: .pass, mismatched: []), for: try #require(try await store.nextItem(inSession: answered)))
        try await store.endActiveSession()
        try await database.writer.read { db throws in
            let session = try #require(try Session.fetchOne(db, key: answered))
            #expect(session.status == .done && session.finishedAt != nil)
            #expect(try SessionItem.filter(Column("session_id") == answered).fetchCount(db) == 1)
        }

        let untouched = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: picks))
        try await store.endActiveSession()
        #expect(try await database.writer.read { db in try Session.fetchOne(db, key: untouched) } == nil)
        #expect(try await store.activeSession() == nil)
    }

    @Test func libraryProgressCountsSentencesByStage() async throws {
        let database = try await seededDatabase()
        let keys = ["a1.dbg_rot.1", "a1.dbg_kaffee.1", "a1.dbg_bahnhof.1", "a1.dbg_luft.1", "a1.dbg_luege.1"]
        var ids: [Int64] = []
        for key in keys { ids.append(try await sentenceId(key, in: database)) }
        try await database.writer.write { [ids] db in
            for (id, level) in zip(ids, [1, 2, 3, 6, 7]) {
                try Progress(sentenceId: id, level: level, lastSeenAt: 0).insert(db)
            }
        }
        let progress = try #require(try await PracticeStore(database: database).libraryProgress(seedId: Fixture.seedId))
        #expect(progress.title == "Debug A1")
        #expect(progress.level == .a1)
        #expect(progress.new == 7 && progress.mastered == 1)
        #expect(progress.byLevel == [0, 1, 1, 1, 0, 0, 1, 1])
        #expect(progress.total == 12 && progress.practiced == 5)
        // The five rings (§6): practiced, level ≥ 2, ≥ 4, ≥ 6, 7.
        let rings: [Int] = [progress.practiced, progress.reached(2), progress.reached(4), progress.reached(6), progress.reached(7)]
        #expect(rings == [5, 4, 2, 2, 1])
        #expect(try await PracticeStore(database: database).libraryProgress(seedId: "missing") == nil)
    }

    @Test func recordWritesEventProgressAndStatusTogether() async throws {
        let database = try await seededDatabase()
        let clock = TestClock(1_000)
        let store = PracticeStore(database: database, now: { clock.date })
        let ids = try await [sentenceId("a1.dbg_rot.1", in: database), sentenceId("a1.dbg_kaffee.1", in: database)]
        let session = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: ids.map { .init(sentenceId: $0, mode: .shadow) }))

        let first = try #require(try await store.nextItem(inSession: session))
        let done = try await store.record(.init(outcome: .pass, heard: "Das Auto ist rot", engine: "test", mismatched: []), for: first)
        #expect(!done)
        clock.seconds = 2_000
        let second = try #require(try await store.nextItem(inSession: session))
        #expect(second.position == 2)
        let finished = try await store.record(.init(outcome: .notAttempted, reason: .skipped, mismatched: []), for: second)
        #expect(finished)

        try await database.writer.read { db throws in
            let progress = try Progress.order(Column("sentence_id")).fetchAll(db)
            #expect(progress == [Progress(sentenceId: ids[0], level: 3, lastSeenAt: 1_000),
                                 Progress(sentenceId: ids[1], level: 2, lastSeenAt: 2_000)])
            let statuses = try SessionItem.order(Column("position")).fetchAll(db).map(\.status)
            #expect(statuses == [.done, .skipped])
            let sessionRow = try #require(try Session.fetchOne(db, key: session))
            #expect(sessionRow.status == .done && sessionRow.finishedAt == 2_000)
            let events = try PracticeEvent.order(Column("id")).fetchAll(db)
            #expect(events.map(\.outcome) == [.pass, .notAttempted])
            #expect(events.allSatisfy { $0.sessionId == session && $0.mode == .shadow })
            let detail = try JSONDecoder().decode(PracticeEventDetail.self, from: Data(try #require(events[1].detail).utf8))
            #expect(detail.reason == .skipped)
        }
    }

    @Test func progressCanBeRecomputedFromEvents() async throws {
        let database = try await seededDatabase()
        let store = PracticeStore(database: database)
        let id = try await sentenceId("a1.dbg_rot.1", in: database)
        let session = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: [.init(sentenceId: id, mode: .cloze)]))
        let item = try #require(try await store.nextItem(inSession: session))
        try await store.record(.init(outcome: .pass, mismatched: []), for: item)
        let before = try await database.writer.read { db in try Progress.fetchAll(db) }
        try await store.recomputeAllProgress()
        #expect(try await database.writer.read { db in try Progress.fetchAll(db) } == before)
        #expect(before.map(\.level) == [3])
    }

    @Test func pruningKeepsTheTenMostRecentSessionsAndAllEvents() async throws {
        let database = try await seededDatabase()
        let clock = TestClock()
        let store = PracticeStore(database: database, now: { clock.date })
        let id = try await sentenceId("a1.dbg_rot.1", in: database)
        for round in 1...12 {
            clock.seconds = Double(round)
            let session = try #require(try await store.createSession(seedIds: [Fixture.seedId], picks: [.init(sentenceId: id, mode: .shadow)]))
            let item = try #require(try await store.nextItem(inSession: session))
            try await store.record(.init(outcome: .pass, mismatched: []), for: item)
        }
        try await database.writer.read { db throws in
            #expect(try Session.fetchCount(db) == 10)
            #expect(try Session.order(Column("finished_at")).fetchAll(db).first?.finishedAt == 3)
            #expect(try PracticeEvent.fetchCount(db) == 12)
            #expect(try Progress.fetchOne(db, key: id)?.level == 7)
        }
    }
}

// MARK: - Engine (DESIGN.md §3)

final class SilentRecognizer: SpeechRecognizer {
    var engineName: String { "test" }
    func availability() async -> RecognizerAvailability { .ready }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func transcribe(_ audio: AsyncStream<AudioChunk>, onVolatile: @escaping @Sendable (String) -> Void) async throws -> Transcript {
        Transcript(text: "", words: [], engine: "test")
    }
}

final class SilentSpeaker: SentenceSpeaker {
    var spoken: [String] = []
    func speak(_ text: String) async { spoken.append(text) }
    func stop() {}
}

@MainActor
struct PracticeEngineTests {
    private func makeEngine(_ database: AppDatabase, seedIds: [String] = [Fixture.seedId], seed: UInt64 = 1) -> PracticeEngine {
        PracticeEngine(database: database, recognizer: SilentRecognizer(), speaker: SilentSpeaker(),
                       seedIds: seedIds, random: SplitMix64(seed: seed))
    }

    /// Answers the current item; `correct` speaks the sentence, otherwise a wrong word.
    private func answer(_ engine: PracticeEngine, correct: Bool = true, skip: Bool = false) async throws {
        let item = try #require(engine.item)
        if skip {
            await engine.skip()
        } else {
            let text = correct ? item.sentence.matchText : item.sentence.matchText + " falsch"
            await engine.submit(heard: text, skipped: false)
        }
        #expect(engine.step == .result)
    }

    @Test func twoFullSessionsInAllThreeModes() async throws {
        let database = try await seededDatabase()
        // One sentence ready for cloze, one for translation (§3.2).
        let clozeId = try await sentenceId("a1.dbg_kaffee.1", in: database)
        let recallId = try await sentenceId("a1.dbg_bahnhof.1", in: database)
        try await database.writer.write { db in
            try Progress(sentenceId: clozeId, level: 3, lastSeenAt: 0).insert(db)
            try Progress(sentenceId: recallId, level: 5, lastSeenAt: 0).insert(db)
        }

        let engine = makeEngine(database)
        var finished = 0
        engine.onSessionFinished = { finished += 1 }
        await engine.start(prepareSpeech: false)
        #expect(engine.status == .practicing)
        #expect(engine.progress.total == 10)  // 12 sentences, the regional one included
        #expect(engine.library?.seedId == Fixture.seedId && engine.library?.total == 12)

        var modes: Set<SentenceMode> = []
        var clozeBlanks: [Int] = []
        for position in 1...10 {
            let item = try #require(engine.item)
            #expect(item.position == position)
            modes.insert(item.mode)
            if item.mode == .cloze { clozeBlanks = item.blanks }
            try await answer(engine, correct: position != 2, skip: position == 3)
            await engine.next()
        }
        #expect(modes == [.shadow, .cloze, .recall])
        #expect(clozeBlanks == [3])  // the Kaffee token
        #expect(finished == 1)

        // Second session starts right after the first.
        #expect(engine.item?.position == 1)
        for _ in 1...10 {
            try await answer(engine)
            await engine.next()
        }
        #expect(finished == 2)

        try await database.writer.read { db throws in
            #expect(try Session.filter(Column("status") == "done").fetchCount(db) == 2)
            #expect(try Session.filter(Column("status") == "active").fetchCount(db) == 1)
            #expect(try PracticeEvent.fetchCount(db) == 20)
            #expect(try PracticeEvent.filter(Column("outcome") == "fail").fetchCount(db) == 1)
        }

        let history = try await HistoryStore(database: database).load()
        #expect(history.count == 2)
        let first = try #require(history.last)
        #expect(first.items.count == 10 && first.passed == 8)
        let failed = try #require(first.items.first { $0.outcome?.result.outcome == .fail })
        #expect(failed.outcome?.result.alignment?.extra == ["falsch"])
        #expect(first.items.contains { $0.outcome?.result.reason == .skipped })
    }

    @Test func alternativesAreScoredAndTheFirstChoiceKept() async throws {
        let database = try await seededDatabase()
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        let item = try #require(engine.item)
        let words = item.sentence.matchText.split(separator: " ").map(String.init)
        let wrongLast = words.dropLast().joined(separator: " ") + " Quatsch"
        let segments = [[words.dropLast().joined(separator: " ")], [" Quatsch", " " + words.last!]]
        await engine.submit(transcript: Transcript(text: wrongLast, words: [], engine: "test", segments: segments), skipped: false)
        #expect(engine.outcome?.result.outcome == .pass)
        #expect(engine.outcome?.top == wrongLast)

        try await database.writer.read { db throws in
            let event = try #require(try PracticeEvent.fetchOne(db))
            #expect(event.outcome == .pass)
            let detail = try JSONDecoder().decode(PracticeEventDetail.self, from: Data(try #require(event.detail).utf8))
            #expect(detail.heard == item.sentence.matchText)
            #expect(detail.top == wrongLast)
        }
    }

    @Test func resumesTheActiveSessionOnLaunch() async throws {
        let database = try await seededDatabase()
        let first = makeEngine(database)
        await first.start(prepareSpeech: false)
        try await answer(first)
        await first.next()
        let resumedItem = try #require(first.item)

        let second = makeEngine(database, seed: 99)
        await second.start(prepareSpeech: false)
        #expect(second.item == resumedItem)
        #expect(second.progress.answered == 1)
    }

    @Test func emptySelectionShowsNoContentUntilContentArrives() async throws {
        let database = try AppDatabase.inMemory()
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        #expect(engine.status == .noContent)

        try await SeedImporter.importSeed(try Fixture.seed(), origin: .user, into: database)
        await engine.changeSelection(to: ["missing"])
        #expect(engine.status == .noContent)
        await engine.changeSelection(to: [Fixture.seedId])
        #expect(engine.status == .practicing)
    }

    @Test func libraryChangeStartsPractice() async throws {
        let database = try AppDatabase.inMemory()
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        try await SeedImporter.importSeed(try Fixture.seed(), origin: .user, into: database)
        await engine.libraryChanged()
        #expect(engine.status == .practicing)
    }

    @Test func selectionChangeEndsTheActiveSessionAndStartsFromTheNewLibraries() async throws {
        let database = try await seededDatabase()
        try await SeedImporter.importSeed(try Fixture.otherSeed(), origin: .user, into: database)
        let engine = makeEngine(database)
        var finished = 0
        engine.onSessionFinished = { finished += 1 }
        await engine.start(prepareSpeech: false)
        try await answer(engine)
        await engine.next()

        await engine.changeSelection(to: [Fixture.otherSeedId])
        #expect(engine.status == .practicing && finished == 1)
        #expect(engine.item?.position == 1 && engine.item?.sentence.seedId == Fixture.otherSeedId)
        #expect(engine.library?.seedId == Fixture.otherSeedId)
        let history = try await HistoryStore(database: database).load()
        #expect(history.count == 1 && history[0].items.count == 1)
        #expect(history[0].libraries == ["Debug A1"])
    }

    @Test func severalLibrariesArePracticedTogether() async throws {
        let database = try await seededDatabase()
        try await SeedImporter.importSeed(try Fixture.otherSeed(), origin: .user, into: database)
        let candidates = try await PracticeStore(database: database).candidates(seedIds: [Fixture.seedId, Fixture.otherSeedId])
        #expect(candidates.count == 24)
        let engine = makeEngine(database, seedIds: [Fixture.seedId, Fixture.otherSeedId])
        await engine.start(prepareSpeech: false)
        let session = try await database.writer.read { db in try Session.fetchOne(db, sql: "SELECT * FROM session WHERE status = 'active'") }
        #expect(session?.seedIds == [Fixture.seedId, Fixture.otherSeedId])
    }

    /// A snapshot of everything a re-practice must leave alone (§3.6).
    private func userLayer(_ database: AppDatabase) async throws -> [String] {
        try await database.writer.read { db in
            try ["practice_event", "progress", "session", "session_item"].map { table in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2").description
            }
        }
    }

    @Test func rePracticeFromHistoryWritesNothing() async throws {
        let database = try await seededDatabase()
        let clozeId = try await sentenceId("a1.dbg_abfahren.1", in: database)
        try await database.writer.write { db in
            try Progress(sentenceId: clozeId, level: 3, lastSeenAt: 0).insert(db)
        }
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        for _ in 1...10 {
            try await answer(engine)
            await engine.next()
        }
        // An answered item of the active session, so it is not empty either.
        try await answer(engine)
        let before = try await userLayer(database)

        let history = HistoryModel(database: database, speaker: SilentSpeaker(), makeRecognizer: { SilentRecognizer() })
        var interrupted = false
        history.onReplayStart = { interrupted = true }
        await history.reload()
        let session = try #require(history.sessions.first)
        let cloze = try #require(session.items.first { $0.mode == .cloze })
        let shadow = try #require(session.items.first { $0.mode == .shadow })
        // Checked out of order; practiced in history order.
        history.selection = [shadow.id, cloze.id, HistoryItem.Key(sessionId: 999, position: 1)]
        await history.startReplay(prepareSpeech: false)
        #expect(interrupted)

        let replay = try #require(history.replay)
        #expect(replay.isReplay && replay.status == .practicing && replay.library == nil)
        let expected = [cloze, shadow].sorted { $0.position < $1.position }
        for (offset, item) in expected.enumerated() {
            let current = try #require(replay.item)
            #expect(current.sentence.id == item.sentence.id && current.mode == item.mode)
            #expect(current.position == offset + 1 && replay.progress == (offset, 2))
            if current.mode == .cloze { #expect(current.blanks == [1, 4, 5]) }
            try await answer(replay, correct: offset == 0)
            await replay.next()
        }
        #expect(replay.status == .finished && replay.item == nil)
        #expect(replay.replayResults == [.pass, .fail])

        replay.restartReplay()
        #expect(replay.status == .practicing && replay.replayResults.isEmpty && replay.item?.position == 1)
        history.endReplay()
        #expect(history.replay == nil)

        #expect(try await userLayer(database) == before)
    }

    @Test func selectMistakesAddsFailedItemsOnly() async throws {
        let database = try await seededDatabase()
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        for position in 1...10 {
            // 2 and 5 fail, 3 is skipped.
            try await answer(engine, correct: position != 2 && position != 5, skip: position == 3)
            await engine.next()
        }
        let history = HistoryModel(database: database, speaker: SilentSpeaker(), makeRecognizer: { SilentRecognizer() })
        await history.reload()
        let session = try #require(history.sessions.first)
        let checked = HistoryItem.Key(sessionId: session.id, position: 1)
        history.selection = [checked]
        history.selectMistakes()
        #expect(history.selection == [checked, .init(sessionId: session.id, position: 2), .init(sessionId: session.id, position: 5)])
    }

    @Test func dataResetRestartsPractice() async throws {
        let database = try await seededDatabase()
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        try await answer(engine)
        engine.prepareForDataReset()
        try await database.clearPracticeRecords()
        await engine.dataWasReset()
        #expect(engine.status == .practicing)
        #expect(engine.progress.answered == 0)
    }
}

// MARK: - Checked libraries (DESIGN.md §3.2)

// MARK: - Excluding words (DESIGN.md §3.4)

struct ExcludedWordsTests {
    private func token(_ form: String, _ pos: String) -> AnnotationToken {
        AnnotationToken(form: form, lemma: form.lowercased(), pos: pos, feature: "")
    }

    /// "Ich trinke gern Kaffee." with Kaffee as the entry, as in the fixture seed.
    private var kaffee: SentenceAnnotation {
        SentenceAnnotation(words: [token("Ich", "PRON"), token("trinke", "VERB"), token("gern", "ADV"),
                                   token("Kaffee", "NOUN"), token(".", "PUNCT")], spans: [])
    }

    private func score(_ heard: String, excluded: Set<Int>) -> AnswerMatcher.Result {
        AnswerMatcher.score(de: "Ich trinke gern Kaffee.", spoken: nil, heard: heard, annotation: kaffee, excluded: excluded)
    }

    @Test func onlyContentWordsThatAreNotEntriesCanBeExcluded() {
        let entries: Set = [3]
        #expect(ExcludedWords.canExclude(1, in: kaffee, entryTokens: entries))
        #expect(ExcludedWords.canExclude(2, in: kaffee, entryTokens: entries))
        #expect(!ExcludedWords.canExclude(0, in: kaffee, entryTokens: entries))  // pronoun
        #expect(!ExcludedWords.canExclude(3, in: kaffee, entryTokens: entries))  // the entry
        #expect(!ExcludedWords.canExclude(4, in: kaffee, entryTokens: entries))  // punctuation
        #expect(!ExcludedWords.canExclude(9, in: kaffee, entryTokens: entries))
    }

    @Test func readingWordsMapToTokensByOccurrence() {
        let repeated = SentenceAnnotation(words: [token("Kaffee", "NOUN"), token("und", "CCONJ"), token("Kaffee", "NOUN")], spans: [])
        #expect(ExcludedWords.tokens(of: "Kaffee und Kaffee", in: repeated) == [0: 0, 1: 1, 2: 2])
        // A number written out in `spoken` maps to its digits; as a NUM it can never be excluded.
        let clock = SentenceAnnotation(words: [token("Wir", "PRON"), token("fahren", "VERB"), token("um", "ADP"),
                                               token("12", "NUM"), token("Uhr", "NOUN"), token("ab", "ADP"), token(".", "PUNCT")], spans: [])
        #expect(ExcludedWords.tokens(of: "Wir fahren um zwölf Uhr ab.", in: clock) == [0: 0, 1: 1, 2: 2, 3: 3, 4: 4, 5: 5])
        #expect(!ExcludedWords.canExclude(3, in: clock, entryTokens: []))
        // A spoken form without a written counterpart has no token.
        #expect(ExcludedWords.tokens(of: "Wir fahren um zwölf Uhr los", in: clock)[5] == nil)
    }

    @Test func comparedWordsCarryTheirToken() {
        let result = score("Ich trinke gern Tee", excluded: [])
        #expect(result.alignment?.words.map(\.token) == [0, 1, 2, 3])
    }

    @Test func anExcludedWordIsNotChecked() {
        #expect(score("Ich trinke kern Kaffee", excluded: []).outcome == .fail)
        let result = score("Ich trinke kern Kaffee", excluded: [2])
        #expect(result.outcome == .pass)
        #expect(result.alignment?.words[2].status == .excluded(heard: "kern"))
        // Said right, it is a plain match.
        #expect(score("Ich trinke gern Kaffee", excluded: [2]).alignment?.words[2].status == .match)
        // Other words are still checked.
        #expect(score("Ich trinke kern Tee", excluded: [2]).outcome == .fail)
    }

    @Test func anUnsaidExcludedWordIsStillMissing() {
        let result = score("Ich trinke Kaffee", excluded: [2])
        #expect(result.outcome == .fail)
        #expect(result.alignment?.words[2].status == .missing)
    }

    @Test func excludedWordsJoinARunWithForeignNames() {
        let annotation = SentenceAnnotation(words: [token("Ich", "PRON"), token("treffe", "VERB"), token("García", "PROPN"),
                                                    token("heute", "ADV"), token(".", "PUNCT")], spans: [])
        let result = AnswerMatcher.score(de: "Ich treffe García heute.", spoken: nil, heard: "Ich treffe Garsia hoite",
                                         names: annotation.foreignNames, annotation: annotation, excluded: [3])
        #expect(result.outcome == .pass)
        #expect(result.alignment?.words.map(\.status) == [.match, .match, .name(heard: nil), .excluded(heard: "Garsia hoite")])
    }
}

@MainActor
struct ExclusionEngineTests {
    /// An active session of `count` items, all "Ich trinke gern Kaffee." (Kaffee is the entry).
    private func kaffeeSession(_ database: AppDatabase, count: Int = 1) async throws -> Int64 {
        let id = try await sentenceId("a1.dbg_kaffee.1", in: database)
        try await database.writer.write { db in
            var session = Session(seedIds: [Fixture.seedId], status: .active, createdAt: 1)
            try session.insert(db)
            for position in 1...count {
                try SessionItem(sessionId: session.id!, position: position, sentenceId: id, mode: .shadow, status: .pending).insert(db)
            }
        }
        return id
    }

    private func makeEngine(_ database: AppDatabase) -> PracticeEngine {
        PracticeEngine(database: database, recognizer: SilentRecognizer(), speaker: SilentSpeaker(),
                       seedIds: [Fixture.seedId], random: SplitMix64(seed: 1))
    }

    private func word(_ engine: PracticeEngine, _ index: Int) throws -> Alignment.Word {
        try #require(engine.outcome?.result.alignment?.words[index])
    }

    private func events(_ database: AppDatabase) async throws -> [(PracticeOutcome, PracticeEventDetail)] {
        try await database.writer.read { db in
            try PracticeEvent.order(Column("id")).fetchAll(db).map {
                ($0.outcome, try JSONDecoder().decode(PracticeEventDetail.self, from: Data(($0.detail ?? "{}").utf8)))
            }
        }
    }

    private func level(_ database: AppDatabase, _ id: Int64) async throws -> Int? {
        try await database.writer.read { db in try Progress.fetchOne(db, key: id)?.level }
    }

    private func exclusions(_ database: AppDatabase) async throws -> [ExcludedToken] {
        try await database.writer.read { db in try ExcludedToken.fetchAll(db) }
    }

    @Test func excludingTurnsTheAnswerIntoAPassAndUndoingRestoresIt() async throws {
        let database = try await seededDatabase()
        let id = try await kaffeeSession(database)
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        await engine.submit(heard: "Ich trinke kern Kaffee", skipped: false)
        #expect(engine.outcome?.result.outcome == .fail)
        let failedLevel = try await level(database, id)

        // Only the mismatched content word that is not the entry can be clicked.
        #expect(engine.canToggleExclusion(try word(engine, 2)))
        #expect(!engine.canToggleExclusion(try word(engine, 0)))
        #expect(!engine.canToggleExclusion(try word(engine, 1)))  // matched

        await engine.toggleExclusion(try word(engine, 2))
        #expect(engine.outcome?.result.outcome == .pass)
        #expect(engine.item?.excluded == [2])
        #expect(try await exclusions(database).map { [$0.token] + [$0.form.count] } == [[2, 4]])
        var recorded = try await events(database)
        #expect(recorded.count == 1 && recorded[0].0 == .pass && recorded[0].1.excluded == [2] && recorded[0].1.mismatched == nil)
        let passedLevel = try await level(database, id)
        #expect(try #require(passedLevel) > (try #require(failedLevel)))
        // The comparison stays, with the excluded word clickable to undo.
        #expect(engine.outcome?.result.alignment?.hasExcludedMismatch == true)
        #expect(engine.canToggleExclusion(try word(engine, 2)))

        await engine.toggleExclusion(try word(engine, 2))
        #expect(engine.outcome?.result.outcome == .fail)
        #expect(try await exclusions(database).isEmpty)
        recorded = try await events(database)
        #expect(recorded.count == 1 && recorded[0].0 == .fail && recorded[0].1.excluded == nil && recorded[0].1.mismatched == [2])
        #expect(try await level(database, id) == failedLevel)
    }

    @Test func entriesCannotBeExcluded() async throws {
        let database = try await seededDatabase()
        _ = try await kaffeeSession(database)
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        await engine.submit(heard: "Ich trinke gern Tee", skipped: false)
        #expect(!engine.canToggleExclusion(try word(engine, 3)))
        await engine.toggleExclusion(try word(engine, 3))
        #expect(engine.outcome?.result.outcome == .fail)
        #expect(try await exclusions(database).isEmpty)
    }

    @Test func laterAnswersLeaveTheWordUncheckedAndTheHistoryKeepsPastResults() async throws {
        let database = try await seededDatabase()
        let id = try await kaffeeSession(database, count: 2)
        let engine = makeEngine(database)
        await engine.start(prepareSpeech: false)
        await engine.submit(heard: "Ich trinke kern Kaffee", skipped: false)
        await engine.toggleExclusion(try word(engine, 2))
        await engine.next()

        #expect(engine.item?.position == 2 && engine.item?.excluded == [2])
        await engine.submit(heard: "Ich trinke kern Kaffee", skipped: false)
        #expect(engine.outcome?.result.outcome == .pass)
        let recorded = try await events(database)
        #expect(recorded.map(\.0) == [.pass, .pass] && recorded[1].1.excluded == [2])

        let history = HistoryModel(database: database, speaker: SilentSpeaker(), makeRecognizer: { SilentRecognizer() })
        await history.reload()
        var items = try #require(history.sessions.first?.items)
        #expect(items.allSatisfy { $0.excluded == [2] })
        #expect(items[0].outcome?.result.alignment?.words[2].status == .excluded(heard: "kern"))

        await history.removeExclusion(sentenceId: id, token: 2)
        items = try #require(history.sessions.first?.items)
        #expect(items.allSatisfy { $0.excluded.isEmpty })
        // Past results keep the comparison they were scored with.
        #expect(items.allSatisfy { $0.outcome?.result.outcome == .pass })
        #expect(items[1].outcome?.result.alignment?.words[2].status == .excluded(heard: "kern"))
    }

    @Test func staleExclusionsAreIgnored() async throws {
        let database = try await seededDatabase()
        let id = try await sentenceId("a1.dbg_kaffee.1", in: database)
        let annotation = try await database.writer.read { db in try #require(try Sentence.fetchOne(db, key: id)).decodedAnnotation() }
        func excluded(_ rows: [ExcludedToken], entries: Set<Int> = [3]) async throws -> Set<Int> {
            try await database.writer.write { db in
                try db.execute(sql: "DELETE FROM excluded_token")
                for row in rows { try row.insert(db) }
                return try PracticeStore.excludedTokens(sentenceId: id, annotation: annotation, entryTokens: entries, db: db)
            }
        }
        #expect(try await excluded([ExcludedToken(sentenceId: id, token: 2, form: "gern", createdAt: 1)]) == [2])
        // The sentence changed in a seed update.
        #expect(try await excluded([ExcludedToken(sentenceId: id, token: 2, form: "gerne", createdAt: 1)]).isEmpty)
        // The token became an entry.
        #expect(try await excluded([ExcludedToken(sentenceId: id, token: 2, form: "gern", createdAt: 1)], entries: [2, 3]).isEmpty)
        // A function word or a token out of range.
        #expect(try await excluded([ExcludedToken(sentenceId: id, token: 0, form: "Ich", createdAt: 1),
                                    ExcludedToken(sentenceId: id, token: 9, form: "x", createdAt: 1)]).isEmpty)
    }

    @Test func rePracticeWritesOnlyTheExclusion() async throws {
        let database = try await seededDatabase()
        _ = try await kaffeeSession(database)
        let store = PracticeStore(database: database)
        let sessionId = try #require(try await store.activeSession())
        let item = try #require(try await store.nextItem(inSession: sessionId))
        let replay = PracticeEngine(replaying: [item], database: database, recognizer: SilentRecognizer(), speaker: SilentSpeaker())
        await replay.start(prepareSpeech: false)
        await replay.submit(heard: "Ich trinke kern Kaffee", skipped: false)
        await replay.toggleExclusion(try word(replay, 2))
        #expect(replay.outcome?.result.outcome == .pass)
        #expect(replay.replayResults == [.pass])
        #expect(try await exclusions(database).map(\.token) == [2])
        #expect(try await events(database).isEmpty)
    }
}

struct PracticeSelectionTests {
    private func seed(_ id: String, _ level: CEFRLevel, _ origin: SeedOrigin = .bundled) -> SeedImport {
        SeedImport(seedId: id, title: id, level: level, version: 1, origin: origin, entryCount: 0, sentenceCount: 0, importedAt: 0)
    }

    private var seeds: [SeedImport] {
        [seed("goethe_b1", .b1), seed("goethe_a2", .a2), seed("debug_a1", .a1, .user), seed("goethe_a1", .a1)]
    }

    @Test func keepsTheStoredIdsThatStillExistInDisplayOrder() {
        #expect(PracticeSelection.resolve(stored: ["goethe_b1", "gone", "goethe_a1"], legacyLevel: "A2", seeds: seeds)
                == ["goethe_a1", "goethe_b1"])
    }

    @Test func checksTheBundledLibrariesOfTheFormerLevel() {
        #expect(PracticeSelection.resolve(stored: nil, legacyLevel: "A2", seeds: seeds) == ["goethe_a2"])
        #expect(PracticeSelection.resolve(stored: ["gone"], legacyLevel: "A1", seeds: seeds) == ["goethe_a1"])
    }

    @Test func fallsBackToTheBundledLibraryOfTheLowestLevel() {
        #expect(PracticeSelection.resolve(stored: nil, legacyLevel: nil, seeds: seeds) == ["goethe_a1"])
        #expect(PracticeSelection.resolve(stored: nil, legacyLevel: "B2", seeds: seeds) == ["goethe_a1"])
        #expect(PracticeSelection.resolve(stored: nil, legacyLevel: nil, seeds: [seed("debug_a1", .a1, .user)]) == ["debug_a1"])
        #expect(PracticeSelection.resolve(stored: ["goethe_a1"], legacyLevel: nil, seeds: []).isEmpty)
    }
}

// MARK: - Library progress rings (DESIGN.md §6)

struct LibraryRingsTests {
    @Test func percentNeverHidesAStartedOrUnfinishedShare() {
        #expect(LibraryRings.percent(count: 0, share: 0) == "0%")
        #expect(LibraryRings.percent(count: 1, share: 1.0 / 4898) == "<1%")
        #expect(LibraryRings.percent(count: 1, share: 0.25) == "25%")
        #expect(LibraryRings.percent(count: 4897, share: 4897.0 / 4898) == "99%")
        #expect(LibraryRings.percent(count: 12, share: 1) == "100%")
    }

    @Test func emptyLibraryHasNoShare() {
        let empty = LibraryProgress(seedId: "x", title: "x", level: .a1)
        #expect(empty.total == 0)
        #expect(empty.share(0) == 0.0)
    }
}
