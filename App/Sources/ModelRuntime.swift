import Synchronization
import NPCKit
import NPCMLX
import NPCSpeech
import SwiftUI

/// The dialogue model the playground talks to.
enum DialogueBackendChoice: String, CaseIterable, Identifiable {
    case mlx, apple, stub
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mlx: "Qwen3.5 2B (bundled)"
        case .apple: "Apple Intelligence"
        case .stub: "Test stub"
        }
    }
    var symbol: String {
        switch self { case .mlx: "cpu"; case .apple: "apple.intelligence"; case .stub: "testtube.2" }
    }
}

/// App-wide model state: one engine per backend (loaded lazily, kept warm), the speech
/// synthesizer, and audio playback. Heavy work runs off the main actor.
@MainActor @Observable
final class ModelRuntime {
    enum Status: Equatable {
        case idle, loading, ready, unavailable(String)
        var label: String {
            switch self {
            case .idle: "Not loaded"
            case .loading: "Loading…"
            case .ready: "Ready"
            case .unavailable(let why): why
            }
        }
    }

    var backend: DialogueBackendChoice = DialogueBackendChoice(rawValue: UserDefaults.standard.string(forKey: Preferences.defaultBackendKey) ?? "") ?? .mlx {
        didSet { if backend != oldValue { Task { await prepare() } } }
    }
    private(set) var status: Status = .idle
    private(set) var speechStatus: Status = .idle
    private(set) var speaking: UUID?

    private var engines: [DialogueBackendChoice: DialogueEngine] = [:]
    private var synthesizer: SpeechSynthesizer?

    /// Loads the selected backend (Qwen weights load once, ~1.7 GB, then stay resident).
    func prepare() async {
        if engines[backend] != nil { status = .ready; return }
        status = .loading
        let choice = backend
        do {
            let engine: DialogueEngine = try await Task.detached(priority: .userInitiated) {
                switch choice {
                case .stub:
                    return try DialogueEngine.stub(delayMs: 250)
                case .apple:
                    let fm = FoundationModelsBackend()
                    guard fm.availability() == .available else { throw NPCError.invalid("Apple Intelligence is off or unavailable") }
                    return try DialogueEngine(backend: fm)
                case .mlx:
                    guard let dir = MLXBackend.defaultModelDirectory() else { throw NPCError.invalid("Bundled model not found") }
                    let mlx = MLXBackend(modelDirectory: dir)
                    try await mlx.warmUp()
                    return try DialogueEngine(backend: mlx)
                }
            }.value
            engines[choice] = engine
            if backend == choice { status = .ready }
        } catch {
            if backend == choice { status = .unavailable("\(error)") }
        }
    }

    func engine() async throws -> DialogueEngine {
        if engines[backend] == nil { await prepare() }
        guard let e = engines[backend] else { throw NPCError.invalid(status.label) }
        return e
    }

    /// Speech playback graph shared by every screen (and, later, voice-chat input).
    let audio = SpeechAudioEngine()
    @ObservationIgnored private var streamCancel: StreamCancel?

    private(set) var speakingKey: String?
    private var english: EnglishG2P?

    private func loadSynthesizer() async throws -> SpeechSynthesizer {
        if let synthesizer { return synthesizer }
        speechStatus = .loading
        guard let models = SpeechSynthesizer.defaultModelsDirectory() else { throw SpeechError.missingModel("speech models") }
        let s = try await Task.detached { let s = try SpeechSynthesizer(models: models); try s.warmUp(); return s }.value
        synthesizer = s
        speechStatus = .ready
        return s
    }

    /// Synthesizes and plays a line, streamed sentence by sentence so audio starts after the
    /// first sentence (only on an explicit user action or auto-speak).
    func speak(_ line: DialogueLine, id: UUID) async {
        speaking = id
        speakingKey = nil
        await stream(line.text, voice: line.voice, speed: 1, overrides: [:]) { [weak self] in
            if self?.speaking == id { self?.speaking = nil }
        }
    }

    func stopSpeaking() {
        streamCancel?.cancel(); streamCancel = nil
        audio.stop()
        speaking = nil; speakingKey = nil
    }

    /// Speaks arbitrary text (pronunciation previews, Voice Lab streamed preview); user-initiated only.
    func speakText(_ text: String, voice: String, overrides: [String: String], id: String, speed: Double = 1) async {
        speaking = nil
        speakingKey = id
        await stream(text, voice: voice, speed: speed, overrides: overrides) { [weak self] in
            if self?.speakingKey == id { self?.speakingKey = nil }
        }
    }

