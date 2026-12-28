# What was measured

Part of [Plan 9](../09-synesthia-2.md). Everything here ran on one Mac, a Mac mini with an M6 and
macOS 27.2.1, on December 24, 2026, with programs written for the purpose. They are in
[`sketches/`](sketches/README.md), [`scripts/songs`](../../../scripts/songs/README.md) and
[`scripts/visualizers`](../../../scripts/visualizers/), with three songs of their own to repeat most
of it. The [last section](#not-measured) lists what nobody has measured yet.

## The songs

Eleven songs, 55 to 213 seconds long, all of them with a steady tempo.

- **Four built ones.** Electro house at 128 BPM, chillwave at 100, dubstep at 140 and indie disco
  at 120. They were put together from Apple's loops on an exact grid, so every beat, every bar line
  and both Drops of each are known.
- **Seven recordings** of finished music that comes with Apple's apps, called BRIGHT, MODERN, NEON,
  NEWS, PLAYFUL, SIMPLE and TRAVEL below. [`steady.py`](../../../scripts/songs/steady.py) found
  their beats from the sound alone, because Music Understanding can't be its own judge. On the four
  built songs it was at most 6 ms off. The bar lines of the recordings do come from Music
  Understanding, so take those with care.

None of them can go into the repository. [`songs.py`](../../../scripts/songs/songs.py) writes three
that can: house at 128 BPM and drum and bass at 178, each with two Drops, and a waltz at 140 with
one.

## The beat

### Today

The Analyzer's `beat` was run over all eleven. A pulse within 70 ms of a beat counts as a hit.

|                               | Median song |       Range |
| ----------------------------- | ----------: | ----------: |
| Beats that get a pulse        |         18% |    1 to 38% |
| How late the pulse is         |       38 ms | 24 to 43 ms |
| Pulses that are not on a beat |         53% |   19 to 72% |

That is no surprise. `beat` looks for a jump in the bass, and music has beats without one and jumps
between beats.

### The Beat Clock

[`beat_clock.py`](../../../scripts/songs/beat_clock.py) keeps a grid from one Reading of the last 16
seconds after another, and announces beats ahead of time.
[`score.py`](../../../scripts/songs/score.py) pairs each announced beat with one true beat. It is
right when it is at most 35 ms off. The clock gets ten seconds to start, and from then on it has to
find the beats, all at the song's tempo or all at half of it. A clock that changes its mind halfway
loses. A Reading counts as ready 0.25 s after its sound ends. The sound was mono at 16 kHz, as the
app would keep it.

| Song    | Runs after | Median error | Announced and right | Found after 10 s | Bar lines right |
| ------- | ---------: | -----------: | ------------------: | ---------------: | --------------: |
| house   |      5.2 s |       0.9 ms |                100% |             100% |             96% |
| chill   |      5.2 s |       2.0 ms |                100% |             100% |            100% |
| dub     |      6.2 s |       7.4 ms |                 90% |        **89.7%** |         **66%** |
| disco   |      6.2 s |       8.3 ms |                100% |             100% |            100% |
| BRIGHT  |      5.2 s |       6.3 ms |                100% |             100% |            100% |
| MODERN  |      5.2 s |       5.1 ms |                100% |             100% |            100% |
| NEON    |      5.2 s |       5.6 ms |             **83%** |          **81%** |         **56%** |
| NEWS    |      7.2 s |       7.3 ms |                100% |             100% |            100% |
| PLAYFUL |      5.2 s |       6.5 ms |                100% |             100% |            100% |
| SIMPLE  |      5.2 s |      17.4 ms |                100% |             100% |            100% |
| TRAVEL  |      7.2 s |       7.1 ms |             **72%** |          **76%** |         **72%** |
| **All** |      5.2 s |       5.4 ms |                 97% |              97% |             90% |

Bold is under the 90% that package 0 asks for in the two columns before the last, so eight of the
eleven songs pass. That is 2,088 announced beats, 2,098 true ones and 525 announced bar lines.
People notice when a picture is 45 ms later than its sound, or 125 ms earlier
([ITU-R BT.1359](https://www.itu.int/rec/R-REC-BT.1359)), so 35 ms leaves a little for the rest of
the way to the screen.

In the dubstep the clock loses the beat once. The second build has more on the off-beats than on the
beats, and for its 14 seconds the clock counts those. In TRAVEL it starts half a beat off and finds
the beat later. In 3 of 8 pieces of that song the off-beat is stronger than the beat. In NEON even
the analysis of the whole song only agrees with 65% of the beats. By `steady.py`'s own measure the
last quarter of NEON lies 65 ms earlier than the rest, so some of its misses may be the song's.

**It knows when it is unsure.** `confidence` is the number of Readings in a row that fit, up to
three, divided by three.

| Confidence | Beats | Right |
| ---------- | ----: | ----: |
| 0          |    91 |   70% |
| 1/3        |    72 |   78% |
| 2/3        |    60 |   87% |
| 1          | 1,865 | 98.8% |

- **One way of counting.** Music Understanding goes back and forth between 70 and 140 BPM in the
  dubstep. When the clock followed, only three in four of its beats were right by any one count. Now
  it keeps the one it had when it was first sure.
- **The three songs from `songs.py`.** In house and in the waltz it finds every beat and is right
  every time. So are 98% and 100% of the bar lines it announces. Drum and bass is counted at 89 BPM.
  All 117 announced beats are right, and they are half of the true ones. That was with the songs as
  WAV. From the AAC in `SynesthiaTests/Songs` house and drum and bass do as well. In the waltz the
  clock changes its grid twice before the 13th second and finds 97.2%, all of them right.
- **Fast songs.** House at 170, 180 and 200 BPM, drum and bass at 190 and waltzes at 180, 200 and
  220 are all counted at half their tempo, and every beat is right. Only the waltz at 200 gets no
  more than 94%, because the clock counts its first six seconds at a third.
- **Fast songs counted in full.** Music Understanding never did that, so these Readings were made
  up, at 178, 190, 200 and 220 BPM, each beginning with another beat. The clock takes every second
  beat of them and stays with the same ones. It never began a new grid and found at least 99% of the
  beats, at half the tempo.
- **Three beats to the bar.** Waltzes at 100, 140 and 168 BPM: every beat within 35 ms, bar lines
  right 100%, 100% and 96% of the time.
- **Time to start.** From 66 points in these songs, a grid from a single Reading is right in 76% of
  the cases after 3 seconds of music, 88% after 4, 91% after 5 and 94% after 8. Waiting for two
  Readings that agree takes 5 seconds in the median, and that is what the clock does.
- **A new song without notice.** After a cut, a pause of 2 s and crossfades of 6 and 10 s, the clock
  was right again after 7.7 to 16.4 s. A Player that reports the new Track cuts that to the 5 s of a
  fresh start.
- **No beat at all.** Music Understanding always returns a grid, even for speech. In music, never
  more than one Reading in a row failed to fit. In speech it was up to 22, and in a pad without a
  beat 32. So the clock stops after three. It still ran 28% of the time during the speech and 24%
  during the pad, never with full confidence.
- **How many Readings.** One per 4.7 s of music.

What came before it and was worse: a predominant local pulse from the Analyzer's flux (22% of beats
within 35 ms) and a grid search over 12 s of onsets (82%).

## What a first play knows

[`first_play.py`](../../../scripts/songs/first_play.py) works out every value in the order of time
and never looks ahead. The sketches were drawn from its output.

### Drops

It follows the bass from 30 to 150 Hz, beat by beat. A Drop is a bar line on which the bass is 6 dB
louder than on any beat of the four bars before.

- **6 of the 8 Drops** in the built songs, 62 to 76 ms after they land. Both it missed are in the
  chillwave, where the bass grows all through the build. The Drop is then only 3.5 dB louder than
  the bar before it.
- **All 5** in the three songs of `songs.py`, after 61 to 72 ms.
- **One other place** in all eleven songs, where the bass of the chillwave returns after its break.
  A visualizer that makes something of that isn't wrong.
- **`build`** was between 0.35 and 0.56 at a Drop, and 0 in every verse and after every Drop. It
  also rises where the bass goes first at the end of a song. In the seven recordings, where no Drop
  was found, it rose in three, for a second to 0.08 and to 0.10, and four times in NEWS, to 0.26 at
  most and for about 12 seconds in all.

The rule was written with these songs at hand, so expect worse on others. And no famous Drop was
among them.

### How much is going on

`energy` is half loudness, against the loudest so far, and half drums. This is its median in each
part of the four built songs, from the third bar on.

| Song  | Intro | Verse | Build | Drop | Break |  End |
| ----- | ----: | ----: | ----: | ---: | ----: | ---: |
| house |  0.77 |  0.86 |  0.28 | 0.80 |  0.06 | 0.79 |
| chill |  0.72 |  0.69 |  0.60 | 0.74 |  0.29 | 0.48 |
| dub   |  0.51 |  0.74 |  0.14 | 0.50 |  0.06 | 0.46 |
| disco |  0.51 |  0.51 |  0.29 | 0.50 |  0.39 | 0.43 |

So it tells builds and breaks from the rest. It doesn't tell a Drop from a verse, which is what
`drop` is for. Pace can't do any of this live. In windows of 16 s it jumps between 21 and 64 while
the music stays the same.

### Who is playing

Music Understanding says 20 times a second how active voice, drums, bass and the rest are. A Reading
of 16 s can be asked for that too. Its last 2 s were compared with the analysis of the whole song,
54 times in 4 songs.

|                         | Voice | Drums | Bass | Other |
| ----------------------- | ----: | ----: | ---: | ----: |
| Mean difference, 0 to 1 |  0.01 |  0.04 | 0.05 |  0.02 |
| Correlation             |  0.81 |  0.95 | 0.95 |  0.99 |

There was next to no singing in these songs, so the number for the voice says little.

When a new part of a song begins, `drum` takes 2 to 7 seconds to get half way to its new value. A
Reading that asks for the instruments alone takes 0.09 s, whatever its length, and one every two
seconds would make that 2 to 5. It isn't worth three times the work.

### The count

The beats that visualizers see run on their own and follow the clock. Over all eleven songs that
count never went backward and never jumped. It runs at most 25% faster or slower to catch up.

When a new song begins, it goes on until there is a grid and then has to find it. That was tried
with the three songs of `songs.py` and two made-up ones at 172 and 190 BPM, any three of them one
after another in all 60 orders, each time with a Reading of the old song still under way. The clock
never used it. The count was on the new beats after two of them at most, and after 3.6 at 172 BPM.
The closest two beats were 341 ms apart. A pulse never comes less than 340 ms after the one before,
so there are at most three in a second.

## A whole song

- **Beats** 1.0 to 2.4 ms from the true ones (median), and every bar line right, in the four built
  songs. In the three of `songs.py` no beat and no bar line is more than 2 ms off, with the drum and
  bass at half its tempo. In the recordings, 100% within 35 ms in six and 65% in NEON.
- **Sections:** every true start was found, with up to 3 extra ones per song.
- **Speed:** 2.5 s for a song of 166 s, 47 to 140 times as fast as it plays.
- **One bad result.** One run right after macOS had prepared the models was 184 ms off, and it never
  happened again. So a map is only kept when three Readings of the same sound agree with it.
- **A kick and a hi-hat alone** at 126 BPM came back as 42.
- **Phrases and segments** are two and four bars long and begin on bar lines, or four and eight
  where it counts at half the tempo. The count of bars knows as much.
- **The key.** 61% of the Readings name the same key as the analysis of the whole song, and 73% do
  if a key and its relative count as the same. For the whole of the three songs from `songs.py` it
  was right, if one allows for that.

## Recognizing a song

A ShazamKit catalog of our own, on the Mac only, with signatures of 500 pieces of 240 s. ShazamKit
takes sound at 48, 44.1, 32 or 16 kHz and refuses anything else.

- **Size:** 158 to 200 bytes a second, so about 45 KB for four minutes. A lookup takes 1 ms.
- **Songs it knows:** 39 of 40 excerpts of 6 s, at low volume and with noise added, were found. No
  song was ever taken for another one in the catalog.
- **The place in the song** was right in 191 of 191 matches in the seven recordings. In the built
  songs, which repeat identical loops, it was right in 160 of 345. So a match alone doesn't say
  where a song is.
- **Several matches in a row.** They have to be as far apart in the song as the lookups were in
  time, to 0.2 s.

| In a row                                       | Right | Wrong |
| ---------------------------------------------- | ----: | ----: |
| two                                            |   266 |    19 |
| two, within 2 s of where the Player says it is |   266 |     0 |
| three                                          |   212 |     4 |
| four                                           |   168 |     0 |

The right ones were at most 5 ms off. What the Player says was not measured. The 2 s stand for a
Player that is wrong by up to that much.

- **Songs it doesn't know:** 8 of 40 matched something once. None matched twice in a row at
  positions 6 s apart.
- **No way to remove one.** A catalog can't drop a signature, and ignores new ones once a session
  uses it. It has to be built again.
- **In the App Sandbox** both ShazamKit with an own catalog and Music Understanding run with no
  entitlement but the sandbox itself, and without a network.

## What it costs

- **A Reading** of 16 s takes 125 ms, 139 ms with the instruments, and about 222 ms with the key,
  that one with two others running next to it. Windows of 12 and 20 s take about 103 and 140.
- **The same sound twice** gives beats up to 0.25 ms apart. So anything that has to come out the
  same every time needs Readings that were kept.
- **The sound for it** is 32 KB a second at 16 kHz in 16 bits. That is half a megabyte for 16 s and
  8 MB for four minutes.
- **Drawing goes on undisturbed.** With one Reading after another in the background, the GPU time of
  three sketches at 2880 × 1800 went from 0.79, 1.83 and 1.74 ms to 0.78, 2.06 and 1.77.
- **The first use** in a new app or after a macOS update takes 20 to 24 s, because macOS prepares
  the models then. For rhythm alone it is 7 s. macOS keeps the result.
- **One long session** that is fed live answers only when the sound ends, and grows to 136 MB for
  166 s. That is why there are many short Readings.
- **The visualizers:** see [the table](visualizers.md#what-the-sketches-do-today). Each number is
  the median of 60 frames rendered one after another into a texture, after 40 to warm up.

## Whether one can see the beat

[`Beat.swift`](../../../scripts/visualizers/Beat.swift) adds up everything that gets brighter from
one frame to the next, and everything that gets darker, over a grid of 40 × 25 cells. Then it sorts
the frames by their place in the beat. The beats are the true ones, which the script that wrote the
song knows, so a clock that is wrong would show here as well. That gives two numbers.

- **Beat share.** How much of the ups and downs the place in the beat explains. A picture that does
  the same on every beat has 1, and one that ignores the beat has 0. Moving on every second beat is
  as good, because that is how the clock counts fast songs.
- **Timing.** How long after a beat the 50 ms begin in which the picture changes most.

It isn't fooled. The same frames sorted by a tempo the song doesn't have get 0.12 at most, and a
pulse that is off the tempo gets 0.03. A pulse that comes half a beat late in the house gets a share
of 0.89 and is found to be 234 ms off.

Each sketch ran through five passages at 1920 × 1200. They are ten seconds of a verse and ten from a
Drop on, in house and in drum and bass, and ten of the waltz. The two seconds after a Drop don't
count, because there the Drop itself is what changes.

- **Beat share.** All 17 have at least 0.4 in all five. Cathedral is lowest with 0.42 and Laser Show
  next with 0.43.
- **Timing.** In 16 of the 17 the change begins at most 14 ms from the beat in every passage.
  Lissajous is up to 42 ms off, because its trace also follows loud kicks between two beats.
- **In a small window**, 480 × 480, all of them have at least 0.45. Only Lissajous loses its timing
  there. In three of the five passages it is 68 to 170 ms off.

What the first round of sketches taught:

- **Six were under 0.4**, and one can watch those for a while without knowing where the beat is. Ink
  had 0.06 in a verse.
- **What helped was movement.** Ink's water now surges on every beat and all but rests in between,
  which took it to 0.90 in a verse. Kaleido turns and grows in steps. Laser Show and Cathedral move
  on the beat too.
- **What didn't help was light.** When all lasers got brighter on every beat, macOS's flash detector
  gave the picture 66 of 100.
- **Doing the same on every beat helped too.** Fireworks opened three shells on some beats and one
  on others, and stayed under 0.4 in the drum and bass. With two on each it has 0.49 there.
- **Marbling was 70 ms late** although its paint fell on the beat, because the radius of a drop grew
  evenly and most of its area came at the end.

The limits of 0.4 and 50 ms are my own reading of the pictures. Nobody has tapped along yet.

## Whether the bands show

`bands` in [`main.swift`](sketches/main.swift) draws the same ten seconds four times, once as they
are and three times with a third of the spectrum filtered out of the sound. The filters cut at 240
Hz, where the Analyzer's bass ends, and at 2 kHz, between its middle and its treble. Beat and song
stay as they are. The Analyzer's automatic gain is off, or it would turn up what is left of a song
without bass. Then the pictures are compared, over the same 40 × 25 cells as above. The busiest
twentieth of them counts, because a ring at the edge that follows the treble is enough. The numbers
are the lowest of the five passages.

- **What a number means.** At 3 to 5%, as in Ferrofluid without the bass, one sees the difference
  when one knows where to look. At 11%, as in Pulsar without the bass, nobody could miss it. So 3%
  is the least a visualizer has to do.
- **Four sketches ignore the spectrum** and get 0. They are Silk, Fireworks, Marbling and
  Murmuration. Cymatics only trembles with how loud it is, which makes 2.1% without the bass.
- **Mycelium, Ink and Lissajous** are above 3% with all three. Two of them are simulations, where a
  small difference grows by itself, and in Lissajous the sound is the picture. So these numbers say
  less than the others.
- **Laser Show and Cathedral** stay under 3% with all three, although a part of each is a spectrum.
  It is too small in the one and too faint in the other.
- **Treble** does next to nothing in the remaining seven. In Night Drive its part is too low and too
  far out, in Event Horizon it is transparent, in Medusa and Rain it is faint, and in Ferrofluid the
  spikes stop at two thirds of the spectrum. Pulsar and Kaleido get to 1.2 and 1.1%.

## Without the clock

A shipped build doesn't let Music Understanding listen to system audio, so there
[the count follows the Hits](../09-synesthia-2.md#without-the-clock). The same five passages, drawn
that way, show what is lost.

| Passage                       | On the beat with the clock | Going by Hits |
| ----------------------------- | -------------------------: | ------------: |
| House, a verse                |                   17 of 17 |      14 of 17 |
| House, from a Drop on         |                         17 |             3 |
| Drum and bass, a verse        |                         17 |             0 |
| Drum and bass, from a Drop on |                         17 |             2 |
| Waltz                         |                         17 |             2 |

- **The beat.** In the verse of the house, 14 of 17 are on it, with a beat share of 0.40 to 0.70. In
  the other four passages Event Horizon and Rain manage it three times each, Lissajous once and the
  rest never. Most get 0.02 to 0.3. The Hits of 1.4 leave beats out and come between them, and a
  count that follows them does the same.
- **What the count is good for.** When it simply ran at 120 BPM, Marbling and Fireworks had a beat
  share of 0.03 even in the verse of the house. Now they have 0.67 and 0.65. The others moved by
  0.16 at most there. That is the only passage I compared.
- **Flashing.** At 1920 × 1200 Kaleido fails in one passage of the drum and bass, with 31% where 25%
  is the limit. At 480 × 480 Cathedral fails once, by macOS's detector with 12 of 100, Laser Show
  once with 28%, and Pulsar in all five. The last two fail there with the clock as well.

## In silence

The sketches also got 16 seconds of nothing, with the count running at 120 BPM and no pulses, as the
plan wants it. Fourteen change by 3 to 50% within a second, by the measure from above, and Rain by
1.7%. Two stand still. Ink is an empty sheet of paper, with 92% the brightest picture of all, and
Lissajous a dot.

## At other frame rates, for ten minutes and coming in

These numbers come from a changed copy of the sketches that isn't in the repository. Package 2
builds the same checks into the app's own tool. All of them ran at 640 × 400 and in the house, and
before the last change to the count, which moved the beat share of some sketches by up to 0.05.

- **Frame rates.** Eight sketches carry something over from one frame to the next. Ported as the
  plan says, with steps of 1/60 s, their beat share at 30 frames a second is 0.96 to 1.05 times what
  it is at 60, and their brightness 0.98 to 1.04 times. At 120 nothing changes. With one step per
  frame instead, six of the eight are off by more than a tenth in one of the two.
- **Ten minutes.** With 75 seconds on repeat, the eighth round was 0.95 to 1.02 times as bright as
  the second one. Nothing fills up, burns in or dies out.
- **Coming in.** How bright each of the eight is one second after it comes in, against a run that
  has been playing for 20 seconds. Three places in the song were tried, and this is the one furthest
  off.

| Before it comes in     | Cymatics |  Ink | Mycelium | the other five |
| ---------------------- | -------: | ---: | -------: | -------------: |
| ten seconds of silence |     1.34 | 1.27 |     0.61 |   0.92 to 1.21 |
| five seconds of music  |     1.17 | 1.18 |     0.44 |           1.00 |
| ten seconds of music   |     1.09 | 1.07 |     0.74 |   0.99 to 1.00 |

## Flashing

[`Flash.swift`](../../../scripts/visualizers/Flash.swift) has four limits. Three come from WCAG,
and the fourth is macOS's. To pass them is a good sign and no proof of conforming to WCAG.

**WCAG.**
[Success criterion 2.3.1](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html)
allows more than three flashes in a second only on less than a quarter of any 10° of the view. A
flash is a pair of opposite changes of at least 10% of full luminance, with the darker side below
80%, or a pair of changes to and from a saturated red. The picture is averaged over 160 × 100 cells,
and 10° are taken as a fifth of its width, as on a 27-inch display at arm's length.

Taken by the letter, with cells this small, that forbids nearly everything that moves, because every
thin line that passes a cell makes it flash. So there are three counts, and none may cover more than
25% of any 10°.

- **In step.** Cells that flash too often and turn at the same moment, whichever way. That finds
  strobes, also when half of the stripes get brighter while the others get darker. Above seven
  flashes a second, the same moment means the same frame.
- **In patches.** Patches of 1.25° that flash too often, together or not. Fine lines average out in
  them.
- **Red.** Cells or patches that go to or from a saturated red too often, counted in both of these
  ways. WCAG 2.2 and WCAG 2.0 define that differently, and [either is enough](#red-close-to-black).

**macOS.** `MAFlashingLightsProcessor` in MediaAccessibility is what macOS dims flashing video with.
It gives each frame a number from 0 to 100, and a picture may not get more than 10. One it can't
judge fails. That is stricter than WCAG in one way. A strobe over the whole screen at 2 Hz is
allowed there and gets 53 here.

- **All 17 sketches pass** in the five passages at 1920 × 1200. Laser Show comes closest with 22% in
  step, and then Fireworks with 17% in patches. macOS gives none more than 5 of 100.
- **A small window is harder.** At 480 × 480 two of them fail. Pulsar's lines are as many pixels
  wide as in a large window, and it gets up to 98% in patches. Laser Show gets 26% in step after a
  Drop.
- **Ten pictures check the check.** Seven strobes all fail with 100%. They cover everything or one
  corner, or change between two grays, between two reds or as stripes that trade places, and the
  last two come at 5 and at 15 Hz. Three soft pulses get 0%. macOS's detector misses the grays, the
  reds and the stripes, which is why there are four limits. `make visualizers ARGS=--self-test` has
  four more: patches that flash out of step, which only the count in patches finds, and the three dark
  reds below. It asks for each count by itself, so that none can break unnoticed.
- **More strobes, made up in code.** Six forms from 4 to 30 Hz all fail, as long as 60 frames a
  second can show enough of their swing. At 2 Hz all six pass, as they should.
- **It found something.** Until lately it missed flicker above 10 Hz. With that repaired, Kaleido
  failed after a Drop, with 30% in step. While the picture grows on a beat, lines that are drawn
  once per frame leave a comb behind, and the comb flickered. Now each line is drawn along the whole
  way it moves in a frame, and that made it 0%.
- **A Pulse is measured at its strongest.** The app has it follow the energy, from 0.3 to 1. Flashing is
  looked for with all of them at 1, because the next song may have that much energy all the way through.
  That matters most in light Palettes: at 480 × 480 the Tunnel had 36% in Mono and Nebula 30% with a light
  cover, and by Hits macOS's detector gave them 17 in Violet and 15 in Ember. All of that is repaired.
- **The songs are played by the app's own code.** The first measurements read stored first plays from a
  Python script. Now the Beat Clock and `SongFollower` play them, with stored Readings, and what they say
  is close: the same Sections, and Drops within 0.02 of a beat. Only the drum and bass is counted from
  another beat. The built-ins look the same to that. The Tunnel flashes a little more in the waltz, with
  13% where it had 9%, and the others as much as before.
- **A Song Map brings a Build to 1.** On a first play it stays below, and `toDrop` says nothing. So the
  last six seconds of three Builds and the Drops after them are looked at as well, with a map, also in every
  Palette and with every slider. It found what nothing else did: 36% for Nebula in Ember, 38% for Holidays
  with Flicker at 2 and 36% with its fire in red and green, and 29 of 100 from macOS's detector for Aurora
  with two ribbons. All four are changed.
- **By the Hits a Build is the hardest part.** A roll of the snare makes two to three Pulses a second there, where
  the clock counts one or two in the drum and bass. After that song's Drop, the Hits set off none for ten
  seconds. So the three Builds are looked at by the Hits as well. That found 30% in Aurora with Sensitivity at 3,
  and in Holidays 28% with Speed at 3 and 27% with Flicker at 2. All of that is changed.
- **A Build on a first play needs a look too**, with the clock and no map. There Night Drive gets its highest
  number in another Palette, 20% in Ocean. The other way round, a map outside of the Builds isn't looked at. It
  was once, for the first six, and none was over 25%, but Holidays was at exactly that with its fire in blue and
  silver, after the Drop of the house. No single setting gets more anywhere.
- **The first minute isn't enough.** Every check used to begin when the app had just been launched. After
  100 seconds Nebula had 28% with nothing changed, because its turbulence went by the time since launch
  multiplied by the treble. Now that is added up from frame to frame, and the five passages come 0, 100,
  300, 1,000 and 3,000 seconds after launch.
- **macOS's detector wants the Mac to itself.** In three runs the same passage of Laser Show got 0,
  0 and 10 of 100. The 10 came with three other checks running. The numbers here are from checks
  that ran one after another.

### Sliders at their ends

Nobody had looked at the sliders until all else was done, and four of the five built-ins failed with some
of them, in numbers that are far beyond the limit. This is what each of those gets at 480 × 480. The column
"before" is from the first minute after launch, with the clock or by Hits, whichever was worse, and no other
slider or option had more than 25% then. "Now" is the worst with all that is looked at today: later after
launch, with red by both definitions, with a map, and in the Builds by the Hits.

|          | the slider      |           before |        now |
| -------- | --------------- | ---------------: | ---------: |
| Nebula   | Glow 2.5        |              83% |        17% |
|          | Speed 3         |              83% |        11% |
|          | Density 0.1     | 56%, detector 11 |        17% |
|          | Sensitivity 3   |              53% |        19% |
| Tunnel   | Speed 3         |             100% |         9% |
|          | Sensitivity 3   |              63% |        19% |
|          | Glow 2.5        |              52% |        17% |
|          | Ripple 2        |              47% |        11% |
|          | Bend 0          |              30% |        11% |
|          | Bend 2          |              27% |        16% |
|          | Sensitivity 0.2 |      detector 41 | detector 0 |
| Aurora   | Sensitivity 3   |              61% |        14% |
| Holidays | Speed 3         |              89% |        20% |

The sliders were factors, and three times as fast or two and a half times as bright is a different
picture. [Showing the beat](../../visualizers.md#showing-the-beat) has what was done about each of them.
Now `make visualizers` looks at every slider at both ends, in the visualizer's own Palette and in Mono. The
worst of all are 23% in Holidays, 22% in Nebula and Bars, 20% in the Tunnel, 19% in Aurora and 18% in Night
Drive.

- **Night Drive** came later and passed, until songs had a map. Then it got 33% with Speed at 3 and 27% at 1.5,
  right after a Drop. A beat, the ripple of the Drop and the next row of the road all lit the same ground one
  after the other. The beat has less light now while the ripple is on its way, and less with more Speed.
- **In Mono, nine ends failed that pass in the visualizer's own Palette**, in the Builds, by the Hits or with a
  map. In Mono every light is a bright one. In their own Palettes these nine had 16 to 22%, but so did others that
  pass in Mono, so every end is tried there now. And the light of a beat goes by how light the Palette is
  ([Showing the beat](../../visualizers.md#showing-the-beat)):

  |        | the slider      | before | now |
  | ------ | --------------- | -----: | --: |
  | Nebula | Impact 2        |    42% | 20% |
  |        | Glow 2.5        |    39% | 19% |
  |        | Sensitivity 3   |    36% | 16% |
  |        | Form 0          |    31% | 16% |
  |        | Form 2          |    30% | 19% |
  | Tunnel | Sensitivity 3   |    36% | 20% |
  |        | Glow 2.5        |    28% |  9% |
  |        | Pulse 2         |    28% | 13% |
  | Aurora | Wave height 0.6 |    28% | 19% |

- **It takes one at a time.** Two at once can still flash: with Speed and Sensitivity both at 3, Holidays gets
  30%, the Tunnel 23% and Night Drive 22%.
- **In between the ends** it was tried by hand: Night Drive at seven Speeds from 1 to 3, with 19% at most, and
  Holidays and Aurora at the values around 1.5 and 2 of the sliders that had failed in them, with 17%. For the
  others that was done before anything had a map.
- **It takes longer than all the other checks together.** When five visualizers were run with thirteen passages for
  each end, that needed 25 minutes on a quiet Mac. The Builds by the Hits made it sixteen and Mono twenty-two.

### Red close to black

Black has no place in the CIE 1976 diagram, and by that WCAG 2.2 says when red flashes. This took three
attempts, and four of the five built-ins had to be changed for the last.

**The first rule jumped.** It put everything darker than 0.5% of white where white is, and everything else
where its color is. So a wall in a steady dark red, a trace brighter in one frame and a trace darker in the
next, went from white to full red and back, and counted as a strobe. Nobody can see that.

**The second lost something.** Every color gets 0.13% of white added before it is looked up, as if the
display reflected a little of the room. That takes the jump away and still finds a red strobe out of black,
from 2.32% of the full red on, where it was 2.35%. But it asks for a dark end that is practically black,
below 0.2% of the full red. A strobe between 1% and 40% of it didn't count as red, because both have
the same place in the diagram, and it didn't count as light either, because that is 8% of white.

**So there are two definitions now, and either is enough.** The other one is from
[WCAG 2.0](https://www.w3.org/TR/WCAG20/#general-thresholddef): one end is a red with at least 80% of its light in
the red, as in the first, and R − G − B changes by more than a sixteenth of the full red. It has no trouble
with black, and none with two reds in the same place. But it doesn't see a red below that sixteenth, so
neither could go.

Three pictures hold them there:

- `strobe-dark-red` goes between black and 3% of the full red. Only the diagram finds it.
- `strobe-deep-red` goes between 1.8% and 25% of it. Only R − G − B does.
- `embers` goes between 1.8% and 4.2% of it and must not count. By the first rule it had 100%.

This is what the five got at 480 × 480 before they were changed for it, in red alone and without a map. Both
definitions together give the same as R − G − B alone in every row, because the diagram finds nothing more
here. The last column doesn't compare with the others: it is what flashes most in them now, in red or in
light, also with a map and in the Builds by the Hits, and with a slider in Mono too.

|          |               | the first rule | the diagram alone | R − G − B alone | now, red or light |
| -------- | ------------- | -------------: | ----------------: | --------------: | ----------------: |
| Nebula   | its own       |             2% |                0% |              2% |               13% |
|          | in Ember      |            52% |                5% |         **30%** |               13% |
|          | with a slider |             6% |                2% |              8% |               22% |
| Tunnel   | its own       |            61% |                0% |         **38%** |               13% |
|          | in Ember      |            67% |                0% |         **55%** |               14% |
|          | with a slider |            72% |                3% |         **67%** |               20% |
| Aurora   | its own       |             0% |                0% |             20% |               13% |
|          | in Ember      |            27% |                0% |             22% |               11% |
|          | with a slider |             5% |                0% |         **31%** |               19% |
| Bars     | its own       |             0% |                0% |              3% |               11% |
|          | in Ember      |             0% |                0% |              0% |                9% |
|          | with a slider |             3% |                2% |             20% |               22% |
| Holidays | its own       |             0% |                0% |         **28%** |               17% |
|          | in Ember      |             0% |                0% |         **28%** |               17% |
|          | with a slider |             3% |                3% |         **39%** |               23% |

- **Nobody would call all of that a flash.** With its own Palette and nothing changed, Holidays had 28% in
  the house, 16 seconds in. Those are the tips of orange flames, which lick over the bricks behind them.
  The flames have 74 to 78% of their light in the red, so they don't count. The dark bricks have 81 to
  87%, and so every tip that comes and goes is a change to or from a pure red. The definition was made for
  a whole screen, and it stays as it is.
- **Turning the light down is no way out.** The Tunnel passes with an eighth of its light, and then there
  is nothing to look at. What helps is a red that isn't pure, and
  [Showing the beat](../../visualizers.md#showing-the-beat) says how that is done.
- **What it cost.** In the Tunnel, reds turned orange or pink, and in Nebula orange or maroon. In Aurora
  only the bright ones did, and its dark ones still get 11% in Ember. The bricks around the fire in Holidays
  are grayer. Its fire in red and green stays red, or it would be pink. It burns more calmly instead,
  and with 23% it is as close to the limit as anything gets.
- **The 17 sketches haven't been measured with this**, and their table is from the first rule, by which
  they had 3% in red at most. In whichever of them a red comes and goes, it will be found when it is built.

## Not measured

- **Released songs.** The recordings are background music from Apple's apps. How the clock does on
  the songs people listen to is the first thing package 0 has to find out.
- **Any other Mac.** Not the M5 in the MacBook Air, and not an M1 or the A18 Pro in a MacBook Neo,
  which are probably the slowest that macOS 27 runs on.
- **Music from the tap.** Songs were fed from files. The tap delivers the same samples, but nobody
  has watched the clock run on Spotify for an hour.
- **Songs that change their tempo.** Live drummers, rubato, classical music. Expect trouble there.
- **When sound and picture really arrive.** The built-in speakers report 16.7 ms and the app ignores
  that. What Bluetooth and AirPlay report, and whether it is true, isn't known.
- **Player Control from a sandboxed build.** The dictionaries of Music and Spotify declare the
  access groups. Neither app was running, and Spotify isn't installed here.
- **CI.** Whether GitHub's runner has the models of Music Understanding, and whether ShazamKit runs
  there.
- **Stripes that stand still.** [ITU-R BT.1702](https://www.itu.int/rec/R-REC-BT.1702) warns of more
  than five pairs of light and dark stripes when they fill more than 40% of the screen, or 25% when
  they jump or trade places. What flows smoothly one way is exempt. No check here looks for that.
  Pulsar is the one to worry about, with its 74 lines.
- **Power.** One Reading of 0.14 s every 6 s should be little. A battery would tell.
