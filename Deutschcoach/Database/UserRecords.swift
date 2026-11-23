import Foundation
import GRDB

// User-layer records (DESIGN.md §2.2). JSON columns are kept as JSON text.

nonisolated enum SentenceMode: String, Codable, Sendable, CaseIterable {
    case shadow, cloze
    /// UI name “翻译” (Translation); the code is kept from version 0.1.
    case recall
}

nonisolated enum ItemStatus: String, Codable, Sendable {
    case pending, done, skipped
}

nonisolated enum SessionStatus: String, Codable, Sendable {
    case active, done
}

nonisolated enum PracticeOutcome: String, Codable, Sendable {
    case pass, fail
    case notAttempted = "not_attempted"
}

/// A sentence's place on the mastery ladder, 1–7. A missing row means a new sentence:
/// `MasteryRules.newLevel`, never seen (DESIGN.md §3.5).
nonisolated struct Progress: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "progress"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase

    var sentenceId: Int64
    var level: Int
    /// Unix time in seconds.
    var lastSeenAt: Int64?
}

/// Append-only (DESIGN.md §2.2). `session_id` has no foreign key so events survive pruning.
nonisolated struct PracticeEvent: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "practice_event"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase

    var id: Int64?
    /// Unix time in seconds.
    var ts: Int64
    var sessionId: Int64?
    var sentenceId: Int64
    var mode: SentenceMode
    var outcome: PracticeOutcome
    /// JSON-encoded `PracticeEventDetail`.
    var detail: String?

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Why a sentence was not attempted.
nonisolated enum NotAttemptedReason: String, Codable, Sendable {
    case skipped
    case noSpeech = "no_speech"
}

/// The `detail` column of `practice_event`.
nonisolated struct PracticeEventDetail: Codable, Sendable, Equatable {
    /// The scored transcript: the recognizer's alternatives chosen as in DESIGN.md §3.4.
    var heard: String?
    /// The recognizer's first-choice transcript, only when it differs from `heard`.
    var top: String? = nil
    var engine: String?
    var reason: NotAttemptedReason?
    /// Token indices of the sentence that did not match.
    var mismatched: [Int]?
    /// Annotation token indices not checked in this answer because the user excluded them.
    var excluded: [Int]? = nil
}

/// A word the user excluded from checking in one sentence (DESIGN.md §3.4).
nonisolated struct ExcludedToken: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "excluded_token"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase

    var sentenceId: Int64
    /// Index into the sentence's annotation words.
    var token: Int
    /// The token's form when excluded; the exclusion applies only while it still matches.
    var form: String
    /// Unix time in seconds.
    var createdAt: Int64
}

nonisolated struct Session: Codable, Sendable, Equatable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "session"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase

    var id: Int64?
    /// The libraries (seed ids) the session was picked from; a JSON array in the database.
    var seedIds: [String]
    var status: SessionStatus
    /// Unix time in seconds.
    var createdAt: Int64
    var finishedAt: Int64?

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

nonisolated struct SessionItem: Codable, Sendable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "session_item"
    static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase

    var sessionId: Int64
    /// 1–10.
    var position: Int
    var sentenceId: Int64
    var mode: SentenceMode
    var status: ItemStatus
}
