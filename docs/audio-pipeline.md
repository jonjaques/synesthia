# The audio pipeline

This document covers the left half of the system: getting audio into the
app, turning raw samples into the `AudioSnapshot` that every visualizer
consumes, working out where the beat is, and finding out which moment of all
that belongs to a frame. Code: everything in `Synesthia/Audio/` and
`Synesthia/Song/`, and `WayToTheGlass.swift` in `Synesthia/Visualizers/`. Local
builds also know songs again that have played before. That is Part 5, and its
code is in `Synesthia/Memory/`.

## A 60-second audio primer

Digital audio is a stream of **samples**: floating-point numbers (here,
-1…1) measuring the air-pressure wave, taken at a fixed **sample rate**
(typically 44,100 or 48,000 per second). A stereo stream has two such
channels. That's the _time domain_ — great for playback, useless for
questions like "how much bass is there right now?"

To answer those, you convert a short chunk of samples into the _frequency
domain_ with a **Fourier transform (FFT)**: out comes a set of **bins**,
each measuring how much of one frequency is present in the chunk. Low bins =
bass, high bins = treble. Synesthia runs an FFT about 47 times a second and
derives everything the visuals need from it.

## Part 1: the four sources

All four sources do the same thing in the end — hand their samples to a
`SoundIntake` as they arrive, with the time of the first one — but they get
their audio in very different ways:

```mermaid
flowchart TD
    DEMO["<b>Demo track</b><br>two bundled minutes, AVAudioEngine"]
    SYS["<b>System audio</b><br>Core Audio tap"]
    INPUT["<b>Audio input</b><br>AVAudioEngine input-node tap"]
    FILEP["<b>Audio file</b><br>AVAudioEngine player"]
    IN["SoundIntake"]
    AN["AudioAnalyzer<br><i>part 2</i>"]
    LI["SongListener<br><i>part 3</i>"]

    DEMO --> IN
    SYS --> IN
    INPUT --> IN
    FILEP --> IN
    IN --> AN
    IN -- "if the app listens<br>for the beat" --> LI
```

Neither spectrum nor beat cares about stereo. So everything is mixed down on the way, and what
the analyzer and the listener say is about that one channel. Beside the mix the intake takes the
**left and the right channel** (`stereo`). The analyzer analyzes neither and keeps both for as long
as its Snapshots, for a visualizer that draws the one against the other. A source with one channel
has it on both sides, and of more than two they are the first two, which are left and right in every
layout that has them.

There can be anything in a file or in what another app plays, also samples that aren't
numbers. A filter or a running sum that takes in a single one of them never gets back to
a number, and neither does the picture. So the intake puts silence in place of those,
and of any sample more than 60 dB above full scale. `SongMapper` does the same with a file. The two
channels are looked at by themselves, because in the mix of them two broken samples can cancel out.

They also all answer to one interface. `AudioSource` has five members —
`intake`, `isRunning`, `onStopped`, `start()`, `stop()` — and it exists because
`AppState` needs nothing else from an engine, while the engines themselves
have nothing else in common. `RestartableSource` refines it with `restart()`
for the two sources the app plays itself; "previous track" means nothing to a
microphone.

That interface is what lets `AppState` keep _one_ published `isLive` flag
mirroring `activeSource.isRunning`, instead of the three booleans it used to
sync by hand at eight call sites, and it is where the answer to "the device
went away" lives for every source.

### System audio — `SystemAudioTap`

A **Core Audio process tap** hands an app the sound that other apps play, and nothing
else. Its permission is called _System Audio Recording_ and doesn't cover the screen.

A tap can't be read by itself. `TapSession` puts it into a private aggregate device,
which is read like a microphone: Core Audio calls `readTap` on its own thread with a
block of samples every 10.7 ms. That thread may not allocate or wait for a lock, and
the analyzer does both. So `TapFeed` only copies the samples into rings there, the mix into one
and both channels into another, with the time that Core Audio gives for the block in a third, and a
queue takes them on.

What to know before changing it:

- **macOS doesn't say whether the permission is there.** Without it every call succeeds
  and the samples are zeros. `SystemAudioTap` therefore watches for the first sample
  that isn't zero, and `AppState` remembers that there was one. The card over the canvas
  comes up when only zeros arrive although there is something to hear, and `TapWatch`
  decides when that is. An app that the tap hears has to have the speakers. Once something
  has been heard, it also takes Music or Spotify saying that it is playing, because an app
  can hold the speakers and play silence.
- **Never write `kAudioTapPropertyDescription` back to a tap**, neither to find that out
  nor to change what the tap hears. It can freeze the sound of the whole Mac while the
  permission prompt is up. `AudioHardwareTap.setDescription` does the same. A test reads
  the source for both.
- **Nobody waits for a tap to stop.** That can take forever too. `stop()` shuts the way into
  the intake and comes back, and the tap is closed on its queue whenever Core Audio lets it.
- **A permission only counts for a tap made after it was given**, so `renew()` replaces
  the tap when the app comes back to the front with the card up. `keepWatch` does the same
  once when a tap goes silent although there is something to hear, and `recheck` lets it try
  again when a canvas comes back into view, the app comes to the front, or a Player starts.
- **The prompt holds up whoever reads the tap first**, for a minute if nobody answers. So
  nothing may wait for `start()` that shouldn't happen a minute late. A `stop()` in the meantime counts, as with the
  other Sources: the tap is closed as soon as it is there, unless somebody has started it once more.
- **The aggregate holds the tap alone**, without the speakers. A headset would bring its
  microphone along.
- **The aggregate is set to 48 kHz.** The analyzer works in blocks of samples, so at
  96 kHz it would miss kicks.
- **`kAudioHardwarePropertySleepingIsAllowed`** is on while the tap runs, and while a microphone
  does. Without it reading any device keeps the Mac awake. It is one switch for the whole
  app, so `DevicesBeingRead` counts who is reading.
- **The tap rests when no canvas is visible.** Nobody sees what the sound would do then,
  and macOS shows its recording indicator for as long as a tap is read. A microphone goes on:
  it takes up to a second to open and a headset switches to its other profile for it, so
  whoever comes back to the window would see it start each time, and macOS's orange dot
  would come and go.
