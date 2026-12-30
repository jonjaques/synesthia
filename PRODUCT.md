# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

Two design surfaces, one product record (confirmed scope):

- **The app** — native macOS, SwiftUI + Metal. `SDKROOT = macosx`, for
  **macOS 27 and Apple silicon** alone. No iOS or Catalyst
  target exists. Native macOS conventions (menu bar commands, Settings scene,
  window/fullscreen behavior, keyboard shortcuts, TCC permission flow) are
  product constraints, not stylistic choices. No shipped Impeccable native
  reference covers macOS; `ios.md`/`android.md` do not apply.
- **The site** — `web/`, an Astro + Tailwind static site on Cloudflare Pages
  (`synesthia.app`), self-contained with its own lockfile and Prettier config.
  Platform `web`. Release artifacts are served from R2 by Pages Functions, so
  shipping a version is an upload, not a site rebuild.

## Users

Three confirmed audiences, in priority order:

1. **Fullscreen focal ambience.** Someone who puts Synesthia on a large display
   and _looks at it_ — a room, a party, a wall. The visual is the point; the
   interface should get out of the way and stay gone. This is the primary case
   and the one the app's auto-hiding chrome already serves.
2. **VJs and performers.** Live use: sets, streams, events. They care about
   control latency, reachable palette/parameter tuning, and not failing in front
   of an audience.
3. **Audio-curious tinkerers.** They value that a real 64-band FFT drives
   shaders on the GPU, read `docs/`, and may write a visualizer against the plugin
   contract. Fidelity and technical candor land with them; marketing gloss does
   not.

**Not a priority audience:** the background-companion case (app parked in a
small window on a second display while the user works, where glanceable
now-playing outranks spectacle). Now-playing exists and works, but it is a layer
on the visual, not the reason to open the app.

## Product Purpose

Synesthia turns whatever the Mac is playing into light. A Hann-windowed
2048-point FFT (Accelerate/vDSP) runs over live audio and publishes 64
log-spaced bands (30 Hz–16 kHz), a 256-sample waveform, bass/mid/treble/level
scalars, and a beat envelope; those drive pluggable Metal visualizers at the
display's full refresh rate.

Success is that the picture reads as _this_ music rather than generic motion —
bass moves differently from treble, transients hit.

## Positioning

Four claims a neighboring visualizer could not truthfully copy without doing the
same work:

- **Tone-reactive, not level-reactive.** Every visual is driven by the banded
  spectrum, not one amplitude number. In Medusa each jellyfish has a register of
  its own; Lissajous draws the two strongest notes in each third of the spectrum
  against each other.
- **Now-playing for zero permissions.** Title, artist, album, and player icon
  come from the distributed notifications Music and Spotify already broadcast
  system-wide — public API, no entitlement, no prompt, no library access, no
  MediaRemote. Both distribution channels have it.
- **Nothing gated behind a grant to evaluate it.** A bundled demo track is one
  click away on first launch; permissions are opt-in, per source, explained before they're
  requested. This is for review/testing purposes.
- **Real GPU residency.** Compute kernels and device-private ping-pong buffers,
  the 210,000 grains of Cymatics and up to 490,000 growing tips of Mycelium simulated
  entirely on the GPU, occlusion pausing, adaptive render scale.

## Operating Context

- **The app runs in front of another app's audio.** The normal state is: user is
  in Spotify, a browser, or a game; Synesthia renders behind or beside it, often
  fullscreen, often unattended for long stretches. It is frequently not the
  focused app.
- **Audio sources** (the menu at the end of the pod for the sound, and the Playback menu): System audio (a Core Audio
  tap, whose System Audio Recording permission covers sound only; everything the
  Mac plays, or only Music and Spotify), Audio input
  (mic/line-in/interface, device picker), Audio file (local file, looped, still chosen at the next
  launch via a security-scoped bookmark, also when its drive is only plugged in again later). Plus the bundled
  demo track.
