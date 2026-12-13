import NPCKit
import NPCSpeech
import SwiftUI

// MARK: - Face parameters

/// Everything the vector face can express. Interpolates linearly (VectorArithmetic), so
/// emotion changes and lip shapes animate smoothly between any two states.
struct FaceParams: VectorArithmetic, Sendable {
    var mouthOpen: Double = 0       // 0 closed … 1 wide open
    var mouthWidth: Double = 1      // 0.6 pursed … 1.2 stretched
    var mouthRound: Double = 0      // 0 flat … 1 rounded ("oo")
    var mouthCurve: Double = 0      // -1 frown … 1 smile
    var smirk: Double = 0           // -1 left corner up … 1 right corner up
    var browTilt: Double = 0        // -1 inner ends up (sad) … 1 inner ends down (angry)
    var browRaise: Double = 0.2     // 0 low … 1 raised
    var eyeOpen: Double = 0.9       // 0 shut … 1.15 wide
    var gazeX: Double = 0           // -1 … 1
    var gazeY: Double = 0
    var nod: Double = 0             // 0 rest … 1 chin down

    static var zero: FaceParams {
        FaceParams(mouthOpen: 0, mouthWidth: 0, mouthRound: 0, mouthCurve: 0, smirk: 0, browTilt: 0,
                   browRaise: 0, eyeOpen: 0, gazeX: 0, gazeY: 0, nod: 0)
    }

    private var all: [Double] { [mouthOpen, mouthWidth, mouthRound, mouthCurve, smirk, browTilt, browRaise, eyeOpen, gazeX, gazeY, nod] }
    private init(_ v: [Double]) {
        (mouthOpen, mouthWidth, mouthRound, mouthCurve, smirk, browTilt) = (v[0], v[1], v[2], v[3], v[4], v[5])
        (browRaise, eyeOpen, gazeX, gazeY, nod) = (v[6], v[7], v[8], v[9], v[10])
    }
    init(mouthOpen: Double = 0, mouthWidth: Double = 1, mouthRound: Double = 0, mouthCurve: Double = 0, smirk: Double = 0,
         browTilt: Double = 0, browRaise: Double = 0.2, eyeOpen: Double = 0.9, gazeX: Double = 0, gazeY: Double = 0, nod: Double = 0) {
        self.mouthOpen = mouthOpen; self.mouthWidth = mouthWidth; self.mouthRound = mouthRound; self.mouthCurve = mouthCurve
        self.smirk = smirk; self.browTilt = browTilt; self.browRaise = browRaise; self.eyeOpen = eyeOpen
        self.gazeX = gazeX; self.gazeY = gazeY; self.nod = nod
    }

    static func + (a: FaceParams, b: FaceParams) -> FaceParams { FaceParams(zip(a.all, b.all).map(+)) }
    static func - (a: FaceParams, b: FaceParams) -> FaceParams { FaceParams(zip(a.all, b.all).map(-)) }
    mutating func scale(by rhs: Double) { self = FaceParams(all.map { $0 * rhs }) }
    var magnitudeSquared: Double { all.reduce(0) { $0 + $1 * $1 } }

    /// Replaces the mouth with a lip shape, keeping the emotion's corners (curve/smirk) softened.
    func speaking(_ m: MouthShape) -> FaceParams {
        var f = self
        f.mouthOpen = m.open
        f.mouthWidth = m.width
        f.mouthRound = m.round
        f.mouthCurve = mouthCurve * 0.5
        return f
    }
}

// MARK: - Emotions

