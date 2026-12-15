import NPCKit
import SwiftUI

// MARK: - Voice chat state

/// Turn-taking state of a spoken conversation.
enum VoiceTurnState: String, CaseIterable, Sendable {
    case idle, listening, thinking, speaking

    var title: String {
        switch self {
        case .idle: "Idle"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        }
    }

    var symbol: String {
        switch self {
        case .idle: "mic.slash"
        case .listening: "waveform"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        }
    }

    var tint: Color {
        switch self {
        case .idle: .secondary
        case .listening: .red
        case .thinking: .orange
        case .speaking: .accentColor
        }
    }
}

/// A listener reaction the NPC shows while the player is speaking.
struct ListenerReaction: Sendable, Equatable, Identifiable {
    enum Kind: Sendable, Equatable {
        case nod                               // head dip
        case gaze(x: Double, y: Double)        // look direction, -1…1
        case brow(Double)                      // brow raise, 0…1 (interest, surprise)
        case backchannel(String)               // short caption, e.g. "mm-hm"
        case emotion(Emotion)                  // listening expression change
    }
    var id = UUID()
    var kind: Kind
    var intensity: Double = 1
}

struct VoiceTranscriptEntry: Identifiable, Equatable, Sendable {
    enum Speaker: Sendable { case player, npc }
    var id = UUID()
    var speaker: Speaker
    var text: String
}

/// Shared by the live playground and silent design previews.
@MainActor protocol VoiceChatModel: AnyObject, Observable {
    /// Current turn state (idle → listening → thinking → speaking).
    var state: VoiceTurnState { get }
    /// Open mic: listen continuously with endpointing instead of hold-to-talk.
    var isOpenMic: Bool { get set }
    /// True while the hold-to-talk button (or Space) is held.
    var isHoldingToTalk: Bool { get }
    /// The recognizer's in-progress hypothesis for the current player turn.
    var partialTranscript: String { get }
    /// Finished turns, oldest first.
    var transcript: [VoiceTranscriptEntry] { get }
    /// Microphone level history (0…1, newest last), e.g. a `LevelHistory` fed from the input tap.
    var inputLevels: [Float] { get }
    /// Speech output level history. Real implementations return `audio.levels.levels`.
    var outputLevels: [Float] { get }
    /// The audio engine speaking the NPC's reply, for viseme lip-sync. Nil: mouth follows `outputLevels`.
    var speechAudio: SpeechAudioEngine? { get }
    /// Emotion of the NPC's current or last reply.
    var npcEmotion: Emotion { get }
    /// False for the stub, which the UI labels "Preview".
    var isLive: Bool { get }
    var notice: String? { get }
    /// Listener reactions while the player speaks. Each access returns a new subscription.
    var reactions: AsyncStream<ListenerReaction> { get }

    func beginTalking()       // hold-to-talk pressed
    func endTalking()         // hold-to-talk released: finalize the turn and respond
    func interrupt()          // stop the NPC (flush audio) or cancel the current turn
}

// MARK: - Stub

