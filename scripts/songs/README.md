# Test songs

Three songs that a script wrote, so that every beat, bar line and Drop in them is known. House at
128 BPM has Builds and two Drops, drum and bass at 178 has two Drops, and a waltz at 140 has one.
They are in `SynesthiaTests/Songs`, as AAC, each with what is known about it. The tests and
`make visualizers` use them.

`make test-songs` writes all of it again, which only a change to a song needs. It wants
[uv](https://docs.astral.sh/uv/), which fetches the NumPy. `make.sh` says what each file is.

| File            | What it does                                                                     |
| --------------- | -------------------------------------------------------------------------------- |
| `songs.py`      | writes the songs, and their beats, bar lines and Drops                           |
| `analyze.swift` | asks Music Understanding about a song, or about its last 16 seconds every second |
| `beat_clock.py` | the reference for the Beat Clock: keeps count from those Readings                |
| `first_play.py` | the reference for what a visualizer is told the first time a song plays          |
| `score.py`      | says how well the clock does on a song whose beats are known                     |
| `judge.py`      | the rule behind that score. `make healthcheck` tests it, in plain Python         |
| `steady.py`     | finds the beats of a song nobody wrote down, if its tempo is steady and known    |

The [measurements](../../docs/plans/09-synesthia-2/measurements.md) for Synesthia 2.0 were made with
these.