- **Permission flow is part of the experience, not an aside.** First-run welcome
  sheet explains each source and its cost; macOS doesn't say whether system
  audio is allowed, so the app goes by whether it hears anything; a Debug build
  is a separate TCC subject from a shipped one.
- **Two channels with different capabilities.** Mac App Store (`Release`) and
  notarized direct download with Sparkle (`Direct`). Controlling the Player and
  the covers Music hands over exist only in the direct build, opt-in for each
  Player, and only after a click on "Connect Music" or "Connect Spotify".
- **The site's job** is to show what the app does with music, the download, and support — plus `/appcast.xml`,
  `/download`, `/downloads/*` as live release infrastructure.

## Capabilities and Constraints

**Confirmed app capabilities**

- Twenty-two visualizers: **Nebula**, **Spectrum Tunnel**, **Aurora**, **Bars**,
  **Holidays**, **Night Drive**, **Event Horizon**, **Silk**, **Cymatics**, **Fireworks**,
  **Mycelium**, **Ink**, **Ferrofluid**, **Pulsar**, **Kaleido**, **Laser Show**,
  **Medusa**, **Marbling**, **Murmuration**, **Cathedral**, **Lissajous**, **Rain**.
- Five palettes (Prism, Ember, Ocean, Violet, Mono), one of the colors that a visualizer was
  designed with, and one made of the colors of the cover that
  is showing, which in the App Store build only a file can have. Each visualizer keeps a Palette,
  Sensitivity, Speed and options (at most 8) of its own.
- **The gallery** (⌘G) shows all visualizers at once over the lower part of the canvas. It stays open
  after a pick, so somebody can try one after another. It is also where a visualizer is marked as a
  favorite, which comes on twice as often, or hidden, so that it never comes on by itself. A hidden
  one can still be picked.
- **The timeline**: a song that has a map shows its Sections and Drops on a line under its title, and
  a click goes there. That is a file, as soon as it is analyzed, and the Demo Track. In local builds it is also a song from Music
  or Spotify that is remembered, and with a Player that isn't connected the line only shows where the
  music is.
- Switching visualizers crossfades. The app also goes on to another one by itself
  (**Change with the Music**, ⇧⌘A). In a file and in the Demo Track that is where a new part of
  the song begins, and with a cut on a Drop. With a microphone it is on a bar line, and with
  system audio on a kick after 30 to 60 seconds. Each has at least 20 seconds. It picks one that
  suits what is going on in the music. On for a new user, as it was for somebody who updates, and
  off as soon as somebody picks a visualizer. Whoever turns it off keeps the one that is on. Always off
  with Reduce Motion.
- **Normalize Loudness** (Settings, ⌘,, on by default): slow auto-gain so a
  quiet mic and loud mastered music read the same without retuning.
- The picture belongs to what is heard, not to what is being played: the app allows
  for the time that the speakers say they take, and the display too. For headphones
  and receivers that don't say it right, Settings has a **Picture Delay**, and every
  output device keeps its own.
- Full-screen edge to edge; chrome
  auto-hides after 3 s of pointer stillness. Renders at display refresh
  including 120 Hz ProMotion while the app is in front and music plays, at 30 fps
  behind other apps; stops rendering entirely when occluded; keeps the display awake
  only while audio is playing and the canvas can be seen.
- Keyboard: `Space` play/pause of a file, the Demo Track or a connected Player · `⌘G` gallery · `⌘1`–`⌘9` the first nine visualizers · `⇧⌘A` change with the music
  · `⌘I` options · `⌘D` next Drop · `⌥⌘→/←` Section · `⇧⌘→/←` 5 seconds · `⌘→/←` track · `⌘L`
  listen · `⌘O` open file · `⌃⌘F` fullscreen. In the gallery the arrows, `Return`, `F`, `H` and `Esc`,
  which it lists itself.