/// Visual-only stand-in: simulates a turn with fake levels, a typed-out transcript and
/// listener reactions. Never opens the microphone and never plays audio.
@MainActor @Observable
final class StubVoiceChatModel: VoiceChatModel {
    let notice: String? = nil
    private(set) var state: VoiceTurnState = .idle
    var isOpenMic = false {
        didSet {
            guard isOpenMic != oldValue else { return }
            if isOpenMic, state == .idle { startListening() } else if !isOpenMic, state == .listening { cancelAll(); state = .idle }
        }
    }
    private(set) var isHoldingToTalk = false
    private(set) var partialTranscript = ""
    private(set) var transcript: [VoiceTranscriptEntry] = []
    private let input = LevelHistory(capacity: 96)
    private let output = LevelHistory(capacity: 96)
    var inputLevels: [Float] { input.levels }
    var outputLevels: [Float] { output.levels }
    var speechAudio: SpeechAudioEngine? { nil }
    private(set) var npcEmotion: Emotion = .neutral
    var isLive: Bool { false }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<ListenerReaction>.Continuation] = [:]

    private static let playerLines = [
        "Evening. I'm looking for a room, and maybe some news about the harbour.",
        "Someone told me the lighthouse keeper hasn't been seen in days.",
    ]
    private static let npcLines: [(String, Emotion)] = [
        ("A room's three silver a night. As for news, you'll hear plenty if you keep your ears open.", .happy),
        ("Old Brannoc? Keep your voice down. Folk who ask about him tend to get noticed.", .fear),
    ]

    init(previewState: VoiceTurnState? = nil) {
        if let previewState {
            state = previewState
            transcript = [VoiceTranscriptEntry(speaker: .player, text: Self.playerLines[0]),
                          VoiceTranscriptEntry(speaker: .npc, text: Self.npcLines[0].0)]
            if previewState == .listening { partialTranscript = "Someone told me the lighthouse" }
            for i in 0..<96 {
                let v = Float(abs(sin(Double(i) / 4) * cos(Double(i) / 11)))
                if previewState == .listening { input.push(v) } else if previewState == .speaking { output.push(v) }
            }
        }
    }

    var reactions: AsyncStream<ListenerReaction> {
        let (stream, continuation) = AsyncStream<ListenerReaction>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.subscribers[id] = nil } }
        return stream
    }

    func beginTalking() {
        guard !isHoldingToTalk else { return }
        if state == .speaking || state == .thinking { interrupt() }
        isHoldingToTalk = true
        startListening()
    }

    func endTalking() {
        guard isHoldingToTalk else { return }
        isHoldingToTalk = false
        respond()
    }

    func interrupt() {
        cancelAll()
        partialTranscript = ""
        state = isOpenMic ? .listening : .idle
        if isOpenMic { startListening() }
    }

    // MARK: Simulation

    private func emit(_ r: ListenerReaction) { for c in subscribers.values { c.yield(r) } }

    private func cancelAll() {
        task?.cancel(); task = nil
        input.reset(); output.reset()
    }

    private func startListening() {
        cancelAll()
        state = .listening
        partialTranscript = ""
        let line = Self.playerLines[(transcript.count / 2) % Self.playerLines.count]
        let words = line.split(separator: " ").map(String.init)
        task = Task { [weak self] in
            var tick = 0, word = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard let self else { return }
                tick += 1
                let speaking = word < words.count
                let v = speaking ? Float(0.35 + 0.55 * abs(sin(Double(tick) * 0.45)) * Double.random(in: 0.6...1)) : Float.random(in: 0...0.06)
                self.input.push(v)
                if speaking, tick % 7 == 0 {
                    self.partialTranscript += (word == 0 ? "" : " ") + words[word]
                    word += 1
                    switch word {
                    case 3: self.emit(.init(kind: .gaze(x: 0.3, y: -0.1)))
                    case 5: self.emit(.init(kind: .nod))
                    case 7: self.emit(.init(kind: .backchannel("mm-hm")))
                    case 9: self.emit(.init(kind: .brow(0.8)))
                    case 11: self.emit(.init(kind: .nod)); self.emit(.init(kind: .gaze(x: 0, y: 0)))
                    default: break
                    }
                }
                // Open mic: endpoint a second after the last word.
                if self.isOpenMic, !self.isHoldingToTalk, word >= words.count, tick % 7 == 0 {
                    try? await Task.sleep(for: .milliseconds(900))
                    if !Task.isCancelled { self.respond() }
                    return
                }
            }
        }
    }

    private func respond() {
        let heard = partialTranscript.trimmingCharacters(in: .whitespaces)
        cancelAll()
        if !heard.isEmpty { transcript.append(VoiceTranscriptEntry(speaker: .player, text: heard)) }
        partialTranscript = ""
        state = .thinking
        let (reply, emotion) = Self.npcLines[(transcript.count / 2) % Self.npcLines.count]
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled else { return }
            self.npcEmotion = emotion
            self.state = .speaking
            for tick in 0..<70 {
                try? await Task.sleep(for: .milliseconds(40))
                if Task.isCancelled { return }
                self.output.push(Float(0.3 + 0.6 * abs(sin(Double(tick) * 0.6) * cos(Double(tick) * 0.17))))
            }
            self.transcript.append(VoiceTranscriptEntry(speaker: .npc, text: reply))
            self.output.reset()
            self.task = nil
            if self.isOpenMic { self.startListening() } else { self.state = .idle }
        }
    }
}

// MARK: - Panel

