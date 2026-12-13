import NPCKit
import SwiftUI

// MARK: - Monogram avatar

/// Fallback avatar when a character has no portrait: a mesh gradient built from the
/// character's tint, a soft highlight and a rounded monogram. Pure vector, any size.
struct MonogramAvatar: View {
    let monogram: String
    let tint: Color
    var size: CGFloat

    var body: some View {
        ZStack {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.62, 0.42], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                tint.mix(with: .white, by: 0.45), tint.mix(with: .white, by: 0.25), tint,
                tint.mix(with: .white, by: 0.2), tint, tint.mix(with: .black, by: 0.12),
                tint, tint.mix(with: .black, by: 0.15), tint.mix(with: .black, by: 0.3),
            ])
            Text(monogram)
                .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: size * 0.03, y: size * 0.02)
                .minimumScaleFactor(0.5)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: max(0.5, size * 0.02)).blendMode(.plusLighter))
        .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
    }
}

// MARK: - Empty states

enum IllustrationKind { case conversation, bake, noCharacters, voiceLab }

/// Empty-state composition: vector illustration, title, message and an optional action.
struct EmptyStateView<Actions: View>: View {
    let kind: IllustrationKind
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: Space.l) {
            Illustration(kind: kind)
                .frame(width: 180, height: 132)
            VStack(spacing: Space.xs) {
                Text(title).font(.title3.weight(.semibold))
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            actions
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(kind: IllustrationKind, title: String, message: String) {
        self.init(kind: kind, title: title, message: message) { EmptyView() }
    }
}

/// Vector compositions built from shapes, the app's faces and level bars. No bitmaps.
struct Illustration: View {
    let kind: IllustrationKind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // Soft backdrop blob.
            Ellipse()
                .fill(RadialGradient(colors: [accent.opacity(0.22), accent.opacity(0)], center: .center, startRadius: 4, endRadius: 90))
                .scaleEffect(x: 1.3, y: 1)
            switch kind {
            case .conversation: conversation
            case .bake: bake
            case .noCharacters: noCharacters
            case .voiceLab: voiceLab
            }
        }
        .accessibilityHidden(true)
    }

    private var accent: Color {
        switch kind {
        case .conversation: .indigo
        case .bake: .orange
        case .noCharacters: .teal
        case .voiceLab: .pink
        }
    }

    private var conversation: some View {
        ZStack {
            BubbleShape(fromPlayer: false)
                .fill(Color.secondary.opacity(0.16))
                .frame(width: 96, height: 44)
                .overlay(LiveWaveformView(levels: Self.sampleLevels, tint: .indigo, barWidth: 2.5).padding(.horizontal, 14).padding(.vertical, 12))
                .offset(x: -26, y: -22)
            BubbleShape(fromPlayer: true)
                .fill(Color.accentColor.gradient)
                .frame(width: 70, height: 34)
                .overlay(HStack(spacing: 5) { ForEach(0..<3) { _ in Circle().fill(.white.opacity(0.85)).frame(width: 6, height: 6) } })
                .offset(x: 38, y: 26)
            VectorFace(params: Emotion.happy.face, tint: .indigo).frame(width: 40, height: 40).offset(x: -70, y: 30)
        }
    }

    private var bake: some View {
        ZStack {
            ForEach(0..<3) { i in
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
                    .overlay(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 5) {
                            Capsule().fill(Color.orange.opacity(0.7)).frame(width: 46, height: 5)
                            Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 74, height: 5)
                        }
                        .padding(.leading, 34)
                    }
                    .overlay(alignment: .leading) {
                        EmotionGlyph(emotion: [Emotion.happy, .angry, .surprise][i], size: 18).padding(.leading, 9)
                    }
                    .frame(width: 128, height: 36)
                    .offset(x: CGFloat(i - 1) * 8, y: CGFloat(i - 1) * 30)
            }
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.orange)
                .symbolEffect(.pulse, isActive: !reduceMotion)
                .offset(x: 70, y: -46)
        }
    }

    private var noCharacters: some View {
        HStack(spacing: -12) {
            VectorFace(params: Emotion.neutral.face, tint: .teal).frame(width: 54, height: 54)
            VectorFace(params: Emotion.surprise.face, tint: .purple).frame(width: 66, height: 66).zIndex(1)
            ZStack {
                Circle().strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [5, 4])).foregroundStyle(.secondary)
                Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary)
            }
            .frame(width: 54, height: 54)
            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
        }
    }

    private var voiceLab: some View {
        VStack(spacing: 10) {
            LiveWaveformView(levels: Self.sampleLevels + Self.sampleLevels.reversed(), tint: .pink, barWidth: 3)
                .frame(width: 150, height: 46)
            HStack(spacing: 6) {
                ForEach(["PP", "aa", "oh", "E", "SS"], id: \.self) { v in
                    Text(v).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 24, height: 14)
                        .background(Color.pink.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                }
            }
        }
    }

    static let sampleLevels: [Float] = (0..<24).map { i in Float(0.25 + 0.7 * abs(sin(Double(i) * 0.9) * cos(Double(i) * 0.31))) }
}

