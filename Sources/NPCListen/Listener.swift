// On-device voice input: Speech's SpeechAnalyzer + SpeechTranscriber (+ SpeechDetector in open
// mic), fed by the host (push) or by an AVAudioEngine input tap (capture).
//
// Control calls are queued and run in order on one worker, so a host may call them from any
// thread without waiting. Events arrive on `events` and on the optional event handler.
// Speech assets are only ever queried here; `installAssets` is the one call that downloads.
import AVFAudio
import CoreMedia
import Foundation
import Speech

public final class Listener: Sendable {
    public let configuration: ListenConfiguration
    /// Single-consumer stream of events (keeps the newest 512 if nobody reads it).
    public let events: AsyncStream<ListenEvent>

    private let commands: AsyncStream<Command>.Continuation
    private let eventContinuation: AsyncStream<ListenEvent>.Continuation
    private let handler: HandlerBox
    private let worker: Task<Void, Never>

    public init(configuration: ListenConfiguration = .init()) {
        self.configuration = configuration
        let (events, eventContinuation) = AsyncStream.makeStream(of: ListenEvent.self, bufferingPolicy: .bufferingNewest(512))
        self.events = events
        self.eventContinuation = eventContinuation
        let handler = HandlerBox()
        self.handler = handler
        let (stream, commands) = AsyncStream.makeStream(of: Command.self)
        self.commands = commands
        let engine = ListenEngine(configuration: configuration) { event in
            eventContinuation.yield(event)
            handler.call(event)
        }
        engine.captureSink = { [commands] samples, rate in commands.yield(.samples(samples, rate, fromCapture: true)) }
        worker = Task.detached(priority: .userInitiated) {
            for await command in stream { await engine.run(command) }
            await engine.run(.cancel)
        }
    }

    deinit {
        commands.yield(.cancel)
        commands.finish()
        eventContinuation.finish()
    }

    /// Also deliver events to `handler` (on the listener's worker; return quickly). nil removes it;
    /// once this returns, a previous handler is never called again.
    public func setEventHandler(_ handler: (@Sendable (ListenEvent) -> Void)?) { self.handler.set(handler) }

    /// Checks locale support and asset status and, when ready, pre-warms the analyzer. Never downloads.
    public func prepare() async -> ListenStatus {
        await withCheckedContinuation { commands.yield(.prepare($0)) }
    }

    /// Push-to-talk: starts a turn. Returns false in open-mic mode.
    @discardableResult public func begin() -> Bool { enqueue(.begin, if: !configuration.isOpenMic) }
    /// Push-to-talk: ends the turn; the final transcript (if any) and `speechEnded` follow.
    @discardableResult public func end() -> Bool { enqueue(.end, if: !configuration.isOpenMic) }
    /// Open mic: starts listening. Returns false in push-to-talk mode.
    @discardableResult public func start() -> Bool { enqueue(.begin, if: configuration.isOpenMic) }
    /// Open mic: stops listening, finishing a turn in progress.
    @discardableResult public func stop() -> Bool { enqueue(.end, if: configuration.isOpenMic) }
    /// Drops the current turn without a final transcript.
    public func cancel() { commands.yield(.cancel) }

    /// Mono float PCM at any rate (push source only). Ignored while not listening.
    @discardableResult public func push(samples: [Float], sampleRate: Double) -> Bool {
        guard configuration.source == .push, sampleRate > 0, !samples.isEmpty else { return false }
        commands.yield(.samples(samples, sampleRate, fromCapture: false))
        return true
    }

    /// Waits until every call made before it has been processed (including turn finalisation).
    public func idle() async { await withCheckedContinuation { commands.yield(.barrier($0)) } }

    private func enqueue(_ c: Command, if allowed: Bool) -> Bool {
        guard allowed else { return false }
        commands.yield(c)
        return true
    }

    // MARK: - Assets

    /// Asset status per locale identifier. A query only: nothing is reserved or downloaded.
    public static func assetStatus(locales: [String], fastResults: Bool = true) async -> [String: ListenStatus] {
        var out: [String: ListenStatus] = [:]
        for id in locales { out[id] = await ListenEngine.resolve(id, fastResults: fastResults).status }
        return out
    }

