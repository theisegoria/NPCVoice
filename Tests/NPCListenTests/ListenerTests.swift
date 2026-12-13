import Foundation
import Testing
@testable import NPCListen
import NPCSpeech

// NPCVOICE_MODELS overrides the checkout's copy (worktrees may hold Git LFS pointers only).
private let models = ProcessInfo.processInfo.environment["NPCVOICE_MODELS"].map { URL(filePath: $0) }
    ?? URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "third_party/models")
private let haveModels = FileManager.default.fileExists(atPath: models.appending(path: "kokoro-82m-coreml/KokoroDecoder.mlpackage").path)

@Suite("Listener JSON")
struct ListenJSONTests {
    @Test func configurationRoundTrips() throws {
        let json = #"{"locale":"ja-JP","mode":"openMic","hangTime":1.2,"source":"capture","vocabulary":["Marta","Harbor Town"],"fastResults":false}"#
        let c = try JSONDecoder().decode(ListenConfiguration.self, from: Data(json.utf8))
        #expect(c.locale == "ja-JP" && c.mode == .openMic(hangTime: 1.2) && c.source == .capture)
        #expect(c.vocabulary == ["Marta", "Harbor Town"] && !c.fastResults && c.pauseTime == 0.35)
        let back = try JSONDecoder().decode(ListenConfiguration.self, from: JSONEncoder().encode(c))
        #expect(back == c)
    }

    @Test func configurationDefaultsAndErrors() throws {
        let d = try JSONDecoder().decode(ListenConfiguration.self, from: Data("{}".utf8))
        #expect(d == ListenConfiguration())
        #expect(d.mode == .pushToTalk && d.source == .push && d.locale == "en-US" && d.fastResults)
        let open = try JSONDecoder().decode(ListenConfiguration.self, from: Data(#"{"mode":"openMic"}"#.utf8))
        #expect(open.mode == .openMic(hangTime: ListenConfiguration.defaultHangTime))
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ListenConfiguration.self, from: Data(#"{"mode":"always"}"#.utf8)) }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ListenConfiguration.self, from: Data(#"{"source":"radio"}"#.utf8)) }
    }

    private func object(_ e: ListenEvent) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(e.json.utf8)) as? [String: Any])
    }

    @Test func eventsEncodeToTheSchema() throws {
        var o = try object(.final(text: "Got a \"room\"?", confidence: 0.9, locale: "en-US", audioRange: 0.25...1.5))
        #expect(o["type"] as? String == "final" && o["text"] as? String == "Got a \"room\"?")
        #expect(o["confidence"] as? Double == 0.9 && o["locale"] as? String == "en-US")
        #expect(o["start"] as? Double == 0.25 && o["end"] as? Double == 1.5)
        o = try object(.final(text: "x", confidence: nil, locale: "ja-JP", audioRange: 0...1))
        #expect(o["confidence"] is NSNull)
        o = try object(.partial(text: "Got a", audioRange: 0.25...0.8))
        #expect(o["type"] as? String == "partial" && o["text"] as? String == "Got a" && o["end"] as? Double == 0.8)
        o = try object(.level(db: -32.5, at: 0.05))
        #expect(o["type"] as? String == "level" && o["db"] as? Double == -32.5 && o["time"] as? Double == 0.05)
        o = try object(.pause(silenceStart: 1.0, at: 1.4))
        #expect(o["type"] as? String == "pause" && o["start"] as? Double == 1.0 && o["end"] as? Double == 1.4)
        #expect(try object(.speechStarted(at: 0.3))["start"] as? Double == 0.3)
        #expect(try object(.speechEnded(at: 2.0))["end"] as? Double == 2.0)
        o = try object(.error(message: "no assets"))
        #expect(o["type"] as? String == "error" && o["message"] as? String == "no assets")
        #expect(Set(try object(.speechStarted(at: 0)).keys) == ["type", "start"])
    }

    @Test func modeGatesControlCalls() {
        let ptt = Listener(configuration: .init())
        #expect(!ptt.start() && !ptt.stop())
        let open = Listener(configuration: .init(mode: .openMic(hangTime: 0.8)))
        #expect(!open.begin() && !open.end())
        let capture = Listener(configuration: .init(source: .capture))
        #expect(!capture.push(samples: [0], sampleRate: 16000), "push is for the push source only")
    }
}

/// Error rate: word-level for space-separated languages, character-level otherwise (punctuation ignored).
func errorRate(reference: String, hypothesis: String, characters: Bool) -> Double {
    func tokens(_ s: String) -> [String] {
        let cleaned = String(s.lowercased().unicodeScalars.map {
            CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) ? " " : Character($0)
        })
        return characters ? cleaned.filter { !$0.isWhitespace }.map(String.init)
                          : cleaned.split(whereSeparator: \.isWhitespace).map(String.init)
    }
    let r = tokens(reference), h = tokens(hypothesis)
    guard !r.isEmpty else { return h.isEmpty ? 0 : 1 }
    var row = Array(0...h.count)
    for i in 1...r.count {
        var prev = row[0]; row[0] = i
        for j in stride(from: 1, through: h.count, by: 1) {
            let cur = row[j]
            row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (r[i - 1] == h[j - 1] ? 0 : 1))
            prev = cur
        }
    }
    return Double(row[h.count]) / Double(r.count)
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ListenEvent] = []
    func add(_ e: ListenEvent) { lock.withLock { items.append(e) } }
    var all: [ListenEvent] { lock.withLock { items } }
}

