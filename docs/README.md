# Synesthia developer documentation

Synesthia is a macOS music visualizer: it listens to audio (anything your Mac plays,
a microphone, or a local file), analyzes it in real time, and renders GPU visuals that
react to what it hears.

These documents explain how the app works for a developer who is comfortable
with object-oriented programming but not necessarily with audio processing,
GPU graphics, or the macOS/Swift/Metal ecosystem. Domain concepts (FFT,
shaders, Apple Events, sandboxing…) are introduced where they're used.

## Reading order

1. **[Architecture](architecture.md)** — the big picture: the components,
   how data flows between them, and the threading model. Start here.
2. **[Audio pipeline](audio-pipeline.md)** — where audio comes from and how
   raw samples become the `AudioSnapshot` that drives every visual, and how the
   app knows where the beat is.
3. **[Rendering](rendering.md)** — how frames get drawn: Metal in a nutshell,
   the render loop, and the CPU→GPU data contract.
4. **[Visualizers](visualizers.md)** — the plugin system, how the
   built-in visualizers work, and a step-by-step guide to writing a new one and
   checking it.
5. **[macOS integration](macos-integration.md)** — permissions, sandboxing,
   reading and driving other apps' playback, window chrome, and the Xcode project's
   non-obvious configuration choices.

## Vocabulary and decisions

- **[CONTEXT.md](../CONTEXT.md)** — the glossary. What a Source, a Player, a Tuning
  and a Snapshot are, and which words not to use for them. The documents above
  describe how things work; this one pins down what they're called.
- **[Decision records](adr/)** — choices that were made against a real alternative,
  where a reader would otherwise wonder why the code looks like this. The documents
  above explain the current design; these explain why it isn't the obvious one.
- **Plans** (`docs/plans/`) — proposed work not yet carried out, one file each.
  A carried-out plan is deleted rather than annotated, so this is always a list of
  work still to do. Right now there is none.

## Process

- **[Autonomy](autonomy.md)** — how work is queued as GitHub issues and worked
  unattended, what an agent may merge on its own, and the three queries that show
  everything waiting on a human. Releases are never autonomous.

## Source map

