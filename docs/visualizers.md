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
        +draw(into target, commandBuffer, uniforms, snapshot)
    }
    class VisualizerDescriptor {
        +id: String
        +name: String
        +tagline: String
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
        +tuning(for id) VisualizerTuning
    }
    VisualizerRegistry o-- VisualizerDescriptor
    VisualizerDescriptor o-- "0..10" VisualizerOption
    VisualizerDescriptor ..> VisualizerPipelines : make() compiles
    VisualizerPipelines ..> Visualizer : prepare() creates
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
  at most eight options (Nebula has ten, and there are sixteen slots), and a factory
  closure. Descriptors for every visualizer exist all the time (they populate menus).
- **The `Visualizer` class** — the expensive _instance_ holding GPU
  pipelines, textures and buffers. Only the selected one is kept. It is built when it
  is chosen, or a few seconds before an automatic switch chooses it, and it goes away
  once the next one has faded in over it.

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
func draw(into target: FrameTarget, commandBuffer: MTLCommandBuffer,
          uniforms: VizUniforms, snapshot: AudioSnapshot)
```

encode whatever GPU work you like into `commandBuffer`, and finish with a picture in
`target`. That is the screen, or a texture while one visualizer
[fades into another](rendering.md#one-visualizer-into-another) and in the seconds before
an automatic switch, and you can't tell which.
Two can be alive at once, so keep state in the object and not in statics. The host has already
assembled `uniforms` (audio features + clock + user tuning + your option
values in `p[0…15]`) and hands you the full `snapshot` for bulk data (64-band
spectrum, 256-point waveform).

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

The uniform block also carries **per-frame state the host derives once**, so no
visualizer has to keep it itself:

| Field                   | What it is                                             |
| ----------------------- | ------------------------------------------------------ |
| `beatHit` / `trebleHit` | 1 on the frame a kick / hi-hat _landed_, 0 otherwise   |
| `beatCount`             | kicks since launch — a clock that ticks with the music |
| `frame`                 | frames since launch, for per-frame hashes              |
| `reduceMotion`          | 1 when the system setting is on (see the ground rules) |
| `intro`                 | 0 → 1 over 0.7 s at launch; 1 after a crossfade        |

`beatHit`/`trebleHit` are the ones that matter for simulations. `beat` and
`trebleBeat` are envelopes that decay smoothly, so a shader can see
"loud-ish" but never "a kick landed on _this_ frame" — and an impulse has to be
applied on exactly one frame or it either misfires or applies forever. Spotting
the rising edge needs the previous frame's value, which the host has and a GPU
kernel does not.

## How the audio maps to visuals

All five built-ins follow the same philosophy — _different registers drive
different elements_, so the picture decomposes the music rather than just
pulsing with loudness:

| Audio feature               | Nebula                             | Spectrum Tunnel                                      | Aurora                         | Bars                           | Holidays                             |
| --------------------------- | ---------------------------------- | ---------------------------------------------------- | ------------------------------ | ------------------------------ | ------------------------------------ |
| `bands[64]`                 | one band per particle (~1.4k each) | how far the wall bulges in, and how bright, by angle | ribbon glow by height          | column height + peak-hold caps | flame height by strip, string lights |
| `waveform[256]`             | the oscilloscope ring              | rings around the bore                                | ribbon displacement            | the scope's trace              | —                                    |
| `level` (RMS)               | the oscilloscope ring's fade       | scene exposure                                       | —                              | the program VU needle          | firelight, coals                     |
| `beat` (kick)               | core surges + shockwave front      | forward lurch + a wall of light up the tunnel        | scene brightness lift          | console lamp + VU backlights   | flare, a shower of sparks            |
| `trebleBeat` (hi-hat)       | comet flings from the halo         | glitter in the rock                                  | sparkle field                  | —                              | crackle, half the string lights      |
| `flux` (any onset)          | turbulence opens up                | steam, haze and exposure lift                        | shimmer                        | console lamp                   | —                                    |
| `centroid` (brightness)     | hue shift                          | hue shift                                            | hue shift                      | hue shift                      | flame temperature                    |
| sub-bands (`subBass`…`air`) | flicker, background layers, stars  | width of the bore, ridges, steam, ribs, glitter      | fog, haze, stars, rays, ripple | the bay's eight indicator LEDs | coals (`subBass`)                    |

### Spectrum Tunnel (`TunnelVisualizer` + the `tunnel…` shaders)

A flight through a cave whose rock is the music. The tunnel is a bore around a
centerline that snakes through space, so its bends really hide what is behind them.
Each angular lane of the wall reads one spectrum band (bass at the floor, treble
overhead, mirror-folded so there is no seam), and loud bands bulge the rock inward.
The bass widens the bore, the waveform rings it, the low-mids cut spiral ridges,
and every kick throws a wall of light up the tunnel at the camera.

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
- **The mesh slides along the rock in whole steps.** Moving smoothly, its vertices
  would slip over the crags and make them boil.
- **Three fences let the frame overlap.** The vertices need only the wall, and the
  light is the longest kernel, so they can be done by the time the light is. Metal's
  own hazard tracking holds back the whole pass until everything it reads is
  finished.

### Aurora (`AuroraVisualizer` + the `aurora…` shaders)

A night sky with haze and ground fog, a star field that flashes with the
percussion, and up to eight ribbons, one per register: sub-bass at the bottom of
the sky, air at the top. Each ribbon moves in its own way (lows fat and slow and
jumping on the kick, mids carrying the waveform, highs thin and fast) and is
shaded along its length by the fine spectrum inside its register.

- **A glow is split in two.** A ribbon's glow reaches every pixel, and almost all
  of it is smooth; only the crest on the curve itself is sharp. So the shader
  takes a rounded-off version of the glow, which a grid of 512 × 320 cells can
  carry, and a compute pass adds up all eight for the whole sky. What was rounded
  off is zero a short way from the curve, and a thin strip per ribbon adds it back
  at full size. The two halves come to the original glow, not to a blurred copy.
- **A ribbon follows the waveform, averaged over a few samples** (`auroraWave`).
  Less averaging turns the ribbons into a net of thin crossing lines on a busy mix,
  and more leaves little of the music in them.
- **The stars never move**, so `AuroraVisualizer.Star` places them once, on the
  CPU, and each is drawn as one point sprite. The vertex shader decides how bright:
  the air band sets the twinkle, and every hi-hat and kick lights up a different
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

- **Divergence-free turbulence**, opened up by the mids and any onset — what
  makes the cloud look alive between hits. See [rendering.md](rendering.md#drawing-techniques-used)
  for why incompressibility is the requirement rather than a nicety.
- **Comet impulses** on `trebleHit`, flung by a hashed ~30% of the halo.
- **The kick shockwave**, whose front is `(1 - beat) × 3` — derived from the
  decaying envelope rather than integrated, so it needs no state _and_ is
  literally the same wave the background's ring draws. Those two used to be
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
  palette or an option changes. A frame reads that back one texel to a pixel and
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
- **Kicks and hi-hats throw sparks** from two separate rings of four showers.
  In one ring a busy hi-hat would evict a kick whose sparks were still rising.
  Each spark's path is a closed-form function of its age, so there is no
  simulation buffer.
- **Two color controls, two jobs.** Flame color is the fire (natural, or
  red-and-green and friends); the shared Palette is the string lights, unless
  Flame color is Match Palette. The room's light is taken from the flame's
  color, so a two-tone fire lights each side of the firebox differently.
- **It never reads `u.time`.** Somebody will leave this one running all evening,
  and `hash21` runs out of float precision after a few hours of scrolling. The
  fire has its own clock, integrated from `dt × speed` and wrapped at 1024, over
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
       float ring = 0.5 + 0.5 * sin(r * u.p[kRippleCount] * 6.2832 - u.time * u.speed * 4.0);
       float energy = 2.0 * u.beat + bandAt(bands, r * 0.5);
       float3 col = cosPalette(r * 0.4, u.palette) * pow(ring, 8.0) * exp(-r);
       col *= 0.3 + energy * u.sensitivity;
       return float4(col / (1.0 + col), 1.0);        // tone mapping
   }
   ```

   `Shared.h` has what every visualizer can use: the uniforms, the palettes and the
   noise, `bandAt`, which reads the spectrum at an x from 0 to 1, and `waveAt` for the
   waveform, which is at `buffer(2)`. `fullscreenVertex` in `Shared.metal` draws the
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
   with the size of the canvas. And `draw(into:commandBuffer:uniforms:snapshot:)` encodes
   a frame. One rule there is yours to keep, because the host can't: do the CPU and compute
   work first, and take `target.pass()` as late as possible, because it blocks until Core
   Animation hands over a drawable. `AuroraVisualizer` is the shortest one to read.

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
that, so what it shows is what the app will show. All of it takes 40 to 60 seconds for one
visualizer, and just the pictures a few.

