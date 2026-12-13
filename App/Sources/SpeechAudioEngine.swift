import AVFAudio
import NPCSpeech
import Observation
import Synchronization

/// The app's single audio graph:
///
///     AVAudioPlayerNode (24 kHz mono, scheduled chunk by chunk)
///        └─► mainMixerNode (sample-rate conversion to the device) ─► outputNode
///              ▲ level tap on the player's output bus (feeds `levels`)
///     inputNode ── (seam, never started here; see `prepareMicrophoneInput`)
///
/// Streamed speech is scheduled as each `SpokenChunk` arrives, so playback starts after the
/// first sentence. `stop()` flushes every scheduled buffer (AVAudioPlayerNode.stop) and bumps
/// the generation so late completion handlers from the old utterance are ignored.
///
/// Nothing is constructed until the first buffer is scheduled: creating views, previews or
/// tests never touches the audio hardware. SwiftUI previews and `-NPCVoiceMuteAudio 1` (or
/// `NPCVOICE_MUTE_AUDIO=1`) never start the engine at all; the clock still advances so the
/// waveform/mouth views can be exercised silently.
@MainActor @Observable
final class SpeechAudioEngine {
    /// Recent output levels (0...1), newest last, for `LiveWaveformView`.
    let levels = LevelHistory(capacity: 96)
    /// True from the first scheduled buffer until the last one has played (or `stop()`).
    private(set) var isPlaying = false
    /// Seconds since the start of the current utterance, as heard (drives the viseme mouth).
    private(set) var playbackTime: Double = 0
    /// The current utterance's viseme track (line-relative times), grown as chunks arrive.
    private(set) var visemes: [VisemeSegment] = []
    /// Total scheduled duration of the current utterance.
    private(set) var scheduledDuration: Double = 0

    // Lazily built graph (no hardware access before the first schedule).
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var player: AVAudioPlayerNode?
    @ObservationIgnored private var connectedRate: Double = 0
    @ObservationIgnored private let meter = Meter()

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var outstanding = 0          // buffers scheduled, not yet played back
    @ObservationIgnored private var schedulingFinished = false
    @ObservationIgnored private var onFinish: (() -> Void)?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var silentStart: ContinuousClock.Instant?