    /// Streams synthesis into the audio engine: chunks are scheduled as they are produced; a
    /// new call or `stopSpeaking()` cancels synthesis and flushes scheduled audio.
    private func stream(_ text: String, voice: String, speed: Double, overrides: [String: String],
                        onFinish: @escaping @MainActor () -> Void) async {
        streamCancel?.cancel()
        let cancel = StreamCancel()
        streamCancel = cancel
        let token = audio.begin(onFinish: onFinish)
        do {
            let synth = try await loadSynthesizer()
            let (chunks, continuation) = AsyncStream<SpokenChunk>.makeStream()
            let producer = Task.detached(priority: .userInitiated) {
                defer { continuation.finish() }
                try synth.stream(text, voice: voice, speed: speed, pronunciations: overrides,
                                 isCancelled: { cancel.isCancelled }) { continuation.yield($0) }
            }
            for await chunk in chunks {
                if cancel.isCancelled { break }
                audio.schedule(chunk, generation: token)
            }
            try await producer.value
            if !cancel.isCancelled { audio.finishScheduling(generation: token) }
        } catch {
            speechStatus = .unavailable("\(error)")
            audio.finishScheduling(generation: token)
            onFinish()
        }
    }

    /// Synthesizes without playing (Voice Lab); returns the line and the wall-clock time taken.
    func synthesize(_ text: String, voice: String, speed: Double, overrides: [String: String]) async throws -> VoiceLabResult {
        let synth = try await loadSynthesizer()
        return try await Task.detached(priority: .userInitiated) {
            let start = ContinuousClock.now
            let line = try synth.speak(text, voice: voice, speed: speed, pronunciations: overrides)
            let d = ContinuousClock.now - start
            return VoiceLabResult(line: line, voice: voice, text: text,
                                  synthesisSeconds: Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
        }.value
    }

    /// Plays a synthesized line through the engine (user action).
    func play(_ line: SpokenLine, key: String = "voicelab") {
        streamCancel?.cancel(); streamCancel = nil
        speaking = nil
        speakingKey = key
        audio.play(line) { [weak self] in if self?.speakingKey == key { self?.speakingKey = nil } }
    }

    /// Words in `text` that the English lexicon doesn't know, with speech's current guess.
    func unknownEnglishWords(in text: String) async -> [(word: String, guess: String)] {
        do {
            if english == nil {
                guard let models = SpeechSynthesizer.defaultModelsDirectory() else { return [] }
                english = try await Task.detached { try EnglishG2P(directory: models.appending(path: "misaki-en")) }.value
            }
            let g2p = english!
            return await Task.detached {
                var seen = Set<String>(), out: [(String, String)] = []
                for word in g2p.phonemize(text).unknownWords where seen.insert(word.lowercased()).inserted {
                    out.append((word, g2p.phonemize(word).phonemes.trimmingCharacters(in: .whitespaces)))
                }
                return out.sorted { $0.0 < $1.0 }
            }.value
        } catch { return [] }
    }
}

/// Thread-safe cancellation flag polled by the synthesizer between sentences.
final class StreamCancel: Sendable {
    private let flag = Mutex(false)
    var isCancelled: Bool { flag.withLock { $0 } }
    func cancel() { flag.withLock { $0 = true } }
}

/// Toolbar control: which model, and whether it's ready.
struct ModelStatusControl: View {
    @Bindable var runtime: ModelRuntime

    var body: some View {
        Menu {
            Picker("Dialogue model", selection: $runtime.backend) {
                ForEach(DialogueBackendChoice.allCases) { b in
                    Label(b.title, systemImage: b.symbol).tag(b)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                statusDot
                Text(runtime.backend.title).lineLimit(1)
            }
        }
        .help("Dialogue model: \(runtime.status.label)")
        .accessibilityLabel("Dialogue model")
        .accessibilityValue("\(runtime.backend.title), \(runtime.status.label)")
        .task { await runtime.prepare() }
    }

    @ViewBuilder private var statusDot: some View {
        switch runtime.status {
        // Not a ProgressView: an indeterminate spinner in a toolbar item risks AppKit's
        // update-constraints loop (it already crashed a grouped Form row).
        case .loading: Image(systemName: "circle.dotted").foregroundStyle(.secondary).symbolEffect(.pulse)
        case .ready: Circle().fill(.green).frame(width: 7, height: 7)
        case .unavailable: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .idle: Circle().fill(.secondary).frame(width: 7, height: 7)
        }
    }
}