extension Emotion {
    /// Resting expression for each of the 12 emotions.
    var face: FaceParams {
        switch self {
        case .neutral: FaceParams()
        case .happy: FaceParams(mouthOpen: 0.12, mouthWidth: 1.1, mouthCurve: 0.85, browRaise: 0.4, eyeOpen: 0.7)
        case .sad: FaceParams(mouthWidth: 0.9, mouthCurve: -0.6, browTilt: -0.8, browRaise: 0.35, eyeOpen: 0.6, gazeY: 0.5)
        case .angry: FaceParams(mouthWidth: 0.95, mouthCurve: -0.45, browTilt: 0.95, browRaise: 0, eyeOpen: 0.75)
        case .fear: FaceParams(mouthOpen: 0.3, mouthWidth: 0.9, mouthCurve: -0.25, browTilt: -0.55, browRaise: 0.9, eyeOpen: 1.12)
        case .surprise: FaceParams(mouthOpen: 0.65, mouthWidth: 0.75, mouthRound: 0.85, browRaise: 1, eyeOpen: 1.15)
        case .disgust: FaceParams(mouthOpen: 0.05, mouthWidth: 0.8, mouthCurve: -0.5, smirk: -0.4, browTilt: 0.45, browRaise: 0.1, eyeOpen: 0.55)
        case .contempt: FaceParams(mouthWidth: 0.95, mouthCurve: 0.1, smirk: 0.8, browTilt: 0.2, browRaise: 0.3, eyeOpen: 0.65, gazeX: -0.4)
        case .pain: FaceParams(mouthOpen: 0.25, mouthWidth: 1.1, mouthCurve: -0.6, browTilt: -0.65, browRaise: 0.4, eyeOpen: 0.22)
        case .exertion: FaceParams(mouthOpen: 0.3, mouthWidth: 1.2, mouthCurve: -0.2, browTilt: 0.7, browRaise: 0.05, eyeOpen: 0.35)
        case .concentration: FaceParams(mouthWidth: 0.75, mouthCurve: -0.1, browTilt: 0.5, browRaise: 0.05, eyeOpen: 0.6, gazeY: 0.3)
        case .fatigue: FaceParams(mouthOpen: 0.05, mouthWidth: 0.9, mouthCurve: -0.15, browTilt: -0.2, browRaise: 0.05, eyeOpen: 0.3, gazeY: 0.6)
        }
    }

    /// One hue per emotion (see App/DESIGN.md). System colours, so they adapt to dark mode
    /// and increased contrast.
    var tint: Color {
        switch self {
        case .neutral: .gray
        case .happy: .yellow
        case .sad: .blue
        case .angry: .red
        case .fear: .purple
        case .surprise: .cyan
        case .disgust: .green
        case .contempt: .brown
        case .pain: .pink
        case .exertion: .orange
        case .concentration: .indigo
        case .fatigue: .mint
        }
    }

    var displayName: String { rawValue.capitalized }
}

// MARK: - Visemes

/// Lip shape for a viseme: openness, width, rounding.
struct MouthShape: Equatable, Sendable {
    var open: Double, width: Double, round: Double
    static let rest = MouthShape(open: 0, width: 1, round: 0)

    func mixed(_ other: MouthShape, _ t: Double) -> MouthShape {
        MouthShape(open: open + (other.open - open) * t, width: width + (other.width - width) * t,
                   round: round + (other.round - round) * t)
    }
}

extension Viseme {
    var mouth: MouthShape {
        switch self {
        case .silence: .rest
        case .PP: MouthShape(open: 0, width: 0.92, round: 0)
        case .FF: MouthShape(open: 0.1, width: 1, round: 0)
        case .TH: MouthShape(open: 0.18, width: 1, round: 0)
        case .DD: MouthShape(open: 0.3, width: 1, round: 0)
        case .kk: MouthShape(open: 0.35, width: 0.95, round: 0)
        case .CH: MouthShape(open: 0.25, width: 0.8, round: 0.5)
        case .SS: MouthShape(open: 0.12, width: 1.05, round: 0)
        case .RR: MouthShape(open: 0.3, width: 0.8, round: 0.6)
        case .aa: MouthShape(open: 0.85, width: 1, round: 0.1)
        case .E: MouthShape(open: 0.5, width: 1.1, round: 0)
        case .ih: MouthShape(open: 0.35, width: 1.05, round: 0)
        case .oh: MouthShape(open: 0.6, width: 0.75, round: 0.8)
        case .ou: MouthShape(open: 0.35, width: 0.6, round: 1)
        case .Y: MouthShape(open: 0.3, width: 1, round: 0)
        }
    }
}

enum VisemeTrack {
    /// Mouth shape at `time`, weighted by dominance and blended into the next viseme over
    /// the last 45 ms of each segment (coarticulation), so the lips never snap.
    static func mouth(at time: Double, in track: [VisemeSegment]) -> MouthShape {
        guard let i = track.firstIndex(where: { time >= $0.start && time < $0.end }) else { return .rest }
        let seg = track[i]
        var shape = MouthShape.rest.mixed(seg.viseme.mouth, Double(min(1, max(0.35, seg.weight))))
        let blend = 0.045
        if seg.end - time < blend, i + 1 < track.count {
            let next = track[i + 1]
            let target = MouthShape.rest.mixed(next.viseme.mouth, Double(min(1, max(0.35, next.weight))))
            shape = shape.mixed(target, 1 - (seg.end - time) / blend)
        }
        return shape
    }
}

// MARK: - Rendering

