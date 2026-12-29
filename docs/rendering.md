# Rendering

This document covers the right half of the system: how an `AudioSnapshot`
becomes pixels. Code: `Synesthia/Visualizers/`, starting with
`MetalVisualizerView.swift` (the frame loop), `VisualizerCore.swift` and
`Shared.h`.

## A 60-second GPU primer

**Metal** is Apple's low-level GPU API. The concepts that matter here:

- A **shader** is a small program that runs on the GPU, many thousands of copies
  at a time. A **vertex function** runs once per corner of the triangles you draw
  and returns where on screen it goes. A **fragment function** runs once per pixel
  they cover and returns its color. A **kernel**, or compute shader, draws nothing:
  it runs once per cell of a grid and writes its results to memory.
- A **mesh** is a surface cut into triangles. When one draw call draws the same
  shape many times, each copy is an **instance**.
- A **texture** is an image in GPU memory, made of **texels**. A shader can read
  one, stretched to any size.
- What a draw writes into is its **render target**: the **drawable**, which is the
  image the display shows next, or a texture for a later shader to read. A
  **pass** is a run of draws into the same target, or a run of kernels, and the
  object that records one is an **encoder**.
- A **pipeline state** is a pre-compiled, validated bundle of (vertex
  function + fragment function + output format). Building one is expensive;
  you build it once and reuse it every frame.
