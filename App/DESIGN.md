# NPCVoice — design note (macOS 27, Liquid Glass)

## Visual language

**Two layers.** Glass is the *control* layer; everything the author reads or edits is the
*content* layer and stays opaque.

- Glass (system): window toolbar, sidebar and inspector come from `NavigationSplitView`,
  `.toolbar` and `.inspector` — never faked with materials. Toolbar items are grouped with
  `ToolbarSpacer(.fixed)` so related items share one glass capsule.
- Glass (ours): only controls that float over content — the Playground composer, the voice
  chat control cluster, Voice Lab / Bake action groups. Grouped controls sit in a
  `GlassEffectContainer`; controls that appear/disappear (interrupt) carry a `glassEffectID`
  so they morph out of their neighbours. Buttons use `.glass` / `.glassProminent`.
- Content: transcripts, forms, tables, waveform panels use `background.secondary` cards or
  the window background. No glass on glass.
- Scroll views under floating controls use `scrollEdgeEffectStyle(.soft, for: .bottom)`.
- Accessibility: `floatingGlass(in:)` (Theme.swift) swaps glass for an opaque control fill
  under Reduce Transparency and adds a separator edge under Increase Contrast. Every
  animation checks Reduce Motion (timelines pause, nods are skipped, morphs become fades).
  System colours only, so light/dark and increased contrast adapt automatically.

**Typography.** SF Pro via text styles only: `title2.semibold` screen headers, `title3`
section heroes, `headline` group titles, `body`/`callout` content, `caption` metadata,
monospaced digits for timings, monospaced for phonemes/prompts. Rounded design only in
monograms.

**Spacing scale** (`Space`): 2 · 4 · 8 · 12 · 16 · 24 · 32. Radii (`Radius`): controls 10,
cards 16, floating bars 22 (continuous corners).

**Colour per emotion** (`Emotion.tint`, system colours):
neutral gray · happy yellow · sad blue · angry red · fear purple · surprise cyan ·
disgust green · contempt brown · pain pink · exertion orange · concentration indigo ·
fatigue mint. Each emotion also has a vector expression (`Emotion.face`), so colour is
never the only signal (Differentiate Without Colour).

Characters keep their stable hash tint (`CharacterProfile.tint`) everywhere: avatar mesh,
voice-chat face, waveform.

**Motion.** `.smooth` for state, `.snappy` for panels, `.bouncy` only for the glass
cluster morph and the hold-to-talk press. Faces interpolate (`FaceParams` is
`VectorArithmetic`). Live views (`TimelineView(.animation(paused:))`) pause when idle.

## Vector graphics (no bitmap assets)

| View | File | Notes |
|---|---|---|
| `LiveWaveformView`, `LevelSource`, `LevelHistory` | LevelViews.swift | Canvas level bars; any `LevelSource` (speech now, mic later) |
| `VectorFace`, `FaceParams` | VectorFace.swift | Canvas face: eyes + gaze, brows, lips; animatable |
| `SpeakingFace`, `VisemeMouthView`, `VisemeTrack` | VectorFace.swift | 15 visemes → lip shapes, 45 ms coarticulation blend, driven by the audio clock |
| `EmotionGlyph`, `EmotionBadge` | VectorFace.swift | 12 emotions: face + colour + intensity ring |
| `MonogramAvatar` | Illustrations.swift | MeshGradient from the character tint, used when no portrait |
| `EmptyStateView`, `Illustration`, `OnboardingHero` | Illustrations.swift | Compositions of shapes, faces and level bars |
| `ListeningFace`, `TurnStateIndicator`, `VoiceControls` | VoiceChat.swift | Voice chat shell |

## Per screen

- **Sidebar / window**: unchanged structure (system glass). Windows still open on World;
  `-NPCVoiceScreen` still applies after the delay. Monogram avatars use the mesh gradient.
- **Playground**: transcript scrolls under a floating glass composer; empty conversation
  shows an illustration; NPC lines show an `EmotionBadge`; while a line streams, its avatar
  becomes a lip-syncing `SpeakingFace` and a live waveform sits beside the bubble. Toolbar:
  character · model | speak/clear | Voice Chat / Game State (⌥⌘V / ⌥⌘I). The trailing panel
  switches between Game State and Voice Chat (`-NPCVoicePlaygroundPanel voice|state|none`).
- **Voice Chat (shell)**: listening face with reactions (nod, gaze, brow, "mm-hm" caption),
  turn-state indicator, live transcript, level meter, glass cluster (open mic · hold-to-talk
  · interrupt). Driven by `VoiceChatModel`; ships with `StubVoiceChatModel` (labelled
  "Preview").
- **Voice Lab**: glass Preview (streamed playback) + Synthesize (prominent); result panel
  has a viseme face next to the waveform with a playhead; glass Play/Export.
- **Bake**: illustrated empty state, emotion glyphs in the table, glass action group.
- **Onboarding**: animated vector hero (mesh gradient + cycling faces + voice bars), glass
  prominent Get Started.

## Audio

One `AVAudioEngine` (SpeechAudioEngine.swift): player node → main mixer → output, a level
tap on the player, streamed chunk scheduling, `stop()` flushes. Microphone seam on the same
engine (`prepareMicrophoneInput` with voice processing) is present but never called. The
engine is built lazily on first playback; previews and `-NPCVoiceMuteAudio 1` /
`NPCVOICE_MUTE_AUDIO=1` never open the output device.