/// A vector face: head disc, eyes with gaze, brows and a lip shape. Animatable, so changes
/// to `params` interpolate inside `withAnimation`.
struct VectorFace: View, @preconcurrency Animatable {
    var params: FaceParams
    var tint: Color = .accentColor
    var showHead = true

    var animatableData: FaceParams {
        get { params }
        set { params = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            Self.draw(params, in: &ctx, size: s, tint: tint, showHead: showHead)
        }
        .accessibilityHidden(true)
    }

    static func draw(_ p: FaceParams, in ctx: inout GraphicsContext, size s: CGFloat, tint: Color, showHead: Bool) {
        let ink = Color.black.opacity(0.74)
        let nodY = CGFloat(p.nod) * s * 0.05
        if showHead {
            let head = Path(ellipseIn: CGRect(x: -s / 2, y: -s / 2, width: s, height: s))
            ctx.fill(head, with: .linearGradient(
                Gradient(colors: [tint.mix(with: .white, by: 0.35), tint, tint.mix(with: .black, by: 0.15)]),
                startPoint: CGPoint(x: -s / 2, y: -s / 2), endPoint: CGPoint(x: s / 2, y: s / 2)))
            // Soft top highlight, a vector stand-in for a specular.
            ctx.fill(Path(ellipseIn: CGRect(x: -s * 0.3, y: -s * 0.46, width: s * 0.6, height: s * 0.28)),
                     with: .color(.white.opacity(0.18)))
        }
        // Eyes.
        let eyeY = -s * 0.06 + nodY
        let open = max(0.04, min(1.2, p.eyeOpen))
        for side in [-1.0, 1.0] {
            let cx = CGFloat(side) * s * 0.17
            let w = s * 0.085, h = s * 0.11 * CGFloat(open)
            if open < 0.18 {
                var lid = Path()
                lid.move(to: CGPoint(x: cx - w / 2, y: eyeY))
                lid.addQuadCurve(to: CGPoint(x: cx + w / 2, y: eyeY), control: CGPoint(x: cx, y: eyeY + s * 0.02))
                ctx.stroke(lid, with: .color(ink), style: StrokeStyle(lineWidth: max(1, s * 0.022), lineCap: .round))
            } else {
                ctx.fill(Path(ellipseIn: CGRect(x: cx - w / 2, y: eyeY - h / 2, width: w, height: h)), with: .color(.white.opacity(0.92)))
                let pr = min(w, h) * 0.36
                let px = cx + CGFloat(p.gazeX) * w * 0.22, py = eyeY + CGFloat(p.gazeY) * h * 0.2
                ctx.fill(Path(ellipseIn: CGRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2)), with: .color(ink))
            }
        }
        // Brows: inner ends tilt down (angry) or up (sad); the whole brow lifts with `browRaise`.
        let browY = -s * 0.19 - CGFloat(p.browRaise) * s * 0.06 + nodY
        for side in [-1.0, 1.0] {
            let inner = CGPoint(x: CGFloat(side) * s * 0.08, y: browY + CGFloat(p.browTilt) * s * 0.04)
            let outer = CGPoint(x: CGFloat(side) * s * 0.25, y: browY - CGFloat(p.browTilt) * s * 0.012)
            var brow = Path()
            brow.move(to: inner)
            brow.addQuadCurve(to: outer, control: CGPoint(x: (inner.x + outer.x) / 2, y: min(inner.y, outer.y) - s * 0.02))
            ctx.stroke(brow, with: .color(ink), style: StrokeStyle(lineWidth: max(1, s * 0.03), lineCap: .round))
        }
        // Mouth.
        let my = s * 0.2 + nodY * 0.6
        let round = CGFloat(p.mouthRound)
        let w = s * 0.3 * CGFloat(p.mouthWidth) * (1 - 0.35 * round)
        let h = s * 0.2 * CGFloat(max(0, p.mouthOpen))
        let curve = s * 0.07 * CGFloat(p.mouthCurve)
        let left = CGPoint(x: -w / 2, y: my - curve - CGFloat(max(0, -p.smirk)) * s * 0.04)
        let right = CGPoint(x: w / 2, y: my - curve - CGFloat(max(0, p.smirk)) * s * 0.04)
        var lips = Path()
        lips.move(to: left)
        // Upper lip lifts a little when open; rounding pulls the control points outward.
        lips.addCurve(to: right,
                      control1: CGPoint(x: -w * (0.25 + 0.2 * round), y: my - h * 0.45 - curve * 0.2),
                      control2: CGPoint(x: w * (0.25 + 0.2 * round), y: my - h * 0.45 - curve * 0.2))
        lips.addCurve(to: left,
                      control1: CGPoint(x: w * (0.25 + 0.2 * round), y: my + h * 0.75 + curve * 0.6),
                      control2: CGPoint(x: -w * (0.25 + 0.2 * round), y: my + h * 0.75 + curve * 0.6))
        lips.closeSubpath()
        if h > s * 0.012 {
            ctx.fill(lips, with: .color(Color(red: 0.35, green: 0.08, blue: 0.1).opacity(0.85)))
            // Teeth hint under the upper lip on wide vowels.
            if p.mouthOpen > 0.45 {
                ctx.clip(to: lips)
                ctx.fill(Path(CGRect(x: -w / 2, y: my - h * 0.5, width: w, height: h * 0.22)), with: .color(.white.opacity(0.8)))
            }
        }
        ctx.stroke(lips, with: .color(ink), style: StrokeStyle(lineWidth: max(1, s * 0.022), lineCap: .round, lineJoin: .round))
    }
}

