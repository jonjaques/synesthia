# Test songs

Songs that a script wrote, so that every beat, bar line and Drop in them is known. House at
128 BPM has Builds and two Drops, drum and bass at 178 has two Drops, and a waltz at 140 has one.
They are in `SynesthiaTests/Songs`, as AAC, each with what is known about it. The tests and
`make visualizers` use them.

The right channel of those three is the left one, 5 ms later. In a fourth, `stereo`, every instrument has
a place of its own: the notes of a chord go from left to right, the hi-hat and the melody from side to side,
and kick and bass are in the middle. It is for whatever has to tell the two channels apart. It has house
beats at 124 BPM and one Drop.

What is known about the Demo Track lies there as well. The song itself is
`Synesthia/Resources/DemoLoop.m4a`, and `make demo-track` writes all of it, in two steps:

- `scripts/make_demo_loop.py` writes the song and `demo-truth.json`, with its beats, bar lines, Sections
  and Drops.
- `demo-map.sh` writes the Song Map that the app brings along, and `demo-analysis.json`, which is what
  Music Understanding said about the song. If the map isn't right, neither is written. After a change to
  the rules in `SongMapper`, `make demo-map` does only this step.

`make test-songs` writes the four again, which only a change to a song needs. It wants
[uv](https://docs.astral.sh/uv/), which fetches the NumPy. `make.sh` says what each file is, and
`scripts/songs/make.sh stereo` writes only that one.

| File            | What it does                                                                     |
| --------------- | -------------------------------------------------------------------------------- |
| `songs.py`      | writes the songs, and their beats, bar lines and Drops                           |
| `analyze.swift` | asks Music Understanding about a song, or about its last 16 seconds every second |
| `beat_clock.py` | the reference for the Beat Clock: keeps count from those Readings                |
| `first_play.py` | the reference for what a visualizer is told the first time a song plays          |
| `score.py`      | says how well the clock does on a song whose beats are known                     |
| `judge.py`      | the rule behind that score. `make healthcheck` tests it, in plain Python         |
| `demo-map.sh`   | `make demo-map`: writes the Demo Track's Song Map, if it is right                |
| `check_demo.py` | says whether that is so, and whether the song is heard right without a map too   |
| `steady.py`     | finds the beats of a song nobody wrote down, if its tempo is steady and known    |
| `score-clock`   | `make score-clock`: the app's own Beat Clock on these songs, with fresh Readings |
| `song-map`      | `make song-map`: the Song Map that the app makes of any file, and what is in it  |
| `compile.sh`    | makes those two out of the app's sources                                         |

`make song-map ARGS="--map <folder> <file>"` also writes the map as the app stores it. If it lies next to
its song in the app, as `<name>.songmap`, the app takes that one and doesn't analyze the song. The Demo
Track has one.

None of these needs speakers. They hand Music Understanding the sound, as the app does, because with a file
it asks Core Audio for the devices first, and waits for good when those don't answer.

## What was measured

In December 2026, on a Mac mini with an M6 and macOS 27.2.1, before the app had any of this. These numbers
are why the clock and the rules for Drops are as they are, so measure before and after you change either.
[ADR 0006](../../docs/adr/0006-the-beat-comes-from-the-last-16-seconds.md) has the ways that were tried and
left, and [the roadmap](../../docs/roadmap.md#what-nobody-knows-yet) has what nobody has measured.

### The songs

Eleven, 55 to 213 seconds long, all with a steady tempo. None of them can go into the repository, so nobody else can
repeat these tables. What there is instead:

- `make score-clock` has the app's clock listen to the test songs, and says how many beats are right.
- For a song of your own with a steady tempo, `steady.py` finds the beats, `analyze <song> 16 1` writes the Readings, and
  `score.py` says how well `beat_clock.py` does with them. `make.sh` shows how to compile `analyze`.

What the eleven are:

- **Four built ones**, house at 128 BPM, chillwave at 100, dubstep at 140 and disco at 120, put together from
  Apple's loops on an exact grid. So every beat, every bar line and both Drops of each are known.
- **Seven recordings** of music that comes with Apple's apps, in capitals below. `steady.py` found their beats
  from the sound alone, because Music Understanding can't be its own judge. On the four built songs it was
  6 ms off at most. The bar lines of the recordings do come from Music Understanding.

### The clock

`score.py` pairs every announced beat with one true beat. It is right when it is at most 35 ms off. People
notice when a picture is 45 ms later than its sound, or 125 ms earlier
([ITU-R BT.1359](https://www.itu.int/rec/R-REC-BT.1359)), so 35 ms leaves a little for the rest of the way to the
screen. The clock gets ten seconds to start, and from then on it has to find the beats, all at the song's tempo or all
at half of it. The limit is 90% in both numbers for songs like these and 95% for the test songs.

| Song    | Runs after | Median error | Announced and right | Found after 10 s | Bar lines right |
| ------- | ---------: | -----------: | ------------------: | ---------------: | --------------: |
| house   |      5.2 s |       0.9 ms |                100% |             100% |             96% |
| chill   |      5.2 s |       2.0 ms |                100% |             100% |            100% |
| dub     |      6.2 s |       7.4 ms |                 90% |        **89.7%** |             66% |
| disco   |      6.2 s |       8.3 ms |                100% |             100% |            100% |
| BRIGHT  |      5.2 s |       6.3 ms |                100% |             100% |            100% |
| MODERN  |      5.2 s |       5.1 ms |                100% |             100% |            100% |
| NEON    |      5.2 s |       5.6 ms |             **83%** |          **81%** |             56% |
| NEWS    |      7.2 s |       7.3 ms |                100% |             100% |            100% |
| PLAYFUL |      5.2 s |       6.5 ms |                100% |             100% |            100% |
| SIMPLE  |      5.2 s |      17.4 ms |                100% |             100% |            100% |
| TRAVEL  |      7.2 s |       7.1 ms |             **72%** |          **76%** |             72% |

Eight of the eleven pass. In the dubstep the second Build has more on the off-beats than on the beats, and for
14 seconds the clock counts those. In TRAVEL the off-beat is stronger than the beat in 3 of 8 places. NEON may not
be as steady as `steady.py` takes it to be.

- **`confidence` means something.** It is the number of Readings in a row that fit, up to three, divided by
  three. Of the beats announced at 0, 1/3, 2/3 and 1 it was right with 70, 78, 87 and 98.8%. That is why Pulses
  are weaker while the clock is unsure.
- **One way of counting.** Music Understanding goes back and forth between 70 and 140 BPM in the dubstep. When the
  clock followed, only three in four of its beats were right by any one count. So it keeps the count that it had
  when it was first sure.
- **Two Readings before it starts.** From 66 places in these songs, one Reading alone is right in 76% of the cases
  after 3 seconds of music, 88% after 4, 91% after 5 and 94% after 8. Two that agree take 5 seconds in the median.
- **Three misses before it stops.** Music Understanding always returns a grid, even for speech. In music never more
  than one Reading in a row failed to fit, in speech up to 22 and in a pad without a beat 32. With the limit of
  three the clock still ran 28% of the time in speech, never with full confidence.
- **Fast songs** come back at half their tempo. House at 170 to 200 BPM, drum and bass at 190 and waltzes at 180 to
  220 are counted that way, and every beat is right. Only the waltz at 200 gets no more than 94%. Readings that
  count such songs in full had to be made up, and the clock takes every second beat of them.
- **A new song without notice** takes 7.7 to 16.4 seconds after a cut, a pause of two seconds or a crossfade. A Player
  that reports the Track cuts that to the 5 seconds of a fresh start.

What was tried first and was worse: a pulse from the Analyzer's flux found 22% of the beats within 35 ms, and a
search for the grid over 12 seconds of onsets 82%. The jump in the bass that 1.4 went by found 18% in the median
song, 38 ms late, and half of its pulses weren't on a beat.

### A first play

`first_play.py` hears 6 of the 8 Drops in the built songs, 62 to 76 ms after they land, and all 5 in three
test songs, the house, the drum and bass and the waltz. Both that it missed are in the chillwave, where the bass
grows all through the Build, so the Drop is only 3.5 dB louder than the bar before it. In all eleven songs it
found one that isn't there, where the bass of the chillwave returns after its break. The rule was written with these
songs at hand, so expect worse on others.

`energy`, half loudness and half drums, is 0.5 to 0.9 in verses and Drops of the built songs, 0.1 to 0.6 in Builds
and 0.06 to 0.4 in breaks. So it tells those from the rest, and not a Drop from a verse. Music Understanding's own
pace can't do even that. In windows of 16 s it jumps between 21 and 64 while the music stays the same.

Who plays comes from the last 2 seconds of a Reading, which are nearly as good as the analysis of the whole song: on
average 0.01 to 0.05 off, on a scale from 0 to 1. It takes 2 to 7 seconds to get half way to its new value when a part of the song
begins. Readings of the instruments alone every two seconds would make that 2 to 5, for three times the work.

### A whole song

Music Understanding is 2.4 ms off at most in the median beat of the built songs, with every bar line right. It takes
2.5 s for a song of 166 s. One run right after macOS had prepared its models was 184 ms off from beginning to end and
never happened again, which is why a map that is kept has to fit three Readings of the same sound. A kick and a hi-hat
alone at 126 BPM came back as 42. Its phrases and segments are two and four bars long and say no more than the count of
bars does. In 61% of the Readings the key is that of the whole song, or in 73% if one takes a key and its relative as
the same.

The same sound twice gives beats up to 0.25 ms apart. So whatever has to come out the same every time, like the
tests and `make visualizers`, goes by Readings that were kept.
