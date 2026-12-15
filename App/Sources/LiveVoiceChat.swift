import AVFoundation
import NPCKit
import NPCListen
import SwiftUI

/// The recognizer is only started by an explicit hold or Open Mic action.
/// Stop listening during inference and playback so replies cannot feed back.
@MainActor @Observable
final class LiveVoiceChat: VoiceChatModel {
    let isLive = true
    private(set) var state: VoiceTurnState = .idle
    private(set) var partialTranscript = ""
    private(set) var isHoldingToTalk = false
    private(set) var notice: String?
    private(set) var npcEmotion: Emotion = .neutral
    private let input = LevelHistory()
    private weak var playground: PlaygroundModel?
    private var character: CharacterProfile?
    private var project: NPCProject?
    @ObservationIgnored private var session: VoiceInputSession?
    @ObservationIgnored private var reply: Task<Void, Never>?
    @ObservationIgnored private var speakingID: UUID?
    private var continuous = false

    var isOpenMic: Bool {
        get { continuous }
        set {
            guard newValue != continuous else { return }
            interrupt()
            continuous = newValue
            if newValue { listen() }
        }
    }
    var inputLevels: [Float] { input.levels }
    var speechAudio: SpeechAudioEngine? { playground?.runtime.audio }
    var outputLevels: [Float] { speechAudio?.levels.levels ?? [] }
    var reactions: AsyncStream<ListenerReaction> { AsyncStream { $0.finish() } }
    var transcript: [VoiceTranscriptEntry] {
        guard let playground, let character else { return [] }
        return playground.turns(for: character.id).compactMap { turn in
            switch turn.kind {
            case .player(let text): VoiceTranscriptEntry(id: turn.id, speaker: .player, text: text)
            case .npc(let result, _): VoiceTranscriptEntry(id: turn.id, speaker: .npc, text: result.line.text)
            default: nil
            }
        }
    }

    func configure(_ playground: PlaygroundModel, character: CharacterProfile, project: NPCProject) {
        interrupt()
        self.playground = playground
        self.character = character
        self.project = project
        npcEmotion = .neutral
    }

    func beginTalking() {
        guard !continuous, !isHoldingToTalk, state == .idle else { return }
        isHoldingToTalk = true
        listen()
    }

    func endTalking() {
        guard isHoldingToTalk else { return }
        isHoldingToTalk = false
        guard let session, session.isActive else { interrupt(); return }
        session.release()
    }

    func interrupt() {
        continuous = false
        isHoldingToTalk = false
        session?.cancel()
        session = nil
        reply?.cancel()
        reply = nil
        if let speakingID, playground?.runtime.speaking == speakingID { playground?.runtime.stopSpeaking() }
        speakingID = nil
        state = .idle
        input.reset()
        partialTranscript = ""
        notice = nil
    }

    private func fail(_ message: String) {
        interrupt()
        notice = message
    }

    private func listen() {
        guard let character, let playground, !playground.busy else {
            fail("Wait for the current reply before starting Voice Chat.")
            return
        }
        guard !SpeechAudioEngine.isMuted else {
            fail("Voice input is disabled in muted sessions.")
            return
        }
        if case .unavailable(let reason) = playground.runtime.status { fail(reason); return }
        let mode: ListenMode = continuous ? .openMic(hangTime: ListenConfiguration.defaultHangTime) : .pushToTalk
        let config = ListenConfiguration(locale: character.language == .japanese ? "ja-JP" : "en-US",
                                         mode: mode, source: .capture, vocabulary: [character.displayName])
        let turn = VoiceInputSession(source: Listener(configuration: config), openMic: continuous)
        session = turn
        notice = "Preparing on-device speech recognition…"
        turn.start(authorize: { await AVCaptureDevice.requestAccess(for: .audio) }) { [weak self] event in
            guard let self else { return }
            switch event {
            case .ready: state = .listening; notice = nil
            case .level(let level): input.push(level)
            case .partial(let text): partialTranscript = text
            case .empty: fail("No speech detected. Hold the button while you speak.")
            case .failure(let message): fail(message)
            case .final(let text): respond(to: text)
            }
        }
    }

    private func respond(to text: String) {
        session?.cancel()
        session = nil
        input.reset()
        partialTranscript = ""
        isHoldingToTalk = false
        guard let playground, let character, let project, !playground.busy else {
            fail("Another reply is in progress.")
            return
        }
        state = .thinking
        reply = Task { [weak self] in
            let turn = await playground.send(.player(text), to: character, in: project, fromVoice: true)
            guard !Task.isCancelled, let self else { return }
            guard let turn else { fail("Wait for the current reply and try again."); return }
            switch turn.kind {
            case .npc(let result, _):
                npcEmotion = result.line.emotion
                if playground.autoSpeak && result.status == .line {
                    state = .speaking
                    speakingID = turn.id
                    await playground.runtime.speak(result.line, id: turn.id)
                    while playground.runtime.speaking == turn.id && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    guard !Task.isCancelled else { return }
                    speakingID = nil
                    if case .unavailable(let reason) = playground.runtime.speechStatus { fail(reason); return }
                }
            case .error(let reason): fail(reason); return
            default: break
            }
            state = .idle
            if continuous { listen() }
        }
    }
}