// MARK: - Emotion glyph

/// Compact emotion indicator: a tinted vector face with the emotion's expression and an
/// intensity ring. Replaces the text-only "theatermasks" badge.
struct EmotionGlyph: View {
    let emotion: Emotion
    var intensity: Double = 1
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().stroke(emotion.tint.opacity(0.22), lineWidth: max(1.5, size * 0.09))
            Circle()
                .trim(from: 0, to: max(0.05, min(1, intensity)))
                .stroke(emotion.tint, style: StrokeStyle(lineWidth: max(1.5, size * 0.09), lineCap: .round))
                .rotationEffect(.degrees(-90))
            VectorFace(params: emotion.face, tint: emotion.tint)
                .padding(size * 0.14)
        }
        .frame(width: size, height: size)
        .animation(.smooth, value: emotion)
        .accessibilityElement()
        .accessibilityLabel("Emotion: \(emotion.displayName)")
        .accessibilityValue(intensity < 1 ? "\(Int(intensity * 100)) percent" : "")
    }
}

/// Emotion glyph with its name, for transcripts and tables.
struct EmotionBadge: View {
    let emotion: Emotion
    var body: some View {
        HStack(spacing: 5) {
            EmotionGlyph(emotion: emotion, size: 16)
            Text(emotion.rawValue)
        }
        .font(.caption.weight(.medium))
        .padding(.leading, 3).padding(.trailing, 8).padding(.vertical, 2)
        .background(emotion.tint.opacity(0.14), in: Capsule())
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Speaking face (viseme visualiser)

/// A face that lip-syncs to the current utterance: mouth shapes follow the viseme track at
/// the audio engine's playback clock, over the line's emotion. Pauses its timeline when idle.
struct SpeakingFace: View {
    let audio: SpeechAudioEngine
    var emotion: Emotion = .neutral
    var tint: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.12 : nil, paused: !audio.isPlaying)) { _ in
            let shape = audio.isPlaying ? VisemeTrack.mouth(at: audio.playbackTime, in: audio.visemes) : .rest
            VectorFace(params: emotion.face.speaking(audio.isPlaying ? shape : MouthShape(open: emotion.face.mouthOpen,
                                                                                            width: emotion.face.mouthWidth,
                                                                                            round: emotion.face.mouthRound)),
                       tint: tint)
        }
        .accessibilityElement()
        .accessibilityLabel(audio.isPlaying ? "Speaking" : "Silent")
    }
}

/// The viseme mouth alone, scrubbable by time (Voice Lab result panel).
struct VisemeMouthView: View {
    let visemes: [VisemeSegment]
    let time: Double
    var tint: Color = .indigo

    var body: some View {
        let m = VisemeTrack.mouth(at: time, in: visemes)
        VectorFace(params: FaceParams().speaking(m), tint: tint)
            .accessibilityElement()
            .accessibilityLabel("Mouth shape")
            .accessibilityValue(visemes.first { time >= $0.start && time < $0.end }?.viseme.rawValue ?? "rest")
    }
}

#Preview("Emotions") {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(84)), count: 4), spacing: 14) {
        ForEach(Emotion.allCases) { e in
            VStack(spacing: 6) {
                EmotionGlyph(emotion: e, intensity: 0.75, size: 44)
                Text(e.rawValue).font(.caption)
            }
        }
    }
    .padding()
}

#Preview("Visemes") {
    HStack(spacing: 10) {
        ForEach(Viseme.allCases, id: \.self) { v in
            VStack {
                VectorFace(params: FaceParams().speaking(v.mouth), tint: .teal).frame(width: 44, height: 44)
                Text(v.rawValue).font(.caption2)
            }
        }
    }
    .padding()
}