- No accounts and no analytics in the app. The direct download uses the network for updates
  only, with Sparkle, which is its one dependency. The App Store build has neither.
  Audio is analyzed in memory and never saved or transmitted. The app holds the last
  16 seconds at most, to find the beat. A file that is opened is analyzed as a whole,
  on the Mac, to know its Drops and Sections before they come. Stored data is local
  preferences plus one file bookmark. `PrivacyInfo.xcprivacy` declares no tracking and
  no collected data. With `PLAYER_INTEGRATION`, which only local builds have, the app also
  loads Spotify's covers and, for whoever turns it on, sends Apple a fingerprint to ask
  Shazam what is playing. Remember Songs, a switch of its own, is the exception to the 16
  seconds: a song from Music or Spotify, 12 minutes at most, stays in memory until its map
  is made. What the app keeps on the Mac after that is a fingerprint of the song and a map
  of its beats, without sound or titles (`docs/adr/0007-song-memory-keeps-no-sound.md`).

**Durable constraints**

- **macOS 27 and Apple silicon, without fallbacks.** Older Macs stay on 1.4.0.
  That was the last version for macOS 15 and 26 and for Intel. The site and the README
  link to it, and it stays in the update feed (`scripts/check-appcast.py`).
- **What is new about the Players is in local builds only**, behind
  `PLAYER_INTEGRATION`, until Jon lifts it
  (`docs/adr/0005-player-integration-in-local-builds.md`). Nothing a user reads
  mentions it. The choice to hear only Music and Spotify isn't behind it, because
  it only leaves sound out.
- **App Sandbox** in both targets. The store build carries no Apple Events
  entitlement and no `network.client`; the release script asserts against the
  built archive that no automation entitlement, no code that sends an Apple
  Event, and no Sparkle leaked into it.
- **Plugin contract**: a visualizer is a `Visualizer` class + its `Pipelines` +
  descriptor + shader functions in a `.metal` file of its own. It has at most 8
  options, each delivered to the shader's `p` at the slot it
  declares. New UI is generated from descriptors, so a visualizer's controls are not
  hand-designed per visualizer.
- **Audio never publishes into SwiftUI.** The render loop pulls snapshots; only
  now-playing and app state are observable. Anything touching the audio thread
  or draw callback must be `nonisolated`.
- The site is a separate project: run its scripts from inside `web/`, not from
  the Makefile.

**Explicitly open product facts**

- **Localization.** All UI strings are SwiftUI literals. String catalogs are
  enabled but unmigrated; new user-facing strings must stay literal
  `Text("…")` keys, never computed strings.
- **App Store listing does not exist yet.** `APP_STORE_AVAILABLE = false`,
  `APP_STORE_URL` is a placeholder ID. The direct download is live.
- Site placeholder: the `@synesthia_app` social handle doesn't exist. Mail goes to
  me@jonjaques.com (`CONTACT` in `web/src/consts.ts`), because synesthia.app has none.

**Commercial model (confirmed)**

Free as the direct download from synesthia.app; **paid, as a one-time purchase,
on the Mac App Store**. The source is MIT and public, so the store price buys
convenience, updates through Apple, and support of the project — not access.
It has a live consequence: the site currently advertises a single free price for
the product: `offers.price: '0'` in the `softwareApplication` JSON-LD and "Free."
in the hero, both in `web/src/pages/index.astro`, `SITE.description` in
`web/src/consts.ts`, and "Synesthia is free" in `web/src/pages/support.astro`.
All four are wrong the moment the paid listing exists. Price
must be stated per channel before `APP_STORE_AVAILABLE` is flipped.

## Brand Commitments

- **Name and wordmark are reserved.** The MIT grant covers the source only; the
  Synesthia name, wordmark, and app icon (`Synesthia/Icon.icon`,
  `Synesthia/IconDebug.icon`, `assets/Icon Exports/`, `scripts/make-app-icon.mjs`)
  are excluded. Forks must ship under their own name and mark.
- **The icon is the only mark.** Every favicon and touch icon on the site is
  derived from the Icon Composer export by `npm run assets`; there is no
  hand-drawn version and none should be made.
