import AVFAudio
import Foundation
import Speech

/// On-device German recognition with `SpeechAnalyzer` + `SpeechTranscriber` (DESIGN.md §1).
nonisolated final class AppleSpeechRecognizer: SpeechRecognizer {
    enum RecognizerError: Error, LocalizedError {
        case localeUnsupported(String)
        case modelNotInstalled

        var errorDescription: String? {
            switch self {
            case .localeUnsupported(let id): "Speech recognition does not support \(id) on this Mac."
            case .modelNotInstalled: "The German speech model is not installed yet."
            }
        }
    }

    let engineName = "apple.speech_transcriber"
    private let requestedLocale: Locale

    init(locale: Locale = Locale(identifier: "de-DE")) {
        requestedLocale = locale
    }

    // MARK: - Model

    func availability() async -> RecognizerAvailability {
        guard let transcriber = try? await makeTranscriber() else { return .unsupported }
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed: return .ready
        case .supported, .downloading: return .needsDownload
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        let transcriber = try await makeTranscriber()
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
            progress(1)
            return  // already installed
        }
        let observed = request.progress
        let poller = Task {
            while !Task.isCancelled {
                progress(observed.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { poller.cancel() }
        try await request.downloadAndInstall()
        progress(1)
    }

    // MARK: - Transcription

    func transcribe(
        _ audio: AsyncStream<AudioChunk>,
        onVolatile: @escaping @Sendable (String) -> Void
    ) async throws -> Transcript {
        let transcriber = try await makeTranscriber()
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            throw RecognizerError.modelNotInstalled
        }
        // No AnalysisContext / contextualStrings: recognition must not be biased (DESIGN.md §3.4).
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])
        let (input, inputContinuation) = AsyncStream.makeStream(of: AnalyzerInput.self)

        // Start consuming results before audio flows in.
        let collector = Task {
            var finalized = AttributedString()
            var segments: [[String]] = []
            for try await result in transcriber.results {
                if result.isFinal {
                    finalized += result.text
                    segments.append(Self.alternatives(of: result.text, among: result.alternatives))
                    onVolatile(String(finalized.characters))
                } else {
                    onVolatile(String((finalized + result.text).characters))
                }
            }
            return (finalized, segments)
        }

        do {
            try await analyzer.start(inputSequence: input)
            for await chunk in audio {
                for item in try converter.convert(chunk.buffer, at: nil) {
                    inputContinuation.yield(item)
                }
            }
            for item in try converter.flush() {
                inputContinuation.yield(item)
            }
            inputContinuation.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            inputContinuation.finish()
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw error
        }

        let (text, segments) = try await collector.value
        return Transcript(
            text: String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines),
            words: Self.words(from: text),
            engine: engineName,
            segments: segments
        )
    }

    // MARK: - Private

    private func makeTranscriber() async throws -> SpeechTranscriber {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw RecognizerError.localeUnsupported(requestedLocale.identifier)
        }
        // `fastResults` is required for live feedback: without it, volatile results only arrive
        // after the audio ends (measured: first text after ~4.8 s for a 4.7 s utterance, versus
        // ~1.2 s with it and then about once a second). Final transcripts were identical.
        //
        // Known engine behavior, with or without `fastResults`: on near-silence with faint room
        // noise it may output a stray word such as "you". Detecting "no valid speech"
        // (DESIGN.md §3.4) therefore cannot rely on an empty transcript alone.
        //
        // `alternativeTranscriptions` lets scoring pick a lower-ranked reading of the same audio
        // (DESIGN.md §3.4). With `fastResults` an utterance is finalized in short segments
        // (measured: 2–4 per sentence), each with 1–5 alternatives; live text is unaffected.
        return SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults, .alternativeTranscriptions],
            attributeOptions: [.transcriptionConfidence]
        )
    }

    /// The ranked alternatives of a finalized segment, starting with its text (measured: the
    /// German model gives 1–5 per segment, and the first equals the text).
    private static func alternatives(of text: AttributedString, among alternatives: [AttributedString]) -> [String] {
        let first = String(text.characters)
        return [first] + alternatives.map { String($0.characters) }.filter { $0 != first }
    }

    /// Splits the transcription into words, carrying over the per-run confidence.
    private static func words(from text: AttributedString) -> [Transcript.Word] {
        var words: [Transcript.Word] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let confidence = run.transcriptionConfidence
            for word in piece.split(whereSeparator: \.isWhitespace) {
                words.append(.init(text: String(word), confidence: confidence))
            }
        }
        return words
    }
}
