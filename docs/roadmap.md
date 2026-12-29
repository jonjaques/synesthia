# Roadmap assessment

The README's [list](../README.md#what-may-come-next) says _what_ we might
build; this document records an assessment of each item — how feasible it is
in the current codebase, roughly what it costs, and which ones depend on
platform realities outside our control. The platform claims were researched in
July 2026 and are dated because they will drift (Apple changes TCC and
private-framework policy between point releases). Sources at the bottom.

The short version: the first thing to decide is what 2.0 has built and keeps to local
builds, under [Lifting the flag](#lifting-the-flag). The four items with the most to gain
for the work have shipped (loudness normalization, GPU-compute particles, multi-player
now-playing, and beat-synced switching). What else is left is waiting for a reason. The
screen saver target should wait longest — the third-party screen saver story on macOS 26
is in bad shape.

## Lifting the flag

**Jon decides this, and nobody else.** It isn't in the README's list either, because nothing
that people read mentions it.

`PLAYER_INTEGRATION` keeps four things in local builds: the Beat Clock on system audio, song
memory, names from Shazam, and Spotify's covers. Song memory is also what gives a song from Music
or Spotify its timeline, and what lets somebody go to another place in it once the Player is
connected. They are built and tested. [Decision record
0005](adr/0005-player-integration-in-local-builds.md) says why nobody else gets them yet: neither
Spotify nor Apple has confirmed that its terms allow an app to analyze what their players play.

It is worth a lot. Most people play from Music or Spotify, and with the flag off Synesthia follows
those songs by their Hits. A picture that goes by Hits is on the beat far less often than one that
goes by the clock ([decision record 0006](adr/0006-the-beat-comes-from-the-last-16-seconds.md)).

### What nobody knows yet

All of this was built without a person at the Mac, so the app itself has only heard songs that a
script wrote, from Players that a test made up.

- How the clock does on released songs and with live drummers. Its reference in Python
  (`scripts/songs/beat_clock.py`) was measured on eleven others, all with a steady tempo: seven pieces
  of background music that come with Apple's apps, and four built of Apple's loops. Eight passed every
  limit, and in two only 83% and 72% of the beats were right. Where the clock is unsure, the Pulses
  have half their strength. Nor has anybody watched it follow the tap for an hour.
- Whether `scripting-targets` gets Music and Spotify to answer in our own sandboxed app. The codes
  for Music come from its dictionary, and those for Spotify from published copies.
- Whether Shazam answers at all, and how often it is right. No test may ask it.
- How well song memory learns from a real Player. It turned down 42 of 205 pieces, because Music
  Understanding didn't agree with itself about them.

So live with a local build for some weeks first. `make probes` has a page for each question that
only a person can answer, and Debug ▸ Show Beat Clock shows what the clock thinks.

### What the direct download takes

- **The terms once more.** Spotify's forbid "ingesting Spotify Content into a machine learning or AI
  model", and Apple's forbid software that would "scrape, copy, or perform measurement, analysis, or
  monitoring of" what its services play. ShazamKit has terms of its own. Now it is about other
  people's Macs.
- **The build.** The condition in `Direct`, the entitlements that worked in local builds, and
  ShazamKit ticked for `com.jonjaques.Synesthia` on Apple's developer site. The build setting
  `AUDIO_CAPTURE_NOTE` has the end of the sentence in macOS's dialog, and `Direct` needs it too.
- **`scripts/check-build.sh`.** The rows of its table that say no for `Direct`, and the `case` below
  the table that expects the sentence of the dialog. `make healthcheck` ends by giving the script the
  `Debug` app as a `Direct` one, which has to fail, so that step needs another way to be wrong.
- **What people read.** The privacy page has to say that the sound of a song stays in memory while it
  plays, for up to 12 minutes, that a map and a fingerprint of it are kept, that Shazam gets a
  fingerprint, and that covers come from Spotify's server. The support page says that a file is
  followed better than Music and Spotify, and the landing page says what it does for "everything else
  your Mac plays", both also that there are no bar lines and no timeline then. The README has the
  same. Everywhere, connecting a Player means play, pause and skip, and nobody reads that Synesthia
  asks where the song is or goes to another place in it. The sentence in macOS's dialog for
  Automation (`INFOPLIST_KEY_NSAppleEventsUsageDescription`) doesn't say it either. `PrivacyInfo.xcprivacy` needs the reason `C617.1` for
  `NSPrivacyAccessedAPICategoryFileTimestamp`, because song memory goes by the dates of its files.
- **Shazam's conditions.** An app that shows a song it found has to link to Apple Music the way
  Apple's guidelines ask for. [Asking Shazam](macos-integration.md#asking-shazam-songnames) has the
  details at its end.
- **People who come from 1.4.** They have the buttons already and never clicked "Connect Spotify",
  which is what says where covers come from. They need a "Show Spotify's covers".
- **Both switches stay off at first**, Remember Songs and Ask Shazam for Names.

### What the App Store takes on top

That build has no Player Control, no sentence for Apple Events and no `network.client`. Apple wants
consent before an app keeps a record of what somebody does (guideline 2.5.14), and can ask whether
Spotify allows its covers to be shown (5.2.2). So a build goes to TestFlight's review for external
testers and then to App Review, held back from release, before anything is announced. A version
[without control of the Players](#apple-events-in-the-mac-app-store-build) should be in the store
first. An access group is the way Apple's documentation tells a sandboxed app to take, and one app
with it is in the store, but nobody has asked about ours.

If Spotify or Apple objects afterwards, the condition goes out of `Direct` again and the app is what
it was before.

## What nobody has measured

These matter with the flag off, too.

- **Slower Macs.** A visualizer may take the GPU 3 ms a frame at 2880 × 1800 on an M6. That is a guess at
  what an M1 can take, and nobody has tried one. Where it is too much, the app draws fewer pixels.
- **Batteries.** To follow the beat, the app has 16 seconds of sound analyzed about every six seconds, which
  takes 0.14 s. That should be little.
- **Speakers and headphones.** They say how late their sound is, and the picture waits for that long.
  Nobody has checked with Bluetooth or AirPlay whether it is true.
- **Hits after a Drop.** With system audio the picture goes by the Hits, and after the Drops of two of the test songs
  there is hardly one. In the loud part of the drum and bass there is none for up to 24 seconds. Most visualizers go on
  by themselves then, as their sections in [visualizers.md](visualizers.md) say. Nobody has looked into finding more
  Hits there.

## Already shipped

- **Classic bar spectrum** — shipped as the Bars visualizer.
- **Per-visualizer palettes** — shipped: `VisualizerTuning` stores
  `paletteIndex` per visualizer id and `VisualizerSettings` persists tunings
  keyed by id, so every visualizer already remembers its own palette. Only
  the _user-defined_ palettes half of that roadmap entry remains open (see
  below).
- **Loudness normalization** — shipped: `AudioAnalyzer` runs a slow AGC (a
  gated peak tracker on the program level, primed on the first audible pass)
  that shifts both dB mappings, clamped to −12…+24 dB. On by default,
  toggleable via **Normalize Loudness** in the Settings window (⌘,;
  `AppState.loudnessNormalizationEnabled`). As predicted it needed zero
  shader changes; the analyzer tests that asserted the fixed mapping now pin
  it with auto-gain disabled, and a new test section covers convergence,
  the silence gate, and the disable ramp. Sensitivity is now purely a
  visual-response control — worth the release note.
- **Now-playing for Spotify and other players** — shipped, and the assessment
  below it was wrong in the most useful direction. It concluded that
  AppleScript was the only viable route and that the App Store build therefore
  could not have the feature. Both halves turned out to be false, because it
  only considered the two routes it already knew about (MediaRemote, dead since
  15.4; Apple Events, entitlement-bound) and never asked what the players
  themselves volunteer.

  They volunteer everything that matters. Music and Spotify both broadcast
  title, artist, album and play state as **distributed notifications**, which
  cost no entitlement, no TCC prompt, no private API and no polling. The
  blocker in the way of that answer was a widely repeated claim that the App
  Sandbox strips `userInfo` from distributed notifications; it does not — the
  real rule constrains sandboxed _senders_. Verified on macOS 26.5 with an
  ad-hoc-signed sandboxed binary before a line of the feature was written, and
  again end-to-end in the shipping app with both players.

  What that changed, beyond one roadmap item:

  - **The Mac App Store build gained the feature outright**, rather than
    shipping without it. `MUSIC_APP_SOURCE` now gates only transport control
    and cover art. No new entitlement was needed anywhere; the store build
    still contains zero Apple Events, and `build-appstore.sh` still proves it.
  - **A source disappeared instead of one being added.** `.musicApp` was never
    a distinct audio path — Music exposes no stream, so it already went through
    the same capture as System Audio — which meant the picker
    offered two options that sounded identical and differed only in metadata.
    Now-playing became a _layer_ over System Audio, and the roadmap's
    `NowPlayingSource` protocol was unnecessary: `MediaPlayer` is a table row.
  - **The remaining Apple Events became genuinely optional and opt-in.** The
    1 Hz poll is gone. Nothing sends an event until the user clicks
    "Connect Spotify", so the Automation prompt lands one click after they
    asked for exactly that, instead of at launch.
  - **Two things a broadcast can't carry**, both anticipated poorly. Cover art
    isn't in the payload, so the badge draws a palette-derived gradient tile
    with the player's icon instead of a grey square — which reads as
    intentional and costs no network request. And a player only posts on a
    _transition_, so launching into already-playing music shows no badge until
    the next song; asking the connected players closes that where Apple Events exist,
    and the store build picks the badge up a song late.
  - **Spotify's AppleScript flakiness never came up.** The retry tolerance the
    assessment recommended is in place (an empty title is discarded rather
    than published), but the notification path made it nearly moot.

  Still open, and deliberately: only Music and Spotify are in the table. Both
  were verified against real payloads. Players in the iTunes tradition (VOX,
  Swinsian, Doppler) are one row each, plus their name in
  `SystemAudioScope.label`, and need no parsing changes, but shipping
  rows nobody has watched a payload from is guesswork — and an unverified row
  is inert rather than harmful, which makes it tempting. Since 2.0 it isn't quite
  inert: "Only Music and Spotify" hears every app in the table.

- **GPU-compute particle systems** — shipped, and Nebula was rewritten onto
  it. The assessment below was right that the plumbing was friendly: the kernel
  is one more encoder in the same command buffer, and the ~4k CPU ceiling became
  ~131k particles. (Only 1,794 of those turned out to differ from one another, so
  that is how many are simulated now; [visualizers.md](visualizers.md) has the
  story.) Five things it did not anticipate:

  - **The reusable half is worth separating.** `GPUParticleSystem`
    (`ParticleSystem.swift`) owns the device-private ping-pong buffers, the
    seed/step dispatch, the fixed buffer-binding convention, and the instanced
    sprite draw; a visualizer supplies only its state layout and its two
    kernels. A flocking or fluid visualizer starts from there — which is the
    actual point of this item.
  - **Porting the math verbatim would have wasted it.** The kinematic CPU model
    (rotate a direction, ease a radius) ports cleanly and looks identical, which
    is no use at a hundred thousand particles. Nebula now integrates real
    velocity toward a target position, so divergence-free turbulence, comet
    impulses and the shockwave can push particles _off_ the shape: the bodies
    stay legible while the motion between them becomes weather.
  - **Two CPU/GPU mirrors disappeared** instead of being maintained. The
    body-orbit function exists only in MSL now, and the shockwave front is
    worked out from the time since the beat rather than integrated, so the
    particles and the background ring are literally the same wave.
  - **The contract needed three additions**, all cheap, all documented in
    [rendering.md](rendering.md): a `makeComputePipeline` helper; host-derived
    `beatHit`/`trebleHit` rising edges, because a kernel has no memory of the
    previous frame's envelope and so cannot detect an event itself; and 16
    option slots instead of 8, declared in MSL as an indexable `float p[16]` —
    which is also what the data-only plugin host below will need. Both structs
    now assert their own size, so the byte-identical invariant is checked
    rather than remembered.
  - **Tuning does not survive a 20× count change.** Sprite sizes and
    intensities both have to scale down with density or a dense cloud is a
    white disc; point sprites had to become instanced quads (orientable, so a
    particle stretches along its own velocity); and bloom had to be done
    properly — two cheaper approximations off the mip chain both read as
    blocks. (Now every light draws its own glow, and nothing is blurred.)

- **Beat-synced scene changes** — shipped in 1.4 as **Switch Automatically**, together with
  the crossfade the assessment called its polish half. It turned out to be the bigger
  half, and it improves switching by hand just as much. In 2.0
  [the Director](rendering.md#the-director) took its place. How the assessment held up:

  - **"Every N beats with a minimum-interval floor" was the right v1.** It counted the
    kicks that the analyzer hears, and nobody had to know what a bar is. The Director does
    know: it goes by Drops, Sections and bar lines, and there is nothing left to set.
  - **Asking ahead of the beat** works as predicted: the next visualizer is built in the
    background a few seconds early, and the switch then happens on the very frame.
  - **The stored choice doesn't churn.** The Director changes
    `AppState.visualizerID` without writing it to `UserDefaults`, so the next launch
    starts with the visualizer the user picked.
  - **Reduce Motion gates all of it.** The Director is off whatever its setting
    says, and a switch by hand is a plain dissolve.
  - **What it didn't foresee** is that every visualizer took its target straight from the
    `MTKView`. All of them now draw into a `FrameTarget`, which is the drawable or a
    texture, and that is also what a thumbnail or a video export would need.

## Feasible, but wait for a reason

### User-defined color palettes

The plumbing for this is in place since the Palette **Cover**, which runs through
any four colors. They reach the shaders in the last twelve floats of `VizUniforms`,
and `paletteWave` turns them into a gradient without a corner or a seam. A palette
of the user's own would be four more colors in the same place, so no shader would
have to change.

What is left is the real work: an editor, a place to store what it makes, and a
picker that isn't a fixed row of swatches any more.

### A Palette that follows the key

The colors would go with the key of the song, which suits an app of this name. The 16 seconds of a Reading
aren't enough: 61% of them name the key that the whole song has. The analysis of a whole song knows better, but a Song Map
doesn't keep the key yet. With it, and `SongMap.version` counted up, this would work in files, and nowhere else until
the flag is lifted.

### More visualizers

Nobody has drawn these yet: a skyline equalizer, a lava lamp, a Tesla globe, hexagonal pillars, code rain, moiré,
a soap film, light on the floor of a pool, coral, paper cutouts, a pendulum wave, clockwork, a warp starfield, a
circuit board, a broken broadcast, storm clouds, magma. [visualizers.md](visualizers.md#when-one-is-done) says
what one has to do.

### Put off with 2.0

MilkDrop presets, lyrics, HDR, a recording mode and an iPad version didn't get into 2.0. Two more won't get into any
version as things are, because their terms say so: MusicKit, whose content "cannot be synchronized with any other content", and
Spotify's Web API, which allows five users without a business agreement.

### Apple Events in the Mac App Store build

**Not currently planned, recorded because it is the obvious next question.**
The store build shows what is playing but cannot pause it or show real cover
art, because it ships no Apple Events at all. Closing that gap means asking
App Review for `com.apple.security.automation.apple-events` plus
`scripting-targets` with the access groups that Music and Spotify declare. No
exception is needed for either, which this page used to say. Local builds are
signed that way already, so by the time anybody asks, it has been tried.

That is a real, granted-in-practice request — apps do ship it — but it is
deliberately declined for now. It reintroduces the single largest review risk
the project spent effort removing (see
[app-store-launch-plan.md](app-store-launch-plan.md) §B5). That is not a
permanent objection.

The argument for revisiting it gets stronger with time, not weaker: an app with
a clean review history asking for a scoped exception, whose whole
now-playing feature demonstrably works _without_ it, is a far easier
conversation than a first submission asking for the same thing as a
prerequisite. The order matters — ship layer 2, then ask for layer 3.

If it is ever taken up, the code side is nearly free. `PlayerRemote` is already
behind one flag, `PlayerRemote.connect` is already the single opt-in gate, and
`check-build.sh` compares the players in the entitlements with the ones in the
code. The work is in the entitlements, the review notes and a few rows of that
script — not in the app.

### True external plugins

More ready than the roadmap implies: `VisualizerRegistry.shared.register(_:)`
already exists (nothing calls it), the `Visualizer` protocol is a single
`draw` method, and shipping MSL source compiled at load with
`MTLDevice.makeLibrary(source:)` is the documented intent in
`Shared.h` and [rendering.md](rendering.md). The practical flavor is
**data-only** plugins: a manifest (id, name, options, entry points) plus MSL
fragment source, executed by a generic host visualizer doing the standard
fullscreen-triangle encode. That host exists: it is `FullscreenShaderVisualizer`,
which new built-ins start from too. The other piece is there as well: options reach
the shader as an indexable `float p[16]`, so a host can map a manifest's declared
options onto slots without knowing their names. Data-only plugins are sandbox- and
App-Store-safe. Loading native `.bundle`s (the README's original phrasing)
is not: library validation, code-signing, and review risk. Ranked below the
items above only because demand is unproven until there's an audience asking
for it.

## Deprioritized

### Screen saver target

Researched July 2026, and the platform story is bad. Third-party screen
savers must ship as `.saver` plugins loaded by `legacyScreenSaver.appex` —
Apple's new screensaver engine is private — and macOS 26 made the legacy
host worse: it no longer sends `stopAnimation` or destroys instances,
third-party savers break multi-display setups, and the settings UI launches
duplicate instances (see the Aerial project's tracking issue). The killer
for Synesthia specifically: the renderer needs live audio, a saver runs
inside Apple's host process, so the System Audio Recording grant
would belong to `legacyScreenSaver`, not to us — a permissions story
somewhere between confusing and broken.

The same itch is better scratched by an in-app **ambient mode** (fullscreen

- idle detection), which reuses the render stack with none of this.
  Re-evaluate only if Apple opens the new engine to third parties.

## Housekeeping (worthwhile, not exciting)

- **String Catalog localization** — UI strings are literal
  `LocalizedStringKey`s and `STRING_CATALOG_GENERATE_SYMBOLS` is already
  enabled, so migration is mechanical. Blocks actual localization; nothing
  else.
- **Visualizer test coverage** — the layout half of this shipped with the
  compute work: `VizUniformsTests` pins the 312-byte contract field by field,
  the contiguity of the option block, the parameter mapping, and that every
  registered descriptor fits the slot count (with a `static_assert` doing the
  same on the MSL side). The CPU half of every visualizer now has tests of its
  own, and `make visualizers` measures the pictures.

## Sources (July 2026)

- [ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)
  — the perl-host workaround, and a good summary of the 15.4 lockdown
- [LyricFever #94](https://github.com/aviwad/LyricFever/issues/94) —
  `MRMediaRemoteGetNowPlayingInfo` returning nil on 15.4+
- [BetterTouchTool forum](https://community.folivora.ai/t/now-playing-is-no-longer-working-on-macos-15-4/42802)
  — Now Playing breakage on 15.4 as it hit shipping apps
- [Apple Developer Forums: macOS 26 Tahoe screen saver issues](https://developer.apple.com/forums/thread/787444)
- [Aerial #1396](https://github.com/JohnCoates/Aerial/issues/1396) —
  legacyScreenSaver breakage on macOS 26 tracked by the largest third-party
  saver
- [Wade Tregaskis: How to make a macOS screen saver](https://wadetregaskis.com/how-to-make-a-macos-screen-saver/)
  — the `.saver`/`legacyScreenSaver` architecture explained
- [Spotify community: "You broke AppleScript (Again)"](https://community.spotify.com/t5/Desktop-Mac/You-broke-AppleScript-Again/td-p/4937134)
  — AppleScript metadata flakiness reports