    /// Downloads and installs the speech assets for `locales` (reserving them for this app).
    /// For an explicit user action such as a Settings button; the SDK never calls it itself.
    public static func installAssets(locales: [String], fastResults: Bool = true,
                                     progress: (@Sendable (_ locale: String, _ fraction: Double) -> Void)? = nil) async throws {
        for id in locales {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: id)) else {
                throw ListenError("locale \(id) is not supported")
            }
            let transcriber = ListenEngine.makeTranscriber(locale: locale, fastResults: fastResults)
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
                progress?(id, 1); continue
            }
            let watcher = Task {
                guard let reporting = (request as AnyObject) as? ProgressReporting else { return }
                while !Task.isCancelled {
                    progress?(id, reporting.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { watcher.cancel() }
            try await request.downloadAndInstall()
            progress?(id, 1)
        }
    }
}

public struct ListenError: Error, CustomStringConvertible, Sendable {
    public let description: String
    init(_ d: String) { description = d }
}

enum Command: Sendable {
    case prepare(CheckedContinuation<ListenStatus, Never>)
    case begin, end, cancel
    case samples([Float], Double, fromCapture: Bool)
    case barrier(CheckedContinuation<Void, Never>)
}

private final class HandlerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (ListenEvent) -> Void)?
    func set(_ h: (@Sendable (ListenEvent) -> Void)?) { lock.withLock { handler = h } }
    // Called under the lock so `set(nil)` guarantees no later calls.
    func call(_ e: ListenEvent) { lock.withLock { handler?(e) } }
}

/// One transcriber result, reduced to Sendable values.
struct Piece: Sendable {
    var start: Double, end: Double, text: String, confidence: Double?, weight: Int
}

// MARK: - Engine

