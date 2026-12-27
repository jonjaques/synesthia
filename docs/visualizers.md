# Visualizers

Visualizers are Synesthia's plugin system: self-contained modules that turn
the shared audio analysis into imagery. This document explains the contract,
walks through the five built-ins, and shows how to add a new one.
Code: `Synesthia/Visualizers/`.

## The plugin contract

```mermaid
classDiagram
    class Visualizer {
        <<protocol>>
        +draw(frame)
    }
    class VisualizerFrame {
        +target: FrameTarget
        +commandBuffer: MTLCommandBuffer
        +uniforms: VizUniforms
        +snapshot: AudioSnapshot
    }
    class VisualizerDescriptor {
        +id: String
        +name: String
        +tagline: String
        +palette: Int
        +ownColors: [SIMD3~Float~]
        +energy: ClosedRange~Double~
        +isBright: Bool
        +month: Int?
        +options: [VisualizerOption]
        +make(device, library, pixelFormat) VisualizerPipelines
    }
    class VisualizerPipelines {
        <<protocol>>
        +prepare(device, width, height) Visualizer
    }
    class VisualizerOption {
        +id: String
        +name: String
        +range: ClosedRange~Double~
        +defaultValue: Double
        +kind: slider|toggle|choice
        +slot: Int
    }
    class VisualizerRegistry {
        +all: [VisualizerDescriptor]
        +register(descriptor)
        +descriptor(id)
        +shortcut(for id) KeyboardShortcut?
    }
    class GPUParticleSystem {
        +capacity: Int
        +step(on encoder, count, uniforms, snapshot)
        +encodeSprites(into encoder, count)
    }
    class VisualizerSettings {
        +tuning(for descriptor) VisualizerTuning
    }
    VisualizerRegistry o-- VisualizerDescriptor
    VisualizerDescriptor o-- "0..10" VisualizerOption
    VisualizerDescriptor ..> VisualizerPipelines : make() compiles
    VisualizerPipelines ..> Visualizer : prepare() creates
    Visualizer ..> VisualizerFrame : draws
    NebulaVisualizer --> GPUParticleSystem : simulates on
    NebulaVisualizer --> NebulaCloud : counts its motes with
    TunnelVisualizer --> TunnelFlight : steers by
    TunnelVisualizer --> TunnelRock : carves what it asks for
    HolidaysVisualizer --> HearthFire : burns
    Visualizer <|.. NebulaVisualizer
    Visualizer <|.. TunnelVisualizer
    Visualizer <|.. AuroraVisualizer
    Visualizer <|.. BarsVisualizer
    Visualizer <|.. HolidaysVisualizer
    Visualizer <|.. FullscreenShaderVisualizer
    VisualizerSettings ..> VisualizerDescriptor : persists per id
```

Two pieces, deliberately separated:

