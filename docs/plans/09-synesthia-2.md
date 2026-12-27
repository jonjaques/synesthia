# Plan 9: Synesthia 2.0

Synesthia 1.4 reacts to sound. It pulses when the bass jumps, which happens on 18% of the beats of a
typical song and comes 24 to 43 ms late. Synesthia 2.0 knows the music. It can say where the next
beat and the next bar line are going to be, and in a song it has heard before also the next Drop. So
a rocket can take off a second early and open on the beat.

This rests on Music Understanding, a framework that came with macOS 27. Around it go seventeen new
visualizers, which makes 22, and a closer tie to Music and Spotify. Whatever listens to those two,
remembers their songs or asks Shazam is behind [a flag](#the-flag) that only local builds have. The
app people download goes without until Jon lifts it.

![One frame of each of the seventeen](09-synesthia-2/visualizers.jpg)

One rule runs through all of it. **The clock says when, the bands say what and how hard.** "Reactive
means banded" (PRODUCT.md) stays true and gets a sense of time.

- **Floor.** macOS 27 and Apple silicon, without fallbacks. Macs on 15 and 26 stay on 1.4.0, which
  gets no more fixes. The update feed offers every Mac the newest version it can run.
- **How it gets built.** All of it, in [one long autonomous run](#the-run) on the branch
  `synesthia-2`. Nothing in it waits for Jon. What turns out to need Jon becomes an issue, and the
  run goes on.
- **Channel.** 2.0 comes out as the direct download. The Mac App Store follows some time later and
  isn't part of this plan, but its build keeps compiling.
- **Reading it.** Everything up to "Scope" says what was decided and why. The rest is for whoever
  builds it.
- **Next to this file.** [The visualizers](09-synesthia-2/visualizers.md) with a spec for each,
  [what was measured](09-synesthia-2/measurements.md),
  [what the council still objects to](09-synesthia-2/council.md), and the
  [sketches](09-synesthia-2/sketches/README.md) that drew the picture above.

## What it is like

This is a local build. Spotify is playing and somebody opens Synesthia. Five seconds later the road
in Night Drive moves one row per beat, and it goes on doing so through the break, where nothing
hits. When the bass comes back, the sun is up again within the beat. Four bars on, the Director cuts
to Fireworks.

The badge asks whether Synesthia should remember songs, and they say yes. The day after, the same
song comes on. Now the rockets are in the air before the Drop and open on it. The badge has the
cover, the canvas has its colors, and a timeline shows a tick for every Section and a dot for every
Drop. A click on a dot goes there.

macOS asks once per Player whether Synesthia may control it. Whoever says no loses the cover and the
buttons, and nothing else.

In the app people download, the same evening goes differently for now. The new visualizers, the
Director and the gallery are there. But with Spotify's songs they move when the bass hits, as 1.4
does, and only files and the microphone get the clock.

## What Jon decided

On December 26, 2026. Only the last row is open.

| Question                                                              | Decision                                                                                                                                  |   Package |
| --------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- | --------: |
| May Music Understanding listen to songs from Spotify and Apple Music? | Yes, in local builds. See below the table.                                                                                                |         4 |
| What does the flag cover?                                             | Everything that listens to the Players or is new about them. That is the clock on system audio, song memory, Shazam and Spotify's covers. |         1 |
| May the app remember songs?                                           | Yes, behind the flag. It keeps a fingerprint and a map of each, without sound or title.                                                   |        13 |
| Ask Shazam what is playing when no Player says so?                    | Yes, behind the flag.                                                                                                                     |        10 |
| Which visualizers?                                                    | All seventeen, all of them in 2.0. The oscilloscope is called Lissajous, because the App Store has a Phosphor Visualizer already.         | 8, 11, 16 |
| May the Director replace the Automatic Switch?                        | Yes. It is on for new installs, and whoever updates keeps their setting.                                                                  |        14 |
| Which slow Mac sets the limit for cost?                               | The MacBook Air. There is no M1 to try.                                                                                                   |         0 |
| Is 2.0 the first version in the App Store?                            | No, the direct download comes first.                                                                                                      |        18 |
| Does 2.0 come out with the flag lifted?                               | Jon decides when everything is built and has been lived with.                                                                             |        18 |

**About the first.** Spotify's
[rules for its users](https://www.spotify.com/us/legal/user-guidelines/) forbid them to use its
content "to train a machine learning or AI model" and also "otherwise ingesting Spotify Content into
a machine learning or AI model". Apple's
[terms](https://www.apple.com/legal/internet-services/itunes/us/terms.html) forbid software that
would "scrape, copy, or perform measurement, analysis, or monitoring of" what its services play.
This plan takes both to be about copying and training. Music Understanding trains nothing. It runs
on the Mac, and no sound leaves it. Neither company has confirmed that reading, which is one more
reason for the flag. [Lifting the flag](#lifting-the-flag) says what is left to do before others get
it.

## What is known

The numbers behind this, with their limits, are in
[measurements.md](09-synesthia-2/measurements.md).

- **The beat can be known live.** Over eleven songs the clock starts after 5 seconds of music. 97%
  of the beats it announces are within 35 ms, and once three Readings agree, 99% are. It finds 96%
  of all beats. Eight of the songs pass the limits that package 0 sets. One misses them by less than
  a point, and in two only 83% and 72% of the beats are right.
- **Drops can be heard on a first play**, about 0.07 s after they land. It found 6 of 8 in songs
  built from loops and all 5 in songs a script wrote. The two it missed hardly stand out from their
  build.
- **It is cheap.** A Reading of the last 16 seconds takes 0.14 s, about every five seconds, and the
  drawing doesn't notice.
- **A song is recognized** from six seconds of it, without a network and inside the App Sandbox.
  Where in the song that was is less sure, because songs repeat themselves.
- **All seventeen can be drawn**, and follow a song on its first play. Ten of them are within the 3
  ms this plan allows. By a measure made for this, the beat is plain to see in every one of them, in
  house, in drum and bass and in a waltz, and the picture changes right on it. All pass the check
  against flashing at 1920 × 1200, and all but Pulsar and Laser Show in a small window too. What
  most still lack is the spectrum. Four ignore it, and only three react to bass, middle and treble
  alike.
- **Player Control doesn't need an exception.** Music and Spotify both declare access groups for
  scripting. Our docs say that neither does, and are out of date. At least one app with that
  entitlement, [SoundSeer](https://apps.apple.com/us/app/soundseer/id6497167012), is in the Mac App
  Store.

Not known is how the clock does on released songs and live drummers, what a Mac other than this M6
makes of the drawing, how late Bluetooth and AirPlay are, and whether the entitlement works in our
own sandboxed build. Package 0 is there to find out.

## Scope

**New for everyone:** the Beat Clock on files and microphones, Song Maps for files, seventeen
visualizers, Palettes that take the colors of a cover, a tap that hears only Music and Spotify, the
Director, a gallery to pick visualizers from, a timeline, a longer Demo Track with a Drop, and
`make visualizers`.

**New in local builds:** the Beat Clock on system audio, song memory, names from Shazam, and
Spotify's covers.

**Gone:**

- macOS 15 and 26, Intel, and what serves them: ScreenCaptureKit, the Screen Recording permission,
  the material behind `chromeGlass`, and the branches for old GPUs in Nebula and Spectrum Tunnel.
- The AppleScripts. `PlayerRemote` sends Apple Events of its own making.
- The Automatic Switch with its menus for beats and seconds.

**Not now:** the App Store listing and Player Control in the App Store build, plugins from outside
the app, MilkDrop presets, lyrics, MusicKit (its content "cannot be synchronized with any other
content"), Spotify's Web API (five users without a business agreement), an editor for Palettes, HDR,
a screen saver, a recording mode, and an iPad version. A Palette that follows the key would suit an
app called Synesthia, but 16 seconds of a song aren't enough to tell its key. With Song Maps it
would work, and I'd try it first after 2.0.

## Design

Under each heading is the package that builds it.

### The flag

Package 1.

`PLAYER_INTEGRATION` is a compilation condition like `MUSIC_APP_SOURCE`. Both app targets define it
in `Debug` and nowhere else. So `make run` has it, and no setting can bring it into an app that
somebody downloaded.

|                                                          | Local build (`Debug`)      | `Direct` and `Release`            |
| -------------------------------------------------------- | -------------------------- | --------------------------------- |
| Files and the Demo Track                                 | Song Map                   | Song Map                          |
| Microphone                                               | Beat Clock                 | Beat Clock                        |
| System audio                                             | Beat Clock                 | Hits, as in 1.4                   |
| Song memory, Shazam                                      | for those who turn them on | not in the app                    |
| Music                                                    | buttons, position, cover   | in `Direct`, the same             |
| Spotify                                                  | buttons, position, cover   | in `Direct`, buttons and position |
| Visualizers, Director, gallery, "Only Music and Spotify" | yes                        | yes                               |

- **One place knows.** `PlayerIntegration.isOn` is the only code that asks for the condition, except
  where something must not be in a shipped app at all. That is ShazamKit, song memory and the
  fetching of Spotify's covers, which stand in `#if`. Whatever only decides something gets the
  answer handed in as a value, so that tests can try both.
- **Seeing what others see.** The launch argument `-playerIntegration NO` makes a local build behave
  like a shipped one. It can't do the reverse.
- **Entitlements.** `Debug` signs with the file of the Direct build today. It gets
  `Synesthia-Debug.entitlements`, so that what package 9 tries out never reaches a build that ships.
- **Tests have to see it too.** `SynesthiaTests` has none of the app's conditions. A test inside
  `#if PLAYER_INTEGRATION` would compile to nothing and pass. So the test target defines it in
  `Debug` as well, and `MUSIC_APP_SOURCE` with it, which is what #23 asks for.
- **A script looks.** `scripts/check-build.sh` takes a built app and says whether the flag is in it.
  It looks for a string that only code behind the flag uses, and packages 9, 10 and 13 add the
  entitlement, the link to ShazamKit and the folder of the songs. `make healthcheck` runs it on
  `Release` and `Direct`, which must have none of it, and on `Debug`, which must have all of it.
  Otherwise a script that looks in the wrong file would pass for ever. The code of a `Debug` build
  is in `Synesthia.debug.dylib`. Both release scripts call it as well.

### Hearing the beat

Package 4.

```mermaid
flowchart LR
    TAP["tap, microphone"] -- "samples and their time" --> AN["Analyzer"]
    TAP --> EAR["SongListener<br>the last 16 s, mono, 16 kHz"]
    EAR --> MU["Music Understanding"]
    MU -- "a Reading" --> BC["BeatClock"]
    FILE["file, Demo Track"] --> MAP["SongMap"]
    EAR -. "a whole Track, with song memory" .-> MAP
    MAP --> BC
    BC -- "where the music is at time t" --> FC["FrameComposer"]
    AN -- "Snapshots" --> FC
    FC --> V["VisualizerFrame"]
```

Behind the flag that goes for system audio. In a shipped build the tap feeds the Analyzer and
nothing else, and [the count follows the Hits](#without-the-clock).

`SongListener` keeps the last 16 seconds of sound in memory, mixed to mono at 16 kHz in 16 bits,
which is half a megabyte. Every so often it asks Music Understanding for their rhythm and
instruments. The answer is a **Reading**. All of that happens off the main thread, and rests like
the tap does when nobody can see the canvas. The frame loop asks the clock on every frame, as it
asks the Analyzer. Nothing is pushed at it (decision record 0001).

`BeatClock` makes a steady grid of the Readings.
[`beat_clock.py`](09-synesthia-2/clock/beat_clock.py) is the reference and gets ported as it is. It
starts when two Readings agree, moves toward each later one instead of jumping to it, and lets them
vote on whether to count half or double time, on the beats per bar and on where the bar begins. Once
three have agreed, it counts the song in that one way to its end. When three in a row don't fit, it
stops. Readings come every second until it runs, every two until three have agreed, and then every
six. After ten in vain they come every three, so that a podcast doesn't keep the Mac busy, and
during silence there are none.

macOS prepares the models of Music Understanding on their first use in an app, which takes about 20
seconds, and again after an update. There is no call for that. So at launch the app has a few
seconds of the Demo Track analyzed in the background, and throws the result away.

What visualizers see is not the clock but a count that follows it. `Count` in
[`first_play.py`](09-synesthia-2/clock/first_play.py) is the reference.

- **The count never jumps.** On a new grid it goes for the nearest beat, up to 25% faster or slower,
  which takes two beats at most. Above 141 BPM it may only speed up so far that its beats stay 340
  ms apart, and that can take four. When the bar line moves, the bar in progress gets longer or
  shorter.
- **Bars come in fours.** When a Section begins, the number of the bar goes up to the next multiple
  of four. So whatever changes every four bars does it with the music.
- **A pulse is as strong as the clock is sure.** `beatStrength` follows `energy`, from 0.3 to 1, and
  is half of that until three Readings agree. After a Drop it is full. It only changes when a beat
  begins or a Drop is heard, so that no pulse grows after it has begun.
- **Without a grid nothing stands still.** Hits set off the pulses at full strength, as in 1.4, and
  the count runs on at the last tempo, or at 120.
- **A new song.** When a Player reports a new Track, and once in every silence of ten seconds or
  more, the clock starts over and a Section begins. Nothing of the old song stays. That means its
  sound, a Reading that is still under way, and what package 7 knows about loudness, instruments and
  the last Drop. The new grid takes 5 seconds, and up to 16 if nobody reports the Track. The count
  runs on until then.
- **Half the tempo is fine.** Music Understanding counts songs from 170 BPM up that way, and it
  looks right. Should a Reading ever be faster than 176, the clock takes every second beat of it.
- **Pulses keep their distance.** At least 340 ms lie between two of them, whether a beat or a Hit
  gave them, so there are never more than three in a second. One that comes sooner is left out, and
  the count goes on.
- **Dimmed flashing.** When macOS is set to dim flashing lights (`MADimFlashingLightsEnabled`),
  pulses are a quarter as strong.

### Without the clock

Package 4.

This is what a shipped build does with system audio, where most people's music comes from. The
visualizers get the same values, so none of them needs a second version. `followHits` in
[`Song.swift`](09-synesthia-2/sketches/Song.swift) is the reference.

- **A Hit moves the count.** It goes to its next beat within 50 ms. Until the next Hit it goes on at
  the pace of the last few and waits just short of the beat after. So what is meant for the beat
  happens on the bass.
- **Two seconds without a Hit**, and the count runs freely at that pace, with `beatStrength` at 0.
  With Hits it is 1.
- **The rest is simple.** A bar has four beats. A Section begins with the first Hit after 30
  seconds. `energy` is loudness alone, and no Drop is heard.

At first the count just ran at 120 BPM here, and Marbling and Fireworks took no notice of the music.
Now they move with it, but that isn't the beat.
[Measured](09-synesthia-2/measurements.md#without-the-clock), 14 of the 17 are on the beat in one
passage of five, and at most three in any other. That is what the flag costs.

### In time with the ear

Package 6.

The tap gets a sound before the speakers play it, and a frame is seen after it is drawn. So a frame
asks the clock for `now + way to the glass − way to the ear`. The first is the median of
`presentedTime` minus draw time over 60 frames. The second is what Core Audio reports for the output
device, plus a slider in Settings that is kept per device, for headphones that don't tell the truth.
Over Bluetooth and AirPlay the ear is far behind, and the bands have to wait for it too. So the app
keeps the last three seconds of Snapshots and waveforms and draws the ones that fit.

Everything in a frame belongs to that one moment, which means the clock, the count, Drops, `energy`,
the Song Map and the position in a file as well. With speakers in the Mac it lies a frame or two
ahead of now. The clock and a map can say what comes then. Snapshots, Hits and the Drops of a first
play can't, so the frame takes the newest there are. The moment is counted in host time, as Core
Audio and `presentedTime` do. 1.4 ignores all of this. `TapFeed` drops the time that comes with
every block, and `AudioAnalyzer` asks `CFAbsoluteTimeGetCurrent()` instead of being told. Package 4
already hands the time of each block on, because the clock can't do without it.

A microphone has no way to the ear. A file goes through the same tap on the mixer as today, and its
sound has the same way to go as the rest.

### Knowing the song

Package 7. Learning and recognizing songs are package 13 and behind the flag.

A `SongMap` has the beats, bar lines, Sections, Drops, instruments and loudness of a whole song.
Visualizers get the same values with a map and without. The map makes them exact and lets them look
ahead.

| Value                        | On a first play                                                             | With a map        |
| ---------------------------- | --------------------------------------------------------------------------- | ----------------- |
| beat, bar, tempo             | the Beat Clock, after 5 s                                                   | from the start    |
| voice, drums, bass, the rest | from the last Reading, up to 6 s old                                        | 20 times a second |
| `energy`                     | half loudness, half drums, against the loudest so far                       | against the song  |
| `drop`                       | 0.07 s after it lands                                                       | on the bar line   |
| `build`                      | rises while the bass stays away, 0.35 to 0.56 at a Drop                     | to 1, at the Drop |
| `toDrop`                     | unknown                                                                     | known             |
| `section`                    | the next one at every Drop, or after 16 bars, but never two on one bar line | the song's own    |

- **Drops** follow one rule in both cases. The bass comes back on a bar line, 6 dB louder than on
  any beat of the four bars before, and nearly as loud as it ever was. On any other beat it takes 12
  dB, because the clock can be wrong about the bar. The next Drop can't come for eight bars.
  `DropEar` in [`first_play.py`](09-synesthia-2/clock/first_play.py) is the reference, and `Energy`
  next to it. The listener filters the bass for it, because the Analyzer's bands have been through
  the automatic gain.
- **Files** are analyzed when they are opened. A song of three minutes takes about 3 seconds. Files
  longer than 15 minutes, such as a DJ set, run on the Beat Clock, and so does a file that Music
  Understanding refuses.
- **A map can be wrong.** Whoever has one goes on asking for Readings. When the beats of two in a
  row are more than 35 ms off, or a Drop that the map promised can't be heard, the map is put aside
  and the Beat Clock takes over.

The Demo Track has its map, so the first run doesn't wait for anything.

What is in a map:

| Part            | Where it comes from                                                                                             |
| --------------- | --------------------------------------------------------------------------------------------------------------- |
| `beats`, `bars` | Music Understanding, in seconds from the start                                                                  |
| `sections`      | Music Understanding, each start moved to the nearest bar line                                                   |
| `drops`         | the rule above, on the map's bar lines, with the loudest bass of the whole song                                 |
| `builds`        | before each Drop, from the beat on which the bass went away, 16 bars at most. `build` climbs evenly over it     |
| `playing`       | how active voice, drums, bass and the rest are, 20 times a second, a byte each                                  |
| `loudness`      | of every beat, in dB. With the drums it makes `energy` as on a first play, against the loudest beat of the song |
| `version`       | of these rules. A map with an older one is thrown away                                                          |

It is a property list of about 20 KB. Phrases and segments stay out, because they are two and four
bars long and the count knows that by itself.

**A map is worth nothing without the place in the song.** `FileSource` knows it and has to say so.
For a song from a Player, package 13 looks up the last 6 seconds of its sound every 6 seconds.

- **Which song.** Two lookups in a row have to name the same one, at places that are as far apart as
  the lookups were, to 0.2 s. One alone can be wrong.
- **Where in it.** The Player's notification says when a Track began, paused and went on, and a
  connected Player says its position. Package 0 finds out how exact that is. If the two lookups are
  within 2 s of it, they give the place to within a few milliseconds, and the map starts. That was
  right 266 times out of 266. If they are somewhere else, or nobody says a position, it takes four
  in a row. Songs repeat, and fewer than that were sometimes wrong.
- **How long.** The map then runs by itself until it is put aside as above. Silence, a jump, another
  Track, another Source and the return from a rest do that too, and it takes new lookups to bring it
  back.

**Songs from a Player are learned by those who want it.** The switch "Remember songs" starts out
off. After the first Track that was played whole, the badge offers it once and says what is kept. To
say yes also sets system audio to "Only Music and Spotify" (package 12), and learning rests whenever
that isn't on. So no call and no video gets into a map. It also rests when the tap does, because
nobody can see a canvas, and it never asks macOS for a permission.

The sound of the Track is kept whole while it plays, 2 MB a minute, for twelve minutes at most and
only in memory. Of everything else there are never more than the 16 seconds. At a Track change the
app compares what it heard with the length from the notification. If the song was whole, without a
pause or a jump, it is analyzed once and the sound is thrown away. The map is kept if three Readings
from the same sound agree with its beats, because one analysis in the tests was 184 ms off. Turning
the switch off, or forgetting the songs, also throws away the sound and stops the analysis.

`SongMemory` stores about 65 KB per song, which is the map and a ShazamKit signature, without the
song's sound or title. A thousand songs fit, and the one not heard for longest goes first. ShazamKit
can't take a song out of a catalog, so the catalog is built again from the files whenever a song
comes or goes.

### Naming a song

Package 10, behind the flag.

Music and Spotify say what they play. A browser, a radio and a turntable don't. For those the app
can ask Shazam's catalog, which answers with a title and an artist for the badge. It says nothing
about beats, and a name doesn't get a song into the memory.

- **Only for those who want it.** The switch "Ask Shazam for names" starts out off and says that a
  fingerprint of the sound goes to Apple.
- **When.** The Source is a microphone, or system audio that hears everything, and no Player says
  that it is playing. It asks once there is enough sound since the clock last started over. Without
  an answer it tries twice more, 30 seconds apart. With one it asks again after three minutes,
  because the next song may follow without a silence.
- **What goes out** is the signature that ShazamKit makes of the last seconds in `SongListener`, as
  many as the catalog takes. Nothing is stored, and the name goes when the clock starts over.
- **What Apple wants for it.** ShazamKit has to be ticked under App Services for the App ID, which
  for local builds is `com.jonjaques.Synesthia.debug`. Apple's engineers say in its forum that a
  sandboxed Mac app needs no entitlement for it besides `network.client`, which local builds have. I
  haven't tried that.

### What a visualizer gets

Package 5.

One value replaces the four arguments of `draw`.

```swift
struct VisualizerFrame {
    let target: FrameTarget
    let commandBuffer: MTLCommandBuffer
    let uniforms: VizUniforms
    let snapshot: AudioSnapshot
    let music: MusicTextures  // comes with Night Drive
}
```

`VizUniforms` grows by 34 floats at its end, from 168 to 304 bytes. All of them are plain floats, so
that Swift and Metal lay them out alike, and both sides keep asserting the size. It has to be an
even number, because the struct starts with a pair of floats and its size is a multiple of 8.

| New floats                                           | What they are                                                                                                 |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `beats`, `beatPhase`, `beatStrength`                 | the count, the way to the next beat, how strong a pulse may be                                                |
| `beatInBar`, `beatsPerBar`, `bar`, `barPhase`, `bpm` | the bar                                                                                                       |
| `clockConfidence`                                    | how many of the last three Readings fit                                                                       |
| `energy`, `build`, `drop`, `sinceDrop`, `toDrop`     | as in the table above. `drop` is 1 on a Drop and falls to a third in 1.2 s. The last two are counted in beats |
| `section`, `sectionPhase`                            | how many Sections so far, and the way through this one, which on a first play means its 16 bars               |
| `vocal`, `drum`, `bassLine`, `other`                 | how much each is playing, from 0 to 1                                                                         |
| `kick`, `kickHit`                                    | the Analyzer's bass Envelope and the frame of a Hit, which is what `beat` and `beatHit` were in 1.4           |
| twelve for the cover                                 | its four main colors                                                                                          |

- **What nobody knows yet reads as far away.** `toDrop` is 1,000 on a first play, so a shader needs
  no second case for it. The values from the song stay at rest until package 7 brings them.
- **`beat` becomes the pulse.** A beat of the count starts it, or a Hit as long as there is no grid,
  and either way at least 340 ms after the last one. It begins at `beatStrength`, or at 1 with a
  Hit, and falls to a third within 0.16 s. `beatHit` and `beatCount` go by the pulse too. So the
  five old visualizers land on the beat, and their shaders don't change for it. They also pulse up
  to five times as often, so look at each of them next to 1.4. One that means the bass itself can
  read `kick` and `kickHit`, which stay raw and know no 340 ms.
- **`MusicTextures`** has the last 32 beats of spectrum (64 bands, 16 rows per beat) and a waveform
  of 1,024 samples. It comes with Night Drive, the first that needs it, and stereo comes with
  Lissajous.
- **`HDRFinish`** is bloom, film curve and sRGB conversion in one place. It comes with Night Drive
  too, and only visualizers that ask for it pay for it.
- **Two new Palettes** go at the end of the list, whose indexes are stored. "Own" means the colors a
  visualizer was designed with. The five old ones have none, so they don't offer it, and Prism stays
  their default. "Cover" runs through the four colors of the cover, in all 22. Without a cover,
  `FrameComposer` puts in the visualizer's default, so no shader has to ask. The App Store build
  never has one, so it doesn't offer "Cover". A Palette is worked out in two places, `cosPalette` in
  the shaders and `Palettes.color` in Swift, for the swatches, the gradient tile and the desk in
  Bars. Neither knows about covers, so both get the four colors handed in, and that changes some
  thirty calls in the five old shaders. Bars draws its console once and keeps it, so a new cover has
  to count as a change there.
- **Descriptors say more.** Each names its default Palette, the swatches for "Own", how much energy
  it is meant for and whether it is bright.
- **The bar comes from the clock.** The count's number says nothing about it. A beat with number 8
  needn't begin one, and a waltz has three to the bar. `inBar(u, n)` in `Shared.h` says for a beat
  that is past or to come which one of its bar it is, seen from `beatInBar` and `beatsPerBar`.
- **Shared engines come second.** Points added up in a buffer, feedback, and marching at half size
  each get their own file when a second visualizer needs them, and not before.

### Room for 22

Package 3.

- `Shaders.metal` has 5,591 lines and becomes one file per visualizer, `Shared.h` for the helpers
  and `Shared.metal` for the functions that every pass uses.
- The registry gets a file of its own with a line per visualizer. `take-screenshots.sh` reads it out
  of `VisualizerCore.swift` today and has to follow. The registry, `Shared.h` and every `.metal` go
  on the list of risk paths, so that after 2.0 Jon goes on merging what people will look at.
- `SynesthiaApp.swift:129` makes a shortcut from the number of a visualizer. With a tenth one that
  is two characters, and **the app crashes at launch**. ⌘1 to ⌘9 stay, the rest go without.
- **Building a visualizer becomes two steps.** `init` makes pipelines and nothing else, so the
  workshop can still build all 22 after launch to have their shaders compiled. Whatever has a size
  or a state moves to `prepare`, which gets the size of the canvas and runs on the workshop's queue
  too. That includes the textures and buffers of Spectrum Tunnel and the particles of Nebula, which
  `init` makes today.
- **The next one draws along.** 1.4 begins to build the next visualizer up to five seconds before an
  automatic switch. From now on it begins earlier, and for the last five seconds that one also
  draws, into the texture that a Crossfade uses, and nobody sees it. So a simulation comes in as if
  it had been on for a while. Five seconds were enough for every sketch but Mycelium, which grows
  slowly. They cost the GPU a second visualizer, as a Crossfade does, and where that is too much,
  Render Scale steps down as it does today. What somebody picks by hand comes in as soon as it is
  ready, and grows where one can see it.

### Checking visualizers

Package 2.

`make visualizers` draws them from the app's own sources, without the app. It compiles the `.metal`
files with `xcrun metal`, and an explicit list of Swift files next to a small `main.swift`. I tried
that with 1.4. Twelve of its files and the Analyzer are enough, and a `main.swift` of 65 lines draws
all five. For each visualizer, or only for the ones named in `ARGS`, it reports

- a contact sheet: silence, verse, build, Drop, break, the same without bass, without middle and
  without treble, without a clock, a small window, a wide one, Reduce Motion
- every number that [the list](09-synesthia-2/visualizers.md#when-one-is-done) asks for, next to its
  limit, and the GPU time at 5120 × 2880 as well
- a thumbnail of 640 × 400, as `Synesthia/Resources/Thumbnails/<id>.jpg`. GitHub shows a JPEG in a
  pull request, and no HEIC.

The limits were found with `Beat.swift`, `Flash.swift` and the filters in `Song.swift`, so these
move into the tool as they are.

There are three test songs, house at 128 BPM with builds and Drops, drum and bass at 178, and a
waltz. [`songs.py`](09-synesthia-2/clock/songs.py) wrote them. They go into `SynesthiaTests/Songs/`,
as AAC of about 1.5 MB each. Next to each lie its true beats, bar lines and Drops, its Readings, and
what `first_play.py` makes of those. The Readings are taken from the AAC, which is the sound that
tests and visualizers get. The scripts only read WAV, so for them it is decoded again. `make test`
uses all of this too.

The pictures are drawn from these Readings and never from new ones, because Music Understanding
doesn't say exactly the same thing twice. Only the score of the clock, which comes with package 4,
takes new ones. It shows when a macOS update has changed something.

**It grows with the app.** At first there are the uniforms of 1.4, one `Shaders.metal` and no
Readings to draw from, and it reports on the five with that. Package 3 gives it the split shaders
and `prepare`, package 5 `VisualizerFrame` and the output of `first_play.py`, and Night Drive the
textures. From package 5 on `sinceDrop` counts beats, and the beat share wants seconds.

It runs on a Mac with a real GPU and not in CI. Every visualizer gets a process of its own, or its
memory would count what the one before left behind, and they run one after another, because the
flash detector in macOS gives other numbers while the Mac is busy. The report names the Mac and goes
into [progress.md](09-synesthia-2/progress.md) as numbers. The contact sheets of all of them go into
the pull request at the end, as links that the `share-media` skill makes.

### Players

Package 9. The Direct build already has buttons for Music and Spotify, and covers from Music. It
keeps them, along with its entitlements. A local build tries the way that Apple means for this,
access groups in place of the exception:

```xml
<key>com.apple.security.scripting-targets</key>
<dict>
    <key>com.apple.Music</key>
    <array>
        <string>com.apple.Music.playback</string>
        <string>com.apple.Music.library.read</string>
    </array>
    <key>com.spotify.client</key>
    <array>
        <string>com.spotify.playback</string>
        <string>com.spotify.library</string>
    </array>
</dict>
```

Spotify's two come from a published copy of its dictionary, so package 0 checks them against the
real one. `automation.apple-events` stays next to it, because the hardened runtime asks for that.
`Release` has the hardened runtime on too, so package 0 also finds out whether an App Store build
would need it.

- **Nothing is asked for up front.** The badge works without a permission, as today. "Connect Music"
  or "Connect Spotify" is a button in it, and macOS then asks once for that Player. Today a single
  switch opts in to every Player that runs, and that becomes one per Player.
- **Who has said yes stays connected.** If the switch of 1.4 was on, the app asks macOS about a
  Player the first time it sees that one running, and connects it if macOS already allows it.
  `AEDeterminePermissionToAutomateTarget` answers without bothering anybody, but only while the
  Player runs, and off the main thread because it can block.
- **What it adds.** Play, pause, next, previous. The position, and setting it. The cover, and with
  it something for the Palette "Cover" to show.
- **Off the main thread.** Today every script runs on it, and a slow Player holds up the canvas.
  `PlayerRemote` builds its Apple Events itself and sends them with `AESendMessage`, which takes a
  timeout. That call blocks until the Player answers, and the question for consent until somebody
  does, so every Player gets a dispatch queue of its own. No script is left. It reads the position
  once a second while something needs it.
- **Spotify's covers** are behind the flag. Spotify hands them out as a link, so a session that
  keeps no cookies and no cache fetches them from its image server. That starts with a click on
  "Connect Spotify", which says where the cover comes from. In a shipped build Spotify's songs keep
  the gradient tile.

**Hearing only the Players** is package 12. System audio gets a choice between "Everything" and
"Only Music and Spotify", and with the second a message sound stops being a beat. The tap names the
two by bundle ID, and macOS puts them back into it when they quit and start again
(`isProcessRestoreEnabled`). So the list of a running tap never has to change. It mustn't, because
writing a description back to a tap can freeze the sound of the whole Mac. Decision record 0002
threw out a Music Source because it heard the same as system audio. This one hears less. It isn't
behind the flag, because it only leaves sound out.

### The Director

Package 14. It decides like the Automatic Switch (stay, prepare, go) and knows more.

- **When.** Never before a visualizer has been on for 20 seconds. After that a known Drop is the
  best moment, and with one less than 20 seconds away the switch waits for it. Otherwise it comes on
  the bar line nearest to the start of a Section, and in a song without a map every 16 bars, or 32
  when little goes on. Where the count follows the Hits, it is the first Hit after 30 seconds, or
  after 60.
- **How.** Usually with a Crossfade that ends on the bar line, so it begins 1.3 seconds earlier. In
  1.4 it begins on the beat. On a known Drop it is a **Cut**, a switch on the frame. The canvas can
  only fade today. If the Drop came as a surprise, the visualizer that is on gets to play it, and
  the Cut comes four bars later, or when the 20 seconds are over. The same goes for a known Drop
  that comes too soon after the last switch.
- **What stands in the way.** While the next one isn't ready, a menu is open or there is nothing
  else to pick, nothing switches. Then it takes the next bar line on which it can.
- **What.** Never one that is hidden in the gallery, never Holidays outside December, never the one
  that is on. Of the rest it takes one that fits the energy, isn't bright after a bright one, and
  wasn't among the last five. If none does, those three rules go, in that order. Favorites come up
  twice as often.
- **Who overrules it.** Whoever picks a visualizer by hand keeps it until they turn the Director
  back on. It is off with Reduce Motion.

### Choosing

Package 15.

- **A gallery** replaces the menu. It shows the thumbnails, with favorites in front. Arrow keys
  move, Return picks, F marks a favorite, H hides one from the Director. No categories and no
  search, 22 fit on one screen.
- **A timeline** in the badge has a tick per Section and a dot per Drop, for whatever has a map. A
  click on one of them goes there, in a file and in a connected Player. In a shipped build only
  files have one.

## The run

Jon wants all of it built in one long autonomous run, with issues only for what needed Jon. This is
how.

**One branch.** `synesthia-2` exists and starts at the plan. Work there, not from `main`, whose copy
of this plan is older. Commit as you go, at least once per package. After the first package open one
draft pull request to `main`, so that CI runs on every push. Never merge into `main` or push to it.
Jon does that once, at the end.

**This isn't the queue.** Don't run `/queue`, don't file an issue per package or visualizer, and
don't stop for a merge or a review between packages. The rules in `docs/autonomy.md` about claiming
and merging are for the queue. Its rules about releases and `CLAUDE.md` hold here too. No release,
no tag, no `make bump`.

**Never wait.** When something needs Jon, try to do without first, but never work around a consent
prompt, a login or a refusal. If that fails, take the default from the table below or the plainest
one there is, build on it and go on. Write down what you assumed in
[progress.md](09-synesthia-2/progress.md). Don't end the run with a question.

**Issues are for what needed Jon.** File one when you have got as far as you can alone, with
`needs:human` and without `agent:ready`. It says what to do in a few steps, what you assumed
meanwhile, and what changes in the code if the answer is another one. Put things that take the same
sitting into one issue, such as everything that wants Spotify playing. An issue never says that
something waits for it.

| What may need Jon                                                       | Go on with                                                                                                               |
| ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| Released songs from a real Player, to try the clock                     | The clock as `beat_clock.py` has it. It passed on eight of eleven songs                                                  |
| Consent for Apple Events, or a Player that isn't installed or signed in | The entitlements in this plan, and a made-up Player in tests                                                             |
| The hosts of Spotify's covers                                           | `i.scdn.co`, and the gradient tile for any other                                                                         |
| Consent for the tap, and whether it hears a Player by its bundle ID     | The two bundle IDs in this plan                                                                                          |
| What the Players' notifications carry                                   | Length and place when they are there. A Track without a length isn't learned, and one without a place takes four lookups |
| Whether sound and picture meet, by ear                                  | What Core Audio reports, with the slider at 0                                                                            |
| Cost on the MacBook Air                                                 | 3 ms on the M6                                                                                                           |
| ShazamKit ticked for the App ID                                         | The code, and a made-up catalog in tests                                                                                 |
| Whether it looks and sounds good                                        | Your own eye on the contact sheets, held against the entry in visualizers.md                                             |
| Whether 2.0 ships with the flag                                         | It stays off in `Direct` and `Release`                                                                                   |

**Order.** Packages 1 to 7 and then Night Drive go one after another, because each stands on the one
before. After Night Drive the other sixteen visualizers don't touch each other and can go to
delegates, each in a worktree of its own off `synesthia-2`. Whoever leads merges them back. Packages
9, 12, 14 and 17 can run next to them, then 10, 13 and 15. The probes of package 0 fit in anywhere.
Measure one visualizer at a time and on the mini, because the flash detector gives other numbers
when the Mac is busy. `make healthcheck` passes before every push.

**Picking it up.** A session can end before the run does. `progress.md` says which packages are
done, what comes next and what was assumed, so the next one starts there and not from the beginning.
Keep it true with every commit.

**The run is over** when every package is done, `make healthcheck` and CI pass, and the pull request
is ready for review. Its description lists what was built, what wasn't checked and why, and the
issues that were filed. If a line of "Done when" can't be met, don't reword it. Say so there, and
file an issue if only Jon can settle it.

## Packages

Sizes compare packages with one another. They aren't days.

**"Done when" is the contract**, and an agent can check every line of it. A line is a test in
`make test`, unless it names something else. Tests that ask Music Understanding or ShazamKit
themselves run on a Mac and are left out on CI, because nobody knows whether the runner has the
models. The others use what lies next to the test songs.

**"Left for Jon"** is what takes a person's ears, eyes, accounts or consent. Do as much of it as you
can yourself. The rest goes into the issues at the end, and nothing waits for it.

**What the reviewers still object to** is in [council.md](09-synesthia-2/council.md), by package.
How to settle it is up to you.

|   # | Package                                                  | Needs       | Size         |
| --: | -------------------------------------------------------- | ----------- | ------------ |
|   0 | [Find out](#0-find-out)                                  |             | S            |
|   1 | [The floor](#1-the-floor)                                |             | M            |
|   2 | [`make visualizers`](#2-make-visualizers)                | 1           | M            |
|   3 | [Room](#3-room)                                          | 2           | M            |
|   4 | [The Beat Clock](#4-the-beat-clock)                      | 2           | L            |
|   5 | [The frame](#5-the-frame)                                | 3, 4        | L            |
|   6 | [In time with the ear](#6-in-time-with-the-ear)          | 5           | M            |
|   7 | [The song](#7-the-song)                                  | 5           | M            |
|   8 | [First six](#8-11-and-16-visualizers), Night Drive first | 6, 7        | 1 × L, 5 × M |
|   9 | [Player Control](#9-player-control)                      | 1           | L            |
|  10 | [Naming songs](#10-naming-songs)                         | 4, 12       | S            |
|  11 | [Second six](#8-11-and-16-visualizers)                   | Night Drive | 2 × M, 4 × L |
|  12 | [Hearing only the Players](#12-hearing-only-the-players) | 1           | S            |
|  13 | [Song memory](#13-song-memory)                           | 7, 9, 12    | L            |
|  14 | [The Director](#14-the-director)                         | 7           | M            |
|  15 | [Choosing](#15-choosing)                                 | 9, 14       | M            |
|  16 | [Last five](#8-11-and-16-visualizers)                    | Night Drive | 3 × M, 2 × L |
|  17 | [Demo Track](#17-demo-track)                             | 7           | S            |
|  18 | [Get ready](#18-get-ready)                               | the others  | M            |

All of it belongs to 2.0. Packages 4, 9, 10 and 13 are the ones with something behind the flag.

**Words change with what they describe.** A package that makes a sentence untrue fixes it along with
the code, in the app, CLAUDE.md, PRODUCT.md, CONTEXT.md and `docs/`. README and the website describe
the version people can download, so they wait for package 18. What only a local build does stands in
CLAUDE.md, CONTEXT.md and `docs/`, always with the name of the flag, and nowhere that a user reads.

### 0. Find out

Six probes for what nobody knows yet. Write them, run what runs without a person, and go on. No
package waits for an answer. When one comes and says otherwise, the code follows it.

The probes are a small app of their own that a script builds from a few Swift files. It has to be an
app, because macOS only asks for the tap's permission with the sentence from an Info.plist. It is
signed for development, with the App Sandbox, the hardened runtime and whichever entitlements are to
be tried. A Mac doesn't start an app that was signed for the App Store
([QA1884](https://developer.apple.com/library/archive/qa/qa1884/_index.html)), so this says nothing
about what the App Store allows.

- **Clock.** Ten released songs with a steady beat, played by Spotify or Music and heard by the tap
  for 90 seconds each, with their tempo looked up. The probe keeps the sound in memory and writes
  only numbers, the Readings and the true beats. It finds those the way `steady.py` does, and plays
  ten seconds back with a click on each. If the clicks are off, that song says nothing about the
  clock, and another takes its place. Then [`score.py`](09-synesthia-2/clock/score.py) judges. Seven
  of the ten have to pass both of its limits: 90% of the announced beats are within 35 ms, and 90%
  of the beats after the first ten seconds were announced, at the song's tempo or at half of it. Of
  the eleven songs measured so far, eight do.
- **Apple Events** from the sandbox, with `scripting-targets` alone and then with
  `automation.apple-events` added. With Music and Spotify playing it reads the state, seeks and gets
  the cover with `AESendMessage`, and notes the hosts that Spotify's covers come from. It asks
  `AEDeterminePermissionToAutomateTarget` before and after the consent.
- **Tap.** One that names Music and Spotify by bundle ID. Whether it hears both, or whether their
  sound comes from a helper with another ID, and whether it still does after they quit and started
  again.
- **Notifications** of both Players. Whether they carry the length of the Track and the place in it,
  how late they come, and whether one comes after a seek.
- **Ear.** A flash, a click, and a slider to move until they fall together, on the speakers, over
  Bluetooth and over AirPlay. Next to it, what Core Audio reports.
- **Cost** of the seventeen sketches on the MacBook Air. This sets the limit that visualizers have
  to keep, which is 3 ms on the M6 until then. The Air is no M1, so the limit leaves room for one.

**Done when** the script builds the app, every probe says on screen what to do and what it found,
and the ones that need no Player, no permission and no ear have run.

**Left for Jon:** running the ones that need Spotify, consent or an ear. If the clock misses its
limits on released songs, that is worth an issue of its own with the numbers in it, and the clock
stays in until it is better.

### 1. The floor

Deployment target 27.0, arm64 only, everything under "Gone" that serves older Macs, and
[the flag](#the-flag), which has nothing behind it yet but the string that the script looks for.

- `SystemAudioCapture`, `SystemAudioAccess` and `.screenAndSystemAudio` in `AudioSources.swift` and
  their uses in `AppState` and `WelcomeView`, the guard in `chromeGlass`, `.apple7` in
  `NebulaVisualizer` and `TunnelVisualizer`, the check for a universal build in `build-appstore.sh`
  and the word in `build-direct.sh`.
- Closes #22, that `make healthcheck` never builds the App Store configuration. That issue wanted no
  checks for leaks in there. This one is about a flag that every pull request could let slip, so it
  goes in.

**Done when** no `#available` is left, both builds say 27.0 and arm64, `make healthcheck` builds the
two apps as they ship, one in `Release` and one in `Direct`, and a decision record says why. For the
flag it takes that `check-build.sh` passes on those two, finds the string in a `Debug` build and
fails when it is given one as `Direct`, that a test shows `-playerIntegration NO` turning it off and
`YES` turning nothing on where it isn't built in, that a test inside `#if PLAYER_INTEGRATION` runs
and can fail, and that a second decision record says what is behind it and why.

### 2. `make visualizers`

As designed above, with what the app has today. It comes before package 3, so that package 3 can
prove that it changed nothing. The scripts that write the songs, and what lies next to them, move to
`scripts/`. They need NumPy, which `uv run` fetches. Nothing runs them again until a song changes.

**Done when**

- it reports on the five that exist in under ten minutes, and two runs in a row give the same
  pictures, with no pixel off by more than 2 of 255
- the check gets checked. All seven strobes fail for their flashing. In the house, a pulse on the
  beat passes for its beat and its flashing, and the same pulse half a beat late fails for its
  timing. Both work out the beat from `time`, because the house keeps 128 BPM
- `make healthcheck` builds it without running it, so that CI notices when it stops compiling
- the five have their thumbnails.

### 3. Room

The files, the registry, `prepare` and the five seconds of drawing along, as designed above.

**Done when**

- `make visualizers` draws the five the same before and after, within the same 2 of 255
- tests build a registry of 22 made-up Descriptors, which gives nine shortcuts and 22 ids, and no
  crash
- a test finds an id of its own, a thumbnail and at most eight Options for everything in the
  registry. Nebula may keep its ten
- `take-screenshots.sh` learns `--list`, which names every visualizer in the new file without
  starting the app
- the workshop's warm-up makes no texture and no buffer
- a test with a made-up visualizer counts its frames. Before an automatic switch it has drawn for
  five seconds, and one picked by hand comes in as soon as it is ready.

### 4. The Beat Clock

`SongListener`, `BeatClock`, the count, and the time of every block through `TapFeed`. The clock on
system audio is behind the flag, and on a microphone it isn't. A Debug overlay shows the grid, the
confidence, each Reading and lost refreshes. The canvas looks the same after this.

**Done when**

- on each of the three test songs both numbers of `score.py` are at least 95%. In `make test` the
  songs go through `TapFeed` in blocks of the tap's size, and the stored Readings answer for Music
  Understanding. `make visualizers` asks it anew and prints the score from now on
- tests give the clock Readings with jitter, at half and double time, and with a wrong one in
  between. The count never goes backward, and 340 ms lie between pulses, for Hits without a grid as
  well. Readings at 178 and 190 BPM count at half, whichever beat they begin with, and never start a
  new grid. Neither do Readings that go back and forth between full and half the tempo once the
  clock was sure
- a test plays the songs one after another in every order, each time with a Reading of the old song
  still under way. When the clock has started over, the count is on the new beats within two of
  them, and within four above 141 BPM
- the listener never holds more than 16 seconds of sound, and asks for nothing during silence
- with the flag off, a test plays a song through `TapFeed`, and the listener gets no sound and asks
  for nothing. The count then does what `followHits` does with the same song.

**Left for Jon:** playing ten songs, among them a live recording, one in 6/8 and one without drums,
writing down how each went, and watching the overlay for ten minutes, in which no refresh may be
lost to a Reading.

### 5. The frame

The uniforms, `VisualizerFrame`, the Palettes "Own" and "Cover", what Descriptors say, the five old
visualizers on the clock, and in `Shared.h` the helpers that
[the sketches use](09-synesthia-2/visualizers.md#porting-a-sketch). "Cover" takes its colors from
the covers that the Direct build already gets from Music. Spotify's come with package 9, in local
builds.

**Done when**

- both sides assert 304 bytes, and a test names the slot of every new float
- tests look at the floats that visualizers get. `beat` starts on a beat of the count. On a Hit it
  only does without a grid, and then at 1. It never starts twice within 340 ms and never grows until
  it starts again, also when a grid comes or goes. With `MADimFlashingLightsEnabled` it starts at a
  quarter. `kickHit` comes with every Hit
- in the waltz, `beatInBar` and `inBar` agree with the true bar lines
- tests show that `FrameComposer` hands on the four colors of a made-up cover, and puts in the
  visualizer's default Palette when there is none. When one cover follows another, all five change
  their colors, and so does the console in Bars
- a visualizer nobody has set up yet starts with the Palette its Descriptor names, and one with a
  stored Palette keeps it
- the five pass the flash check with their new pulses.

**Left for Jon:** looking at the five with music, next to 1.4.

### 6. In time with the ear

Both ways, the slider, and Snapshots that wait for the ear, as designed above.

**Done when**

- tests with an output that is 0.2 and 2 s behind find the pulse, the count and the Snapshot of one
  moment in the same frame. With no delay, the count is that of the moment when the frame is seen,
  and the Snapshot is the newest. The tests hand the app no sound before its time
- a test with a made-up device shows that frames follow what Core Audio reports and what the slider
  adds, and that every device gets its own slider back.

**Left for Jon:** trying it with Bluetooth headphones and over AirPlay.

### 7. The song

`DropEar`, `energy` and `build` for the first play, `SongMap`, the analysis of files, and the
position of `FileSource`.

**Done when**

- Swift and `first_play.py` call the same Drops in the test songs, at most 50 ms apart, and nowhere
  else. Tests with levels written down by hand cover the rules of `drop`, `energy` and `build`, and
  that a Drop on the bar line of a new Section doesn't begin another
- a new Track right after a Drop, with a Reading still under way, finds nothing of the old song in
  any of the values
- with a test song opened as a file, `toDrop` reaches 0 within 35 ms of every Drop, also on the
  second round of the loop and after a jump. A file that Music Understanding refuses runs on the
  Beat Clock
- a map whose beats are shifted by 200 ms is given up after two Readings.

**Left for Jon:** opening a familiar song as a file and watching a build.

### 8, 11 and 16. Visualizers

Work on the mini, because only its GPU times count. [visualizers.md](09-synesthia-2/visualizers.md)
has the specs, the traps in porting a sketch, and the
[list that says when one is done](09-synesthia-2/visualizers.md#when-one-is-done).

Night Drive goes first and alone. It brings `HDRFinish` and `MusicTextures` and proves the path, so
all the others need it. None of them needs another, and the waves are only the order I would do them
in.

### 9. Player Control

One consent per Player, Apple Events off the main thread, and behind the flag the access groups and
Spotify's covers. `MUSIC_APP_SOURCE` stays as it is, on in `Debug` and `Direct` and off in
`Release`.

- `NSAppleEventsUsageDescription`, the sentence macOS shows when it asks, only names Music today
  although the Direct build controls Spotify too. It has to name both.
- `build-appstore.sh` proves that `Release` sends no Apple Events by looking for the text of a
  script, and there won't be any. `check-build.sh` looks for something that `PlayerRemote` always
  uses instead, and shows on a Direct build that it finds it.

Closes #23, that a Player can be missing from the table of scripts without anybody noticing.

**Done when**

- `MediaPlayer.isScriptable` is the one place that says which Players a build may control.
  `check-build.sh` compares a built app with it. `Release` has nothing for Apple Events. `Direct`
  has the exception for exactly those Players and no access groups, and `Debug` the reverse. Both
  have the sentence
- a test builds every command for every Player that is scriptable, and fails when one is missing
- tests with a made-up Player that refuses, hangs, quits and comes back show no wait on the main
  thread, and the badge never gets stuck
- a test shows that the session for covers refuses every address but `i.scdn.co` and what else
  package 0 may have noted, over HTTPS, also when it is sent there by another, and that nothing goes
  out before a click on "Connect Spotify" or with the flag off
- an update keeps what people allowed. Tests cover a switch that was on with a Player that only
  starts an hour later, one that macOS doesn't allow, and a switch that was off.
  `take-screenshots.sh` passes the new setting in place of `-playerControlEnabled`
- the docs no longer say that Music and Spotify declare no access groups.

**Left for Jon:** connecting, refusing and disconnecting both Players in a local build and in a
Direct one, jumping around in a song and comparing the position in the log with the Player's, and
taking a screenshot with a cover from Spotify.

### 10. Naming songs

Shazam's catalog, as designed above. All of it is behind the flag.

**Done when**, with a made-up catalog in place of Shazam's,

- tests show that nothing is asked while the switch is off, a Player says that it is playing, system
  audio hears only the Players, the Source is a file or the Demo Track, or it is silent
- they show the three tries, the pause of three minutes after an answer, and that an answer for the
  song before never gets into the badge
- without a network the badge stays as it is, and nothing is tried more often
- `check-build.sh` finds that `Release` and `Direct` don't link ShazamKit, and that `Debug` does
- nothing about the song is written to disk.

**Left for Jon:** ticking ShazamKit for the App ID of local builds, and trying a song in a browser
and one from a loudspeaker.

### 12. Hearing only the Players

The choice between "Everything" and "Only Music and Spotify", as designed above.

**Done when**

- a test shows which tap each choice asks for, and that nothing writes a description back to one
- a test shows that a silent tap only counts as a missing permission while one of the two says that
  it is playing, whatever other apps do.

**Left for Jon:** listening to Spotify while another app makes noise, quitting it and starting it
again.

### 13. Song memory

Learning, recognizing and forgetting, with the length of a Track read from the notifications. All of
it is behind the flag.

**Done when**, with a made-up Player that feeds songs faster than they play,

- a playlist of the three test songs is known the second time around, and each map takes over at the
  right place
- nothing is learned before somebody said yes, with a file, the Demo Track or a microphone as the
  Source, while system audio is stopped or hears everything, or while no canvas can be seen
- a song that was skipped or paused is not learned, and neither is one during which both Players
  played
- up to three matches in a row on a wrong place change nothing on the canvas, and neither does a
  wrong song at a likely place. After a jump the map comes back only at the right place, after two
  lookups if the Player says where it is and after four if not, and the Beat Clock carries on until
  then
- the switch and the button to forget leave no file, no sound in memory and no analysis running
- the folder contains no sound and no names, and when it is full, the song not heard for longest
  goes
- `check-build.sh` finds nothing of `SongMemory` in `Release` and `Direct`. There "Never recorded,
  stored or sent" stays, and stays true. A local build says in its place what is kept.

**Left for Jon:** playing an album from Spotify twice.

### 14. The Director

Replaces `AutomaticSwitch.swift`. It also brings the two lists that the gallery is going to write,
the hidden visualizers and the favorites.

**Done when**

- a test runs an hour of songs past it, with maps and without, faster than they play. In that hour
  every Crossfade ends on a bar line and every Cut falls on one, no visualizer is replaced within 20
  seconds, and in the 20 seconds before a known Drop nothing switches but on a Drop
- a known Drop has its Cut whenever the visualizer had its 20 seconds and nothing stood in the way.
  One of the songs has two Drops 15 seconds apart, and the second stays with the visualizer that the
  first brought
- each rule under "What" only gives way when it has to
- an update keeps whether the Automatic Switch was on, and what it left out is hidden. 1.4 only
  wrote the switch down when somebody touched it. So the first launch of 2.0 decides, off for
  somebody who has seen the welcome sheet and has no setting and on for a new user, and writes that
  down. Tests cover both over two launches. Values from the command line, as `take-screenshots.sh`
  passes them, don't count
- `take-screenshots.sh` passes the argument that switches it off.

**Left for Jon:** letting it run for half an hour with real music.

### 15. Choosing

The gallery and the timeline.

**Done when** everything in both works from the keyboard and has a name for VoiceOver, the timeline
shows whatever has a map without a permission, a click on a dot takes a file and a made-up Player to
within 0.1 s of the Drop, and an app with one visualizer hidden and one marked still has both after
a restart.

**Left for Jon:** using it for a day.

### 17. Demo Track

Two minutes with a verse, a build, two Drops and a break, from `make_demo_loop.py` as before. It is
the first thing a new user and Apple's reviewer see. The map next to it is what the app's own
analysis makes of it, and the script only writes down what it should say.

**Done when** every beat, bar line and Drop in the map is within 5 ms of the time the script knows,
and `toDrop` is known on the very first launch.

**Left for Jon:** saying whether it is music.

### 18. Get ready

Written for the flag staying off, because that is how it is until Jon lifts it. This goes on a
second branch, `synesthia-2-release`, with a pull request against `synesthia-2`. `main` is what the
website is built from, so these words must not get there before the release does. It also has the
screenshots of all visualizers, if the Mac allows taking them.

It is everything the direct download needs: the website, README and release notes. These words are
in them and stop being true: "five visualizers", "universal", "macOS 15" and Screen Recording. With
the flag off, the texts say that the clock hears files and microphones, and promise nothing of the
kind for Spotify and Apple Music. The download page says macOS 27 and Apple silicon, because it
hands everybody the newest version.

**Done when** none of these words is left where it isn't about 1.4 or an older version, and every
sentence about sound, the network and Apple Events is true of the build that ships.
`make-appcast.sh` fails unless 1.4.0 (build 9) is still in the feed for macOS 15, which has been
tried on a made-up feed. "Lifting the flag" has moved to `docs/roadmap.md`. This plan, its folder
and the sketches are deleted.

**Left for Jon:** merging, the release itself, and lifting the flag.

## Lifting the flag

Not part of 2.0 unless Jon says so. For the direct download it takes

- the condition in `Direct`, and the entitlements that worked in local builds
- another look at the terms above, and at Apple's for ShazamKit, because now it is about other
  people's Macs
- the privacy page. It has to say that a song's sound stays in memory while it plays, that maps and
  fingerprints are kept, that Shazam gets a fingerprint and that covers come from Spotify's server
- "Show Spotify's covers" for people who have the buttons from 1.4 already and never clicked
  "Connect Spotify"
- both switches, "Remember songs" and "Ask Shazam for names", still off at first.

The App Store build needs more. It has no Player Control, no sentence for Apple Events and no
`network.client`. Apple wants consent before an app keeps a record of what somebody does (guideline
2.5.14), and can ask whether Spotify allows its covers to be shown (5.2.2). So a build goes to
TestFlight's review for external testers and then to App Review, held back from release, before
anything is announced. `docs/roadmap.md` wants a version without control in the store first. An
access group is the way Apple's documentation tells a sandboxed app to take, and one app with it is
in the store, but nobody has asked about ours.

## Risks

- **The clock is wrong for some music.** Three of eleven songs missed a limit, two of them by a lot,
  and none of the eleven was a released song. Pulses at half strength while it is unsure are the
  answer. Released songs are for Jon to try, and if they go badly, that becomes an issue.
- **What ships does less than what Jon sees.** Most people play from Spotify or Apple Music, and
  with the flag off they get no clock. Then the picture is
  [rarely on the beat](09-synesthia-2/measurements.md#without-the-clock), and "all on the beat"
  can't be said of 2.0. The visualizers have to be worth watching on Hits alone, which is why
  [their list](09-synesthia-2/visualizers.md#when-one-is-done) has Jon look at that too.
- **The flag leaks.** Then people get an app that does things its privacy page denies.
  `check-build.sh` runs on every pull request and in every release script.
- **Spotify or Apple objects** once the flag is lifted. The app would lose the clock on system audio
  and the memory, and be what it is with the flag off.
- **Slow Macs.** 3 ms on the M6 is a guess at what an M1 can take, and 5120 × 2880 costs 2.3 to 2.8
  times as much. Render Scale steps in where it is wrong. For six seconds around an automatic switch
  two visualizers draw at once, and the numbers from package 0 say whether a slow Mac can take that.
- **Music Understanding is new.** A macOS update can change its results. `make visualizers` scores
  the clock on new Readings, so that would show.
- **It is a lot.** Nineteen packages, three of which are seventeen visualizers. Each is of use
  without the ones after it, and the order puts the best ones first.

## Words

For CONTEXT.md, with the package that brings them.

- **Reading.** What Music Understanding says about the last 16 seconds.
- **Beat Clock.** Says where in the beat and the bar the music is, now and a few seconds ahead.
- **Count.** The beats so far, as visualizers get them. It follows the Beat Clock and never jumps.
- **Pulse.** What a beat sets off in a picture, or a Hit as long as nobody knows the beat. It comes
  at least 340 ms after the last one.
- **Song Map.** What the Beat Clock says for a whole song, with its Sections and Drops.
- **Section.** A part of a song, such as a verse. **Drop.** A bar line on which the bass comes back.
  **Build.** The way there.
- **Director.** Picks the next Visualizer and the moment for it. Replaces **Automatic Switch**.
- **Cut.** A switch without a Crossfade. The glossary lists "cut" as a word to avoid for Crossfade,
  which stays right, since it now means something else.
- **Local build.** What `make run` starts. The only one with `PLAYER_INTEGRATION`.
- **Permission** loses the sentence about macOS before 27.
