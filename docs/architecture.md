# Architecture

## The one-paragraph version

Audio arrives from one of four sources on background audio threads and is
funneled into a single analyzer, which continuously distills it into a small
value-type summary (`AudioSnapshot`). Next to it a listener keeps the last 16
seconds and works out where the beat is, and a file that is opened gets a map
of its whole song. Once a frame, the render loop works out which moment of the
sound will be at the ear when the frame is on the glass, _pulls_ what both know about it
and hands it to the currently selected visualizer, which draws it on the GPU.
A thin SwiftUI layer floats on top for controls, coordinated by one observable
`AppState` object. The two halves — audio→graphics and UI — touch only at
well-defined points.

## Component map

```mermaid
flowchart LR
    subgraph sources["Audio sources (background threads)"]
        TAP["SystemAudioTap<br>(Core Audio)"]
        MIC["InputDeviceCapture<br>(AVAudioEngine tap)"]
        FILE["FileSource<br>(AVAudioEngine, FileDeck)"]
    end

    subgraph analysis["Analysis (lock-guarded, any thread)"]
        AN["AudioAnalyzer<br>FFT + feature extraction"]
        SNAP[("AudioSnapshot<br>(value type, those of<br>the last 3 s)")]
        LI["SongListener<br>last 16 s → BeatClock<br>or a file's SongMap"]
    end

    subgraph render["Render loop (main thread, every frame)"]
        FT["CanvasTime<br>which moment is this frame about?"]
        MVV["MetalVisualizerView<br>(MTKView host)"]
        VIZ["Active Visualizer<br>(one of those in VisualizerRegistry)"]
        GPU[["GPU"]]
    end

    subgraph ui["UI (main thread, event-driven)"]
        AS["AppState"]
        CV["ContentView and Chrome/<br>(pods, gallery, options)"]
        NP["NowPlayingObserver<br>(distributed notifications — no permission)"]
        PR["PlayerRemote<br>(Apple Events, opt-in, Direct only)"]
    end

    HW["CoreAudioHardware<br>(which devices there are, on a queue)"]

    TAP --> AN
    MIC --> AN
    FILE --> AN
    sources --> LI
    AN --> SNAP
    SNAP -- "pulled once per frame" --> MVV
    LI -- "pulled once per frame,<br>by SongClock" --> MVV
    MVV --> VIZ --> GPU
    GPU -- "when a frame was seen" --> FT
    HW -- "how long a sound takes" --> FT
    HW -- "inputs, another output" --> AS
    FT --> MVV
    AS -- "start/stop" --> sources
    AS --- NP
    AS --- PR
    CV --- AS
    CV -- selects visualizer --> MVV
```

The key asymmetry: **control flows down** (AppState starts and stops
engines), but **audio data is never pushed up**. The analyzer doesn't notify
anyone when new audio arrives; consumers come and get it. This is what keeps
the audio threads cheap and the UI free of 47-times-a-second updates.

## The main data types

| Type                                      | Role                                                                           | Mutability model                   |
| ----------------------------------------- | ------------------------------------------------------------------------------ | ---------------------------------- |
| `AudioSnapshot`                           | One frame of analyzed audio (spectrum bands, waveform, loudness, beat…)        | Immutable value copy per frame     |
| `BeatClock`                               | Where the beats and bar lines are, now and a few seconds ahead                 | Value, copied out once per frame   |
| `SongMap`                                 | Beats, bars, Sections, Drops, loudness and instruments of a whole song         | Immutable, about 20 KB             |
| `FrameMoment`                             | The sound that is at the ear when a frame is on the glass                      | Built fresh each frame             |
| `SongMoment`                              | Where in the beat, the bar and the song the music is, as visualizers get it    | Built fresh each frame             |
| `CoverColors`                             | Four colors of the cover that is showing, for the Palette Cover                | Immutable value, one per cover     |
| `VizUniforms`                             | The per-frame constants sent to the GPU: sound, beat, clock, colors and tuning | Built fresh each frame             |
| `VisualizerFrame`                         | All that a visualizer gets for one frame, `VizUniforms` among it               | Built fresh each frame             |
| `AppState`                                | Which source/visualizer is active; transport state; error banners              | `@Observable`, main actor          |
| `PlaybackPolicy`                          | `AppState`'s decisions without their effects: retry rule, first run, gating    | Immutable value, built per read    |
| `VisualizerDescriptor`                    | Static identity + colors + options + factory for one visualizer                | Immutable                          |
| `VisualizerTuning` / `VisualizerSettings` | Per-visualizer user settings, persisted to `UserDefaults`                      | `@Observable` store of value types |
| `DirectorSettings`                        | Whether the canvas changes with the music; hidden visualizers and favorites    | `@Observable`, main actor          |