/// Voice chat panel with listening face with reactions, turn-state indicator, live transcript,
/// level meter and a floating glass control cluster (hold-to-talk, open mic, interrupt).
struct VoiceChatPanel: View {
    let model: any VoiceChatModel
    let character: CharacterProfile

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Space.l) {
                    if let notice = model.notice {
                        Text(notice).font(.callout).textSelection(.enabled)
                    }
                    if !model.isLive {
                        Label("Preview — not connected to the microphone", systemImage: "eye")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ListeningFace(model: model, character: character)
                        .frame(width: 132, height: 132)
                        .padding(.top, Space.s)
                    TurnStateIndicator(state: model.state)
                    VoiceTranscriptView(model: model, character: character)
                }
                .padding(Space.l)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Space.m) {
                    LiveWaveformView(levels: model.state == .speaking ? model.outputLevels : model.inputLevels,
                                     tint: model.state == .speaking ? character.tint : .red,
                                     active: model.state == .listening || model.state == .speaking)
                        .frame(height: 34)
                        .padding(.horizontal, Space.l)
                    VoiceControls(model: model)
                }
                .padding(.vertical, Space.m)
            }
        }
    }
}

/// The NPC's face while talking with the player: lip-syncs while speaking and shows
/// listener reactions (nod, gaze, brow, backchannel captions) while the player speaks.
struct ListeningFace: View {
    let model: any VoiceChatModel
    let character: CharacterProfile
    @State private var nod: Double = 0
    @State private var gaze = (x: 0.0, y: 0.0)
    @State private var brow: Double = 0
    @State private var listeningEmotion: Emotion = .neutral
    @State private var caption: String?
    @State private var captionTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            face
                .offset(y: nod * 3)
                .animation(.smooth(duration: 0.35), value: model.state)
            if let caption {
                Text(caption)
                    .font(.callout.weight(.medium).italic())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color(nsColor: .controlBackgroundColor), in: BubbleShape(fromPlayer: false))
                    .overlay(BubbleShape(fromPlayer: false).stroke(.separator, lineWidth: 0.5))
                    .offset(x: 46, y: -6)
                    .transition(.scale(scale: 0.6, anchor: .bottomLeading).combined(with: .opacity))
                    .accessibilityLabel("\(character.displayName): \(caption)")
            }
        }
        .task(id: ObjectIdentifier(model)) {
            for await reaction in model.reactions { apply(reaction) }
        }
        .onChange(of: model.state) {
            if model.state != .listening { withAnimation(.smooth) { gaze = (0, 0); brow = 0 } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(character.displayName), \(model.state.title)")
    }

    @ViewBuilder private var face: some View {
        if model.state == .speaking, let audio = model.speechAudio {
            SpeakingFace(audio: audio, emotion: model.npcEmotion, tint: character.tint)
        } else {
            VectorFace(params: params, tint: character.tint)
        }
    }

    private var params: FaceParams {
        var p = (model.state == .speaking ? model.npcEmotion : listeningEmotion).face
        switch model.state {
        case .listening:
            p.browRaise = max(p.browRaise, 0.3 + 0.5 * brow)   // attentive
            p.eyeOpen = max(p.eyeOpen, 0.95)
            p.gazeX = gaze.x; p.gazeY = gaze.y
        case .thinking:
            p.gazeX = 0.5; p.gazeY = -0.6                       // looks up and aside
            p.mouthCurve = min(p.mouthCurve, 0)
        case .speaking:
            // No viseme source (stub): open the mouth with the output level.
            let level = Double(model.outputLevels.suffix(3).reduce(0, +) / 3)
            p = p.speaking(MouthShape(open: level * 0.8, width: 1 - level * 0.1, round: 0.1))
        case .idle: break
        }
        p.nod = nod
        return p
    }

    private func apply(_ r: ListenerReaction) {
        switch r.kind {
        case .nod:
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.16)) { nod = r.intensity }
            withAnimation(.spring(duration: 0.45, bounce: 0.35).delay(0.18)) { nod = 0 }
        case .gaze(let x, let y):
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { gaze = (x, y) }
        case .brow(let v):
            withAnimation(.smooth(duration: 0.25)) { brow = v * r.intensity }
            withAnimation(.smooth(duration: 0.6).delay(0.9)) { brow = 0 }
        case .emotion(let e):
            withAnimation(.smooth) { listeningEmotion = e }
        case .backchannel(let text):
            captionTask?.cancel()
            withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0.4)) { caption = text }
            captionTask = Task {
                try? await Task.sleep(for: .seconds(1.4))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { caption = nil }
            }
        }
    }
}

/// idle → listening → thinking → speaking, with the current step highlighted.
struct TurnStateIndicator: View {
    let state: VoiceTurnState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Space.s) {
            HStack(spacing: 6) {
                Image(systemName: state.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.variableColor.iterative, isActive: !reduceMotion && (state == .listening || state == .speaking))
                    .symbolEffect(.pulse, isActive: !reduceMotion && state == .thinking)
                Text(state.title).contentTransition(.opacity)
            }
            .font(.headline)
            .foregroundStyle(state.tint)
            HStack(spacing: 4) {
                ForEach(VoiceTurnState.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == state ? s.tint : Color.secondary.opacity(0.25))
                        .frame(width: s == state ? 22 : 8, height: 4)
                }
            }
            .animation(.smooth, value: state)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Turn")
        .accessibilityValue(state.title)
    }
}

