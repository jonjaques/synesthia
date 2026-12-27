# Sketches

Seventeen visualizers in their first form, drawn from real sound by a small command-line program.
They exist so that [Plan 9](../../09-synesthia-2.md) can show pictures, costs and checks and not
only ideas. The app doesn't contain them, no target builds them, and they go when the plan is done.

## Run it

You need Xcode 27.3 with the Metal toolchain, macOS 27, and `uv`, which fetches the NumPy for the
Python half. From the root of the repository:

```bash
docs/plans/09-synesthia-2/sketches/build.sh
cd build/sketches
./sketches silk,night-drive house.wav house-first.json . 1920 1080 6 20 40
```

That writes `silk-0.png`, `silk-1.png` and the same for Night Drive, at 20 and 40 seconds into the
song, each after 6 seconds of warm-up. The first `build.sh` also makes three songs and listens to
each as the app would on a first play, which takes about 40 seconds. If macOS has yet to prepare the
models of Music Understanding, add 20.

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

These give the numbers in [visualizers.md](../visualizers.md#what-the-sketches-do-today). The house
has a Drop at 37.9 seconds and the drum and bass at 32.8. The five passages are the same for
`bands`, for which 640 × 400 is enough, and for a small window of 480 × 480. The memory is only
right with one name per run, because the program doesn't give back what the one before took.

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

Ten more names check the check. `strobe-5hz`, `strobe-corner`, `strobe-gray`, `strobe-red`,
`strobe-stripes`, `strobe-red-15hz` and `strobe-stripes-15hz` have to fail for their flashing.
`pulse` and `pulse-on-beat` don't flash. `pulse-late` comes half a beat late and has to be `OFF` in
the house. In the drum and bass the clock counts every second beat, so there it falls on one.

## Your own music

Make a 16-bit WAV of it, listen to it as the app would, and look.

```bash
afconvert -f WAVE -d LEI16 song.m4a song.wav
./analyze song.wav 16 1 >song-readings.json
uv run --no-project --with numpy python ../../docs/plans/09-synesthia-2/clock/first_play.py \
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

The other half of the evidence is in [`clock/`](../clock/). `score.py` says how well the clock does
on a song whose beats are known. `steady.py` finds the beats of a song nobody wrote down, if its
tempo is steady and roughly known.

```bash
clock=../../docs/plans/09-synesthia-2/clock
uv run --no-project --with numpy python $clock/score.py house-readings.json house-truth.json
uv run --no-project --with numpy python $clock/steady.py song.wav 128 >song-truth.json
uv run --no-project --with numpy python $clock/score.py song-readings.json song-truth.json
```

## What is in here

- `Common.metal` has the uniforms, noise, colors, bloom and the film curve. Every other `.metal` is
  one sketch, and `Sketches.swift` has a small class for each. The program compiles them when it
  starts, so a change to a shader needs no build.
- `Kit.swift` is a thin layer over Metal, and `main.swift` is the program.
- `Song.swift` hands each frame what the app would tell a visualizer, from the song, its first play
  and the app's own `AudioAnalyzer`.
- `Beat.swift` measures how much of a picture follows the beat and when, and `Flash.swift` counts
  flashes.
- In `clock/`, `beat_clock.py` and `first_play.py` are the reference for packages 4 and 7, and
  `songs.py` writes the songs.
