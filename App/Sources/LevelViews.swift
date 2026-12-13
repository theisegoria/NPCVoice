import SwiftUI

// MARK: - Level sources

/// Anything that publishes a short history of audio levels (0...1, newest last): speech
/// playback (`SpeechAudioEngine.levels`) today, the microphone in voice chat later.
@MainActor protocol LevelSource: AnyObject, Observable {
    var levels: [Float] { get }
}

/// A fixed-capacity level history.
@MainActor @Observable
final class LevelHistory: LevelSource {
    private(set) var levels: [Float]
    let capacity: Int

    init(capacity: Int = 96) {
        self.capacity = capacity
        levels = Array(repeating: 0, count: capacity)
    }

    func push(_ level: Float) {
        levels.removeFirst()
        levels.append(min(1, max(0, level)))
    }

    func reset() {
        if levels.contains(where: { $0 != 0 }) { levels = Array(repeating: 0, count: capacity) }
    }

    /// Latest level, smoothed over the last few frames.
    var current: Float { levels.suffix(4).reduce(0, +) / 4 }
}

// MARK: - Live waveform

/// Mirrored, rounded level bars drawn with Canvas; the newest level is on the right.
/// Feed it `LevelSource.levels` (speech output or microphone input).
struct LiveWaveformView: View {
    let levels: [Float]
    var tint: Color = .accentColor
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2
    var active = true
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { ctx, size in
            let step = barWidth + spacing
            let count = max(1, Int(size.width / step))
            let values = levels.suffix(count)
            let mid = size.height / 2
            var path = Path()
            for (i, v) in values.enumerated() {
                // Older bars (left) fade toward the baseline so motion reads right-to-left.
                let x = size.width - CGFloat(values.count - i) * step
                let h = max(barWidth, CGFloat(v) * size.height * 0.92)
                path.addRoundedRect(in: CGRect(x: x, y: mid - h / 2, width: barWidth, height: h),
                                    cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
            }
            let style: GraphicsContext.Shading = .linearGradient(
                Gradient(colors: [tint.opacity(contrast == .increased ? 0.8 : 0.25), tint]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
            ctx.fill(path, with: active ? style : .color(.secondary.opacity(0.35)))
        }
        .accessibilityElement()
        .accessibilityLabel("Audio level")
        .accessibilityValue(active ? "\(Int((levels.last ?? 0) * 100)) percent" : "Idle")
    }
}

/// Convenience: a waveform bound to any `LevelSource`.
struct LevelSourceWaveform<Source: LevelSource>: View {
    let source: Source
    var tint: Color = .accentColor
    var active = true
    var body: some View { LiveWaveformView(levels: source.levels, tint: tint, active: active) }
}

#Preview("Live waveform") {
    let levels: [Float] = (0..<96).map { i in Float(abs(sin(Double(i) / 5))) * Float(i) / 96 }
    return VStack(spacing: 16) {
        LiveWaveformView(levels: levels, tint: .indigo).frame(height: 44)
        LiveWaveformView(levels: levels, tint: .pink, active: false).frame(height: 24)
    }
    .padding()
    .frame(width: 360)
}