```
Synesthia/
├── SynesthiaApp.swift            App entry point and its window
├── AppCommands.swift             The menu bar
├── AppState.swift                Central state hub and composition root
├── PlaybackPolicy.swift          Its decisions, extracted pure and testable
├── TransportPresentation.swift   What the UI says about the current source
├── PlayerIntegration.swift       Whether this is a local build with the Players' new parts
├── DirectorSettings.swift        Whether the Director is on, hidden visualizers, favorites
├── ContentView.swift             A window: the canvas and what is over it
├── Chrome/                       What is over the canvas
│   ├── ChromeStyle.swift         The glass, its shapes, and the buttons on it
│   ├── CanvasChrome.swift        What is open, and when it fades
│   ├── CanvasControls.swift      Lays all of it out
│   ├── SoundPod.swift            What is playing, its buttons and where it comes from
│   ├── HeardSong.swift           …its cover, its name and its timeline
│   ├── SongTimeline.swift        Where the marks on that are, and what a click means
│   ├── PicturePod.swift          The visualizer that is on, its options, full screen
│   ├── Gallery.swift             All visualizers: the keys, and the layout
│   ├── GalleryView.swift         …and what that looks like
│   ├── Thumbnails.swift          Their pictures
│   ├── OptionsPanel.swift        The sliders, made from a descriptor
│   ├── Announcement.swift        What VoiceOver says when nobody has asked
│   ├── ArtworkTile.swift         The cover, or a gradient in its place
│   └── PermissionCard.swift      What is missing, and where to allow it
├── SettingsView.swift            The Settings window
├── WelcomeView.swift             First-run explainer: sources and permissions
├── WindowChrome.swift            Strips the title bar off the AppKit window
├── Updater.swift                 Sparkle glue; direct-download build only
├── Resources/DemoLoop.m4a        Bundled demo track (needs no permissions)
├── Resources/DemoLoop.songmap    …and its Song Map, so that nobody has to wait for one
├── Resources/Thumbnails/         A picture of each visualizer, for the gallery
├── Audio/
│   ├── AudioAnalyzer.swift       FFT analysis; produces AudioSnapshot
│   ├── AudioSources.swift        The audio capture/playback engines
│   ├── FileTags.swift            What a file says about itself
│   ├── LastFile.swift            The file from last time, and whether it is still there
│   ├── FileDeck.swift            What plays a file, through whatever the Mac plays to
│   ├── ListeningUnit.swift       …and shows its sound to the analyzer on the way
│   ├── SoundHardware.swift       Which devices the Mac has, without waiting for the answer
│   ├── WayToTheEar.swift         How long a sound takes until somebody hears it
│   ├── SoundIntake.swift         Where they put their sound: Analyzer and SongListener
│   ├── SystemAudioTap.swift      The Mac's own sound, without the screen
│   ├── SystemAudioScope.swift    …all of it, or only Music and Spotify
│   └── TapWatch.swift            What it means when a tap hears nothing
├── Song/
│   ├── SongListener.swift        Has the last 16 seconds read, again and again
│   ├── SongSound.swift           Those 16 seconds
│   ├── Levels.swift              …and how loud they and their bass were
│   ├── Reading.swift             What Music Understanding says about them
│   ├── BeatClock.swift           One steady grid of beats out of all that
│   ├── BeatCount.swift           The count and the pulses that visualizers get
│   ├── HitCount.swift            The same count where nobody listens for the beat
│   ├── BeatGrid.swift            What the Beat Clock and a song with a map have in common
│   ├── DropEar.swift             Hears a Drop, a Build and how much is going on
│   ├── FirstPlay.swift           …in a song that nobody has heard before
│   ├── SongMap.swift             What is known about a whole song
│   ├── SongMapper.swift          Makes one of a file that is opened
│   ├── KnownSong.swift           A song with a map: where it is, and whether the map is right
│   ├── SongFollower.swift        Puts all of that together, frame by frame
│   ├── FrameMoment.swift         Which moment of the sound a frame is about
│   ├── SongMoment.swift          …and this is what visualizers get
│   ├── SongClock.swift           Asked once per frame; decides who is listened to
│   └── SongOverlay.swift         Shows all of it over the canvas; Debug builds only
├── Memory/                       Songs that have played before; only with PLAYER_INTEGRATION
│   ├── SongMemory.swift          Runs all of it, and has the switch
│   ├── PlayersWord.swift         What Players say about a Track: where it is, played whole or not
│   ├── TrackRecorder.swift       The sound of one Track, in memory
│   ├── SongLearner.swift         Makes a map and a signature of that, and checks them
│   ├── SongStore.swift           The files, the catalog made of them, and forgetting
│   ├── SongFinder.swift          Makes signatures and looks them up, with ShazamKit
│   ├── SongRecognizer.swift      Two lookups in a row, or four
│   ├── TrackOnTimeline.swift     Keeps a paused song on the timeline
│   └── SongMemoryViews.swift     The section in Settings and the offer above the pod
├── Music/
│   ├── CoverReader.swift         The colors of the cover that is showing
│   ├── NowPlayingObserver.swift  Reads what Music/Spotify are playing from their
│   │                             distributed notifications — no permission at all
│   ├── PlayerRemote.swift        Buttons, position and covers via Apple Events, opt-in for
│   │                             each Player (compiled out of the App Store build, like
│   │                             the next four)
│   ├── PlayerChannel.swift       Sends them off the main thread, and stops waiting in time
│   ├── PlayerDialect.swift       What each Player calls things
│   ├── PlayerRemoteError.swift   What its errors mean, and what the user reads
│   ├── SpotifyCovers.swift       Covers by link; only with PLAYER_INTEGRATION, like the next two
│   ├── SongNames.swift           When to ask Shazam what is playing, and the switch for it
│   └── ShazamCatalog.swift       Asks it
└── Visualizers/
    ├── VisualizerCore.swift      Plugin protocol, uniforms, settings
    ├── VisualizerRegistry.swift  The list of visualizers, in the order of the menu and the gallery
    ├── Palettes.swift            The colors to choose from
    ├── CoverColors.swift         …and how four of them come out of a cover
    ├── Afterglow.swift           The music, slowly enough for something large to follow
    ├── ParticleSystem.swift      A particle simulation that stays on the GPU
    ├── Shared.h                  What all shaders have in common (build-time compiled)
    ├── MildRed.h                 A red that doesn't flash as soon as a pure one
    ├── Shared.metal              The functions every pass can use
    ├── <Name>.metal              Each visualizer's own shaders: Nebula, Ink, …
    ├── MetalVisualizerView.swift The render loop host
    ├── CanvasTime.swift          What there is to hear when a frame of this canvas is seen
    ├── WayToTheGlass.swift       How long a frame takes until somebody sees it
    ├── Lineup.swift              Which visualizers are alive, and which of them draw
    ├── FrameTarget.swift         What a visualizer draws into: the screen, or a texture
    ├── FrameComposer.swift       Snapshot, beat, cover and tuning → VizUniforms, deterministic
    ├── Crossfade.swift           One visualizer giving way to another
    ├── Director.swift            When to go on to another one, and how
    ├── Cast.swift                …and to which
    ├── SharedDirector.swift      One Director for all windows
    ├── CanvasPower.swift         Frame rate and display sleep, by who may be looking
    ├── RenderScaleLadder.swift   Adaptive resolution
    ├── FrameBacklog.swift        Keeps finished frames from queueing up
    ├── DisplayPace.swift         Draws no more frames than the display takes
    ├── PanelPixels.swift         How many pixels the display can really show
    ├── VisualizerWorkshop.swift  Builds visualizers off the main thread
    ├── RenderPasses.swift        Helpers for visualizers with more than one pass
    ├── MusicTextures.swift       The last 32 beats, for pictures that show more than this moment
    ├── HDRFinish.swift, .metal   Glow, film curve and sRGB, for pictures that are made of light
    ├── Spring.swift              A value on a spring, the same at any frame rate
    ├── Rise.swift                Hears the bass come back, which is a Drop where nobody knows of one: `riseHit`
    ├── FullscreenShaderVisualizer.swift
    │                             One fragment shader, nothing else — where a
    │                             new visualizer starts
    ├── NebulaVisualizer.swift    A cloud of gas and dust with young stars in it
    ├── StarNursery.swift         Which part of Nebula's cloud is there, how far the light of each beat has got, and its camera
    ├── TunnelVisualizer.swift    A flight through rings of thick glass, one for every beat
    ├── RingFlight.swift          Where the camera of Spectrum Tunnel is, and what every ring keeps of its beat
    ├── AuroraVisualizer.swift    Northern lights over a winter lake
    ├── AuroraNight.swift         Where Aurora's curtains hang, how they fold, what the beats send along them, and which place it is
    ├── BarsVisualizer.swift      A hi-fi spectrum analyzer at night, with two needles and a stereo scope
    ├── MeterBridge.swift         What Bars' columns, needles and lamps show, and where its light and camera are
    ├── Faceplate.swift           …where everything is on its front, in a window of any shape
    ├── Engraving.swift           …and the letters on it
    ├── HolidaysVisualizer.swift  A living room on Christmas Eve, with a fire that is a simulation
    ├── HearthFire.swift          What the fire of Holidays, its sparks, its logs and the chain of lights do
    ├── HearthGas.swift           …the gas that burns in it, which is a simulation
    ├── HearthRoom.swift          …and the room, painted once and lit in every frame. Hearth.h says where things stand
    ├── NightDriveVisualizer.swift
    │                             A road at night, through hills made of the last beats
    ├── NightRide.swift           Where its car, its sun and its camera are
    ├── MyceliumVisualizer.swift  Three colonies of living threads, one for each third
    ├── MyceliumGrowth.swift      What Mycelium's threads do in each step, and its rings
    ├── FireworksVisualizer.swift
    │                             Shells that open on the beat over a city by the water
    ├── FireworkShow.swift        Which shells go up in Fireworks, when they open, and what lights the smoke
    ├── EventHorizonVisualizer.swift
    │                             A black hole with a disk of burning gas, and light bent as it is
    ├── HorizonFlight.swift       Where the camera of Event Horizon is, and its rings
    ├── CymaticsVisualizer.swift  Sand on a metal plate that the music makes ring
    ├── SandPlate.swift           When the plate of Cymatics is struck, and by what
    ├── SandFigure.swift          …and the figures that it rings in
    ├── PulsarVisualizer.swift    The last eighteen beats as fine lines, one behind the other
    ├── PulsarChart.swift         How far Pulsar's paper has moved, and what is written on each line of it
    ├── PulsarColors.swift        …and the colors of its lines and accents, in every Palette
    ├── LissajousVisualizer.swift
    │                             An old oscilloscope that draws the notes against each other
    ├── Oscilloscope.swift        Which figures stand on the tube of Lissajous, and when they change
    ├── Intervals.swift           …and which two notes are the strongest in each third of both channels
    ├── SilkVisualizer.swift      A cloth of light, folded over itself, that turns in the dark
    ├── SilkCloth.swift           Which figure the cloth of Silk is, how far it is wrung, and where its camera is
    ├── LaserShowVisualizer.swift
    │                             A club, seen from the crowd: lasers in fog, a wall of LEDs, and people
    ├── LaserDesk.swift           Runs the lasers of Laser Show: a cue for every bar, and a step on every beat
    ├── FerrofluidVisualizer.swift
    │                             A pool of black liquid over a magnet, which the music pulls up into spikes
    ├── FerroPool.swift           The magnet under Ferrofluid's pool, the lamps around it and where its camera is
    ├── MedusaVisualizer.swift    Glass jellyfish in the deep, each with a part of the sound of its own
    ├── MedusaSmack.swift         Where Medusa's jellyfish are, when each takes a stroke, and where their edges were in the last 17 seconds
    ├── MarblingVisualizer.swift  Paint on water that drops and combs turn into marbled paper
    ├── MarblingBath.swift        What falls on Marbling's water and which combs go through it, as a list that the shaders undo
    ├── RainVisualizer.swift      A street at night behind a wet window
    ├── RainNight.swift           What happens in the street of Rain: the beat that runs down it, the gust of a Drop, the hours and the cars
    ├── RainPane.swift            …the water on the glass
    ├── RainStreet.swift          …where every light, house and shop of it is
    ├── RainEvening.swift         …and which of five streets it is tonight
    ├── MurmurationVisualizer.swift
    │                             A hundred thousand starlings over a winter pond at dusk
    ├── StarlingFlight.swift      Where the flock of Murmuration flies, and what each beat, Build and Drop does to it
    ├── WinterDusk.swift          …the light of its evening
    ├── WinterShore.swift         …its trees, reeds and pond, and how each visit begins
    ├── CathedralVisualizer.swift The nave of a Gothic cathedral, lit by the music through its windows
    ├── CathedralWalk.swift       Where its camera is, and what each Section, Build and Drop does to the nave
    ├── CathedralStone.swift      …and its stone, as triangles
    ├── KaleidoVisualizer.swift   A mandala that grows another ring of petals on every beat
    ├── KaleidoScope.swift        How far Kaleido's picture grows in every frame, and which of thirty looks it has
    ├── KaleidoColors.swift       …and its five colors in every Palette, all sets of them about as bright
    ├── CathedralVisualizer.swift
    │                             A flight down a Gothic nave, in the light of its windows
    ├── CathedralWalk.swift       Where the camera of Cathedral is, how the nave bends, and which light is on its way
    ├── CathedralStone.swift      …and the stone, one bay of it, out of which the whole church is made
    ├── InkVisualizer.swift       Watercolor on wet paper
    └── InkHand.swift             What its brushes do, and what pushes the water

SynesthiaTests/                   Swift Testing bundle; audio analysis, the beat, now-playing, the
                                  frame loop's decisions, and what the visualizers
                                  share with their shaders
SynesthiaTests/Songs/             The test songs, and where their beats and the Demo Track's are
Makefile                          Every build/asset/release command in one place
VERSION                           Current marketing version and build number, at a glance
scripts/                          Demo-track generator, screenshot capture, release pipelines
scripts/visualizers/              The tool that draws and measures visualizers without the app
scripts/songs/                    Writes the test songs, and the references for the Beat Clock
docs/releases/                    Release notes, one file per version — what Sparkle shows
web/                              Astro marketing site, and what draws its pictures and films
```

Run `make` for the list of tasks; `CLAUDE.md` at the repo root documents each
one and the constraints behind them.

## What's next

**[Roadmap assessment](roadmap.md)** — every idea on the README's roadmap
list, assessed: feasibility in the current code, rough cost, and the
platform research (dated) behind the ones that depend on Apple's rules.

## Shipping

1. **[Launch plan](app-store-launch-plan.md)** — the single working document:
   what has shipped, what is still blocked, what needs a human, the decisions
   behind the shape of it all, and the verification evidence. **Read this first
   if you're picking the release back up.** The direct download is live; the
   App Store submission is not.
2. **[Distribution](distribution.md)** — how two targets produce two different
   binaries, why player control and Sparkle exist in only one of them,
   versioning, and the build/notarize/publish pipelines.
3. **[App Store metadata](app-store-metadata.md)** — drafts of every listing
   field plus the review notes. Length-checked by `scripts/check-metadata.py`.

---

`CLAUDE.md` (repo root) records build commands and hard-won gotchas;
`README.md` covers the user-facing feature set.
