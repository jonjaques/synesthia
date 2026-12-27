# Progress

The state of [the run](../09-synesthia-2.md#the-run) that builds 2.0. Whoever works on it keeps this
true with every commit, so that the next session can go on from here.

**Now:** nothing of the app is built. Next is package 1.

| Package | What                                                 | State       | Commit, numbers, notes |
| ------: | ---------------------------------------------------- | ----------- | ---------------------- |
|       1 | The floor and the flag                               | not started |                        |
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

## Assumed without Jon

What was decided along the way, and where it is in the code.

- Nothing yet.

## Issues filed for Jon

- None yet.

## Worth knowing

- `docs/plans/09-synesthia-2/sketches/build.sh` builds the sketches into `build/sketches` and makes
  the three test songs. It takes less than a minute.
- The Mac mini is the M6 whose GPU times count. Spotify wasn't installed on it when the plan was
  written.
- `SynesthiaTests` sees none of the app's compilation conditions. A test inside `#if` passes without
  running until package 1 changes that.
- Building both targets in `Debug` into one folder makes an app that crashes at launch. CLAUDE.md
  says why.
