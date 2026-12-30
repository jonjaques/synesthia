# Progress

The state of [the run](../09-synesthia-2.md#the-run) that builds 2.0. Whoever works on it keeps this
true with every commit, so that the next session can go on from here.

**Now:** all packages are done, and with them all 22 visualizers. Package 18 is PR #93 on `synesthia-2-release`: the website,
the texts and the update feed's check. It also deletes the plan and this file. Both pull requests are ready for review.

On December 27, 2026, Jon wrote: "Keep in mind that you are smarter and better than those who
implemented 1.4 and its priors. Pay no mind to them, evolve the product as you see fit." So the five
visualizers of 1.4 get made new after Night Drive (row 8c), by the same nine points as the others, and
package 15 looks at everything around the canvas and not only at the gallery. What Jon decided in the
plan, the lines under "Done when" and people's stored settings stay.

| Package | What                                                 | State | Commit, numbers, notes |
| ------: | ---------------------------------------------------- | ----- | ---------------------- |
|       1 | The floor and the flag                               | done  | see below              |
|       2 | `make visualizers`                                   | done  | see below              |
|       3 | Room                                                 | done  | see below              |
|       4 | The Beat Clock                                       | done  | see below              |
|       5 | The frame                                            | done  | see below              |
|       6 | In time with the ear                                 | done  | see below              |
|       7 | The song                                             | done  | see below              |
|      8a | Night Drive                                          | done  | see below              |
|      8b | Event Horizon, Silk, Cymatics, Fireworks, Mycelium   | done  | see below              |
|      8c | Nebula, Spectrum Tunnel, Aurora, Bars, Holidays anew | done  | see below              |
|       9 | Player Control                                       | done  | see below              |
|      10 | Naming songs                                         | done  | see below              |
|      11 | Ink, Ferrofluid, Pulsar, Kaleido, Laser Show, Medusa | done  | see below              |
|      12 | Hearing only the Players                             | done  | see below              |
|      13 | Song memory                                          | done  | see below              |
|      14 | The Director                                         | done  | see below              |
|      15 | Choosing                                             | done  | see below              |
|      16 | Marbling, Murmuration, Cathedral, Lissajous, Rain    | done  | see below              |
|      17 | Demo Track                                           | done  | see below              |
|       0 | Probes                                               | done  | see below              |
|      18 | Get ready, on `synesthia-2-release`                  | done  | PR #93                 |

## What was built

### 0. Probes

`scripts/probes/` is an app with six pages and a README that says how to go through them in an hour.
What needs no person has run (`make probes ARGS=check`). The clock is right on all beats of the three
test songs there too, at most 5.1 ms from the truth. The rest is open until Jon has done it, and until
then the assumptions of the plan stand.

What the seventeen sketches cost on the M6 is 1.03 times the plan's table. If two visualizers are to
fit into a frame of 60 a second during a Crossfade, none may take more than about 8 ms.

### 1. The floor and the flag

macOS 27.0 and arm64 everywhere, ScreenCaptureKit and the paths for old GPUs gone, and
`PLAYER_INTEGRATION` in `Debug` alone. `scripts/check-build.sh` looks into a built app and has a table
to which packages 9, 10 and 13 add rows. The gate builds `Release` and `Direct` as they ship, which
closes #22, and expects the Debug app to be refused as `Direct`. Decision records 0004 and 0005 say
why. The gate took 25 s after a change then and 13 s when nothing had changed, against 14 s before. At the end of the run it takes eight to nine minutes on a busy Mac, and six of them are the tests.

### 2. `make visualizers`

The tool is in `scripts/visualizers/`, the songs are in `SynesthiaTests/Songs/` and what wrote them in
`scripts/songs/`. `make visualizers ARGS=--help` explains it. It takes every Swift file in
`Synesthia/Visualizers` except the two that need the running app, so a new visualizer needs no line
there. Every run gets a folder in `build/visualizers/runs`, of about 55 MB per visualizer.

The five of 1.4, by Hits as they are now, on the M6 with macOS 27.2.1 (run 2026-12-27-015849):

| Visualizer      | GPU ms at 2880 × 1800 / 5120 × 2880 | Memory | Beat share | Off the beat | Flashing / in 480 × 480 | Without bass / middle / treble |
| --------------- | ----------------------------------: | -----: | ---------: | -----------: | ----------------------: | -----------------------------: |
| Nebula          |                         0.13 / 0.30 |  46 MB |   **0.29** |        21 ms |       **30%** / **44%** |            8.1 / 6.8 / **2.8** |
| Spectrum Tunnel |                         0.13 / 0.25 |  53 MB |       0.56 |        21 ms |       **91%** / **95%** |           17.3 / 9.0 / **0.9** |
| Aurora          |                         0.09 / 0.23 |  45 MB |   **0.32** |        29 ms |       **84%** / **84%** |           10.5 / 6.7 / **0.6** |
| Bars            |                         0.12 / 0.33 |  65 MB |       0.51 |        28 ms |                 5% / 6% |             33.6 / 51.5 / 30.7 |
| Holidays        |                         0.13 / 0.35 |  81 MB |   **0.18** |   **147 ms** |                5% / 13% |           8.9 / 12.4 / **1.9** |

Bold misses a limit for the new ones. For these five only the flashing is a condition, in package 5.
So three of the visualizers people have today flash more than they should.

The five took 192 s in that run, within the ten minutes that the plan gives them. Since then every Palette, every
slider and whole evenings are looked at too. A whole run takes a quarter of an hour to twenty minutes for one visualizer now, so
that line of the plan no longer holds.

Since December 29 it also plays all three songs from beginning to end, twice in a row on the same stage (`--only
evening`), because a passage always begins in the same place of a visualizer's world. All 22 have been through it. Of
the 48 runs of the first eighteen (two for each, and three more for each of the four that deal their beginnings), 46
were at 25% at most. Rain had 32% where its second round drives past a neon sign during a roll, and Event Horizon 30%
where the bass comes back in a wide window. They have 8 and 17% now, and Night Drive, which was at 25, has 14. Of the
last four, Aurora has 17%, Spectrum Tunnel 16, Holidays 11 and Nebula 8.

### 3. Room

`Shaders.metal` is gone. `Shared.h`, `Shared.metal`, a `.metal` per visualizer and
`VisualizerRegistry.swift` took its place. All 146 pictures of the five are the same to the last bit.
A Descriptor's `make` returns `VisualizerPipelines`, and their `prepare` the visualizer. `Lineup` knows
who is on the canvas, who leaves and who comes next, and has the next one draw along for 5 to 6 s
before an automatic switch.

Two visualizers in one frame cost 0.77 ms at 2880 × 1800 on the M6 and three passes in a Crossfade
1.85 ms, as the median over the five. Nobody has watched a switch on a display since, because the
screen was locked.

### 4. The Beat Clock

Every Source hands its sound and its host time to a `SoundIntake`, which passes it to the Analyzer and,
where the app may listen, to `SongListener`. That keeps the last 16 seconds and has Music Understanding
read them in the background. `BeatClock` makes one steady grid of the Readings, `BeatCount` a count that
never jumps, and the frame loop asks `SongClock` once per frame. The canvas looks as before. Debug > Show
Beat Clock puts an overlay on it, and `make score-clock` says how good the app's own clock is.

| Song          | Runs after |                    At | Announced and right | Found after 10 s |
| ------------- | ---------: | --------------------: | ------------------: | ---------------: |
| House         |      6.7 s |             128.0 BPM |              100.0% |           100.0% |
| Drum and bass |      7.7 s | 89.0 BPM, half of 178 |              100.0% |           100.0% |
| Waltz         |      5.7 s |             140.0 BPM |              100.0% |           100.0% |

A Reading takes 0.12 to 0.31 s on a quiet M6 and `SongClock.advance` at most 0.34 ms in Debug. The clock
hasn't been watched on a display, and it hasn't heard real songs.

### 5. The frame

`VizUniforms` has 80 floats, 320 bytes. `beat`, `beatHit` and `beatCount` are the Pulse, `kick` and
`kickHit` the bass drum, and the song's values come from the same `SongMoment`. A visualizer gets one
`VisualizerFrame`. The Palettes Own and Cover are in, and `CoverColors` takes four colors from a cover.
Descriptors name a default Palette, swatches, energy and brightness. `Shared.h` has the helpers of the
sketches, and `docs/visualizers.md` says how to use them.

Nebula, Spectrum Tunnel and Aurora flashed far over the limit in 1.4, and with some sliders at their ends
four of the five did, by up to 100%. They were changed so that only the Pulse lights large areas, and
whatever else is large goes through an `Afterglow`. `make visualizers` draws with the app's own composer
now, and plays the songs through the app's own Beat Clock and `SongFollower`. It looks at every Palette, and at
every slider in the visualizer's own Palette and in Mono, also in Builds with a Song Map and by the Hits, and
lets the app have run for up to 50 minutes. The worst share of any 10° (limit 25%), at 480 × 480, is in this
table. These are the numbers of December 27. Since then the five were made anew (8c) and Night Drive has changed. The
numbers of the new ones are in the table under package 8.

|                 | 1.4 | its own Palette | other Palettes | a slider at its end | macOS's detector |
| --------------- | --: | --------------: | -------------: | ------------------: | ---------------: |
| Nebula          | 44% |             13% |            22% |                 22% |                5 |
| Spectrum Tunnel | 95% |             13% |            16% |                 20% |                2 |
| Aurora          | 84% |             13% |            14% |                 19% |                1 |
| Bars            |  6% |             11% |            14% |                 22% |                0 |
| Holidays        | 13% |             17% |            17% |                 23% |                0 |
| Night Drive     |     |             17% |            20% |                 18% |                1 |

**Red has two definitions**, and either is enough ([Red close to
black](measurements.md#red-close-to-black)). By the second one, four of the five failed. `MildRed.h` takes the
purity out of a red. Every visualizer goes through it now: 20 with `HDRFinish`, and Ink and Marbling by themselves. Holidays
has it at less than half its strength.
Builds with a map found five more failures, Builds by the Hits three and sliders in Mono nine, all of them changed
in the visualizer. Holidays was the closest to the limit. With its fire in blue and silver it got exactly 25% after
the Drop of the house in a song with a map, and that passage the tool only plays without one.

**The last whole run** was on December 29 with commit c9c915e, and later ones for the fifteen visualizers that were
repaired after it (Night Drive, Event Horizon, Bars, Lissajous, Kaleido, Medusa, Spectrum Tunnel, Nebula, Silk,
Mycelium, Ink, Cathedral, Fireworks, Ferrofluid and Marbling). In Aurora, Holidays, Laser Show, Rain and Murmuration one
line changed, the question whether a Drop comes, and they were only asked again where the clock takes over. Eleven were
counted once more on December 30, after the repairs at the end of this part: Spectrum Tunnel, Cathedral, Medusa, Event
Horizon, Kaleido, Nebula, Fireworks, Bars, Ferrofluid, Lissajous and Marbling. GPU time and memory were measured one
visualizer after another with nothing else running. Beat, flashing, bands and brightness are counted in the pixels and
don't depend on how busy the Mac is, so up to eight of those ran at a time, with a copy of the tool that doesn't take
turns. macOS's detector is only right while nothing else uses the GPU. That came out in this run, and it means that its
answers from busy days before were worth nothing in either direction. So all that it is asked in a whole run was asked
again on a quiet Mac, for all 22, and every slider at a quarter, half and three quarters of the way to each of its ends
as well: some 29,000 passages, and 3,360 more where the clock takes over. It found six that had passed before, all of
them in the moment of a Drop or, by the Hits, of a new Section or of the bass that comes back. They are repaired:

| macOS's detector, of 100 (limit 10) |                                                                        Before |       Now |
| ----------------------------------- | ----------------------------------------------------------------------------: | --------: |
| Event Horizon                       |                                          18 with Disk Size at 0.5, 43 in Mono |   2 and 4 |
| Lissajous                           |                14 by the Hits, 41 in Mono, 47 there with the Option Grid at 0 | at most 6 |
| Bars                                |                               26 with Sensitivity at 0.4, 8 at its end of 0.2 | at most 6 |
| Kaleido                             |   24 with Sensitivity at 0.2 in Mono and 21 with four folds, both by the Hits | at most 8 |
| Spectrum Tunnel                     |                                 15 with Speed at 0.4, and nothing at its ends | at most 8 |
| Medusa                              | 46 with Sensitivity at 0.4 in a song with a map, and nothing at 0.35 and 0.45 | at most 4 |

Our own counts found one more place between the ends, in Spectrum Tunnel: with Twist at 0.25, 41% of a 10° field flashed
on the first Drop of the drum and bass. With Twist there it is 6% at most now. And Drops that come without a Build,
which no test song has, are played now. Six visualizers flashed with those and don't any more: Lissajous (43 of 100 from
macOS's detector) and Kaleido (25), and by our own counts Spectrum Tunnel (34% of a 10° field), Nebula with its
brightest beginning (34%), Night Drive (30%) and Silk (41 to 95%). A review of those repairs then found that four bars
without bass already count as a Build on a first play, which gets no further than 0.24 to 0.33 in them at 160 to 100
beats a minute. No test song has one of those either. Five flashed there: Silk (70% with Spin at 2), Kaleido (44 of 100
from macOS's detector), Spectrum Tunnel (33% with circles), Mycelium (28% with Sensitivity at 3) and Ink (27% with Flow
at 1.4), and Night Drive was exactly at the limit. All of them are repaired, and `make visualizers` plays such Builds as
well.

The whole evening of the last run found one more. Where the Beat Clock found the beat within a second after the bass had
come back, Spectrum Tunnel rushed on to the next ring, and 55% of a 10° field flashed in the house and 44% in the waltz.
It waits for the nearest ring now. All 22 were then counted where the clock takes over, from eight starts in each of the
four songs, in their own colors and in Mono. It is 14.1% of a field at most, and 25.0% in Silk, right after a Drop. From
100 starts a tenth of a second apart, in their own colors, it is 17.2% at most.

Reviews of that repair found more about the same seconds. Six visualizers (Cathedral, Medusa, Event Horizon, Spectrum
Tunnel, Nebula and Fireworks) told loud from quiet by whether there was a beat, and Bars had one threshold for both. So
a loud song began as a quiet one, in Nebula and Bars only the second and later ones, and with a microphone music without
a beat stayed that way. `listens` in `VizUniforms` says now whether anybody listens. And where the clock finds the beat
right after a Rise, it can hear the same Drop once more, some beats late, and whoever takes a Rise for a Drop burst
twice. Those ask `isDrop(after:)` now, Marbling asks `hadRise` itself, and Lissajous, which has `Comeback` in place of a
Rise, goes by the time since its last burst. In Ferrofluid, Kaleido, Lissajous, Marbling, Bars, Medusa and Nebula the
Section of that Drop also brought another scene after the one that the Rise had brought, and it doesn't any more
(`isDropOfRise(after:)`). One thing stays as it
is: if the clock loses the beat in a long break, `build` lets go until it is found again. Python's reference does the
same, because without a beat there are no bars to count.

The numbers of all 22 are in [the table further down](#8b-11-and-16-the-other-new-visualizers).

**One line of the plan is met only in what visualizers get.** By it a Pulse starts on a Hit only without a grid.
When the app gets a grid, the Count takes up to a beat and a third to its first beat there, and until then the Hits
go on setting off the Pulses, at full strength. `clockConfidence` stays at 0 for as long, so for a visualizer there is no
grid yet (`SongMoment.isOnTheBeat`). The plan has its tests look at these floats, and in them the line holds. For that
another one doesn't hold to the letter: the table of the new floats has `clockConfidence` at 0 only while nobody knows the
beat.

- **No Hits as soon as there is a grid** was tried as well. It takes the Pulse from the first kick of a song that begins
  with one and has its map from the start. In the Demo Track the first one then comes after 0.48 s, or, with the Count
  somewhere else, after 0.05 to 0.40 s and up to 159 ms off the beat. The three test songs begin with 0.4 s of
  silence, and from their start on they have the same Pulses with both rules. A map that comes in the middle of a song
  would do better without the Hits. Of 1,500 places in each song it changes something at 412 to 795, and there the first
  Pulse would be 59 to 73 ms off the beat and not 90 to 121, as the median per song. But it would come up to 1.3 beats
  of the Count later.
- **`clockConfidence` above 0 from the first frame of a grid** was how it was until December 29. Then a visualizer
  that asks it took the kick for a beat. In 960 starts all over the four songs, 238 kicks came in that time. Night
  Drive lit a row for none of them, because `beatStrength` is still 0, and Pulsar's waves began with 19 to 32% of
  their light on average, because `beatPhase` isn't their age. Now every one has its row and a whole wave.
- When the clock loses its grid, the next Hit sets off a Pulse at once. Until December 29 that took until the beat was
  over that had just begun.

In the waltz `beatInBar` and `inBar` are right on every beat from 13 s on. Before that the Beat Clock still votes on
how long a bar is, with four beats at first and then six, and the last wrong beat is at 12.4 s. The test looks from
14 s on.

### 6. In time with the ear

Every frame is about one moment: now, plus the way to the glass, minus the way to the ear. The Count, the
Pulses, the Song Map, `energy`, Drops and the Snapshot all go by it, and `CanvasTime` joins both ways for
the frame loop and for the tests. The display itself says when it showed a frame. What the sound takes
comes from the output device, and Settings has a Picture Delay that every device keeps. The Analyzer and
the listener remember three seconds, which is enough for AirPlay, and the moment never goes back.

Files play in `FileDeck` now, on a queue of its own. It replaces an engine that has died, as when the
output changes, and hands on 512 samples at a time instead of 100 ms. Nothing asks Core Audio on the main
thread any more, so a Core Audio that stands still costs the sound and not the app.

With an output that is 0.2 or 2 s behind, count and Pulse are right to 1e-6 s in every frame, and the
Snapshot to one pass of the Analyzer. A Hit comes 14 to 16 ms after a kick at 48 kHz and in music after 23
to 27 ms, and a Snapshot counts as being about the middle of its window to make up for that. A pass takes
5.0 µs. None of it has run on real speakers, a real microphone or a display that is awake. That needs Jon.

### 7. The song

`first_play.py` is in Swift (`Levels`, `DropEar`, `Energy`, `FirstPlay`), and `SongFollower` makes one
`SongMoment` per frame out of the Beat Clock or a Song Map: energy, Build, Drops, Sections and who plays.
A file that is opened gets its `SongMap` in the background from `SongMapper`, and `FileSource` says with
every block of sound where in the file it is, over loops, jumps and pauses. `make song-map ARGS=<file>`
prints what the app makes of a file.

| Song          | First Play hears its Drops at |      Late by |
| ------------- | ----------------------------: | -----------: |
| House         |             37.90 and 75.40 s | 65 and 66 ms |
| Drum and bass |             32.76 and 75.91 s | 69 and 76 ms |
| Waltz         |                       56.97 s |        61 ms |

With a map `toDrop` is 0 within 2 ms of the Drop. A map takes 0.4 to 1.3 s for songs of one to two minutes,
and up to 580 MB of memory for 15 minutes. On 156 pieces that come with iMovie and Slideshows, a map was
trusted 95.3% of the time. The position in a file has only been tried on an engine that plays into memory.

### 8a. Night Drive

A synthwave road that moves one grid row per beat, with everything from its entry in the plan, and a gate
of light that stands at the end of a Build and is driven through on the Drop. It brought what the others
stand on: `HDRFinish`, `MusicTextures` (`frame.music`), `Spring`, targets with depth and several samples per
pixel, and in `Shared.h` the helpers for the past of the sound. "Several passes, light and the past" in
[visualizers.md](../../visualizers.md) is the recipe.

| Runs of December 27 and 29, on the M6           |                   Measured |      Limit |
| ----------------------------------------------- | -------------------------: | ---------: |
| GPU time at 2880 × 1800 and 5120 × 2880         |           1.35 and 3.69 ms |            |
| Memory                                          |                      98 MB |            |
| Share of the movement that goes with the beat   |         0.82, 0 ms from it |            |
| Flashing at 1920 × 1200 and at 480 × 480        |                 14 and 22% |        25% |
| Flashing in other Palettes and with its sliders |                 23 and 25% |        25% |
| What changes without bass, middle and treble    |           4.9, 4.1 and 4.3 | at least 3 |
| Ten minutes later, and at 30 and 120 fps        | 0.96 ×, and 0.99 to 1.00 × |            |

The glow and the film curve take about 0.5 ms and 48 MB of that, and the textures 150 KB. In a song with a map it
flashed on 33% at Speed 3, right after a Drop, and that is changed. The flashing here is that of the last whole run, as
in the next table, with both definitions of red, with a map, by the Hits and after a short Build or none. macOS's
detector gives 5 of 100 in a very wide window and 1 at most everywhere else. Nobody has seen it move on a display yet.

### 8b, 11 and 16. The other new visualizers

Each was reviewed from three sides (the picture in motion, the contract, the code), mended, and looked at once
more. What it does with the music is in [visualizers.md](../../visualizers.md), and what was decided for it
is there too. The numbers are those of the last whole run, on December 29 and 30.

| Visualizer      | GPU at 2880 × 1800 and 5120 × 2880 | Memory | Beat, worst passage | Flashing: large, small, Palettes, sliders, evening | macOS's detector | Bass, middle, treble |
| --------------- | ---------------------------------- | ------ | ------------------- | -------------------------------------------------- | ---------------- | -------------------- |
| Limits          | 3 ms at the first                  | 250 MB | 0.40, 50 ms         | 25% each                                           | 10 of 100        | 3% each              |
| Night Drive     | 1.35 and 3.69 ms                   | 98 MB  | 0.82, 0 ms          | 14.1, 21.9, 23.4, 25.0 and 14.1%                   | 5.4              | 4.9, 4.1 and 4.3%    |
| Ink             | 0.69 and 1.37 ms                   | 142 MB | 0.71, 14 ms         | 3.1, 3.1, 9.4, 12.5 and 18.8%                      | 0.0              | 7.4, 4.7 and 5.1%    |
| Mycelium        | 2.28 and 4.43 ms                   | 154 MB | 0.86, 20 ms         | 10.9, 20.3, 23.4, 21.9 and 17.2%                   | 6.6              | 16.2, 13.4 and 13.8% |
| Fireworks       | 1.36 and 3.39 ms                   | 121 MB | 0.70, 14 ms         | 0.0, 2.0, 4.0, 10.0 and 2.0%                       | 3.5              | 6.6, 5.2 and 4.2%    |
| Event Horizon   | 2.22 and 6.05 ms                   | 112 MB | 0.66, 14 ms         | 15.6, 4.7, 7.8, 18.8 and 17.2%                     | 4.0              | 10.7, 7.4 and 4.0%   |
| Cymatics        | 2.74 and 6.02 ms                   | 127 MB | 0.68, 0 ms          | 15.6, 10.9, 10.9, 18.8 and 20.3%                   | 0.0              | 4.6, 6.0 and 4.3%    |
| Pulsar          | 0.77 and 1.85 ms                   | 95 MB  | 0.83, 14 ms         | 4.0, 10.9, 10.9, 15.6 and 7.8%                     | 4.0              | 3.9, 5.5 and 4.8%    |
| Lissajous       | 1.09 and 2.92 ms                   | 105 MB | 0.78, 0 ms          | 4.7, 7.8, 10.9, 10.9 and 10.9%                     | 5.1              | 7.7, 10.5 and 7.6%   |
| Silk            | 2.72 and 5.81 ms                   | 118 MB | 0.46, 14 ms         | 7.8, 9.4, 25.0, 20.3 and 15.6%                     | 6.2              | 7.5, 4.5 and 4.3%    |
| Laser Show      | 2.31 and 6.14 ms                   | 99 MB  | 0.65, 0 ms          | 3.1, 7.8, 14.1, 15.6 and 9.4%                      | 9.0              | 6.6, 4.4 and 5.1%    |
| Ferrofluid      | 2.44 and 6.52 ms                   | 115 MB | 0.77, 0 ms          | 10.9, 12.5, 15.6, 21.9 and 9.4%                    | 3.3              | 6.6, 12.4 and 8.9%   |
| Medusa          | 2.15 and 4.16 ms                   | 114 MB | 0.53, 28 ms         | 7.8, 6.2, 6.2, 7.8 and 6.2%                        | 4.0              | 17.3, 7.4 and 4.7%   |
| Marbling        | 1.02 and 2.11 ms                   | 134 MB | 0.73, 20 ms         | 10.9, 12.0, 14.1, 18.0 and 15.6%                   | 0.0              | 17.2, 20.6 and 20.9% |
| Rain            | 1.79 and 4.80 ms                   | 148 MB | 0.69, 14 ms         | 6.2, 10.0, 10.9, 18.8 and 9.4%                     | 3.4              | 9.2, 13.9 and 8.2%   |
| Murmuration     | 2.36 and 4.05 ms                   | 122 MB | 0.69, 0 ms          | 3.1, 3.1, 6.2, 15.6 and 3.1%                       | 0.0              | 4.8, 6.7 and 5.0%    |
| Kaleido         | 1.79 and 3.60 ms                   | 139 MB | 0.67, 14 ms         | 6.2, 17.2, 17.2, 21.9 and 15.6%                    | 7.5              | 8.2, 4.0 and 4.2%    |
| Bars            | 1.77 and 5.06 ms                   | 155 MB | 0.61, 0 ms          | 7.8, 7.8, 9.4, 15.6 and 10.9%                      | 5.8              | 15.8, 30.5 and 16.6% |
| Cathedral       | 2.55 and 5.42 ms                   | 121 MB | 0.75, 14 ms         | 1.6, 6.2, 12.5, 12.5 and 6.2%                      | 5.9              | 6.6, 6.8 and 6.0%    |
| Aurora          | 1.97 and 4.17 ms                   | 244 MB | 0.67, 29 ms         | 4.7, 15.6, 15.6, 21.9 and 17.2%                    | 0.5              | 13.3, 5.0 and 5.7%   |
| Holidays        | 2.94 and 5.49 ms                   | 246 MB | 0.52, 0 ms          | 6.2, 14.1, 17.2, 17.2 and 10.9%                    | 0.0              | 7.0, 9.2 and 7.0%    |
| Nebula          | 1.93 and 3.20 ms                   | 249 MB | 0.63, 21 ms         | 6.2, 20.3, 21.9, 25.0 and 7.8%                     | 2.2              | 6.8, 5.5 and 7.6%    |
| Spectrum Tunnel | 2.09 and 5.51 ms                   | 94 MB  | 0.85, 28 ms         | 6.2, 9.4, 20.3, 25.0 and 15.6%                     | 6.8              | 4.1, 4.2 and 4.1%    |

**Ink** is watercolor on wet paper, on simulated water, and the first bright picture in the app. On a
Drop it throws a flower of paint. In drum and bass a beat still moves less than half as much of the page as in
the house.

**Mycelium** is three colonies of threads that nobody draws: up to 490,000 tips follow what others have left
behind. A Build draws them into a knot, and a Drop throws them to the edges. How much it flashes depends on
where the threads are, so the app deals one of sixteen beginnings, and each of those was measured.

**Fireworks** launches its rockets a second before the beat that they open on, so what a shell will be is settled
before anybody knows what the music is like by then. A Build leaves up to sixteen of them hanging over the city in
one of four formations, and a Drop opens them all. Coming out of the dark they swell and don't burst, because
macOS's detector took sixteen white bursts for a flash.

**Event Horizon** is a black hole whose light is bent the way it really is, by a table of 1,024 rays that the GPU
makes again in every frame. Every beat sends a ring out through the disk. It also hears a Drop when nobody runs
a clock: where the bass comes back after a quieter stretch, the camera falls toward the hole. Tilt at 2 and Speed at
3 together are at 25.0% after the house's Drop, so just on the limit. The last whole run found that a small
disk came on all at once with a Drop. It is held back around one now.

**Cymatics** is sand on a metal plate that rings. A figure is a sum of standing waves, every bar brings another one,
and some 210,000 grains get up and go there. In a Build the figures climb to more and more folds, and a Drop
blows the sand into one of three that nothing else has. On a first play the long parts without bass have a beat
share of 0.37 to 0.55, which the tool doesn't look at.

**Pulsar** is the plot of the pulsar CP 1919 from a record sleeve, drawn by the music. The lines stand still, and every
beat pulls the music back through them by four of them. The first beat of a bar keeps its color to the last
line. Bright stripes side by side can bother people too, and `make visualizers` doesn't measure that, so it was measured
apart: 7 to 13% of the picture as a rule and 26% at most, where 40% is the limit. By the Hits it hardly shows the beat in the
loudest parts (a share of 0.07 at worst).

**Lissajous** is an old oscilloscope, and the reason why the app hears stereo now: both channels go through every Source up
to `AudioSnapshot.stereo` and `frame.music.stereo`, and a fourth test song has an instrument in every place between
left and right. Left against right by themselves are a scribble in nearly all music, so a beam draws the two
strongest notes of its third against each other, as the closest of ten simple intervals. In `make visualizers` it
is measured with the three other songs, whose channels are nearly the same.

**Silk** is a sheet of threads that goes through the map of an attractor two to four times. Its light is worked out from how
far the sheet is stretched at every point and not collected from points, so there is no noise in it. A Build
wrings it into a rope, another one each time, and the Drop lets go of it. After ten minutes it is at 0.91 of its brightness,
where 0.90 is the limit. That is no drift: every round shows other figures.

**Laser Show** has somebody at the desk: seven cues, one for each bar, and every laser one step further on every beat. A
Section has cues, colors and a clip on the LED wall of its own. A Build closes the beams to a few narrow bundles, and a
Drop opens all of them at once. It dances the most of all, so it follows the Hits as well as it can (0.18 at worst outside
of the Builds, and 0.06 in one). Its builder also found that `Rise`, which hears a Drop where nobody knows of one, could
go off by itself early in a song. With what Ferrofluid's builder found out it now hears every Drop of the three test
songs. Rain's found that with Reduce Motion nobody ever heard one, because the bass is smoothed then. So each visualizer
no longer has a `Rise` of its own: the canvas has one, takes the Analyzer's bass, and says so in `riseHit`.

**Ferrofluid** is a black liquid, so all one sees of it is what it mirrors: two colored lamps, a cloth above, and a wall
behind the camera that gives the spikes a body. There is no texture of heights. Every point works out how high the three
spikes around it are, so the mirror has no texels. A Build gathers the liquid into one of three figures, and the Drop
sends all spikes up in a wave of light. In very wide windows macOS's detector said 0 in most runs of the same pictures
and 16 in another, and the pictures were changed until it said 0 every time. The Mac was busy then, so all of it was
asked again on a quiet one, and it is at most 3 there.

**Medusa** has glass jellyfish, and nothing that hangs from them is simulated: every point of a tentacle is where the
edge of the bell was a moment ago. On every beat some of them take a stroke. A Build puts out the light from above, and
on the Drop all of them take one stroke together, the light comes down through the water and sixty small ones rise. What
could flash here is edges and not light. The tightest passage has the camera below them in the waltz: 14.1% on December
28, in a view that `make visualizers` never gets to see there.

**Marbling** is marbled paper while it is being made. Nothing moves paint around: the app keeps a list of every drop and comb,
and every pixel goes back through it, so an edge is as sharp after ten combs as before the first. In a Build paint piles up
in fine rings, and on the Drop one stroke goes through the whole page. Which paint falls where decides how much it flashes,
so the app deals one of twelve beginnings, and each of those was looked at and measured: 3.9% on average and 23.4% at worst.

**Rain** is a street at night behind a wet window. The eye is on the glass, so everything out there is a disk of light, and
every drop on the pane shows the whole street upside down. A beat runs down the street from lamp to lamp. In a Build the
glass mists up, and on the Drop a gust blows the water off and the street is in focus for six beats: shops with people at
their tables, neon signs, cars at a crossing. Another Section is another hour and another chair, and every evening another
one of five streets.

**Murmuration** is an evening in winter over a pond, and 130,000 starlings in front of it. Every one of them flies by itself, with
whoever is around it, and what a grid of the air says about that is all it knows. A beat is a surge and a wave that runs
through them. A Build winds them up into a turning coil with the sky in its eye, and the Drop splits it in two, with a falcon
in the gap. No visit begins like the one before it.

**Kaleido** is a mandala made of video feedback. Every frame is the last one, a little larger, with the light of six wavy figures
in it, and a beat makes one ring of petals. The picture is kept as angle by logarithm of the distance, so growing is a move
along its rows and it stays sharp for as long as it is seen. A Build draws all of it together, a Drop throws it apart into
another look and turns the way around for four bars. There are thirty looks before one comes back.

**Cathedral** is a flight down a Gothic nave that never ends, built of triangles: piers, ribs, a vault and three rows of tall
windows, bass in the aisles, the middle in the gallery and treble under the vault. Their light falls in shafts through dusty
air. Every beat sends a ring of light from arch to arch, a Build puts out the windows and folds up the vault, and a Drop throws
the camera ahead. Where in the church one is decides whether it flashes, up to 48% of a wide window before that was found, so it was measured from
six places, in all six poses and three shapes of window: 1,296 cases, 14.1% at the most.

### 8c. The five of 1.4, anew

None of them has code or a picture from before, only its name, its id and the settings that people have stored.
Their numbers are in the table above.

**Bars** is a hi-fi spectrum analyzer on a desk at night. It is the one that people read as an instrument, so a column shows
its bands exactly, and the hertz below it are right: a test plays tones to check them. Two needles show left and right, a
scope shows the stereo picture, four lamps count the bar, and a row of lamps fills in a Build. Every Section brings another
display or other colors, and a Drop another display at once. Columns, LED Segments, Peak Hold and Show Desk Panel keep their
stored values. Glow, Desk, Channels and Meters are gone, and Display and Finish are new.
While it was built it turned out that the 64 bands aren't as far apart as everything said: up to about 800 Hz each is one bin
of the FFT. The docs say so now, and nothing about the bands has changed.

**Aurora** is a winter night at a lake: mountains in the snow, firs, the Milky Way, and up to eight curtains of light over
it, mirrored in water or ice. A beat runs along the curtains and never lights the sky up as a whole. A Build draws them
together into one quiet arc while the stars come out, and a Drop breaks out of its middle and becomes a storm. Every Section
is another of four places, through a bank of mist. Rays cost nothing by the pixel, because the curtains are drawn as spots
into a map in which every ray is a column. How much a storm flashes depends on where every fold is at that moment, so 112 of
them were measured: 16% at the most and 4% in the mean. Curtains, Height and Stars keep their stored values.

**Holidays** is a living room on Christmas Eve, dark but for a stone fireplace. The room is painted once as shares of each of
its lights, so every flicker of the fire and every bulb in the garland lights the stones, the stockings and the tree. The fire
is a simulation of burning gas: bass glows in its embers, the middle feeds the flames from left to right, and treble throws
sparks. The beat passes the light in the garland on. A Build burns the fire down, and on the Drop a log breaks. A fire never
burns twice alike, and about 3 of the points in the last column are that and not the music. Flame Color, Flame Height, Sparks
and Decorations keep their stored values. Flicker and Firelight are gone, and Snow is new.

**Nebula** is a cloud of gas and dust with young stars in it, as the great telescopes show them, and a camera that
wanders through. It is a volume: the dust is looked for along each ray, and the gas is added up on a grid. On a beat the
gas around the star glows up, and its light runs out through the cloud, so the edges of the dust flare one after the
other. A Build pulls all of it together into a dark lump with red light in its cracks, and a Drop is a star that is born
there, with the next of six parts of the cloud behind its front. The app begins with any of the six. `make visualizers`
begins with the pillars, and the numbers in the table are theirs, but for the flashing in small windows, in other
Palettes and with the sliders. Those are the worst of all six parts, and that is the veil after a Drop without a Build.
The pillars have 12.5, 12.5 and 17.2% there. The worst beat of all six was 0.47 when that was last measured. Seven of
the ten Options are gone, Stars is new, and Density, Glow and Swirl keep their stored values. It uses 249 of its 250 MB,
so nothing more fits in.

**Spectrum Tunnel** is the app's icon, alive and without an end: a flight through rings of thick glass, one for every beat. Each
ring keeps the loudest bass, middle and treble of the beat it set out on, so a loud kick is a fat ring that comes up the tunnel.
A Build winds the tunnel up until one looks into a drill, on a Drop a whole bar of rings rushes past, and another Section has
another outline and other colors. Fog is gone and Shape is new. The other five Options keep their stored values.

### 9. Player Control

Each Player is connected by itself, and nothing about it runs on the main thread. `PlayerDialect` has
the codes, `PlayerChannel` the queues and limits, `PlayerRemote` the consent, buttons, position and
covers. `SpotifyCovers.swift` is the first file that stands in `#if PLAYER_INTEGRATION`. `check-build.sh`
reads the table of Players and compares a built app with it. Closes #23.

No real Player has got an event from it. Music's codes were checked against its own dictionary,
Spotify's come from published copies, and that `AESendMessage` keeps its timeout is Apple's word.

### 10. Naming songs

Settings > Other Music > Ask Shazam for Names, in local builds only and off at first. `NameSearch` in
`SongNames.swift` decides when to ask, and `ShazamCatalog.swift` is the only file that imports ShazamKit.
The signature is made of the last twelve seconds, which is what the catalog takes at most, and has 2.4 KB.
A made-up catalog stands in for Shazam's in 37 tests. Nothing has been sent to Apple, so no real song has
been named yet.

### 12. Hearing only the Players

"Listen To" in the source menu, with "Everything" and "Only Music and Spotify". `SystemAudioScope`
says which tap each one asks for, and `TapWatch` what it means when a tap is silent. Nobody has heard
it or seen the menu yet, because that takes a tap and with it Jon's consent.

### 13. Song memory

Settings > Songs > Remember Songs, in local builds only and off at first. After the first Track that was
played whole the badge offers it once. `Synesthia/Memory/` has all of it. `PlayersWord` works out whether
one Player alone has played all of a Track, `TrackRecorder` keeps its sound in memory, `SongLearner` makes a
Song Map and a signature, `SongStore` keeps a file per song under a random name, and `SongRecognizer`
decides from a lookup every six seconds. `SongMemory` runs it. Decision record 0007 says what is kept.

A playlist of the three test songs is known the second time around, also with the real Music Understanding
and ShazamKit. Among 163 other pieces, played 253 times:

|                                | after 12 s | 18 s | 24 s | 30 s | never |
| ------------------------------ | ---------: | ---: | ---: | ---: | ----: |
| known, with the Player's word  |        197 |   17 |   24 |    2 |    13 |
| by the plan's rule of two only |        219 |    7 |   13 |    2 |    12 |

Two lookups in a row were never another song (0 of 2,034), and 21 to 30 times another cut of the same
recording. A song of four minutes takes 73 KB. 42 of 205 pieces weren't learned, because Music Understanding
didn't agree with itself about them. No real Player and no tap has taken part yet.

**One line isn't met to the letter.** By the plan "Never recorded, stored or sent" stays in `Release` and `Direct`. Since
package 4 macOS's dialog, the permission card and `check-build.sh` say "It is never saved or sent anywhere." The app
keeps the last seconds of the sound in memory, 16 of them where it listens for the beat, and somebody could call that
a recording. What the plan is after holds with the new words: they stay in both and they are true there, because no
sound gets on the disk or leaves the Mac.

### 14. The Director

`Director` decides when the canvas goes on, to whom and how, and `Cast` who can come. A Drop that a Song
Map has announced gets its Cut on the very frame. Everything else is a Crossfade that begins early and is
steered in every frame, so that it is over on the bar line of a new Section. All windows share one Director
(`SharedDirector`), and `Lineup` does what it says. Settings has "Change with the Music" in place of 1.4's
"Switch Automatically".

| An hour of made-up songs |  Music | Crossfades | Cuts | A visualizer stays, on average | At least | At most |
| ------------------------ | -----: | ---------: | ---: | -----------------------------: | -------: | ------: |
| at 60 frames a second    | 3630 s |         58 |   38 |                         37.0 s |   20.3 s |  79.4 s |
| at 30 frames a second    | 1362 s |         24 |   15 |                         33.7 s |   20.3 s |  63.0 s |

Every known Drop that left a visualizer its 20 seconds had its Cut. In the Demo Track that is 0:30 and 1:16.
Nobody has watched it with real music.

### 15. Choosing

Everything around the canvas is new, in `Synesthia/Chrome/`. Two pods lie along the bottom: one for the sound
(cover, title, timeline, buttons, Source), one for the picture (visualizer, options, full screen). The gallery
(⌘G, or a click on the picture) opens in their place, with a picture of every visualizer, a heart, an eye and
the switch for the Director. The timeline has a tick for each Section and a dot for each Drop, for files, the
Demo Track and, in local builds, songs that are remembered. It shows what is heard, not what is sent.

A test puts the real views into a hidden window, sends them keys and clicks, and reads the tree that VoiceOver
reads. Every mark of the Demo Track was clicked in it, in windows from 480 to 2,560 points wide, and the file
was within 0.1 s of each one. So was a made-up Player with a Drop. The tests of the package
caught all 20 faults that were put into a copy on purpose.

| In a debug build on the M6                          |    Measured |
| --------------------------------------------------- | ----------: |
| Longest step while the gallery opens, 22 pictures   |  9 to 15 ms |
| …the first time after a launch                      | about 30 ms |
| Part of the window's height, 6 pictures, 1440 × 900 |         25% |
| …22 pictures                                        |         50% |
| Main thread with the pods and a timeline showing    |    about 5% |

Nobody has heard VoiceOver read it, and nobody has seen it on real glass over a bright picture.

### 17. Demo Track

64 bars at 126 BPM in A minor, 121.9 s, with Drops at 0:30 and 1:16. `scripts/make_demo_loop.py` writes
the song and `SynesthiaTests/Songs/demo-truth.json`, and `make demo-track` has Music Understanding and the
clock's reference listen to it. They find 256 of 256 beats and 64 of 64 bar lines within 5 ms, and both
Drops on a first play. The app grows by 1.4 MB. No person has heard it.

Its Song Map is in the app (`DemoLoop.songmap`, 16 KB), made by the app's own `SongMapper` out of the
finished AAC: 256 beats, 64 bar lines, 9 Sections and 2 Drops, at most 0.02 ms from what the script wrote
down. `FileSource` reads it while it loads the song, so `toDrop` is known in the first frame with sound.
`make demo-track` writes all of it, and `make demo-map` only the map.

### Across the seams

Five reviewers went through the whole app at the end, along the places where the packages meet: sources and
windows, a night of frames, the update from 1.4, what ships, and hands without a mouse. They had 31 findings.
One was refuted, one is left as it is, one was only a matter of words, and 28 are fixed. Each fix has a test
that says which finding it is for, or a row in `check-build.sh`. 38 old faults were put back into a copy one at a time, and the tests caught
all of them, two of them only after the tests had been sharpened.

- **A launch is once per process.** Every window that opened ran the launch again, so a Demo Track that was
  paused played aloud after ⌘N, and system audio that somebody had stopped listened again after a click on the
  Dock. `AppState.onAppear` starts something once and never again.
- **A press means what the button says at that moment.** Whoever picked another microphone while the first one
  was opening ended up with none, and one that died as it came up was off without a word. Now the opening
  checks whether its device is still the one that is wanted, and starts over if not. `OpeningMicrophoneTests`
  does seven things in each of 17 moments of an opening. All 119 end with the right microphone listening or
  with a sentence that says what is wrong.
- **What launch opens** is asked of the cast like everything else. A hidden visualizer or one out of season came
  up at launch, because nobody had asked. What somebody has picked by hand still comes on again, and whoever
  turns "Change with the Music" off keeps the one that is on. A palette 0 stored by 1.4 no longer counts as
  chosen, since 1.4 wrote one with every slider.
- **The last file** (`LastFile`) is looked up when somebody wants it, off the main thread and without mounting
  anything. Launch used to wait for the volume it was on, and forgot the file for good if that one was away. Now
  its name stays, and the app says that the file isn't there. It looks again when a drive comes, when the
  user comes back to the app, and on "Choose…". The file is opened off the main thread as well, and before
  the Source changes, so whatever plays goes on until then. After 0.4 s the pod says what it is looking for.
- **The welcome sheet** no longer starts the Demo Track over a Source from the menu bar: until it is answered, the
  Sources, the Playback menu and the pod with the sound in every other window are off. "Audio File" in it changes nothing until a file is chosen, and Help ▸
  Welcome to Synesthia opens one sheet, with a window if there was none. What is wrong with a file is in the sheet's
  own row, since the sheet lies over the banner.
- **The Playback menu** has nothing on that does nothing. Jumps are off where nobody knows the song, the one
  to a Drop as well where it has none, and Start Over without a file. With system audio they need a connected
  Player and Remember Songs. `PlaybackMenuTests` reads the menu that SwiftUI makes, for every Source, as a
  local build and as a shipped one. Some items can still only beep, because a menu isn't told where the music
  is: Next Section after the last one, Skip Forward in the last five seconds, Previous Section and Skip Back
  at 0:00, and all five steps with a Player while a song plays that has no map.
- **VoiceOver hears it** (`Announcement`). Every message, the card for a missing permission and the gallery's
  cursor were only drawn. All 15 troubles that the tests can cause are now said aloud, and each says what to do
  next. The pods stay for Switch Control as they do for VoiceOver. macOS tells no app that Voice Control is on.
- **The Mac may sleep** while a microphone listens. It doesn't rest behind other windows as the tap does, because
  that would make the orange dot come and go and lose the first moment of sound.
- **Small ones.** A gallery that is forgotten closes under a pointer that lies on it, the pods go after a click on
  full screen, the banner fades with Reduce Motion, the pod says that it hears something when it does, the
  Palette Cover promises no covers that this build can't get, the microphone's dialog says what is kept, and
  `check-build.sh` looks for the Demo Track, its map and the privacy manifest in both apps.

`AnyOrderTests` is one reviewer's random test: Sources, buttons, devices, outputs, jumps, scopes, files and
windows in any order, 40 at a time, for 12 evenings, in about 1.5 s. After each evening one press has to bring the
Source up and another one has to stop it. This one and the one with the 17 moments found two more faults, which
nobody had reported: Start Over went on after a Pause that came later, and a press on Listen in the very moment in
which the microphone came up stopped it. After that 4,000 evenings went by without another, but all of its devices
answered at once. With devices that take up to 12 ms for everything, evening 544 found one more: a tap that was
still opening when somebody stopped it came up all the same. After that 6,000 went by
as well, the last 2,000 with up to 30 ms.

On a busy Mac the new tests failed at first, and took others with them. A banner stays for eight seconds of real time
and was gone before a test had read it, and each failed expectation printed the whole `AppState`, which kept the main
actor busy for half a minute. In tests a banner now stays for an hour, the pods don't fade, and an app prints
its name. Later the gate ran beside another long test, and files that were read on another thread took more than the
twelve seconds a user has to wait at most. Sources, files and Players in tests get far more time than that now.

Three reviewers read all of that and had 22 findings, some of them the same. All were right and are fixed, but
for one suggestion: `AppState` has grown, and moving the file's part out of it can wait for another day. What
they found was mostly about time and about hands:

- Whoever clicked "Audio File" in the welcome sheet and then something else, while the app looked for a file on a
  server, got the file after all. Now whatever was chosen last counts, for each way in: launch, menu and sheet.
- "Choose another input device" after one that couldn't be opened did nothing, because the first one had stopped being
  wanted when it failed. One flag, `isWanted`, says that now, in place of two that disagreed.
- The gallery closed after a minute under somebody who only scrolled or clicked, since neither moves the pointer.
- "Connect the drive it is on" led nowhere. The drive came and nobody looked.
- With macOS's keyboard navigation on, the focus ring stayed behind when the arrows moved on. It follows now.

Three more read it again and had 11 findings, two pairs of them the same. All were right and are fixed:

- A second window's pod played the Demo Track behind the sheet of the first launch. The menus were off, the pod wasn't.
- Play waited for a file on a server and played it over whatever had been chosen in the meantime. Menu and
  sheet had been repaired and Play hadn't. Now one function waits for the file for everybody (`fileToPlay`).
- A file that was opened after a Pause, while the Source was still changing, stayed silent. Whatever somebody presses
  goes through `startActiveSource` now, which notes that they want to hear something.
- A file that was renamed or taken away between the launch and the first Play was "broken". Its bookmark is asked once more.
- "Choose…" did nothing that anybody could see for up to ten seconds, and stood in line behind a look that hung.
- With keyboard navigation VoiceOver would have said every picture in the gallery twice.
- Every test with settings of its own left a preferences file behind for good, 68,000 of them on this Mac, and `cfprefsd`
  ran out of file handles over them. Tests keep their settings in memory now (`OwnDefaults`).

57 repairs of both rounds were taken back in a copy one at a time. The tests noticed 52 of them at first, and all 57
after five tests had been sharpened. The gate passed with 1,569 tests in 109 suites then. At the end of the run it has
2,090 tests in 122 suites.

Left alone: `one-bad-tuning-loses-all` was refuted. `readings-of-a-quiet-room` is the pace the plan asks for, and
anything that reads less often in a quiet room also hears a quiet song later. Nobody has looked at a real
microphone's effect on sleep (`pmset -g assertions`), and nobody has heard VoiceOver say any of it. No test can turn
macOS's keyboard navigation on, so the ring in the gallery was only looked at once, with a stand-in.

## Assumed without Jon

What was decided along the way, and where it is in the code.

- **1.** `make build-direct` builds `Direct` and not `Debug`, and `make build CONFIGURATION=Direct` builds
  the target with Sparkle, so that the two targets never mix in one folder (`Makefile`).
- **1.** A stored `playerIntegration` value can turn the flag off as well as the launch argument. Neither
  can turn it on (`PlayerIntegration.swift`).
- **2.** A visualizer that breaks ends a run with status 2 after the others are measured. `--strict` also
  fails when a picture is missing in one of two runs that are compared (`Run.swift`, `Report.swift`).
- **2.** GPU time is the best of several medians of 60 frames, with the larger size in between, so that
  the GPU has clocked up (`Checks.swift`).
- **3.** In a break the next visualizer finishes its five seconds, waits a little and then rests with
  what it has drawn. Starting over instead meant no switch at all in music with few kicks
  (`Lineup.drawsAlong`).
- **3.** With a menu or the Options open, the next one is dropped, and built again afterward. So the
  first switch after that takes five seconds longer.
- **3.** The limit of eight Options is a test. A plugin loaded from outside may have sixteen.
- **4.** The app that hosts the tests starts nothing: no devices, no models, no Player and no Source
  (`AppState.hostsTests`, in Debug builds). Until then every `make test` opened a real tap on the Mac's
  sound.
- **4.** A few seconds of the Demo Track are read once at every launch, in shipped builds too, so that macOS
  prepares its models early (`AppState.prepareModels`).
- **4.** A song starts over with another Source, file, input device or Track, when a paused file goes on,
  and after ten seconds without sound. Pausing a Player for less than that doesn't start it over. The same
  song twice in a row is one song (`SongClock`, `SongListener`).
- **4.** While no canvas is visible, nothing is read (`SongListener.rest`).
- **4.** Pulses are at half their strength until three Readings agree, and at a quarter when System Settings
  dims flashing lights (`SongClock`).
- **4.** The welcome sheet says that the last 16 seconds are held in memory and that nothing is saved. So do the
  card for the microphone and the microphone's dialog. The card and the dialog for system audio only say that
  nothing is saved.
- **5.** Flashing is looked for with every Pulse at full strength, because the next song may have that much
  energy all the way through (`Timeline.swift`).
- **5.** Sliders do less at their upper ends, so that no single one makes a picture flash. Two of them at
  their ends together can still go over the limit. The tool moves one at a time.
- **5.** In a light Palette there is less of the light that comes with a beat, in every visualizer that needs it.
- **5.** One cover turns into the next in 0.8 s, and its colors stay for 4 s after it has gone. The App
  Store build offers Cover only while a file with a cover is open, or if it was picked before.
- **5.** On a new grid the Hits still set off the Pulses until the Count's first beat there, and `clockConfidence` is 0
  for as long. The plan has it at 0 only while nobody knows the beat. The reasons are under package 5.
- **5.** What the Descriptors say about energy and brightness is a guess until somebody has watched them with
  music.
- **6.** The way to the ear is what the device and its stream report, without the safety offset and the
  buffer. If that is wrong for the tap, the picture is about 14 ms off. "Ask the Tap" in `make probes` can
  tell (`SoundHardware.swift`).
- **6.** The slider goes 500 ms in both directions and 2,500 over AirPlay, in steps of 10. It isn't there as
  long as the Mac has no output (`WayToTheEar.swift`).
- **6.** A moment that is less than 50 ms off is made up for a quarter faster or slower. Further ahead it
  leaps, and further behind it stands still (`FrameTimer`).
- **6.** A Song Map says nothing before the first sound of its song.
- **6.** If the chosen input device disappears, the Source stops and says so. The Mac's own microphone doesn't
  take over.
- **6.** Core Audio gets 12 s for a file and 10 for a microphone. After 6 s without an answer about the
  devices, the app says that the sound of the Mac isn't answering. Five engines in a row without sound stop
  the Source.
- **6.** A file in mono plays 3 dB quieter. A microphone still comes in 100 ms at a time, and the colors of a
  new cover don't wait for the way to the ear.
- **7.** The plan puts a map aside when two Readings in a row are more than 35 ms off. Once three have fitted,
  it now takes four in a row if the Beat Clock finds no beat in them either, because in a long break without
  drums Music Understanding hears another beat every time (`KnownSong.hold`). On the 156 pieces, maps were
  trusted 82.6% of the time before the rules were changed.
- **7.** A map that Readings contradict is only doubted, and three that fit bring it back. One whose Drop
  didn't come stays aside for good.
- **7.** A Build on a map begins at least four bars before the Drop. The plan only has the 16 at most.
- **7.** A sample that isn't a number counts as silence, because one of them would have stopped energy for good
  (`SoundIntake.take`).
- **7.** A silent file and one longer than 15 minutes get no map.
- **7.** The welcome sheet says that a file you open is analyzed as a whole, on this Mac.
- **17.** A beat less than 0.1 s before the first beat of the next round counts as that one, in every file.
  `SongMap.version` is 2 for it.
- **8a.** `clockConfidence` stays at 0.1 or more while there is a beat to go by, so 0 means that there is none
  (`VizUniforms.leastConfidence`).
- **8a.** Where only the Hits lead, the road has an odometer of its own and every Hit pushes the car a
  little. By the Count it would stand still for up to two seconds (`NightRide.drive`).
- **8a.** With Reduce Motion the first row of a bar lights up and every other one after it, never two in a
  row, and in a waltz only the first.
- **8a.** The gate comes only with a Song Map, because a first play doesn't know when a Drop is due.
- **8a.** Voices only warm the clouds. That settles the council's "Voice isn't live" for this one.
- **8a.** Dusk, night and dawn take turns with each Section, in 1.1 s, or 0.12 s on a Drop.
- **8a.** Hills above 1 leaves out fences, and Sensitivity above 1 bends a curve instead of cutting off.
- **8a.** Large areas are never pure red.
- **8a.** The texts for the App Store no longer say how many visualizers there are. App Review reads that
  ⌘1 to ⌘9 are the first nine.
- **8b, Mycelium.** A Drop is hardly brighter than a beat, because macOS's detector took a brighter one out of the
  dark coil for a flash (`MyceliumGrowth.send`). With Reduce Motion the knot stays large and doesn't wind up. The
  canvas host tells it to deal its beginnings, and tests and `make visualizers` always get the first
  (`Dealing` in `VisualizerCore.swift`).
- **8b, Fireworks.** Where only the Hits lead, the loud parts have the fewest Hits and had the emptiest sky, so shells
  also open by themselves there, softly. Palms and willows are golden with every Palette, because charcoal is.
- **8b, Event Horizon.** Without a Beat Clock a bass that comes back counts as a Drop, at most once in ten seconds, with
  a weaker wave (`Rise`). The camera goes through the plane of the disk between two
  Sections. What is dim is never white or blue, and the coldest gas is sienna. In a wide window the camera is lower,
  closer and more level.
- **8b, Cymatics.** On a first play a stretch without bass counts as a Build for at most 16 bars, and then as a quiet part
  (`SandPlate.isRising`). The figure changes with the bar and not with every beat. In another Palette the lamps look for
  colors of their own (`SandColors`). In a small window fewer grains jump, or they flash.
- **8b, Silk.** Figures change with a bar, but for the beginning of a Build, music without a beat, and the Hits, where any
  Hit will do (`SilkCloth.change`). The upper half of Speed does half of what it says (`SilkCloth.pace`), and the middle
  ignores a Sensitivity above 1.75, because both flashed.
- **8c, Bars.** The Pulse is in the bulbs behind the needles, the studio light and the lamps, never in the display. A quiet Section
  scrolls, and a Drop never lands on that. On a first play the new display opens from the middle within a quarter of a beat,
  because a cut in the middle of a kick flashes. By the Hits, where the bass comes back counts as a Drop. The letters are
  drawn with two of macOS's fonts, and none is in the app.
- **8c, Aurora.** Above 1, Sensitivity lifts what is quiet a quarter as much, and Speed counts with an exponent of 0.7 and
  never makes the two largest folds faster, because whole curtains sweeping through the sky flash. By the Hits, where the bass
  comes back is six tenths of a storm, and beats are weaker in a quiet part and in a roll. A Section's new place waits until
  a storm has passed. `prepare` draws all four places at once.
- **8c, Holidays.** How large the fire is goes mostly by the Energy, so a quiet passage has a low one even where the automatic
  gain makes it loud (`HearthFire`). By the Hits, where the bass comes back is a Drop of four fifths. Flames in a pale color are
  dimmed to where they don't flash. The room of a 5K window is painted with 6 million pixels and stretched by half. It gets
  its last rays while one looks at it, in every third frame for half a minute, and those frames cost more (`HearthRoom.keepUp`).
- **8c, Nebula.** Another Section brings its part without light, over four seconds, and waits while a Build is on, or if a Song
  Map says that a Drop is less than nine seconds away (`StarNursery.hasToWait`). By the Hits, where the bass comes back is a star
  with 0.7 of the light, and nothing falls together before it. More Glow than 1 doesn't make the beat on the edges of the dust any
  stronger, or a small window flashes on 25%.
- **8c, Spectrum Tunnel.** Sections go triangle, square, star, hexagon, and the circle is only an Option, because nobody sees
  how far circles are twisted. Speed changes how far apart the rings are, and how many go past only below 0.75
  (`RingFlight.rings`). It doesn't get darker before a Drop, or macOS's detector sees a flash. The Drop in the waltz is
  only 1.15 times as bright as its loud passages for the same reason. Bend at 2 is one to two times as much as at 1, and not four
  times, so that the tunnel stays in one piece.
- **9.** After a no, the badge stops offering that Player. The menus and Settings still do. Settings has
  a new section for it, because there was no place to disconnect one.
- **9.** Whoever comes from 1.4 with Spotify connected gets its covers in a local build only after turning
  it off and on again, because they never saw the button that names the server (`PlayerRemote.swift`).
- **9.** A command waits 3 s for a Player, a read 2 s and a cover 8 s (`PlayerRemote.Limits`).
- **9.** `i.scdn.co` is the only host for covers.
- **10.** One question more than the plan has. When Shazam has said three times that it doesn't know a song,
  it is asked once more whenever the Beat Clock finds another beat, at least three minutes after the last
  question. Otherwise one unknown song would end the names for as long as a radio plays on. Errors earn
  none. To take it back, make the `default` case of `NameSearch.isDue` false.
- **10.** Nothing is asked while no canvas is visible, and after three minutes of that the name goes.
- **10.** A Player that plays also stops the questions when the Source is a microphone.
- **10.** If Spotify plays already when the app starts, isn't connected and hasn't posted anything yet, a
  fingerprint of its song can go to Apple, because no Player has said that it is playing. Decision record
  0005 says so.
- **10.** The badge of such a song opens it in Apple Music, which is what Apple wants in return. The title of
  the window stays "Synesthia", because macOS may save it.
- **10.** The welcome sheet gets a second paragraph about the fingerprint while the switch is on.
- **11, Ink.** Speed and Flow together are held at 1.3, so beyond Speed 1.7 only the brushes get faster
  (`InkHand.turn`). Swirl changes the curls and the frayed edges only, so the page still surges at 0. With Reduce
  Motion it takes half of the Pulse. For the Director it is a bright one for quiet to medium music (0.1 to 0.7).
- **11, Pulsar.** Where only the Hits lead, a bar is a guess of about four Hits (`PulsarChart.color`). Settings that would
  flash or make stripes take light away, and the user is told nowhere (`PulsarChart.light`). In every Palette but Own the
  accents are the three colors furthest from the lines and from each other (`PulsarColors`).
- **16, Lissajous.** The figures are those of notes and not of the raw channels (`Intervals`), and none comes twice in a
  row, so a chord that lasts shows its interval and the second closest in turns. While there is no beat to go by, bass
  that comes back after four seconds counts as a Drop, at most once in 32 beats (`Comeback`). Of a sound with more than
  two channels, stereo is the first two, and above 50 kHz it holds means of two or four samples (`StereoHistory`).
- **11, Laser Show.** With Reduce Motion a Drop is a dissolve in two halves (`isDissolve` in `LaserDesk.swift`). For 16 beats
  after a Drop the energy counts as 0.9 at the least. `Rise` hears
  none that doesn't come after 1.5 seconds without bass.
- **11, Ferrofluid.** Lamps and colors change in one step with every Section, because a fade flashed and went through gray
  (`isCut` in `FerroPool.swift`). By the Hits a Section counts only when the last change is 45 seconds ago, and a bass
  that comes back is 0.7 of a Drop. Lamps above 1 leaves the light of a Drop as it is.
- **11, Medusa.** Three seconds without sound count as a stopped song (`pause` in `MedusaSmack.swift`), so that a silent bar
  before a Drop stays dark. By the Hits a new Section only turns the view, and where the bass never goes away 24 small
  ones come eight seconds after it. In Palettes other than Own what is far away has the color of the Palette's water.
- **16, Marbling.** About a quarter of a page of paint falls in a second, because more flashes (`strike` in `MarblingBath.swift`). A
  comb comes when enough paint has fallen and not with every bar, as the plan has it, or the page ends as threads (`Tool.needs`).
  Another cover or Palette changes the page once its colors hold still (`MarblingTable`).
- **16, Rain.** There are fifteen pictures of a street, three hours and five chairs. On a Drop the next one comes behind the
  gust. Where only the Hits lead, half a minute can pass without a beat, and after 1.25 s it rains at times of its own. Violet
  gets some white, or its lamps are darker than what they light up (`rainPaint`).
- **16, Murmuration.** In a Build the flock is a coil and not the dark ball that the plan has, which was a black spot with nothing
  to see in it (`mood.wound` in `StarlingFlight.swift`). Where no Hit comes for a second or two, the energy moves it on and
  the bass sends the waves. Speed gets half of what its slider has above 1, or a small window flickers.
- **11, Kaleido.** By the Hits there is no Drop: where the bass comes back the picture is thrown two steps and gets the next look,
  but not within twelve seconds of the last one (`turnOver` in `KaleidoScope.swift`). Silence gets light of its own, a
  little darker than a verse. The waveform isn't drawn. Less Sensitivity is less movement and not less light.
- **16, Cathedral.** A visit begins at one of the six places that were measured (`CathedralWalk.beginnings`). A Build leaves two thirds of the
  daylight, or the Drop would be a flash. No glass is darker than a certain limit, so Ocean and Violet have some lighter blues than their
  Palette. The next Section waits until the front of the last one is at the end of the nave, three seconds.
- **12.** The line about the silent tap is about "Only Music and Spotify". With "Everything" the rule of
  1.4 stays, or somebody who only plays a browser would never see the permission card. For the Players
  their word isn't enough. One of them also has to have the speakers of this Mac, because Spotify may
  be playing on a phone (`TapWatch.swift`).
- **12.** The choice stands only in the source menu, and the control bar says "System Audio" with either.
- **13.** Two lookups are enough only if the last Reading has also heard the beats of the map there, and the
  Track is within 4 s of the song's length. The plan has the Player's position alone. But every song that
  has just begun is at the same place, so that says little against a wrong one (decision record 0007).
- **13.** Turning the switch off forgets every song. The switch in Settings also counts as an answer to the
  offer, and turning it on sets system audio to "Only Music and Spotify".
- **13.** The offer stays until somebody answers or quits. Whoever has seen it isn't asked again.
- **13.** A Track was played whole if it took as long as the Player says, to within 2 s. So with a crossfade of
  more than that in the Player nothing is learned. Neither are Tracks under 30 s.
- **13.** An analysis is given up after 60 s, or when the next Track is over (`SongMemory.patience`).
- **13.** The end of the sentence in macOS's dialog is a build setting that only `Debug` has
  (`AUDIO_CAPTURE_NOTE`). So it is there with `-playerIntegration NO` as well.
- **13.** The words of that sentence are "never saved or sent" and no longer "never recorded, stored or sent", which is
  a line of the plan that isn't met to the letter (see package 13).
- **13.** In a narrow window the badge is centered now, in every build.
- **14.** The 20 seconds begin when a visualizer has the canvas to itself, and end when there is something to
  see of the next one. Before a known Drop a switch needs half a second more, because the tempo can bend.
- **14.** The Cut after a Drop that nobody saw coming stays in groups of four bars, so it can come up to three
  bars after the 20 seconds are over (`Director.barsAfterDrop`).
- **14.** After such a Drop the next visualizer is picked anew, to suit what follows it, unless less than six
  seconds are left (`Director.shortNotice`).
- **14.** "Little goes on" is an energy below 0.4 over about four seconds (`Director.little`).
- **14.** In a Section of more than 32 bars it goes on at a group of four bars, unless the next Section is
  less than 16 bars away (`Director.longSection`).
- **14.** When the beat is gone, it waits 20 seconds for it before it goes by Hits, and in silence nothing
  changes. Music without any Hit stays on one visualizer.
- **14.** A visualizer that can't be built is left out until the next switch.
- **14.** When not every wish can be met, how lately one was on counts longest, then brightness, then energy.
- **14.** Settings no longer has a checkbox for each visualizer. The eye in the gallery took its place.
- **14.** 1.4's stored keys stay where they are. From the first launch of 2.0 on only `director` counts.
- **15.** Two pods in place of three, with corners of 16 points in place of capsules. DESIGN.md had forbidden
  that and says something else now (`ChromeStyle.swift`). They lie side by side from 860 points of width on.
- **15.** The gallery takes at most 64% of the window's height and stays open after a pick. Return, or a click
  on the one that is on, picks that one for good and closes it. So do 60 seconds without a touch, also under
  the pointer, but not with VoiceOver or Switch Control (`GalleryView.swift`, `ChromeIdle.Patience`).
- **15.** A focus in the pods keeps them for 10 s after the last key and not for good, because with macOS's
  keyboard navigation it is there from the moment the window opens.
- **15.** Shift with an arrow on the timeline, ⇧⌘→ and ⇧⌘← go 5 s. The Section before the first mark is
  0:00. A menu shortcut acts once per press, however long the key is held (`oncePerPress`).
- **15.** New keys: ⌘G gallery, ⌘I options, ⌘D next Drop, ⌥⌘ and an arrow for Sections.
- **15.** Play/pause during a jump means pause, and Stop calls off a microphone that is still opening
  (`FileSource.isWanted`, `InputDeviceCapture.isWanted`).
- **15.** Sources without a permission aren't gray in the menu any more. Choosing one brings up the card that
  says what to do, and choosing Audio Input starts it at once. The Demo Track is in that menu now.
- **15.** The button of the welcome sheet says "Play the Demo Track" on the first run and "Done" later. The
  notes for App Review say the same.
- **15.** A file with a cover offers the Palette Cover in every build, the App Store build included.
- **15.** The window's buttons and the pointer fade together with the pods.
- **15.** In Settings, "Player Control" is "Music and Spotify" now, and "Audio" is "Sound".
- **17.** The file is still called `DemoLoop.m4a`, because scripts and docs name it. The badge says
  "Synesthia Demo Track".

- **Seams.** A microphone doesn't rest behind other windows, it only lets the Mac sleep. When the chosen one disappears, the
  default one isn't started, because nobody asked for that. After one that couldn't be opened, choosing another starts it.
- **Seams.** A launch looks for the last file and never plays it. One that isn't found within 10 s counts as missing, and
  one that can't be opened within 12 s as gone, but an answer that comes later still counts (`LastFile`, `FileSource`).
- **Seams.** A broken last file that somebody chooses from a menu or the sheet asks for another one at once. Play only says
  what is wrong with it.
- **Seams.** Until the first sheet is answered, everything that makes sound is off in every window. The visualizers aren't.
- **Seams.** With macOS's keyboard navigation on, the gallery's moves aren't announced, because VoiceOver reads whatever
  gets the focus. Where the gallery has to scroll, the focus ring goes, since the picture under the cursor may not exist yet.
- **Seams.** Space plays and pauses, and ⌘L listens. In 1.4 Space did both. The release notes have to say so.
- **The icon** (#92) is on the site too: favicons, `img/icon-*.png` and the share card. They go live when `synesthia-2`
  is merged into `main`, beside a download that is still 1.4, so merge and publish close together.

## Issues filed for Jon

All of them have the label `needs:human` and the steps to go through:

- #95: the probes, about an hour
- #96: Music and Spotify with 2.0
- #97: song memory, and names from Shazam
- #98: speakers, headphones, AirPlay and a microphone
- #99: an evening of real music, for the clock, the Drops, the Director and the Demo Track
- #100: the new chrome and the gallery for a day
- #ISSUE: all 22 visualizers with music
- #101: publishing 2.0

## Worth knowing

- `docs/plans/09-synesthia-2/sketches/build.sh` builds the sketches into `build/sketches` and puts
  the three test songs next to them. It takes a few seconds.
- The Mac mini is the M6 whose GPU times count. Spotify wasn't installed on it when the plan was
  written.
- `SynesthiaTests` has its own copy of the app's compilation conditions in `project.pbxproj`. A test
  notices when one of the two goes missing there.
- Building both targets in one configuration leaves a mix that builds and doesn't work. CLAUDE.md
  says why.
- A string that `check-build.sh` looks for has to be longer than 15 bytes and be used, or it isn't
  in the binary.
- A microphone reaches the Analyzer in blocks of 100 ms, although the tap asks for 1,024 frames. Files don't
  any more. `ListeningUnit` hands on what the speakers get, 512 samples at a time.
- An Analyzer that gets nothing for a quarter of a second fades. A test that feeds it, waits and then
  reads it can lose that race on a busy Mac.
- CI runs macOS 27.0.1. There `AVReadOnlyAudioPCMBuffer(copying:)` leaves out the end of an interleaved
  buffer. Tests fill their buffers in place.
- The runner has the models of Music Understanding (8 s of sound took 1.5 s), and a custom ShazamKit
  catalog works there. Its GPU is a virtual one. Tests that ask either stay off CI all the same, as the
  plan says.
- The first question to Music Understanding in a process took 12 s on the mini.
- `AppState.systemAudioScope` is what the user chose, `AppState.hearsOnlyPlayers` what the open tap
  hears. Song memory has to ask the second.
- Tests can build an `AppState` with a store of their own and a tap that hears nothing.
- The tests run in the Debug app, with its stored settings. Never assert what `AppState.shared` has stored.
- `SongClock` isn't observable. A computed property that a view reads has to read something observable before
  it compares anything with the clock, or the view never hears of a change (`AppState.namedSong`).
- `SongListener.latest(_:)` gives the last seconds of sound with the number of their song, and
  `ShazamCatalog.signature(of:)` makes a signature of them. Song memory needs both. ShazamKit refuses
  a question that is longer than its catalog allows, by however little.
- To look at SwiftUI without starting the app, a temporary test can draw a view into an off-screen window,
  record a PNG with `Attachment.record`, and `xcrun xcresulttool export attachments` gets it out.
- To follow a Player's position, call `remote.followPosition()` from a task, and read
  `remote.position?.seconds(at:)` in the time of `CACurrentMediaTime()`. It is nil while the Player
  doesn't answer. `remote.jump(to:)` sets it.
- Swift 6.4 crashes when it compiles the `async` spelling of `willPerformHTTPRedirection`.
- `make test` hosts the real app, but `AppState.onAppear` returns at once there. Tests make an `AppState` of
  their own, with the `deafTap` in `SongClockTests`, and call `followPlayers()` or `prepareModels()`.
- **No test may call Core Audio's hardware layer.** On December 27 at 03:21:16 `coreaudiod` froze on the
  mini, in the moment when the tap of a test host came up, and every call to it hung from then on.
- Host time is in seconds, as `CACurrentMediaTime()` gives it. `mach_absolute_time()` and `systemUptime`
  need a reason in the privacy manifest.
- The frame loop asks `listener.state(at:)` and not `state`, which doesn't notice that a Source has stopped.
- `SongMoment.pulses` is a counter. Compare it with the last frame's.
- `TapFeed` assumes 48 kHz until `setRate`, and the test songs have 44.1.
- Everything in `FileDeck`'s engine runs at the rate of the output. Leave it so. With a mixer at another rate, the times
  of the sound ran away by 1.25 ms per second.
- Only the Pulse may light large areas. Whatever else is large reads its values through `Afterglow`.
- Never multiply `u.time` by something the music changes, because that jumps further the longer the app runs.
  Add it up over `dt`. The Nebula of 1.4 flashed 100 s after launch for that reason.
- While nobody knows the beat, `beatStrength` is 0. Use `underway(u)` together with `sinceBeat`.
- After every change to a shader also run `make visualizers ARGS="<id> --only palettes,sliders,between"`.
- A slider in a light Palette can flash where neither does by itself. `make visualizers` tries every end in Mono.
- A whole run took four to seven minutes per visualizer on a quiet Mac, and 55 MB. Since then the sliders, which are
  most of it, look at 37 passages for each end and not at 13, there are 54 more for each slider in between its ends, and
  there is the evening, so expect fifteen to twenty.
- By the Hits there is hardly a Pulse after the Drops of two test songs, and none for up to 24 seconds in the drum
  and bass. That is what a shipped build does with system audio, and nobody has looked into it.
- A cover from Shazam would reach the visualizers only through `AppState.artwork(for:)`.
- A test that plays a song has to yield, or the timing tests next to it fail. Don't call
  `waitUntilCompleted` in an `async` test.
- Sound goes to `SoundIntake.take` and never straight to the Analyzer or the listener.
- Never let go of an `AVAudioEngine` with a file still in its player's queue. It reads the file to its end
  first, on the calling thread. Call `player.stop()` before.
- `AVAudioPlayerNode` must keep one rate. Connected again at another one, it loses its own time.
- No test may ask Core Audio's hardware layer. `MadeUpSound.swift` has devices, speakers and microphones, and
  tests that wait for them count questions and not milliseconds.
- An audio unit of our own needs `AudioComponentFlags.sandboxSafe`, or making its node throws an Objective-C
  exception. The buffers it is handed can be null, so it brings its own.
- `AudioSnapshot.isWaiting` says that the picture stands still. Whoever looks for rising edges goes by
  `lastEnvelope`, or the sound that comes back counts as a new Hit.
- `FileSource`'s `play`, `pause`, `stop` and `restart` are `async`, and its `onStopped` can fire.
- `SongListenerTests.musicUnderstandingFindsTheBeats` failed once in about 25 runs, because Music
  Understanding returned fewer beats than it otherwise does.
- `SongRehearsal` in `SynesthiaTests/SongPlay.swift` plays a whole song without the app and has a
  `SongMoment` for every frame.
- For song memory: `SongListener.know(map, at: SongPlace(position:time:), repeats: false)`, as often as one
  likes. The place has to be right to a few milliseconds.
- `listener.state(at:).known` has `position(at:)` and `nextDrop(after:)`, and `FileSource` has `jump(to:)`
  and `map`.
- `SongMoment` has `toBar`, the beats to the next bar line, and `ahead`, the next two Sections and the next
  Drop. Without a map there is one Section ahead and no Drop.
- The gallery needs `DirectorSettings.hidden`, `favorites`, `setHidden(_:_:)` and `setFavorite(_:_:)`. Whether
  the canvas changes by itself is `directs(reduceMotion:)` and not `isOn`. A Descriptor has a `month` only if
  it belongs to one.
- Whatever setting the first launch writes has to go on the list in
  `SongNamesTests.nothingAboutTheSongIsWrittenDown`.
- Two checkouts that test at the same moment share one container and its settings. A test that writes any
  needs a suite with a name of its own, best a UUID.
- In tests a new song begins with `state.clock.startOver()` and not with a new `BeatClock()`.
- `CanvasRehearsal`, `MadeUpMusic` and `Playlist` in `SynesthiaTests` run the canvas and songs without the app.
- By the Hits `u.beats` and `leaps(u)` stand still until the next one, for up to two seconds. Whatever travels
  needs an odometer, or `frame.music.beats`. Test it with a `SongFollower` that follows nobody and kicks 1.0
  and 1.5 s apart.
- `dfdx` and `fwidth` are wrong along the seams of triangles with several samples per pixel. Take
  `interpolant` and `[[centroid_perspective]]`.
- `toDrop` jumps on the frame of a Drop. Bright lines that sweep the picture while the camera bounces count
  as flashing.
- Colors that are normalized to their strongest channel flash in Mono, Ocean and Cover. Limit the luminance.
- `HDRFinish` takes the purity out of every red (`MildRed.h`), so a picture that ends with it can't flash in red.
- `make visualizers ARGS="<id> --draft"` doesn't wait for other runs and leaves out GPU time and macOS's detector.
- macOS's detector is only right while nothing else uses the GPU. `make visualizers` asks two that take turns, and draws the
  passage again if they don't agree.
- A test should lay a struct that Swift and a shader share out field by field, as
  `NightRideTests.theFrameIsLaidOutLikeTheShaders` does.
- App Store Connect takes ten pictures, and `make screenshots` makes two per visualizer.
- A test waits with `eventually`, which goes by the clock. A number of looks runs out on CI, where other tests
  keep all of Swift's threads busy.
- `MemoryStage` in `SynesthiaTests` is a whole app with made-up Players, a clock of its own and a finder. A
  connected Player there answers Apple Events.
- `PlayerRemote.position` can be a second old. Go by its `readAt`. With Remember Songs on, a connected Player
  gets two Apple Events a second.
- ShazamKit throws an Objective-C exception when a session with an empty catalog is asked.
- When two apps ask Music Understanding at once, a song of two minutes can take it more than one.
- When a rule in `SongMapper` changes, count `SongMap.version` up and write bundled maps again. Change
  `first_play.py` before `DropEar` and `FirstPlay`.
- Suites run on the main actor by default, and a long one there holds up all others. On CI that made tests of
  the Players run into their time limit. Mark a suite `nonisolated struct` if it can be, and
  `@Suite(.takesTurns)` if it plays songs or computes for long on the main actor and never sleeps
  (`TurnTaking.swift`). The suite of every visualizer does.
- `onlyTheLastOfTwoChangesOfTheSourceCounts` failed once on CI and once here. Its made-up speakers had no clock of
  their own, so the app took them for dead after half a minute and gave up. Hand every `FileSource` in a test
  `speakers.intake(…)`.
- Music Understanding finds beats in pure silence.
- A visualizer needs nothing for the gallery but a Descriptor and a thumbnail. Its tagline has to fit next to the
  picture, and a test measures that.
- `ChromeStage` in `SynesthiaTests` shows a view in a hidden window and sends it keys, clicks and a pointer. While
  the screen is locked, SwiftUI says nothing about the pointer, and such a test calls itself off.
- `AppState.madeUp` is an app without any sound hardware, for every test that needs one. A test that reaches for
  the real one ends the run with a message (`RealHardware`).
- `TimelineView` stands still while the pods have faded. Ask `AppState` where the song is, and not what was drawn.
- A test that holds a microphone or a file open needs `limit: .seconds(3_600)`, because on a busy Mac the main
  actor can be away for longer than the 10 s that the app waits.
- `eventually` gives up after 5 minutes. In a loop follow it with `try #require`.
- `FileSource.isWanted` and `InputDeviceCapture.isWanted` are what was asked for last, `isPlaying` and `isRunning`
  what is so.
- Whoever keeps more than 16 seconds of sound has to change the sentence in the welcome sheet and decision
  record 0006.
- `visualizers: $(if $(ARGS),,print-score)` in the Makefile has no recipe on purpose.
- With the hardened runtime, `scripting-targets` alone isn't enough. macOS wants
  `automation.apple-events` next to it, or it refuses without asking. An App Store build with Player
  Control would need both.
- -600 from an Apple Event can mean that the app isn't signed for that Player, and not only that it
  isn't running.
- Somebody else's notes on Spotify 1.3.5 say that its notification has `Duration` in ms and `Playback
Position` in seconds, and that nothing is posted after a seek. Not checked here.
- A Player's notification can come before the answer to the Apple Event that caused it. Take the time
  before sending.
- Never run `sdef` over installed apps. It starts those that make up their dictionary at run time. Read
  the `.sdef` files.
- With the display asleep `presentedTime` is 0 and a display link stops after about ten frames. So the
  way to the glass can't be measured in an unattended run.
- Before a change that mustn't change pictures: `make visualizers ARGS="--only sheet,options"`, then
  the same with `--strict --compare <that folder>`. The difference is 0 of 255 today.
- `Kind.gaps` in `scripts/visualizers/Command.swift` has what the report says it didn't look at.
- Decoding an AAC isn't bit-exact from one process to the next. Compare what comes of it with some
  tolerance.
- Resources in subfolders land flat in the bundle, so file names must not repeat.
- A visualizer can stop drawing and go on later. `time` jumps then, and `dt` never exceeds 100 ms. So
  move on by `dt` and never by the difference of two `time`s.
- A pick by hand gets no time to draw along, so what a simulation shows in its first second counts.
- Types in `scripts/visualizers` and in `Visualizers`, `Song` and `Audio` of the app are compiled into one module. `Stage`,
  `Run`, `Picture`, `Report`, `Voice` and `Passage` are taken.
- Functions in `Shared.h` are `static inline`, and entry points need names that are unique in the app.
- Music Understanding reads a file with an `AVAssetReader` that asks Core Audio for the speakers. Hand it
  samples instead.
- `SongMapper.bundledMap(of:)` looks a map up and `map(of:)` always makes one. A new rule in `SongMapper`,
  `Levels` or `DropEar` means a higher `SongMap.version` and `make demo-map`; `DemoMapTests` fails until then.
- `NobodyAsks` in `FileSourceTests` stands in for Music Understanding where a test must not ask it.
- In the Demo Track the bass goes away at the Builds (bars 13 and 33) and not at the break.
- With a Song Map `sinceDrop` can go back a little without a Drop. The Director, Night Drive and Ink took that
  for another one, and the Director then let whoever had just come on go early. `SongMoment.isDrop` knows the difference.
- `frame.music.beats` is how many beats of the spectrum have been taken in, and it isn't a whole number on a beat.
  What has to land on one goes by the Count, or like `LaserDesk.onTheBeat`.