- **The usage description can't be a build setting.** See
  [Info.plist](distribution.md#why-there-is-an-infoplist-file).

#### Everything, or only Music and Spotify

With system audio selected, the source menu offers **Listen To**. "Everything" is the
default and leaves out this app alone. With "Only Music and Spotify" the sound of a
message is no beat, and a call or a video isn't drawn either. `SystemAudioScope` has the
two, and `AppState.systemAudioScope` the one that was chosen.

- **The tap names the Players by bundle ID**, the ones in `MediaPlayer.all`, with
  `isProcessRestoreEnabled`. Core Audio then puts a Player into the tap whenever it starts,
  also if it wasn't running when the tap was made. Without that switch the tap stays empty.
  Tried on macOS 27.2.1 with a small app that was started, quit and started again.
- **The ID has to match exactly.** A helper with an ID of its own isn't heard, and no card
  comes up for it either.
- **Another scope is another tap**, because one that exists can't be told. The old one is
  closed first, so there are never two. If the scope changes while the prompt is up, the
  tap is made again after the answer. Until then the old one delivers. Whoever has to know
  whose sound it is asks `AppState.hearsOnlyPlayers`, which goes by the tap that is open and
  not by what was chosen.
- **Silence means less.** Whoever has the speakers may be somebody this tap leaves out. So
  a silent tap is only looked into while Music or Spotify has them and one of the two says
  that it is playing, whether or not anything has ever been heard. Neither is enough alone:
  Spotify also says so here when it plays on a phone. A Player only says so when something
  changes, so with one that was playing before Synesthia started, the card can take until its
  next Track.

#### What it changes about the sound

Next to nothing. In December 2026, on macOS 27.2.1 with the built-in speakers of an M6
Mac mini at 48 kHz, 25 seconds of sweep, noise and music came back like this:

|                         | Core Audio tap  |
| ----------------------- | --------------- |
| 31.5 Hz to 18 kHz       | within 0.005 dB |
| 20 kHz                  | −0.03 dB        |
| 22 kHz                  | −10.69 dB       |
| what isn't the original | −52 to −59 dB   |
| dropouts                | none            |
| samples in a block      | 512             |

The filter at the top belongs to macOS's own mixer. The analyzer's highest band ends at
16 kHz, so it doesn't notice. A device with more than two channels hasn't been measured.

Up to 1.4, macOS 15 and 26 used ScreenCaptureKit instead, which sounds the same but
records the screen to get at the sound, and needs the permission for that.

There used to be a fifth entry here, a **Music app** source. It was never a
distinct audio path — Music exposes no stream of its own, so it already read
the same way as system audio — and it now exists as a metadata _layer_ over System
Audio instead: `NowPlayingObserver` recognizes whichever player is producing
the audio, for Music, Spotify and anything else in the table. See
[macOS integration](macos-integration.md#now-playing-three-layers).

### Audio input — `InputDeviceCapture`

Uses `AVAudioEngine`, Apple's node-graph audio framework. The engine's
`inputNode` represents a capture device, and an installed **tap** — a
callback handed every buffer flowing through a node — feeds the analyzer.
Nothing is connected downstream of the input, so the mic is analyzed but
never played back (no feedback squeal). Selecting a specific device means
setting the device ID on the input node's underlying Core Audio unit;
which devices there are is `CoreAudioHardware`'s business (see
[Two ways](#part-6-two-ways)).

All of that happens on a queue, because opening a device asks Core Audio for it, and that
can take forever. When somebody stops listening, nothing more gets through from that
moment on (`Gate`), although the engine may take a while to stop. A microphone that is still
opening by then is closed as soon as it has, and nobody hears of it.

An `AVAudioEngineConfigurationChange` observer is what turns an unplugged
interface into a reported stop. The engine stays nominally alive when its
device disappears, so without it the app would go on saying that it listens to
a device that is gone.

### Audio file — `FileSource`

Also `AVAudioEngine`, but for playback: `player → mainMixerNode → ListeningUnit → speakers`,
so the visuals analyze exactly the signal being played. The file loops forever: there is
always one pass more in the queue than the one that plays, and when one is done its
completion handler adds another. `jump(to:)` goes on somewhere else in the file,
which is what a click on [the timeline](macos-integration.md#the-timeline) does.

`FileSource` knows which file it is, its Song Map and whether it is meant to play. The
engine belongs to a `FileDeck`, which does everything on a queue of its own. Headphones
that have to wake up take five seconds, and a Core Audio that has stopped answering takes
forever. After twelve seconds the user gets an error, and the app goes on without sound.

**`ListeningUnit` is an audio unit that changes nothing** and shows every piece of sound to
a `TapFeed`, the same one that the system-audio tap has. AVAudioEngine's own taps hand over
100 ms at a time, 4800 samples at 48 kHz, whatever they are asked for. Up to 1.4 the picture
of a file therefore moved ten times a second. The unit sees what the speakers get, in pieces of
512 samples. It is registered as safe for the sandbox. Without that flag the app doesn't get
its own unit, and `AVAudioUnitEffect` throws an exception that Swift can't catch. It also brings
memory of its own, because an audio unit may be asked for sound without being told where to
put it.

**An engine can die, and doesn't always say so.** When the Mac gets another output,
AVAudioEngine stops and posts `AVAudioEngineConfigurationChange`. Now and then it goes on
running instead, without a sound and without a word. So the deck also looks at when the last
piece of sound came through, once a second and when `AppState` hears of another output. In
both cases it makes a new engine, which goes on where the old one was. After five in a row that
didn't start or made no sound, the source has stopped, and the app says so.

A file that is loaded gets a Song Map, made in the background while it plays (see Part 4),
and every block of its sound comes with its position in the file. That position counts on
from one round to the next. Once a second the deck asks the player where it is and for which
host time that is true, and leaves the answer in the `Playhead`. A block has a host time too,
so its position follows from the two, whichever of them is later. The deck believes the player
only when it has said the same twice, because in the first cycle after a start the time can be
from before it. That takes about 60 ms, and until then the Song Map waits. **Never ask the
engine on its own thread.** The question takes the engine's lock, and both then wait for each
other for good. And `playerTime(forNodeTime:)` throws an exception that Swift can't catch if
the engine hasn't drawn a cycle yet, so look at `isSampleTimeValid` first.

The player hands over its sound at one rate, whatever the file has: that of the output.
**Never connect it again at another rate.** Its own time is wrong from then on, by more the
longer it has played, and with it every position. So the deck only ever changes the number of
channels, and an output with another rate gets a new engine. `load` looks at the file before it
lets go of the last one, because one without any samples in it makes the player throw such an
exception too. A segment can have 2^32 frames at most, a day at 48 kHz, so `schedule` cuts a
longer file into several.

**A file is opened off the main thread when Play opens it**, because by then its disk can be asleep or its
server gone, and that can take a minute. `play(url:)` waits `limit` for it at the most, and a Pause or another
file in the meantime counts more. The file from last time is opened with `fetch(_:)`, before the Source changes, so
that the old one plays until it is there. One that somebody has only just picked in the panel is opened at once.

The time that comes with a block is right to a few microseconds here, because the mixer
runs at the rate of the speakers. A tap on a mixer at another rate got times that ran
away by 1.25 ms every second, as long as a resampler came after it. So don't fix the
mixer's rate to spare the analyzer some work.

### Demo Track — `FileSource` again

The same engine plays `DemoLoop.m4a` out of the bundle, which takes no permission. It is
two minutes and two seconds long, 64 bars at 126 BPM in A minor:

| Bar | At   | What happens                                                                 |
| --- | ---- | ---------------------------------------------------------------------------- |
| 1   | 0:00 | intro: kick, chords and the hook from far away, then a little bass and claps |
| 5   | 0:08 | verse: the bass answers the kick, under a low tune that isn't the hook yet   |
| 13  | 0:23 | Build: no kick and no bass, a climbing figure, a snare roll and a riser      |
| 17  | 0:30 | **Drop**: everything, and the hook in the open                               |
| 25  | 0:46 | break: no kick, the hook at half speed on an electric piano, a soft bass     |
| 33  | 1:01 | Build: as before, twice as long and higher                                   |
| 41  | 1:16 | **Drop**: the hook over other chords, and from bar 49 with a second voice    |
| 57  | 1:47 | end: only the first notes of the hook, and the last chord leads to the first |

`scripts/make_demo_loop.py` works out every sound in it, from sines, saws and noise. The
length is a whole number of bars and every beat falls on a whole sample. What still rings
at the end is mixed into the beginning, so the loop point is only another bar line.
`FileDeck` always has the next pass in the queue while this one is heard, and `AVAudioFile`
leaves out the AAC's own padding, so there is no gap either.

The script also writes down where the beats, bar lines, Sections and Drops are, in
`SynesthiaTests/Songs/demo-truth.json`. `DemoTrackTests` finds every kick and the Drops in
the app's own file and holds them against that. It also listens for a hole or a click at
the loop point, and looks after the loudness and the two channels.

**Its Song Map lies next to it**, as `DemoLoop.songmap`, 16 KB. So the Demo Track isn't
analyzed like other files, and on the very first launch `toDrop` counts down to the Drop at
0:30 as soon as there is sound. The map is what the app's own analysis makes of the finished
file. The script only knows what should be in it. `make demo-track` writes the song, the truth
and the map, and refuses a map in which a beat, a bar line, a Section or a Drop is missing, is
one too many or is more than 5 ms off. If that happens, change the song or the analysis, and
never the map by hand. `make demo-map` writes only the map.

`DemoMapTests` compares the map with the truth, and makes it again out of what Music
Understanding said about the song, in `demo-analysis.json` next to the truth. So it fails
when `SongMap.version` has gone up or a rule has changed and nobody ran `make demo-map`. On a
Mac, but not on CI, it also asks Music Understanding anew, and holds fresh Readings against the
map, in the break and across the loop point. `FileSourceTests` has the app's own engine play a
round and more, and counts every beat.

## Part 2: the analyzer

`AudioAnalyzer` gets every Source's sound from the `SoundIntake`, whether or not
the app listens for the beat. It's thread-safe (one `NSLock`), keeps a sliding
window of the most recent 2048 samples, and runs one analysis pass every 1024 new
samples, however large the blocks are that they come in — so consecutive FFTs overlap by
50%, giving ~47 snapshots per second at 48 kHz. It remembers those of the last three
seconds, because what a frame shows may have been heard a while ago
(see [Two ways](#part-6-two-ways)). The two channels of those seconds are in one piece
beside them (`StereoHistory`, 1.2 MB at 48 kHz). In every snapshot they would take 5 MB, most of it
the same samples again. It keeps at most 50,000 a second. At 192 kHz, 4,096 samples are 21 ms, which is less than
one wave of a low note, so there it keeps the means of four.

```mermaid
flowchart TD
    IN["Mono samples and their time,<br>from the SoundIntake"] --> WIN["Sliding window:<br>last 2048 samples (~43 ms)"]
    WIN -- "every 1024 new samples" --> HANN["Hann window<br><i>fade chunk edges to avoid spectral leakage</i>"]
    HANN --> FFT["2048-point FFT (vDSP)<br>→ 1024 magnitude bins"]
    FFT --> BANDS["64 bands, 30 Hz–16 kHz, log-spaced from 800 Hz up<br><i>matches how pitch is perceived</i>"]
    BANDS --> DB["dB mapping → 0…1<br><i>matches how loudness is perceived</i>"]
    DB --> SMOOTH["Attack/release smoothing<br><i>rise fast, fall slow</i>"]
    SMOOTH --> FEAT["Derived features"]
    FEAT --> SNAP[("AudioSnapshot<br>the last three seconds of them")]
```

Each stage exists to correct a mismatch between what the FFT gives you and
what looks right on screen:

1. **Hann window.** An FFT treats its input chunk as if it looped forever;
   the abrupt edges of a raw chunk look like clicks and smear energy across
   the whole spectrum ("spectral leakage"). Multiplying the chunk by a
   raised-cosine fade fixes that.

2. **Log-spaced bands.** FFT bins are _linearly_ spaced (~23 Hz apart), but
   hearing is _logarithmic_ — the octave 60→120 Hz carries as much music as
   8k→16k Hz. The 64 band edges are placed geometrically so each band spans
   an equal frequency _ratio_. Without this, the entire bass line would
   occupy two bins and the top half of the display would be hiss.

   That is so from about 800 Hz up. Below it the bins are too far apart, and every band has one of its
   own: at 48 kHz the first 34 bands are 23 Hz wide each, from 47 to 844 Hz, and at 96 kHz the first 43
   are 47 Hz wide, up to 2 kHz. So whoever writes hertz below a picture has to count as `rebuildBandEdges` does, for
   the `sampleRate` of the Snapshot. `MeterBridge.place(ofHertz:rate:)` does it for Bars.

3. **Decibel mapping.** Loudness perception is also logarithmic. Raw
   magnitudes would make everything but the loudest peak invisibly small;
   converting to dB and normalizing (-72 dB → 0, -6 dB → 1) spreads the
   useful dynamic range across 0…1. With **Normalize Loudness** on (the
   default) this mapping is additionally shifted by a slow auto-gain — see
   below.

4. **Attack/release smoothing.** Borrowed from audio compressors: a band
   rises toward a new higher value fast (65% per pass) but falls slowly
   (12% per pass). Fast attack keeps drum hits punchy; slow release stops
   the visuals from strobing between analysis passes.

### Loudness normalization (auto-gain)

The fixed dB mapping assumes mastered-music levels. A quiet mic — or system
audio at a quarter volume — would sit in the bottom of the range and every
visualizer would barely move, which is why Sensitivity used to need retuning
per source. The analyzer therefore runs a slow AGC:

- **Track**: the program's recent peak short-term level (the RMS of each
  pass, in dB). The tracker _primes_ on the first audible pass — snapping
  straight to the observed level so a freshly switched source adapts in
  about a second — then decays at ≈ 2.5 dB/s, slow enough that quiet
  passages within a song still read as quiet.
- **Gate**: below −55 dB nothing updates. Silence must _hold_ the gain, not
  wind it up to maximum and amplify the noise floor (or blast the next
  chorus).
- **Apply**: `reference − peak` (reference −8 dB, clamped to −12…+24 dB) is
  added to both the band mapping and `level`, smoothed asymmetrically — down
  fast when a loud passage arrives, up over ~1 s — so the gain drifts rather
  than pumps.

With the tracked peak at the reference the gain is zero, so loud mastered
music looks identical to the historical fixed mapping. The toggle
("Normalize Loudness" in the Settings window, ⌘,) lives on `AppState`, is
persisted, and simply flips the analyzer; disabling ramps the gain back to
zero rather than jump-cutting.

### The derived features

Everything below is computed from the band array and packed into
`AudioSnapshot` (all values ≈ 0…1):

| Feature                   | What it is                                         | How it's computed                                    |
| ------------------------- | -------------------------------------------------- | ---------------------------------------------------- |
| `bands[64]`               | The spectrum itself                                | Steps 1–4 above                                      |
| `samples[1024]`           | The newest 1,024 samples, for a line up close      | As they came in                                      |
| `waveform[256]`           | The raw wave shape, for oscilloscope-style visuals | Every fourth of those                                |
| `stereo[4096]`            | The left and the right channel, 85 ms at 48 kHz    | Before they were mixed. Above 50 kHz means of 2 or 4 |
| `stereoRate`              | How many of those samples make a second            | From the source, 50,000 at the most                  |
| `level`                   | Overall loudness                                   | RMS of the window, dB-mapped (plus auto-gain)        |
| `bass` / `mid` / `treble` | Coarse register energies                           | Averages over band ranges                            |
| `components[8]`           | Finer named sub-bands (sub-bass … air)             | Averages over fixed ranges of the bands (see below)  |
| `sampleRate`              | How many samples a second the sound has            | From the source                                      |
| `beat`                    | Kick-drum envelope: 1 on a hit, exponential decay  | Bass energy vs. its own running average (see below)  |
| `trebleBeat`              | Hi-hat/snare-snap envelope; decays faster          | Same scheme over the top bands                       |
| `flux`                    | "How much _new_ energy just arrived" — any onset   | Sum of positive per-band changes between passes      |
| `centroid`                | Spectral brightness (dark ↔ airy)                  | Energy-weighted mean band index                      |

The edges of the eight sub-bands are given in hertz, 30, 60, 150, 400, 1,200, 3,000, 6,000, 10,000 and 16,000, as
if all bands were log-spaced. Since those below 800 Hz aren't, the lower five are higher than that. At 48 kHz they
end at about 210, 420, 660, 1,150 and 2,700 Hz, which puts the kick and the bass line into the first two. Every
visualizer is tuned to them as they are.

### Beat detection

The beat detector is deliberately simple and works well for rhythmic music:

```mermaid
flowchart LR
    E["Instantaneous bass energy<br>(mean of bands 0–9)"] --> CMP{"> 1.3 × running average,<br>> absolute floor,<br>and not latched?"}
    CMP -- yes --> SET["beat envelope := 1<br>latch := on"]
    CMP -- no --> DECAY["envelope ×= 0.9 per pass"]
    E --> REL{"< 1.1 × running average?"}
    REL -- yes --> UNLATCH["latch := off"]
    E --> AVG["running average<br>(very slow-moving)"]
    AVG --> CMP
```

Comparing against a _running average_ rather than a fixed threshold makes it
self-calibrating across quiet and loud tracks; the absolute floor stops
silence from triggering. The output is an **envelope**, not an event: it
jumps to 1 and decays exponentially, so whoever multiplies by it gets a
natural-looking pulse with free falloff.

**Visualizers get this one as `kick`.** Their `beat` is the Pulse of
[part 3](#part-3-where-the-beat-is), which this only sets off as long as
there is no beat to go by.

The latch makes each detection **one-shot**: after firing, the detector is
disarmed until the energy falls back below 1.1× the average, and the
1.1–1.3 band is the hysteresis. Without it, a _held_ bass note riding the
trigger threshold (while the running average slowly catches up) re-fires
every few passes and the envelope sawtooths 1 → 0.8 → 1 at several hertz —
which whatever starts on a hit would render as constant
shaking. Real kick patterns dip between hits, so they re-arm every time;
a sustained tone fires once and settles. `trebleBeat` uses the same latch.

### Silence behavior

If the last samples ended more than 250 ms before the moment that a frame is about (source
stopped, permission revoked), `latest(at:)` decays every value by elapsed time instead of
freezing the last loud frame on screen — the visuals gracefully dim to black at the same
speed whether the render loop pulls at 30 or 120 fps. Sound that hasn't been played yet
doesn't count as missing. When the sound comes back after such a gap, it is analyzed as if
nothing had been there before, but for the levels, which go on from where they had faded to.
In `stereo` there is silence between the two.
Switching sources calls `reset()`, clearing everything instantly so the previous
source's tail doesn't bleed into the new one.

## Part 3: where the beat is

The analyzer's `beat` says that the bass has just jumped. That is late by
nature, and in our songs it was one beat in five. The Beat Clock says where in
the beat and the bar the music is, and when the next beats will be
([decision record 0006](adr/0006-the-beat-comes-from-the-last-16-seconds.md)).

```mermaid
flowchart LR
    IN["SoundIntake"] --> SOUND["SongSound<br>the last 16 s,<br>mono, 16 kHz"]
    SOUND -- "every 1 to 6 s" --> MU["Music Understanding"]
    MU -- "a Reading" --> BC["BeatClock"]
    BC -- "once per frame" --> COUNT["BeatCount, Pulse"]
    HITS["Hits, where nobody<br>listens or knows"] --> COUNT
    COUNT --> MOMENT[("SongMoment")]
    MOMENT --> UNIFORMS["VizUniforms"]
```

- **`SongListener`** keeps the sound and asks for the Readings, one at a time and off
  the main thread. It asks every second until the clock runs, every two until three
  Readings agree, and then every six. After ten in vain it asks every three. During
  silence, and while no canvas is visible, it doesn't ask.
- **`BeatClock`** makes one steady grid of them. It starts when two agree, moves toward
  each later one instead of jumping to it, and stops when three in a row don't fit.
  Readings that count a song at half or twice the tempo fit too. The clock lets them
  vote on that, on the beats per bar and on where the bar begins. Once it was sure, it
  keeps its way of counting until the song ends. It is `scripts/songs/beat_clock.py` in
  Swift, and a test compares the two.
- **`BeatCount`** is what visualizers see. On a new grid it goes for the nearest beat, up
  to a quarter faster or slower, so it never jumps or goes back. Until it has got there,
  the Hits go on setting off the Pulses, and visualizers are told that there is no beat
  (`SongMoment.isOnTheBeat`). No two Pulses are closer
  than 340 ms, whether a beat or a Hit set them off, because more than three flashes in a
  second can hurt people. When System Settings is set to dim flashing lights, they are a
  quarter as strong.
- **`SongClock`** is asked once per frame (`look`). It takes the Snapshot and everything about
  the beat for the same moment, decides whose sound is listened to and leaves the rest to
  `SongFollower` (see Part 4).

**A new song starts it over.** That is another Source, file or input device, a Player that
reports another Track, and ten seconds without a sound, whether silence comes in or nothing
at all. Only in a file that plays on and has a Song Map (see Part 4) is the silence part of the
song. The sound of the old song and its grid are gone then, and a Reading of it that is
still under way is thrown away. A Player that is paused and goes on with the same Track
within ten seconds doesn't start anything over.

**System audio is listened to in local builds only**, behind `PLAYER_INTEGRATION`. In the
others the tap's `SoundIntake` has no listener in it, so the sound can't get there. The
count then goes by the Hits (`HitCount`): each one takes it to its next beat within 50 ms,
and in between it goes on at their pace. The other Sources are listened to in every build.

**Local builds have two more readers** of the last 16 seconds, each with a switch of its own that is
off at first. [`SongNames`](macos-integration.md#asking-shazam-songnames) asks Shazam for the name of
the song. [Song memory](#part-5-songs-that-have-played-before) looks for it among the songs that have
played before. Both go by the listener's numbers for the songs too.

**The time of every block** is host time, the clock that Core Audio and Metal use too, in
seconds as `CACurrentMediaTime()` gives them. The Analyzer, the listener, the Beat Clock and
`SongClock` never ask what time it is. So the tests play whole songs through
`TapFeed` and the listener in seconds, with stored Readings. Two things do ask. A block that
comes without a time ended just now. And when `AppState` or `FileSource` says that another song
begins, it begins just now, and sound from before that is thrown away. So a test that goes
through `AppState` has to play its sound at the real time. `FileSource` asks its `SoundIntake`,
which can be given another clock.

**macOS prepares the models** of Music Understanding when an app first uses them, which
takes about 20 seconds, and again after an update of macOS. So at launch the app has a few
seconds of the Demo Track read, and forgets the result.

To see all of it, choose Debug ▸ Show Beat Clock in a Debug build, or start one with it:
`open "$(make -s app-path)" --args -showsBeatClock YES`. The panel also counts the refreshes
of the display that got no picture, and how many of those fell into a Reading.
`make score-clock` has the clock listen to the three test songs, with Music Understanding
answering anew, prints how many of the beats it found, and fails below 95%.

## Part 4: what the song is doing

A visualizer wants to know more than the beat: how much is going on, whether a Drop is
coming or has just come, which Section this is, and who plays. All of it is in the
`SongMoment` that `SongClock` makes once per frame. `SongFollower` works it out, from the
clock and the loudness on a First Play, and from the song's own map if there is one. What
nobody knows is at rest. No Drop is ever nearer than 1000 beats then, and nobody plays.

Whoever has to begin something before its time asks for `toBar`, the beats until the Count's next
bar line, and `ahead`: the next two Sections and the next Drop, in seconds, and how much goes on
after them. On a First Play only the next Section is known. [The Director](rendering.md#the-director)
goes by those.

What a frame is about can be two seconds old (see [Two ways](#part-6-two-ways)). So when a
song ends, or somebody goes somewhere else in a file, the listener keeps what it knew until
then for three seconds more, and `HeardLevels` how loud that song was.

```mermaid
flowchart LR
    SOUND["SongSound"] -- "every millisecond:<br>loudness, 30 to 150 Hz" --> LEVELS["HeardLevels"]
    LEVELS --> FIRST["FirstPlay<br>DropEar, Energy"]
    BC["BeatClock"] --> FIRST
    FILE["a file"] --> MAPPER["SongMapper"] -- "SongMap" --> KNOWN["KnownSong"]
    POS["position of<br>every block"] --> KNOWN
    FIRST --> FOLLOW["SongFollower"]
    KNOWN --> FOLLOW
    FOLLOW -- "once per frame" --> MOMENT[("SongMoment")]
```

### The first time a song plays

- **A Drop** is the beat on which the bass comes back, nearly as loud as the song gets. On a
  bar line it has to be 6 dB louder than on any beat of the four bars before, and on another
  beat 12. What has just begun is only held against the beginnings of the beats before it, as
  long as itself, and against all of each. A kick is loudest at its beginning, by 6 dB and more
  in a slow song, so next to the average of the last beat every kick would be a Drop. `DropEar`
  asks for the first time 0.06 seconds after the beat, and then in every frame for half a
  beat. Mostly the picture has a Drop 60 to 80 ms late, and later if it takes a long note to
  tell. The bass is measured before the automatic gain, which would lift a quiet break until
  the Drop is hardly louder.
- **`build`** is how long the bass has been gone. It can only guess, so it stays under 0.6 and rises slower the longer
  it takes. The Drop ends it. If the beat is lost in a long break, nobody can count bars, and `build` lets go until it
  is found again.
- **`energy`** is half loudness and half drums. Loudness is that of the last two bars, next
  to the loudest that the song has been.
- **A Section** begins with the song, on every Drop, and after 16 bars without one.
- **Voice, drums, bass and the rest** come from the last Reading, so they are a few seconds
  late.

These rules are those of `scripts/songs/first_play.py`, which was tried on real songs. The
tests hold the Swift against it, frame by frame, over three whole songs. Where nobody
listens, `energy` is loudness alone, as the Analyzer has it, and there are no Drops. Visualizers get `listens`, which
says which of the two scales it is.

### Song Maps

When a file is loaded, `SongMapper` has Music Understanding hear it from beginning to end,
which takes a second or two for a song. Until then it is a First Play. Only the
[Demo Track](#demo-track--filesource-again) brings its map along. The `SongMap` has
the beats, the bar lines, the Sections, the Drops and where the way up to each of them
begins, who plays when, and how loud every beat is. Drops follow the rules above, only that
the loudest bass of the whole song is known. A part with more than three beats in a second is
counted at half, as the Beat Clock does with a song. A loop is cut on a beat, and Music
Understanding can hear that one at the end of the file. It is the first beat of the next round,
so the map leaves it out. The app keeps the map in
memory and none of the sound. A file of more than 15 minutes gets none, because it would take
half a gigabyte, and neither does one that Music Understanding refuses or that is silent. Those
stay with the Beat Clock.

With a map `toDrop` counts down to the next Drop and `build` gets to 1 with it, in every
round of the loop. The count follows the map as it follows the clock, and never jumps.

`KnownSong` is a map together with where in it the music is. Whoever knows that tells
`SongListener.know(_:at:repeats:)`: this map, at this position, as of this host time. They may
say so again as often as they like. The map stays the same, unless the music turns out to be
more than 50 ms away from where it was. A file leaves out the position, because its sound says
it. If the music stops for half a second,
nothing that the map promises is coming any more, and it waits until the sound goes on.

**A map can be wrong**: another recording, or one that begins later. So Readings go on every
six seconds, and `KnownSong` holds their beats against the map. It is put aside

- when two in a row are more than 35 ms off, and the Beat Clock has found a beat in them or
  no more than two have fitted so far. If neither is so, it takes four. In a long break
  without a drum Music Understanding hears another beat every time, and that says nothing
  about the map.
- when a Drop goes by and the bass isn't even 3 dB louder. That is measured as it was when
  the map was made, or a right one would fail at its own Drops. If it was silent during that
  beat, somebody has turned the sound off, and nobody can say whether the bass came.

The Beat Clock has been going along all the time and takes over.

**A Reading can be wrong too.** Before the drums come in, Music Understanding often hears a beat
that isn't there. Of 156 pieces of music 36 lost their map over it, and nearly always the map was
right. So one that was put aside over Readings goes along unseen, and when three in a row fit
it is back. In 31 of the 36 it was, and that is why Readings then come as often as for a
song without a map. A Drop that didn't come is another matter. The beats of another version
can all be right, so no Reading makes up for that.

Whoever pauses a file or goes somewhere else in it doesn't make its map any better. What was
held against it stays. When a map leaps because somebody says another position, it gets one
more chance, because it may have been the position that was wrong. But then the first Reading
there has to fit. `SongListener.putMapAside()` is for whoever isn't sure any more which song
it is. After that, only another `know` brings a map back.

A map that the app brings along lies next to its song in the bundle, as `<name>.songmap`, and
`FileSource` has it as soon as the song is loaded. `make song-map ARGS="--map <folder> <file>"`
writes one for any file. A map has the number of the rules that made it, and one with another
number counts as none. So when `SongMapper` changes its mind about anything, count
`SongMap.version` up and run `make demo-map`.

Music Understanding gets the sound from us, block by block. It would also take the file
itself, but that way goes through Core Audio's devices, and stands still when one of them does.

To see what the app makes of a song, open it and choose Debug ▸ Show Beat Clock, or run
`make song-map ARGS="<file>"`.

## Part 5: songs that have played before

Only in builds with `PLAYER_INTEGRATION`, and only for those who turn on _Settings ▸ Songs ▸
Remember Songs_. When somebody plays a song from Music or Spotify again, the app knows it after a
few seconds and has its Song Map
([decision record 0007](adr/0007-song-memory-keeps-no-sound.md)).

```mermaid
flowchart LR
    NP["what the Players say"] --> WORD["PlayersWord<br>one Track alone, all of it?"]
    IN["SoundIntake"] --> REC["TrackRecorder<br>all of a Track, 16 kHz"]
    WORD -- "begin, finish, drop" --> REC
    REC -- "a Recording" --> LEARN["SongLearner"]
    LEARN -- "map and signature" --> STORE[("SongStore<br>a file each")]
    LIST["SongListener<br>the last 6 s"] --> STORE
    STORE -- "Sightings" --> RULE["SongRecognizer<br>two in a row, or four"]
    WORD -- "position, length" --> RULE
    RULE -- "know(map, at:)" --> LIST
```

`SongMemory` runs all of it on the main thread and looks twice a second how things are. The parts
that decide, `PlayersWord` and `SongRecognizer`, are values that are told the time. Whatever takes
long happens in the background.

**When it listens.** The switch is on, the Source is system audio, the tap is open and hears nothing
but the Players, nobody has just chosen something else, and somebody can see the canvas. When one of
these ends, the Recording goes, an analysis that is under way stops, and so do the lookups. The
files stay.

### Learning

A Track is learned when one Player alone has played all of it. `PlayersWord` gets that from the
notifications: the Track began, nothing came between, and it took as long as it is, to within two
seconds. A pause, another Player, a jump that a connected Player gives away, a gap in the sound of
more than 20 ms, a Track that goes on for longer than it is, or a moment without a canvas, and its
sound is dropped. A Track without a length isn't recorded at all, and neither are those of less than
30 seconds or more than 12 minutes.

Then `SongLearner` has Music Understanding hear the Recording once, with the same rules for the
Song Map as for a file. It takes about two seconds for every minute of song on a Mac that has other
things to do. The map is kept only if three Readings of the same sound fit it before a second one
doesn't, because one analysis we saw was 184 ms off from beginning to end. After 60 seconds an
analysis is given up. Nearly all are done long before. But when another app asks Music Understanding
at the same time, a song of two minutes can take longer than that, and once nine minutes of somebody
talking weren't done after seven. An analysis is also given up when the next Track is over, because
there is no room for two. Music Understanding stops when its task is cancelled: with music
after 0.14 seconds at most, with speech after 1.7.

A song that is remembered already isn't learned again. If it wasn't recognized while it played,
three places in its Recording are looked up first.

### The folder

`Library/Application Support/Remembered Songs` in the container, with a property list for each song:
the version of the rules, the length, the map and the signature, about 300 bytes for every second.
The name is random. Both dates of the file say when the song was last heard. Beyond a thousand songs,
the one not heard for longest goes. A file that can't be read, or that older rules have made, is
thrown away.

`SongStore` has a ShazamKit catalog of all signatures in memory. ShazamKit can neither take another
song into one that has been asked nor let go of one, so when a song comes or goes the catalog is made
anew. That takes 40 ms for a thousand songs, and the first question after it half a second, because
ShazamKit makes an index then. Every later one takes 5 ms. A thousand songs with their index are
210 MB in memory.

**To forget** is one call that comes back when it is done. The folder is gone then, the Recording is
empty for everybody who still has it, and the analysis has been told to stop. Whoever began to learn
a song before that has a ticket that no longer counts, so nothing can come after it. Turning the
switch off forgets as well.

### Recognizing

Every six seconds the last six are looked up. What comes of it is a Sighting: which song it is and
where in it the music is, to within 10 ms. But songs repeat, so one can be wrong about the place.
`SongRecognizer` wants

- two in a row that name the same song at places as far apart as the lookups were, to 0.2 seconds, if
  everything else agrees: the Player says that the music is there, to within two seconds, the Track is
  as long as that song, to within four, and the last Reading has heard the beats of its map there. If
  nobody knows how long the Track is, that isn't held against the song, and the beats and the place
  have to do. So it is with a connected Player that was already playing when the app came up, because
  its answer has no length
- four in a row otherwise, and also if the map that goes along agrees with the Player.

So a song is known after 12 seconds, or after 24, or in between if the first Readings were wrong.
Every song that has just begun is at the same place, and many are about as long as another. So the
Player's word says little against a wrong one, and that is what the beats are for. Among 163 songs,
253 times from the start or from somewhere in the middle, with the Player's word:

|                          | after 12 s | 18 s | 24 s | 30 s | never |
| ------------------------ | ---------- | ---- | ---- | ---- | ----- |
| without the beats        | 219        | 7    | 13   | 2    | 12    |
| with the beats, as it is | 197        | 17   | 24   | 2    | 13    |

Of the maps of other songs that are as long and would be at the same place, 97% had other beats
(4,529 of 4,651). And this is what the lookups themselves say, with all of these songs in the catalog.
Another cut is a remix, a longer version or the album's, with the same recording in it:

|                                     | right | another cut | other music |
| ----------------------------------- | ----- | ----------- | ----------- |
| one lookup                          | 2,406 | 225         | 7           |
| two in a row                        | 2,004 | 30          | 0           |
| two in a row, at the Player's place | 2,004 | 21          | 0           |
| four in a row                       | 1,369 | 2           | 0           |

The places were 8 ms off at most. At 40% of the loudness hardly any of that changes.

Two cuts of one recording sound alike until one of them goes on differently. Of those the one counts
whose length is closest to the Track's. If they are equally long, or if only one of them is
remembered, the wrong map can go along until its beats or its Drops give it away.

After a jump all of it begins again. If a Player has said that it jumped, the map goes at once. If
not, it goes when two Readings are against it. A jump by a whole number of beats fits every Reading,
so if nobody says anything about that one, the map goes along at the old place until the fourth
lookup at the new one. Without a map the Beat Clock carries on, as it does with every song that
nobody knows.

If the place is confirmed and a Drop of the map still didn't come, the map is wrong. Its file is
thrown away then, and the song is learned anew the next time.

**Where the Player is** comes from the notifications, in which Spotify says so. A Track that has just
begun is at its start. After that the time goes on. A connected Player is asked every second as well,
which is the only way to hear of a jump at once, and to tell one from a Track that Music merely
reports again. When the app comes up in the middle of a Track, a connected Player also answers which
one it is, and then the song can be recognized but not learned. Once a Player has said something by
itself, such an answer doesn't count any more, because it can be older than that. Neither does a
position that was read before the Player last said something. A Player that isn't connected and has
been playing since before the app came up is one that nobody knows of until its next Track.

**When the app itself sends the Player somewhere**, with a click on
[the timeline](macos-integration.md#the-timeline), it knows more than a lookup could find out. The map
goes along to the new place at once, `playerHasJumped` starts the lookups over, and the next of them
and the Readings still have to agree. It asks for the `Bearings` before the jump, because while the
Player is on its way `look` can already have seen that the music is elsewhere and put the map aside.

**The offer.** After the first Track that was played whole, the badge asks whether to remember songs,
and says what is kept. Nothing has been recorded for that, because what the Player says is enough to
know it. The offer stays until somebody answers or quits the app, and whoever has seen it once isn't
asked again. To say yes also sets system audio to "Only Music and Spotify".

The log says when something about the files goes wrong, and never which song it was:

```bash
log stream --predicate 'category == "song-memory"'
```

In the tests, `MemoryStage` has Players, a clock and a finder that are made up, so a whole playlist
goes by faster than it plays. A connected one answers Apple Events, so its position gets to song
memory in the same way as in the app. Two tests ask the real ShazamKit and the real Music
Understanding, and are skipped on CI.

## Part 6: two ways

A picture isn't on the glass until 20 or 30 milliseconds after it was drawn, and a sound isn't
at the ear until the speakers have played it. In the Mac's own that takes about ten, over
Bluetooth around two hundred and over AirPlay two seconds. Whoever watches has both at the same
time only if every frame is about the sound that is heard when the frame is seen:

> moment = now + the way to the glass − the way to the ear

Everything in a frame goes by that one moment: the Count and the Pulses, the Song Map, `energy`
and the Drops, the Snapshot and its waveform. All times are host time, the clock that Core
Audio and Metal share. Every canvas has a `CanvasTime`, which knows both ways, and the frame loop
asks it for everything about the sound.

**An example.** A kick is played with the stamp 10.000 through headphones that take 0.200. The
ear has it at 10.200. A frame that is drawn at 10.175 is on the glass 0.025 later, at 10.200 too.
Its moment is 10.175 + 0.025 − 0.200 = 10.000, so the kick is in it. Through the Mac's own
speakers, which take 0.010, the same kick is heard at 10.010. The frame for that is drawn at
9.985, before the kick is played, and its moment is 10.000 all the same. The Count is on the beat
then, because the Beat Clock knows when the next one comes. Of the Snapshots the frame gets the
newest, which can't have the kick yet. It is in one of the next few frames, as soon as the app has
heard it.

### The way to the glass

`WayToTheGlass` has the display itself say when it showed a frame (`addPresentedHandler`), and
takes the median of the last 60. A frame that was dropped says 0 and doesn't count, and neither
does any with the display asleep. With another frame rate or size of the canvas it starts over,
and the last answer counts until there are five new frames. Behind other apps the canvas draws at
30 fps, and the picture would leap on every way there and back otherwise. What another display took
says nothing about this one, so there it begins with a guess, two refreshes of the display. What a
television does to a picture after it has got it, no Mac knows.

### The way to the ear

`CoreAudioHardware` asks Core Audio what the Mac plays to and what that says about itself, and
again whenever the device, its rate, its latency or its data source changes. `WayToTheEar` makes
seconds of it. The question is **what the time means that comes with a sound**, because the way
begins there.

- A device takes a block in advance, and the headers say what the stamp of the block is: the time
  at which its first sample is passed to the hardware. What comes after that is what the device
  says it takes (`kAudioDevicePropertyLatency`) and what its stream takes
  (`kAudioStreamPropertyLatency`). So the way is the sum of the two, over the nominal rate.
  `AVAudioIONode.presentationLatency` is the same sum.
- The safety offset and the buffer lie _before_ the stamp. They say how early an app must be done.
  Whoever added them would count them twice, and the picture would be 15 to 25 ms late.
- **A file** goes through the app's own engine. `ListeningUnit` gets the stamps that the output
  gives to the cycle, so the rule holds as it is. Its position in the file is that of the same
  stamp (`Playhead`).
- **System audio** comes from a tap, which copies the mix of the other apps on its way to the
  device. The stamp that comes with it is on the same timeline: a sound that was written for the
  time T is read back with the time T, one block and the safety offset after it was written. So
  the rule holds here too. This is known from the measurements of others and from the headers and
  hasn't been measured here. If it were wrong, the picture would be off by the safety offset and
  a buffer, about 14 ms. "Ask the Tap" in `make probes` can tell.
- **A microphone** has no way to the ear. Whoever plays in the room is heard at once.

**Many devices don't say what they really take.** Bluetooth headphones leave out what happens in
the headphones, and a receiver or a television says nothing at all. So Settings has a slider for
the device that is playing, up to half a second in both directions, and two and a half seconds
over AirPlay. Every device gets its own back (`pictureDelays` in the preferences, by the UID of
the device).

### From one moment to the next

`FrameTimer` makes the moments, and **a moment never goes back**, and so neither does the Count.
When the way gets shorter, the moment leaps ahead, because what lies in between has been heard.
When it gets much longer, as with an AirPlay speaker, it stands still until the sound has caught
up. That is what one hears, too. Less than 50 ms are made up for on the way, a quarter faster or
slower, so nobody sees the picture jump when they move the slider. While the moment stands still,
the Snapshot fades and a Pulse goes on dying away in real time. What comes back afterwards is the
same sound, so a kick that was in the picture before isn't a Hit a second time (`isWaiting`).

A Song Map goes only as far as its song in both directions. Over AirPlay the first two seconds of
frames are about a time before the first sound, and nothing beats in them.

### What a Snapshot is about

A pass looks at 2048 samples, 43 ms at 48 kHz, whose ends hardly count, and there is one in 21 ms.
So a kick isn't in a Snapshot before enough of it is in the window. Measured from the end of the
window, over all the ways in which a pass can fall on a kick:

| Sound                                 | A Hit comes after the kick by (median) |
| ------------------------------------- | -------------------------------------- |
| Synthetic kicks, nothing else, 48 kHz | 14 to 16 ms, all of them within 26     |
| house, drum and bass, waltz, 44.1 kHz | 24, 23 and 27 ms                       |
| the Demo Track, 44.1 kHz              | 25 ms                                  |

In music the kick has to stand out from a bass line, and that takes longer. So a Snapshot counts
as being about **the middle of its window**, 1024 samples before the end (`lateness`). In the songs
half of the Hits are then a little before the kick and half a little after, by a pass at most, and
the median is less than 4 ms off. A kick all by itself comes 6 ms early, which nobody sees.

Shorter windows would know a kick sooner and tell the low notes apart worse. For whatever has to be
exact there is the Count, which doesn't wait for anything.

**`stereo` doesn't wait for a pass.** It ends just as far ahead of the moment of a frame as `samples` do of
theirs, and moves on with every sample that is heard. A trace that went on in steps of 21 ms would stand still in
every fifth frame at 60 a second, and in more than every second one at 120. Where the sound hasn't been played yet,
it ends with the newest there is, and so moves on by blocks, of 512 samples in a file and in system audio. So don't
count on finding exactly one frame's worth of new samples in it.

### When Core Audio doesn't answer

It can stop answering for the whole Mac, and every call to its hardware layer then stands still for
good. So none is made on the main thread or in the frame loop. `SoundHardware.devices()` is a stream
that says what there is when it knows. If nothing has come after six seconds, the app says that the
sound of the Mac isn't answering, and otherwise works.

It can also answer some questions and not others, while devices come and go or while it starts
again. `CoreAudioHardware` then stays with what it knew, or a microphone that is slow to answer would
look like one that was unplugged. It asks again after 1, 2, 4, 8 and 16 seconds, and every 16 for as
long as it knows nothing at all. When Core Audio has been restarted it has forgotten everybody who
was listening for changes, so they are all added again (`kAudioHardwarePropertyServiceRestarted`).

**No test asks the real one.** `MadeUpHardware` stands in for the devices, `MadeUpSpeakers` for an
engine's output, `MadeUpMicrophones` for what records, and `AudioObjects` is where a made-up Core
Audio goes in under `CoreAudioHardware`.

## Design notes

- **Why a snapshot struct?** The render thread gets a _copy_ under the lock.
  After that, it can read all of it for the rest of the frame with no
  synchronization and total consistency (bands, beat, and waveform all from
  the same instant).
- **Why is the analyzer a singleton?** There is exactly one audio pipeline
  by design; sources are switched, not mixed. The capture engines all take
  a `SoundIntake` with the analyzer in it as an init parameter, so testing with
  a fresh instance remains possible.
- **Why vDSP?** Accelerate's vDSP routines (FFT, vector multiply, RMS) are
  SIMD-optimized; the whole analysis pass costs well under a millisecond,
  cheap enough to run under the lock on the audio thread.