actor ListenEngine {
    let config: ListenConfiguration
    let emit: @Sendable (ListenEvent) -> Void
    nonisolated(unsafe) var captureSink: (@Sendable ([Float], Double) -> Void)?   // set once before use

    // Prepared analyzer (one per session; the next one is pre-warmed after each session).
    private var preparing: Task<ListenStatus, Never>?
    private var transcriber: SpeechTranscriber?
    private var detector: SpeechDetector?
    private var analyzer: SpeechAnalyzer?
    private var format: AVAudioFormat?
    private var resolvedLocale = ""

    // Session.
    private var listening = false
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AnalyzerInputConverter?
    private var sessionAnalyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
    private var detectorTask: Task<Void, Never>?
    private var capture: AVAudioEngine?
    private var time = 0.0                 // seconds of audio pushed this session
    private var lastResultAt = ContinuousClock.now

    // Turn.
    private var pieces: [Piece] = []
    private var turnFloor = 0.0
    private var turnActive = false
    private var lastActivity = 0.0
    private var pauseEmitted = false
    private var loudRun = 0.0
    private var lastPartial = ""
    private var levelSum = 0.0, levelCount = 0, levelSpan = 0.0

    init(configuration: ListenConfiguration, emit: @escaping @Sendable (ListenEvent) -> Void) {
        config = configuration
        self.emit = emit
    }

    func run(_ c: Command) async {
        switch c {
        case .prepare(let k): k.resume(returning: await ensurePrepared())
        case .begin: await open()
        case .end: await close(cancelled: false)
        case .cancel: await close(cancelled: true)
        case .samples(let s, let rate, let fromCapture):
            guard fromCapture == (config.source == .capture) else { return }
            await ingest(s, rate)
        case .barrier(let k): k.resume()
        }
    }

    // MARK: Preparation

    static func makeTranscriber(locale: Locale, fastResults: Bool) -> SpeechTranscriber {
        var reporting: Set<SpeechTranscriber.ReportingOption> = [.volatileResults]
        if fastResults { reporting.insert(.fastResults) }
        return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: reporting,
                                 attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    static func resolve(_ id: String, fastResults: Bool) async -> (status: ListenStatus, locale: Locale?) {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: id)) else {
            return (await SpeechTranscriber.supportedLocales.isEmpty ? .unavailable : .unsupportedLocale, nil)
        }
        switch await AssetInventory.status(forModules: [makeTranscriber(locale: locale, fastResults: fastResults)]) {
        case .installed: return (.ready, locale)
        case .supported: return (.assetsMissing, locale)
        case .downloading: return (.downloading, locale)
        case .unsupported: return (.unsupportedLocale, locale)
        @unknown default: return (.unavailable, locale)
        }
    }

    private func ensurePrepared() async -> ListenStatus {
        if let preparing { return await preparing.value }
        let task = Task { await self.prepareAnalyzer() }
        preparing = task
        let status = await task.value
        if status != .ready { preparing = nil }
        return status
    }

    private func prepareAnalyzer() async -> ListenStatus {
        let (status, locale) = await Self.resolve(config.locale, fastResults: config.fastResults)
        guard status == .ready, let locale else { return status }
        let t = Self.makeTranscriber(locale: locale, fastResults: config.fastResults)
        var modules: [any SpeechModule] = [t]
        var d: SpeechDetector?
        if config.isOpenMic {
            let det = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
            modules.insert(det, at: 0)
            d = det
        }
        let f: AVAudioFormat? = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules)
        guard let f else { return .unavailable }
        let a = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        do {
            if !config.vocabulary.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings = [.general: Array(config.vocabulary.prefix(100))]
                try await a.setContext(context)
            }
            try await a.prepareToAnalyze(in: f)
        } catch {
            emit(.error(message: "prepare: \(error.localizedDescription)"))
            return .unavailable
        }
        transcriber = t; detector = d; analyzer = a; format = f
        resolvedLocale = locale.identifier(.bcp47)
        return .ready
    }

    // MARK: Session

    private func open() async {
        guard !listening else { return }
        let status = await ensurePrepared()
        guard status == .ready, let analyzer, let transcriber, let format else {
            emit(.error(message: status == .assetsMissing
                ? "speech assets for \(config.locale) are not installed" : "listener not ready (\(status.rawValue))"))
            return
        }
        // This analyzer belongs to the session now; the next one is prepared after it.
        self.analyzer = nil; self.transcriber = nil; preparing = nil
        let det = detector; detector = nil

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        do { try await analyzer.start(inputSequence: stream) } catch {
            emit(.error(message: "start: \(error.localizedDescription)")); return
        }
        input = continuation
        converter = AnalyzerInputConverter(analyzerFormat: format)
        sessionAnalyzer = analyzer
        resetTurn(floor: 0)
        time = 0
        levelSum = 0; levelCount = 0; levelSpan = 0
        listening = true

        resultsTask = Task {
            do {
                for try await r in transcriber.results {
                    var weighted = 0.0, weight = 0
                    for run in r.text.runs {
                        guard let c = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] else { continue }
                        let n = r.text[run.range].characters.count
                        weighted += Double(c) * Double(n); weight += n
                    }
                    let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    self.handle(Piece(start: r.range.start.seconds, end: r.range.end.seconds, text: text,
                                      confidence: weight > 0 ? weighted / Double(weight) : nil, weight: weight))
                }
            } catch is CancellationError {
            } catch { self.emit(.error(message: "transcriber: \(error.localizedDescription)")) }
        }
        if let det {
            detectorTask = Task {
                // Detector results are advisory (Apple: they currently mostly carry VAD errors).
                do { for try await r in det.results where r.speechDetected { self.activity(r.range.end.seconds) } } catch {}
            }
        }
        if config.source == .capture { startCapture() }
    }

    private func close(cancelled: Bool) async {
        guard listening, let analyzer = sessionAnalyzer else { return }
        listening = false
        stopCapture()
        if let converter, let input, !cancelled, let tail = try? converter.flush() { tail.forEach { input.yield($0) } }
        input?.finish()
        if cancelled || time == 0 {
            await analyzer.cancelAndFinishNow()
            resultsTask?.cancel()
        } else {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
            catch { emit(.error(message: "finalize: \(error.localizedDescription)")) }
        }
        await resultsTask?.value
        detectorTask?.cancel()
        if !cancelled { emitFinal() }
        if turnActive { emit(.speechEnded(at: max(lastActivity, 0))) }
        input = nil; converter = nil; sessionAnalyzer = nil; resultsTask = nil; detectorTask = nil
        resetTurn(floor: 0)
        Task { _ = await self.ensurePrepared() }   // pre-warm the next session
    }

    // MARK: Audio

    private func ingest(_ samples: [Float], _ rate: Double) async {
        guard listening, let converter, let input else { return }
        // Level and energy-based activity, in 20 ms frames.
        let frame = max(1, Int(rate * 0.02))
        var i = 0
        while i < samples.count {
            let n = min(frame, samples.count - i)
            var sum = 0.0
            for k in i..<(i + n) { let v = Double(samples[k]); sum += v * v }
            let dur = Double(n) / rate
            let frameEnd = time + Double(i + n) / rate
            let db = Self.dbfs(sum / Double(n))
            levelSum += sum; levelCount += n; levelSpan += dur
            if levelSpan >= 0.05 {
                emit(.level(db: Self.dbfs(levelSum / Double(levelCount)), at: frameEnd))
                levelSum = 0; levelCount = 0; levelSpan = 0
            }
            if db > config.speechThresholdDB {
                loudRun += dur
                if turnActive { activity(frameEnd) }
                else if loudRun >= 0.15 { startTurn(at: frameEnd - loudRun); activity(frameEnd) }
            } else { loudRun = 0 }
            i += n
        }
        // Feed the analyzer.
        guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        do { for item in try converter.convert(buffer, at: nil) { input.yield(item) } }
        catch { emit(.error(message: "audio conversion: \(error.localizedDescription)")) }
        time += Double(samples.count) / rate
        await checkSilence()
    }

    static func dbfs(_ meanSquare: Double) -> Double { meanSquare > 0 ? max(-120, 10 * log10(meanSquare)) : -120 }

    // MARK: Turn logic

    private func startTurn(at t: Double) {
        guard !turnActive else { return }
        turnActive = true
        lastActivity = t
        pauseEmitted = false
        emit(.speechStarted(at: max(0, t)))
    }

    func activity(_ t: Double) {
        guard listening, t > lastActivity, t >= turnFloor else { return }
        lastActivity = t
        pauseEmitted = false
    }

    private func checkSilence() async {
        guard turnActive else { return }
        let gap = time - lastActivity
        if !pauseEmitted, gap >= config.pauseTime, gap < config.hangTime {
            pauseEmitted = true
            emit(.pause(silenceStart: lastActivity, at: time))
        }
        guard config.isOpenMic, gap >= config.hangTime, let analyzer = sessionAnalyzer else { return }
        // End of an open-mic turn: finalise what the analyzer has consumed, let the results land.
        do { try await analyzer.finalize(through: nil) } catch { emit(.error(message: "finalize: \(error.localizedDescription)")) }
        await settle()
        emitFinal()
        emit(.speechEnded(at: lastActivity))
        resetTurn(floor: lastActivity)
    }

    /// Waits (briefly) until results published by a finalize have been consumed.
    private func settle() async {
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(25))
            if ContinuousClock.now - lastResultAt > .milliseconds(60) { return }
        }
    }

    private func resetTurn(floor: Double) {
        pieces = []; turnFloor = floor; turnActive = false; pauseEmitted = false
        loudRun = 0; lastPartial = ""; lastActivity = floor
    }

    func handle(_ p: Piece) {
        lastResultAt = .now
        guard listening || sessionAnalyzer != nil, p.end > p.start || !p.text.isEmpty, p.start >= turnFloor - 0.01 else { return }
        // A newer result for a range replaces what overlaps it (an empty one revokes it).
        pieces.removeAll { $0.start < p.end && $0.end > p.start || $0.start >= p.start }
        if !p.text.isEmpty {
            pieces.append(p)
            pieces.sort { $0.start < $1.start }
            startTurn(at: p.start)   // also during end(): speechStarted always precedes final
            activity(p.end)
        }
        let text = turnText
        if text != lastPartial, let first = pieces.first, let last = pieces.last {
            lastPartial = text
            emit(.partial(text: text, audioRange: first.start...max(first.start, last.end)))
        }
    }

    private var turnText: String {
        let lang = Locale(identifier: config.locale).language.languageCode?.identifier ?? ""
        return pieces.map(\.text).joined(separator: ["ja", "zh", "th"].contains(lang) ? "" : " ")
    }

    private func emitFinal() {
        let text = turnText
        guard !text.isEmpty, let first = pieces.first, let last = pieces.last else { return }
        let w = pieces.reduce(0) { $0 + $1.weight }
        let c = w > 0 ? pieces.reduce(0.0) { $0 + ($1.confidence ?? 0) * Double($1.weight) } / Double(w) : nil
        emit(.final(text: text, confidence: c, locale: resolvedLocale.isEmpty ? config.locale : resolvedLocale,
                    audioRange: first.start...max(first.start, last.end)))
    }

    // MARK: Capture (never used by tests)

    private func startCapture() {
        let engine = AVAudioEngine()
        let node = engine.inputNode
        do {
            if config.isOpenMic { try node.setVoiceProcessingEnabled(true) }
            let sink = captureSink
            let rate = node.outputFormat(forBus: 0).sampleRate
            try node.installAudioTap(onBus: 0, bufferSize: AVAudioFrameCount(max(1024, rate * 0.1)), format: nil) { readOnly, _ in
                let buffer = AVAudioPCMBuffer(copying: readOnly)
                guard let data = buffer.floatChannelData?[0] else { return }
                let samples = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
                sink?(samples, buffer.format.sampleRate)
            }
            engine.prepare()
            try engine.start()
            capture = engine
        } catch {
            node.removeTap(onBus: 0)
            emit(.error(message: "capture: \(error.localizedDescription)"))
        }
    }

    private func stopCapture() {
        guard let capture else { return }
        capture.inputNode.removeTap(onBus: 0)
        capture.stop()
        self.capture = nil
    }
}
