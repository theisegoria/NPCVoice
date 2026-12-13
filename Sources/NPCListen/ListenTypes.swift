// Configuration, status and events of the on-device listener (NPCListen).
// Self-contained: Foundation only here, so the types can move to a shared library unchanged.
import Foundation

/// How a listener decides when the player's turn ends.
public enum ListenMode: Sendable, Equatable {
    /// The host calls `begin()` and `end()`; `end()` finalises the transcript.
    case pushToTalk
    /// Always listening between `start()` and `stop()`; a turn ends after `hangTime`
    /// seconds without speech.
    case openMic(hangTime: Double)
}

/// Where the audio comes from.
public enum ListenSource: String, Sendable, Codable, Equatable {
    /// The listener taps the default input device (AVAudioEngine; voice processing, i.e. echo
    /// cancellation, is on in open-mic mode).
    case capture
    /// The host pushes mono float PCM with `push(samples:sampleRate:)` (the engine owns capture).
    case push
}

public struct ListenConfiguration: Sendable, Equatable, Codable {
    /// BCP 47 locale ("en-US", "ja-JP").
    public var locale: String
    public var mode: ListenMode
    public var source: ListenSource
    /// Character, place and item names that should be recognised (at most ~100 short phrases).
    public var vocabulary: [String]
    /// Lower-latency, slightly less accurate results (SpeechTranscriber `.fastResults`).
    public var fastResults: Bool
    /// A silence this long inside a turn (shorter than the open-mic hang time) raises `.pause`.
    public var pauseTime: Double
    /// Frames louder than this (dBFS RMS) count as voice activity.
    public var speechThresholdDB: Double

    public init(locale: String = "en-US", mode: ListenMode = .pushToTalk, source: ListenSource = .push,
                vocabulary: [String] = [], fastResults: Bool = true, pauseTime: Double = 0.35,
                speechThresholdDB: Double = -45) {
        self.locale = locale; self.mode = mode; self.source = source; self.vocabulary = vocabulary
        self.fastResults = fastResults; self.pauseTime = pauseTime; self.speechThresholdDB = speechThresholdDB
    }

    public static let defaultHangTime = 0.8

    var isOpenMic: Bool { if case .openMic = mode { true } else { false } }
    var hangTime: Double { if case .openMic(let h) = mode { h } else { .infinity } }

    // JSON: {"locale","mode":"pushToTalk"|"openMic","hangTime","source":"push"|"capture",
    //        "vocabulary":[...],"fastResults","pauseTime","speechThresholdDB"}; every key optional.
    private enum Keys: String, CodingKey {
        case locale, mode, hangTime, source, vocabulary, fastResults, pauseTime, speechThresholdDB
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init()
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? locale
        let hang = try c.decodeIfPresent(Double.self, forKey: .hangTime) ?? Self.defaultHangTime
        switch try c.decodeIfPresent(String.self, forKey: .mode) ?? "pushToTalk" {
        case "pushToTalk": mode = .pushToTalk
        case "openMic":
            guard hang > 0 else { throw DecodingError.dataCorruptedError(forKey: .hangTime, in: c, debugDescription: "hangTime must be > 0") }
            mode = .openMic(hangTime: hang)
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .mode, in: c, debugDescription: "unknown mode '\(other)'")
        }
        source = try c.decodeIfPresent(ListenSource.self, forKey: .source) ?? source
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? []
        fastResults = try c.decodeIfPresent(Bool.self, forKey: .fastResults) ?? fastResults
        pauseTime = try c.decodeIfPresent(Double.self, forKey: .pauseTime) ?? pauseTime
        speechThresholdDB = try c.decodeIfPresent(Double.self, forKey: .speechThresholdDB) ?? speechThresholdDB
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(locale, forKey: .locale)
        switch mode {
        case .pushToTalk: try c.encode("pushToTalk", forKey: .mode)
        case .openMic(let h): try c.encode("openMic", forKey: .mode); try c.encode(h, forKey: .hangTime)
        }
        try c.encode(source, forKey: .source)
        try c.encode(vocabulary, forKey: .vocabulary)
        try c.encode(fastResults, forKey: .fastResults)
        try c.encode(pauseTime, forKey: .pauseTime)
        try c.encode(speechThresholdDB, forKey: .speechThresholdDB)
    }
}

/// Whether the listener can run. Nothing is ever downloaded implicitly.
public enum ListenStatus: String, Sendable, Codable, Equatable {
    case ready
    /// The locale is supported but its speech assets are not installed (see `Listener.installAssets`).
    case assetsMissing
    /// The system is downloading the assets.
    case downloading
    case unsupportedLocale
    /// SpeechTranscriber is not available on this device.
    case unavailable
}

/// Listener events. Times are seconds of audio since the current `begin()`/`start()`.
public enum ListenEvent: Sendable, Equatable {
    case speechStarted(at: Double)
    /// The turn's transcript so far (volatile; it may still change).
    case partial(text: String, audioRange: ClosedRange<Double>)
    /// The speaker stopped briefly inside a turn (`pauseTime`, shorter than the hang time).
    /// `silenceStart` is when the voice stopped, `at` when the pause was detected.
    case pause(silenceStart: Double, at: Double)
    /// The turn's finished transcript. `confidence` is 0-1 (nil if the model gave none).
    case final(text: String, confidence: Double?, locale: String, audioRange: ClosedRange<Double>)
    case speechEnded(at: Double)
    /// Input level, RMS dBFS, about every 50 ms while listening.
    case level(db: Double, at: Double)
    case error(message: String)

    public var type: String {
        switch self {
        case .speechStarted: "speechStarted"
        case .partial: "partial"
        case .pause: "pause"
        case .final: "final"
        case .speechEnded: "speechEnded"
        case .level: "level"
        case .error: "error"
        }
    }

    /// docs/schema/listen-event.schema.json
    public var json: String {
        var o: [String: Any] = ["type": type]
        switch self {
        case .speechStarted(let t): o["start"] = t
        case .partial(let text, let r): o["text"] = text; o["start"] = r.lowerBound; o["end"] = r.upperBound
        case .pause(let s, let t): o["start"] = s; o["end"] = t
        case .final(let text, let c, let l, let r):
            o["text"] = text; o["confidence"] = c ?? NSNull(); o["locale"] = l; o["start"] = r.lowerBound; o["end"] = r.upperBound
        case .speechEnded(let t): o["end"] = t
        case .level(let db, let t): o["db"] = db; o["time"] = t
        case .error(let m): o["message"] = m
        }
        let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