// MARK: - Onboarding hero

/// Welcome-sheet artwork: a slowly drifting mesh gradient behind three NPC faces whose
/// expressions cycle (happy, surprise, concentration), with a level-bar "voice" between them.
/// Static when Reduce Motion is on.
struct OnboardingHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            ZStack {
                backdrop(t)
                HStack(spacing: 18) {
                    face(.teal, cycle: [.happy, .neutral, .surprise], t: t, phase: 0)
                    LiveWaveformView(levels: Self.voice(t), tint: .white, barWidth: 3)
                        .frame(width: 110, height: 40)
                    face(.orange, cycle: [.concentration, .happy, .contempt], t: t, phase: 1.3)
                }
            }
        }
        .frame(height: 150)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card + 4, style: .continuous))
        .accessibilityHidden(true)
    }

    private func backdrop(_ t: Double) -> some View {
        let cx = Float(0.5 + 0.12 * sin(t * 0.5)), cy = Float(0.5 + 0.1 * cos(t * 0.4))
        let points: [SIMD2<Float>] = [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [cx, cy], [1, 0.5], [0, 1], [0.5, 1], [1, 1]]
        let dark: [Color] = [.indigo, .purple, .blue, .teal, .indigo, .purple, .blue, .pink, .indigo]
        let light: [Color] = [.teal, .indigo, .purple, .mint, .blue, .pink, .cyan, .indigo, .orange]
        return MeshGradient(width: 3, height: 3, points: points, colors: scheme == .dark ? dark : light)
            .opacity(scheme == .dark ? 0.85 : 0.75)
    }

    private static func voice(_ t: Double) -> [Float] {
        (0..<28).map { i -> Float in
            let x = Double(i)
            let v: Double = 0.2 + 0.75 * abs(sin(x * 0.7 + t * 3.0) * cos(x * 0.23 - t))
            return Float(v)
        }
    }

    private func face(_ tint: Color, cycle: [Emotion], t: Double, phase: Double) -> some View {
        let i = Int((t / 2.4 + phase).rounded(.down)) % cycle.count
        return VectorFace(params: cycle[max(0, i)].face, tint: tint)
            .frame(width: 64, height: 64)
            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
            .animation(.smooth(duration: 0.5), value: i)
    }
}

#Preview("Empty states") {
    VStack {
        EmptyStateView(kind: .conversation, title: "Start a conversation", message: "Say something, or trigger an event.")
        EmptyStateView(kind: .bake, title: "No Lines Yet", message: "Pick characters and situations, then Generate.")
    }
    .frame(width: 520, height: 640)
}

#Preview("Avatars and hero") {
    VStack(spacing: 20) {
        HStack { ForEach([Color.blue, .purple, .orange, .teal], id: \.self) { MonogramAvatar(monogram: "MB", tint: $0, size: 56) } }
        OnboardingHero().frame(width: 480)
    }
    .padding()
}
