# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Synesthia is a macOS-only SwiftUI + Metal music visualizer (`SDKROOT = macosx`, no iOS/Catalyst target). It captures audio (system audio via a Core Audio tap, mic/line-in via AVAudioEngine, or a local file), runs an FFT, and renders pluggable Metal visualizers. See README.md for the user-facing feature description and roadmap, and `docs/` for developer documentation (architecture, audio pipeline, rendering, plugin system, macOS integration).

Built with the Xcode 27.3 / Swift 6.4 toolchain, for **macOS 27 and Apple silicon
only** ([decision record 0004](docs/adr/0004-macos-27-and-apple-silicon-only.md)).
**Don't write a fallback for anything older**: no `#available`, no second code path for
another GPU, no Intel slice. `scripts/check-build.sh` fails an app that doesn't say 27.0
and arm64. Route all new chrome backgrounds through the `chromeGlass` modifier
(`Chrome/ChromeStyle.swift`) rather than calling `glassEffect`, so that the look of the chrome
stays in one place. Nothing catches that mistake.

## Architecture

```
Synesthia/
├── SynesthiaApp.swift            @main; WindowGroup + Settings scene (⌘,)
├── AppCommands.swift             The menu bar: every button of the pods, the jumps on the timeline,
│                                 and what the gallery does with the visualizer that is on. The
│                                 sliders are only in the options
├── AppState.swift                @Observable hub: source switching, transport, permissions status,
│                                 now-playing merge + the offer to connect a Player, the song on the
│                                 timeline and jumps in it, and which canvas is in front
├── PlaybackPolicy.swift          The decisions AppState makes, as a pure value: how a failed
│                                 start reads, what launch starts, how the welcome sheet ends
├── TransportPresentation.swift   What the menu and chrome *say* about the current source, plus
│                                 the one availability rule and which steps along the timeline this
│                                 Source has; pure, so it is assertable
├── PlayerIntegration.swift       The one place that knows whether this is a local build with
│                                 `PLAYER_INTEGRATION` (see Build configurations)
├── ContentView.swift             A window: the canvas, and CanvasControls over it
├── Chrome/                       What is over the canvas. Read "Over the canvas" in
│   │                             docs/macos-integration.md before changing it
│   ├── ChromeStyle.swift         `chromeGlass`, the shape of a pod, `.ink` and `.wash` (white that
│   │                             knows Increase Contrast) and the button styles
│   ├── CanvasChrome.swift        What is open and what has faded, one per window. When is up to
│   │                             ChromeIdle, a value that is told the time
│   ├── CanvasControls.swift      Lays all of it out: the pods or the gallery, the banner, the card
│   │                             for a missing permission
│   ├── SoundPod.swift            What is playing, its buttons, and the menu with the Sources
│   ├── HeardSong.swift           …its cover, its name and its timeline
│   ├── SongTimeline.swift        Where the marks are, and what a click means. Pure
│   ├── PicturePod.swift          The visualizer that is on, its options, full screen
│   ├── Gallery.swift             The gallery's keys (Gallery) and its layout (GalleryLayout, with
│   │                             GalleryGrid for the pictures). Pure
│   ├── GalleryView.swift         …and what it looks like
│   ├── Thumbnails.swift          The pictures of the visualizers, decoded off the main thread
│   ├── OptionsPanel.swift        The popover with the palette, the sliders and the switches
│   ├── Announcement.swift        What VoiceOver says by itself: every banner, the card, the gallery's keys
│   ├── ArtworkTile.swift         The cover, or a gradient in its place
│   └── PermissionCard.swift      Over a canvas that hears nothing for want of a permission
├── SettingsView.swift            App-wide Settings window: Normalize Loudness, Change with the
│                                 Music, the delay of the picture for the current output, the way to
│                                 the gallery, a switch for each Player and, with
│                                 `PLAYER_INTEGRATION`, those for Shazam and song memory
├── DirectorSettings.swift        Whether the Director is on, hidden visualizers and favorites, who is on
│                                 when the app opens, and what the first launch makes of 1.4's settings
├── WelcomeView.swift             First-run explainer: sources, permissions, System Settings links
├── WindowChrome.swift            Strips the title bar off the AppKit window, and fades its three buttons
│                                 with the rest of the chrome
├── Updater.swift                 Sparkle glue, `#if canImport(Sparkle)`; direct build only
├── Icon.icon                     App icon (Icon Composer); Release + Direct. `make app-icon` writes it
├── IconDebug.icon                …and this one, the same in blue; Debug only, excluded from ship
├── Resources/DemoLoop.m4a        The Demo Track, two minutes written by scripts/make_demo_loop.py
├── Resources/DemoLoop.songmap    …and its Song Map, written by `make demo-map` and never by hand
├── Resources/Thumbnails/         <id>.jpg of every visualizer, 640 × 400, written by
│                                 `make visualizers ARGS=--thumbnails`, for the gallery
├── Audio/
│   ├── AudioAnalyzer.swift       nonisolated, lock-guarded vDSP FFT → AudioSnapshot (64 bands,
│   │                             waveform, bass/mid/treble/level, beat envelope), and those of
│   │                             the last three seconds, with both channels of the sound beside
│   │                             the mix that it analyzes; slow auto-gain normalizes source
│   │                             loudness (Normalize Loudness toggle)
│   ├── SystemAudioTap.swift      The Mac's own sound, through a Core Audio tap: sound only,
│   │                             no screen recording. Read "System audio" in
│   │                             docs/audio-pipeline.md before changing it
│   ├── SystemAudioScope.swift    Everything or only the Players, and which tap each asks for
│   ├── TapWatch.swift            What a silent tap means: nothing to hear, a tap gone deaf, or
│   │                             no permission
│   ├── AudioSources.swift        AudioSourceKind, PrivacyPermission, the AudioSource interface,
│   │                             InputDeviceCapture, FileSource
│   ├── FileTags.swift            What a file says about itself: title, artist, album, cover
│   ├── LastFile.swift            The file from last time and its bookmark, looked for only when somebody
│   │                             wants it, off the main thread and without mounting anything
│   ├── FileDeck.swift            The engine behind a FileSource, on a queue of its own: starts it,
│   │                             replaces it when the Mac gets another output, and knows where in
│   │                             the file it is (`Playhead`)
│   ├── ListeningUnit.swift       An audio unit that shows a TapFeed what the speakers get, because
│   │                             an engine's own taps hand over 100 ms at a time
│   ├── SoundHardware.swift       The one place that asks which devices there are and how long they
│   │                             take, off the main thread. A protocol, so tests make some up
│   ├── WayToTheEar.swift         That, and what the user has added for this device
│   └── SoundIntake.swift         Where every Source puts its sound, mixed down: the Analyzer,
│                                 which gets left and right as well, and the SongListener where
│                                 the app listens for the beat, and the TrackRecorder
├── Song/                         Where the beat is, and what the song is doing. Read parts 3, 4
│   │                             and 6
│   │                             of docs/audio-pipeline.md
│   ├── SongListener.swift        Has Music Understanding read the last 16 seconds, again and
│   │                             again, in the background
│   ├── SongSound.swift           Those 16 seconds, mono at 16 kHz, in memory only
│   ├── Reading.swift             What comes of it, and the question to Music Understanding
│   ├── BeatClock.swift           One steady grid out of all Readings. A port of
│   │                             scripts/songs/beat_clock.py; change that first
│   ├── BeatCount.swift           The Count and the Pulses that visualizers get
│   ├── HitCount.swift            The same Count by the Hits, where nobody listens
│   ├── BeatGrid.swift            What the Beat Clock and a KnownSong have in common
│   ├── Levels.swift              How loud the sound and its bass were, before the automatic gain
│   ├── DropEar.swift             Drops, Builds and Energy; with FirstPlay.swift a port of
│   │                             scripts/songs/first_play.py; change that first
│   ├── FirstPlay.swift           …beat by beat, in a song without a map
│   ├── SongMap.swift             A whole song as a value and a property list. Has a version
│   ├── SongMapper.swift          Makes one of a file, or takes the one from the bundle, and is the
│   │                             other place that asks Music Understanding
│   ├── KnownSong.swift           A map and where in it the music is, and whether it is right
│   ├── SongFollower.swift        All of that → SongMoment, frame by frame. Takes the clock as a
│   │                             value, so tests and tools play songs through it
│   ├── FrameMoment.swift         Which moment of the sound a frame is about: what is heard when it
│   │                             is seen. `FrameTimer` never lets it go back
│   ├── SongMoment.swift          What visualizers get
│   ├── SongClock.swift           Asked once per frame; decides which Sources are listened to
│   └── SongOverlay.swift         `#if DEBUG`: all of it over the canvas (Debug ▸ Show Beat Clock)
├── Memory/                       `#if PLAYER_INTEGRATION`, all of it: songs that have played before.
│   │                             Read part 5 of docs/audio-pipeline.md
│   ├── SongMemory.swift          Runs it, and has the switch. Looks twice a second how things are
│   ├── PlayersWord.swift         What the Players say about a Track: where it is, and whether all of
│   │                             it was played. A value that is told the time
│   ├── TrackRecorder.swift       The sound of one Track, in memory only
│   ├── SongLearner.swift         Makes a SongMap and a signature of it, and has Readings check the map
│   ├── SongStore.swift           The files, the catalog made of them, and forgetting
│   ├── SongFinder.swift          Signatures and lookups with ShazamKit, and where tests come in
│   ├── SongRecognizer.swift      Two lookups in a row, or four. A value as well
│   ├── TrackOnTimeline.swift     Keeps the map of a Track on the timeline while it is paused
│   └── SongMemoryViews.swift     The section in Settings, and the offer above the pod
├── Music/
│   ├── CoverReader.swift         The colors of the cover that is showing, for the Palette Cover
│   ├── NowPlayingObserver.swift  MediaPlayer catalog (Music, Spotify), distributed-notification
│   │                             observers, userInfo dialect parsing, multi-player arbitration.
│   │                             ZERO permissions; in both targets
│   ├── PlayerRemote.swift        `#if MUSIC_APP_SOURCE`, like the next three: who is connected,
│   │                             buttons, position, covers. Read "Layer 3" in
│   │                             docs/macos-integration.md before changing it
│   ├── PlayerChannel.swift       Apple Events off the main thread, on queues per Player, with a
│   │                             limit on every wait. PlayerLine is where tests come in
│   ├── PlayerDialect.swift       Each Player's four-character codes, and how to read its answers
│   ├── PlayerRemoteError.swift   What the error numbers mean and what the user reads
│   ├── SpotifyCovers.swift       `#if PLAYER_INTEGRATION`: covers from i.scdn.co and nowhere else
│   ├── SongNames.swift           `#if PLAYER_INTEGRATION`, like the next: when to ask Shazam what no
│   │                             Player says, what becomes of the answer, and the switch. Read
│   │                             "Asking Shazam" in docs/macos-integration.md before changing it
│   └── ShazamCatalog.swift       Asks it, and makes signatures of a few seconds
└── Visualizers/
    ├── VisualizerCore.swift      Visualizer and VisualizerPipelines protocols,
    │                             VisualizerFrame, VisualizerDescriptor/Option, VizUniforms,
    │                             persisted VisualizerSettings,
    │                             makeRenderPipeline/makeComputePipeline
    ├── VisualizerRegistry.swift  The visualizers in the order of the menu and the gallery, one line
    │                             each, and their shortcuts. take-screenshots.sh reads it
    ├── Palettes.swift            The seven Palettes, on the CPU as in Shared.h
    ├── CoverColors.swift         Four colors out of a cover, always the same four
    ├── Afterglow.swift           The bands and levels, falling slowly: what anything large in a
    │                             picture has to follow, or it flashes
    ├── ParticleSystem.swift      GPUParticleSystem: device-private ping-pong particle
    │                             buffers and GPU seed/step kernels. The sand of Cymatics is on it
    ├── Shared.h                  MSL's VizUniforms, palettes, the beat's helpers, noise, bandAt
    │                             and waveAt for any visualizer, bandAgo and sampleAt for the past
    │                             in MusicTextures, and what else more than one uses.
    │                             `static inline`, no entry points
    ├── Shared.metal              Entry points every pass can use: fullscreenVertex, the crossfade
    ├── <Name>.metal              Each visualizer's own shaders and kernels: Nebula, Ink, …
    ├── MetalVisualizerView.swift MetalRenderContext (optional), MTKView host, the frame loop:
    │                             occlusion pausing, drawable size, command buffer
    ├── CanvasTime.swift          What the Analyzer and the SongClock say about the moment at which
    │                             a frame of this canvas is seen. The frame loop asks nobody else
    ├── WayToTheGlass.swift       How long a frame takes to be seen, as the display says
    ├── Lineup.swift              Which visualizers are alive and which draw: the one on the canvas,
    │                             a crossfade, and the next one drawing along unseen before the
    │                             Director brings it on. Testable, takes clock and canvas as values
    ├── VisualizerWorkshop.swift  Builds visualizers off the main thread, then warms the shader
    │                             cache for the rest
    ├── FrameTarget.swift         What a visualizer draws into: the drawable, or a texture while
    │                             two of them draw. Ask it for its pass last
    ├── Crossfade.swift           How far one visualizer has given way to another, and the pass
    │                             that puts their two pictures together
    ├── Director.swift            When the canvas goes on to another visualizer by itself, with a
    │                             Crossfade that ends on a bar line or a Cut on a Drop. Its rules
    │                             are constants at the top. Takes the SongMoment and reads no clock
    ├── Cast.swift                …and to which one: hidden, month, energy, brightness, favorites
    ├── SharedDirector.swift      One Director for all windows
    ├── CanvasPower.swift         Frame rate and display sleep, by whether anybody is looking.
    │                             The 30 fps behind other apps is deliberate; leave it
    ├── FrameComposer.swift       Snapshot + SongMoment + cover + Tuning → VizUniforms, plus the
    │                             state that takes (hit edges, counters, Reduce Motion smoother).
    │                             Moves the canvas's MusicTextures on as well. Takes the clock as
    │                             values, so it is deterministic and testable
    ├── MusicTextures.swift       The spectrum of the last 32 beats, the last 1,024 samples and the last
    │                             4,096 of both channels, for shaders. One for each canvas, whatever
    │                             draws on it
    ├── Spring.swift              A value on a spring, exact at any frame rate
    ├── Rise.swift                Hears the bass come back, which is a Drop where nobody knows of one. FrameComposer has it
    │                             and says so in `riseHit`
    ├── RenderScaleLadder.swift   The adaptive-resolution decision, from lost refreshes and
    │                             late frames, never GPU time; and what happens to it while two
    │                             visualizers draw
    ├── FrameBacklog.swift        Leaves a frame out when finished ones queue up, so the main
    │                             thread doesn't wait for drawables
    ├── DisplayPace.swift         Finds out how many frames the display takes, and draws no more
    ├── PanelPixels.swift         Caps the canvas at the panel's real pixels on scaled displays
    ├── RenderPasses.swift        Offscreen targets and one-line encoder helpers for
    │                             visualizers that need more than one pass
    ├── HDRFinish.{swift,metal}   Glow, film curve, sRGB and dither, for pictures made of light. The
    │                             last passes of whoever draws in half floats
    ├── MildRed.h                 Takes the purity out of a red, which flashes sooner than any other
    │                             color. HDRFinish does it to everything
    ├── FullscreenShaderVisualizer.swift
    │                             Host for a visualizer that is one fragment function;
    │                             where a new one starts
    ├── NightRide.swift           Where Night Drive's car, sun, camera and gate are
    ├── MyceliumGrowth.swift      What Mycelium's threads do in each step, and its rings
    ├── FireworkShow.swift        Which shells go up in Fireworks, when they open, and what lights the smoke
    ├── HorizonFlight.swift       Where the camera of Event Horizon is, and its rings
    ├── SandPlate.swift           When the plate of Cymatics is struck, and by what
    ├── SandFigure.swift          …and the figures that it rings in
    ├── PulsarChart.swift         How far Pulsar's paper has moved, and what is written on each line of it
    ├── PulsarColors.swift        …and the colors of its lines and accents, in every Palette
    ├── Oscilloscope.swift        Which figures stand on the tube of Lissajous, and when they change
    ├── Intervals.swift           …and which two notes are the strongest in each third of both channels
    ├── SilkCloth.swift           Which figure the cloth of Silk is, how far it is wrung, and where its camera is
    ├── LaserDesk.swift           Runs the lasers of Laser Show: a cue for every bar, and a step on every beat
    ├── FerroPool.swift           The magnet under Ferrofluid's pool, the lamps around it and where its camera is
    ├── MedusaSmack.swift         Where Medusa's jellyfish are, when each takes a stroke, and where their edges were in the last 17 seconds
    ├── MarblingBath.swift        What falls on Marbling's water and which combs go through it, as a list that the shaders undo
    ├── RainNight.swift           What happens in the street of Rain: the beat that runs down it, the gust of a Drop, the hours and the cars
    ├── RainPane.swift            …the water on the glass
    ├── RainStreet.swift          …where every light, house and shop of it is
    ├── RainEvening.swift         …and which of five streets it is tonight
    ├── StarlingFlight.swift      Where the flock of Murmuration flies, and what each beat, Build and Drop does to it
    ├── WinterDusk.swift          …the light of its evening
    ├── WinterShore.swift         …its trees, reeds and pond, and how each visit begins
    ├── KaleidoScope.swift        How far Kaleido's picture grows in every frame, and which of thirty looks it has
    ├── KaleidoColors.swift       …and its five colors in every Palette, all sets of them about as bright
    ├── MeterBridge.swift         What Bars' columns, needles and lamps show, and where its light and camera are
    ├── Faceplate.swift           …where everything is on its front, in a window of any shape
    ├── Engraving.swift           …and the letters on it
    ├── CathedralWalk.swift       Where the camera of Cathedral is, how the nave bends, and which light is on its way
    ├── CathedralStone.swift      …and the stone, one bay of it, out of which the whole church is made
    ├── AuroraNight.swift         Where Aurora's curtains hang, how they fold, what the beats send along them, and which place it is
    ├── HearthFire.swift          What the fire of Holidays, its sparks, its logs and the chain of lights do
    ├── HearthGas.swift           …the gas that burns in it, which is a simulation
    ├── HearthRoom.swift          …and the room, painted once and lit in every frame. Hearth.h says where things stand
    ├── StarNursery.swift         Which part of Nebula's cloud is there, how far the light of each beat has got, and its camera
    ├── RingFlight.swift          Where the camera of Spectrum Tunnel is, and what every ring keeps of its beat
    ├── InkHand.swift             What Ink's five brushes do, and what pushes its water
    └── <Name>Visualizer.swift    …and the class of each: NebulaVisualizer, InkVisualizer, …