- **`VisualizerDescriptor`** — a cheap static _value_: identity, UI strings,
  its [colors](#colors), at most eight options (Nebula has ten, and there are sixteen
  slots), and a factory closure. Descriptors for every visualizer exist all the time (they
  populate menus). `energy` and `isBright` say when it is at its best: how much has to be
  going on in the music, from 0 to 1, and whether most of its picture is lit. `month` is for
  one that belongs to a month, as Holidays does. [The Director](rendering.md#the-director)
  chooses the next visualizer by those three.
- **The `Visualizer` class** — the expensive _instance_ holding GPU
  pipelines, textures and buffers. Only the selected one is kept. It is built when it
  is chosen, or a few seconds before the Director brings it on, and it goes away
  once the next one has the canvas.

**Building one takes two steps**, and the type in between keeps them apart:

1. `make` compiles the shaders into pipelines and does nothing else. It returns a
   `VisualizerPipelines`, usually a struct called `Pipelines` inside the class.
2. `prepare` makes the visualizer from those: every texture and buffer, and whatever
   state it begins with. It gets the size of the canvas, so that the first frame finds
   its textures there.

Only the first step runs for every visualizer there is, once shortly after launch. What
it makes is thrown away, but by then macOS has compiled the shaders, so picking one later
is instant. A texture made in that step would be made for all of them at once.
`VisualizerWorkshopTests` puts a stand-in in the place of the GPU and finds it.

Both steps run off the main thread. That is why the pipelines are a `nonisolated` type,
and why the `init` that `prepare` calls is `nonisolated` too. Everything after that,
`draw` included, is on the main thread as usual.

The runtime contract is a single method: once per frame,

```swift
func draw(_ frame: VisualizerFrame)
```

encode whatever GPU work you like into `frame.commandBuffer`, and finish with a picture in
`frame.target`. That is the screen, or a texture while one visualizer
[fades into another](rendering.md#one-visualizer-into-another) and in the seconds before
the Director brings yours on, and you can't tell which.
Two can be alive at once, so keep state in the object and not in statics. The host has already
put together `frame.uniforms`, which has the music, the beat, the user's tuning and your
option values in `p[0…15]`. `frame.snapshot` is for bulk data: the 64 bands of the
spectrum and the 256 points of the waveform.

**Everything else is automatic.** Declare options in the descriptor and they
appear in the Options popover, arrive in the shader's `p` array at the slot each
one names, and persist per-visualizer (`VisualizerSettings` keys tunings by
descriptor id — switching visualizers restores each one's own look, including
its palette). An option is a slider unless you build it with
`.toggle(id:name:defaultOn:slot:)`, which draws a switch and delivers 0 or 1 in
the same slot — test it with `> 0.5` in the shader. For a pick from a list, build
it with `.choice(id:name:choices:slot:)`: it draws a pop-up menu and delivers the
index of the chosen name, which the shader rounds back to an int. That index is
what gets persisted, so once a list has shipped, only ever append to it.

There are `VizUniforms.parameterCount` (16) slots, and **every option declares
which one it lands in**. Name the same numbers at the top of your shader file
rather than indexing by hand:

```metal
constant int kNebulaTurbulence = 3;   // …then u.p[kNebulaTurbulence]
```

```swift
VisualizerOption(id: "turbulence", name: "Turbulence",
                 range: 0.0...2.5, defaultValue: 1.0, slot: 3)
```

`slot` has no default, so a new option cannot silently collide with an existing
one — the compiler asks. It used to be inferred from the option's position in
the array, which meant reordering the popover remapped every shader constant for
that visualizer with no build error and no test failure. Two tests in
`VizUniformsTests` now pin the Swift slots against the MSL table; the table in
`optionSlotsMatchTheShaderConstants` is hand-transcribed from the shaders on
purpose, so don't rewrite it in terms of the descriptors.

### What the uniforms know

What is in the sound at this moment is in `bass`, `mid`, `treble`, `level`, `centroid` and
the registers from `subBass` to `air`, all roughly 0 to 1. `trebleBeat` and `flux` jump up
with a hi-hat and with anything that starts to sound, and fall again smoothly.
[Audio pipeline](audio-pipeline.md) says how each is measured.

**Where the music is** comes from the [Beat Clock](../CONTEXT.md#the-beat):

| Field             | What it is                                                                          |
| ----------------- | ----------------------------------------------------------------------------------- |
| `beat`            | the Pulse: jumps to `beatStrength` on a beat and falls to a third within 0.16 s     |
| `beatHit`         | 1 on the frame in which a Pulse starts, 0 otherwise                                 |
| `beatCount`       | Pulses since launch, for anything that does something else each time                |
| `beatStrength`    | how strong anything may be that a beat sets off, 0 while there is none to go by     |
| `beats`           | the Count: beats so far, with the way to the next one behind the point              |
| `beatPhase`       | that way alone, 0 to 1. It stays exact, and `beats` has steps of 1/1000 after hours |
| `beatInBar`       | which one of its bar this beat is, from 0                                           |
| `beatsPerBar`     | 4, or 3 in a waltz                                                                  |
| `bar`, `barPhase` | bars so far, and the way through this one                                           |
| `bpm`             | the tempo                                                                           |
| `clockConfidence` | how many of the last three Readings fit, 0 to 1                                     |

**All of it works while nobody knows the beat, too**, so a visualizer is written once and not
twice:

- Only a build with `PLAYER_INTEGRATION` listens for the beat in system audio. In the others
  the kicks that the Analyzer hears lead the Count, four of them make a bar, and
  everything in the table means the same.
- Where the app does listen but doesn't know the beat yet, as in the first seconds of a song,
  the Count runs on evenly and `beatStrength` is 0. Kicks set off the Pulse meanwhile, at
  full strength. So `beat` always has something to show, and whatever is scaled by
  `beatStrength` stays away until there is a beat it could be on.

What a shader mustn't do is work out the bar from the Count. Beat 8 needn't begin one, and a
waltz has three beats to a bar. Ask `beatInBar`, or `inBar(u, n)` for another beat than this
one.

**What the song does** is at rest where nobody knows it, all but `section`. A file has its Song Map, with
which everything here is known. Heard for the first time, a song has all of it but `toDrop`. Where the app
doesn't listen, `energy` is how loud it is, and there are no Builds, Drops or players:

| Field                                | What it is                                                                | At rest |
| ------------------------------------ | ------------------------------------------------------------------------- | ------- |
| `energy`                             | how much is going on, 0 to 1                                              | 0       |
| `build`                              | how far a Build has come, 0 to 1. Without a map a Drop comes at about 0.5 | 0       |
| `drop`                               | 1 on a Drop, and a third of that 1.2 s later                              | 0       |
| `sinceDrop`, `toDrop`                | beats since the last Drop, and until the next one                         | 1,000   |
| `sectionPhase`                       | the way through this Section, 0 to 1                                      | 0       |
| `vocal`, `drum`, `bassLine`, `other` | how much each of them is playing, some seconds late                       | 0       |

A Drop that nobody knows of is a thousand beats away, so `exp(-u.toDrop)` is right in any case and
a shader needs no second case for it.

`section` counts the Sections so far, and it always counts something. With a map they are the song's
own. Without one a new one begins with a song, with a Drop and after 16 bars, and where the kicks
lead, every half minute. So
something can change with it in any case, and what it shows is right as far as anybody knows.

**The rest** is what the host keeps so that no visualizer has to:

| Field              | What it is                                                                    |
| ------------------ | ----------------------------------------------------------------------------- |
| `kick`, `kickHit`  | the bass drum itself, on the beat or not: its envelope, and 1 when one landed |
| `trebleHit`        | 1 on the frame a hi-hat landed                                                |
| `time`, `dt`       | seconds since launch and since the last frame                                 |
| `frame`            | frames since launch, for per-frame hashes                                     |
| `reduceMotion`     | 1 when the system setting is on (see the ground rules)                        |
| `intro`            | 0 → 1 over 0.7 s at launch; 1 after a crossfade or a Cut                      |
| `palette`, `cover` | see [Colors](#colors)                                                         |

`beatHit`, `kickHit` and `trebleHit` are the ones that matter for simulations. The others
fall smoothly, so a shader can see "loud-ish" but never "a kick landed on _this_ frame" —
and an impulse has to be applied on exactly one frame or it either misfires or applies
forever. Spotting the rising edge needs the previous frame's value, which the host has and
a GPU kernel does not.

### Showing the beat

**The clock says when, and the bands say what and how hard.** A picture that only pulses is
dull, and one that only follows the bands misses the beat.

- **Move on the beat rather than light up.** `leaps(u)` is the Count as something that jumps
  ahead on every beat and nearly rests until the next. Whatever turns, flies or flows can
  go by it.
- **Send something off.** `sinceBeat(u)`, `toBeat(u)` and `sinceBar(u)` are in seconds, so a
  ring that travels by them takes as long at any tempo. Nebula's shockwave, the tunnel's
  ring of light and the light that runs along Aurora's ribbons are made this way. It has to
  be gone by the next beat, and earlier where the kicks lead. Nobody knows when the next one
  comes there, so `beatPhase` stops at 0.95 and waits, and a ring would stand still. Multiply
  its light by `underway(u)`, which is `beatStrength` for half of the way and then fades.
- **Scale what a beat sets off by `beatStrength`** if it reads neither `beat` nor `underway`. It
  is a half while the clock isn't sure yet, a quarter with Reduce Motion or when macOS is
  told to dim flashing lights, and 0 when there is no beat.

**Only the Pulse may light up something large.** Pulses come at least 340 ms apart, which is
three in a second at the most, and that is as much as may flash. The bands, the registers, the level and
the hi-hats jump up to sixteen times a second. Whatever is small can follow them. If much of
the picture does, it flashes, and turning it down doesn't help. Three of the built-ins did that until
2.0. For everything large there is `Afterglow`: a visualizer that keeps one gets its uniforms and
its Snapshot back with values that come up within a moment and go down slowly.

```swift
private var afterglow = Afterglow()

func draw(_ frame: VisualizerFrame) {
    let (uniforms, snapshot) = afterglow.soften(frame)   // once per frame
```

**The sliders mustn't make it flash either**, and as factors they do: Glow at 2.5 makes every light that
much larger, and Speed at 3 sends three times as many past the same spot. What flashes is a large
change that comes often. So whatever makes a picture faster has to take some of its contrast away, and
whatever makes it brighter has to stop somewhere:

- An `Afterglow` already applies a Sensitivity above 1, as a curve that lifts what is quiet and leaves
  what is loud where it is. `uniforms.sensitivity` comes back as 1 at most, so multiply by it as
  always.
- The faster the tunnel flies, the further ahead its lamp points and the smoother the rock is lit.
- A mote of Nebula gets less of its light the more of it there is and the faster it goes
  (`nebulaSpot`).
- Holidays lets its flames burn at 1.4 times the pace at most, whatever Speed says, and its sparks go by
  the slider.

**A light Palette flashes where a dark one doesn't**, because the same beat makes a larger
difference in it. A narrower ring helps, or less light: the tunnel takes some off where the
Palette is a light one.

`make visualizers` counts how much of the picture flashes, also with every slider at either end, and
`flashes.jpg` shows where.

### Colors

A Palette is a gradient that goes around, a color for any `t`. The user picks one per
visualizer. There are seven, and `Palettes.names` has them in order:

| Palette                           | What it is                                                                    |
| --------------------------------- | ----------------------------------------------------------------------------- |
| Prism, Ember, Ocean, Violet, Mono | the same for every visualizer                                                 |
| Own                               | the colors that a visualizer was designed with. One without any hasn't got it |
| Cover                             | runs through four colors of the cover that is showing                         |

- **In a shader, `cosPalette(t, u)` is the chosen Palette** at `t`. `tint(u, t, own)` is the
  same, except that it gives back `own` when the Palette is Own. So
  `tint(u, t, neon(t))` draws with a gradient of the visualizer's own, and
  `tint(u, 0.1, float3(1.0, 0.85, 0.6))` with a single color. `neon` is one that several
  can share. Where there is only `cosPalette`, Own runs through four colors of the swatch, a
  quarter of it apart.
- **The descriptor names the default.** `palette:` is where a visualizer starts until somebody
  picks another, and it is Prism if you say nothing. One that draws with `tint` also needs `ownColors:`,
  the stops of the gradient on the swatch. They should look like what the shader passes to `tint`.
  Nothing can check that for you.
- **A shader never sees Cover without a cover.** The host puts in the default then. A stored
  choice stays stored. The App Store build asks no Player for anything, so it never has a cover and
  doesn't offer the Palette.
- **`CoverColors` finds the four colors**: the ones that cover much of the picture and are strong,
  far enough from one another, with the dark ones lifted until they show on black. They are in
  an order in which the gradient takes the shortest way around. A cover in black and white makes a gray
  palette. When the song changes, one set turns into the next within 0.8 s.
- **On the CPU it is `u.paletteWave.color(t)`.** To find out whether something baked is stale,
  compare `u.paletteWave` and not `u.palette`, which stays the same from one cover to the next.

## How the audio maps to visuals

All five built-ins follow the same philosophy — _different registers drive
different elements_, so the picture decomposes the music rather than just
pulsing with loudness:

| Audio feature               | Nebula                               | Spectrum Tunnel                                      | Aurora                                      | Bars                           | Holidays                             |
| --------------------------- | ------------------------------------ | ---------------------------------------------------- | ------------------------------------------- | ------------------------------ | ------------------------------------ |
| the beat                    | core surges + a shockwave out of it  | a push forward + a ring of light down the tunnel     | a light along each ribbon, stars, low jumps | console lamp + VU backlights   | flare, a shower of sparks            |
| `bands[64]`                 | one band per particle (~1.4k each)   | how far the wall bulges in, and how bright, by angle | ribbon glow by height                       | column height + peak-hold caps | flame height by strip, string lights |
| `waveform[256]`             | the oscilloscope ring                | rings around the bore                                | —                                           | the scope's trace              | —                                    |
| `level` (RMS)               | the oscilloscope ring's fade         | scene exposure                                       | —                                           | the program VU needle          | firelight, coals                     |
| `trebleBeat` (hi-hat)       | comets from the halo, dust lights up | glitter in the rock                                  | half the stars, a shiver in the highs       | —                              | crackle, half the string lights      |
| `flux` (any onset)          | turbulence opens up                  | —                                                    | —                                           | console lamp                   | —                                    |
| `centroid` (brightness)     | hue shift                            | hue shift                                            | hue shift                                   | hue shift                      | flame temperature                    |
| sub-bands (`subBass`…`air`) | flicker, halos, haze, stars          | width of the bore, ridges, steam, ribs, glitter      | waves along each ribbon, fog, haze, stars   | the bay's eight indicator LEDs | coals (`subBass`)                    |

Nebula, Spectrum Tunnel and Aurora read the bands, the registers and the level from an
[`Afterglow`](#showing-the-beat).

### Spectrum Tunnel (`TunnelVisualizer` + the `tunnel…` shaders)

A flight through a cave whose rock is the music. The tunnel is a bore around a
centerline that snakes through space, so its bends really hide what is behind them.
Each angular lane of the wall reads one spectrum band (bass at the floor, treble
overhead, mirror-folded so there is no seam), and loud bands bulge the rock inward.
The bass widens the bore, the waveform rings it, the low-mids cut spiral ridges,
and every beat gives the flight a push and sends a ring of light down the tunnel.

The wall has one radius for each angle and depth, so it unrolls into a texture,
and the work is done there: per texel of the wall, not per pixel of the canvas.

1. **The rock is carved ahead of the flight**, a stretch at a time, on one frame in
   twenty or so. It never repeats. Its rows go around in a set of textures, so that
   new rock replaces what the flight has left behind (`TunnelRock` keeps track).
   The Ripple slider makes all of it stale, because taller crags also lean over
   further.
2. **Kernels carve the wall and light it.** Every texel gets a radius from the rock
   and this frame's audio. Then a march from the camera to that texel estimates how
   many steps a sphere trace would have taken to get there, and that count _is_ the
   light: a ray that grazes the rock takes many, so crevices and crests glow without
   anything computing a normal.
3. **A mesh with a depth buffer draws it** at full size. All a pixel does is look up
   its color, and put back two sets of contour lines that are too fine for the
   texture. Two samples per pixel take the stairs off the silhouettes. On an Apple
   GPU they never leave tile memory, and neither do the depths.

- **The wall has three mip levels**, each for one stretch of depth. A texel far off
  covers fewer pixels, and coarser levels keep it a few pixels wide.
- **`TunnelFlight` steers, in `Double`s.** Shaders measure depth from the camera, and
  what depends on the distance flown reaches them as a phase that is already
  wrapped. When they were handed the clock itself, single precision ran out after an
  hour or so and took the layers of the rock with it. Speed and Twist are rates that
  the flight adds up, so a slider changes how fast things go from here on and not
  where they are.
- **A beat makes it faster, and not farther.** The Pulse adds to the speed, so the flight
  surges and never turns around. Adding it to the place put the camera ahead in one
  frame and had it slide back afterward.
- **All of the picture is wall**, so whatever lights the wall lights everything. That is why its
  light follows an `Afterglow`. The ring sets out three units ahead, because from the camera
  on it would first sweep over all there is to see, and what is about to go past the camera is
  dimmed, because bright crags flicker there. With more Speed that goes for more of the rock, and
  with more Speed, Ripple or Glow the crags get less contrast (`tunnelCrevice`).
- **The mesh slides along the rock in whole steps.** Moving smoothly, its vertices
  would slip over the crags and make them boil.
- **Three fences let the frame overlap.** The vertices need only the wall, and the
  light is the longest kernel, so they can be done by the time the light is. Metal's
  own hazard tracking holds back the whole pass until everything it reads is
  finished.

### Aurora (`AuroraVisualizer` + the `aurora…` shaders)

A night sky with haze and ground fog, a star field that twinkles with the
percussion, and up to eight ribbons, one per register: sub-bass at the bottom of
the sky, air at the top. Each ribbon moves in its own way (lows fat and slow and
jumping on the beat, highs thin and fast) and is shaded along its length by the fine
spectrum inside its register.

- **A glow is split in two.** A ribbon's glow reaches every pixel, and almost all
  of it is smooth; only the crest on the curve itself is sharp. So the shader
  takes a rounded-off version of the glow, which a grid of 512 × 320 cells can
  carry, and a compute pass adds up all eight for the whole sky. What was rounded
  off is zero a short way from the curve, and a thin strip per ribbon adds it back
  at full size. The two halves come to the original glow, not to a blurred copy.
- **A ribbon's music runs along it.** `AuroraWaves` keeps what every register did in the last
  two seconds, and a ribbon shows that from one place outward to both sides, as waves and as
  light. On a beat a light sets out from there as well. So a ribbon never moves or lights up
  as a whole, which with eight on the canvas would make all of it flash. The ribbons used to
  follow the waveform, but that is another one in every frame and threw them about.
- **The stars never move**, so `AuroraVisualizer.Star` places them once, on the
  CPU, and each is drawn as one point sprite. The vertex shader decides how bright:
  the air band sets the twinkle, and every hi-hat and beat lights up a different
  constellation.

### Nebula (`NebulaVisualizer` + `NebulaCloud` + `GPUParticleSystem`)

The one that simulates on the GPU. The CPU encodes a dispatch and touches no
particle data: the buffers are `.storageModePrivate`, so it _can't_.

Density asks for up to 131,072 particles, but **only 1,794 of them differ**. Where
a particle starts comes from its band and a hash of its index, worked out in single
precision, which can't tell large indices apart. So many start out alike, and those
feel the same forces and never part. `NebulaCloud` finds the different ones, the
_motes_, and counts how many particles each stands for at the current Density. A
mote is simulated and drawn once, with the light of all of them. The pile-ups are
the look, too: at the default density 64 motes, one per band, hold six in seven of
the particles, and they are the glowing knots the picture is built around. A hash
that told every particle apart would draw an even haze of dust.

```mermaid
flowchart LR
    subgraph SIM["compute, side by side"]
        A[("state A")] --> STEP["nebulaStep<br>1 thread / mote:<br>orbit → target → forces → integrate<br>→ size, color → what the camera sees"]
        STEP --> B[("state B")]
        SKY["nebulaSky, 128 rows tall<br>smoke, halos, dust lane"]
    end
    STEP --> REC[("sprite records")]
    subgraph HAZE["haze pass, a sixth as wide and as tall"]
        GLOW["a soft glow around the motes and the scope"] --> UNDER["the sky behind them"] --> WIDE["sprites over 96 px wide"]
    end
    subgraph FINAL["final pass, full size, in tile memory"]
        SHARP["stars, scope, the other sprites:<br>additive, float16"] --> TM["add the haze, tone-map, dither<br>→ drawable"]
    end
    REC --> GLOW
    REC --> WIDE
    REC --> SHARP
    SKY --> UNDER
    WIDE --> TM
```

The picture is put together in two passes. The haze pass is small and takes
whatever has no sharp edge: the glows, the sky, and the sprites so wide that nobody
can tell. The final pass draws the rest at full size, adds the haze and maps the sum
to the screen.

Each particle permanently listens to one of the 64 bands (dealt round-robin by
index, so however many there are, they cover the spectrum evenly) and
belongs to one of three bodies: bass bands form a tight pulsing core, mids a
flattened galaxy disc with differential rotation, treble a spherical halo that
throws comets on hi-hat transients.

The simulation is **force-based**, which is the part that matters. The body's
shape gives every particle a _target position_ from its band's energy; a spring
pulls it there while three things push it off:

- **Divergence-free turbulence**, opened up by the mids and any onset, faster with the treble — what
  makes the cloud look alive between hits. See [rendering.md](rendering.md#drawing-techniques-used)
  for why incompressibility is the requirement rather than a nicety.
- **Comet impulses** on `trebleHit`, flung by a hashed ~30% of the halo's dust.
- **The shockwave** that every beat sends off. Its front is worked out from the time
  since that beat (`nebulaShockway`) rather than integrated, so it needs no state
  _and_ is literally the same wave the background's ring draws. Those two used to be
  separate constructions that merely resembled each other.

So the shapes stay legible while the motion between them becomes weather. Color
is layered the same way: hue comes from the particle's band (the spectrum laid
out across the cloud), plus a per-body offset (so core, disc and halo read as
three materials rather than one gradient), plus its own speed (motion as visible
iridescence). Energy pushes _saturation and exposure_ up rather than mixing
toward white — brightness belongs in the magnitude, and the HDR tonemap turns a
hot enough color white by itself. Only `heat` (comet flares, the shockwave
front) goes deliberately white-hot.

Heavy motes cross all the time, and at the default Density each is worth over a
thousand particles, so simply adding their light would flare at every crossing.
`nebulaCrowd` makes a spot fill up instead: the more light the others already
bring to it, the less each of them adds.

For the same reason a heavy mote is slow. It follows its band through an `Afterglow`, and it
doesn't answer the hi-hats, twinkle, or fly off as a comet. Dust does all of that. The halos
behind the bodies breathe with their registers and leave the drums to the shockwave. And
`nebulaSpot` holds every mote back that brings a lot of light to a spot and is gone again quickly.

The turbulence scrolls faster with more treble. That used to be a factor of the time since launch, so
a hi-hat threw the flow further the longer the app had been running. After 100 seconds Nebula
flashed too much, with 28%, and a check of the first minute didn't show it. **Nothing that the music
changes may be multiplied by `u.time`.** Add it up over `dt` instead, as `NebulaFlow` does now, and
`TunnelFlight` and `HearthFire`.

The kernel suggests depth in two ways, both from the perspective factor: far
particles run cooler and dimmer (atmospheric perspective), while near ones grow
_and dim_, because a defocused sprite spreads a fixed amount of light over a
larger area. Without that second half, any particle swinging past the camera
becomes a solid disc over a third of the frame.

### Bars (`BarsVisualizer` + the `bars…` shaders)

A mixing console seen from the producer's chair, drawn with
[signed-distance fields](rendering.md#drawing-techniques-used).

```mermaid
flowchart TB
    subgraph BRIDGE["meter bridge (drawn front-on)"]
        BAY["VU meters · phosphor scope · 8 indicator LEDs"]
        WALL["LED spectrum wall: 8 to 64 columns, peak caps, over-lamps"]
        SHELF["gloss shelf — the wall's reflection"]
    end
    subgraph DESK["desk surface (floor projection)"]
        STRIP["one channel strip per spectrum slice:<br>knob + LED collar · channel lamp · moving fader"]
    end
    BAY --> WALL --> SHELF --> STRIP
```

Three things make it different from the three above:

- **Almost all of it is furniture.** `barsBakeFragment` draws the console with
  everything switched off into a texture, which stays good until the window, the
  colors or an option changes. With the Palette Cover the next song counts as well. A frame reads that back one texel to a pixel and
  lays an opaque quad over each place where something moves: a lit LED, a needle,
  the scope, the two ends of a channel strip. The texture holds light, not color,
  and its alpha says how much of the light that moves over a spot gets through to
  it. That is how the sweep across the metal, the lamps behind the meters and the
  spill on the desk still move over a baked console.
- **The console's physics runs on the CPU.** Everything a meter does with a
  _time constant_ needs memory between frames, which a fragment shader has
  none of: attack/release ballistics per column, peak caps that hang and then
  accelerate downward, motorized-fader lag, multi-second knob drift, and the
  damped-spring integration that gives the VU needles their overshoot (the
  left needle is a true ~300 ms VU ballistic, the right a 50 ms peak meter
  with a slow return). The result is one small float array — see
  `BarsVisualizer.Slot`, mirrored by the `kBars…` constants in Bars.metal —
  bound at `buffer(3)`. The shaders draw that state and read hardly any audio
  themselves: the scope shows the waveform, the indicators next to it show the
  sub-bands, and the spectral centroid shifts the hue of whatever is lit.
- **Everything is measured in screen-height units**, so a lens or a knob keeps
  its shape at any window aspect: `uv` is 0…1 on both axes, so a y distance is
  already in height units and an x distance becomes one by multiplying by the
  aspect ratio. The soft edge of every shape on the bridge is then one value,
  `aa`, 1.4 pixels wide.

The desk is a textbook floor projection: a fixed world width appears `dy`
wide on screen, where `dy` is the distance below the horizon, so world x is
`(screen x)/dy` and world depth is `1/dy`. Widgets are laid out in those world
coordinates and foreshorten for free. Their anti-aliasing width is
differentiated analytically rather than with `fwidth()`, which would be
undefined in the pixel quads straddling the horizon.

Bars also finishes differently: vibrance (a boost of saturation), then
`1 - exp(-x)` instead of the Reinhard + S-curve that Nebula, Spectrum Tunnel and
Aurora end with. Those are additive glow on black, where the S-curve's midtone
crush is what keeps them from looking milky; this one is lit hardware, and the same
curve would swallow the panel, the desk, and every unlit lens.

### Holidays (`HolidaysVisualizer` + the `holidays…` shaders)

The Yule log: one fixed shot of a brick fireplace, where the only things that
move are the fire and what the fire lights. So the picture is made in three
stages:

1. **The room and the wood are baked** into textures when the canvas changes size
   or the decorations are switched. They are signed-distance fields and brickwork;
   the firebox is a real box, intersected by a ray per pixel so its walls converge.
   What the bakes store is not how a pixel looks but what it does with light: how
   much of it comes back, and how much of that is the fire's.
2. **A compute kernel burns the fire** on a small grid: three sheets of flame,
   behind, between and in front of the logs.
3. **Meshes put the two together at full size.** Firelight changes slowly across
   the room, so the vertices work it out and the pixels multiply it by the bake and
   lay the flames over the result. Whatever moves by itself is blended on top:
   stockings, candle flames, string lights, and the sparks, as instanced quads.

- **The flame carries the music upward.** `HearthFire` (CPU, like Bars' ballistics)
  keeps the last 0.8 s of _fuel_, which is how loud a strip's slice of the spectrum
  was, for sixteen strips across the fire. The shader reads further back in that
  history the higher up the flame it is drawing. A kick is therefore a bulge that
  leaves the logs and climbs, where scaling the whole flame at once reads as a bar
  chart. The history is sampled on a fixed 60 Hz tick so it climbs at the same speed
  on any display.
- **Strips are dealt out from the middle.** Bass burns in the center and each
  register up alternates sides, so the fire keeps a fire's silhouette without
  the two halves mirroring each other.
- **Beats and hi-hats throw sparks** from two separate rings of four showers.
  In one ring a busy hi-hat would evict a beat whose sparks were still rising.
  Each spark's path is a closed-form function of its age, so there is no
  simulation buffer.
- **Two color controls, two jobs.** Flame color is the fire (natural, or
  red-and-green and friends); the shared Palette is the string lights, unless
  Flame color is Match Palette. The room's light is taken from the flame's
  color, so a two-tone fire lights each side of the firebox differently.
- **It never reads `u.time`.** Somebody will leave this one running all evening,
  and `hash21` runs out of float precision after a few hours of scrolling. The
  fire has its own clock, integrated from `dt` and `HearthFire.pace` and wrapped at 1024, over
  a noise lattice that repeats every 256 cells. The wrap is seamless **only
  while every scroll rate is a multiple of 0.25** — keep to that when tuning. (The
  flames themselves read a baked tile that repeats every 32 cells, for which a
  multiple of 1/32 is enough.) Integrating also means the Speed slider changes the
  rate without jumping the fire to another frame.

It finishes with Bars' exposure curve rather than the S-curve, for Bars' reason:
it is a lit room, not a glow on black.

## Adding a visualizer, step by step

1. **Write the shader(s).** Give your visualizer a `.metal` file of its own next to the
   others, called `Ripple.metal` here (compiled at build time, so errors surface in the
   build log). A Shadertoy-style visualizer is a single fragment function, and this is all
   of one:

   ```metal
   #include "Shared.h"

   constant int kRippleCount = 0;  // the slot of the option in step 2

   fragment float4 rippleFragment(FSQuadOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant float* bands [[buffer(1)]]) {
       float2 p = in.uv * 2.0 - 1.0;                 // uv is 0...1 from the bottom left
       p.x *= u.resolution.x / u.resolution.y;
       float r = length(p);
       // The rings run outward, and most of the way on the beat.
       float ring = 0.5 + 0.5 * sin((r * u.p[kRippleCount] - leaps(u) * u.speed) * 6.2832);
       float light = 0.3 + 2.0 * u.beat * exp(-3.0 * r) + bandAt(bands, r * 0.5) * u.sensitivity;
       float3 col = cosPalette(r * 0.4, u) * pow(ring, 8.0) * exp(-r) * light;
       return float4(col / (1.0 + col), 1.0);        // tone mapping
   }
   ```

   `Shared.h` has what every visualizer can use: the uniforms, the [palettes](#colors),
   the helpers for [the beat](#showing-the-beat), the noise, `bandAt`, which reads the
   spectrum at an x from 0 to 1, and `waveAt` for the waveform, which is at `buffer(2)`. `fullscreenVertex` in `Shared.metal` draws the
   triangle and hands your function an `FSQuadOut`. All `.metal` files end up in one
   library, so a function's name has to be the only one of its kind. Start it with the name
   of your visualizer, and make helpers `static`, which keeps them in their file.

   For a simulation, write a `kernel` pair instead and read
   `nebulaSeed`/`nebulaStep` first: `GPUParticleSystem` will run them for you,
   and the buffer indices it binds are fixed
   (see [rendering.md](rendering.md#gpu-compute-simulation-without-the-cpu)).

2. **Write the descriptor.** If your visualizer is nothing but a fragment
   shader, which is the way to start, you write no Swift class at all.
   `FullscreenShaderVisualizer` is the host: name your function and it builds the
   pipeline and encodes the pass, binding uniforms at 0, the bands at 1, and the
   waveform at 2. The file is called `RippleVisualizer.swift`, like the type in it.

   ```swift
   enum RippleVisualizer {
       static let descriptor = VisualizerDescriptor(
           id: "ripple",
           name: "Ripple",
           tagline: "Rings that spread from every beat",
           energy: 0.2...0.8, isBright: false,
           options: [
               VisualizerOption(
                   id: "count", name: "Rings", range: 1...12, defaultValue: 6,
                   slot: 0)  // arrives as u.p[0]
           ],
           make: {
               try FullscreenShaderVisualizer.Pipelines(
                   fragment: "rippleFragment", device: $0, library: $1, pixelFormat: $2)
           })
   }
   ```

   Note the fragment name is a _string_, so a typo is a runtime failure, not a
   build one: `makeRenderPipeline` throws `VisualizerError.missingFunction`, the
   host logs it, and the visualizer you came from stays on the canvas. If the
   broken one was already selected at launch, there is none to stay, and the
   canvas is black. Step 4 finds that out.

   **Write a class conforming to `Visualizer` when you need more than one pass.**
   That is where every built-in has ended up, because it is what makes a picture
   cheap: a texture that is drawn once, a kernel that fills a small grid, a mesh
   that carries the light. [Keeping it cheap](rendering.md#keeping-it-cheap) lists
   what to look for, and `RenderPasses.swift` has the plumbing: `OffscreenTarget`
   for a texture that follows the canvas size, `setFragmentInputs`,
   `setVertexInputs` and `setInputs` for the three standard bindings.

   It has three parts. The pipelines are compiled in the `init` of a
   `nonisolated struct Pipelines: VisualizerPipelines`. The textures, buffers and
   state are made in a `nonisolated init` of the class, which `Pipelines.prepare` calls
   with the size of the canvas. And `draw(_:)` encodes a frame. One rule there is yours to
   keep, because the host can't: do the CPU and compute work first, and take
   `frame.target.pass()` as late as possible, because it blocks until Core Animation hands
   over a drawable. `AuroraVisualizer` is the shortest one to read.

3. **Register it.** Give `RippleVisualizer.descriptor` a line in
   `VisualizerRegistry.swift` (or call `VisualizerRegistry.shared.register(_:)` at
   startup — the hook a future external-bundle loader would use). `make screenshots`
   reads that file too, which is why it is one line per visualizer. Then give it a
   row in the table of `optionSlotsMatchTheShaderConstants` in `VizUniformsTests`.
   That test compares its slots with the row, so copy the numbers from the constants
   in your `.metal` file. It fails until the row is there.

4. **Check it.** `make visualizers ARGS=ripple` draws it to three test songs, without the
   app, and measures it. See [Checking a visualizer](#checking-a-visualizer). With
   `--thumbnails` it makes the picture that `VisualizerRegistryTests` asks for.

That's the whole job. The Xcode project includes every file under `Synesthia/` by itself
(don't edit `project.pbxproj`), and the picker menu, options UI, and settings persistence
all follow from the descriptor. So does a shortcut, for the first nine in the registry:
⌘1 to ⌘9, and there is no ⌘10.

### Checking a visualizer

`make visualizers` compiles the app's shaders and visualizers into a small tool and draws from
that, so what it shows is what the app will show. All of it takes four or five minutes for one
visualizer, most of that for the sliders, and just the pictures take a few seconds.

```bash
make visualizers ARGS="ripple --only sheet"          # its contact sheet, to look at
make visualizers ARGS=ripple                         # every check there is
make visualizers ARGS="ripple --only beat,small"     # beat and flashing again
make visualizers ARGS="ripple --only palettes"       # flashing in the other Palettes
make visualizers ARGS="ripple --only sliders"        # … and with every slider at its ends
make visualizers ARGS="ripple --only entry --thumbnails"
make visualizers ARGS=--help
```

- **Look at `sheet.jpg` first.** It has the same visualizer in silence, a verse, a Build, a Drop
  and a break, with Reduce Motion, without the Beat Clock, in a small and in a wide window, and
  without the bass, the middle and the treble. `options.jpg` has Sensitivity, Speed and every option
  at both ends and every Palette, with a made-up cover for Cover.
- **Then read `report.md`.** Each number stands next to its limit: whether the picture follows the
  beat, whether it flashes, what it does with each third of the spectrum, what it costs, and
  whether it holds up at 30 and 120 frames a second, in silence and after ten minutes.
  [When one is done](plans/09-synesthia-2/visualizers.md#when-one-is-done) explains the limits.
  All five built-ins are older than those. They pass everything about flashing and the beat, in every
  Palette and with any one slider at its end, but most change too little without the treble. "Not
  checked", above the table, is what you have to see to yourself.
- **Beat and flashing are measured twice**, with the Beat Clock and by the Hits alone ("by Hits"). For
  flashing every Pulse is as strong as it can get ("strongest"), because the next song may have that
  much energy all the way through.
- **Flashing is also measured in every other Palette**, at 480 × 480. In a large window those were looked
  at once, for the five built-ins, and none of them did worse there.
- **And with each slider and each option at its ends**, one at a time and at that size. With two of them
  at once it can still flash.
- **The passages come at different times after launch**, from none to fifty minutes, because what
  drifts looks different then.
- **`flashes.jpg` shows where it flashes**, for the second of each passage in which it flashes most, and
  for only the worst passage of each Palette and slider. Red is too often. The remedy is under
  [Showing the beat](#showing-the-beat).
- **A visualizer that breaks** gets the end of its log in the report. The others are measured all the
  same, and the run ends with an error.
- **Flashing is the one that can hurt somebody.** Don't add a visualizer that misses it. The check
  finds strobes. It doesn't show that a visualizer conforms to WCAG, so nothing a user reads may
  say that.
- **`--thumbnails`** writes the visualizer's picture to `Synesthia/Resources/Thumbnails/`, at the
  moment that `Thumbnail.moments` in `scripts/visualizers/Shots.swift` says. Look at it, and pick
  another moment if it does the visualizer no justice.
- **`--compare previous`** says how far the pictures are from those of the last run that has them.
  Two runs of the same code draw the same pixels. After a change that shouldn't be seen, that proves
  it. With `--strict` a picture that only one of the two runs has counts as a difference.

Everything lands in `build/visualizers/runs/`, a folder per run and about 55 MB per visualizer.
`build/visualizers/latest` is the last one. Costs only compare on one Mac, and while it has nothing
else to do.

### Ground rules

- **At most eight options.** Nobody looks through more, and `VisualizerRegistryTests`
  holds every visualizer to it, except for Nebula, which had ten before there was a limit.
  `VizUniforms.parameterCount` slots (16) reach the shader, so a loaded plugin that
  declares more than that silently loses the extras.
- **Every option names its `slot`, and no two share one.** Both are debug
  assertions in `VisualizerDescriptor.init` and tests in `VizUniformsTests`.
  Never renumber a slot to tidy things up: tunings persist by option _id_, so
  persistence survives, but the shader reads by slot — a renumber moves a
  user's stored value onto a different constant on their next launch.
- **Scale motion by `uniforms.speed`, response by `uniforms.sensitivity`,
  and color through `cosPalette(t, u)`** or `tint`, so the shared controls
  behave consistently across visualizers.
- **Use envelopes, not raw energy, for accents** — `beat`, `trebleBeat`,
  and `flux` already decay smoothly; multiplying by them gives clean pulses.
  Use `beatHit`/`trebleHit` when you need the _event_ rather than the envelope.
- **`beat` is the beat and `kick` the bass drum.** Nearly everything wants the first. The
  second is for what means the drum itself. Nothing limits how often it comes, so it mustn't
  light up anything large.
- **Whatever is large follows the Pulse or an `Afterglow`.** Everything else in the
  uniforms is too quick for it. See [Showing the beat](#showing-the-beat).
- **Honor `reduceMotion`** for anything the host's damping can't reach. It
  softens the transient features and the clock, which covers most visualizers;
  an effect with no audio feature behind it — turbulence, a strobe — has to
  check the flag and tone itself down.
- **End fullscreen shaders with tone mapping** (`col / (1.0 + col)`) if you
  accumulate brightness additively.
- **Keep `draw` allocation-light** — it runs once per refresh, up to 120 times a
  second, on the main thread. Pipelines are made in the first step and everything else
  in the second. A texture that follows the canvas is made in `prepare` like the rest,
  and then has to follow it: use an `OffscreenTarget`, and ask it for
  `sized(width, height)` in every frame. It allocates only when the size changes.
- **Look right from the first frame, or within five seconds.** Before the Director brings a
  visualizer on, that draws for five seconds unseen, and a simulation has run up by then. When
  somebody picks it, it comes in on its first frame, and people watch it grow.
- **Move on by `dt`, and never by the difference between two `time`s.** There can be a gap
  between two frames: while the window is hidden, or while the next visualizer rests
  because the music has stopped. `time` jumps then, and `dt` never exceeds 100 ms.
- **Simulate on the GPU, not in `draw`.** Anything per-element and parallel
  belongs in a compute kernel; `GPUParticleSystem` already has the buffers, the
  ping-pong, and the dispatch. A CPU loop in `draw` spends main-thread time
  inside the frame and caps out a couple of orders of magnitude earlier. State
  with a _time constant_ but no parallelism (Bars' meter ballistics) is the
  exception that stays on the CPU.