## Threading model

macOS audio APIs deliver buffers on their own high-priority threads, and
those callbacks must do minimal work — no allocation, no UI. Synesthia's
answer is one lock on the way to the picture, and another for the beat:

```mermaid
flowchart TD
    subgraph audioThreads["Audio callback threads (real-time-ish)"]
        CB["Capture callbacks<br>SoundIntake.take(...)"]
    end
    subgraph background["Background task"]
        MU["Music Understanding<br>makes a Reading"]
    end
    subgraph mainThread["Main thread"]
        DRAW["MTKView draw callback<br>CanvasTime.look"]
        UI2["SwiftUI + AppState + NowPlayingObserver"]
    end
    LOCK{{"NSLock inside AudioAnalyzer"}}
    LOCK2{{"Three locks inside SongListener:<br>the sound, how loud it was, the clock"}}
    CB -- "append samples,<br>run FFT every 1024" --> LOCK
    DRAW -- "copy the snapshot of the moment" --> LOCK
    CB -- "keep the last 16 s" --> LOCK2
    LOCK2 -- "every few seconds" --> MU
    MU -- "beats and bar lines" --> LOCK2
    DRAW -- "copy the clock" --> LOCK2
```

- **`AudioAnalyzer`** is where the audio threads and the rest of the app meet.
  (System audio and files take one more step: the audio thread writes into a `TapFeed`'s
  lock-free ring, and a queue empties that into the analyzer.) It is
  `nonisolated` (excluded from the project's main-actor default) and guards
  all its state with one `NSLock`. Both sides hold the lock only briefly;
  the FFT itself (~a few hundred microseconds) runs under it, which is fine
  at these sizes.
- **`SongListener`** is the other place where they meet. It keeps the sound under one
  lock, how loud it was under a second and what is known about the beat under a third, so
  that the render loop doesn't wait for a block of sound to be resampled. Whoever needs more
  than one takes them in that order. Only when a song ends does the main thread take the
  first one, because then the sound has to go. A Reading takes about an eighth of a second,
  in a background task and with no lock held. The Song Map of a file is made in the
  background too, in a second or two. The Demo Track's lies in the bundle, and the main
  thread reads it in less than a millisecond. System audio only gets to the listener in a
  build with `PLAYER_INTEGRATION`. There a `TrackRecorder` can take it as well (see
  [Song memory](audio-pipeline.md#part-5-songs-that-have-played-before)). It has a lock, and the
  `Recording` that it writes to has another, because an analysis may read from that one or take it
  away. They are taken in this order, after the listener's and never together with them.
- **Core Audio is never asked on the main thread.** It can stop answering for the whole Mac,
  and whoever has asked then waits for good. `CoreAudioHardware`, `FileDeck`, `SystemAudioTap`
  and `InputDeviceCapture` each have a queue, and nobody waits for one of those longer than
  twelve seconds. Only a tap that starts gets as long as it likes, because it can have a
  permission prompt up. Nobody waits for one to stop. So a Core Audio that stands still
  costs the sound and not the app.
- **Everything else is main-actor.** The Xcode project sets
  `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so every type that doesn't
  opt out runs on the main thread. Background work has to opt out explicitly
  (`nonisolated`), which the capture callbacks in `AudioSources.swift` do, and
  whatever builds a visualizer.
- **The colors of a cover are found in a background task**, because decoding a large one takes
  longer than a frame. `CoverReader` looks for a new cover once per frame, and the picture keeps
  its colors until the new ones are there.
- **Visualizers are built on a background queue**, in two steps. The first
  compiles shaders, which after an update takes up to half a second. The second,
  `prepare`, makes textures and buffers. `VisualizerWorkshop` runs both there and hands
  the finished object to the main thread, the only one that ever draws with it.
- **The render loop is also on the main thread**: `MTKView` invokes its
  delegate's `draw(in:)` on the main run loop at display cadence. Drawing is
  cheap for the CPU — it just encodes commands; the GPU does the pixel work
  asynchronously.

## Why "pull", not "publish"?

A naïve design would make the analyzer `@Observable` and let SwiftUI react
to audio changes. That would invalidate SwiftUI views ~47 times per second
(every FFT hop) for data the _GPU_, not the view hierarchy, consumes. By
keeping audio data out of the observation system entirely:

- SwiftUI only re-renders for actual UI state changes (a track title, a
  button state).
- The render loop gets exactly one coherent `AudioSnapshot` per frame — no
  tearing, no partial updates — because the snapshot is copied under the
  lock as a plain value.
- The audio thread never blocks on anything slower than a short lock.

Only `AppState`, `CanvasChrome` (what is open over a canvas), `NowPlayingObserver`, `PlayerRemote`,
`CoverReader`, `VisualizerSettings`, `DirectorSettings`, `WayToTheEar`, where Sparkle is linked `UpdaterController`
and, with `PLAYER_INTEGRATION`, `SongNames` and `SongMemory` are `@Observable`, and they hold
_control_ state, which changes at human speed.
Now-playing is event-driven rather than polled, so it invalidates views once
per track change — a handful of times an hour, not per frame. The position in the
song is the exception: `PlayerRemote` reads it once a second, while something needs it. The timeline
doesn't observe it. It asks where the music is five times a second, in a `TimelineView` that rests
while nobody can see it, so only the pod for the sound is drawn again.

`SongClock` isn't `@Observable`, because it is asked once a frame. So a view that reads from it has to read
something observable first, as `AppState.namedSong` does, or it never hears of a change.

## Startup sequence

```mermaid
sequenceDiagram
    participant App as SynesthiaApp (@main)
    participant CV as ContentView
    participant AS as AppState
    participant NP as NowPlayingObserver
    participant SC as SystemAudioTap
    participant HW as SoundHardware

    App->>CV: WindowGroup shows ContentView
    CV->>AS: onAppear()
    Note over AS: only the first window is the launch,<br>every other one ends here
    AS->>HW: devices() — the answer comes when it comes
    AS->>NP: start()
    Note over NP: registers for every known player's<br>distributed notifications — no permission,<br>regardless of the active source
    alt first launch
        Note over AS: nothing starts until the welcome sheet is answered
    else source == Demo
        AS->>AS: startDemo()  — needs no permission at all
    else source == System audio
        AS->>SC: start()  (may trigger permission prompt)
        Note over AS: also asks the connected players what is on,<br>over Apple Events and off the main thread, because<br>a broadcast only fires on a transition
    else source == Audio file
        AS->>AS: looks for the file from last time, off the main thread,<br>and leaves playing it to the user
    end
    Note over CV: MetalVisualizerView is already drawing —<br>black/quiet until audio flows
```

The visualizer never waits for audio: it renders as soon as it is built, and the
analyzer's snapshot simply stays near zero (and decays toward silence)
until samples arrive.

## Where to go next

- How samples become a snapshot: [Audio pipeline](audio-pipeline.md)
- How a snapshot becomes pixels: [Rendering](rendering.md)
- The plugin contract: [Visualizers](visualizers.md)
- Permissions and platform glue: [macOS integration](macos-integration.md)
