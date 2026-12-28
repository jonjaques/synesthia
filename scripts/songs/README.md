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

The [measurements](../../docs/plans/09-synesthia-2/measurements.md) for Synesthia 2.0 were made with
these.