/// Pushes `samples` in 100 ms chunks (push-to-talk) and returns every event of the turn.
private func runTurn(_ listener: Listener, samples: [Float], rate: Double) async -> [ListenEvent] {
    let log = EventLog()
    listener.setEventHandler { log.add($0) }
    #expect(listener.begin())
    let chunk = Int(rate / 10)
    var i = 0
    while i < samples.count {
        listener.push(samples: Array(samples[i..<min(i + chunk, samples.count)]), sampleRate: rate)
        i += chunk
    }
    listener.end()
    await listener.idle()
    listener.setEventHandler(nil)
    return log.all
}

@Suite("Listener push round trip", .serialized)
struct ListenRoundTripTests {
    static let synth: SpeechSynthesizer? = haveModels ? try? SpeechSynthesizer(models: models) : nil

    func roundTrip(locale: String, text: String, voice: String, characters: Bool) async throws {
        let status = await Listener.assetStatus(locales: [locale])[locale] ?? .unavailable
        print("NPCListen: SpeechTranscriber assets for \(locale): \(status.rawValue)")
        guard status == .ready else {
            print("NPCListen: SKIPPED \(locale) round trip: speech assets are \(status.rawValue) (not installed; this test never downloads them)")
            return
        }
        guard let synth = Self.synth else { print("NPCListen: SKIPPED \(locale) round trip: speech models absent"); return }
        let line = try synth.speak(text, voice: voice)
        let listener = Listener(configuration: .init(locale: locale))
        #expect(await listener.prepare() == .ready)
        // 24 kHz in; the listener's AnalyzerInputConverter resamples to the analyzer's format.
        let samples = line.pcm + [Float](repeating: 0, count: Int(line.sampleRate * 0.4))
        let events = await runTurn(listener, samples: samples, rate: line.sampleRate)
        let errors = events.compactMap { if case .error(let m) = $0 { m } else { nil } }
        #expect(errors.isEmpty, "\(errors)")
        let finals = events.compactMap { e -> (String, Double?)? in if case .final(let t, let c, _, _) = e { (t, c) } else { nil } }
        #expect(finals.count == 1)
        let heard = finals.first?.0 ?? ""
        let rate = errorRate(reference: text, hypothesis: heard, characters: characters)
        print("NPCListen: \(locale) heard \"\(heard)\" (\(characters ? "CER" : "WER") \(String(format: "%.3f", rate)), confidence \(finals.first?.1.map { String(format: "%.2f", $0) } ?? "n/a"))")
        #expect(rate < 0.25, "heard \"\(heard)\"")
        #expect(events.contains { if case .partial = $0 { true } else { false } })
        #expect(events.contains { if case .level = $0 { true } else { false } })
        let started = events.firstIndex { if case .speechStarted = $0 { true } else { false } }
        let ended = events.lastIndex { if case .speechEnded = $0 { true } else { false } }
        let final = events.firstIndex { if case .final = $0 { true } else { false } }
        #expect(started != nil && ended != nil && final != nil)
        if let started, let ended, let final { #expect(started < final && final < ended) }
    }

    @Test func englishRoundTrip() async throws {
        try await roundTrip(locale: "en-US", text: "Evening. Got a room for the night?", voice: "am_michael", characters: false)
    }

    @Test func japaneseRoundTrip() async throws {
        try await roundTrip(locale: "ja-JP", text: "こんにちは、今日はいい天気ですね。", voice: "jf_alpha", characters: true)
    }

    @Test func silentPushToTalkEndsCleanly() async throws {
        let status = await Listener.assetStatus(locales: ["en-US"])["en-US"] ?? .unavailable
        let listener = Listener(configuration: .init(locale: "en-US"))
        let prepared = await listener.prepare()
        #expect(prepared == status)
        guard prepared == .ready else {
            // Without assets begin() reports an error event and nothing else happens.
            let events = await runTurn(listener, samples: [Float](repeating: 0, count: 16000), rate: 16000)
            #expect(events.allSatisfy { if case .error = $0 { true } else { false } })
            print("NPCListen: silent turn checked without assets (\(status.rawValue))")
            return
        }
        let events = await runTurn(listener, samples: [Float](repeating: 0, count: 16000), rate: 16000)
        #expect(!events.contains { if case .final = $0 { true } else { false } })
        #expect(!events.contains { if case .error = $0 { true } else { false } })
        #expect(!events.contains { if case .speechStarted = $0 { true } else { false } })
        #expect(events.contains { if case .level(let db, _) = $0 { db <= -119 } else { false } })
        // The listener is reusable after a turn.
        let again = await runTurn(listener, samples: [Float](repeating: 0, count: 8000), rate: 16000)
        #expect(!again.contains { if case .error = $0 { true } else { false } })
    }

    @Test func errorRateMetric() {
        #expect(errorRate(reference: "Got a room?", hypothesis: "got a room", characters: false) == 0)
        #expect(abs(errorRate(reference: "a b c d", hypothesis: "a x c", characters: false) - 0.5) < 1e-9)
        #expect(errorRate(reference: "今日は。", hypothesis: "今日は", characters: true) == 0)
    }
}
