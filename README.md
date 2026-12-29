# Synesthia

A music visualizer for the Mac. It listens to whatever your Mac is playing, to a microphone or to a
file, and draws it as you hear it. In your own files it also knows where the song is going. It reads
the whole song first, so a drop comes in the picture at the moment it comes in the music.

**[synesthia.app](https://synesthia.app)** has the download, a film of it, and support.

[![macOS 27+](https://img.shields.io/badge/macOS-27%2B-lightgrey)](https://synesthia.app)
[![Apple silicon](https://img.shields.io/badge/Apple-silicon-lightgrey)](https://synesthia.app)
[![license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<img src="Synesthia/Resources/Thumbnails/nebula.jpg" width="32%" alt="Nebula">
<img src="Synesthia/Resources/Thumbnails/tunnel.jpg" width="32%" alt="Spectrum Tunnel">
<img src="Synesthia/Resources/Thumbnails/aurora.jpg" width="32%" alt="Aurora">
<img src="Synesthia/Resources/Thumbnails/bars.jpg" width="32%" alt="Bars">
<img src="Synesthia/Resources/Thumbnails/holidays.jpg" width="32%" alt="Holidays">
<img src="Synesthia/Resources/Thumbnails/night-drive.jpg" width="32%" alt="Night Drive">
<img src="Synesthia/Resources/Thumbnails/event-horizon.jpg" width="32%" alt="Event Horizon">
<img src="Synesthia/Resources/Thumbnails/silk.jpg" width="32%" alt="Silk">
<img src="Synesthia/Resources/Thumbnails/cymatics.jpg" width="32%" alt="Cymatics">
<img src="Synesthia/Resources/Thumbnails/fireworks.jpg" width="32%" alt="Fireworks">
<img src="Synesthia/Resources/Thumbnails/mycelium.jpg" width="32%" alt="Mycelium">
<img src="Synesthia/Resources/Thumbnails/ink.jpg" width="32%" alt="Ink">
<img src="Synesthia/Resources/Thumbnails/ferrofluid.jpg" width="32%" alt="Ferrofluid">
<img src="Synesthia/Resources/Thumbnails/pulsar.jpg" width="32%" alt="Pulsar">
<img src="Synesthia/Resources/Thumbnails/kaleido.jpg" width="32%" alt="Kaleido">
<img src="Synesthia/Resources/Thumbnails/laser-show.jpg" width="32%" alt="Laser Show">
<img src="Synesthia/Resources/Thumbnails/medusa.jpg" width="32%" alt="Medusa">
<img src="Synesthia/Resources/Thumbnails/marbling.jpg" width="32%" alt="Marbling">
<img src="Synesthia/Resources/Thumbnails/murmuration.jpg" width="32%" alt="Murmuration">
<img src="Synesthia/Resources/Thumbnails/cathedral.jpg" width="32%" alt="Cathedral">
<img src="Synesthia/Resources/Thumbnails/lissajous.jpg" width="32%" alt="Lissajous">
<img src="Synesthia/Resources/Thumbnails/rain.jpg" width="32%" alt="Rain">

## Install

**[synesthia.app/download](https://synesthia.app/download)** is the current version, signed and
notarized. It needs macOS 27 and Apple silicon, and it updates itself with Sparkle. Or
[build it from source](#contributing).

On macOS 15 or 26, or with an Intel processor, use
[Synesthia 1.4.0](https://synesthia.app/downloads/Synesthia-1.4.0.dmg). It is the last version that
runs there, and it doesn't offer you one that wouldn't.

## Using it

The welcome sheet has a button, **Play the Demo Track**, that needs no permission: two minutes, with
drops at 0:30 and 1:16. After that you choose what Synesthia listens to, in the menu at the bottom
left of the window.

| Source           | What it hears                                                    | Permission             |
| ---------------- | ---------------------------------------------------------------- | ---------------------- |
| **System Audio** | Anything your Mac plays, or only Music and Spotify if you prefer | System Audio Recording |
| **Audio Input**  | A microphone, a line input or an audio interface                 | Microphone             |
| **Audio File**   | A file of yours, which it plays in a loop                        | None                   |
| **Demo Track**   | The one that comes with the app                                  | None                   |

System Audio Recording covers sound only, never your screen. Synesthia keeps no more than the last 16
seconds of the sound, in memory, and never saves it or sends it anywhere.

What Synesthia knows about a song depends on where the song comes from.

- **A file** is read as a whole when you open it. So Synesthia knows its beats, bars, sections and
  drops before they come, and shows the sections and drops on a timeline. Click a mark to go there, or
  press `⌘D` for the next drop. A file longer than 15 minutes has no timeline, and Synesthia follows it
  as it does a microphone.
- **A microphone** is heard as it comes. Synesthia finds the beat and the bars after some seconds, and
  a drop when it is there.
- **System audio** has none of that. The picture follows the drums and the bass as they come.

What is playing in Music or Spotify is shown with its title, artist and album, without a permission.
**Connect Music** and **Connect Spotify** add buttons to play, pause and skip, and Music also hands
over the cover. There are none from Spotify. macOS asks once for each.

### Keys

| Keys         | What they do                                                                             |
| ------------ | ---------------------------------------------------------------------------------------- |
| `Space`      | Play or pause a file, the Demo Track, or a connected Music or Spotify                    |
| `⌘→` `⌘←`    | Next or previous track, once Music or Spotify is connected. `⌘←` also starts a file over |
| `⇧⌘→` `⇧⌘←`  | 5 seconds on or back, in a file or the Demo Track                                        |
| `⌥⌘→` `⌥⌘←`  | Next or previous section, in a file or the Demo Track                                    |
| `⌘D`         | Next drop, in a file or the Demo Track                                                   |
| `⌘G`         | The gallery: `F` marks a favorite, `H` hides one                                         |
| `⌘I`         | The palette, the sliders and switches                                                    |
| `⌘1` to `⌘9` | The first nine visualizers                                                               |
| `⇧⌘A`        | Change with the Music, on or off                                                         |
| `⌘L`         | Start or stop listening                                                                  |
| `⌘O`         | Open an audio file                                                                       |
| `⌃⌘F`        | Full screen                                                                              |

### Visualizers

| Name                | What you see                                                                                       |
| ------------------- | -------------------------------------------------------------------------------------------------- |
| **Nebula**          | A cloud of gas in deep space, lit from inside by young stars                                       |
| **Spectrum Tunnel** | Fly through rings of glass, one for every beat                                                     |
| **Aurora**          | Northern lights over snow and a still lake                                                         |
| **Bars**            | A hi-fi spectrum analyzer at night, with LED columns, a needle for each channel and a stereo scope |
| **Holidays**        | A log fire on Christmas Eve, with lights that run to the beat. Comes on by itself in December only |
| **Night Drive**     | An endless road into the sun, through hills the music raises                                       |
| **Event Horizon**   | A black hole that bends the light of its burning disk                                              |
| **Silk**            | A cloth woven out of light, folded and unfolded by the music                                       |
| **Cymatics**        | Sand that jumps from figure to figure with the bars                                                |
| **Fireworks**       | Fireworks on the beat over a city by the water                                                     |
| **Mycelium**        | Living threads that branch, meet and feed on the music                                             |
| **Ink**             | Watercolor that five brushes paint on wet paper                                                    |
| **Ferrofluid**      | A mirror-black liquid that the music pulls up into spikes                                          |
| **Pulsar**          | Fine lines on black, where the music rises and travels away                                        |
| **Kaleido**         | A mandala that grows another ring of petals on every beat                                          |
| **Laser Show**      | Lasers in the fog, seen from the crowd                                                             |
| **Medusa**          | Glass jellyfish that swim to the beat, each with a sound of its own                                |
| **Marbling**        | Paint on water, dropped on the beat and combed                                                     |
| **Murmuration**     | A flock of starlings that folds and pours over a winter sunset                                     |
| **Cathedral**       | A nave without an end, and the music shines through its windows                                    |
| **Lissajous**       | An old oscilloscope that draws every interval as a figure                                          |
| **Rain**            | City lights through a wet window                                                                   |

Each has a palette and up to six options of its own, and Synesthia remembers them. There are five
fixed palettes. **Cover** takes four colors from the cover in your file, or from Music once it is
connected. And **Own** is the colors that each visualizer was designed with.

**Change with the Music** goes on to another visualizer every half minute or so: when a new section
begins, or with a cut on a drop. With a microphone or system audio it can't know when that will be, so
it waits for a bar line or a kick. It goes off when you pick a visualizer yourself, and it rests while
Reduce Motion is on.

The canvas runs at your display's full rate while the app is in front and music plays. Behind another
app it draws 30 frames a second, and none while you can't see it.

### If something is wrong

- **It says "Can't hear your Mac".** Open System Settings › Privacy & Security › Screen & System Audio
  Recording and turn Synesthia on in the lower list, _System Audio Recording Only_. It starts by
  itself when you come back.
- **The picture barely moves.** Give it a few seconds. **Normalize Loudness** raises quiet sound by
  itself, unless you turned it off in Settings (`⌘,`). If that isn't enough, raise **Sensitivity** in
  the options (`⌘I`).
- **The picture is early or late.** Settings has a delay for the speakers or headphones that you are
  listening to.
- **There is no title.** Music and Spotify announce a song when it starts or stops. If it was playing
  before you opened Synesthia, skip a track or press pause, and the title is there. Once you have
  connected the app, Synesthia asks it by itself. It recognizes no other players.

[synesthia.app/support](https://synesthia.app/support) has more of these.

## Contributing

### What you need

|                         | Why                                                                              | How                                            |
| ----------------------- | -------------------------------------------------------------------------------- | ---------------------------------------------- |
| **macOS 27**            | The deployment target is 27.0                                                    | An Apple silicon Mac                           |
| **Xcode 27.3**          | The Swift 6.4 toolchain and the macOS 27 SDK, and it is the one that CI uses     | Mac App Store, or `brew install --cask xcodes` |
| **Metal toolchain**     | It compiles the shaders when the app is built. Every Xcode release needs its own | `xcodebuild -downloadComponent MetalToolchain` |
| **Node 22.12 or later** | Prettier, the website and `make app-icon`                                        | `brew install node`                            |
| **uv**                  | Only for `make demo-track`, `make demo-map` and `make test-songs`                | `brew install uv`                              |
| **ffmpeg**              | Only for the pictures on the website                                             | `brew install ffmpeg`                          |

Sparkle's command line tools come with its Swift package as soon as you build the `Synesthia Direct`
target, and the scripts find them there. A release also needs a membership in the Apple Developer
Program, the certificates in [docs/distribution.md](docs/distribution.md), and access to the bucket on
Cloudflare.

### First run

```bash
git clone git@github.com:jonjaques/synesthia.git && cd synesthia
make install     # Prettier
make build       # a Debug build of the App Store target
make test        # the SynesthiaTests suite (Swift Testing)
```

The website is a project of its own with its own lockfile. `cd web && npm ci`, then `npm run dev`. See
[web/README.md](web/README.md).

`Synesthia.xcodeproj` opens in Xcode as usual. **Any `.swift` file you add under `Synesthia/` is
compiled automatically**, because the project uses a synchronized file group. Never add file
references by hand.

A local build has its own bundle ID and a blue icon, so it doesn't share permissions or settings with
an installed Synesthia. macOS asks for them again.

### Everyday work

```bash
make run                       # build, then launch the app
make visualizers ARGS=nebula   # draw and measure a visualizer, without the app
make lint                      # check the formatting
make format                    # fix what lint complains about
make healthcheck               # run this before pushing
```

`make lint` runs Prettier on everything outside `web/` and then `swift format lint --strict`, for which
any diagnostic is an error. `make format` fixes both. swift-format comes with Xcode, and **Editor ▸
Structure ▸ Format File with swift-format** reads the same `.swift-format`.

`make healthcheck` is the whole gate for a pull request, and CI runs the same. It checks the
formatting and the tools, runs the tests, builds both apps as they ship, and looks into them for
anything that mustn't be there. Count on ten minutes.

`make` on its own lists every target with a line about each. Each is a thin wrapper around `xcodebuild`
or a script in `scripts/`, which also run on their own, most of them with `--help`. `ARGS` hands flags
to the script, as in `make screenshots ARGS="--only nebula"`.

### CI

[`.github/workflows/healthcheck.yml`](.github/workflows/healthcheck.yml) runs on every push to a pull
request, with a job for each of the two projects in the repo:

| Job     | Runner          | What it does                                                           |
| ------- | --------------- | ---------------------------------------------------------------------- |
| `web`   | `ubuntu-latest` | Everything from inside `web/`: `npm ci`, `check`, `typecheck`, `build` |
| `apple` | `xcode-27`      | Selects Xcode 27.3, then `make install && make healthcheck`            |

The runner has no signing identity, so the Makefile signs ad hoc when `CI` is set. That is enough for
the sandbox. The releases are signed by `scripts/build-direct.sh`, on a Mac with the certificates.

### Pictures

| What                                         | Where it comes from                                                                                      |
| -------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| The pictures in the gallery, and those above | `make visualizers ARGS=--thumbnails`                                                                     |
| The pictures and films on the site           | `cd web && npm run pictures`, see [web/README.md](web/README.md)                                         |
| Pictures of the window, with its controls    | `make screenshots`, which drives the real app and makes copies in the sizes that App Store Connect takes |

The first two need no app and no permission. `make screenshots` needs Accessibility, Screen & System
Audio Recording, and Automation of Music for the terminal it runs in. It checks them before it starts.

## Releasing

There are two apps out of one source. `Synesthia Direct` is the notarized download from synesthia.app,
and the only one with Sparkle and the buttons for Music and Spotify. `Synesthia` is for the Mac App
Store and has neither. [docs/distribution.md](docs/distribution.md) has the reasons and every step, and
[docs/app-store-launch-plan.md](docs/app-store-launch-plan.md) says what the store version still needs.

```bash
make bump BUMP=minor      # 1.4.0 -> 1.5.0, everywhere it is recorded, with notes and a tag
make direct               # archive, sign, notarize, staple, check
make appcast              # add it to the signed feed for Sparkle
make publish-dry-run      # what would be uploaded
make publish-release      # the DMG first, then latest.json, then the feed
```

`publish-release` uploads the feed last, because installed copies start to fetch a version as soon as
the feed has it. The DMGs are in an R2 bucket and not in the repo, so a release doesn't rebuild the
site.

## How it works

[`docs/`](docs/README.md) explains the app to developers who are new to audio, graphics or macOS. The
short version:

```
SystemAudioTap (a Core Audio tap)      ─┐
InputDeviceCapture (AVAudioEngine)     ─┼─▶ SoundIntake ─┬─▶ AudioAnalyzer (FFT) ──────────────┐
FileSource (AVAudioEngine)             ─┘                └─▶ SongListener (files, microphones) ─┤
                                                                                                ▼
                         the visualizer that is on (Metal) ◀── VizUniforms ◀── CanvasTime, FrameComposer

NowPlayingObserver (distributed notifications, no permission) ──▶ title, artist, album
PlayerRemote (Apple Events, opt-in, not in the App Store build) ──▶ buttons, covers from Music
```

- `AudioAnalyzer` runs a 2,048-point FFT with vDSP and gives 64 bands from 30 Hz to 16 kHz, the
  waveform, the levels, and two kinds of hits, those in the bass and those in the treble.
- `SongListener` has Apple's Music Understanding framework read the last 16 seconds again and again,
  and the Beat Clock makes one steady grid of its answers. A file gets a Song Map, which has its
  sections and drops.
- The render loop asks what the music was like at the moment at which the frame will be seen, after the
  delay of the speakers and the display. Nothing on an audio thread waits for the picture.

## Adding a visualizer

A visualizer is a class that conforms to `Visualizer`, a static `VisualizerDescriptor` with its name and
its options, a `.metal` file of its own, and a line in `VisualizerRegistry.swift`. Its options show up
in the app by themselves and reach the shader as `p[16]`. If one fragment function is enough,
`FullscreenShaderVisualizer` is the host for it.
[docs/visualizers.md](docs/visualizers.md) goes through it step by step, and has the rules for showing
the beat without flashing.

## What may come next

Each links to what it would take.

- [Palettes of your own](docs/roadmap.md#user-defined-color-palettes).
- [Visualizers that come from outside of the app](docs/roadmap.md#true-external-plugins).
- [Text in other languages](docs/roadmap.md#housekeeping-worthwhile-not-exciting).
- [A screen saver](docs/roadmap.md#screen-saver-target), though macOS 26 made that hard for everybody
  but Apple.

## License

[MIT](LICENSE) © 2026 Jon Jaques.

The MIT license covers the source. It does not cover the app icon (`Synesthia/Icon.icon`,
`Synesthia/IconDebug.icon`, `assets/Icon Exports/` and `scripts/make-app-icon.mjs`, which draws them)
or the name **Synesthia** and its wordmark, because they stand for the app as it ships. Fork the code
as you like, and give your build a name and an icon of its own so that nobody takes it for this one.

Sparkle is the only dependency. It has an MIT license too, and only the direct download links it.

## Links

- **Website**: [synesthia.app](https://synesthia.app)
- **Source**: [github.com/jonjaques/synesthia](https://github.com/jonjaques/synesthia)
- **Bugs and feature requests**: [GitHub Issues](https://github.com/jonjaques/synesthia/issues)
- **Support**: [synesthia.app/support](https://synesthia.app/support)
- **Privacy**: [synesthia.app/privacy](https://synesthia.app/privacy). The app
  collects nothing, as its [`PrivacyInfo.xcprivacy`](Synesthia/PrivacyInfo.xcprivacy) says.
