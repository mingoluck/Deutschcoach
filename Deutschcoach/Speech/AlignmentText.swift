import SwiftUI

extension Alignment {
    /// Matched words plain, misread words red with what was heard, missing words struck through,
    /// foreign names and excluded words (not checked) gray with what was heard, words heard with
    /// other word boundaries plain with what was heard in gray.
    var attributedText: AttributedString {
        var result = AttributedString()
        for (offset, word) in words.enumerated() {
            if offset > 0 { result += AttributedString(" ") }
            result += word.attributedText
        }
        return result
    }

    /// Whether some excluded word was heard as something else, so the comparison is worth
    /// showing even on a pass (DESIGN.md §3.4).
    var hasExcludedMismatch: Bool {
        words.contains { if case .excluded = $0.status { true } else { false } }
    }
}

extension Alignment.Word {
    /// One word of the comparison, styled by its status.
    var attributedText: AttributedString {
        var piece = AttributedString(text)
        switch status {
        case .match:
            break
        case .substituted(let heard):
            piece.foregroundColor = .red
            piece.underlineStyle = .single
            var heardPiece = AttributedString(" (\(heard))")
            heardPiece.foregroundColor = .secondary
            piece += heardPiece
        case .joined(let heard):
            if let heard {
                var heardPiece = AttributedString(" (\(heard))")
                heardPiece.foregroundColor = .secondary
                piece += heardPiece
            }
        case .missing:
            piece.foregroundColor = .red
            piece.strikethroughStyle = .single
        case .name(let heard), .excluded(let heard):
            piece.foregroundColor = .secondary
            if let heard {
                var heardPiece = AttributedString(" (\(heard))")
                heardPiece.foregroundColor = .secondary
                piece += heardPiece
            }
        }
        return piece
    }
}