- Each frame, the CPU **encodes** a list of GPU commands ("set this
  pipeline, use these bytes, draw 3 vertices") into a **command buffer**,
  then **commits** it. The GPU executes asynchronously; the CPU doesn't wait.
- **Uniforms** are small constants that are the same for every pixel of a
  draw — here, the audio features, the clock, and the user's settings.

The simplest visualizer is a "fullscreen shader" (the style popularized by
Shadertoy): draw one triangle that covers the whole screen, and let the
fragment function compute every pixel's color from scratch, purely from its
coordinates + time + audio. There is no scene and there are no meshes — any
"3D" is math inside the fragment shader. Most of the built-ins began that way, and
it is the quickest way to write one. It is also the slowest to run, because
every pixel works out everything, every frame. The built-ins have since moved
that math to where it runs less often: into textures drawn once, into small
grids, into the corners of triangles. [Keeping it cheap](#keeping-it-cheap)
says how.

## The frame loop

`MetalVisualizerView` is an `NSViewRepresentable` — the SwiftUI wrapper for
an AppKit view — hosting an `MTKView` (MetalKit's view that owns a drawable
surface and ticks at display rate). Its `Coordinator` is the long-lived
delegate that owns the Metal objects and drives every frame:

```mermaid
sequenceDiagram
    participant MTK as MTKView (display timer)
    participant C as Coordinator
    participant D as Director
    participant L as Lineup
    participant W as VisualizerWorkshop
    participant AS as AppState
    participant CT as CanvasTime
    participant SC as SongClock
    participant AN as AudioAnalyzer
    participant FC as FrameComposer
    participant V as Active Visualizer(s)
    participant GPU as GPU

    MTK->>C: draw(in:)
    C->>CT: look(at: now, way to the ear)
    Note over CT: adds the way to the glass → FrameMoment,<br>the sound that is heard when this frame is seen
    CT->>SC: look(at: that moment)
    SC->>AN: latest(at: that moment)
    AN-->>SC: AudioSnapshot (value copy)
    SC-->>C: AudioSnapshot and SongMoment (where in the beat and the bar the music is)
    C->>AS: which visualizer is selected, and the colors of the cover?
    C->>FC: advance(snapshot, moment, cover, clock…)
    FC->>FC: MusicTextures.advance(moment, snapshot)
    C->>D: advance(moment, who is ready, whether a menu is open…)
    D-->>C: stay, prepare the next one, fade to it or cut to it
    C->>L: advance(selected, clock, canvas size, what the Director says…)
    opt one of them has to be built
        L-)W: build it off the main thread
        Note over L,W: the old one keeps drawing until it is ready
    end
    opt the next one takes over by itself in this frame
        L-->>C: its id
        C->>AS: directVisualizer(_:)
    end
    C->>L: draw(into:commandBuffer:)
    loop the visualizer on the canvas, and a second one now and then
        L->>C: draw this one, into this target
        C->>FC: uniforms(tuning, descriptor, resolution)
        FC-->>C: VizUniforms
        C->>V: draw(VisualizerFrame)
        V->>GPU: encode render pass (pipelines, bytes, draw calls)
    end
    C->>GPU: present(drawable), commit()
    Note over GPU: renders & presents asynchronously
```

Details worth knowing:

- **A frame isn't about now.** It is about the sound that is at the ear when the frame is on
  the glass, and everything in it is about that one moment. How the two ways are found out is in
  [Two ways](audio-pipeline.md#part-6-two-ways).
- **The view drives itself.** `isPaused = false`,
  `enableSetNeedsDisplay = false`: the MTKView ticks continuously from a
  display link rather than waiting for SwiftUI invalidation — the visuals
  animate even when no UI state changes. It pauses only while none of the canvas
  can be seen: the window covered, hidden or in the Dock.
- **It spends what is worth looking at.** `CanvasPower` picks the frame rate: all the
  display has while the app is in front and music plays, 30 behind another app or
  after ten seconds without a sound, 15 when both are true. The 30 behind other apps
  is on purpose, also for a canvas that fills a second display. Half the rate or less
  is half the work or less, and nobody watches the corner of their eye at 120 Hz. For
  the same reason the display is kept awake only for a canvas that can be seen, and
  only until two minutes have passed without a sound.
- **The canvas stops at the panel's own pixels.** On a scaled display macOS
  draws the desktop larger than the panel and shrinks it: a 15" MacBook Air out
  of the box draws 3420 × 2214 for a panel of 2880 × 1864, and a 4K monitor that
  looks like 2560 × 1440 draws 5120 × 2880. `PanelPixels` compares the two, so
  the shaders don't compute 1.4 or 1.8 times the pixels the panel can show.
- **Resolution adapts to GPU load** (dynamic resolution scaling, the same
  trick console engines use). `RenderScaleLadder` gives the drawable one of five
  sizes, its _rungs_, from 50 to 100% of the canvas's width and height, and
  decides once every half second. `autoResizeDrawable` is off; the coordinator owns
  `drawableSize`, and Core Animation scales the smaller drawable up to the window.
  Soft, glowing imagery survives that far better than it survives dropped frames.
  - **It doesn't steer by GPU time.** macOS lowers the GPU's clock until even a
    light load fills most of the refresh: 5 ms of work measures 11–14 ms at
    60 Hz, little less than work that really is too much. An earlier version
    compared that time with the frame budget and settled below full resolution
    on Macs with GPU to spare.
  - **Down** takes two facts at once: refreshes went by while a draw waited,
    _and_ the GPU was still busy with the last frame when the next was ready.
    Either one alone is ordinary.
  - **Up** is a bet, because nothing says what the next rung would cost. It is
    placed after two calm seconds, and each lost bet doubles the wait for that
    rung, up to a minute. That keeps a Mac that can't hold it from flicking
    between two sizes.
  - **Each frame rate has its own ladder.** In the background the canvas draws
    at 30 fps, where almost any size fits, and that says nothing about 60 or 120.
  - **Each visualizer starts at full size**, once it has the canvas to itself. While a
    second one [draws along](#the-next-one-draws-along), the ladder takes in what both
    cost and steps down if that is too much. What it learns from two says nothing about
    one, though. If the second one stops again without having come on, `RenderScaleLadders`
    puts the ladders back to where they were before it.
- **A backlog of frames is worked off.** Finished frames wait in a short queue for
  the display. It takes one per refresh and the canvas makes one per refresh, so a
  queue that fills during a stall stays full: every frame after it waits most of a
  refresh for a drawable, on the main thread, and shows up to two refreshes behind
  the music. `FrameBacklog` spots the waiting and leaves out a frame or two, which
  nobody sees because finished ones are still queued.
- **The canvas draws as many frames as the display takes.** That can be fewer than
  the screen and MTKView's timer say. In Low Power Mode a ProMotion panel
  [shows 60 a second and still says 120](https://github.com/anomalyco/rune/blob/dev/scripts/native-pacing/README.md).
  Drawing on every tick then leaves the main thread waiting for a drawable nearly
  all the time, and the picture three frames behind the music. `DisplayPace` spots
  that by what the draws run into, leaves out the ticks that are too many, and tries
  full speed again now and then. It takes four seconds to be sure, because a display
  that is only slow in spells is better off with every frame it can get. All this has
  been tested against a model of the frame queue, and not yet on such a display.
- **A lost frame rebuilds the visualizer.** When the GPU hangs, macOS throws away
  the frames it was given, and the hang can be another app's doing. One of them may
  have held a texture that is drawn only once, so the coordinator asks every frame
  how it ended, and `Lineup` builds anew whatever drew. It does so at most once a second,
  because an app that has hung the GPU too often has every frame turned down.
- **`dt` is clamped** to 100 ms so a hiccup (debugger pause, window drag)
  doesn't make simulations take one giant step.
- **Visualizers are lazy.** Only the selected one is kept, apart from the two
  exceptions under [One visualizer into another](#one-visualizer-into-another).
  Building one takes two steps, and `VisualizerWorkshop` does both off the main thread.
  The first compiles its shaders for this GPU. After an update of the app or macOS that
  takes up to half a second. The second makes its textures and buffers for the size of the
  canvas. Where there is a [finish](#the-finish), that alone is 48 MB at 2880 × 1800.
- **After launch every visualizer goes through the first step.** Once the first one is
  on screen, the workshop compiles the shaders of the others and throws the pipelines
  away. macOS keeps the compiled shaders, and later builds take a millisecond or two. No
  texture and no buffer is made for that, or twenty visualizers would take hundreds of
  megabytes for a moment. `VisualizerWorkshopTests` watches over it.

## One visualizer into another

A switch is a **crossfade**, unless [the Director](#the-director) makes a Cut. For 1.3 seconds
both visualizers are alive and go on drawing to the music, and a wave from the middle of the
canvas uncovers the new one.
The old picture is bent where the wave passes, a little more for blue than for red,
and what is bright in the new one shows through first. With Reduce Motion there is no
wave: the old picture dissolves into the new one in 0.9 seconds.

After a pick by hand the wave sets out fast and slows down, and so it does when a Hit sets it
off. Where it leads up to a bar line it gathers first and runs over the corners on the beat
(`Crossfade.lands`). The other way round the canvas would have changed half a second before the
bar that it changes for.

- **`Lineup` decides who draws.** It has the visualizer on the canvas, the one that is
  leaving and the one that comes next, and gets the clock and the canvas as values, so
  `LineupTests` run it with made-up visualizers that count their frames.
- **A visualizer doesn't know where it draws.** It gets a `FrameTarget`, which stands for
  the screen's drawable nearly always, and for a texture while two of them draw.
  `CrossfadeRenderer` owns the two textures and `crossfadeFragment` in `Shared.metal`
  puts them together. They exist only while two visualizers draw, because they take as much
  memory as two more canvases, and drawing through them all the time would copy the
  whole canvas in every frame.
- **Never more than two at a time.** Whoever flips through the visualizers with ⌘1 to ⌘9
  gets to see the last one they asked for. The fade under way runs five times as fast
  to its end, and then the next one starts.
- **The light is mixed as light.** The shader squares both colors before it mixes them
  and takes the root afterward. Mixed as they are, two bright pictures sag into a
  muddy middle.
- **It costs both visualizers and one more pass.** With the five of 1.4 the frames of a
  crossfade took the GPU of an M6 0.6 to 0.8 ms at 1600 × 1000, and the frames before it 0.04
  to 0.23. Most of the newer ones take 1 to 3 ms each at 2880 × 1800, and nobody has measured
  a crossfade between two of those. Render Scale doesn't move meanwhile, because the fade is
  over before a smaller canvas could help it.

### The Director

`Director` picks the next visualizer and the moment for it. In the menus it is called **Change
with the Music**. It is a value that gets a [`SongMoment`](audio-pipeline.md) in every frame and
reads no clock, so `DirectorHourTests` run an hour of songs past it in a few seconds. Its
numbers are constants at the top of `Director.swift`. The app has one of them, a `SharedDirector`,
however many windows are open. It goes by the frames of one canvas, and the `Lineup`s of the
others do what it has said to that one.

**When.** Every visualizer has the canvas to itself for at least 20 seconds. Then it depends on
what is known about the music:

| What is known                                | When it goes on                                                             | How                                 |
| -------------------------------------------- | --------------------------------------------------------------------------- | ----------------------------------- |
| A Song Map: files, the Demo Track            | on a Drop, and otherwise where a Section begins, 20 seconds away from Drops | a Cut on the Drop, otherwise a fade |
| The beat: a song that nobody has heard yet   | every 16 bars, or 32 when little goes on                                    | a fade that ends on the bar line    |
| Only Hits: system audio in an app that ships | on the first Hit after 30 seconds, or 60 when little goes on                | a fade that begins with the Hit     |

- **Little goes on** below an energy of 0.4, averaged over about four seconds.
- **A fade ends on the bar line.** It begins 1.3 seconds earlier, and later if it has to, but
  never less than a second. The Count can bend on the way, by up to a quarter for a few beats, and the
  bar line then moves. So the Director says in every frame how long the fade has left, and it
  is over in the very frame in which the Count begins the bar.
- **A Cut is on the frame of the Drop.** It costs nothing extra, because the next visualizer has
  been drawing all along.
- **A Drop that comes as a surprise** belongs to the visualizer that is on, and so does one less
  than 20 seconds after the last switch. The Cut follows after four bars. If that is too soon
  for the visualizer's 20 seconds, it takes as many more fours as it needs, and in a fast song
  that can be twenty bars. If nobody is ready then, the Cut is on the next bar line on which
  somebody is.
- **A Section can go on for minutes.** After 32 bars it doesn't wait for the next one any more,
  unless that begins within 16.
- **Something can stand in the way**: the gallery, the options or a menu are open, because it would pull the
  visualizer out from under the slider somebody is moving, or the next one isn't ready.
  Then it takes the next bar line on which it can. One that can't be built is left out, and
  somebody else gets picked.
- **After three seconds of silence nothing changes**, and no bar counts. The Count goes on for a
  while after the music has been paused, but the song doesn't.

**Which one** is up to `Cast`. Never one that is hidden, never Holidays outside December and
never the one that is on. Of the others it prefers those that weren't among the last five, then
one that isn't bright after a bright one, and then one that suits the energy. A wish that
nobody can fulfill is left out, the last of them first. A favorite comes up twice as often. With
a Song Map the energy is that of the Section it changes for, and otherwise that of the last seconds.

**Who overrules it.** Somebody who picks a visualizer keeps it: that turns the Director off until
they turn it back on. Whoever turns it off keeps what is on, as if they had picked that. With
Reduce Motion it does nothing, and the setting stays. What it picks isn't stored, so the next
launch starts with the visualizer that the user picked, in any month. If they have hidden that one
since, or never picked any, it starts with the first one that the Director could choose
(`DirectorSettings.opening`).

`DirectorSettings` has the switch and the two lists, the hidden ones and the favorites. They are set in
[the gallery](macos-integration.md#the-gallery). The first launch of 2.0
takes over what 1.4 had stored for its Automatic Switch, and writes down its decision. It also
takes the first palette of every tuning for one that nobody has picked, because 1.4 stored that
along with every slider. `From14Tests` have the preferences that 1.4 wrote.

### The next one draws along

A simulation needs a few seconds to look like anything, and so does a picture that feeds on
its last frame. So for the last five seconds before the Director brings it on the next visualizer
draws too, into the texture that it will fade in from, and nobody sees it. It comes in as if
it had been on for a while.

- **The Director names it eight seconds ahead.** Building one can take half a second.
- **When the moment stays away, it rests.** It gets all of its five seconds and then stops
  drawing. It stays as it is, so the first Hit after a break can still bring it in. Music
  with a Hit every twelve seconds would never switch otherwise, and none of them draws for
  nobody through a long break.
- **When the gallery, the options or a menu open, or somebody turns the Director off, it is let go.** So is
  one that may have lost a frame. Later it is built again and gets its five seconds again.
- **It begins half a second early**, because the moment of the switch is an estimate. In a
  steady song it draws unseen for five and a half seconds.
- **Whatever somebody picks by hand comes in as soon as it is built.** They are waiting for it.
  If they pick the one that is drawing along, that is right away.
- **It costs a second visualizer**, as a crossfade does, and one more canvas of memory. On a
  Mac where that is too much, Render Scale steps down. With the five of 1.4, drawn at
  2880 × 1800 without a display, an M6 took 0.8 ms for a frame with the next one drawing
  along and 0.5 ms for one without.
- **It gets the same music and the same clock** as the one on the canvas, and `intro` is 1,
  because fading in is its entrance. After a Cut it has none.
- `Lineup` goes by "this one, in about so many seconds" and doesn't know about beats.

## Where shaders live

Each visualizer has a **`.metal` file of its own** next to its Swift file, written in the
Metal Shading Language (MSL — a C++ dialect). What they have in common is in four more:

- **`Shared.h`** has the uniforms, the palettes, the noise and what reads the spectrum and the
  waveform, for any of them to use, and whatever else more than one of them needs. Every file
  includes it and gets its own copy of what is in it, so its functions are `static inline`.
- **`MildRed.h`** takes the purity out of a red, because
  [a pure one flashes sooner than anything else](visualizers.md#showing-the-beat).
- **`Shared.metal`** has the functions that every pass can use, which are `fullscreenVertex` and the
  crossfade. The name of a vertex, fragment or kernel function has to be the only one of its
  kind in the app, so these can't be in a header.
- **`HDRFinish.metal`** has the passes of the [finish](#the-finish) that several visualizers share.

Xcode compiles all of them at build time into the
app's **default library** (`default.metallib` inside the bundle), which the
coordinator loads with `device.makeDefaultLibrary()`. Shader errors
therefore surface as ordinary build errors. What the bundle holds is still
GPU-independent; the last step, to this GPU's own instructions, happens when a
pipeline is first built (see "Visualizers are lazy" above).

Historical note: the shaders used to live in a Swift string compiled at
launch with `device.makeLibrary(source:)`, because this machine lacked the
offline Metal toolchain. That runtime-compilation path is still the intended
mechanism for future _external_ visualizer plugins, which would ship their
own MSL source and compile it at load time.

## The CPU→GPU contract: `VizUniforms`

Each frame `FrameComposer` takes in the music, where it is and the colors of the cover once
(`advance`), and then packs everything a shader might want into a `VizUniforms` struct for
each visualizer it draws (`uniforms`), which is one, or two while a second one draws:

```mermaid
flowchart LR
    SNAP[("AudioSnapshot")] --> U
    SONG[("SongMoment<br>beat, bar, Pulse")] --> U
    CLOCK["time, dt, resolution"] --> U
    FRAME["derived frame state<br>beatHit, kickHit, trebleHit, riseHit, sinceRise, beatCount,<br>frame, reduceMotion, intro"] --> U
    COVER["CoverColors<br>four colors"] --> U
    TUNE["VisualizerSettings<br>sensitivity, speed, palette"] --> U
    OPTS["descriptor options → p[0…15]"] --> U
    U["VizUniforms<br>78 floats / 312 bytes"] -- "raw byte copy<br>(setFragmentBytes / setBytes)" --> MSL["struct VizUniforms<br>in Shared.h"]
```

The struct exists **twice**: once in Swift (`VisualizerCore.swift`) and once
in MSL (`Shared.h`). The GPU receives the Swift struct's raw bytes
and reinterprets them as the MSL struct, so _the two layouts must stay
byte-identical_ — same fields, same order, currently 78 floats / 312 bytes.
A mismatch doesn't crash: it silently shifts every subsequent field into the
wrong shader variable, which reads as a visualizer that has gone inexplicably
wrong. **Both sides therefore assert the layout**: MSL has
`static_assert(sizeof(VizUniforms) == 312)`, and `VizUniformsTests` pins the
Swift size, every field's offset, and the contiguity of the option block. Two fields of
the same size in the wrong order pass all of that, so another test compiles `Shared.h`,
hands it a number in every field and lets a kernel read them back by name. A one-sided
edit fails the build or the test suite.

Growing the struct is the supported way to give every visualizer a new input.
Two rules: **append at the end, two floats at a time**, and update the byte count in both files and
the test. It is all plain floats for that reason: a `float3` would bring its own alignment
and leave holes, so even the four colors of the cover are twelve floats, which
`coverColor` puts together again. The option block is the exception to appending — it has to stay contiguous,
because MSL declares it as `float p[16]` and _indexes_ it:

- Sixteen slots, although a visualizer has at most eight options. Nebula had ten
  before there was a limit, and a plugin loaded at runtime isn't held to it.
- Indexable rather than named, because a generic host for data-only plugins
  (see [roadmap](roadmap.md)) has to map a manifest's declared options onto
  slots whose meaning it doesn't know. `VizUniforms.parameterCount` is the one
  number the host, the docs, and the tests all read.
- Each visualizer names its own slots at the top of its shader file
  (`constant int kNebulaTurbulence = 3;`), so shader bodies say
  `u.p[kNebulaTurbulence]` instead of `u.p[3]` plus a comment.

[What the uniforms know](visualizers.md#what-the-uniforms-know) goes through the fields.
How they get there:

- **The beat comes from `SongClock`**, ready to use: the Pulse, how strong it may be, the Count
  and the bar. That is also where macOS's setting for dimming flashing lights comes in. The
  Analyzer's own bass envelope, which used to be `beat`, is `kick`.
- **What the song does comes from the same `SongMoment`**, out of a Song Map or a First Play
  (see [the audio pipeline](audio-pipeline.md)). What nobody knows is at rest there.
- **Some fields are state that the host derives once** rather than making every
  visualizer redo it. The important ones are `beatHit`, `kickHit` and `trebleHit`: the envelopes
  they belong to decay smoothly, so nothing downstream can tell "loud-ish" from "a kick
  landed on _this_ frame" — and an impulse in a simulation has to be applied on exactly
  one frame. Detecting the rising edge needs the previous frame's value, which the host has
  and a GPU kernel does not. `beatCount` and `frame` only count up, so an effect can do
  something else on every beat or look different in every frame. `riseHit` is what stands for a Drop
  where nobody knows of one: `Rise` hears the bass come back, once for all visualizers of a canvas, and from the
  Analyzer's own bass, because the one that Reduce Motion leaves is too slow for that. `intro` ramps 0 → 1 for the
  first visualizer after launch, which has nothing to fade in from. One that arrives in a
  crossfade starts at 1.
- **Reduce Motion is damped here**: the transients and whatever a beat sets off are cut to a
  quarter, the animation clock is halved, and the sustained features are smoothed over about
  0.4 s, so that brightness drifts rather than strobes. `reduceMotion` lets an effect with no
  audio feature to damp (a particle sim's turbulence) tone itself down.
- **The colors of the cover** turn into those of the next one within 0.8 s. `CoverReader` finds
  them off the main thread when a new cover shows. For four seconds without a cover they stay
  as they are, because between two songs there is none until the Player has sent it. After that,
  or where there never was one, a visualizer set to Cover gets its default Palette.

Bulk data rides alongside the uniforms the same way: the 64-float band array
and the 256-float waveform are passed with `setFragmentBytes` / `setBytes`,
Metal's no-ceremony path for small per-draw data (< 4 KB).

**What was to be heard in the last 32 beats** is too much for that, and it hardly changes from one frame
to the next. It is in `MusicTextures`: 64 bands × 16 rows a beat, and next to it the waveform with all of its
1,024 samples and the last 4,096 of the left and the right channel. The host has one of them, and `FrameComposer`
moves it on once a frame, before anybody draws, so two visualizers in the same frame see the same. [How to read it](visualizers.md#what-was-to-be-heard-before)
is in the other document. How it is made:

- **The CPU writes while the GPU still reads**, without a copy per frame and without waiting. The rows go
  around in a circle twice as long as anybody may read, so a row that is being written is never one that
  a frame on its way asks for. The waveforms and the channels take turns.
- **All are linear textures**, which means plain memory with a texture on top (`makeTexture` of an `MTLBuffer`).
  A texture of its own would have its neighbors stored together in blocks, and writing a row into that
  while the GPU reads the next one isn't allowed. A linear texture can't repeat, so the first row is there
  once more below the last one, and filtering finds a neighbor.
- **A row is a sixteenth of a beat and is written once.** At 30 frames a second and a high tempo some rows have
  no frame of their own, and those lie on the way between two others. More than a beat at once means that the
  window was hidden. Then the next row follows the last one as if nothing had been in between.
- **It counts beats of its own**, which `now` tells the shaders. With the Beat Clock they go by the Count. Where
  only the Hits lead, the Count waits for the next one, and going by it piled up to two seconds of music in
  one row. So there they go by the tempo.

A number that both sides build on, such as the size of a grid, is written down on
both and pinned by a test. Spectrum Tunnel has nine of them that only make sense
together, so it hands them over as **function constants** when it makes its pipelines
(`TunnelVisualizer.layout`). Every `.metal` file numbers its function constants from 0
and doesn't have to care about the others'. A function that uses any has to be made
with `makeFunction(name:constantValues:)`, which the shared pipeline makers don't do.

## GPU compute: simulation without the CPU

A compute pass is a shader that runs over a grid of threads instead of over
triangles and pixels, reading and writing GPU memory. `Visualizer.draw` receives
the `MTLCommandBuffer` itself, so a compute pass is just one more encoder in the
same frame; `makeComputePipeline` builds the pipeline exactly as
`makeRenderPipeline` builds a render one. Spectrum Tunnel, Aurora and Holidays
use one to fill textures that the drawing then reads. Nebula also **simulates**.
Most of the visualizers after them have compute passes for the one or the other.

`GPUParticleSystem` (`ParticleSystem.swift`) is the reusable half of a
simulation: it owns the buffers, the ping-pong, the dispatch sizing and the
binding convention, while the visualizer owns the state layout and the two
kernels. Cymatics runs its sand on it as well. It is made for particles that know
nothing of each other. Murmuration's birds look for their neighbors in a grid,
Mycelium's threads follow what others have left, and Ink's water is textures, so these
have kernels and memory of their own.

```mermaid
flowchart LR
    subgraph GPU["one command buffer"]
        SEED["seed kernel<br>(first frame, over the whole capacity)"]
        STEP["step kernel<br>one thread per particle"]
        DRAW["render pass<br>one instanced quad per particle"]
        SEED --> STEP --> DRAW
    end
    A[("state buffer A")] -- read --> STEP
    STEP -- write --> B[("state buffer B")]
    STEP -- "write, if there are any" --> R[("sprite records")]
    R -- "vertex stage reads" --> DRAW
```

What it buys, and why the CPU version couldn't:

- **Particles cost the CPU nothing.** The old simulation was a serial Swift loop
  on the render thread: every particle cost main-thread time _inside_ the frame,
  and about 4,000 was the limit. On the GPU each is a thread of its own, and all
  of them together cost the render thread one dispatch.
- **Device-private memory.** With no CPU writes the buffers can be
  `.storageModePrivate`, memory that only the GPU can reach. The old ones were
  shared with the CPU, so there had to be three sets of them that took turns, or
  the CPU would have overwritten one the GPU was still reading.
- **No CPU mirrors.** Nebula's body-orbit function used to exist in both Swift
  and MSL with a "keep these in sync" comment. The simulation and the sky now
  call the same MSL function.

Two conventions worth knowing:

- **Buffer indices are fixed**, so different visualizers' kernels read the same
  way and the scaffolding can bind the shared ones itself:
  `0` state in (read-only), `1` state out, `2` `VizUniforms`, `3` bands,
  `4` waveform, `5` sprite records, `6`+ the visualizer's own. See
  `GPUParticleSystem.Binding`. Shaders outside a simulation find the uniforms at
  `0`, the bands at `1` and the waveform at `2` (`setInputs`, `setVertexInputs` and
  `setFragmentInputs` in `RenderPasses.swift`).
- **The step kernel reads one buffer and writes the other**, then they swap.
  Any kernel in which particles look at one another needs that (flocking, SPH,
  and Nebula's heaviest particles), and it costs one extra buffer. Both are
  seeded over the full capacity on the first step, so every slot holds valid
  state even before a density control reaches it.

The GPU runs a kernel in groups of threads, and the number of particles is rarely a
multiple of a group. `dispatchThreads` lets Metal cut the last group short, so the
kernel needs no bounds check and never runs on a particle that doesn't exist.

## Drawing techniques used

These are the graphics idioms you'll meet in the shaders, all standard:

- **Fullscreen triangle** (`fullscreenVertex`): one triangle large enough
  that the screen is entirely inside it — cheaper and simpler than a
  two-triangle quad, and the vertices are generated from the vertex index,
  so no vertex buffer exists at all.
- **Palettes as waves** (`PaletteWave`, `cosPalette`): a constant, one turn of a cosine and
  one of a sine per RGB channel turn one scalar into a smooth, cyclic gradient. The five fixed
  Palettes are Íñigo Quílez's cosine palettes, `a + b·cos(2π(t + d))`, written that way. With a fourth
  term that goes around twice, the same formula runs through any four colors a quarter turn
  apart, which is how the four colors of a cover, or those of a visualizer's own, become a gradient
  without a corner or a seam, for the price of the others. `Palettes.wave` is the same on the CPU, for the swatches,
  the artwork tile and every color that a visualizer works out before it draws. A test runs the shader's and compares the two.
- **Value noise / fBm** (`vnoise`, `fbm`): smoothly interpolated random
  values, then several octaves of it summed. The standard recipe for smoke,
  haze, and clouds.
- **Signed-distance fields** (`sdRoundBox`, `sdSegment`): a function that returns
  how far a point is from the edge of a shape, negative inside it. Compared with
  the size of a pixel (`aaFill`), that gives an edge that is smooth at any
  resolution. The room in Holidays is drawn this way.
- **Instanced quads**: one draw call for many four-vertex quads, the corners
  generated from the vertex index and the place worked out from the instance
  index — no vertex buffer, no draw call per quad. Nebula's particles
  and the sparks in Holidays are drawn this way. Metal _can_
  rasterize a single vertex as a screen-aligned square (`point_size`, which
  the sand of Cymatics uses), but such a sprite is always axis-aligned. A quad can be
  **oriented**, which is what lets a particle stretch along its own velocity into a
  motion-blur streak.
- **Blending** (`Blend`, passed to `makeRenderPipeline`): how a fragment is
  combined with what is already there. Added on (`.additive`), overlapping
  particles brighten like overlapping lights. Holidays uses blending to add
  light to pixels that are already tone-mapped, where a plain sum would be wrong. It
  finishes with `1 - exp(-light)`. Exponentials multiply, so a blend that
  computes `new + (1 - new) * old` (the factors `.one` and `.oneMinusSourceColor`)
  adds light to a finished pixel exactly as if it had been there before the curve.
- **Divergence-free flow** (Nebula's turbulence): each component of the field
  depends only on the _other_ two axes, which makes its divergence exactly zero
  (the Arnold–Beltrami–Childress family). Incompressibility is the point — a
  field with sinks vacuums the whole cloud into a few knots within seconds,
  while this one shears it into filaments and keeps them moving, for a dozen
  sin/cos rather than the two dozen noise fetches a curl-of-noise field costs.
- **Bloom without a blur** (Nebula): blurring the picture means storing it and
  reading it back several times. But what gets blurred is fewer than two
  thousand soft dots, and the blur of a dot is another, wider dot. So every mote
  brings its own glow, a wide faint sprite with the profile the blur would have
  given it, drawn into a texture a sixth as wide and as tall as the canvas.
- **Tone mapping**: all that light can add up to more than 1.0. Reinhard
  (`c/(1+c)`) with an S-curve (a smoothstep, which darkens the dark half and
  brightens the bright one) rolls it smoothly back into displayable range in
  Nebula and Spectrum Tunnel; Holidays, which is a lit scene and not a
  glow on black, uses `1 - exp(-c)`, which leaves the dark end alone. All the others end with the
  [finish](#the-finish), except Ink and Marbling, which are paint on paper and draw straight into the canvas.
- **Dither**: smooth gradients near black show their 8-bit steps. A little fixed
  noise, less than one step, hides them.

### The finish

`HDRFinish` is the end of a picture that is made of light, in one place. A visualizer that has one draws
into `scene`, a texture of 16-bit floats in which a color is an amount of light, and never touches the
canvas itself:

```mermaid
flowchart LR
    SCENE["scene<br>rgba16Float, as large as the canvas"] --> D1["shrink<br>1/2"] --> D2["1/4"] --> D3["… 1/64"]
    D3 --> U2["widen, added onto<br>the size above"] --> U1["… 1/2"]
    SCENE --> F["finish: scene + glow<br>→ film curve → sRGB → mild red → dither"]
    U1 --> F --> CANVAS["canvas<br>bgra8Unorm"]
```

- **The glow** is the scene at six sizes, each half as large as the one before, added up from the smallest to the
  largest. Every step filters with a small tent, and together they make a glow that is bright and narrow in the
  middle and as wide as a good tenth of the picture's height. All of the scene glows a little, without a threshold, because
  a threshold makes a line flicker that is just at it. The way up adds onto the textures of the
  way down and needs none of its own.
- **The film curve** (`filmed` in `Shared.h`) is K. Narkowicz's fit of ACES. Shadows get a little deeper, and what is
  far too bright turns white and not into a flat patch.
- **sRGB**: the canvas is `bgra8Unorm`, so nobody else turns light into what a display expects. `displayed` does
  it, and adds the dither. Nebula, Spectrum Tunnel and Holidays add up light too, but their own tone curves go straight to the
  bytes of the canvas, without this step. So a shader of theirs that is moved into `scene` comes out too bright.
- **No red is a pure one**, because that flashes sooner than any other color. `mildRed` from `MildRed.h` turns one a
  little toward orange or pink, whichever it leans to, and `Look.mildness` switches it off.
- **It costs** 48 MB at 2880 × 1800 and about two fifths of the 1.3 ms that the GPU needs for a frame of Night
  Drive there. Only a visualizer that makes one pays for it.

## Keeping it cheap

An Apple GPU works through a frame one small tile at a time, in fast memory of
its own, and works out which triangle is in front at each pixel _before_ it
shades any. What follows is what turned out to matter on it, with the most
useful first:

- **Bake what doesn't move.** The room in Holidays is drawn into a texture
  when the window or a setting changes, and read back one texel to a pixel after
  that. What it stores is not the finished color but the light, or what the
  surface does with it, so moving light still falls on it.
- **Compute smooth things small.** A glow, a flame and a haze have no
  fine detail, so a small grid stretched over the canvas looks the same as
  computing them for every pixel. The air in Cathedral has 160 × 100 × 64 cells. Only what is sharp
  is drawn at full size on top.
- **Draw what many pixels ask for once.** Each ray of Aurora is a column in one map of the
  sky, whatever crosses the canvas there, and a pixel looks up one place in it.
- **Work on the surface, not on the screen.** Spectrum Tunnel used to march up to 60
  steps through the cave for every pixel. Its wall now unrolls into a texture, kernels
  light the texels of that, and a mesh puts them on screen. The kernels cost the same
  however large the canvas is.
- **Let the corners of triangles do it.** Light that changes slowly across a room
  is worked out at the vertices of a mesh, and the GPU interpolates it for free.
- **Draw opaque where you can.** Nothing hidden by something opaque is ever
  shaded, so overlapping costs nothing. Blending and `discard_fragment` give that up.
- **Stay in the tile.** Nebula adds up its light in a target with 16-bit floats per
  channel, which can go past 1.0, and which never reaches memory (`.memoryless`):
  the last draw of the same pass reads it back and writes the finished color. A
  full-size target that one pass stores and another reads costs more than most of
  what the shaders do with it. The [finish](#the-finish) is such a target and can't do without, because
  a glow reads its neighbors. Depths and the four samples per pixel of Night Drive do stay in the tile: an
  `OffscreenTarget` with `samples:` or a depth format is `.memoryless`.
- **Give each kind of thing its own small shader.** Code that a pixel skips still
  slows it down, because the GPU sets registers aside for the longest path.
- **Use `half`** for colors and masks. Positions, distances and clocks need the
  precision of `float`.

Two traps when measuring:

- **GPU time in the running app says little.** macOS lowers the GPU's clock until
  even a light load fills most of the refresh, so half the work can measure the
  same. `make visualizers ARGS="<id> --only cost"` renders many frames back to back
  into a texture instead, and gives the time and the memory. Leave the Mac alone
  while it runs. See [Checking a visualizer](visualizers.md#checking-a-visualizer).
- **Look at the picture in motion.** Every shortcut above can leave something
  that a still frame hides: a shimmer on an edge, a glow that jumps from texel to
  texel, a bake that is one option behind.

## Where the pixels come from, per visualizer

| Visualizer      | CPU work per frame                                                                                            | When something changes                                                                                     | GPU passes, every frame                                                                                                                                                                                                 |
| --------------- | ------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Nebula          | an `Afterglow`                                                                                                | how many particles each mote stands for, on a new Density                                                  | compute (simulation, sky) → haze, a sixth as wide and as tall → sharp light at full size, tone-mapped in the same pass                                                                                                  |
| Spectrum Tunnel | an `Afterglow`, the flight and the camera                                                                     | the rock, a stretch ahead of the flight                                                                    | compute (the wall and the steam, then the light on every texel of it) → a mesh of the wall, with a depth buffer                                                                                                         |
| Aurora          | where the curtains hang, how they fold, and what the beats send along them                                    | four lands, their firs and the Milky Way, once                                                             | the curtains' points, spots of light added up in a map around the point where all rays meet, the light rising through it, a small copy for the lake and the snow, one pass for the picture, the glow and the film curve |
| Bars            | the columns, needles, lamps, the light and the camera                                                         | the letters, the dial and the wear of the surfaces, once                                                   | the segments, the scope and a small picture of all that gives off light, then the machine with four samples per pixel, the lens, the glow and the film curve                                                            |
| Holidays        | fuel history → one buffer                                                                                     | the room and the wood, on a new size or Decorations                                                        | compute (three sheets of flame) → meshes that light the bakes, then candles, bulbs and up to 232 sparks blended over them                                                                                               |
| Night Drive     | where the car, the sun and the camera are                                                                     | nothing                                                                                                    | the air, a quarter as wide and as tall → the land, the sky and the fences, with depths and four samples per pixel → the finish                                                                                          |
| Event Horizon   | where the camera is, how hot the disk is, the rings and the front of a Section                                | the sky, one side of a cube in each of the first six frames                                                | compute (1,024 rays around the hole, the disk by distance and by angle) → one pass at full size → the finish                                                                                                            |
| Silk            | which figure the cloth is, how far it is wrung, and the camera, which goes after 121 points of it             | –                                                                                                          | compute (the folds at every corner of the mesh, and what every thread has of the music) → the cloth out of focus, an eighth as wide and as tall → the cloth, over what is left of the last frames → the finish          |
| Cymatics        | when the plate is struck, which figure it rings in and what the lamps look like                               | the figure, a few times in a bar while it changes; more grains, on a larger canvas                         | compute (some 210,000 grains) → the sand added up and blurred, a third as wide and as tall → grains and plate, four samples per pixel → the finish                                                                      |
| Fireworks       | an `Afterglow`, the crew: up to 72 shells, 96 puffs and 16 lights                                             | the skyline, on a new size or new City                                                                     | smoke and air, a quarter as wide and as tall → sky, city and a strip per star → that at a half, an eighth and a thirty-second of the size → water → the finish                                                          |
| Mycelium        | the rings, the clearings and how the threads grow, in steps of 1/60 s                                         | more tips, on a larger canvas                                                                              | compute (490,000 tips, what they leave, its spreading, the rings) → haze, a quarter as wide and as tall → the threads at full size → the finish                                                                         |
| Ink             | what the brushes do, in steps of 1/60 s                                                                       | five seconds of painting again, on another Palette or cover                                                | compute (the water: pushes, eddies, pressure) → the water's own velocity → two layers of pigment and the marks on them → the paper over the canvas                                                                      |
| Ferrofluid      | the magnet, the lamps and the camera                                                                          | how high each of 9,216 spikes is                                                                           | late in a Build the spikes upside down, half as wide and as tall → the spikes and the pool, four samples a pixel and a depth buffer → a depth of field, a third as wide and as tall → the finish                        |
| Pulsar          | how far the paper has moved, up to 90 lines, the camera                                                       | –                                                                                                          | compute (the height and the light of every line at every column) → the lines from the last to the first, each hiding what is behind it → the finish                                                                     |
| Kaleido         | how far each beat, Build and Drop moves the picture, and which folds, waves and colors a Section has          | the light of six figures into the last picture, which is kept as angle by logarithm of the distance        | its mipmaps, then the folds and the colors, the heart and the spokes, the glow and the film curve                                                                                                                       |
| Laser Show      | where up to 13 lasers point and what they draw, and which clip is on the wall                                 | a cube of noise, for the fog                                                                               | the LED wall, a pixel for each LED → fog and sheets of light, a quarter as wide and as tall → stage, beams, jets of fog and the crowd, with a depth buffer → the finish                                                 |
| Medusa          | where every jellyfish is, how far it is closed, and where the edge of its bell was up to 17 seconds ago       | –                                                                                                          | the deep and the far ones, a quarter as wide and as tall, and a blur → those that are too close → the water, the snow and the glass of each from back to front, four samples a pixel → the finish                       |
| Marbling        | what falls, which comb goes through it, and what can come off the list                                        | a strip of the sheet with everything that has come to rest, the net with what is still moving              | the page, with the edges as wide as its pixels                                                                                                                                                                          |
| Murmuration     | the way of the flock, of the falcon and of the light                                                          | up to six steps of every bird, against a grid that says who is around it                                   | the sky and its clouds at half size, then the pond, the birds and the reeds, the glow and the film curve                                                                                                                |
| Cathedral       | where the camera is, and how far each light has come                                                          | the stone (once), then 128 pitches by five beats and the wall of windows as one small picture with mipmaps | the air as a grid of 160 × 100 × 64, the church with four samples per pixel, then the glow and the film curve                                                                                                           |
| Lissajous       | the two strongest notes in each third of both channels (a transform of 4,096 samples, 11 µs), and the figures | –                                                                                                          | the phosphor, half as wide and as tall, with the light of three beams → the tube: glass, grid, phosphor, and the beams once more → the finish                                                                           |
| Rain            | the drops on the pane, which cars and people are out, and how bright each light of the street is              | the street and its lights, once for the eye and once small for the drops                                   | the water, the mist and the glass, then the glow and the film curve                                                                                                                                                     |

On an M6 at 2880 × 1800 a frame takes the GPU 1.3 ms in Night Drive, where every pixel is made of light, up to
3 ms in those that simulate something, and 0.09 to 0.13 ms in Nebula, Spectrum Tunnel and Holidays. Before the
work described under "Keeping it cheap" it took an M5 up to 24 ms (Spectrum Tunnel), and 0.11 to
0.19 ms after it. Filling the canvas with one flat color took 0.09 there.

See [Visualizers](visualizers.md) for how each one turns audio into imagery.
