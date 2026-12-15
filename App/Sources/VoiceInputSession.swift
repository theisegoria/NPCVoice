import Foundation
import NPCListen

/// Capture controls are isolated here so tests can exercise the full turn lifecycle
/// with synthetic events, without starting a recognizer or opening a device.
protocol VoiceInputSource: Sendable {
    func prepare() async -> ListenStatus
    func setEventHandler(_ handler: (@Sendable (ListenEvent) -> Void)?)
    func begin() -> Bool
    func start() -> Bool
    func end() -> Bool
    func idle() async
    func cancel()
}

extension Listener: VoiceInputSource {}

@MainActor
final class VoiceInputSession {
    enum Update: Equatable {
        case ready, partial(String), level(Float), final(String), empty, failure(String)
    }

    private let source: any VoiceInputSource
    private let openMic: Bool
    private var task: Task<Void, Never>?
    private(set) var isActive = false
    private var released = false
    private let events = AsyncStream.makeStream(of: ListenEvent.self)

    init(source: any VoiceInputSource, openMic: Bool) {
        self.source = source
        self.openMic = openMic
    }

    func start(authorize: @escaping @MainActor () async -> Bool,
               update: @escaping @MainActor (Update) -> Void) {
        guard task == nil, !released else { return }
        let (stream, continuation) = events
        source.setEventHandler { continuation.yield($0) }
        task = Task { [weak self, source, openMic] in
            defer { self?.cancel() }
            let status = await source.prepare()
            guard !Task.isCancelled else { return }
            if status != .ready {
                let message: String = switch status {
                case .assetsMissing: "Install the character’s language in System Settings before using Voice Chat."
                case .downloading: "Speech files are still downloading. Try again when they are ready."
                case .unsupportedLocale: "Speech recognition doesn’t support this character’s language."
                default: "On-device speech recognition is unavailable."
                }
                update(.failure(message))
                return
            }
            let granted = await authorize()
            guard !Task.isCancelled else { return }
            guard granted else {
                update(.failure("Allow microphone access for NPCVoice in System Settings."))
                return
            }
            guard openMic ? source.start() : source.begin() else {
                update(.failure("The microphone session could not start."))
                return
            }
            self?.isActive = true
            update(.ready)
            for await event in stream {
                guard !Task.isCancelled else { return }
                switch event {
                case .partial(let text, _): update(.partial(text))
                case .level(let db, _): update(.level(Float(max(0, min(1, (db + 60) / 60)))))
                case .error(let reason): update(.failure(reason)); return
                case .final(let text, _, _, _):
                    let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty { update(.final(line)); return }
                default: break
                }
            }
            if !Task.isCancelled { update(.empty) }
        }
    }

    func release() {
        guard !released, !openMic else { return }
        released = true
        guard isActive else { cancel(); return }
        _ = source.end()
        // A silent turn emits neither .final nor .speechEnded. Finish only
        // after the listener has delivered all events queued by end().
        Task { [source, continuation = events.continuation] in
            await source.idle()
            continuation.finish()
        }
    }

    func cancel() {
        released = true
        isActive = false
        guard let task else { return }
        self.task = nil
        task.cancel()
        source.setEventHandler(nil)
        source.cancel()
        events.continuation.finish()
    }

    deinit {
        guard let task else { return }
        task.cancel()
        source.setEventHandler(nil)
        source.cancel()
        events.continuation.finish()
    }
}
