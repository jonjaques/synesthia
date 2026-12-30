# Sketches

Seventeen visualizers in their first form, drawn from real sound by a small command-line program.
They exist so that [Plan 9](../../09-synesthia-2.md) can show pictures, costs and checks and not
only ideas. The app doesn't contain them, no target builds them, and they go when the plan is done.

## Run it

You need Xcode 27.3 with the Metal toolchain and macOS 27. From the root of the repository:

```bash
docs/plans/09-synesthia-2/sketches/build.sh
cd build/sketches
./sketches silk,night-drive house.wav house-first.json . 1920 1080 6 20 40
```

That writes `silk-0.png`, `silk-1.png` and the same for Night Drive, at 20 and 40 seconds into the
song, each after 6 seconds of warm-up. The first `build.sh` also puts the three songs of
`SynesthiaTests/Songs` there, as WAV.

| File                  | What it is                                                               |
| --------------------- | ------------------------------------------------------------------------ |
| `house.wav`           | the song, and the same for `drum-and-bass` and `waltz`                   |
| `house-truth.json`    | its beats, bar lines and Drops, known because a script wrote it          |
| `house-readings.json` | what Music Understanding says about the last 16 seconds, again and again |
| `house-first.json`    | what a visualizer would be told on a first play, 60 times a second       |

The names are `night-drive`, `event-horizon`, `silk`, `cymatics`, `fireworks`, `mycelium`, `ink`,
`ferrofluid`, `pulsar`, `kaleido`, `laser-show`, `medusa`, `marbling`, `murmuration`, `cathedral`,
`lissajous` and `rain`, and `all` is all of them.

What comes after the size decides what the program does.

| Mode                                | Result                                                                                      |
| ----------------------------------- | ------------------------------------------------------------------------------------------- |
| `<warm-up> <time> …`                | one PNG per time                                                                            |
| `cost <time>`                       | GPU milliseconds per frame, and memory                                                      |
| `check <time> <duration> <warm-up>` | whether the picture follows the beat, and whether it flashes                                |
| `bands <time> <duration> <warm-up>` | how much of it changes when the bass, the middle or the treble is filtered out of the sound |
| `video <time> <duration> <warm-up>` | PNGs at 60 a second, or raw BGRA on stdout if the folder is `-`                             |

## Repeat the table

These gave the numbers in [visualizers.md](../visualizers.md#what-the-sketches-do-today). The songs
were WAV then, and are the AAC from `SynesthiaTests/Songs` now. Four passages of Silk, Kaleido and
Pulsar differ by at most 0.02 in their beat share in the house, 0.04 in the drum and bass and 0.09
in the waltz. The house has a Drop at 37.9 seconds and the drum and bass at 32.8. The five passages
are the same for `bands`, for which 640 × 400 is enough, and for a small window of 480 × 480. The
memory is only right with one name per run, because the program doesn't give back what the one
before took.

```bash
./sketches all house.wav house-first.json . 1920 1200 check 14 10 5
./sketches all house.wav house-first.json . 1920 1200 check 37.9 10 5
./sketches all drum-and-bass.wav drum-and-bass-first.json . 1920 1200 check 13 10 5
./sketches all drum-and-bass.wav drum-and-bass-first.json . 1920 1200 check 32.8 10 5
./sketches all waltz.wav waltz-first.json . 1920 1200 check 20 10 5
./sketches all house.wav house-first.json . 640 400 bands 14 10 5

./sketches silk house.wav house-first.json . 2880 1800 cost 38.2
./sketches silk house.wav house-first.json . 5120 2880 cost 38.2
```

A check prints one line per sketch.

```
silk: beat ok (0.61, +0 ms, 0.02 at a wrong tempo), flash ok (0% of 10° in step, 0% in patches, red 0%, macOS 0 of 100)
```

The first number is the beat share, and `WEAK` under 0.40. The second says how long after a true
beat most of the change begins, and `OFF` stands there if that is more than 50 ms. The true beats
come from the `-truth.json` next to the song. Without one the picture is compared with its own
count. The numbers of `bands` are percent of full brightness, over the twentieth of the picture that
changes most. [measurements.md](../measurements.md#whether-one-can-see-the-beat) explains the rest.

Let the checks run one after another and leave the Mac alone, because macOS's detector gives other
numbers when it is busy. It also prints a few lines of its own when it starts.

`make visualizers ARGS=--self-test` checks the check, with strobes that have to fail and pulses that
have to pass. It is the same check, out of [`scripts/visualizers`](../../../../scripts/visualizers/).

## Your own music

Make a 16-bit WAV of it, listen to it as the app would, and look. `uv` fetches the NumPy for the
Python half.

```bash
afconvert -f WAVE -d LEI16 song.m4a song.wav
./analyze song.wav 16 1 >song-readings.json
uv run --no-project --with numpy python ../../scripts/songs/first_play.py \
    song.wav song-readings.json song-first.json
./sketches kaleido song.wav song-first.json . 1920 1080 6 60
```

`first_play.py` prints when it heard a Drop. To see the sketches with everything known in advance,
somewhat as with a Song Map, give them the output of `./analyze song.wav` in place of
`song-first.json`. `Song.swift` then takes every jump in pace for a Drop, which is not the rule that
the plan has.

A video with sound:

```bash
./sketches cymatics house.wav house-first.json - 1280 800 video 30 12 6 |
    ffmpeg -f rawvideo -pix_fmt bgra -s 1280x800 -r 60 -i - -ss 30 -t 12 -i house.wav \
        -c:v hevc_videotoolbox -q:v 60 -tag:v hvc1 -c:a aac cymatics.mp4
```

To see them as a shipped build draws system audio, with nothing but the Hits, give `first_play.py` a
file with `[]` in it in place of the Readings.

## The Beat Clock

The other half of the evidence is in [`scripts/songs`](../../../../scripts/songs/README.md).
`score.py` says how well the clock does on a song whose beats are known. `steady.py` finds the beats
of a song nobody wrote down, if its tempo is steady and roughly known.

```bash
songs=../../scripts/songs
uv run --no-project --with numpy python $songs/score.py house-readings.json house-truth.json
uv run --no-project --with numpy python $songs/steady.py song.wav 128 >song-truth.json
uv run --no-project --with numpy python $songs/score.py song-readings.json song-truth.json
```

## What is in here

- `Common.metal` has the uniforms, noise, colors, bloom and the film curve. Every other `.metal` is
  one sketch, and `Sketches.swift` has a small class for each. The program compiles them when it
  starts, so a change to a shader needs no build.
- `Kit.swift` is a thin layer over Metal, and `main.swift` is the program.
- `Song.swift` hands each frame what the app would tell a visualizer, from the song, its first play
  and the app's own `AudioAnalyzer`.
- In `scripts/visualizers`, `Beat.swift` measures how much of a picture follows the beat and when,
  `Flash.swift` counts flashes, and `Filters.swift` takes a third out of the sound.
- In `scripts/songs`, `beat_clock.py` and `first_play.py` are the reference for packages 4 and 7,
  and `songs.py` writes the songs.