struct VoiceTranscriptView: View {
    let model: any VoiceChatModel
    let character: CharacterProfile

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if model.transcript.isEmpty && model.partialTranscript.isEmpty {
                Text("Hold the button (or press Space) and talk to \(character.displayName).")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
            ForEach(model.transcript) { e in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(e.speaker == .player ? "You" : character.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(e.speaker == .player ? Color.accentColor : character.tint)
                        .frame(width: 64, alignment: .leading)
                    Text(e.text).font(.callout).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
            if !model.partialTranscript.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("You").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor).frame(width: 64, alignment: .leading)
                    Text(model.partialTranscript + " …").font(.callout).italic().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("You, in progress: \(model.partialTranscript)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth, value: model.transcript)
    }
}

/// Floating glass control cluster. Hold-to-talk morphs out of / into the interrupt button.
struct VoiceControls: View {
    let model: any VoiceChatModel
    @Namespace private var glass
    @FocusState private var talkFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canInterrupt: Bool { model.state != .idle || model.isOpenMic || model.isHoldingToTalk }

    var body: some View {
        GlassEffectContainer(spacing: 18) {
            HStack(spacing: 14) {
                Button {
                    model.isOpenMic.toggle()
                } label: {
                    Image(systemName: model.isOpenMic ? "mic.fill" : "mic")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .tint(model.isOpenMic ? .red : nil)
                .controlSize(.large)
                .glassEffectID("openMic", in: glass)
                .help(model.isOpenMic ? "Open mic is on: talk freely (click to turn off)" : "Turn on open mic")
                .accessibilityLabel("Open mic")
                .accessibilityValue(model.isOpenMic ? "On" : "Off")

                holdToTalk
                    .disabled(model.isOpenMic || model.state == .thinking || model.state == .speaking)
                    .glassEffectID("talk", in: glass)

                if canInterrupt {
                    Button(role: .cancel) {
                        model.interrupt()
                    } label: {
                        Image(systemName: "stop.fill").frame(width: 22, height: 22)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .glassEffectID("interrupt", in: glass)
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Interrupt (Esc)")
                    .accessibilityLabel("Interrupt")
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .bouncy(duration: 0.4), value: canInterrupt)
    }

    private var holdToTalk: some View {
        let holding = model.isHoldingToTalk
        return Image(systemName: holding ? "waveform" : "mic.fill")
            .font(.system(size: 26, weight: .semibold))
            .symbolEffect(.variableColor.iterative, isActive: holding && !reduceMotion)
            .foregroundStyle(holding ? Color.white : Color.primary)
            .frame(width: 68, height: 68)
            .floatingGlass(in: Circle(), tint: holding ? .red : nil, interactive: true)
            .scaleEffect(holding && !reduceMotion ? 1.08 : 1)
            .animation(.bouncy(duration: 0.3), value: holding)
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 80, perform: {}, onPressingChanged: { pressing in
                if pressing { model.beginTalking() } else { model.endTalking() }
            })
            .focusable()
            .focused($talkFocused)
            .onKeyPress(.space, phases: [.down, .up]) { press in
                if press.phase == .down { model.beginTalking() } else if press.phase == .up { model.endTalking() }
                return .handled
            }
            .help("Hold to talk (or hold Space while focused)")
            .accessibilityElement()
            .accessibilityLabel(holding ? "Release to send" : "Hold to talk")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {   // VoiceOver can't hold: activate toggles talking.
                if model.isHoldingToTalk { model.endTalking() } else { model.beginTalking() }
            }
    }
}

#Preview("Voice chat — listening") {
    VoiceChatPanel(model: StubVoiceChatModel(previewState: .listening),
                   character: CharacterProfile(id: "mara", displayName: "Mara Bell", voice: "af_heart", language: .english))
        .frame(width: 340, height: 620)
}

#Preview("Voice chat — speaking") {
    VoiceChatPanel(model: StubVoiceChatModel(previewState: .speaking),
                   character: CharacterProfile(id: "brannoc", displayName: "Brannoc", voice: "am_fenrir", language: .english))
        .frame(width: 340, height: 620)
}