    /// Previews and the quiet-space switch never open the output device.
    static var isMuted: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCODE_RUNNING_FOR_PREVIEWS"] == "1" || env["NPCVOICE_MUTE_AUDIO"] == "1"
            || UserDefaults.standard.bool(forKey: "NPCVoiceMuteAudio")
    }

    // MARK: Utterances

    /// Starts a new utterance, interrupting the current one. Returns its generation token;
    /// pass it to `schedule` / `finishScheduling` so stale chunks are dropped.
    @discardableResult
    func begin(onFinish: (() -> Void)? = nil) -> Int {
        stop()
        generation += 1
        self.onFinish = onFinish
        schedulingFinished = false
        visemes = []
        scheduledDuration = 0
        playbackTime = 0
        return generation
    }

    /// Schedules one streamed chunk (mono float PCM at the chunk's rate).
    func schedule(_ chunk: SpokenChunk, generation token: Int) {
        guard token == generation else { return }
        visemes += chunk.visemes
        enqueue(chunk.pcm, sampleRate: chunk.sampleRate, token: token)
    }

    /// Plays a whole synthesized line (Voice Lab's Play) as a single utterance.
    func play(_ line: SpokenLine, onFinish: (() -> Void)? = nil) {
        let token = begin(onFinish: onFinish)
        visemes = line.visemes
        enqueue(line.pcm, sampleRate: line.sampleRate, token: token)
        finishScheduling(generation: token)
    }

    /// No more chunks will arrive for this utterance; it ends when the last buffer has played.
    func finishScheduling(generation token: Int) {
        guard token == generation else { return }
        schedulingFinished = true
        if outstanding == 0 { finish() }
    }

    /// Interrupt: flushes every scheduled buffer and silences output immediately.
    func stop() {
        generation += 1
        player?.stop()          // clears all scheduled buffers, resets the node's sample time
        outstanding = 0
        let wasPlaying = isPlaying
        isPlaying = false
        clockTask?.cancel(); clockTask = nil
        silentStart = nil
        levels.reset()
        meter.reset()
        engine?.pause()         // release the hardware while idle (power)
        if wasPlaying { let done = onFinish; onFinish = nil; done?() } else { onFinish = nil }
    }

    // MARK: Graph

    private func enqueue(_ pcm: [Float], sampleRate: Double, token: Int) {
        guard !pcm.isEmpty else { return }
        scheduledDuration += Double(pcm.count) / sampleRate
        outstanding += 1
        startClockIfNeeded()
        if Self.isMuted {
            // Silent mode: advance a wall clock instead of the player's sample clock.
            if silentStart == nil { silentStart = .now }
            meter.feed(pcm)
            let seconds = scheduledDuration
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds - (self?.playbackTime ?? 0)))
                self?.bufferPlayedBack(token: token)
            }
            return
        }
        guard let player = preparePlayer(sampleRate: sampleRate),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count)) else {
            outstanding -= 1; return
        }
        buffer.frameLength = AVAudioFrameCount(pcm.count)
        pcm.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: pcm.count)
        }
        // Called on an audio thread once the buffer has been heard (or the player stopped).
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.bufferPlayedBack(token: token) }
        }
        if !player.isPlaying {
            do { try player.playAudio() } catch { outstanding -= 1 }
        }
    }

    private func preparePlayer(sampleRate: Double) -> AVAudioPlayerNode? {
        let engine = self.engine ?? AVAudioEngine()
        let player = self.player ?? AVAudioPlayerNode()
        if self.engine == nil {
            engine.attach(player)
            self.engine = engine; self.player = player
        }
        if connectedRate != sampleRate, let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) {
            player.removeTap(onBus: 0)
            do {
                try engine.connectNode(player, to: engine.mainMixerNode, format: format)
                // 100 ms is the smallest tap buffer AVFAudio supports; the UI clock smooths it.
                try player.installAudioTap(onBus: 0, bufferSize: AVAudioFrameCount(sampleRate * 0.1), format: format,
                                           tapProvider: Self.tapBlock(meter))
            } catch { return nil }
            connectedRate = sampleRate
        }
        if !engine.isRunning {
            do { try engine.start() } catch { return nil }
        }
        return player
    }

    /// Built outside the main actor so the closure isn't main-actor isolated: AVFAudio calls
    /// it on a realtime thread. It only writes peak/RMS into a lock-protected `Meter`.
    nonisolated private static func tapBlock(_ meter: Meter) -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
        { buffer, _ in
            guard case .float(let samples) = buffer.channelData(0) else { return }
            samples.withUnsafeBufferPointer { meter.feed($0) }
        }
    }

    private func bufferPlayedBack(token: Int) {
        guard token == generation else { return }
        outstanding = max(0, outstanding - 1)
        if outstanding == 0 && schedulingFinished { finish() }
    }

    private func finish() {
        isPlaying = false
        clockTask?.cancel(); clockTask = nil
        silentStart = nil
        playbackTime = scheduledDuration
        levels.reset()
        engine?.pause()
        let done = onFinish; onFinish = nil
        done?()
    }

    /// ~60 Hz main-actor clock while playing: player time → `playbackTime`, meter → `levels`.
    private func startClockIfNeeded() {
        isPlaying = true
        guard clockTask == nil else { return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        if let start = silentStart {
            let d = ContinuousClock.now - start
            playbackTime = min(scheduledDuration, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
            levels.push(meter.syntheticLevel(at: playbackTime))
            return
        }
        if let player, let nodeTime = player.lastRenderTime, let t = player.playerTime(forNodeTime: nodeTime) {
            playbackTime = min(scheduledDuration, max(0, Double(t.sampleTime) / t.sampleRate))
        }
        levels.push(meter.take())
    }

    // MARK: - Microphone seam (NOT started by this file)
    //
    // Voice chat will capture the microphone on THIS engine so the system echo canceller
    // can subtract our own speech output. Voice processing must be enabled while the
    // engine is stopped; it reconfigures both the input and output I/O units.
    //
    // The main session wires this after Sources/NPCListen lands:
    //   let input = try audio.prepareMicrophoneInput()
    //   input.installTap(onBus: 0, bufferSize: …, format: input.outputFormat(forBus: 0), block: …)
    //   try audio.startMicrophone()
    //
    // Touching `engine.inputNode` instantiates the input unit, so nothing here runs until
    // these are called explicitly. Requires NSMicrophoneUsageDescription (Info.plist).

    /// Prepares the engine's input node with echo cancellation. Does not start capture.
    func prepareMicrophoneInput(voiceProcessing: Bool = true) throws -> AVAudioInputNode {
        stop()
        let engine = self.engine ?? AVAudioEngine()
        if self.engine == nil {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            self.engine = engine; self.player = player
        }
        engine.stop()
        let input = engine.inputNode
        if input.isVoiceProcessingEnabled != voiceProcessing { try input.setVoiceProcessingEnabled(voiceProcessing) }
        connectedRate = 0      // the output unit was reconfigured; reconnect the player on next use
        return input
    }

    /// Starts the engine for capture (after `prepareMicrophoneInput` and a tap are in place).
    func startMicrophone() throws {
        guard !Self.isMuted, let engine else { return }
        if !engine.isRunning { try engine.start() }
    }

    /// Feeds microphone levels into a history so the voice-chat UI can share the meter view.
    nonisolated static func level(of samples: UnsafeBufferPointer<Float>) -> Float { Meter.level(of: samples) }
}

/// Lock-protected peak/RMS accumulator shared between the audio thread and the main actor.
final class Meter: Sendable {
    private struct State { var peak: Float = 0; var rms: Float = 0; var history: [Float] = [] }
    private let state = Mutex(State())

    nonisolated static func level(of samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0, peak: Float = 0
        for s in samples { sum += s * s; peak = max(peak, abs(s)) }
        let rms = (sum / Float(samples.count)).squareRoot()
        // Perceptual-ish: -50…0 dBFS → 0…1, weighted toward RMS.
        let db = 20 * log10(max(1e-5, 0.7 * rms + 0.3 * peak))
        return min(1, max(0, (db + 50) / 50))
    }

    func feed(_ samples: UnsafeBufferPointer<Float>) {
        let level = Self.level(of: samples)
        state.withLock { $0.peak = max($0.peak, level) }
    }

    /// Silent mode: precompute a level envelope (20 ms windows) from the scheduled PCM.
    func feed(_ pcm: [Float]) {
        let window = 480
        var out: [Float] = []
        pcm.withUnsafeBufferPointer { all in
            var i = 0
            while i < all.count {
                let n = min(window, all.count - i)
                out.append(Self.level(of: UnsafeBufferPointer(rebasing: all[i..<(i + n)])))
                i += n
            }
        }
        state.withLock { $0.history += out }
    }

    func syntheticLevel(at time: Double) -> Float {
        state.withLock { s in
            let i = Int(time / 0.02)
            return s.history.indices.contains(i) ? s.history[i] : 0
        }
    }

    /// Returns the peak since the last call, with a gentle release so the meter decays.
    func take() -> Float {
        state.withLock { s in
            let out = max(s.peak, s.rms * 0.82)
            s.rms = out
            s.peak = 0
            return out
        }
    }

    func reset() { state.withLock { $0 = State() } }
}