SynesthiaTests/                   Swift Testing bundle; AudioAnalyzer DSP, VizUniforms layout,
                                  now-playing parsing/arbitration, PlayerDialect, PlayerRemote
                                  with made-up Players, SpotifyCovers, SongNames with a made-up
                                  catalog, the audio-source contract,
                                  PlaybackPolicy, PlayerIntegration, TapFeed, FrameComposer,
                                  SystemAudioTap and TapWatch without a real tap,
                                  whole songs through TapFeed and the Beat Clock, a First Play
                                  against the Python, SongMap, KnownSong, SongFollower, FileSource
                                  on an engine that makes no sound and loses its output,
                                  FrameTimer, WayToTheGlass, CoreAudioHardware with a made-up Core
                                  Audio under it, and the whole frame loop with devices that are up
                                  to two seconds behind (InTimeWithTheEarTests), song memory with
                                  a Player, a clock and a ShazamKit that are made up (MemoryStage). MadeUpSound.swift
                                  has the devices, the speakers and the microphones for all of
                                  these: no test may ask Core Audio's hardware layer for anything,
                                  RenderScaleLadder, FrameBacklog, DisplayPace, PanelPixels,
                                  Crossfade, Lineup, Director, SharedDirector, Cast, DirectorSettings,
                                  VisualizerWorkshop, VisualizerRegistry, CanvasPower, and the CPU half of
                                  each visualizer (StarNursery, RingFlight, NightRide, InkHand and the others),
                                  MusicTextures, HDRFinish, Gallery, GalleryLayout, SongTimeline, ChromeIdle, Thumbnails and FileTags.
                                  ChoosingTests press the keys in a window that nobody sees and read it as
                                  VoiceOver does (ChromeStage.swift), PlaybackMenuTests read the menus as
                                  macOS shows them, and TimelineJumpTests go to every mark
                                  of whole songs, in files and with made-up Players. LaunchTests, From14Tests,
                                  OpeningMicrophoneTests, SaidAloudTests and AnyOrderTests are about the whole
                                  app: windows, the preferences of 1.4, a device that changes at any moment, what
                                  VoiceOver is told, and everything at once in random order. AppStage.swift is
                                  their app. No test has preferences on disk (OwnDefaults.swift).
                                  FrameClockTests play songs up to the floats that visualizers get
                                  (SongFrames.swift), SharedShaderTests run the functions of
                                  Shared.h on the GPU (SharedShader.swift, which can also take
                                  those of a visualizer's own .metal file), MildRedTests the one in
                                  MildRed.h, and CoverPictureTests draw every visualizer under two
                                  covers. Whatever waits for another thread does so with `eventually`
                                  (Eventually.swift), and whatever plays songs or follows a visualizer for
                                  long on the main actor `takesTurns` (TurnTaking.swift), or
                                  others fail on CI. No made-up engine goes by the real clock
                                  (`MadeUpSpeakers.intake`), or its Source gives up on a busy Mac
SynesthiaTests/Songs/             House, drum and bass and a waltz whose every beat is known, as AAC,
                                  each with its truth, Readings, First Play and what Music
                                  Understanding says about all of it. Their two channels are the
                                  same, 5 ms apart; in a fourth, `stereo`, every instrument has a
                                  place between left and right. `TestSong` in
                                  SongTests.swift reads them; scripts/songs writes them.
                                  demo-truth.json and demo-analysis.json are the Demo Track's, for
                                  DemoTrackTests and DemoMapTests
Makefile                          Single entry point for every command (see below)
VERSION                           "<marketing> (<build>)" — a mirror of project.pbxproj,
                                  rewritten and re-asserted by bump-version.sh
docs/releases/<version>.md        Release notes, one file per version; rendered into the
                                  Sparkle appcast's <description>
scripts/                          make_demo_loop.py, make-app-icon.mjs,
                                  build-appstore.sh, build-direct.sh, check-build.sh (what a built app may contain),
                                  bump-version.sh, release-notes.py, make-appcast.sh,
                                  check-appcast.py (1.4.0 stays in the feed for macOS 15 and 26),
                                  publish-release.sh, sparkle-keys.sh,
                                  mirror-github-release.sh, release.env (shared),
                                  ExportOptions-*.plist, check-metadata.py, risk-check.sh,
                                  sync-labels.sh, take-screenshots.sh + shotkit.swift
scripts/visualizers/              `make visualizers`: draws the app's own visualizers without the app
                                  and measures them. build.sh compiles it; a file in Visualizers/,
                                  Song/ or Audio/ that needs the running app goes on its `app_only`
                                  list. Draw.swift hands frames to `npm run pictures` in web/
scripts/songs/                    Writes SynesthiaTests/Songs, and holds the references for the Beat
                                  Clock and the First Play, in Python (see its README).
                                  score-clock and song-map are tools made of the app's own sources.
                                  demo-map.sh writes the Demo Track's Song Map and checks it
scripts/probes/                   `make probes`: the app that asks what only a person can answer (see its
                                  README)
Synesthia-Info.plist              NSAudioCaptureUsageDescription (App Store target)
Synesthia-Direct-Info.plist       The same key and Sparkle's 3 (Direct target)
Synesthia*.entitlements           One file per configuration (see Entitlements)
web/                              Astro marketing site (own package.json; see web/AGENTS.md)
web/scripts/pictures.{json,mjs}   Which moment of which song each picture and film of the site shows, and
                                  what has the app's visualizers draw them (`npm run pictures`)
web/functions/                    Pages Functions: /appcast.xml, /download, /downloads/*
                                  — serve the release artifacts out of R2, so shipping a
                                  version is an upload, not a site rebuild
```

Data flow: audio threads → `SoundIntake.take` → `AudioAnalyzer.append` (NSLock; the system-audio tap and files go through `TapFeed`'s lock-free rings and a queue first) → render loop asks `CanvasTime`, which knows which moment the frame is about and pulls everything about it through `SongClock.look`: what the analyzer said then (`latest(at:)`) and where the music was, from the `SongListener`, which gets the sound from the intake too. That of system audio also goes to the `TrackRecorder` of song memory in a local build. Every block of sound comes with its host time, and the analyzer, the listener and the clock never ask what time it is, so tests can play songs faster than they are. The exception is a new song that `AppState` or `FileSource` reports: it begins at the real time (a file asks `SoundIntake.now`, which tests replace), and older sound is thrown away. Beside the sound a file says where in it that is, which is what makes its Song Map worth anything. The sound is a mix of all channels, and everything that is said about a song comes from that. Left and right go along as `stereo`, only as far as the analyzer, which keeps them for visualizers (`AudioSnapshot.stereo`, `frame.music.stereo`). Audio never publishes into SwiftUI; only what changes at human speed is observable: `AppState`, `CanvasChrome`, `NowPlayingObserver`, `PlayerRemote`, `CoverReader`, `WayToTheEar`, `SongNames`, `SongMemory`, the settings and, where Sparkle is linked, `UpdaterController`.

**Plugin contract**: a visualizer = class conforming to `Visualizer` + its `Pipelines` + static `VisualizerDescriptor` (at most 8 options, surfaced automatically in the UI, each delivered to the `p[16]` slot it declares via `VisualizerOption.slot`, and the Palette it starts with) + shader functions in a `.metal` file of its own that includes `Shared.h`. Give it a line in `VisualizerRegistry.swift`, a row in `VizUniformsTests` and a thumbnail. **It is built in two steps**, both `nonisolated` and off the main thread: `make` compiles pipelines and nothing else, because that runs for every visualizer after launch, and `Pipelines.prepare(device:width:height:)` makes the textures, the buffers and the state. A test fails if the first step makes a texture or a buffer. A visualizer may encode compute passes as well as render passes — `GPUParticleSystem` is the reusable scaffolding for GPU-resident simulations (the sand of Cymatics runs on it), and `RenderPasses.swift` has the plumbing for everything else. A picture made of light draws into half floats and ends with `HDRFinish`; `frame.music` has the last 32 beats of the spectrum and the last 4,096 samples of both channels, which are 85 ms at 48 kHz. Before writing a per-pixel effect, read "Keeping it cheap" in `docs/rendering.md`.

**Only the Pulse (`u.beat`) may light up something large.** It comes three times a second at the most. The bands, the levels, `kick` and `trebleBeat` come far more often, and a picture that follows them flashes, however dim it is. Large things follow an `Afterglow` or travel; small ones can follow anything. "Showing the beat" in `docs/visualizers.md` has the ways to do it.

`VizUniforms` in VisualizerCore.swift and the struct in Shared.h must stay
byte-identical (currently 80 floats / 320 bytes). **Both sides now assert it** —
`static_assert(sizeof(VizUniforms) == 320)` in Shared.h and
`VizUniformsTests` on the Swift side — so a one-sided edit fails the build or the
test suite instead of silently shifting every later field into the wrong shader
variable. Append new fields at the end, as plain floats and two at a time, because the
struct is as long as a whole number of `float2`s; the option block is the
exception, and must stay contiguous because MSL declares it as `float p[16]` and
indexes it.
There are `VizUniforms.parameterCount` (16) slots, and each visualizer
names its own with `constant int k…` in its `.metal` file rather than writing
`u.p[6]` inline.

## Working here as an agent

Work is queued as GitHub issues and tracked entirely in GitHub — labels, no board.
**[`docs/autonomy.md`](docs/autonomy.md) is the contract; read it before working the queue.**
The short version:

- `/queue` claims `agent:ready` issues one at a time, opens a PR each, and labels anything
  needing judgment `needs:human` rather than guessing. One blocked issue never stalls a run.
- **What you may merge yourself** is decided by `.github/risk-paths.txt`, enforced twice: the
  `risk-gate` job labels the PR, and the loop runs `scripts/risk-check.sh` itself before
  merging. Run the script; never read back the label, which you have permission to change.
- **Releases are targeted and approved by a human, always.** Never run `make bump`,
  `make direct`, `make appstore`, `make appcast` or `make publish-release`, never create or
  push a tag, and never open a `release/*` branch — even if an issue asks. Changing the
  release tooling under review is fine; operating it is not. The runbook is the `release`
  skill.
- Acceptance criteria on an issue are a contract. Never reword one to make your work pass.

## Commands

**The `Makefile` is the single entry point — prefer it over raw `xcodebuild`.** `make` with no target prints the list. Every target is a thin wrapper (the scripts stay runnable directly), so adding a script means adding a target next to it.

```bash
make build            # xcodebuild build; CONFIGURATION=Debug (also Direct, Release)
make build-direct     # …the `Synesthia Direct` target (the one that links Sparkle), in Direct
make run              # build, then open the built .app
make test             # xcodebuild test -destination 'platform=macOS'
make clean            # xcodebuild clean + rm -rf build/
make app-path         # print the built .app path for CONFIGURATION

make install          # npm install at the root (Prettier only; web/ installs itself)
make healthcheck      # the PR gate: metal-toolchain + lint + check-judge + check-registry + check-appcast +
                      # build-visualizers + build-score-clock + build-song-map + test, then
                      # Release and Direct + check-build
make check-build      # scripts/check-build.sh: is the built app what CONFIGURATION is meant to be?
make check-judge      # does the score of the Beat Clock tell a good clock from a bad one?
make check-registry   # does `make screenshots` find every visualizer? (take-screenshots.sh --list)
make check-appcast    # does the check for 1.4.0 in the feed tell a good feed from a bad one?
make lint             # prettier --check, then `swift format lint --strict`
make format           # prettier --write, then `swift format --in-place`

make visualizers      # draw and measure the visualizers; ARGS="nebula --only sheet", ARGS=--help
make build-visualizers # compile the tool behind it, without running it
make score-clock      # the app's Beat Clock on the test songs, with fresh Readings; make visualizers has it too
make song-map         # the Song Map that the app makes of a file; ARGS="<file>"

make demo-track       # write the Demo Track, its truth and its Song Map, and check that they agree (needs uv)
make demo-map         # …only the map: after counting `SongMap.version` up, or a test fails (needs uv)
make test-songs       # write SynesthiaTests/Songs again (needs uv; only after changing a song)
make app-icon         # write both app icons and assets/Icon Exports; then `npm run assets` in web/
make screenshots      # scripts/take-screenshots.sh → web/src/assets/screenshots/<run>
make check-metadata   # scripts/check-metadata.py

make probes           # the app that asks what only a person can answer; ARGS=events|check|score

make sync-labels      # apply .github/labels.yml to GitHub (idempotent, never deletes)
./scripts/risk-check.sh   # may an agent merge this branch? reads .github/risk-paths.txt

make version          # print VERSION — the current marketing version and build number
make bump BUMP=minor  # cut a release: bump every copy, draft docs/releases/<v>.md, commit, tag

make appstore         # archive + assert + export for the Mac App Store
make appstore-upload  # …and upload to App Store Connect
make direct           # archive + Developer ID + notarize + staple + DMG
make direct-fast      # …--skip-notarize
make sparkle-keys     # one-time: create the EdDSA signing key (back it up!)
make appcast          # regenerate the signed Sparkle appcast into build/releases
make publish-release  # upload DMGs + appcast + latest.json to R2 (publish-dry-run first)

```

**`web/` is not driven from the Makefile.** It is a self-contained project with its own `package.json`, lockfile and Prettier config (the root `.prettierignore` ignores it), so run its scripts from inside it: `cd web && npm ci`, then `npm run dev|build|check|typecheck|pictures|assets|cf-types`. See `web/AGENTS.md`. **After a new visualizer, or a change to one that shows, run `npm run pictures <id>` there** and give it a line in `web/scripts/pictures.json`. The site gets names, taglines and order from the registry that way, and nothing checks that it has them all.

`ARGS=` forwards flags to the wrapped script (`make screenshots ARGS="--only nebula --1x"`). `BUILT_PRODUCTS_DIR` is resolved from `xcodebuild -showBuildSettings`, not globbed out of DerivedData, so `run`/`app-path` are correct for any configuration.

`SynesthiaTests` is a **Swift Testing** bundle (`import Testing`, `@Test`, `#expect`), hosted by the app target. The app around the tests draws its canvas and nothing else: `AppState.onAppear` returns at once when `AppState.hostsTests`, so no Source starts, no Player is asked and no real tap opens. A test that needs a Source makes an `AppState` of its own. The bundle covers `AudioAnalyzer`, the `VizUniforms` byte layout / option-slot contract, and the pure seams listed under `SynesthiaTests/` above.

### Formatting

Swift is formatted by **swift-format**, which ships inside the Xcode toolchain (`swift format`) — nothing to install, no SPM dependency, no `Package.swift`. `make format` runs Prettier and then rewrites `Synesthia/`, `SynesthiaTests/` and the Swift in `scripts/` in place; `make lint` is the read-only half and passes `--strict`, so **any** diagnostic (including plain indentation) is an error.

`.swift-format` at the repo root is the config, and Xcode's own _Editor ▸ Structure ▸ Format File with swift-format_ picks up the same file. Where it deviates from swift-format's defaults, it does so to match the code that was already here:

- **4-space indentation** (the default is 2) and a **110-column line length** (default 100).
- **`DoNotUseSemicolons` and `OneVariableDeclarationPerLine` are off.** Both are on by default, and both would take apart the few short lines that read better in one piece, such as `guard let current = best else { best = candidate; continue }` in `shotkit.swift` and `let fMin = 30.0, fMax = …` in `AudioAnalyzer.swift`. Turn them back on only if you also want that rewrite.
- **`UseSynthesizedInitializer` is off** (memberwise initializers here are written out deliberately) and `reflowMultilineStringLiterals` stays at `never`. swift-format does still re-indent multiline string _literals_ and hoist them onto their own argument line; that is expected and harmless.

The `.metal` files and the headers are not Swift and no formatter touches them — keep them tidy by hand.

### CI

`.github/workflows/healthcheck.yml` is the PR gate and runs on every pull request push. Besides `risk-gate`, it has two jobs mirroring the two projects in the repo: **`web`** on `ubuntu-latest` runs `npm ci && npm run check && npm run typecheck && npm run build` from inside `web/`, and **`apple`** on `xcode-27` (macOS 27) selects Xcode 27.3 and runs `make install && make healthcheck`. The image defaults to an older Xcode, so the workflow picks one by path and asserts its **build number** (27C47): a release candidate and the release print the same version, and the images ship both. Raise the pin on purpose, when Apple ships a new Xcode and the image has it. Keep `make healthcheck` as the single macOS entry point — new checks belong inside it, not as extra workflow steps, so that what CI runs is what a developer can run locally.

After the tests, `make healthcheck` builds the two apps as they ship: `Synesthia` in `Release`, which nothing else compiles without `MUSIC_APP_SOURCE`, and `Synesthia Direct` in `Direct`. `scripts/check-build.sh` then looks into those and into the `Debug` app that `make test` built. It checks for macOS 27.0, arm64 and the libraries the app brings along, and then goes through a table of strings, linked libraries, entitlements and Info.plist keys that says what each configuration has to have and mustn't. **Whatever only local builds may have gets a row in that table.** The gate ends by giving the script the `Debug` app as a `Direct` one, which has to fail. Both release scripts run it on the archive as well.

Two things the runner needs that a developer's machine already has:

- **No signing identity.** `CODE_SIGN_STYLE=Automatic` + `DEVELOPMENT_TEAM` fails on a runner with no certificate or profile, so the Makefile appends `$(SIGNING)` — ad-hoc signing (`CODE_SIGN_IDENTITY=-`) — to `build`, `build-direct` and `test` whenever `CI` is set, which Actions does. Ad-hoc is enough for the sandbox to launch the test host; it disables the hardened runtime, which is why the real releases still go through `scripts/build-direct.sh` on a machine with the certificates.
- **The Metal toolchain**, since the shaders compile at build time. The workflow runs `xcodebuild -downloadComponent MetalToolchain` before building, and `make healthcheck` opens with a `metal-toolchain` preflight that asserts `xcodebuild -showComponent MetalToolchain` reports `Status: installed`, so a missing toolchain fails first and names its cause, on CI and locally alike, instead of surfacing later as an error in a shader; drop the download step if the runner images start shipping it.

And one thing it does differently: with `CI` set, `make test` compiles the app with the optimizer (`$(OPTIMIZED)` in the Makefile), because the tests that follow a visualizer through minutes of music took the runner a quarter of an hour without it. `assert` still counts. A test that fails only there may fail only in optimized code: `CI=true make test` runs the same here.

What else is different there: its GPU is a virtual one, so no test goes by GPU time. It has fewer threads, and whoever blocks one holds up the others, so a test that calls `waitUntilCompleted` isn't `async`. macOS is 27.0.1, where `AVReadOnlyAudioPCMBuffer(copying:)` leaves out the end of an interleaved buffer, so tests fill their buffers in place. Music Understanding and a ShazamKit catalog of our own do work there, but what they hear changes with macOS, so the tests that ask them run only here.

### Checking visualizers

**After any change to a visualizer or a shader, run `make visualizers ARGS=<id>` and look at `build/visualizers/latest/<id>/sheet.jpg`.** The tool compiles the app's own sources, draws three test songs frame by frame and puts every number next to its limit in `report.md`. It is deterministic: `--compare previous` proves that a change meant to be invisible is. Beat and flashing are measured with the Beat Clock and by the Hits alone, flashing also into the Drops of songs with a Song Map, into Drops with no Build or a short one before them and through whole songs one after another, and `flashes.jpg` shows where in the picture it flashes. The numbers depend on the Mac, so CI only compiles it (`make healthcheck`). One visualizer at a time is measured on the whole Mac, so runs from several checkouts take turns and each takes longer. `--draft` doesn't wait: it leaves out GPU time and macOS's detector and is the one to iterate with. Both of those are wrong while anything else uses the GPU, so don't start a draft or the app next to a whole run. A run measures what was compiled when it began, so go on editing meanwhile. `docs/visualizers.md` explains how to read it. Things to know before changing it:

- **The clock is given and the songs are files, so nothing may depend on what time it is.** The Analyzer is told the time of every block and of every question, and fades when a quarter of a second between them had no sound. `Hearing` runs a whole song through it before anything is drawn and keeps what it said.
- **The songs are played by the app's own code.** `Timeline` runs `SongRehearsal`, which the tests have, through the Beat Clock and `SongFollower`, 120 times a second, with stored Readings. So a change there changes the pictures too.
- **Apple's AAC decoder doesn't always return the same samples.** The last bit of half of them depends on how the stack is aligned, so on the environment and the arguments, and on what the function that decodes has in its frame. A simulation can make 46 of 255 out of that. `TestSong` decodes on a thread of its own, where the stack always begins in the same place, and `--compare` says so if two runs heard different sounds after all.
- **macOS's flash detector prints to stdout from its own code**, addresses included. `Voice` keeps the real stdout for the tool and sends everybody else's to `log.txt`.
- **`--self-test` checks the checks**: strobes, each with the counts in `Flash.swift` that have to see it and no others, and pulses that have to pass or be late. Run it after touching `Beat.swift`, `Flash.swift` or a limit. A new count needs a strobe that only it finds, or nobody notices when it stops working.

### Screenshots

`make screenshots` (`scripts/take-screenshots.sh` + `scripts/shotkit.swift`, a Swift helper compiled on demand) relaunches the app once per registered visualizer, sizes the window, captures it, then repeats fullscreen. Notes for changing it:

- **Every run writes into its own folder** — `web/src/assets/screenshots/<UTC stamp to the second>/<id>-<windowed|fullscreen>.png` — so nothing is overwritten and two takes can be compared side by side, and the names inside stay clean. `--run NAME` overrides the folder; `--run ''` writes bare `<id>-<mode>.png` names into the output directory itself. The site shows none of them since 2.0: its pictures come from `npm run pictures`. A `manifest.txt` beside the images records the window size, the App Store canvas, and which track is in each shot. Note the stamp can't be generated with `tr -dc … </dev/urandom | head -c 4`: `head` closing the pipe kills `tr`, and `set -o pipefail` turns that into a failed run.
- **App Store Connect takes a Mac screenshot only at 1280×800, 1440×900, 2560×1600 or 2880×1800, and rejects any alpha channel** — which a window capture has, because `screencapture -o` leaves the rounded corners transparent. Every shot therefore also gets an `app-store/` copy, redrawn by `shotkit compose` onto an opaque canvas of exactly the target size (scaled to fit, never cropped, so no chrome is lost) with the result asserted alpha-free by `sips -g hasAlpha`; nothing else in the pipeline would notice a stray alpha channel, and the upload is where you'd find out. `compose` keeps the capture's Display P3 profile rather than flattening to sRGB, so the shaders' saturated output isn't clipped. The default window size is the largest 16:10 box that fits the display capped at **1440×900 points — 2880×1800 at 2x**, so the windowed shot lands on the largest accepted size with no rescaling at all (on a scaled display the canvas inside it is drawn at the panel's resolution and stretched a little, see `PanelPixels`); the fullscreen shot comes off a display that isn't exactly 16:10 and picks up a few pixels of letterboxing, which the log reports rather than hides.
- **Music.app is driven over Apple Events** (`--music next|play|off`, `--playlist`) so a run isn't the same song in every shot: playback starts before the first capture and advances one track per visualizer. The advance happens _after_ the app is up, so the badge fills from the distributed notification rather than a launch-time poll — the only path the App Store build has, since `#if MUSIC_APP_SOURCE` strips `PlayerRemote` out of it. This adds a third permission the invoking terminal needs (Automation › Music, alongside Accessibility and Screen Recording); all three are preflighted, and a refused Apple Event is detected by matching `-1743` against a captured variable rather than piping into `grep -q`.
- **`--gallery` adds one picture of the window with the gallery open**, over the first visualizer of the run, as `<id>-gallery.png`. `shotkit menu` presses Visualizer ▸ Show Gallery through Accessibility. It goes by the titles, so whoever renames that item changes the script too, and it says which items there are when that one is missing. Nobody has run it yet.
- **Visualizers are discovered from source**, not hardcoded: the order is parsed out of `VisualizerRegistry.swift` and each id out of its own `*Visualizer.swift`. A new visualizer is picked up for free. `--list` prints them without starting anything, and `make healthcheck` runs it, because a line of the registry that the script can't follow is an error.
- **State is injected through the argument domain**, not `defaults write`: `open -a … --args -visualizerID nebula -sourceKind systemAudio -hasSeenWelcome YES`. `NSUserDefaults` reads `-key value` pairs out of `argv` at highest priority, which works for a _sandboxed_ app (whose prefs live in its container, so `defaults write com.jonjaques.Synesthia` would go to the wrong plist) and leaves nothing behind in the user's real preferences.
- **The bottom chrome auto-hides after 3 s of pointer stillness**, so every capture is preceded by a synthetic two-step pointer move inside the window plus 0.6 s for the 0.35 s fade-in. One warp is not enough — `onContinuousHover` only reacts to a _change_ in position.
- **It needs Accessibility, Screen & System Audio Recording and Automation › Music on the invoking terminal**, and preflights all three. Nothing in the app was changed to support it; it drives the shipping UI.
- Window capture (`screencapture -o -l <id>`) keeps the rounded corners on transparency; `--mode region` is the fallback if a Metal window ever composites black.
- **`CFTypeRef as? [AXUIElement]` silently yields an _empty_ array**, so reading `kAXWindows` that way reports "no windows" on a perfectly healthy app — with no error to go on. `shotkit.swift` asks for `kAXMainWindow`/`kAXFocusedWindow` (single elements) and type-checks with `CFGetTypeID` + `unsafeBitCast` instead. Same trap for `CFBoolean` → `Bool`.
- **`CGWindowListCopyWindowInfo` marks every window off-screen while the display is asleep**, so `.optionOnScreenOnly` makes the whole thing look windowless when run headless. `cgWindow` uses `.optionAll` and merely _prefers_ on-screen matches.

## Hard-won gotchas (violating these caused real bugs)

**Scene order in the `App` body decides what launch opens — `Settings` must never be first.** SwiftUI treats the first scene as the app's primary one: it is what a cold launch shows, what a Dock click reopens, and what "open untitled" resolves to. `Settings` was declared before the `WindowGroup`, so an app quit while the canvas window happened to be closed relaunched showing **only the settings window**, and clicking the Dock icon opened a _second_ settings window rather than the canvas — leaving File ▸ New Window as the only way back into the app. It is sticky and it survives a reinstall, because nothing is persisted for it to recover from; the app is simply reopening its primary scene. Reproduce in three steps: launch, ⌘, then ⌘W the canvas, ⌘Q, relaunch. Verified on macOS 26.5. `WindowGroup(id: SynesthiaApp.mainWindowID)` is now first and `Settings` last, and Window ▸ Synesthia (⌘0) exists as a named way back if a user ever ends up windowless again.

**Every window calls `AppState.onAppear`, and only the first one is the launch.** Whatever a launch starts or asks belongs in `AppState.launch()` or behind its answer. It once ran for each window, so a click on the Dock icon played a Demo Track again that somebody had paused.

**What a button means is decided when it is pressed, and by what it says.** `toggleSource`, `togglePlay` and whatever else starts a Source go into a `Task.immediate`, and a press stops something only while `isLive`, which is what the button goes by. A microphone could open between the press on Listen and its first step, or run already while the button still said Listen, and was stopped by somebody who wanted to hear it. Start Over went on after a Pause that came later. `AnyOrderTests` and `OpeningMicrophoneTests` found these.

**A test keeps its settings in memory, with `OwnDefaults`.** `UserDefaults(suiteName:)` with a name of its own for each test left a file behind for every one of them, tens of thousands in the container of the Debug app, also after `removePersistentDomain`. And with `-test-iterations 60` on the suites that make a whole app for each case, `cfprefsd` ran out of file handles: 507 of its 512 were on that folder, and it kept them after the tests had ended. From then on no app of that user could store a setting, until `cfprefsd` was started again. `Couldn't write values for keys` with `Path not accessible` in the log of a test run is the sign. The one test that needs a real suite looks for a song's title in the file (`SongNamesTests`).

**Nothing plays until the welcome sheet is answered.** `AppState.launch` starts nothing while `showsWelcome` is true, and `completeWelcome()` starts the demo only when `firstRunDemoPending` is still set — i.e. only when the user clicked "Play the Demo Track" without choosing a source. The sheet lies over one window only, so until then the Playback menu, File ▸ Open Audio File… and the pod with the sound in every other window are off, or something would start behind it. So the App Review path ("grants nothing, must still see it work") is that button, not launch; `docs/app-store-metadata.md` says so and must stay in step. `AppState.answerWelcome` therefore calls `selectSource` **before** `completeWelcome`: the reverse order starts the demo and then immediately tears it down to switch sources. And it asks for a file before anything else changes, so that whoever cancels keeps their music and the sheet. It says what is wrong with a file in the sheet's own row, because the sheet lies over the banner.

**Whatever waits for a file has to ask afterwards whether it is still wanted.** Looking for the last file can take ten seconds, and the open panel as long as the user likes. `AppState.choices` counts what somebody chooses, and whoever comes back from waiting and finds another number changes nothing. For the last file `AppState.fileToPlay` does all of that, so ask it and not `LastFile`. An Audio File from the welcome sheet once took the place of the microphone that had been chosen in the meantime, and Play did the same after that had been repaired.

**Whatever somebody presses starts through `AppState.startActiveSource`.** It notes that they want to hear something, and a Source change that is still under way asks for that when it is done. A file opened after a Pause stayed silent because `chooseFile` started the Source itself.

**Shaders compile at build time.** The Metal Toolchain is a separate download **per Xcode release** — it was installed for 26.6 in 2026-07 and had to be fetched again for 27.1 and for 27.3 (`xcodebuild -downloadComponent MetalToolchain`; `-showComponent MetalToolchain` reports `Status: uninstalled` until then, and the build fails on the `.metal` files with nothing else wrong). Once it is present, they build normally. All shader source lives in `Synesthia/Visualizers/`, a file per visualizer (two for Aurora and Holidays, whose land and room have their own) plus `Shared.h`, `MildRed.h`, `Hearth.h` (for both files of Holidays), `Shared.metal` and `HDRFinish.metal`, compiled into the app's default library and loaded via `device.makeDefaultLibrary()`. (Historical: the toolchain used to be missing, so shaders lived in a `ShaderSource.swift` string compiled at launch — don't resurrect that for built-ins; `makeLibrary(source:)` remains the intended path only for future external plugin bundles.)

**AVFAudio callbacks must be built in a `nonisolated` context, or they trap.** `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` means a closure written inline inside a main-actor method is _itself_ inferred main-actor. AVAudioEngine calls tap blocks and `scheduleFile` completion handlers on a realtime audio thread, so Swift 6's isolation check fires and the app dies with `EXC_BREAKPOINT` in `swift_task_checkIsolatedSwift` — on the very first buffer, with a stack that blames AVFAudio rather than the closure. Build these blocks from a `nonisolated` factory (`makeIntakeTap`, `FileDeck.passEnded`), never inline. Wrapping the body in `Task { @MainActor in … }` does **not** help: the trap happens on entry, before the `Task` is ever reached. Spell the return type `@Sendable () -> Void`; the `AVAudioNodeCompletionHandler` typealias isn't marked `@Sendable` and the call site warns.

**Never pipe into `grep -q` in a `set -o pipefail` script.** `grep -q` exits the instant it matches, which closes the pipe, kills the producer with SIGPIPE (exit 141), and — because every release script sets `pipefail` — turns a _successful_ match into a failed pipeline. This has bitten twice, and the second time was worse than the first:

- `codesign -d --verbose=2 "$APP" 2>&1 | grep -q "flags=.*runtime"` reported "hardened runtime is not enabled" on an app that had it. (Note `codesign -d` writes everything to **stderr**, hence the `2>&1`.)
- The `if producer | grep -q LEAK; then fail; fi` form fails **open**: the leak makes grep match, SIGPIPE makes the pipeline non-zero, `if` reads that as "clean", and the guard silently doesn't fire. `strings $BINARY | grep -q 'tell application "Music"'` — the most important App Store assertion in the project — was silently passing on a binary that _did_ contain the string. Whether it bites depends on whether the producer's output exceeds the 64 KB pipe buffer, so small-output checks race benignly and look fine.

Capture first, match against the variable: `OUT=$(producer 2>&1 || true)` then `grep -q PATTERN <<<"$OUT"`. A herestring is not a pipe, so there is nothing to SIGPIPE. Same root cause as the `tr … | head -c 4` note in the screenshots section.

**A Pages Function response with no `cache-control` is not uncached — Cloudflare gives a 404 a four-hour Edge TTL.** Every error path in `web/functions/` sent only a content type, so the first request for `/downloads/Synesthia-<v>.dmg` made _before_ the upload landed pinned "Not found" at the edge for hours. That is how 1.2 shipped: the DMG was in R2, byte-identical and correctly signed, while Sparkle kept reporting "An error occurred while downloading the update" — the log line that identifies it is `A network error occurred while downloading … not found (404)` under subsystem `org.sparkle-project.Sparkle`. A HEAD is enough to install the cache entry, which makes it easy to cause from a script that checks whether a file exists before publishing it. Two independent guards now: every error response in `web/functions/` carries `cache-control: no-store` (via `plainError` in `web/lib/releases.ts`), and every probe in `publish-release.sh` appends a `?probe=` nonce so it can only ever miss on a throwaway cache key. Keep both — the first is the fix, the second means a regression in the first can't break a release.

**`/downloads/*` serves DMGs _and_ Sparkle deltas — the whitelist was `.dmg`-only and every 1.2 install ate a 404.** `generate_appcast` emits a `<sparkle:deltas>` enclosure whenever two consecutive DMGs sit in `build/releases` when the feed is built, `publish-release.sh` uploads it like any other referenced artifact, and `isSafeDmgName` in `web/lib/releases.ts` then refused to serve it: `https://synesthia.app/downloads/Synesthia6-5.delta` → 404, for every copy of 1.2, forever. Sparkle 2.9.4 masks it (`Failed to download delta update. Falling back to regular update…`, then the full 4.6 MB enclosure downloads and installs correctly), so the only symptom is a line in each user's log — reproduced by running a 1.2 bundle and streaming `subsystem == "org.sparkle-project.Sparkle"`. The delta is eligible whenever `sparkle:deltaFromSparkleExecutableSize` matches the installed `Sparkle.framework` binary byte-for-byte, which it does for every copy of a given build, so this is not an edge case. Now `isSafeArtifactName` allows `.dmg` and `.delta`, and `publish-release.sh` fetches every URL it uploaded back through the site — the check that was missing, since only the latest DMG was ever probed.

**Squash-merging a release branch orphans its tag, and nothing tells you.** `bump-version.sh` refuses to run on `main` by design, so every release is cut on a branch and has to be merged back. Squashing rewrites the tagged commit; `--delete-branch` then removes the last ref that could reach the original, and `v<version>` points into nothing. `git describe` on `main` stops seeing the release, `resolve_base` drafts the next release's notes against the wrong range, and the DMG in R2 corresponds to a commit in no branch's history. `v1.2` was in that state until it was re-tagged onto `944b50a` — the squash commit on `main` whose tree is byte-identical to the orphaned one, which is the only reason the repair was safe. That cost a force-push of a published tag; do it once, not as a habit. **Release branches merge with `--merge`, never `--squash`** (ordinary work still squashes; it has no tag to orphan). Two guards make this structural: `publish-release.sh` refuses to publish a version whose tag is not an ancestor of `origin/main` (`--allow-unmerged` overrides), and `release-integrity.yml` files a `needs:human` issue when a tag, `VERSION`, or the published feed drift apart.

**Marketing versions are always three components.** `bump-version.sh` used to trim a trailing `.0`, so the series ran 1.1, 1.2, 1.2.1, 1.3 — two shapes, and every consumer that has to _match_ a version (`docs/releases/<version>.md`, the `v<version>` tag, `resolve_base`'s `refs/tags/v$CUR_MV` lookup, `Synesthia-<version>.dmg` in R2 and the appcast enclosure pointing at it) had to handle both, with nothing enforcing the correspondence. It now always prints `major.minor.patch`, and an explicit short version on the command line is padded rather than passed through: `bump-version.sh 2.5` sets `2.5.0`. The pre-1.2.1 names are frozen into R2 filenames and tags and stay as they are.

**The App Sandbox does not strip `userInfo` from distributed notifications you _receive_.** The widely repeated claim that it does describes the opposite direction: a sandboxed app may not _post_ a `userInfo` dictionary. Receiving one is fine — verified on macOS 26.5 with an ad-hoc-signed sandboxed binary (its container was created, so the sandbox was live) watching full `com.apple.Music.playerInfo` payloads arrive. This is the entire foundation of the App Store build's now-playing badge, so don't "fix" it by reaching for an entitlement; there isn't one. And use `suspensionBehavior: .deliverImmediately` — the default coalesces while the app is inactive, which is the normal case when the user is in Spotify and Synesthia is rendering behind it. That argument only exists on the selector-based `addObserver`, which is why `NotificationRelay` exists.

**An arrow key comes with modifiers that nobody has pressed.** `KeyPress.modifiers` has `.function` and `.numericPad` for the arrows, Home and End, so `modifiers.isEmpty` is false for them. The gallery ignored every arrow until it asked for no ⌘, ⌥ and ⌃ instead. A key that a test makes itself has to bring those two along, or it passes on something that never happens.

**SwiftUI has no accessibility tree until somebody asks for it, and it doesn't answer like AppKit.** Set `AXEnhancedUserInterface` on `NSApp`, as VoiceOver does, and an app can read its own without a permission. Some of its elements return a number or an attributed string where `NSAccessibilityProtocol` promises Swift a `String`. That is an Objective-C exception, which stops the task it is in for good without a word. `ChromeStage` looks at every answer first.

**To see a view without starting the app**, have a temporary test draw it into an off-screen window and record a PNG with `Attachment.record`. `xcrun xcresulttool export attachments` gets it out of the result bundle. Take the test out again.

**An Apple Event can hang for as long as the Player likes, and can put up a dialog.** So none is sent from the main thread, each has a limit, and every one but the click on "Connect …" goes out with `kAEDoNotPromptForUserConsent`. `NSAppleScript` runs on the main thread only and always asks; don't go back to it. The error -1743 has two meanings: the user said no, or, with access groups, the Player doesn't let this event through. `PlayerRemote.connect` tells them apart by asking macOS about the permission first.

**A Player's codes come from its dictionary, and nothing checks them at build time.** `sdef /System/Applications/Music.app` prints Music's. For another Player read the `.sdef` in its `Contents/Resources`, because `sdef` starts an app that makes up its dictionary at run time. A wrong one compiles and gets -1728 or -1708. Music's `raw data` of an artwork is the original JPEG or PNG and `data` the fallback, and the cover can come later than the song, so it is tried three times.

**A denied system-audio tap is silent, and there is no safe way to ask.** `SystemAudioTap` needs System Audio Recording, and without it every Core Audio call succeeds and delivers zeros. The first sample that isn't zero is the only proof of the permission. Writing `kAudioTapPropertyDescription` back to a tap looks like a way to check and can freeze the sound of the whole Mac. The same goes for `AudioHardwareTap.setDescription`, so another `SystemAudioScope` is another tap, and a test looks for both in the source. A grant counts only for a tap made after it. `NSAudioCaptureUsageDescription` must be in both `Synesthia-Info.plist` and `Synesthia-Direct-Info.plist`, or macOS never asks at all; `scripts/check-build.sh` asserts it.

**A start can wait a minute for a permission prompt**, so `AppState.handlePlay` sends the toggle to the player before it attaches system audio. The other way round, the toggle arrives late and pauses what the user has started in the meantime.

**A song that ends must not leave anything behind.** A Reading takes a moment, and by then another song may be playing. `SongListener` numbers the songs and throws away the Reading of another one. The time it is given also decides what sound belongs to the new song, because blocks from before can still come in after it. `NameSearch` numbers its questions for the same reason: an answer from Shazam that comes too late, or after the one to a later question, must not get into the badge.

**What Shazam says is written nowhere.** Not in the preferences, not in the log and not in the title of the window, which macOS may save. A test looks for a song's title in all of them and in the container. No test may ask Shazam itself, which would send a fingerprint to Apple; `SongCatalog` is where a made-up catalog goes in.

**ShazamKit's own catalogs have sharp edges.** A question to a session whose `SHCustomCatalog` is empty throws an Objective-C exception, which Swift can't catch. A catalog that has been asked takes no more songs, and none ever lets go of one, so `SongStore` makes a new one from the files. The first question to a session has it make an index, half a second for a thousand songs, so there is one session for each catalog and not one for each question.

**To forget means that nothing comes after it.** An analysis that was under way when somebody forgot the songs could still write one. So `SongStore.forget` changes the ticket that `add` asks for, `Recording.erase` empties the sound for everybody who still has it, and the files are written under the same lock. Take the ticket when learning begins, not when it ends. Tests hand in a folder of their own, because `SongStore.folder` is the real one, in the container of the Debug app.

**An engine's tap gives times that run away if its mixer isn't at the speakers' rate.** With a mixer at 44.1 kHz and a resampler after it, the times that `installAudioTap` hands over drifted by 1.25 ms per second of music, which the Beat Clock can't tell from another tempo. At the speakers' own rate they stay within a few microseconds. `FileDeck` makes everything in its graph run at the rate of the output for that reason.

**Never ask an engine anything from its own tap.** `lastRenderTime` and `playerTime(forNodeTime:)` take the engine's lock, the engine waits for the tap, and both stand still for good. So `FileDeck` asks on its queue and leaves the answer in `Playhead`. And `playerTime(forNodeTime:)` throws an Objective-C exception, which Swift can't catch, if the time has no sample time in it. That is so until the engine has drawn its first cycle.

**Connect a player node at one rate and leave it there.** `AVAudioPlayerNode` loses its own time when it is connected again at another one. For every minute it has played at 48 kHz, a file at 44.1 kHz after that puts `playerTime(forNodeTime:)` 5 seconds off, and every position with it. So `FileDeck` always connects it at the rate of the output, an output with another rate gets another engine, and the player converts the files by itself. It also throws an Objective-C exception at a file without any samples in it, so `FileSource.load` refuses those.

**An audio unit of our own needs `AudioComponentFlags.sandboxSafe`.** Without that flag in its description the sandbox hides it, also from the app that registered it, and `AVAudioUnitEffect(audioComponentDescription:)` throws an Objective-C exception (-3000) that takes the app down. A tool without a sandbox doesn't notice.

**Core Audio can stop answering, for the whole Mac and until it is restarted.** Every call to its hardware layer then stands still for good: listing devices, the default output, starting an engine, a tap. It happened on December 27, 2026, on the Mac that 2.0 was built on. So none of those calls is made on the main thread, and no test makes one. `SoundHardware`, `AudioObjects`, `makeEngine`, `openEar` and `openTap` are where the made-up ones go in, and `AppState.madeUp` has them all. Whoever forgets one is stopped: in the app that hosts the tests, `RealHardware.reach` ends it before the call and says why. Nobody waits for one without a limit either (`DispatchQueue.run(within:)`), except for a tap that starts, because the permission prompt can be up for that long. Nobody waits at all for a tap or a microphone to stop. After a restart Core Audio has forgotten every property listener, and `CoreAudioHardware` adds its own again.

**A block's time already has the safety offset and the buffer in it.** What Core Audio stamps a block with is when the hardware takes its first sample, so the way to the ear is `latency` of the device and of its stream and nothing else. Adding the other two looks more complete and makes the picture late. See "Two ways" in `docs/audio-pipeline.md`.

**Music Understanding reads a file itself only while Core Audio's devices answer.** `MusicUnderstandingSession(asset:)` stands still for good when they don't, without an error, although it only decodes a file. It opens an `AVAssetReader` for that, whose mixer asks for the speakers. `SongMapper` and `scripts/songs/analyze.swift` hand over the samples instead (`audioProvider`), which also makes the times those of `AVAudioFile`.

## Build configurations

Three configurations, two app targets. **`Synesthia`/`Release` is the Mac App Store build and `Synesthia Direct`/`Direct` is the notarized direct download** — they differ in whether the Music.app integration and the updater exist at all.

|                           | `Release` (App Store)     | `Direct`                         | `Debug`                        |
| ------------------------- | ------------------------- | -------------------------------- | ------------------------------ |
| Target                    | `Synesthia`               | `Synesthia Direct`               | either                         |
| Bundle ID                 | `com.jonjaques.Synesthia` | same                             | **`…Synesthia.debug`**         |
| App icon                  | `Icon.icon`               | `Icon.icon`                      | **`IconDebug.icon`**           |
| `MUSIC_APP_SOURCE`        | off                       | on                               | on                             |
| `PLAYER_INTEGRATION`      | off                       | off                              | **on**                         |
| Now-playing badge         | yes (no permission)       | yes                              | yes                            |
| Buttons, covers           | no                        | opt-in, no Spotify covers        | opt-in                         |
| Position in a Player      | no                        | only in the log (`-logPosition`) | with song memory               |
| Names from Shazam         | no                        | no                               | opt-in                         |
| Remembers songs           | no                        | no                               | opt-in                         |
| Sparkle                   | never                     | linked                           | Direct target only             |
| Entitlements              | `Synesthia.entitlements`  | `Synesthia-Direct.entitlements`  | `Synesthia-Debug.entitlements` |
| Apple Events entitlements | none                      | automation + exception           | automation + access groups     |
| `network.client`          | no                        | yes (Sparkle)                    | yes                            |

`#if MUSIC_APP_SOURCE` removes the whole of `PlayerRemote.swift` and every Apple Event with it, so the App Store build needs neither `automation.apple-events` nor any `temporary-exception.apple-events` — the single largest review risk this project had. **What it no longer removes is now-playing:** `NowPlayingObserver` reads distributed notifications, which cost no permission, so the store build shows the badge too. The flag now gates only the buttons, the position and the covers. Despite the name, there is no longer a `.musicApp` audio source. Likewise `#if canImport(Sparkle)` empties `Updater.swift` in the target that doesn't link it, so `AppCommands.swift` needs no conditional at the call site. `scripts/build-appstore.sh` asserts against the built archive that neither leaked (no Apple Events entitlement, no call of `AESendMessage`, no Sparkle framework/link/`SUFeedURL`). **Which Players a build may control is `isScriptable` in the `MediaPlayer` table and nothing else:** `check-build.sh` reads the table and compares the entitlements and the sentence in macOS's dialog with it, and a test fails if `PlayerDialect` lacks a command for one of them. Full rationale in `docs/distribution.md`.

**`PLAYER_INTEGRATION` is for local builds.** What 2.0 adds around Music and Spotify goes behind it until Jon lifts it: the beat clock on system audio, song memory, Shazam and Spotify's covers ([decision record 0005](docs/adr/0005-player-integration-in-local-builds.md)). `SystemAudioScope` isn't behind it, because hearing only the Players only leaves sound out. Ask `PlayerIntegration.isOn` rather than the condition, and hand the answer to whatever decides something, so that tests can try both. Only code that must not be in a shipped app at all stands in `#if PLAYER_INTEGRATION`, and it gets a row in `scripts/check-build.sh`. The launch argument `-playerIntegration NO` makes a local build behave like a shipped one: `open "$(make -s app-path)" --args -playerIntegration NO`. Nothing turns it on where it isn't built in. `SynesthiaTests` defines both conditions in `Debug`, the only configuration it runs in. Without that a test inside `#if` compiles to nothing and passes. Nothing a user reads mentions the flag or what is behind it: not README.md, not the site, not the release notes.

**`Debug` builds carry their own bundle ID and their own app icon, and both are deliberate.** TCC identifies an app by bundle ID **plus code-signing identity**, and the three configurations sign with three different certificates (Apple Development / Developer ID / Mac App Store). With one shared bundle ID they share one TCC record: grant system audio to a local build, launch a shipping copy, and the grant now points at the wrong binary — the loser is denied silently, with no prompt and no error, which reads as a capture bug in the app. `PRODUCT_BUNDLE_IDENTIFIER = com.jonjaques.Synesthia.debug` in the two `Debug` configurations splits the record, and with it the sandbox container, so dev preferences stop bleeding into an installed release. `Release` and `Direct` intentionally still share `com.jonjaques.Synesthia` — they are one product on two channels and changing `Direct` would break Sparkle updates for existing users. Sparkle's `$(PRODUCT_BUNDLE_IDENTIFIER)-spks`/`-spki` mach-lookup exceptions expand at build time and follow the suffix automatically; never hardcode them. Practical consequence: a `Debug` build must be authorized separately, including for `make screenshots`, which builds `Debug` unless given `--configuration Direct`.

`Synesthia/IconDebug.icon` is `Icon.icon` in other colors, blue instead of magenta, so a dev build is obvious in the Dock. `scripts/make-app-icon.mjs` writes both, so never edit an `icon.json`: change the script and run `make app-icon`. Each icon's colors are in `ICONS` there, and the shape and the glass are the same for both. In the tinted and clear appearances macOS drops the colors, so there the two look alike. `ASSETCATALOG_COMPILER_APPICON_NAME` picks one per configuration, and the four non-`Debug` app configurations set `EXCLUDED_SOURCE_FILE_NAMES = "IconDebug.icon"` so the blue one never ships. Note `ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES` is why the exclusion is needed — without it actool compiles every `.icon` it finds into the bundle regardless of which one is selected.

Adding a _new_ configuration means cloning the `XCBuildConfiguration` objects at both project and target level and registering both in their `XCConfigurationList`s.

**Two app targets.** `Synesthia` is the App Store build; **`Synesthia Direct`** is the direct download and is the only target that links Sparkle — SPM attaches a package to a target, not a configuration, so keeping Sparkle out of `Release` requires a second target. Both reference the same `PBXFileSystemSynchronizedRootGroup`, so a new `.swift` file under `Synesthia/` compiles into both for free; **build settings are not shared** and must be changed in both places (including `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` on every release). Both produce `Synesthia.app`, so building both in the same configuration means the last one wins in `Build/Products/<config>/` — schemes and archive configurations keep them apart in practice. Full rationale in `docs/distribution.md`.

**"Last one wins" undersells it: alternating the two targets in one configuration leaves a mix of the two.** Xcode's incremental build merges them in the directory they share, says `BUILD SUCCEEDED`, and doesn't repair it the next time either. In `Debug` you get `Synesthia.debug.dylib` from the Direct target — which links Sparkle — inside a bundle whose `Contents/Frameworks` came from the App Store target and has no `Sparkle.framework`. dyld kills it before `main`:

```
Termination Reason: Namespace DYLD, Code 1, Library missing
Library not loaded: @rpath/Sparkle.framework/Versions/B/Sparkle
  Referenced from: …/Debug/Synesthia.app/Contents/MacOS/Synesthia.debug.dylib
(terminated at launch; ignore backtrace)
```

In `Direct` it is an app that launches and has no updater, because its code came from the App Store target.

Nothing in the app is wrong and no source change can fix it, which is what makes it expensive — the obvious reading is "my last commit broke launch". `rm -rf` the bundle and rebuild a single target; `make check-build` recognizes both cases and says so. The Makefile and `take-screenshots.sh` keep the two apart by building `Synesthia Direct` whenever the configuration is `Direct`, and `build-direct` defaults to it. What still mixes them is `make build-direct CONFIGURATION=Debug` next to `make build` or `make test`, and running both schemes in Xcode. The releases are archives and don't use that directory.

## Project configuration constraints

**Adding files: do not edit `project.pbxproj`.** The project uses `objectVersion = 77` with a `PBXFileSystemSynchronizedRootGroup` for `Synesthia/`. Any `.swift` file created anywhere under `Synesthia/` is compiled automatically. Hand-adding file references will corrupt the sync group. Resources in subfolders all land side by side in the bundle, so no two may have the same name. (Editing _build settings_ in project.pbxproj is fine and is how the `INFOPLIST_KEY_*` and `CODE_SIGN_ENTITLEMENTS` values were added.)

**`@MainActor` is the default.** `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and `SWIFT_APPROACHABLE_CONCURRENCY = YES` are set project-wide: every unannotated type, function, and closure is main-actor isolated. Background work must be opted out explicitly — see `nonisolated final class AudioAnalyzer`, `nonisolated struct AudioSnapshot`, and `TapSession` and `TapFeed` in `SystemAudioTap.swift`. Don't add `@MainActor` annotations; they're redundant. `SWIFT_VERSION = 6.0`, so isolation violations are **errors**, not warnings: anything reachable from the audio thread or the Metal draw callback must be explicitly `nonisolated`. Marking the _type_ `nonisolated` (rather than each member) is the cheap fix — that is why `AudioSnapshot` carries the annotation even though its members look inert.

**`INFOPLIST_KEY_*` only accepts Apple's known keys — arbitrary suffixes are silently dropped.** `GENERATE_INFOPLIST_FILE = YES` and most plist keys go in as `INFOPLIST_KEY_*` build settings: `NSAppleEventsUsageDescription`, `NSMicrophoneUsageDescription`, `NSHumanReadableCopyright`, `LSApplicationCategoryType`, `ITSAppUsesNonExemptEncryption = NO` (that last one pre-answers App Store Connect's export-compliance prompt on every upload). But a _third-party_ key like `SUFeedURL` never reaches the built Info.plist — no warning, no build failure, and `INFOPLIST_KEY_SUFeedURL` sat in this project doing nothing until it was caught by inspecting a built bundle. For those, set **both** `INFOPLIST_FILE` and `GENERATE_INFOPLIST_FILE = YES`: the file is the base and the generated keys merge on top. `NSAudioCaptureUsageDescription` isn't on the list either, although it is Apple's own. So each app target has such a file: `Synesthia-Info.plist` holds that one key, and `Synesthia-Direct-Info.plist` holds it and Sparkle's three. Keep the sentence the same in both. It ends with `$(AUDIO_CAPTURE_NOTE)`, a build setting that only the project's `Debug` configuration has: there the app can remember songs, and the dialog says what is kept. `scripts/check-build.sh` reads the sentence in the built app.

**Privacy manifest**: `Synesthia/PrivacyInfo.xcprivacy` declares no tracking, no collected data, and one `UserDefaults` access reason. It is picked up automatically by the synchronized group. Its contents must stay in sync with the App Store Connect privacy answers. Host time is `CACurrentMediaTime()`: `mach_absolute_time()` and `systemUptime` are on Apple's list of calls that need a reason there.

**Shared scheme**: `Synesthia.xcodeproj/xcshareddata/xcschemes/Synesthia.xcscheme` is checked in so `xcodebuild -scheme Synesthia` works on a clean clone / in CI without relying on Xcode's implicit scheme autocreation.

**Entitlements**: three files at the repo root (deliberately outside the synced `Synesthia/` folder so they aren't treated as sources/resources), selected per configuration via `CODE_SIGN_ENTITLEMENTS`. All carry sandbox, audio-input, user-selected read-only files, and app-scope bookmarks (the file source persists across launches via a security-scoped bookmark). `Synesthia-Direct.entitlements` adds `automation.apple-events` and a `temporary-exception.apple-events` for `com.apple.Music` and `com.spotify.client`. `Synesthia.entitlements` (App Store) has neither. `Synesthia-Debug.entitlements` is for local builds of both targets, and a file of its own so that whatever is tried out in it can't reach a build that ships. At the moment that is `scripting-targets` in place of the exception: both Players declare access groups, although this file used to say that they don't. The unused `assets.music.read-only` was removed: nothing reads the music library. Build-setting entitlements (`ENABLE_APP_SANDBOX` etc.) are merged with the file at signing time. Sandbox is the usual cause of silent failures when reading files outside the container.

`ENABLE_USER_SCRIPT_SANDBOXING = YES` — build phase scripts cannot freely touch the filesystem; declare inputs/outputs if you add one.

## Localization

`LOCALIZATION_PREFERS_STRING_CATALOGS` and `STRING_CATALOG_GENERATE_SYMBOLS` are enabled, but the current UI uses SwiftUI string literals (they are `LocalizedStringKey`s, so they're catalog-ready). Migrating to a `.xcstrings` catalog with generated symbols is an open roadmap item; new user-facing strings should at minimum remain literal `Text("…")` keys, not computed strings.
