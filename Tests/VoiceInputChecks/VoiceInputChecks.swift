import Foundation
import NPCListen
import Synchronization

private final class SyntheticInput: VoiceInputSource, Sendable {
    let status: ListenStatus
    let events: [ListenEvent]
    let log = Mutex<[String]>([])
    let handler = Mutex<(@Sendable (ListenEvent) -> Void)?>(nil)
    init(_ status: ListenStatus = .ready, _ events: [ListenEvent] = []) {
        self.status = status
        self.events = events
    }
    func prepare() async -> ListenStatus { status }
    func setEventHandler(_ f: (@Sendable (ListenEvent) -> Void)?) { handler.withLock { $0 = f } }
    func emit(_ event: ListenEvent) { handler.withLock { $0?(event) } }
    func begin() -> Bool { log.withLock { $0.append("begin") }; return true }
    func start() -> Bool { log.withLock { $0.append("start") }; return true }
    func end() -> Bool {
        log.withLock { $0.append("end") }
        for event in events { emit(event) }
        return true
    }
    func idle() async {}
    func cancel() { log.withLock { $0.append("cancel") } }
}

@main struct VoiceInputChecks {
    @MainActor static func until(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out waiting for voice session.")
    }

    @MainActor static func main() async throws {
        let final = ListenEvent.final(text: " こんにちは ", confidence: nil, locale: "ja-JP", audioRange: 0...1)
        var values = [VoiceInputSession.Update]()
        let source = SyntheticInput(.ready, [.partial(text: "こん", audioRange: 0...0.5), .level(db: -30, at: 0.3), final, final])
        let turn = VoiceInputSession(source: source, openMic: false)
        turn.start(authorize: { true }) { values.append($0) }
        try await until { turn.isActive }
        turn.release()
        try await until { !turn.isActive }
        precondition(values == [.ready, .partial("こん"), .level(0.5), .final("こんにちは")])
        precondition(source.log.withLock { $0.prefix(2) == ["begin", "end"] })

        for status in [ListenStatus.assetsMissing, .downloading, .unavailable, .unsupportedLocale, .ready] {
            let empty = SyntheticInput(status)
            let failed = VoiceInputSession(source: empty, openMic: false)
            values = []
            failed.start(authorize: { precondition(status == .ready); return false }) { values.append($0) }
            try await until { !values.isEmpty }
            guard case .failure = values.first else { fatalError("Missing error") }
            precondition(!empty.log.withLock { $0.contains("begin") })
        }
        let silent = VoiceInputSession(source: SyntheticInput(), openMic: false)
        values = []
        silent.start(authorize: { true }) { values.append($0) }
        try await until { silent.isActive }
        silent.release()
        try await until { !silent.isActive }
        precondition(values == [.ready, .empty])

        let open = SyntheticInput()
        let mic = VoiceInputSession(source: open, openMic: true)
        values = []
        mic.start(authorize: { true }) { values.append($0) }
        try await until { mic.isActive }
        open.emit(final)
        mic.cancel()
        open.emit(final)
        await Task.yield()
        precondition(values == [.ready] && open.log.withLock { $0.prefix(2) == ["start", "cancel"] })

        let broken = SyntheticInput()
        let failed = VoiceInputSession(source: broken, openMic: true)
        values = []
        failed.start(authorize: { true }) { values.append($0) }
        try await until { failed.isActive }
        broken.emit(.error(message: "input unavailable"))
        broken.emit(final)
        try await until { !failed.isActive }
        precondition(values == [.ready, .failure("input unavailable")])

        let early = VoiceInputSession(source: SyntheticInput(), openMic: false)
        early.start(authorize: { fatalError("Permission after release") }) { _ in fatalError("Stale update") }
        early.release()
        await Task.yield()
        print("PASS synthetic voice turns, silence, missing assets, denied permission, cancellation and late events")
    }
}
