# Test songs

Three songs that a script wrote, so that every beat, bar line and Drop in them is known. House at
128 BPM has Builds and two Drops, drum and bass at 178 has two Drops, and a waltz at 140 has one.
They are in `SynesthiaTests/Songs`, as AAC, each with what is known about it. The tests and
`make visualizers` use them.

What is known about the Demo Track lies there as well, in `demo-truth.json`. The song itself is
`Synesthia/Resources/DemoLoop.m4a`. `scripts/make_demo_loop.py` writes both, and `make demo-track`
then runs `check-demo.sh` on them.

`make test-songs` writes the three again, which only a change to a song needs. It wants
[uv](https://docs.astral.sh/uv/), which fetches the NumPy. `make.sh` says what each file is.

| File            | What it does                                                                     |
| --------------- | -------------------------------------------------------------------------------- |
| `songs.py`      | writes the songs, and their beats, bar lines and Drops                           |
| `analyze.swift` | asks Music Understanding about a song, or about its last 16 seconds every second |
| `beat_clock.py` | the reference for the Beat Clock: keeps count from those Readings                |
| `first_play.py` | the reference for what a visualizer is told the first time a song plays          |
| `score.py`      | says how well the clock does on a song whose beats are known                     |
| `judge.py`      | the rule behind that score. `make healthcheck` tests it, in plain Python         |
| `check_demo.py` | says whether the Demo Track is heard as it was written                           |
| `steady.py`     | finds the beats of a song nobody wrote down, if its tempo is steady and known    |
| `score-clock`   | `make score-clock`: the app's own Beat Clock on these songs, with fresh Readings |
| `song-map`      | `make song-map`: the Song Map that the app makes of any file, and what is in it  |
| `compile.sh`    | makes those two out of the app's sources                                         |

`make song-map ARGS="--map <folder> <file>"` also writes the map as the app stores it. If it lies next to
its song in the app, as `<name>.songmap`, the app takes that one and doesn't analyze the song.

The [measurements](../../docs/plans/09-synesthia-2/measurements.md) for Synesthia 2.0 were made with
these.
