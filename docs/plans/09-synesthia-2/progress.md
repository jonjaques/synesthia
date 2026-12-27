# Progress

The state of [the run](../09-synesthia-2.md#the-run) that builds 2.0. Whoever works on it keeps this
true with every commit, so that the next session can go on from here.

**Now:** packages 0, 1, 9 and 12 are done. 2 and 4 are being built.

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
|       9 | Player Control                                       | done        | see below              |
|      10 | Naming songs                                         | not started |                        |
|      11 | Ink, Ferrofluid, Pulsar, Kaleido, Laser Show, Medusa | not started |                        |
|      12 | Hearing only the Players                             | done        | see below              |
|      13 | Song memory                                          | not started |                        |
|      14 | The Director                                         | not started |                        |
|      15 | Choosing                                             | not started |                        |
|      16 | Marbling, Murmuration, Cathedral, Lissajous, Rain    | not started |                        |
|      17 | Demo Track                                           | not started |                        |
|       0 | Probes                                               | done        | see below              |
|      18 | Get ready, on `synesthia-2-release`                  | not started |                        |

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
why. The gate takes 25 s after a change and 13 s when nothing changed, against 14 s before.

### 9. Player Control

Each Player is connected by itself, and nothing about it runs on the main thread. `PlayerDialect` has
the codes, `PlayerChannel` the queues and limits, `PlayerRemote` the consent, buttons, position and
covers. `SpotifyCovers.swift` is the first file that stands in `#if PLAYER_INTEGRATION`. `check-build.sh`
reads the table of Players and compares a built app with it. Closes #23.

No real Player has got an event from it. Music's codes were checked against its own dictionary,
Spotify's come from published copies, and that `AESendMessage` keeps its timeout is Apple's word.

### 12. Hearing only the Players

"Listen To" in the source menu, with "Everything" and "Only Music and Spotify". `SystemAudioScope`
says which tap each one asks for, and `TapWatch` what it means when a tap is silent. Nobody has heard
it or seen the menu yet, because that takes a tap and with it Jon's consent.

## Assumed without Jon

What was decided along the way, and where it is in the code.

- **1.** `make build-direct` builds `Direct` and not `Debug`, and `make build CONFIGURATION=Direct` builds
  the target with Sparkle, so that the two targets never mix in one folder (`Makefile`).
- **1.** A stored `playerIntegration` value can turn the flag off as well as the launch argument. Neither
  can turn it on (`PlayerIntegration.swift`).
- **9.** After a no, the badge stops offering that Player. The menus and Settings still do. Settings has
  a new section for it, because there was no place to disconnect one.
- **9.** Whoever comes from 1.4 with Spotify connected gets its covers in a local build only after turning
  it off and on again, because they never saw the button that names the server (`PlayerRemote.swift`).
- **9.** A command waits 3 s for a Player, a read 2 s and a cover 8 s (`PlayerRemote.Limits`).
- **9.** `i.scdn.co` is the only host for covers.
- **12.** The line about the silent tap is about "Only Music and Spotify". With "Everything" the rule of
  1.4 stays, or somebody who only plays a browser would never see the permission card. For the Players
  their word isn't enough. One of them also has to have the speakers of this Mac, because Spotify may
  be playing on a phone (`TapWatch.swift`).
- **12.** The choice stands only in the source menu, and the control bar says "System Audio" with either.

## Issues filed for Jon

- None yet.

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
- Files and the Demo Track reach the Analyzer in blocks of 100 ms, although the tap asks for 1,024
  frames. The Analyzer then makes four or five passes at once and a frame only sees the last.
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
- To follow a Player's position, call `remote.followPosition()` from a task, and read
  `remote.position?.seconds(at:)` in the time of `CACurrentMediaTime()`. It is nil while the Player
  doesn't answer. `remote.jump(to:)` sets it.
- Swift 6.4 crashes when it compiles the `async` spelling of `willPerformHTTPRedirection`.
- `make test` hosts the real app, so `onAppear` runs. It never brings up a dialog.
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
