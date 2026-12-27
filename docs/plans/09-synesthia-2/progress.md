# Progress

The state of [the run](../09-synesthia-2.md#the-run) that builds 2.0. Whoever works on it keeps this
true with every commit, so that the next session can go on from here.

**Now:** package 1 is done. Package 2 is next, and 9, 12 and 0 run next to it because they only need
package 1.

| Package | What                                                 | State       | Commit, numbers, notes |
| ------: | ---------------------------------------------------- | ----------- | ---------------------- |
|       1 | The floor and the flag                               | done        | see below              |
|       2 | `make visualizers`                                   | not started |                        |
|       3 | Room                                                 | not started |                        |
|       4 | The Beat Clock                                       | not started |                        |
|       5 | The frame                                            | not started |                        |
|       6 | In time with the ear                                 | not started |                        |
|       7 | The song                                             | not started |                        |
|      8a | Night Drive                                          | not started |                        |
|      8b | Event Horizon, Silk, Cymatics, Fireworks, Mycelium   | not started |                        |
|       9 | Player Control                                       | not started |                        |
|      10 | Naming songs                                         | not started |                        |
|      11 | Ink, Ferrofluid, Pulsar, Kaleido, Laser Show, Medusa | not started |                        |
|      12 | Hearing only the Players                             | not started |                        |
|      13 | Song memory                                          | not started |                        |
|      14 | The Director                                         | not started |                        |
|      15 | Choosing                                             | not started |                        |
|      16 | Marbling, Murmuration, Cathedral, Lissajous, Rain    | not started |                        |
|      17 | Demo Track                                           | not started |                        |
|       0 | Probes                                               | not started |                        |
|      18 | Get ready, on `synesthia-2-release`                  | not started |                        |

## What was built

### 1. The floor and the flag

macOS 27.0 and arm64 everywhere, ScreenCaptureKit and the paths for old GPUs gone, and
`PLAYER_INTEGRATION` in `Debug` alone. `scripts/check-build.sh` looks into a built app and has a table
to which packages 9, 10 and 13 add rows. The gate builds `Release` and `Direct` as they ship, which
closes #22, and expects the Debug app to be refused as `Direct`. Decision records 0004 and 0005 say
why. The gate takes 25 s after a change and 13 s when nothing changed, against 14 s before.

## Assumed without Jon

What was decided along the way, and where it is in the code.

- **1.** `make build-direct` builds `Direct` and not `Debug`, and `make build CONFIGURATION=Direct` builds
  the target with Sparkle, so that the two targets never mix in one folder (`Makefile`).
- **1.** A stored `playerIntegration` value can turn the flag off as well as the launch argument. Neither
  can turn it on (`PlayerIntegration.swift`).

## Issues filed for Jon

- None yet.

## Worth knowing

- `docs/plans/09-synesthia-2/sketches/build.sh` builds the sketches into `build/sketches` and makes
  the three test songs. It takes less than a minute.
- The Mac mini is the M6 whose GPU times count. Spotify wasn't installed on it when the plan was
  written.
- `SynesthiaTests` has its own copy of the app's compilation conditions in `project.pbxproj`. A test
  notices when `PLAYER_INTEGRATION` goes missing there. Package 9 does the same for
  `MUSIC_APP_SOURCE`.
- Building both targets in one configuration leaves a mix that builds and doesn't work. CLAUDE.md
  says why.
- A string that `check-build.sh` looks for has to be longer than 15 bytes and be used, or it isn't
  in the binary.
- Files and the Demo Track reach the Analyzer in blocks of 100 ms, although the tap asks for 1,024
  frames. The Analyzer then makes four or five passes at once and a frame only sees the last.
- An Analyzer that gets nothing for a quarter of a second fades. A test that feeds it, waits and then
  reads it can lose that race on a busy Mac.