```bash
make visualizers ARGS="ripple --only sheet"          # its contact sheet, to look at
make visualizers ARGS=ripple                         # every check there is
make visualizers ARGS="ripple --only beat,small"     # beat and flashing again
make visualizers ARGS="ripple --only entry --thumbnails"
make visualizers ARGS=--help
```

- **Look at `sheet.jpg` first.** It has the same visualizer in silence, a verse, a Build, a Drop
  and a break, with Reduce Motion, in a small and in a wide window, and without the bass, the
  middle and the treble. `options.jpg` has every option at both ends and every palette.
- **Then read `report.md`.** Each number stands next to its limit: whether the picture follows the
  beat, whether it flashes, what it does with each third of the spectrum, what it costs, and
  whether it holds up at 30 and 120 frames a second, in silence and after ten minutes.
  [When one is done](plans/09-synesthia-2/visualizers.md#when-one-is-done) explains the limits.
  All five built-ins are older than those and miss some. Nebula, Spectrum Tunnel and Aurora
  still flash too much. "Not checked", above the table, is what you have to see to yourself.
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

Everything lands in `build/visualizers/runs/`, a folder per run and about 35 MB per visualizer.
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
  and color through `cosPalette(t, u.palette)`** so the shared controls
  behave consistently across visualizers.
- **Use envelopes, not raw energy, for accents** — `beat`, `trebleBeat`,
  and `flux` already decay smoothly; multiplying by them gives clean pulses.
  Use `beatHit`/`trebleHit` when you need the _event_ rather than the envelope.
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
- **Look right from the first frame, or within five seconds.** Before an automatic switch
  a visualizer draws for five seconds unseen, and a simulation has run up by then. When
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