- Established copy, unchanged unless the user changes it: site title **"Music
  you can see"**, tagline **"Music visualizer for macOS"**, App Store subtitle
  **"See what your Mac is playing"**.
- **Voice: precise and technically candid, no hype.** Consistent across README,
  `docs/`, the App Store drafts, and the site — it explains the mechanism, names
  what a feature costs the user, and states absences plainly ("it is the honest
  state before either exists"). Superlatives and vague benefit language are off
  voice.
- **Direction for the site:** few words and large pictures, all of them made by the app's
  own code. No simulated effects standing in for the app's output. Up to 1.4 Jon's
  direction was "restrained, near-business-card composure". The page of 2.0 is larger and
  louder than that (`DESIGN.md`), and he hasn't seen it yet.
- The site is dark-only (`color-scheme: dark`, theme color `#000000`).

## Evidence on Hand

Real, usable:

- **Pictures and films of every visualizer**, drawn by the app's own code from
  the moments in `web/scripts/pictures.json` with `npm run pictures`, and smaller ones for
  the gallery in `Synesthia/Resources/Thumbnails/`. Pictures of the window come from
  `make screenshots`, which drives the real app. **None of those has been taken of 2.0 yet.**
- **The bundled demo track** (`Synesthia/Resources/DemoLoop.m4a`, two minutes
  with two Drops, generated deterministically by `make demo-track`, and its
  Song Map, so the first Drop is known before it comes) — a demonstrable,
  permission-free first-run experience.
- **Public source** at github.com/jonjaques/synesthia (MIT), issues as the
  support channel, and developer docs in `docs/` (architecture, audio pipeline,
  rendering, visualizers, macOS integration, distribution).
- **Verifiable release facts** in `web/src/consts.ts`: version, macOS and chip, and the last
  version for older Macs. Read them from there; they are maintained with the release.
- `PrivacyInfo.xcprivacy` and the App Privacy answers back every privacy claim.

**Absent — must not be fabricated:** no testimonials, no press, no reviews, no
user or download counts, no awards, no benchmark numbers beyond what the code
demonstrably does, no customer logos. There is no App Store rating because there
is no listing. Performance claims are limited to what is implemented (64 bands,
2048-point FFT, display-rate rendering).

## Product Principles

1. **The picture is the product; the interface is scaffolding.** Anything
   persistent that isn't the visual has to earn its pixels, and should be able
   to disappear.
2. **Never make a user pay a permission to find out if it's any good.** Working
   before granting is a feature, and the order — demonstrate, then explain, then
   ask — is fixed.
3. **Say what it costs.** Every permission, channel difference, and absent
   feature is named plainly at the moment it matters. Candor is the brand.
4. **Reactive means banded.** New visuals must be driven by spectrum, waveform,
   or transients — not by one loudness number dressed up as motion.
5. **Native, and quiet about it.** Real macOS behavior — menus, Settings,
   fullscreen, shortcuts, Reduce Motion, VoiceOver, ProMotion — over invented
   chrome.

## Accessibility & Inclusion

- **Reduce Motion is honored** and treated as a correctness requirement, not a
  nicety: it damps beat-driven flashing and smooths brightness. Any new visual
  with transient-driven luminance changes must respect it.
- **VoiceOver labels throughout.** The gallery reads as a list with what is on, favorite or hidden, and
  the timeline is a slider that goes from mark to mark. `ChoosingTests` reads them as VoiceOver does. Every
  error, every banner and the card for a missing permission is said when it comes up (`SaidAloudTests`).
- **Increase Contrast** makes the quiet words and lines over the canvas nearly as strong as the rest.
- **Every core action has a keyboard path** (source, transport, timeline, gallery,
  fullscreen, options), and it is in the menu bar. The sliders are only in the options. A key brings
  the chrome back as the pointer does.
- **Photosensitivity is a live risk** for this product category: rapid
  full-canvas luminance swings on a large display are the failure mode to design
  against, and Reduce Motion is the sanctioned escape hatch.
