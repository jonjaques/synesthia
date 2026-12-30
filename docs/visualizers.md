# Visualizers

Visualizers are Synesthia's plugin system: self-contained modules that turn
the shared audio analysis into imagery. This document explains the contract,
walks through the built-in ones, and shows how to add a new one.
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
        +music: MusicTextures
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
    }
    class VisualizerSettings {
        +tuning(for descriptor) VisualizerTuning
    }
    VisualizerRegistry o-- VisualizerDescriptor
    VisualizerDescriptor o-- "0..8" VisualizerOption
    VisualizerDescriptor ..> VisualizerPipelines : make() compiles
    VisualizerPipelines ..> Visualizer : prepare() creates
    Visualizer ..> VisualizerFrame : draws
    NightDriveVisualizer --> NightRide : is driven by
    NightDriveVisualizer --> HDRFinish : ends with
    InkVisualizer --> InkHand : paints by
    MyceliumVisualizer --> MyceliumGrowth : grows by
    FireworksVisualizer --> FireworkShow : fires by
    EventHorizonVisualizer --> HorizonFlight : flies by
    CymaticsVisualizer --> SandPlate : strikes
    PulsarVisualizer --> PulsarChart : pulls its paper by
    LissajousVisualizer --> Oscilloscope : draws the figures of
    SilkVisualizer --> SilkCloth : folds and turns by
    LaserShowVisualizer --> LaserDesk : is run by
    FerrofluidVisualizer --> FerroPool : rises over
    MedusaVisualizer --> MedusaSmack : swims by
    MarblingVisualizer --> MarblingBath : is made in
    RainVisualizer --> RainNight : asks
    MurmurationVisualizer --> StarlingFlight : follows
    KaleidoVisualizer --> KaleidoScope : turns
    BarsVisualizer --> MeterBridge : shows what it measures
    CathedralVisualizer --> CathedralWalk : flies
    CathedralVisualizer --> CathedralStone : is built of
    AuroraVisualizer --> AuroraNight : hangs and folds the curtains
    HolidaysVisualizer --> HearthFire : burns by
    HolidaysVisualizer --> HearthGas : simulates in
    HolidaysVisualizer --> HearthRoom : paints
    CymaticsVisualizer --> GPUParticleSystem : simulates on
    NebulaVisualizer --> StarNursery : wanders by
    TunnelVisualizer --> RingFlight : steers by
    Visualizer <|.. NebulaVisualizer
    Visualizer <|.. TunnelVisualizer
    Visualizer <|.. AuroraVisualizer
    Visualizer <|.. BarsVisualizer
    Visualizer <|.. HolidaysVisualizer
    Visualizer <|.. NightDriveVisualizer
    Visualizer <|.. InkVisualizer
    Visualizer <|.. MyceliumVisualizer
    Visualizer <|.. FireworksVisualizer
    Visualizer <|.. EventHorizonVisualizer
    Visualizer <|.. CymaticsVisualizer
    Visualizer <|.. PulsarVisualizer
    Visualizer <|.. LissajousVisualizer
    Visualizer <|.. SilkVisualizer
    Visualizer <|.. LaserShowVisualizer
    Visualizer <|.. FerrofluidVisualizer
    Visualizer <|.. MedusaVisualizer
    Visualizer <|.. MarblingVisualizer
    Visualizer <|.. RainVisualizer
    Visualizer <|.. MurmurationVisualizer
    Visualizer <|.. CathedralVisualizer
    Visualizer <|.. KaleidoVisualizer
    Visualizer <|.. FullscreenShaderVisualizer
    VisualizerSettings ..> VisualizerDescriptor : persists per id
```

Two pieces, deliberately separated:

- **`VisualizerDescriptor`** — a cheap static _value_: identity, UI strings,
  its [colors](#colors), at most eight options (there are sixteen
  slots), and a factory closure. Descriptors for every visualizer exist all the time (the
  gallery and the menu are made of them). `energy` and `isBright` say when it is at its best: how much has to be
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
   its textures there. Whatever it has the GPU draw ahead goes into command buffers of 5 ms
   or so each. The visualizer on the canvas can't draw while one of them runs, and a slow
   GPU gets stopped by macOS in the middle of a long one.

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
spectrum and the 256 points of the waveform. `frame.music` has [what was to be heard
before this moment](#what-was-to-be-heard-before).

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
constant int kNebulaGlow = 1;   // …then u.p[kNebulaGlow]
```

```swift
VisualizerOption(id: "glow", name: "Glow",
                 range: 0.4...2.5, defaultValue: 1.0, slot: 1)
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
| `beatCount`       | Pulses since the canvas was made, for anything that does something else each time   |
| `beatStrength`    | how strong anything may be that a beat sets off, 0 while there is none to go by     |
| `beats`           | the Count: beats so far, with the way to the next one behind the point              |
| `beatPhase`       | that way alone, 0 to 1. It stays exact, and `beats` has steps of 1/1000 after hours |
| `beatInBar`       | which one of its bar this beat is, from 0                                           |
| `beatsPerBar`     | 4, or 3 in a waltz                                                                  |
| `bar`, `barPhase` | bars so far, and the way through this one                                           |
| `bpm`             | the tempo                                                                           |
| `clockConfidence` | how many of the last three Readings fit, 0.1 to 1, and 0 without a beat to go by    |

**All of it works while nobody knows the beat, too**, so a visualizer is written once and not
twice:

- Only a build with `PLAYER_INTEGRATION` listens for the beat in system audio. In the others
  the kicks that the Analyzer hears lead the Count, four of them make a bar, and
  everything in the table means the same.
- Where the app does listen but doesn't know the beat yet, as in the first seconds of a song,
  the Count runs on evenly and `beatStrength` is 0. Kicks set off the Pulse meanwhile, at
  full strength. So `beat` always has something to show, and whatever is scaled by
  `beatStrength` stays away until there is a beat it could be on.
- **`clockConfidence` is 0 in both cases, and never while there is a beat to go by.** Ask that if
  you have to know, as Night Drive does before it marks bars ahead. It is low when the clock has just begun and
  after a Reading that misses, and the Count is on the beats all the same.
- **A beat that has just been found begins with a beat.** The Count takes up to a beat and a third to get there. Until
  then a Pulse is still a kick, and `beatPhase` doesn't say how old it is, so `clockConfidence` stays at 0 for as long.
  The first frame in which it is above that is the one of a beat. When nobody knows the beat any more, it is 0 at once,
  and the next kick sets off a Pulse again.

What a shader mustn't do is work out the bar from the Count. Beat 8 needn't begin one, and a
waltz has three beats to a bar. Ask `beatInBar`, or `inBar(u, n)` for another beat than this
one.

**What the song does** is at rest where nobody knows it, all but `section`. A file has its Song Map, with
which everything here is known. Heard for the first time, a song has all of it but `toDrop`. Where the app
doesn't listen, `energy` is how loud it is, and there are no Builds, Drops or players:

| Field                                | What it is                                                                 | At rest  |
| ------------------------------------ | -------------------------------------------------------------------------- | -------- |
| `energy`                             | how much is going on, 0 to 1                                               | 0        |
| `build`                              | how far a Build has come, 0 to 1. Without a map a Drop comes at about 0.5  | 0        |
| `drop`                               | 1 on a Drop, and a third of that 1.2 s later                               | 0        |
| `sinceDrop`, `toDrop`                | beats since the last Drop, and until the next one                          | 1,000    |
| `riseHit`, `sinceRise`               | where nobody knows of Drops: 1 when the bass comes back, and seconds since | 0, 1,000 |
| `sectionPhase`                       | the way through this Section, 0 to 1                                       | 0        |
| `vocal`, `drum`, `bassLine`, `other` | how much each of them is playing, some seconds late                        | 0        |
| `listens`                            | 1 where the app listens for the beat, whether or not it has found one yet  | 0        |
| `hadRise`                            | 1 where a Rise has stood for the last Drop already                         | 0        |

**`energy` has two scales, and `listens` says which one it is.** Where the app listens, half of it is the drums, and the
first Reading comes after a little over four seconds. So a loud song begins at about a half there, and much higher where
nobody listens. Whoever tells loud from quiet needs a range for each. Six visualizers (Cathedral, Medusa, Event Horizon,
Spectrum Tunnel, Nebula and Fireworks) went by `clockConfidence` instead, but that is 0 until the beat is found, after
six seconds or so, and in music without a beat for good. Bars had one threshold for both. So a loud song began as a
quiet one.

A Drop that nobody knows of is a thousand beats away, so `exp(-u.toDrop)` is right in any case and
a shader needs no second case for it.

**To do something once on a Drop, keep the last `sinceDrop` and ask `SongMoment.isDrop`.** That it is smaller than
before isn't enough. A map can find out a moment after a Drop where in the song the music really is, and
every visualizer took that for another one.

**Where the kicks lead, `riseHit` stands for a Drop.** A shipped app has no Builds and Drops in system audio, and there the
loud part would begin without anything happening. `Rise` waits for the bass to come back after a quieter part and says so
0.1 to 0.3 s after its first kick. There are never two within ten seconds, and none while the Beat Clock runs. Make less
of it than of a Drop, because the picture isn't dark before it. In Silk it flashed as long as it was as fast.

**A Rise can have been the Drop.** In a long break the clock can lose the beat and find it again when the bass is back.
Then it looks through what it has missed and hears the Drop after the Rise, up to 16 seconds late, which is as long as
there is sound of it. Only one that is less than two beats old is worth a burst. Whoever has one for both asks
`u.isDrop(after:)`, which says no then, or everything bursts twice within a second. Whoever has none for a Rise asks
`SongMoment.isDrop`, or that Drop passes without anything. Such a Drop begins a Section as well, however late it is, and
`u.isDropOfRise(after:)` says so. Whoever has changed the scene since the Rise (`u.isSinceRise`) has that of this
Section already. A shader that draws something for `sinceDrop` and for `sinceRise` asks `u.hadRise` first.

**A Drop can come without a Build.** That happens on a first play, in a song whose bass first comes in after a while:
`build` is 0 all along, and then there is a `sinceDrop`. The picture isn't dark or drawn together then either, so ask
what your own Build has done so far, and not whether it is a Drop. Six visualizers flashed on it before anybody had
looked. And four bars are the least that a First Play takes for a Build, which then gets to 0.33 at 100 beats a minute
and to 0.24 at 160, and in a waltz at 140 to 0.21. Five visualizers flashed on that. Silk took a third of a rope for a
whole one, and 70% of a field flashed. So don't ask whether there was a Build but how far it got, and let the Drop grow
with that.

`section` counts the Sections so far, and it always counts something. With a map they are the song's
own. Without one a new one begins with a song, with a Drop and after 16 bars, and where the kicks
lead, every half minute. So
something can change with it in any case, and what it shows is right as far as anybody knows.

**The rest** is what the host keeps so that no visualizer has to:

| Field              | What it is                                                                    |
| ------------------ | ----------------------------------------------------------------------------- |
| `kick`, `kickHit`  | the bass drum itself, on the beat or not: its envelope, and 1 when one landed |
| `trebleHit`        | 1 on the frame a hi-hat landed                                                |
| `time`, `dt`       | seconds since the canvas was made and since the last frame                    |
| `frame`            | frames since the canvas was made, for per-frame hashes                        |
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
  go by it. But where the kicks lead, it stands still until the next one, for up to two seconds, so
  whatever has to keep moving [needs more than that](#several-passes-light-and-the-past).
- **Send something off.** `sinceBeat(u)`, `toBeat(u)` and `sinceBar(u)` are in seconds, so a
  ring that travels by them takes as long at any tempo. Nebula, Event Horizon, Aurora and
  Spectrum Tunnel keep the last four on the CPU instead, so theirs can take longer. One in a shader has to
  be gone by the next beat, and earlier where the kicks lead. Nobody knows when the next one
  comes there, so `beatPhase` stops at 0.95 and waits, and a ring would stand still. Multiply
  its light by `underway(u)`, which is `beatStrength` for half of the way and then fades.
- **Let areas grow and not radii.** Most of a ring that opens evenly appears at its end, about 70 ms after the beat.
  Work out the area first and take the square root.
- **Do the same on every beat.** Fireworks once opened three shells on some beats and one on others, and nobody could
  have tapped along. With two on every beat, and larger ones on the first of a bar, one can.
- **Everything else holds still.** Twinkle, noise and slow drift drown the beat. Cut them by half and look again.
- **Have the look of a Build there at 0.3.** On a First Play `build` is between 0.35 and 0.56 when the Drop comes, the
  Drop is known about 0.07 s after it lands, and a Build can go on for longer than anybody expects.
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
- Above Speed 1 the rings of Spectrum Tunnel stand further apart, and above Glow 1 more of what is close to the
  camera is dark (`near`).
- Gas in Nebula gets less of a beat's light the brighter it is already (`waves`), and Glow doesn't make the shell of
  a Drop any brighter.
- Speed counts with an exponent of 0.6 for the fire in Holidays. And each part of the flames is as bright as it was on
  average over 70 ms (`holidaysEven`), because a flame crosses the same place many times a second.
- Above 1, Sensitivity does a quarter as much in Aurora. Speed never moves its two largest folds faster, and does
  nothing at all while a storm opens.
- The rows of Night Drive's road are bright lines that go by, and above Speed 1 a beat adds less light to them.

**Two lights over the same ground on one beat are two flashes.** On a Drop, Night Drive had the light of the
beat run ahead along the road and the ripple of the Drop behind it, and then the next row went by. That was up to
33% with Speed at 3 and 27% at 1.5. Now the beat holds back while the ripple is on its way.

**By the Hits a Build has two to three beats a second**, because any stroke of a roll on the snare can be one. More
than that there never are, so what comes with them leaves no room for anything else that comes and goes. And it is
what a shipped build shows of system audio.

**A light Palette flashes where a dark one doesn't.** The same beat makes a larger difference in it, and in Mono
every light is a bright one, where Prism has blue ones between the yellow ones. A narrower ring helps, or less
light. Or a limit for how bright any color may be to the eye: `RingColors` has one for the glass of Spectrum
Tunnel, and `cathedralHeld` one for whatever goes by close to the camera of Cathedral.

**Red flashes sooner than anything else.** A sixteenth of full red is enough, where white takes a
tenth, and red is a fifth as bright. What passes in green can have 60% in red. Taking the light
away until it passes leaves nothing to look at. But only a pure red counts, one with 80% of its
light in the red, so [`MildRed.h`](../Synesthia/Visualizers/MildRed.h) takes the purity out of it:

```metal
return half4(mildRed(color, light), 1.0h);   // last, on the color that goes to the display
```

A red that leans toward yellow comes out orange and one that leans toward blue comes out pink, and
every other color stays as it is. Use it where much of the picture comes and goes in any color. A
small red light, or a red that stays, doesn't need it.

- **After it no pixel is a pure red**, so no Palette, no cover and no slider can make it flash in red.
  Nothing may add light after it or tone it once more, but for the dither, which always comes last. And it
  counts on colors as the display takes them, not on linear light.
- **Flames over dark brick count**, although they are orange themselves: they go from black to red and back. So
  Holidays gives everything in its firebox some green before the film curve.
- **A picture whose reds should stay can have less of it.** `mildRed` takes a `strictness` for that, and `HDRFinish` a
  `mildness`. Holidays has 0.45, so its stockings and bulbs stay red. Below 1 it promises nothing and has to be measured.
- **A second time changes nothing**, so a picture can be made in two steps with `mildRed` in both. Mixing its
  result with the old color doesn't have that, and draws an edge around whatever is added.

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
  choice stays stored. The App Store build asks no Player for anything, so it only offers the
  Palette while a file with a cover is open, or if it is the one that was picked.
- **`CoverColors` finds the four colors**: the ones that cover much of the picture and are strong,
  far enough from one another, with the dark ones lifted until they show on black. They are in
  an order in which the gradient takes the shortest way around. A cover in black and white makes a gray
  palette. When the song changes, one set turns into the next within 0.8 s.
- **On the CPU it is `u.paletteWave.color(t)`.** To find out whether something baked is stale,
  compare `u.paletteWave` and not `u.palette`, which stays the same from one cover to the next.

### What was to be heard before

`frame.music` keeps the last 32 beats, for a picture that shows more than this moment.
`FrameComposer.advance` moves it on once a frame, whichever visualizer is on the canvas. So one that comes
in finds the music from before it came.

| Texture              | What is in it                                                    | Read it with                 |
| -------------------- | ---------------------------------------------------------------- | ---------------------------- |
| `frame.music.past`   | the 64 bands, a row for every sixteenth of a beat, 32 beats back | `bandAgo(past, now, x, ago)` |
| `frame.music.wave`   | the newest 1,024 samples, four times as fine as `frame.snapshot` | `sampleAt(wave, x)`          |
| `frame.music.stereo` | the newest 4,096 samples of the left and the right channel       | `stereoAgo(stereo, samples)` |

On the CPU the two channels are `frame.snapshot.stereo`. Bind the textures with `setVertexTexture` or
`setFragmentTexture`, wherever you like. `now` is `frame.music.now`, a
float that you hand over yourself. `ago` is in beats, and between two rows it is smooth.

- **A row is written once and stays as it is.** So a shape made of one keeps it for as long as it is in
  the picture. If the shape belongs to a moment, as a ring that grows does, keep `frame.music.beats` from
  then. What that is less than now is its `ago`. If it stands still and the sound runs through it, `ago` is
  its distance over a speed. That is how the hills of Night Drive work.
- **Most music has nearly the same on both sides.** Left against right is a diagonal line then, and a sound with
  one channel is nothing else. Lissajous looks for the two strongest notes instead (`Intervals`), and has one of them
  move the light sideways and the other up and down.
- **It is a sixteenth of a beat behind `bands`**, which is 30 ms at 120 beats a minute. Take `bandAt` for
  what has to answer at once.
- **A hi-hat is only a row or two long.** If your samples are further apart than that, it falls through
  between them. Take the loudest of a few rows, as `nightHeight` does.
- **The rows are from before Sensitivity.** `heard(u, band)` puts it in, and lifts what is quiet without
  making what is loud any louder. Don't multiply by `u.sensitivity`: at 3 every loud note is a flash then.
  An `Afterglow` doesn't reach the rows either, so nothing large may light up by the newest ones.
- **It goes on while the Count waits.** Where only the Hits lead, `u.beats` stops short of a beat until the
  next Hit, for up to two seconds. The past has beats of its own that go on at the tempo. So don't subtract
  `u.beats` from anything in it.
- **There are never holes in it.** Rows that no frame fell on lie between their neighbors. When the window was
  hidden for more than a beat, the music goes on right behind what was heard last.

## How the audio maps to visuals

In all of them different registers drive different things, so the picture takes the music apart and doesn't just
pulse with its loudness. What drives most of them is less this moment than the last beats and the song. The sections
below say what each takes from where. Whatever is large in a picture goes by the Pulse or follows an
[`Afterglow`](#showing-the-beat).

### Spectrum Tunnel (`TunnelVisualizer` + `RingFlight` + the `tunnel…` shaders)

The app's icon, alive and without an end: a flight through rings of thick glass that stand one behind the other in
the dark, each turned a little against the one in front. In front they are magenta, then violet, blue and mint, as in
the icon, and in the middle is a dark opening with the farthest rings around it. Another Section has another shape
and other colors.

1. **`tunnelOutlines`** works out the outline of every ring at 256 places: how far out it is, how wide, and how
   bright the sound of this moment makes it there. `tunnelCircles` then finds the two circles between which each ring
   lies.
2. **One pass follows the ray of every pixel** from ring to ring. A ring is an outline in a plane with a
   cross-section, s⁴ + h⁴ = 1, flat in the middle and round at the edges. The ray bends going into the glass and
   coming out of it, red a little less than blue, takes on the color of the glass, and goes on from there to the next
   ring that it meets. What the glass mirrors are lamps that nobody sees otherwise.
3. **`HDRFinish`** makes it glow and brings it to the canvas.

- **The rings are the song.** One sets out from the far end with every beat and keeps three numbers, the loudest
  bass, middle and treble of that beat. Bass pushes its corners out and makes the whole ring up to half as thick
  again, the middle bows its sides, and treble leaves rays of light in it. So a loud kick is a fat ring that comes
  up the tunnel. It goes past 26 beats after it set out, 52 with Speed below 0.75, and 104 below 0.38. `frame.music`
  only knows the last 32, which is why the rings keep the numbers themselves.
- **What plays now lights them.** Bass lights the corners, the middle the sides, and every ray across the glass has
  a band of the treble. That runs into the depth, an eighth of a beat later in each ring.
- **Every beat gives the camera a push and sends off a light** that jumps from ring to ring into the depth, 28 of them
  in a second. So the whole tunnel never lights up at once. `RingFlight` drives with `NightRide.way` and
  `NightRide.roll`, as Night Drive does, and with the clock exactly one ring goes past in a beat. When the clock finds
  the beat, the camera makes for the nearest ring and takes a few seconds to get there. If the ring is behind it, it
  goes slowly until the beat is there. It used to go on to the next one, up to a whole ring too far. That made four
  rings in a second right after the bass came back, and more than half of a field flashed in the house. With the nearest
  ring within half a second it was still a third of one in the waltz, whose 140 beats a minute are more than two rings
  in a second as it is.
- **The ring that goes past on the first of a bar is a third thicker and paler.** Which one that is follows from the
  beat that it will arrive on, and is asked again in every frame. The clock can find the bars, or others, while a ring
  is on its way, and then the look moves over to the right ones within half a second. As long as it was decided when a
  ring set out, the first quarter of a minute of a song had them on a wrong beat. By the Hits nobody knows the bars, and
  there it is every fourth ring.
- **Quiet and loud are two pictures.** `full` follows the energy over a second or so, on the scale that `listens`
  names. A quiet passage has thin rims,
  far apart, on black. A loud one has thick glass, closer together, full of light. The first frame has all of that
  already, so whoever comes in during a loud song doesn't see a quiet picture first.
- **The camera looks around.** It turns its head by up to a twelfth of the picture in every direction, back and forth
  about once a minute, and the end of the tunnel winds away on top of that. Before that the opening was in the middle
  for a whole song.
- **While nothing plays** the glass glows by itself and a slow light wanders into the depth, a new one every seven
  seconds. A quiet passage doesn't get that light. Thin rims on black are fine between two loud passages, but on a Mac
  that waits for music the canvas was just black.
- **A Build twists the tunnel** up to 2.2 times as far, pulls the rings together to half their distance and makes
  them smaller in the depth, until one looks into a drill. It also fills the tunnel with thick glass, however quiet
  the song is meanwhile. If a Song Map says when the Drop comes, a star comes nearer in the opening in the second half
  of the Build and floods it at the end. Without a map the Build doesn't get that far, and the opening stays black.
- **On a Drop** a whole bar of rings rushes past within half a second, and light comes up in all of the glass at once,
  in three tenths of a second. The canvas is then more than twice as bright as right before. Next to a loud passage it
  is 1.5 to 1.8 times as bright in house and drum and bass, and 1.15 times in the waltz. After half a second the rings
  stand further apart than they do in the verse, they come together again over the next few beats, and after a Build the
  tunnel is twisted the other way. Without one it stays as it is, because a third of a field flashed when it turned
  there from the usual Twist. Where only the Hits lead, the bass that comes back (`riseHit`) stands in for the Drop with
  a smaller light, and four rings rush past.
- **A Section changes the outline**: triangle, square, star, hexagon. The change starts in front and runs into the
  depth, 18 rings in a second. If the next Section comes during that, it waits. Three ways through the colors take
  turns with them: from magenta to mint as in the icon, from indigo over red to gold, and from blue over pink to ice.

What the next person mustn't undo:

- **The sound bends a ring as a whole.** At first each place around it had a band of its own that pushed the outline
  in or out. On the ring in front, which is the largest, every loud band was a dent, and the glass looked broken
  instead of loud.
- **Treble is light and no relief.** As flutes in the glass it made a corrugated hose of the tunnel, and what one saw
  through them fell apart. That only showed after twelve seconds, because it takes a ring so long to come up the
  tunnel. **Look at this visualizer 20 seconds into a song or later.** In the checks the music begins with the
  picture, 5 seconds before what they measure, so they mostly see rings that have kept no sound. In the app the first
  rings know the last 32 beats.
- **The far end is small, bright and where the eye rests, so its color has to be a clean one.** The third way through the
  colors once ended in salmon and cream, and many small bent tubes in those look like tissue. A pale stop next to a
  saturated one of another hue goes through gray, so there is a violet between the pink and the ice.
- **What rushes past on a Drop is a smear** that reaches from each ring to the next, with streaks where the rays
  are. As sharp rings they were rims that crossed the same places fifteen times a second, and in Mono nine tenths of
  a 10° field flashed. The smear is as long as a ring moves in the picture, outward or aside, whichever is more. As
  long as it only reached outward, the depth of a tunnel with Bend at 2 flickered over half of a field. The rings
  also have to be apart and at rest by the end of the smear, or they cross the same places once more. When it was
  over after 0.45 s and not 0.6, circles were at 33% after a Build of only four bars.
- **The Drop only gets brighter, never darker.** Its flashing used to be kept down by dimming all of the glass, so
  the canvas went dark when the bass came back. What holds it down now is that everything else gives way: while
  `blaze` lasts, the beats have less light, what the sound lights is held back, the first of a bar is no paler than
  the others, Glow and Pulse above 1 don't count, and light colors get less of the light (`room`). By the Hits the
  next beats also push less, and with Sensitivity above 1 there is less light in the first place, because the glass is
  bright before the bass comes back. In Mono 30% of a field flashed there. **That needs ten seconds of the song before
  it**, so a check that begins five seconds earlier can miss it.
- **Its light takes 0.3 s to come up, and the others go down in the same 0.3 s** (`come`). In one frame it was a flash
  to macOS's detector, with 50 to 70 of the 100 that it counts to. If the others went down first, there were a few
  dark frames before the light. In 0.2 s, with glass that got thick in 0.1 s, it passed at both ends of every slider and
  in the middle, and was a 15 in the waltz with Speed at 0.4. Which rings are where when a Drop comes depends on Speed,
  so a Drop that only just passes somewhere fails somewhere else.
- **Only what a Build has wound up springs to the other hand**, and not every way there is a good one. With Twist below
  0.6 that is through no twist at all, and otherwise through half of the way from corner to corner. As long as it always
  went through the half, each edge turned past the same places several times on a Drop. With Twist between 0.1 and 0.4
  that was 40% of a 10° field, and at 0 and at 3 nothing. Through no twist all rings stand alike for a moment, and with
  circles that was 45%.
- **A Drop doesn't come out of the dark.** Two beats of darkness before it made the light look twice as strong, but
  down and then up is a flash to macOS as well, 75 to 95 of 100 in the waltz with its map. For the same reason a Build
  fills the tunnel (`0.8 * wound` in `full`): a quiet one was thin rims on black up to the last frame. With Sensitivity
  below 1 the sound leaves the glass dark, so there a Build lights the glass itself and the Drop has less light
  (`dampened`).
- **The opening is black or has a star in it.** A light that faded in at its full size looked like a ball stuck in the
  tunnel, and a gray haze around a point at the edge looked like an eyeball. So the star only shows in the last half
  of a Build with a map, begins as a point and gets larger, its glow comes last (`w * w`), and it is gone in the first
  frame of the Drop. It stands in the middle of what one can see of the opening. Where the last ring is it was often
  half hidden, and it jumped with every beat.
- **A circle is only an Option.** Nobody sees how far circles are twisted, so a Build in that Section had no drill. It
  has one side that is thicker for that reason.
- **What is close is out of focus and dark.** A ring in front of the camera covers most of the picture and is gone
  half a beat later, with a gap behind it, and as bright as the others it flashed. With Speed above 1 the rings are
  further apart, and with Glow or Sensitivity above 1 they are brighter, so what counts as close reaches further then
  (`near`). It has to be the same distance in a wide window. When a ring there stayed bright for longer, to fill the
  sides, 41% of a field flashed at 2560 × 720. **Measure this one wide as well.**
- **Glass that is out of focus doesn't bend anything** (`vague`). It veils what is behind it. When it still did, a sharp
  line ran through the soft ring, where the inside begins to mirror.
- **The tunnel stays in one piece.** What is far away can wind aside only as far as the opening of the eighth ring
  reaches (`Bend.at`). Without that limit Bend at 2 left the last rings hanging beside the tunnel like crumbs.
- **Of what Pulse adds above 1, the rings in front give most back** (`room`), because they are large and would flash. In
  the depth it adds a crest that runs ahead of the light. When all rings gave it back, nobody could tell 2 from 1.
- **By the Hits a roll on the snare gets less light and less push** (`share`). With all of it a Build flashed.
- **What the glass mirrors is tinted** with the color of its ring, and the tint is held to 0.45 in luminance. White
  edges look more like glass in a still picture. But they were the brightest thing in it and flashed wherever they
  went by.
- **Light Palettes have less light in front.** `RingColors` lets a color have a luminance of 0.14 in the nearest ring
  and 0.8 in the last, because white glass has five to fifteen times the light of blue. With 0.17 in front, and more
  halfway, the Build of the drum and bass flashed over 36% of a field in Ember by the Hits. A Palette gives the hue
  and only half of how bright it is, or its dark places would be holes. Ember, Ocean and Violet have ways of their own
  (`ways`) that keep to the part of the Palette with its name. Otherwise Ember was gray and Violet had an orange end.
- **The colors of the rings never jump** (`RingColors.follow`). All others go to the brightest place of their Palette.
  While one cover fades into the next, another place can become the brightest, and then the whole tunnel went from
  violet to orange in a single frame.
- **Anti-aliasing goes by the footprint of the ray**, not by derivatives, which are wrong wherever a neighbor's ray
  took another way. Every ring that bends a ray makes it wider, by how much the glass turns within the pixel, and what
  a wide ray finds gets softer. A pixel that is only half covered loses its ray instead of bending it half as far,
  because that found things that aren't there, and every rim had a dotted line around it. Where the glass begins to
  mirror everything the light fades out on both sides (`leaves`), or there was a bright line as thin as a hair. And where
  a bent ray meets nothing, it finds a dim version of the glass that it came through (`haze`), or the gap between two
  rings was a hard dark spot in clean glass.
- **The outline is a formula, and so is its slope.** Taken from the neighboring places in the table, the slope jumped
  from one to the next and gave the rims teeth. The sound has a soft limit in it, because with Ripple at 2 and
  Sensitivity at 3 the glass would fold over in the corners.
- **The outline is a table and not a texture**, because the hardware blends two texels in 256 steps, and with sides
  this long that shows. The rays come from the angle, in the fragment shader. There are 60 of them, because they have
  to go into the corners of every shape.
- **What made it affordable.** Only the first two rings that a ray meets bend it and mirror anything. Behind them it
  goes straight on through the color of the rest, and nobody can tell. `tunnelCircles` keeps a ray from looking up
  outlines that it doesn't touch. It has two circles more for rays that have been bent, because what those find is much
  softer, and was cut off along the narrow ones. A `TunnelPoint` has 16 bytes because reading two of them for every ring
  was a sixth of all the time. Looking for the next ring in a loop of its own made it slower.
- **Rings are stripes**, and so are the rays. Nothing measures that. They all move one way, and more than five pairs
  stand next to each other over a fifth to a third of a loud passage.
- **With Reduce Motion** the camera glides, a ring goes past every other beat, only every other beat sends off a
  light, the Build winds half as far, and a Drop only has its light.
- **It can run all night.** The road is a `Double`, and shaders only ever get distances from the camera.
- **What it costs:** 2.1 ms at 2880 × 1800, where Night Drive takes 1.3, and 5.5 ms at 5120 × 2880. It takes 94 MB, the
  canvas included. For the half second in which rings rush past, the GPU needs about a quarter more.

It has six Options. **Twist** is how far each ring is turned against the next, up to nearly half of a side, where it
would begin to look like less. **Bend** is how far the tunnel winds and the camera looks around, **Ripple** how far the
sound bends the rings, **Pulse** the light of the beats and **Glow** how bright the glass is by itself. **Shape** keeps
one outline for all Sections, and only there is the circle. Speed changes how far apart the rings are rather than how
many go past, so there is never more than one in a beat, and below 0.75 it is one every other beat. In a window wider
than 16:10 the tunnel is nearly as much wider, up to twice as wide at 32:9, and the camera looks around less. A dim
ring frames both sides there most of the time. For about a beat, between two of them, up to a third of the width can be
black.

### Aurora (`AuroraVisualizer` + `AuroraNight` + the `aurora…` shaders)

A winter night at a lake: mountains in the snow, a row of firs, stars and the Milky Way, and up to eight curtains of
light over all of it, with folds that wander and thousands of rays. The land has no light of its own and is as bright as
what hangs above it.

The curtains are lines on a **map of the sky as seen from above**. 1 on it is as far away as their lower edges are high
up. [`AuroraNight`](../Synesthia/Visualizers/AuroraNight.swift) hangs them there and folds that map, and what one sees
is worked out from it:

1. **`auroraCurtains`** puts 8,192 points along each line, and says how much light there is at each of them and how high
   it reaches.
2. **`auroraSpots`** makes a spot of light of every point, longer or shorter as the points are apart, or one of up to
   eight points where those lie close together. The spots are added up in a second map of 6,144 × 1,024, which goes
   around the point where all rays seem to meet. An angle is a column in it, and the distance a row, as its logarithm.
   So every ray is a column, and straight up.
3. **`auroraRise`** goes once through each column, from far to near, and lets the light rise from the lower edges. It
   takes along four kinds of light that last longer the higher up they belong: the pink of the edge, the green above it,
   the rays and their red ends. Those get their colors only when somebody looks at them. Each step reads 16 rows at
   once, because a row at a time is mostly waiting for the texture.
4. **`auroraSoften`** keeps a small copy of that map a moment behind, and **`auroraGather`** adds it up: how much light
   comes from everywhere, and how much more from the right, from above and from ahead. That is all that the snow needs
   to know.
5. **One pass** draws the picture. A pixel of the sky looks up one place in the map, and the lake five in the small one,
   where the light is that it mirrors.
6. **`HDRFinish`** makes it glow and brings it to the canvas.

- **There can be any number of rays**, because none of them costs a pixel anything. To march through curtains of light,
  as this is usually done, takes 50 steps or more for each pixel, and the rays are as fine as the steps are short.
- **Spots and not strips**, because a curtain turns back on itself all the time, and there the pieces of a strip lie on
  one another. Whichever was drawn last won, so rays that one saw edge-on flickered, and a curtain right overhead became
  a flat triangle. Spots add up in any order. None is thinner than a pixel of the canvas, or a ray would be a string of
  beads. `aStormDoesNotFlicker` draws a storm at moments that are an eighth of a millisecond apart.
- **It gets dark around the point where all rays meet.** Whatever hangs there is seen from right below and has no height
  to show.
- **A curtain can't cross itself.** Each of six folds pushes the whole map sideways, by as much as something says that
  doesn't change along the push. That moves no two places onto each other, so folding makes no crossings, however many
  folds there are. `noCurtainCrossesItself` asks the GPU. The two largest folds push the first curtain, which is the
  brightest, only two thirds as far as the others (`loose`). Pushed all the way it hung to one side for a minute, and
  the rest of the sky was empty.
- **The sky stays dark, and one curtain is the one to look at.** The others are thinner, dimmer or softer, and what is
  far up is a dim red veil and not a beam. When all of them had long rays the picture was a fan of searchlights.
- **Each third of the spectrum has something of its own.** The bass sways the two largest folds and brightens the lower
  edge. The middle is how high and how bright the rays are, each part of a curtain by a band of its own. The treble is
  in the finest rays. Each place shows that of a moment up to two beats ago, so a hi-hat runs along the curtain. What is
  quiet in the middle and the treble counts for more than its share, because at first nobody could see it in the house
  song. Both are a mean over some of the last beat, because a ray that comes and goes with every hi-hat flashes.
- **A beat runs along the curtains.** It sets out at one end and is at the other within half a second, by turns, and on
  the first of a bar it goes from the middle to both. Each next curtain gets it 5 ms later, and the lake a tenth of a
  second after the sky. So the sky never lights up as a whole. The light makes half of its way in the first 70 ms. When
  it set out more slowly, the picture changed most 78 to 154 ms after the beat. All Hits are equally strong, so where
  only they lead, the light goes by the Energy as well, and in a roll each of them gets half.
- **Before a Drop they draw together into one quiet arc** low over the horizon. Nearly nothing moves in it, the beats
  get dimmer, and the stars come out. On a first play, where `build` stops at about a half, it is three quarters of that.
- **A Drop is a storm.** At once a light breaks out in the middle of the arc and runs over it to both sides (`flare`).
  It gets to every ray by itself: the lower edge lights up first, and the ray shoots up behind it, red far up. As one
  straight front it was a trapezoid. Most of it is gone after a second, and by then the curtains run over the whole sky,
  and the camera looks up, until the point where all rays meet is in the picture. It turns with the arc and not ahead of
  it, or the arc goes down behind the mountains and the Drop is darker than the Build. Two bars later the storm begins
  to go. There are two, each also the other way around, and they take turns. By the Hits, where the bass comes back
  (`u.riseHit`) is six tenths of one.
- **A storm takes two seconds to open, and that is what doesn't flash.** An edge or a ray that sweeps over a place is a
  flash there, and the beats have little to do with it. Whatever goes with a storm has a spring or a delay of its own,
  and nothing jumps with `sinceDrop`. A curtain gets its light when it is nearly where it belongs, because one that
  sweeps over the others at full strength flashes most. While they are flung through the sky the rays run into one
  another (`blur`). The light of the Drop has to be on its way out by then: when it stayed for two seconds, single
  storms flashed on 31% of a 10° field. How much it is depends on where every fold is at that moment, so a single Drop
  says little. In 112 of them, with both storms both ways (`AuroraNight.kind`), with a clock, a map and by the Hits, in
  two sizes, in Own and in Mono, the worst had 16% and the mean was 4%.
- **Two sliders do less than elsewhere.** Above 1, Sensitivity lifts what is quiet a quarter as much, or the waltz
  flashes at 36% at Sensitivity 3 in Mono. Speed counts with an exponent of 0.7, not at all while a storm opens, and
  never makes the two largest folds faster. Those move whole curtains, and at Speed 3 that alone was 41%.
- **How much is going on is how many there are**, from two dim curtains with short rays up to six in a loud part and
  eight in a storm. In silence the first one still hangs there and wanders.
- **Another Section is another place**, and one gets there through mist. `AuroraNight.places` has four, with other
  mountains, another shore, ice or water, and other firs. On the way banks of mist rise from the far shore until they
  hide the mountains, the firs and the snow in the corners slide out to both sides, and when all of that is gone one
  land takes the place of the other. That takes 3.6 seconds. The first version let one land fade into the next, and for
  a second there were two mountain ranges and two rows of firs on top of each other. The mist is lit by the sky above
  it, so all one sees of the change is that the mountains are other ones afterward. The curtains hang in another way
  then as well, and the four arrangements are about as bright as each other.
- **A storm keeps one where one is.** A Section that begins with a Drop gets its place when most of the storm has
  passed, on the first beat of a bar. On a first play the Drop is heard a few hundredths of a second after its Section,
  and by the Hits a Section can come seconds after the bass is back. Mist that has just begun to rise draws back then
  (`turnsBack`), and if the mountains are gone already it lifts at twice the pace.
- **The land is drawn once**, by the first two kernels in [`AuroraLand.metal`](../Synesthia/Visualizers/AuroraLand.metal):
  which way it faces, how much light it gives back, and how much air is before it. Whether a tree is there goes by where
  it stands and not by the pixel, or the far woods end in flat dashes. `prepare` draws all four places, the firs and the
  Milky Way, in strips of some 5 ms, so that whoever is on the canvas gets a turn in between. When the first frame drew the one
  that it needed, that was a frame of 45 ms.
- **The snow gets used to the light.** The brighter the sky, the smaller the share of it that the land shows, as an eye
  would have it, and most of it comes from where the sky is bright. Without that the land was a flat, chalky green in a
  storm.
- **The land and the lake say themselves how much detail they want**, by how far apart their samples are. Left to the
  GPU, the mirrored mountains had steps in them, and at the upper edge of the land's picture, where the pixel next to
  the last one asks nothing, there was a dark line across the sky.
- **The Milky Way is made of stars**, tens of thousands of them, over a faint glow and with a dark lane through it. As a
  cloud it looked like dirty smoke. Behind a bright curtain one doesn't see it.
- **The colors of the four kinds of light come from the Palette, and the night stays a night.** `AuroraNight.paint` has
  a place in each Palette for each of them and lifts a dark color, because that was no light at all. All of them are
  about as bright, except the blue ones. Those stay darker, because blue has little brightness of its own, and there
  would be far too much of it. The visualizer's own ones are those of the real thing.
- **What wanders goes ahead on a beat and slows down after it.** Between two Hits it goes on at the tempo. All of it is
  an odometer that starts over after 4,096, where nobody sees it. Each thing that wanders needs one of its own: a part
  of another one's jumps whenever that one begins a new whole. The waves on the lake are a noise that closes after 256
  cells, and the clock that moves them starts over after 5,120 seconds, when each of its three speeds has gone around a
  whole number of times.
- **With Reduce Motion** the storm comes slowly and is a small one, and the rays don't meet in the picture. The folds
  don't sway, and every other beat runs along the curtains.
- **It costs** 2.0 ms at 2880 × 1800 on an M6, right after a Drop, and 4.2 ms at 5120 × 2880. It has 201 MB, and with the canvas 244 of the 250 that the tool
  allows. A third are the four lands and a quarter is the map.

**Curtains** is how many there are in a storm, and fewer in proportion when less is going on. **Height** is how far
their rays reach, and **Stars** how bright the stars and the Milky Way are.

### Nebula (`NebulaVisualizer` + `StarNursery` + the `nebula…` shaders)

A cloud of gas and dust in deep space, as the great telescopes show them, lit from inside by four young stars.
The nearest edges of the dust glow, everything behind them is dark, and the gas around the brightest star is
hot. There are six parts of the cloud: three pillars, cliffs, a bowl, a veil, a ring and a curtain. The app
begins with any of them, and tests and `make visualizers` with the pillars. `NEBULA_PART=3 make visualizers
ARGS=nebula` begins with the veil, and so on from 0 to 5.

It really is a volume that a camera wanders through, slowly enough that only the parallax gives it away.
[`StarNursery`](../Synesthia/Visualizers/StarNursery.swift) is the half on the CPU: which part is there, where
the camera is, how far the light of the last four beats has got, and what a Drop has blown clear.

1. **A part is made** by two kernels, once. `nebulaShape` says for 384 × 224 × 96 places where dust is, and
   `nebulaLight` how much gas there is, how much of the first star's light gets there and how far the nearest
   dust is. Far out everything has a little light, for wide windows. The volume is shaped like what the camera
   sees, so a voxel twice as far away is twice as large. There are two of them. The other one is what comes
   next, and it is made two slices per frame, in a second and a half.
2. **`nebulaGas`** adds up the light of the gas on a grid of 288 × 180 × 40 that is shaped like the view too,
   from the front to the back. Gas is soft, so that is enough, and it is new in every frame.
3. **`nebulaMarch`** looks for the dust, for one pixel in four of a picture with at most 900 lines. It goes as
   far as it can without missing any, and where it has gone into some it goes back to where that begins. So
   the edges are as sharp as the finest noise, and they are in the same place in every frame. The noise has
   smaller copies of itself, because what is finer than a pixel would be loose dots.
4. **`nebulaResolve`** puts that together with the frames before, each looked for where the camera was then
   and where the dust was before it fell in. How far away the dust is counts as much as there is of it.
   Without that, stars and gas shone through halfway along every edge.
5. **`nebulaColor`** gives the dust its color and puts it into the gas, with fine threads that the grid has no
   room for, and it draws the shell that a Drop sends out.
6. **`nebulaShow`** makes it as large as the canvas, 7,000 stars come on top, and then `HDRFinish`.

The beat and the bands are only in the gas, the colors and the stars. What the last frames are put together
from has none of it, so nothing the music does is smeared.

- **On every beat the gas around the star glows up**, within three frames, and light sets out from there. It
  runs through the cloud and gets weaker, and the edges of the dust flare up one after the other as it comes
  by. That is where one looks, so it is strongest there. The first beat of a bar is a little stronger. Faster
  songs get less light per beat.
- **Bass** is how deep the gas around the star glows. **The middle** comes in eight parts, which take turns
  around the star, and the edges of the dust and the gas follow the one that they are in. **Treble** has the
  stars: each has a band of its own, and so do the three smaller stars in the cloud. The gas around those
  follows it slowly.
- **A Build is gravity.** Everything falls toward the place where the next part has its star and is wound up
  on the way (`nebulaSource`). A dark lump gathers there, and red light comes out of the cracks in it. Around
  it everything gets darker, the stars go out one after the other, and the camera leans in. With a Song Map
  half of all that is left for the last 14 beats (`late`): then the old star goes out, and the lump gets white
  hot inside. On a first play nobody knows how long a Build takes, so there most of it comes early.
- **A Drop is a star that is born there.** The lump goes up in smoke in its light, a torn shell runs out from it, and
  with that goes the front of the new part, which takes the place of the old one. That stays dark until the front is
  there. The star blows a cavity, which stays for the whole Section. If no Build came before the Drop, the old part is
  still bright, so the star has 0.7 of its light. With all of it a third of a 10° field flashed in the veil.
- **Where only the Hits lead there is no Drop.** There [`Rise`](../Synesthia/Visualizers/Rise.swift) hears the
  bass come back, and that brings a star too, with 0.7 of the light. Nothing falls together before it. Where nobody
  listens, whatever is quieter than what came before is darker instead.
- **Another Section** is another part as well, but that comes without light, over four seconds: its hills grow
  from their crests, and the old ones thin out. It waits while a Build is on, when a Song Map says that a Drop
  is less than nine seconds away, and by the Hits in a quiet stretch for up to half a minute. The Drop takes
  it along then. If a Section begins within four seconds after one, both are one change.
- **With Reduce Motion** the first beat of a bar sends light and every other one after it, never two in a row.
  The camera goes at an even pace and doesn't lean in. The front of a Drop takes six seconds, and no shell of
  light runs ahead of it.
- **In silence** the gas breathes and the stars twinkle a little.
- **`Own` is real**: sulfur at the edges, hydrogen in most of it, oxygen close to the stars, as the telescopes
  map them, and mixed differently in each of the six parts. In the other Palettes the three gases have places
  that are picked by hand (`kNebulaPlaces`), and `nebulaTone` makes every color as bright as it has to be. The
  stars get a hint of them.

What it took, and what somebody who changes it should not undo:

- **Nothing draws lots.** An earlier version let every pixel choose which part it saw at a front, and moved
  the first step of each ray a little. That was a screen door over the picture for a second after every Drop.
  Now everybody finds the same edge.
- **Dust has to gather behind a front.** When it only stopped there, one looked at the face of a block that
  had been cut out of the next part, with the light of its star on it. Now it is thin at the front and gets as
  dense as it is over a whole unit (`fresh`), the densest places first.
- **`nebulaResolve` holds the last frames to what is seen now.** Where they are too far from it, all four
  pixels change and not only the one whose turn it is. `nebulaNews` says where something is new or gone,
  around a front and in a cavity that still grows, and there the last frames count for nothing. When they
  still counted for half, the first frames of a Drop had a screen of dots and stairs over them.
- **The near side of a hill is its dark side.** The first cliffs were a black third of the picture. Another
  star in front of them didn't help, because its light got stuck in the dust as well. Now the hill leans back
  and shows us its face, with every fold on it (`max(2.4 - q.z, 0.0)`).
- **What falls together keeps a size.** `kNebulaDepth` is 2.6, so the middle comes 3.6 times as close, and
  about five times where it is rough. When it had no limit, the end of a Build was a cone with rays around it,
  like a zoom in a video.
- **Detail that is pressed together is too small for the march.** One ray steps across it and the next one
  doesn't, and that was a lump made of pixels, which broke into plus signs on the Drop. So the noise gets
  coarser with it (`closer`), the lump swallows the rest, and its light goes by where the ray passes the
  middle and not by how rough the dust is there.
- **The stars around the first one belong to their part and not to their place in the buffer.** When a part
  has arrived, it is drawn as the other one, and 44 stars changed places at once.
- **What has fallen together stays there until the front has passed over it.** If it is let go at once, the
  gas near the place comes back out of a single point, and there is no last picture of it to go by.
- **Gas never follows a band as it is.** When the gas around the small stars did, a hi-hat made 47% of a small
  window flash in the bowl.
- **Light that only travels isn't a beat.** What gets brighter in one place gets darker in another, and with
  that alone the beat share in the bowl was 0.2. So all of it has to swell first (`waveFlash`).
- **Whoever changes the light measures all six parts.** `make visualizers` begins with the pillars, and it was
  content with both of these mistakes, and with cliffs that were a fifth brighter ten minutes later than at
  the start. `--draft --only beat,small,bands,long,sliders` with every `NEBULA_PART` finds them, all but what
  macOS's detector says: the flare at little Density passed in the pillars and failed in the veil.
- **Bright gas is large, so whatever is added to it gets weaker with it** (`waves`, and `much` in
  `nebulaColor`). The edges of the dust are thin, so the beat may be nearly three times as strong there. In a
  Build and on edges that are still coming it is much less (`still`), or 20 to 22% of a small window flashes
  in the ring and in the bowl. More Glow doesn't make it stronger either, or that is 25%. The shell of a Drop
  doesn't get brighter with Glow, or at 2.5 it flashes on 23% of the picture in Mono. With little Density it
  is fainter, and so is the flare of the new star, or macOS's detector says 15 to 30 of 100. And the shell is
  no brighter than what comes behind it: at one and a half times the light, the picture dipped once it was
  gone, and the detector counted that when the veil gave way to the ring in Ocean.
- **Before a Drop the picture is dark, and there the detector minds what it lets pass elsewhere.** After a
  Build with a Song Map it said up to 87 of 100 in Ocean. The shell was still bright where it left the
  picture, so its light came and went within a third of a second. Now it gets weaker on the way
  (`frame.shock`), the old part comes back from the dark so slowly that the front is there first (`dark`), and
  the beats right after a Drop have less light.
- **Noise is what the march takes its time for**, and fine noise most of all, because every look is somewhere
  else in memory. A second look at a finer one was half of the march in the ring and in the bowl, and hardly
  anybody saw it. So there is one, only where `edge` is over 0.42, and the uneven part of a front, of a cavity
  and of the lump is looked up only close to them. A ray also ends when it has a tenth of its light left, or
  after 24 steps. Then it sees what is behind the dust that it skims along. With 60 steps there are more
  crumbs in front of the gas and no better picture.
- **Edges that are dim keep some green and blue** (`dull`), or [`mildRed`](#showing-the-beat) makes olive of them.
- **Nothing of a star's strip may be `[[flat]]`.** With that, the M6 left out stretches of strips.
- **The volumes are most of the memory**: 33 MB for each part and 8 MB for the dust one is made from. So
  `nebulaLight` works out the gas a second time instead of reading it from another volume.
- **A window that gets wider makes the part on the canvas again**, unseen, and then swaps. One that gets a
  little narrower keeps what it has.

The second after a Drop is the most expensive. At 2880 × 1800 the GPU needs 1.9 to 2.6 ms for it, depending on
the part that goes and the one that comes, with the most for the ring and the bowl. Three seconds later it is
1.6 to 2.2 ms. It takes 249 MB, the canvas included, so there is no room for another texture.

**Options.** Density is how much gas there is and how far the dust reaches. Glow is how bright all of it is,
Swirl how fast the gas drifts and, above 1, how far it is wound around its star. Stars is how many of those in
the sky are bright enough to be seen; the four in the cloud always stay.

### Bars (`BarsVisualizer` + `MeterBridge` + `Faceplate` + `Engraving` + the `bars…` shaders)

A machine for measuring sound, photographed at night: a front of brushed black aluminum, two needle
instruments with warm paper, an oscilloscope, two turned knobs, and across all of it a display with 40
columns of light behind thick glass. It stands on a wooden desk that mirrors it. The camera is a little to
one side of it. This is the visualizer that people read as an instrument, so **a bar shows its band,
exactly**, and nothing about the picture may change that.

```mermaid
flowchart LR
    BRIDGE["MeterBridge, on the CPU:<br>columns, needles, scope,<br>lamps, light and camera"] --> MATRIX
    PLATE["Faceplate: where<br>everything is"] --> MACHINE
    subgraph FRAME["a frame"]
        MATRIX["1. segments,<br>one pixel each"] --> LIGHT["3. a small picture of<br>all that gives off light"]
        SCOPE["2. phosphor"] --> MACHINE
        LIGHT --> MACHINE["4. the machine, from<br>back to front"]
        MATRIX --> MACHINE
        MACHINE --> LENS["5. depth of field"] --> FINISH["HDRFinish"]
    end
```

- **A column is the loudest of its bands**, with Sensitivity and nothing else. The Analyzer maps 66 dB to
  0…1, and the scale on the left of the display says so. It goes up within two frames, stays there for 0.15
  s, and then falls by 79 dB a second. The wait is there for rolls. Without it the top segments went out and
  on again between sixteenths, and in a Build the display flashed on up to 28% of a 10° field.
  `aColumnShowsItsBandsExactly` and `theSegmentsAreAsHighAsTheColumn` hold the CPU half and the shader to
  it.
- **The hertz are written where the Analyzer has them.** Its 64 bands aren't equal steps for the ear in the
  bass. Each has at least one value of the FFT to itself, and those are 23 Hz apart at 48 kHz, so up to 850
  Hz every band is one of them. `MeterBridge.place(ofHertz:rate:)` counts them as the Analyzer does, for the
  rate of the sound (`AudioSnapshot.sampleRate`), and leaves out what no band has. When the letters were
  equally far apart, the column over "125" showed 390 Hz. `theHertzAreBelowTheColumnsThatHaveThem` plays
  tones into the Analyzer to check that.
- **The light of a column is at its top**, where one reads it, and falls off to a seventh of that below. All
  of it equally bright was a pastel area with nothing to look at. The height stays exact: every segment that
  should be on is on. When a column falls, that light comes down more slowly, by 0.4 a second and not by
  1.2. When it fell along, each hit lit every place on the way twice, once as the top went up past it and
  once as it came back. At a Sensitivity of 3 a small window flashed on 27% of itself.
- **A peak hangs for 0.85 s** and then falls faster and faster. After a Drop all of them hang at the top for
  a bar, whatever the columns do below them. They are up there in the next frame, and their light takes a tenth of a bar.
  As a bright line that was suddenly there, together with other bars in other colors, macOS's detector gave it 26 of 100
  in the waltz with Sensitivity at 0.4.
- **The needles are VU meters**, one for each channel: a spring that takes 300 ms to 99% and gets 1.3% too
  far, as IEC 60268-17 has it. What Normalize Loudness adds counts for them too.
- **The scope draws left against right**, turned by 45°, so mono is an upright line and a wide mix a cloud.
  It only gets what is between 200 Hz and 6 kHz. Kick and bass are the loudest there is in most music and
  the same on both sides, and with them the scope of every song was a stick. Hi-hats made a ball of hair out
  of everything else. It has a gain of its own, which follows within seconds, so a figure is as large in a
  quiet song. What is loud goes on getting larger toward the edge, but it never reaches it. Both this and
  the needles read `frame.snapshot.stereo`.
- **Four lamps count the bar**, the first in the color of what is loud. In a waltz the fourth stays dark,
  and in a longer bar the other three go on taking turns. By the Hits alone each Hit lights the next one.
  The rows of small lamps on both sides of them fill up during a Build, from the ends to the middle. With a
  Song Map they are full just as the Drop comes. Without one nobody knows when that is, so the last few are
  left for the Drop.
- **The Pulse is in the light, and not in the display.** The bulbs behind the needles go from half to more
  than full with it, and the studio light on the metal and the desk gets up to two thirds brighter. It also
  pushes the studio light a step farther along its way, so the streaks on the brushed metal and the knobs
  jump with every beat. The display is the largest and brightest thing here, and it only does what its bands
  do. Where the Hits lead, a Pulse is worth 60% in the bulbs and 30% in the studio light, since that is a
  drum and not always the beat. More of it in the studio light made the beat harder to see, not easier.
- **The room is as bright as the music is loud**, down to half of that in a quiet part, over a second and a
  half. **In a Build it goes dark** and the camera gets closer. The display and the lamps stay as they are,
  and the bulbs lose a quarter. **With the Drop the light comes back at once and is 60% stronger than
  before**, which takes a bar to go. The display alone doesn't do that: in a Build it is often fuller than
  after it. The camera jumps, and the display's light reaches farther over the metal.
- **Each Section has another display and other colors.** Bars and mirrored bars take turns, and a quiet
  part, with an Energy under 0.58, gets the one that scrolls. While the app listens and has no beat yet, half of that is
  the limit, because no drums have been heard. There is little to see in the bars then, and
  something in what has just been. In the first moments of a Section the Energy is still that of the part
  before, so the display waits for two beats before it decides. Then the new layout opens from the middle
  like a shutter, within three quarters of a beat. A column always has one of the two and never both, or it
  would show two heights at once. The camera goes to the other side of the machine, and the right knob turns
  to the new layout.
- **With a Drop it is a cut**, to bars or mirrored bars and never to the scrolling display. That shows the
  past, and the past is the quiet Build then: all that had just come back was a single row at the bottom.
  The colors are always others than those of the last Drop. A cross-fade flashed on up to 30% of a small
  window, because the columns of the hi-hats came on, went out and came on again while everything else came
  in. Without a Song Map a Drop is only known 0.07 s after its kick. The display is full of that by then,
  and a cut puts out half of what has just come on, which macOS's detector gave 13 of 100. So there the
  shutter opens, three times as fast as with a Section. It begins in the same frame, and the detector gives
  that 1 of 100.
- **By the Hits it does all of that too.** The bass that comes back (`riseHit`) is a Drop: the peaks, the
  row of lamps, the light, the camera and the fast shutter. A Section is half a minute there. It waits for
  three seconds, and if the bass comes back in that time or has done so in the last eight, the two are one
  change.
- **There are three sets of colors**, all of them about equally bright, or a Drop that brings the next one
  could make the room darker. `kBarsPlaces` says where they are in each Palette. A step of the same length
  in all of them ended up where a Palette is nearly black. `barsLit` gives a color the light that it should
  have, and half of what a deep red or blue can't have as white. `everySetOfColorsHasAsMuchLight` tries all
  of them, and two covers.
- **Scrolling goes up a row at a time.** A row is half a beat, or a whole one at a low Speed, and shows the
  loudest that every column was in it. If the rows glided, each of them would be a mix of two moments and
  nothing would have an edge. With rows of a quarter of a beat everything moved up eight times a second, and
  a small window flashed on 30% of itself. `barsHeardIn` reads the bands of a column one by one from
  `frame.music.past`. `bandAgo` goes smoothly from one band to the next, so its columns showed something
  that no band had. What has just been struck is bright, and what only goes on is a dim tail, so a kick is a
  line that travels up from where it says NOW. The peaks belong to the moment and not to the past, so there
  are none but for a bar after a Drop.
- **What gives off light is drawn once more**, into a small picture of the front with all its smaller sizes
  (`map`). The metal around the display, the edge of the glass, the frames, the knobs and the polish of the
  desk get their light from there. A small size is what a rough surface sees, or one that is far away. A new
  lamp has to be in `Machine.lights` for that, which `everyLightIsInTheList` looks after. Only the glow
  right around a lamp is drawn by itself (`barsHaloFragment`), because a small size of a small thing is a
  square.
- **The desk shows the machine shorter than it is**, by as much as the window needs, at most 2.4 times. At
  its real height a wide window only had the feet of the columns in it. Those are always lit, so there lay a
  bar of light on the wood in which nothing moved.
- **The parts are solids** that a vertex function makes from an outline and a profile, drawn from back to
  front with four samples and without a depth buffer. A new part needs three things: its solids in
  `BarsVisualizer.Machine`, a call in `BarsVisualizer.build` after everything that is behind it, and a place
  in `Faceplate.parts`, where the tests look for what overlaps. Whatever lies behind an opening is a window:
  the shader follows the ray on to the needle, its shadow and the paper. How far away a pixel is follows
  from which plane it is on, and that is all `barsLensFragment` needs for the depth of field.
- **Another window gets another machine** (`Faceplate`). A square has no knobs and no scope, and one of 32:9
  puts the needles beside the display. The camera backs off until all four corners of the front are in the
  picture. `nothingOverlapsAndNothingIsOutside`, `noLetterIsCovered` and `theWholeMachineIsInThePicture` try
  many shapes, because at 480 × 480 the old one overlapped itself.
- **The letters are written once** (`Engraving`), with the fonts of the Mac, and the ones that would be too
  small to read in a window are left out. Each layout has a scale of its own. On black metal they are white
  and always at least 2.6 times as bright as what is behind them, because a word right under the studio light went
  missing. On silver and champagne they are black, and that metal gets more of the light in the room.
- **With Reduce Motion** the columns and needles do the same as always, because they are the instrument.
  `FrameComposer` takes a quarter off the Sensitivity then, and `MeterBridge.exact` puts it back. The Pulse
  is a quarter as strong, and the camera hardly moves.
- **It can run all night.** Everything that adds up is a `Double` and starts over at a whole turn, and
  nothing goes by `u.time`.
- **It costs** 1.8 ms at 2880 × 1800 and 5.1 ms at 5120 × 2880, and 155 MB with the canvas. The front isn't shaded underneath what stands on it, which is more than half of its pixels. The lens
  takes one sample where the picture is sharp, and 7 to 20 elsewhere, by how large the disc is.

Options: **Columns**, **LED Segments** (0 makes tubes of the columns), **Peak Hold** (0 turns the peaks
off), **Display** (With the Song, or always one of the three layouts), **Finish** (black, silver or
champagne) and **Show Desk Panel** (without the desk the machine fills the window). Speed is how fast the
camera and the studio light wander, and at a low one a row of the scrolling display is a whole beat.

### Holidays (`HolidaysVisualizer` + `HearthFire` + `HearthGas` + `HearthRoom` + the `holidays…` shaders)

A living room on Christmas Eve, dark but for the fire: a stone fireplace with a garland and candles on the mantel,
stockings, a tree with glass balls that mirror the flames, and snow outside the windows. The camera never moves. All
that does is the fire, the lights in the garland, and what both of them throw into the room.

1. **`HearthRoom` paints the room once** for the size of the canvas (HearthRoom.metal). It marches rays through signed
   distances, four to sixteen for each pixel, the most for needles and edges. What it stores isn't how the room looks
   but how much of each light gets there: from the left, the middle and the right of the fire, from the embers, from the
   candles, from each of the four wires of the chain, and from the windows. In every frame a pixel adds those up, as
   bright and in the color that they have now. So shadows and highlights move and cost next to nothing. A small texture
   says where in the fire a glossy place looks.
2. **`HearthGas` burns.** The gas in the firebox is a simulation: speed on a staggered grid of 80 × 72 × 36 cells, and
   temperature and fuel on one twice as fine, in steps of 1/60 s. Logs, walls, floor and the stones above the arch are
   in its way, hot gas rises, and Fedkiw's vorticity confinement keeps the small whirls. Every cell has a clock that
   says how much is left to burn. It runs down by the same amount every second, so the tips of the flames stay sharp.
3. **One ray per pixel through that gas** gives a picture of the flames, 720 × 500, whatever size the canvas has. What
   glows is soot, and most of that is where the gas meets the air. So a flame is hollow, and one sees through it. At its
   foot there is no soot yet, and against the dark one sees that it is blue. Most of the firebox is empty air, so a
   coarse grid says where a ray needn't look. The picture is the same and takes less than half the time. At 120 frames a
   second there is a step of the gas in every other one, and the frames in between show the last picture again.
4. **The logs and the coals** are worked out in every frame, because they glow and because the logs move. How deep they
   are is remembered in a picture as large as that of the flames, which is only made again while a log moves. So a pixel
   finds them in a few steps. The cracks in the wood are never thinner than a pixel. Where they would be they are dimmer
   instead, or they become dotted lines.
5. **Sparks** go where the gas goes, a thousand of them at the most, and bounce off the stone. One in seven is a flake
   of ash that turns gray and floats. Then come the candles and `HDRFinish`.

- **Each third has something of its own.** Bass is how the embers glow, with the cracks in the wood, the logs from below
  and the slab in front of them. Without any they are nearly black. It also makes the fire a little larger. The middle,
  from 250 Hz to 2 kHz, feeds the flames, its low bands at the left end of the logs and its high ones at the right.
  Treble throws sparks, twinkles in the garland, every few centimeters another band, and has the candles burn higher.
  They light much of the wall, so they follow slowly. A fire never burns twice alike, so the check of the thirds sees 3%
  in it that aren't the music's. To be seen, a third needs as much again on top of that.
- **The size of the fire is the Energy's.** The automatic gain makes every part of a song as loud as the next, so a fire
  that went by the level was at full height all the time. Where only the Hits lead there is an Energy as well.
- **The beat passes the light in the chain on.** Every fourth bulb is on the same wire, as in the real ones, so four
  brightnesses are all that a chain can do. `HearthFire` has six patterns for them. A Section has four of those, a bar
  each. A bulb that is off is only colored glass, because the eye goes by the bulbs and not by what they light. The gas
  goes at half its pace between two beats and at nearly all of it on one, so the flames lick up with the beat.
- **On the first beat of a bar a light runs along the garland**, from the middle to both ends in a third of a second and
  then up the tree, and lights all four wires where it is. For eight beats after a Drop it does that on every one. The
  rest of the chain holds back meanwhile. It once ran three times as fast over a chain that was as bright as ever, and
  nobody saw it.
- **A bulb is glass on a cord.** How much of a pixel it takes up is painted with the room, and so is how thick the glass
  is, which makes the middle of a lit one pale and its rim deep. It is put together with what is behind it as both come
  out of the film curve. Mixed as light, the edge of something that bright is a row of steps.
- **A Build burns the fire down.** What is left are embers that glow more and more, while the chain runs twice and then
  four times as fast. At that pace its light comes and goes less, or the garland would flash. On the Drop a log breaks:
  the upper two tumble into another of four poses, some 200 sparks fly up, and the fire is higher than before. If the
  music stops in the middle of a Build, the fire comes back after 1.5 seconds.
- **Another Section** has other colors in the chain, other patterns, and other candles lit. One that begins while the
  colors are still turning waits until they are there.
- **Where only the Hits lead** a Hit passes the light on, and after 1.1 seconds without one the four wires glow up and
  down in turn, which is what they do in silence too. A Drop comes from [`Rise`](../Synesthia/Visualizers/Rise.swift).
  It breaks a log with as many sparks, and the flare after it is four fifths of the other one.
- **The flames end at the logs that one sees**, with their bark and their broken ends. `holidaysFlames` once asked for
  smooth ones with round ends, and flames were cut off beside a log as if with scissors. The step of the ray in which
  the wood begins counts only as far as it is in front of the wood. In whole steps the flames in front of a round log
  are terraces, like the lines on a map. So are the cells of the gas that are inside of the wood and have nothing in
  them. For the last 16 mm in front of it a ray therefore takes the gas from before them.
- **Between the logs the flames are clear.** Seven eighths of what burns under the upper two and behind the front one is
  left out. Otherwise the gap between them is a flat cream plate with straight edges, the brightest thing in the fire.
- **How bright the flames are is exposed for 70 ms, and the flames themselves aren't.** A flame crosses the same place
  many times a second, and that flashes. A long exposure of the picture helps, but then the fire is fog. So
  `holidaysEven` looks at the flames in 45 × 32 cells and makes each as bright as it was on average a moment ago, on the
  display and not in the light, or it does too much where the film curve has flattened out already. The tongues stay
  sharp. The check of the flashes finds up to 19% in a natural fire without it and 33% in a white one. With it that is
  about 11% and 13%. It goes by `dt`, or the flames are brighter at another frame rate.
- **High up the flames are dimmer**, at 60 cm by three quarters. There they come and go more than three times a second.
- **Nothing that a flame crosses is a pure red.** Over dark brick it goes from black to red and back, and that counts
  [long before an orange does](#showing-the-beat). So the shader gives everything in the firebox some green, before the
  film curve, and more of it in the dark. The embers and the cracks have less of it where no flame is in front of them.
  Their light comes and goes slowly, and with that much green they were gravel in mustard. In the rest of the room
  `mildness` is only 0.45, and stockings and bulbs stay red.
- **The room gets better while one looks at it.** All of its rays are a second and a half of work for the GPU. So
  `prepare` paints it with one to four for each pixel, which takes 0.4 seconds of them, and `keepUp` adds the others to
  what is there, needles first, with 2.5 ms of the GPU's time in every third frame. For 2880 × 1800 that goes on for
  half a minute, and one has to look for the difference. Two rays at once are all that a tile full of needles gets, and
  that takes up to 3 ms.
- **Another window has its room at once.** `prepare` also paints a small one of 300,000 pixels, some six meters wide. If
  the window shows more than there is, that one is on the canvas in the same frame. As soon as the window keeps its size
  for 12 frames the real one is painted, which takes two or three seconds. Decorations need another small one first, and
  `prepare` can't know that Option, so it has one without them ready for the first frame. Render Scale doesn't have
  anything painted again: that would be more work whenever the GPU has too much of it. The tiles of a portion don't wait
  for each other (`.concurrent`), or the GPU runs dry after each of them and takes three times as long. For the same
  reason no tile may be in a portion twice: each adds its rays to what it reads.
- **It is close to its limits.** A frame of 2880 × 1800 takes 2.9 ms right after a Drop, where 3 is the limit, and
  one of 5120 × 2880 5.5 ms. The gas has half a millisecond of that, the picture of the flames a quarter of one, and the logs and
  the coals, which are a twenty-fifth of the canvas, almost as much as the gas. Of its 246 MB 93 are the room, and while
  another one is painted for the same shape of window there are two of those. A canvas of 5120 × 2880 has a room of 6
  million pixels, and stretches it by half.
- **Colors are never kept in the simulation**, only how hot it is, so another Palette or cover is there at once.
- **With Reduce Motion** the wires fade into each other, no light runs along them, the gas is slower, and a Drop breaks
  no log. The fire still burns down and comes up again.

The Options are Flame Color (Natural, Red & Green, Blue & Silver, Green, Violet and Match Palette), Flame Height,
Sparks, Snow and Decorations. The Palette is that of the chain, and that of the fire only with Match Palette. Most
Palettes are dark somewhere. There the fire and the bulbs take the color across from it, or Ember would burn violet.

### Night Drive (`NightDriveVisualizer` + `NightRide` + the `night…` shaders)

A wet road at night, with a grid on it that comes toward you by one row a beat, and hills that are the
last beats of the spectrum. The newest sound stands next to the car and runs off to the horizon, so what
you just heard is still there to see. It is made of light throughout, and the shortest one to read
that has [several passes, a finish and the past](#several-passes-light-and-the-past).

1. **The air** is drawn at a quarter of the width and height: sky, clouds and the light around the sun.
   Three things read it, namely the sky itself, the haze that swallows the land, and the road that
   mirrors it. So the land always fades into exactly what is behind it.
2. **The world** is one pass with a depth buffer and four samples per pixel: the land as a strip of
   triangles per row, near to far, then the sky with the stars and the sun where there is no land,
   then the light fences, and before a Drop a gate.
3. **`HDRFinish`** makes it glow and brings it to the canvas.

- **Each third of the spectrum has a place and a shape.** Bass raises the ridge beside the road, the
  middle the slopes behind it, and treble the peaks. Those are far off in a narrow window. So treble has
  something close by as well: fences of light along the road, four posts to a row, each as high as the
  treble was when it passed there. Hi-hats run along them as they were played, and the rail that the posts
  stand on glows as long as there is treble at all.
- **The posts are stripes**, dozens of them side by side, and nothing measures
  [that](#stripes-that-stand-still). At first Hills made them higher along with the
  land, and at 2 more than five of them stood next to each other over a quarter of the picture. Now Hills
  above 1 leaves them as they are, and of the four in a row only the first has all of its light. At the busiest
  moment of the test songs, the end of a Build, that leaves 6% of the picture, and 10% in a pale Palette.
  The rows of the grid are stripes as well, thinner and closer together toward the horizon. There are more
  than five over up to 28% of the picture, without the hills. They all flow one way.
- **What is close to the car is dimmer.** The rows of the grid and the posts are at their largest there, and
  they go by at the pace of the beat and of the hi-hats. At full strength they flashed on more than half of a
  10° field, on top of what the beat lights up. For the same reason the lines have no more light in a pale
  Palette than in the visualizer's own. Grid and Speed above 1 both take away from what a beat adds, and so
  does the ripple of a Drop while it is under way.
- **Every beat lights a row**, from one end of the land to the other, and the row then comes toward you as it
  goes out. The first beat of a bar is pink and the others blue. It lights up five units ahead, because a row
  under the car would be below the picture.
- **`NightRide` drives.** With the Beat Clock it turns the Count into rows, so one arrives with every beat, and
  every beat gives the car a push. It never stands still in between. Where only the Hits lead, the Count
  waits for the next one, and the car stood still with it for up to two seconds. So there it has an odometer:
  it goes on at the tempo, every Hit pushes it and lights the row that is ahead at that moment, and
  every fourth of those is pink. When the clock finds the beat, the car speeds up a little until the rows fit.
  The sun, the height of the camera and its lens hang on a
  [`Spring`](../Synesthia/Visualizers/Spring.swift), whose steps are exact, so a Drop bounces the same at
  30 and at 120 frames a second.
- **The song changes the picture more than the beat does.** During a Build the sun sinks, the light goes and the
  camera gets closer to the road. On a Drop the sun jumps back up and a ripple runs through all of the land. The
  shorter the Build was, the less the camera has come down, and the less of the push it gets, down to 0.4 of it
  where there was none. With all of it the lines of the road crossed the same places so often that 30% of a field
  flashed with Hills at 2. Another Section is another hour: dusk, night or dawn.
- **If a Song Map says when the Drop comes, there is a gate across the road.** It is seen from far off, and its
  four outlines light up on the last four beats, like the lights at the start of a race. On the Drop it stands
  eleven units ahead and frames the picture, also in a square window. Then three of the outlines go
  out, and the car goes through the last one some six beats later. With all four of them, and the camera
  bouncing, a small window flashed on up to a third of a 10° field.
- **`vocal` only warms the clouds.** It is some seconds late, so nothing may move with it.
- **With Reduce Motion** the first beat of a bar lights its row and every other one after it, but never two
  in a row, so in a waltz it is the first alone. The car goes at an even pace, and the camera neither sways
  nor bounces.
- **It can run all night.** Whatever is random on the land goes by the number of its row and `scatter`,
  and the rows start over after 4,096. The clouds add up `dt`.

### Event Horizon (`EventHorizonVisualizer` + `HorizonFlight` + the `horizon…` shaders)

A black hole with a thin disk of burning gas around it. The light is bent the way it really is, so the far side
of the disk stands above the hole and once more, thin, below it. The side that comes toward you is brighter and
bluer, a hairline of light goes around the hole itself, and the stars behind it are drawn out into arcs.

Every ray stays in one plane with the hole. So a thousand of them, by how far from the hole they pass, tell
where all the others go, and nothing has to march through the picture. That is the idea of Eric Bruneton's
["Real-time High-Quality Rendering of Non-Rotating Black Holes"](https://arxiv.org/abs/2010.08735). He
computes his tables ahead. Here the camera's distance is always another one, and 1,024 rays of 512 steps take
the GPU so little time that they are made again in each frame.

1. **`horizonPaths`** follows those rays around the hole. The columns of the table crowd next to the rays that
   the hole just catches.
2. **`horizonRadii` and `horizonOrbits`** work out what is the same all around the disk: how bright, hot
   and high the gas is at every distance, and how far each circle of it has turned.
3. **`horizonSky`** draws the clouds behind it all into a cube, one side in each of the first six frames. All of it
   in the first frame took 20 ms, and the canvas would have stopped for a moment.
4. **One pass** looks up for every pixel where its ray crosses the disk, which it can do twice, and where in the
   sky it ends. All detail is drawn at full size, so it is as sharp on a 5K display.
5. **`HDRFinish`** makes it glow a little and brings it to the canvas.

- **Each third of the spectrum has a place and a shape.** Bass burns next to the hole, over the inner third of the
  disk. It also blows the gas up there and moves the inner edge of the disk toward the hole, and with it the arch above.
  The further out from there, the higher the note, up to the end of the middle. Treble is in comets.
- **A comet goes around twice as fast as the gas.** Its head lights the gas that it comes through with what one high
  band has at that moment, and the gas carries that along while it goes out. So a tail has the last beats in it, and
  a hi-hat is a bead. When the light went by the place alone, it was as if the disk turned under a row of lamps. The
  hairline around the hole has more of the treble, racing around both ways. A small window has half as many circles
  of comets, or a quarter. In front of the hole they would lie closer together than its pixels.
- **Every beat sends a ring out through the disk.** It lifts the gas a little and heats it. It doesn't
  begin at the inner edge but two thirds of a unit further out. From the edge the largest change came 70 ms after the
  beat, because a ring has to be there before anybody sees it. The first beat of a bar sends a stronger one.
- **The disk turns by the Count** and gets a push with every beat, with
  [`NightRide`](../Synesthia/Visualizers/NightRide.swift)'s curve. So does the camera when it
  glides to another place, and so does the heat of a new Section. Going by the clock on the wall, the glide drowned
  the beat: its share in the waltz was 0.23 and is 0.83 now.
- **Where only the Hits lead**, the disk goes on at the tempo, and every Hit pushes it. A Hit in a quiet part is as
  strong as any other, so `energy` says how bright the rings are. In a dense mix there can be half a minute without a
  Hit (24 seconds in the loud part of the drum and bass), and the gas makes up for the light of the rings. Where nobody
  listens there is no Build either, so while little goes on the disk is darker and further away.
- **Where nobody announces a Drop, the bass that comes back is one** (`riseHit`). The camera falls in then, and a weaker
  wave and half a blaze go out through the disk.
- **The gas shears and never winds up.** It lies in circles side by side, of six kinds from clouds to hairs, and
  each goes around at its own pace, as Kepler has it. Every circle makes a whole number of turns in
  4,096 beats, so nothing jumps when the count starts over, after half an hour or after a day.
- **The song changes the picture more than the beat does.** In a Build the disk starves and the camera backs away,
  until little more is left than the hairline, the edges of the gas and the rings of the beats, held to a third of
  their light. There are next to no comets. A Drop throws the camera at the hole, a wide wave runs out through the
  disk, and all of it blazes, most of all next to the hole. Another Section
  has another view, from one of six places, and another heat, which comes out of the hole as a front. If two Sections
  come within three seconds, the second front waits until the first is through. What that hadn't reached yet would
  change color in one frame.
- **If a Song Map says when the Drop comes, a ring falls in for the last eight beats**, faster and faster, and is
  through the horizon on the Drop.
- **Six views, about equally bright.** A disk that lies open has over twice the light of one seen from the
  side. So the camera is further away from it there, and `HorizonFlight.exposure` does the rest. Before that, the picture
  was a third darker after ten minutes, only because other Sections had come up. If you move one of the
  `poses`, look at how bright it is next to the others.
- **A wide window gets a flatter view.** Seen from above, the disk is about as high as it is wide, and at 32:9 half of
  the window was empty. So the camera goes down toward the plane and closer there, and leans less. Around a Drop it
  is less close again, because the streaks went by so large that up to 42% of a 10° field flashed.
- **The hole is the darkest place in the picture**, and so is the gap between it and the disk. The sky has no clouds
  there, only stars, `HDRFinish` adds little glow, and the brightest gas is brought down before that: it is white
  anyway, and all it did was to fill the hole with gray.
- **The disk is thick nearly to its end.** The hairline and the thin picture of the other side cross all of its
  streaks. Where they shone through, they looked like scratches. It is thinner toward the end only where the arch
  below the hole comes out from behind it (`Frame.arch`): from the side, and not in a wide window, where the front of
  the disk reaches down to the edge. Its light ends where that does. Gas that glowed over the violet of the sky was
  crimson.
- **What is close to the camera is what flashes.** Right after a Drop the camera is at its closest, and the light of
  the treble went by so large that 45% of a 10° field flashed. So comets come back only as the blaze goes out, over
  three seconds or so, and rings hold back as well, whatever Ring Strength says. With Tilt at 2 the streaks of the gas
  alone did the same on 67%, so a Drop melts the large ones together. The fine ones stay, or the disk is a flat
  plate, but at a high Tilt, where it fills the window, they have to give way too. At a high Speed all of them smear a
  little. In a Build, rings at full strength flashed against the dark. The tool looks at the sliders in a small window
  only, and at the views of the first round of a song. After changing any of this, look at 1920 × 1200 with Tilt and
  Speed at their ends, at the other views, and at 2560 × 720. For that one, put black above and below it until it is
  16:10. The count takes the width for a 16:10 screen's, and without that it says 90% where there is nothing.
- **The smallest disk is all next to the hole**, where the blaze and the wave of a Drop begin. So the whole of it came
  on within a few frames, out of the darkest moment of the Build, and macOS's detector gave that 43 of 100 in Mono,
  where 10 is the limit. Below 1, Disk Size takes up to half of the darkness and half of the wave away (`held`). The
  detector says 4 now.
- **What is less bright is also colder**, down to amber and at any time. White or blue gas that is dim is gray: next to
  the hole it looked like ash, and the comets like chalk. So a comet has a white head and an amber tail. The coldest gas
  is sienna, with more green than blue in it. It was crimson once, and with the blue of the sky behind it that made
  plum. The hairline never gets colder than gold.
- **Rings are filtered before they are drawn.** Seen from the side, one pixel has half of the disk in it.
  So `horizonRadii` writes a texture with mipmaps, and grain that is finer than a pixel fades to its average.
  Next to the hairline even that isn't enough, and the disk fades out where a pixel would have to be any
  one place of it. Without that there were white dots around the hole. The second picture of the disk isn't drawn
  there at all. It was a few loose ticks beside the ends of the hairline.
- **The camera goes right through the plane of the disk**, at Tilt 0 all the time and otherwise between two Sections.
  The front of the disk is thinner than a pixel then. No filter finds what no pixel hits: it was gone, or torn into
  dots. Light is hardly bent between there and the camera, so `horizonFront` works out where it is without the table
  and draws it as a line at least 1.6 pixels thick. It takes over where the front is less than 32 pixels high, and less
  than 8 with the smallest disk, whose end is further away. With 32 for all of them that one had a black cut at both
  ends in a small window.
- **What lifts the gas ends where a ray grazes the plane.** Such a ray could meet lifted gas anywhere, and the rings
  around the hole had notches. Everywhere else the lift may move a ray by a part of its way to the camera and no more,
  because a real one would have to go through the hill. If you change any of this, draw a series of frames through the
  plane, and not one: the house with a Song Map goes through it at 58.4 and at 69.5 s.
- **A ray that goes nearly straight at the hole is through the disk within the first row of the table.** It is computed
  without it (`horizonPath`). In the very middle the edge of the disk had a notch two pixels wide.
- **A ring lifts the gas and not the comets.** On its slope neighboring pixels can meet the gas at the same
  distance from the hole. A light that was there became a broad band for a frame, and a dotted line in a small
  window. The filter never goes below what the flat disk would need, for the same reason.
- **The table has 16 bits, and a hair of the gas is thinner than one step of them** where a ray passes far from the hole.
  So those rays are stored larger (`horizonScale`). The shader goes from row to row by its own arithmetic, because a
  texture does it in 256 steps. Without the two, thin lines had teeth close to the camera. The table reaches as
  far as the corner of a narrow window with the largest disk at the end of a Build, and a test checks that. When it ended
  before, the sky was drawn out into spokes.
- **Colors go by heat**, from an ember over gold and white to blue. The Palettes that go around in a circle don't
  have a dark and a bright end. So `horizonLent` takes a stretch from each that looks like something that
  cools down, and the heat says how bright it is.
- **With Reduce Motion** the camera keeps its distance, whatever the song does. The disk turns at an even pace, and
  the first beat of a bar sends a ring and every other one after it, but never two in a row.
- **Options.** Tilt is how far above the plane of the disk the camera stands: at 0 it is in the plane, and what is
  left of the disk is its bent light. Disk Size moves the outer edge, and the camera backs away with it. Stars and
  Ring Strength are how bright those are.
- **Nothing measures stripes.** The streaks are thin and irregular, and none of the checks counts how many
  stand side by side.
- **What it costs:** 2.2 ms at 2880 × 1800 on an M6 and 6.1 ms at 5120 × 2880, right after a Drop, when the disk
  fills the picture. 112 MB with the canvas at 2880 × 1800, most of it in `HDRFinish`, and 17 MB of it for the sky.
  It keeps no picture from one frame to the next.

### Silk (`SilkVisualizer` + `SilkCloth` + the `silk…` shaders)

A cloth made of light in front of the dark, folded over itself, that turns slowly and becomes another one about
every four bars. The folds are those of a [Clifford attractor](https://paulbourke.net/fractals/clifford/), which is
usually drawn as a cloud of points. There are never enough points, and what is missing is seen as noise.
Here a sheet of threads goes through the attractor's map two to four times, and every point of it carries how
far the sheet is stretched there. Where it is stretched the threads lie apart and it is dim, and where it is
folded they lie close and it is bright. The light is worked out and not collected, so there is no noise in it.

1. **Two kernels** run before anything is drawn. `silkWeave` folds the sheet, once for every corner of the mesh.
   `silkDye` looks up what many pixels would ask for again and again: the Palette, and what the middle and the
   treble do in each thread.
2. **The cloth in the distance** is the same one, larger, turned and coarse, at an eighth of the width and height,
   and then far out of focus.
3. **The cloth** is 64 patches of 64 × 64 squares, over what is in the distance and what is left of the last
   frames. Each layer takes away a third of what is behind it. Without that it is glass. There is one sample per
   pixel, in a canvas of any size.
4. **What it leaves behind** is a quarter of the width and height, fades and spreads like smoke. It
   used to only fade, and a cloth that opens fast left a row of edges behind.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **A beat runs along the threads as light and pulls the cloth out of shape**, as hard as the drums play and
  each time in another direction. It swings back within a beat.
- **Each third of the spectrum has something of its own.** The bass goes through the cloth as a swell, along the
  threads, which widens the sheet and lifts it. The middle lights the threads in 16 bundles, each with a band of its
  own, and stops at a Sensitivity of 1.75, because above that it flashed. The treble has 64 single threads, never
  wider than a line, and lights that shoot along them. The treble itself used to run along the sheet, and with fast
  hi-hats that flashed.
- **Most of the Palette is in the picture at any moment**, from one side of the sheet to the other, and in a rope
  from one end to the other. A new Section begins at another place in it, up to a sixth of the way to either side,
  and louder music a little further toward the warm end.
- **Quiet and loud are two pictures.** Quiet music has two folds, eight figures with much air in them, a camera that
  keeps its distance and half the light. Loud music has four folds, seven figures that fill the picture and
  a camera so close that the cloth reaches the edge. The last fold can be half done. All of it goes by `u.energy`.
  At first it went by `u.level`, and after the automatic gain that is nearly the same in both.
- **Before a Drop the cloth is wrung into a rope**, and the Drop lets go of it. The cloth bursts out of the picture
  within half a second, with many times the light. By then it is another figure already, because the change
  happens in the rope, where nobody sees it. The Section that begins with the Drop therefore changes nothing more.
  In the open a change takes seven beats, at any Speed.
- **Every Build has a rope of its own.** `SilkCloth.wringings` says how it leans, how far it is twisted and in what
  curve it lies, and each Build takes the next one. When they were all the same, nobody could tell the Builds of a song
  apart. Every beat makes the rope a little tighter and runs along it from one end to the other, as light and
  as a small hump. The last four beats before a Drop that a Song Map knows of pull at it. Without all that, the last
  seconds of a Build stood still.
- **By the Hits there is a Drop as well.** A shipped app doesn't hear of one in system audio, and has no
  Build. So `riseHit` says when the bass comes back after a quieter stretch. That opens the cloth, throws it
  toward the camera and brings another figure, a tenth of a second after the first kick. It takes a second and
  a half, and a Drop out of a rope half of one. When both were as fast, the edges of the open cloth flashed on
  up to 41% of a 10° field, in Mono at 480 × 480. A Drop without a Build on a first play has no rope either,
  and is slower still (`withoutBuild`). As fast as out of a rope it was 41% with nothing changed and 95% in
  Mono with little Speed. After a Build of only four bars there is hardly a rope yet, so the Drop is something
  between the two, and the next figure takes its time. When it didn't, 70% flashed with much Spin.
- **Figures change with a bar**, every four of them and not before seven seconds, and with a new Section. If one of
  those is close, the cloth waits for it, since it can tell from `sectionPhase` how many beats are left. If it comes
  in the middle of a change, it takes that for its own. Otherwise there would be two within a few bars. There
  are three exceptions. A Build begins its change at once. Without a beat there is another figure every 24
  seconds. By the Hits nobody knows where a bar begins, so any Hit will do, or the same one would be there for
  24 seconds.
- **A figure is four numbers, and one becomes another by gliding from these to those.** a and c are positive and b is
  negative in all of them, because where a or b goes through 0 the cloth collapses into a line. Figures
  whose a and b have the same sign are therefore out. All others are one of these in a mirror: (a, b, -c, -d),
  (-a, -b, -c, d) and (-a, -b, c, -d) look like (a, b, c, d). To turn around only one of them, c or a or b, gives
  another figure.
- **A new figure has to get on with the others.** Halfway between two of them the cloth can be one flat sheet, which
  looks like a barrel, and nothing in the eight numbers says so. The 15 were picked out of 60 for the ways between
  them. `theClothIsNeverFlatOnItsWay` goes all of the ways and measures the largest piece of cloth without a
  fold. The new one also needs a `light`, or it is brighter or darker than the rest.
- **`SilkCloth` has the camera as well.** It folds 121 points of the sheet on the CPU, turns the picture until the
  long side of the cloth lies where the window has room for it, and goes after it. That is nearly level in a wide
  window and nearly upright in a tall one. In a window much wider than 16 to 9 the cloth itself is longer, at 32 to 9
  by a factor of 2.1, and may run off at the top and the bottom. Only to bring it closer wasn't enough: while it
  turns its long side often points up, and the camera can't roll that fast. A test asks the GPU for the same points.
- **How bright the picture is goes by how much cloth there is to see.** Many layers are twice as bright as one.
  `SilkCloth.exposure` adds up the surface between its 121 points, and follows within a quarter of a second, so a beat
  doesn't flicker.
- **Every other Palette is about as bright as the visualizer's own colors**, place by place. In Prism, whose hot end
  is a cyan, a beat flashed on 45% of a 10° field before that. Where a Palette is nearly black it stays darker,
  because there is a limit to how much it is lifted. Some go below 0 in places, so there is a floor under them.
- **The light at a fold has no end**, since the threads lie on top of each other there. It stops at what a pixel has on
  average, and it fades over the last three pixels before the fold. How far that is can't be asked with `fwidth`, which
  looks at the neighbors in the same triangle and is wrong at every other one. That made rows of dots along the
  folds. The vertex shader works out for each corner how fast the stretching changes there, also where two folds
  meet.
- **Two more things made dots, and more samples only hid them.** What a triangle hands on from corner to corner has to go
  in a straight line. The area that a piece of the sheet covers doesn't toward a fold, but its square does. And where
  threads are closer to each other than a curve is to the edges of the mesh, some triangles lie the wrong way
  around on top of their neighbors. That made three layers out of one at every other pixel. The shader knows which
  way around the sheet is without them, and a triangle that disagrees takes a layer away.
- **One sample per pixel is on purpose.** There used to be four in a canvas of less than 3.5 million pixels and one
  above. Then a smaller canvas took longer than a larger one, and the adaptive resolution went down without
  getting any faster. The picture has fewer dots now than it had with four.
- **What travels goes ahead on a beat and slows down after it.** Between two Hits it keeps on at a third of the
  tempo, and after a second and a half without one at all of it. Its numbers start over where nobody sees it, so it
  can run all night.
- **What flashes here is edges that cross the same places again and again**, and not light. Before anything turns,
  swings or changes its figure faster, measure Speed 2.5 and 3, Spin 2 and Threads 2 in Mono, **at 480 × 480 and at
  1920 × 1200**. A small window is the worst for Threads and a large one for Speed, and for a long time only the
  small one was measured. For that reason `SilkCloth.pace` makes twice the tempo of Speed 3, and a beat moves a
  rope less at 174 beats a minute than at 125. In a Drop it was the beats: they pulled at a cloth that was still
  opening. Now they leave it alone for the first half second and pull with all they have after two.
- **The Drop itself is what macOS's detector looks at**, at a low Sensitivity and with a Song Map. A thin rope in the
  dark comes before it then, and little light in the threads. With 60% more light and a camera that got half as close
  again within 0.2 s, it said 19 of 100, and 10 is the limit. It took 20% and 35% within half a second to make that 3.
  To let the light come more slowly made it worse.
- **With Reduce Motion** it changes its figure once per Section. Nothing pulls at it, a Build wrings it
  half as far, no beat runs along the rope as a hump or tightens it, and a Drop is only another Section.
- **It costs** 2.7 ms at 2880 × 1800 right after a Drop, when it is the most, 5.8 ms at 5120 × 2880, and 118 MB with
  the canvas. The limit is 3 ms. Half of the time goes
  into the pixels of the cloth: where it lies in ten layers, all ten are drawn. No single lookup in them stands out.
  What helped was `silkDye`, halves instead of floats, and one sample, because with several every value has to be
  brought to a place inside the triangle first.

**Threads** goes from a smooth sheet to one of single threads. In the middle it is mostly sheet. With twice the
contrast, as it was at first, it looked like wire. Above 1 only the finest threads get more of it, and the bundles stay
as they are, because brighter ones flash where they sweep over each other. For the same reason a beat pulls half as
hard at 2. **Afterglow** is how much light it leaves behind and for how long. **Spin** is how fast it turns, down to
not at all.

### Cymatics (`CymaticsVisualizer` + `SandPlate` + `SandFigure` + the `cymatics…` shaders)

Sand on a dark metal plate that the music makes ring, as Ernst Chladni showed it around 1787 with a violin
bow. Where the plate moves, the sand is thrown off, so it gathers where it stands still. Every bar has another
figure. Nothing fades from one to the next: some 210,000 grains get up and go there. This is the one to read
for a simulation whose picture is made of solid things and not of light added up.

1. **The figure** is drawn into a texture of 384 rows (`cymaticsFieldFragment`), and only when there is
   another one. It says how high the wave is at a place, its slope, and how high the overtone is.
2. **A kernel** moves every grain (`cymaticsStep`), in steps of a sixtieth of a second at the most.
3. **The sand is added up**, small and soft, in a texture a third as wide and as tall as the picture. Every
   other grain is enough for that. Then it is blurred, and from both comes the relief: which way the pile
   slopes, and how much of the light gets there past the sand next to it.
4. **The world** is one pass with a depth buffer and four samples per pixel: the grains as opaque stones with
   corners, then the plate where there is no sand.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **A figure is a sum of standing waves** with the folds of a flower (`SandFigure`), and the shader adds it up
  from 80 plane waves. The orders in the table are picked by eye out of a few hundred, because most sums look
  like nothing. A good one has something large, a field around the middle where the plate hardly moves, with
  open cells around it. `waves` adds the orders that begin beside the picture. Without those a window of 32:9
  has nothing but arcs on both sides.
- **Every grain has a height of the wave that it puts up with** (`cymaticsEase`) and stays where the wave is
  lower. Where the wave is steep that is a thin line, and where it is nearly flat it is a wide field, so one
  figure has both. In the first version each grain had a seat at its own distance from the line. All lines
  were as wide as each other then, and the picture was a net without a middle. A grain that flies far looks
  for its new place at random (`cymaticsFind`). If each only went to the line next to it, a field would have
  no more sand than a line, and after a minute there would be lines without any.
- **Bass and energy say how many folds the next figure has** (three to ten), **and the middle how fine it
  is.** The bass alone can't, because the automatic gain makes a quiet passage as loud as a Drop. That only
  counts when a figure changes, so each third also has something that answers at once. **Bass makes the plate
  glow** on the hills of the wave. **The middle makes the lines wider** and pushes them a little to the side,
  by an overtone 2.6 times as fine. More of that than now, and the lines had kinks. **Treble** has the dust
  hop higher and farther, the louder the more. It lights the dust, too, and a hi-hat runs through every heap
  from the middle outward.
- **One grain in eight is dust.** It is so light that the air carries it to where the plate moves most, which
  Faraday found in 1831. So there is something in the middle of every cell as well, in the color that the
  plate has there, only lighter. Dust that is thrown far lands anywhere. It once only ever went to the next
  hill, and because every figure has one in the middle, more than a fifth of all the dust lay there after a
  quarter of an hour.
- **Every beat throws up to three grains out of four off their line**, and they are back a quarter of a second
  later. On the first beat of a bar the figure is another one, and more than half of those look for a place
  farther away.
- **Sand lies still between two beats**, because what a grain puts up with comes from its number. A random
  spread in each step looks the same in a picture, and as if the sand were boiling in motion.
- **`SandPlate` strikes it.** A figure stays one bar, or two where a bar is shorter than 1.7 seconds, and the
  next one comes on the first beat of a bar and not so many beats after the last one. If no bar comes for one
  and a half times as long as that, and for five seconds at least, the next beat brings another one, and two
  seconds later it comes without a beat. A steady song would always ask for the same folds, so their number
  walks up and down around what the song says.
- **By the Hits a bar is four Pulses.** The Count takes up to 50 ms to get to a beat that a Hit has called
  for, and whoever asked it for the beat of the bar had two figures in a row. Songs can be loud for half a
  minute without a Hit, and the sand lay still for all that time. Now a soft blow runs over the plate then,
  with a hi-hat about every half second, or every three quarters without one.
- **During a Build somebody turns up the pitch.** Every figure has more folds than the one before, and they
  come faster: after four bars, then two, then one. The plate shakes so hard that the sand floats and the
  lines swell to a haze, but the middle stays open until shortly before the Drop. Every beat runs outward
  through the haze as a swell. That is only a slope in the relief, so it has a bright side and a dark one and
  makes the picture no brighter. In the first version the figure stayed and the lamp went down, so that the
  Drop would have more to give. For half a minute before every Drop there was nothing but brown fog.
- **On a first play a stretch without bass is a Build until it turns out not to be.** `build` has only got to
  about 0.4 when the Drop comes, so how long it takes counts as well. After 16 bars, the longest that a Song
  Map has, it is a quiet part of the song, and the sand comes down. It also does when the music stops, although
  the clock goes on for ten seconds.
- **On the Drop** a blow runs from the middle to the corners in 0.2 seconds and pushes the sand outward, also
  what is in the air, and it falls into a figure with twelve folds, which nothing else has. There are three of
  those, and they take turns. It stays for four bars. The Drop sends a swell as well, but the beats after it
  don't, and in a Build faster than 133 beats a minute only every other beat does: with three of them in a
  second, a quarter of a 10° field flashed. Of the light that a Drop adds, half comes at once and the rest
  within a few frames.
- **A pile is lit as a pile.** The slope comes from the blurred sand, and each lamp shines on one side of it.
  Without the blur the slope showed where there happened to be more splats, and every line had ribs like
  something knitted. And a round grain catches a little of both lamps wherever it lies, so with those alone a
  pile was the same mixture of gold and blue from one side to the other. Now they are dunes.
- **Another Section is another lamp**: blue, violet or rose, low and from the other side. It shines on the
  side of the sand where the first lamp doesn't, and on the plate, which glows hottest in the middle of a
  cell. The first lamp has the grooves of the plate shine like bronze. As a white wedge it was a gray veil.
- **In another Palette the sand has its first color, and the lamps look for theirs** (`SandColors`): of 24
  places the three with the most color that are farthest from the sand and from each other, and rather not
  yellow or green. Taken from places that are the same in all of them, they were gray in one Palette and olive
  on salmon in the next.
- **Both lamps stand right beside the picture** (`cymaticsReach`), so one corner is gold and the one across
  has the color of the second lamp. With lamps far away every line was as bright as every other, and the eye
  had nowhere to go. In the nearest corner their light levels off.
- **Between the grains of a thick layer there is more sand**, drawn with the plate. Without it a field was a
  net of black gaps.
- **It must not flash in a small window.** There a grain can't be smaller than 1.7 pixels on average, so it is
  a larger part of the picture, and when many jump at once the meters see each of them. `coarse` tells the
  shaders: they make the grains more alike, and the sand between them begins with thinner layers. And fewer of
  them jump, by the height of the window: a quarter as many at 480 pixels, and all of them from 1,000 on. That
  goes on far beyond the height where the grains are as large as they should be (640). A window that is 640
  pixels high flashed more than one of 480 when it ended there, and the tool only looks at 480. A new figure
  gets more of them than a beat, and all of those go far, or its lines would have gaps.
- **The stones aren't blended.** Each says which of the four samples of a pixel it covers (`[[sample_mask]]`),
  so their edges are smooth, the nearest is in front, and nothing is sorted. They are drawn before the plate,
  which then only fills what is left. Those deep down in a pile are left out.
- **It costs 2.7 ms at 2880 × 1800, 6.0 ms at 5120 × 2880, and 127 MB.** More than half of it goes by the number of
  grains, and that by their size, because together they always cover the same share of the plate. With grains
  half as large there would be four times as many. Drawing one is cheap as it is: a fragment function
  without the roots and without the `discard` was no faster.
- **With Reduce Motion** a figure lasts four bars, also in a Build. A beat throws the sand up half as fast, so
  a quarter as high, and a Build lifts it 0.6 times as far. The dust hops less than half as often and a little
  lower, because `FrameComposer` leaves only some of the treble and its beats. The light of a Drop comes over
  almost half a second, with a quarter of the flash on top.
- **It can run all night.** What a grain keeps comes from its number and `scatter`, and the rest is the state
  of the grains, which has no time in it. The lamps go around once in three and a half minutes and start over,
  three times as fast while nothing plays. When a window gets larger, the kernel gives the grains that weren't
  needed before a place in the figure that is there (`known`).

**Its Options.** Grains is how much sand there is and how wide its lines are. In a window of 32:9 there is no
more of it from 1.3 on. Shake is how high it jumps, on a beat and for the dust. Plate is how much the plate
glows, and at 0 it is dark metal. Symmetry adds folds or takes some away. Speed says how long a figure stays,
from one bar to four, and how fast the sand gets to its place. The figure of a Drop stays four bars whatever
it says.

### Fireworks (`FireworksVisualizer` + `FireworkShow` + the `fireworks…` shaders)

Fireworks over a city by the water, the way a photographer waits for them. Shells open on the beat, their stars
hang, bend down and burn out in a second color, and the smoke they leave is lit from inside by the next ones. All
of it is there once more on the waves, long and broken.

1. **The smoke** is drawn at a quarter of the width and height: a cloud for every shell, which is gone after nine
   seconds, and a column where its rocket went up, which is gone after five.
2. **The air** lights that smoke at the same size. Only the sixteen brightest shells count, and the first try went
   through all 48 for every pixel. A second target says how much of that light falls on the houses.
3. **The scene above the horizon** is one pass: the sky with its stars, the city, and then everything that burns,
   added on top. A star of a shell is a strip of triangles along the way it has come. Every shell is a draw of its
   own and brings its 96 bytes along, so no buffer limits how many there are.
4. **The water** shows a copy of all that, six times for each pixel. The copy is half as large, and there are two more,
   each a quarter as large as the one before.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **A shell is settled at its launch.** A rocket takes a second to the top, so it leaves before anybody knows what the
  music is like when it opens. `FireworkShow.Order` holds its place, kind, size and colors from then on, and only two
  things about it still move: how far it has come, and the beat that it opens on. In the first try rockets jumped or
  vanished in the air. `aRocketInTheAirSurvivesAChangeOfTheMusic` is the test.
- **Nothing else has a memory.** Where a star is, how bright it burns and how its smoke has spread follow from how long
  ago its shell opened (`fireworksWay`). So any moment can be drawn at any size and any frame rate. The skyline is
  drawn into two textures when the canvas or City changes, and only read after that.
- **There are seven kinds of shell.** A peony is a ball of colored stars, a chrysanthemum the same with long tails, a
  ring lies in the sky at any angle, the stars of a crossette break into crosses, a crackle ends in hundreds of small
  bangs, a palm has fourteen fronds, and a willow hangs down almost to the water. An eighth, the mine, shoots
  up from the water at once. That is for whatever nobody saw coming.
- **Palms and willows are charcoal**, so they are always golden, or whatever the first color of the Palette is, and
  they have a fragment function of their own. Their tails are grains that stay where they came off a star, and each
  burns for as long as it likes, so there are many close to the star and a few far behind it. As even ribbons the
  tails looked like noodles. A small window has fewer grains, because those of less than three pixels would crawl.
- **A shell has to look like a burst from its first frame on.** The rays of all its stars meet in the middle, and when
  they were as bright there as at their ends, a young shell was a pale disk. So a ray gets thin and dark toward the
  middle, and only the first tenth of a second is white. It is at its hottest within three frames of the beat, and
  not when it has grown. No two stars are equally bright, and some are slower to get going, or the first frames would
  show a small round moon. Palms and willows keep their inner rays, because the ends alone look like a torn wing.
- **Bass is how large the shells are and how rough the water is.** The middle says of what kind they are, how many
  stars they have, and in how many windows of the city there is light. Every house listens to a part of the middle of
  its own. Treble is how much a shell crackles. That was hardly visible, so there are fountains on the quay as
  well: four, and up to eight in a wide window. Each listens to a part of the treble of its own, and every
  spark flies as high as there was treble when it left. One can follow a hi-hat on its way up. They stand at uneven
  distances and get to uneven heights, because five alike looked like a fence. Hi-hats also set off glitter in
  whatever burns.
- **On every beat as many shells as on the last one**, two in a verse and three for 32 beats after a Drop, more in a
  wide window. The first of a bar has the largest. The first shell of a beat is a voice and the second one the
  answer: a third smaller, on the other side and at another height. Two of the same size to either side of the
  middle looked like a pair of eyes. When little goes on, every other beat has a single one, and in a waltz the first
  of every bar. A single one is larger, because it has the sky to itself.
- **Every Section has an hour**, namely blue dusk, black night or violet haze, **and two acts**, one after the other, each
  with its own colors and kinds. Without a Song Map a Section is half a minute, which is too long for one pair of
  colors. Rings are thin, and two that cross are a tangle, so there is at most one in every other bar.
- **During a Build rockets climb up and stay there**, burning and dripping over the city, two more with every beat until
  there are sixteen. The light goes, and a single shell opens on the first of each bar. The Drop opens them all, fires a
  row of mines across the water and lets the fountains shoot up. Without a Song Map there are about a dozen rockets by
  then, and none is on its way for the next beat. So rockets for the beats after that leave at once, and a beat that
  comes too soon for them gets two mines. If the Drop doesn't come, what hangs there opens on the next beats, two on
  each, and if the music stops, softly and two at a time.
- **No Drop looks like the last one.** The rockets hang in one of four formations, which take turns: two fans that cross,
  an arch, a flight of stairs, and a valley that is open in the middle. The large shell in each is of another kind than
  the last one and in another place, and there is as much light in all of them. An odd rocket and an even one always
  go up together, so a formation is whole however many there are.
- **Out of the dark of a Build shells swell** in a third of a second instead of bursting white hot (`burst`), and so does
  the light that they throw on the smoke, the houses and the water. Sixteen that are as hot as the two of any other
  beat, in a sky that was dark until then, were a flash for macOS's detector in a small window, most of all with Shells
  at 2. It said 40 of 100, and 10 is the limit. Without a Song Map a Build can take as little as three quarters of the light
  away. When a quarter of the heat was left for that, and the light on the smoke came at once, the waltz still got 12 at
  480 × 480 and 14 at 1920 × 1200, both in Violet. It takes a third of a second at Speed 3 too. When that made the
  stars swell as fast as they fly, the same Drop got 7.
- **What counts there is how dark it was before.** Violet has less light than Own at every moment of that Drop. But its
  night is a third darker and the shell in front of it is blue, so the same white and gold made it eight times as
  bright as it had been, against six times in Own. Look at Violet first after a change to a Build or a Drop.
- **The flares burn out in the shells that open from them** (`flare`). The stars are small and dim in their first frames.
  When the flares went out at once, everything over the city was gone for one frame. On a first play that came right
  after the Pulse had lit them, so the sky got bright, dark and bright again within a tenth of a second. They shrink as
  they go, because at full size they were white beads in the middle of the stars.
- **Where only the Hits lead**, rockets go up one after the other, by seconds and not by the Count, and a Hit opens all
  that are up there, six at most. After 1.2 seconds without one, or if no rocket is ready, it fires two mines as well.
  While it isn't loud nothing else opens, except for a rocket that has waited at the top for 0.9 seconds. Hits are
  rarest where a mix is loudest, though, and the loudest part of a song had the emptiest sky. So above an `energy` of
  0.55, or half of that while the app listens and has no beat yet, small groups open by themselves, softly, where the
  next beats would be if they came like the last ones, and rockets go up to four times as often.
- **What a shell throws on the smoke takes three frames to get bright, and most of it stays for as long as it burns.**
  All of it at once and gone again was close to flashing after a Drop in a small window, by macOS's detector. The sum of
  it has a ceiling, or a Drop turns all of the sky into fog of its color. From each of the sixteen lights the strength
  of the seventeenth is taken away. So one that has to go is dark by then, and no smoke goes out around a shell that
  still burns.
- **Smoke is lit where it faces a shell.** The shader takes the shape of a cloud from how much of it one sees, here and
  a little to each side. When it went by how thick the cloud was, it lit a pale plate with a bright rim behind the
  stars.
- **Nothing is taken out of the sky.** Shells burn until they are out, also with Shells at 2 and a low Speed. There can
  be 72 at a time, and with more to come fewer are fired. There is a limit of 96 puffs of smoke as well, and the oldest
  beyond that fade within a second.
- **Close by, the water shows a softer copy.** A wave there throws what it mirrors across a third of the picture, so
  pixels side by side showed places far apart, and the water boiled. How soft it is goes by how far that is in
  pixels (`kFireworksThrown`). The smoke, a quarter as large as the canvas, is read through a cubic B-spline, or thin
  columns that lean have stair steps.
- **In Own the colors are those that chemistry allows.** Those of any other Palette burn as bright and no brighter,
  because pale stars flash sooner than colored ones. The sky takes half of its color from the coolest one in the
  Palette that isn't nearly black, and no more light than a night has. From a fixed place in the Palette it was green in
  Prism.
- **With Reduce Motion** one shell opens on the first of a bar, larger than usual and at less than half the pace, and
  there are no mines. In a Build a single large rocket hangs there, and the Drop opens it. With a Song Map nothing else
  opens on that beat, and without one the shell of that bar does as well.
- **It can run all night.** Everything that moves evenly starts over after 1,024 seconds, and all of it fits into that a
  whole number of times.
- **Options.** Shells is how many go up, and with more of them each is smaller. Smoke is how thick it is, and at 0 the
  air is clear. City is how high it is, and at 0 there are only hills. Wind carries smoke and stars, to the left
  below 0.

### Mycelium (`MyceliumVisualizer` + `MyceliumGrowth` + the `mycelium…` shaders)

Three colonies of living threads on a wet, nearly black ground, lit from one side. Nobody draws the threads. Up to
490,000 tips smell what others have left behind, turn toward it and leave more, and nets, branches and rivers come of
that on their own ([Jones 2010](https://doi.org/10.1162/artl.2010.16.2.16202)). Each colony follows its own trail and
keeps off the other two.

1. **The tips take their steps** in a compute pass, and what they leave is added up in a buffer of whole numbers, one
   for each colony in a texel, because many of them can be in one place. One that is thrown far leaves a mark in every
   texel on its way, up to 60 in a step. With wider gaps the light made combs of what a Drop throws out. A second pass
   puts the marks into the trail, which spreads and fades. There are sixty steps a second at any frame rate, and six
   in a frame at most. What the tips smell is a copy of the trail at half the size, a step old, in a format of 32
   bits. They are all over the place, so most of their time goes into waiting for memory, and this halved it. The copy
   has to be taken from the middle of the four texels it stands for. Half a texel off, all threads crept toward the
   lower right.
2. **The body** is the trail without the grain of single tips. Right after a Drop there is more of that, and four more
   reads take it out, from the copy at half the size. **The rings** are a table with 1,024 distances from the heart of
   the picture, and **the haze** is a blur at a quarter of the size, for shadows and for what the threads shine onto
   the ground.
3. **The threads get their shape at the full size of the canvas.** All of the above happens on a field that is 896
   texels high at the most. Across a thread the trail falls off like a bell. So its logarithm is a parabola, and the
   root of that is a round tube with a sharp edge, however small the field is. The trail between the texels is a cubic
   B-spline, and its slopes are exact. An approximation from the same four reads showed the grid of the texels on
   every thick thread. On bare ground, which is most of the picture, nobody asks for them.
4. **`HDRFinish`** makes it glow and brings it to the canvas.

- **Each third of the spectrum feeds one colony.** The thick threads in front are the bass, the ones that branch
  around them the middle, and the hairs in between the treble. Without its third a colony gets thin and dark within a
  second. What is new in a third also runs out from the heart through its own threads, a height of the canvas in nine
  beats. That is slow because at the pace of the rings a small window flashed twice a beat, once from the ring and
  once from this. It doesn't start at the heart itself for the same reason.
- **How many of the tips a colony has** is a matter of what one gets to see: 30% bass, 40% middle, 30% treble. With
  fewer thin ones, whatever the Palette gives to the treble was hardly there.
- **The two thin colonies leave clearings**, where the eye can rest. Which places those are is up to a noise, and the
  CPU asks the same noise at 160 places on the canvas how high it is there. So the middle always has nine tenths of
  the canvas and the treble two thirds, thinning out toward the edges of a clearing. With the same heights for every
  clearing, three of the sixteen left the treble next to nothing for a whole Section. The noise is made of `scatter`,
  because `vnoise` can come out differently on the CPU. A test goes through all of them, with every place of the heart
  and three shapes of canvas.
- **Threads end by fading.** Where a thin one hardly gets over the edge, it gets lighter instead of breaking into
  dashes, and a speck with nothing around it isn't drawn at all. The haze says what is around it.
- **Every beat sends a ring of light out from the heart.** It pushes the threads ahead of it and tilts their surface,
  and it slows down on the way, so that what it covers grows evenly and no frame stands out. The rings run on by the
  time and not by the Count, which waits for the next Hit when only those lead.
- **A Build draws all of it into a knot, and a Drop throws it out to the edges.** `myceliumPull` says where to, and it
  carries the tips and their trail alike. When it only had the tips, the threads they left behind starved in crumbs.
  It is as fast as something is far out, so what is drawn in keeps its shape. In the knot the clearings grow over, and
  what is torn off outside of it isn't drawn.
- **With a Song Map everybody knows when the Drop comes**, and the knot shows it: it turns, and over the last four
  beats it winds up into a coil of less than half the size, faster and faster, and its heart gets hot. In a small
  window it hardly gets smaller, because threads are as thick there and would run into one lump: to 0.6 of its size
  800 pixels high, and to 0.84 at 480 × 480. On a first play nobody knows, so there it only draws together.
- **A Drop throws in arms.** Every tip has a place of its own between the heart and the edge to land on, so a wide
  window is as full as a square one, and how empty the middle is differs from one direction to the next. On the way
  they run together in six arms of bass, eight of the middle and ten of treble, each of which parts in two further
  out. A third of the tips is spray in between. Thrown straight, they lay side by side like the spokes of a wheel for
  five seconds. In the seconds after it the two thin colonies turn aside, one to the left and one to the right, and
  all of them smell further ahead, so what grows out of the arms branches. The throw is a force of its own, up to 22
  texels a step, and more the further it is to the edge. With the same limit for all, the edges of a large window
  stayed empty after the coil. The empty middle grows over in the bars after that, also at a low Speed.
- **A Drop is hardly brighter than a beat.** Its ring has a fifth more light and pushes no harder than any other,
  four texels a step at the most. Everything around the coil is dark, so with a ring twice as bright and a flare at
  the heart, macOS's detector had it at 55 of 100 in a small window with a low Sensitivity, and with some other
  settings above 10. The rings are also dimmer on a knot, which has all the light of the picture in one place, and
  with a Sensitivity below or above 1: at 3 every thread is bright, and a Drop after four bars of a Build was at 28%
  of a 10° field in Mono. `beatStrength` dims a Drop with Reduce Motion, when macOS is to dim flashing lights, and
  while the clock isn't sure.
- **A Drop never sends the fourth ring of a second.** On a first play it is known three or four frames after its beat,
  whose ring is on its way by then. It used to send one of its own right behind that. All rings run over the same knot,
  so with the two beats before it, half of a 10° field flashed four times in a second in the waltz. Now a Drop gets a
  ring of its own as long as that is one of three within 1.1 seconds, as in drum and bass and whatever else is slower
  than about 115 beats a minute. In faster songs the ring that is on its way gets the light of the Drop.
- **In such a song, what the Drop throws out glows on its way**, like threads under a ring, and cools down within half
  a second. It can't flash, because it goes where nothing was a moment ago. `myceliumNew` knows such places by what
  stays on the ground for some seconds. With a wider range there, the edge of the knot glowed as well, and three of the
  sixteen nets were at 23 to 28% of a 10° field. Beside a ring of its own a Drop doesn't get the glow (`thrown`),
  because both together brought two or three more patches of the knot over the limit.
- **Every four bars they grow another way**: a net around thick branches, rivers, a web whose thin threads run across,
  and a whirl. Another Section moves the heart and the light and opens other clearings.
- **It has grown before anybody sees it.** The tips begin on the lines of three nets, and `prepare` runs 120 steps,
  four to a command buffer so that whatever is on the canvas gets its turn in between. From dots all over the place it
  takes ten seconds until there is a picture.
- **The canvas gets another net each time, one of sixteen** (`Dealing` and `MyceliumVisualizer.nets`), and other
  clearings with it. Tests and `make visualizers` compare pictures, so they always get number 0. How much it flashes
  depends on where the threads are, so every one of the sixteen went through the five passages and the three Builds at
  480 × 480, those on a first play, by the Hits and with a map, and the first and the last in Mono as well. It was at
  most 13% of a 10° field in a passage, 17% in a Build on a first play and 13% by the Hits. With a map it was 19 and
  20% in two of the 96 and 17% at most in the others. The detector had 1 of 100, and the beat share in the passages was
  0.85 or more. Whoever changes how they grow or what lights them up has to do that again, and a net that hasn't been
  measured must not be dealt.
- **A canvas that grows wakes tips up.** A larger field has more of them, and the new ones start out next to living
  ones of their colony. Where they had been waiting, they drew the net of the beginning across the picture.
- **There is a margin that nobody sees**, 6% of the field. Tips that leave the picture begin again at the heart or
  anywhere. When they came back in on the other side, they piled up along the edges.
- **A highlight is as wide as the surface asks for.** Where it turns a lot within a pixel, as on every hair in a small
  window, the highlight gets wider and weaker. Without that it fell between the pixels, and the hairs had rows of
  white dots on them that crawled.
- **The dyes aren't in an array.** With one, and an index that only the loop knows, there were black stripes over the
  picture in every Palette but the visualizer's own. They came and went with how busy the GPU was. Three names and
  three calls do the same without them.
- **Speed below a half makes the steps smaller and not fewer.** Twelve long ones a second jerked, and a Drop flashed
  over half of a 10° field. Everything in a smaller step is smaller, the turns and what becomes of the trail as well.
  The rings push less too, because what one of them breaks has to grow together again before the next one, and that
  takes longer.
- **A Speed above 1 dims the rings and smooths the threads.** Fast threads nearly flash by themselves. At 3 a small
  window had a fifth of a 10° field that flashed, and now it has an eighth. In a knot such a Speed counts for less and
  less, because threads that turn around each other that fast flash the most.
- **A long Reach dims the rings and the music in the threads**, to two thirds at 2. It makes sheets of the threads, and
  all of a sheet lights up at once.
- **Without Relief there is half of the music in the threads.** A flat one has no dark side, so all of its width lights
  up, and a small window flashed twice a beat, once from the ring and once from the music that runs after it.
- **With Reduce Motion** a ring lights up what it runs over and doesn't push it, the heart stays where it is, and a
  Drop throws less than half as hard. That is too weak to open a coil, and it took ten seconds until the canvas was
  full again. So there the knot stays large, and doesn't turn.
- **In Mono and with the cover of a gray record** no color tells the colonies apart. There the thick threads are
  white, the middle ones black glass with a bright rim, and the hairs gray.
- **It can run all night.** Positions are between 0 and 1, the clearings swing to and fro and don't drift away, and
  the dice go by the number of the step.

Its Options are Colonies (with One, all of them follow the same trails, and with Two the thin ones do), Reach (how far
ahead a tip smells: fine nets or few thick threads), Wander (how much a tip goes astray) and Relief (how round and
high the threads are, and above 1 how low the light comes in).

All of it needs 154 MB, and 2.3 ms at 2880 × 1800 or 4.4 ms at 5120 × 2880. The tips, the threads at full size and
`HDRFinish` take about a quarter of that each, and most of the rest goes to the trail, the body and the rings.

### Ink (`InkVisualizer` + `InkHand` + the `ink…` shaders)

Watercolor on wet paper, and the first picture here that is bright. Five brushes paint it, each hears a part of
the spectrum of its own, and the water carries off what they leave. Old strokes sink into the paper and fade, so
the page is never full. The water is real: it is simulated 60 times a second, and pushes into it are all that
moves the paint.

1. **`InkHand`** is the CPU half and a pure value. It takes the uniforms and the bands of a frame and gives back
   steps of 1/60 s, none or several, each with what pushes the water and what falls onto the paper.
2. **The water** is Jos Stam's _Stable Fluids_ (1999) on a grid of 216 cells across the shorter side. The
   velocity carries itself along, is pushed, gets back the eddies that the grid loses, and then the
   pressure takes out whatever would pile up. The pressure begins with what the last step found, so 16 looks at
   it are enough, and a kernel does two of them at once.
3. **The pigment** is two layers of half floats, after Curtis et al., _Computer-Generated Watercolor_ (1997).
   `wet` floats in the water and `stain` has settled. A layer doesn't hold a color but how much red, green and
   blue it absorbs. One pass carries the wet one along, lets it creep into the paper and settle, fades the
   other, and then draws the marks on top. Water runs further along some fibers than along others, so an edge
   that has spread isn't smooth.
4. **The picture** is one pass at the size of the canvas: the paper, and on it both layers by Kubelka and Munk.
   So blue over yellow is green, as with paint, and not gray, as with light. It ends with `mildRed` and
   `dithered` and not with `HDRFinish`, because nothing here glows.

- **Every beat is a surge of the water, and a blot of pigment falls into it**, large on the first of a bar. The
  brushes go faster, press harder and have more on them at the same moment. The surge is most of what one sees
  of a beat, because it moves the whole page at once and darkens none of it: three wide eddies turn the sheet,
  and a full Pulse makes the water run nearly ten times as far as between two beats. A blot falls into its own
  water, which pushes away what was there, so it has a dark middle and a clear rim.
- **A brush says which way the water goes, and the Pulse how fast.** The water used to go as fast as the brush, and
  brushes go at the tempo. So a slow song hardly stirred it, and in drum and bass a beat was five small spots on
  a page that stood still. Now a beat also pushes more of the water around the brush.
- **A brush in a tight loop pushes less.** Otherwise it makes a narrow whirl that turns several times a second, and
  whatever is in it flashes: on more than half of a 10° field at the top of Speed. The push is held to
  what makes the water turn at most 0.7 times a second there, with Flow and Speed counted in. To hold whirls back in
  the shader works as well, but gave every stain an edge like a saw.
- **Brushes that are close together share their push** (`InkHand.shared`). When each pushed as if it were alone, two or
  three side by side made one wide jet. On a beat it carried whatever lay there a fifth of the page along, and back on
  the next one. That folds the paint into thin stripes, and every one of them that passes a place turns it dark and
  light once more. The waltz flashed that way on a third of a 10° field after its Drop, with every Pulse at full strength,
  and now it does on 3%. One brush alone doesn't: with a limit on how fast it may push, the page flashed as much as before.
- **The wide eddies do more of the work instead**, because they may be fast. Whoever wants a stronger beat should look
  there first, but there are two things to keep. In a Build, on the Drop and for the 0.8 seconds after it they are
  calmer, or the petals of the flower fray. And with more Flow they don't turn any further, or the page flashes at its
  upper end.
- **Four brushes are wet and the fifth is a dry fan.** They hear the spectrum from the bass, which has the
  widest of the wet ones, to the treble. How loud a band is decides how wide and how dark a stroke gets. The
  treble was a wet brush as well at first and went under in what the others left. Now it leaves scratches that
  settle at once, and every hi-hat flicks flecks from it. It has a color from the other side of the wheel.
- **Where no beat comes the bands lead.** Without a Beat Clock only a Hit makes a Pulse, and in a loud and busy
  part there can be none for a quarter of a minute. Those parts were the palest of a song. So when no Pulse has
  come for about a second, the brushes and the water go by how loud the bands are. A stroke has no accents then,
  and the paint on a brush runs low now and then instead.
- **The pigments change every two bars**, to the next set on the color wheel. What is on the page mixes with
  what comes, and with sets from opposite sides it went brown.
- **A Build is the densest part of the page.** The brushes come halfway together and go more than twice as fast, so
  they paint over each other, and what they leave stays. When they came closer than that and the page cleared all
  the while, a Build was the palest and stillest part of a song. With a Song Map the page clears in the last
  three beats, and everything holds its breath for the last beat and a half. Without one nobody knows when those
  are, so the Drop itself washes off what is still there, and spares the strokes that are falling.
- **On the Drop a flower opens.** All five brushes let go of the middle at once. Each throws a long stroke to the
  edge and two short ones beside it, in a color of its own. A stroke is as wide as its band is loud. No flower is
  like the one before: each sets out in another direction and bends to the other side, by more or by less, and its
  petals aren't equally far apart. Another Section is another gesture: loops, long waves, petals or wide eights.
- **The thrown strokes are calligraphy, and it took six things to get them there.** They thin out from a seventh
  of the way on, and the brush leaves the paper before it has stopped. When it stayed down it crept along the edge
  and every arm ended in a hook. Toward its tip a stroke gets paler and stays wet. When the tips were dark and
  dried at once, they stood there like pins after the rest had gone. The brush pushes the water along its long
  stroke, at less than a tenth of its own speed. When the water kept up with it, the thick beginning of a stroke
  was carried to the edge and lay there as a blob. Only a little clear water wells up under them (`gush`), because
  more of it blew the middle of the flower into one smooth gradient. And they have five of the seven colors,
  picked so that no two that make black lie side by side.
- **Fast water takes the last of a stain along** (`inkMoves`). Pigment stays where it dries, and that is what makes
  a slow stain look like one. But a film that is swept away left a strip of its thin end behind at every step, and
  those were a net of fine lines wherever a Drop had been.
- **The loops are ovals that lean further with every turn, and the hand isn't steady.** Circles lay on each other
  as if a pair of compasses had drawn them.
- **A wet stroke goes on from where the water has carried its last step**, not from where that was put down
  (`inkMarkVertex`). Otherwise every step left a rung, and a fast stroke in moving water had a ladder along its
  edge. A brush that goes with the water covers little new paper that way, so it gives up to twice as much ink.
- **The hairs of a brush need room.** Where a stroke is narrow there are fewer of them, and at its tip none.
  Finer than a texel they were a dotted line.
- **The eddies that the grid loses come back over five cells** (`kInkEddy`). That is vorticity confinement. Over
  the neighboring cells, as in the textbooks, it makes whirls as small as a cell, and the edge of every stroke
  was a saw.
- **A dried stain has a darker rim**, as on real paper, where the water runs to the edge while it dries and
  takes pigment along. The last pass makes it: a spot that has more pigment than the four around it gets some
  more (`kInkRim`). Only `stain` has it, so a stroke gets its rim as it dries. The same pass has pigment lie in
  the valleys of the paper, and more of it on some fibers than on others, so that no wash is a flat color.
- **Nothing flows in from beyond the page.** Clean water would come with a straight line in front of it. So
  close to the edge what flows inward is held back and turned aside by some noise, or whatever lies there would
  be drawn out into stripes at right angles to the edge. And a step reads the edge itself out there
  (`inkSampler`). With nothing there, the outermost texel was nearly dry all the time and collected pigment in a
  line around the page.
- **The paper holds back fast water** (`kInkHold`). That is the other thing that keeps whirls from flashing, and it
  makes the page the same at 30 and at 120 frames a second. Keep it, whatever else changes.
- **The page doesn't fill up**, because what has settled fades to a tenth within ten seconds, and up to six or
  seven times as fast where a lot of it lies. Half floats would round so slow a change away, so chance does the
  rounding.
- **The dry brush draws stripes**, eight or ten hairs side by side, and nothing measures
  [that](#stripes-that-stand-still). By a rough estimate a loop of them covers a twelfth
  of the page, and there are seldom more than two that haven't faded. They stand still.
- **The first fifth of a second paints a page.** `InkHand.rehearse` has five seconds that nobody has played, in
  steps three times as long. They are drawn eight a frame, as a time-lapse, because all of them at once would
  cost a frame. At any frame rate that is 480 steps a second and never more than 24 in one frame
  (`InkVisualizer.steps`). After a frame that came very late, more would make the next one late as well.
- **Another Palette, or another cover, is another sheet.** A page keeps its colors for ten seconds and more, and
  those of the last song's cover would be on it for as long. So `InkVisualizer` keeps the last five seconds of
  steps without their colors, clears the page once the Palette has settled, and paints them again.
  `CoverPictureTests` holds every visualizer to that.
- **A Palette's colors become pigments** in `InkHand.Paints.pigment(of:)`: what a color lacks is what its
  pigment absorbs. Each absorbs something of everything, as real ones do. Without that floor the pure green of
  Prism stayed the color of a screen. White and pale colors become a thin gray wash, or there would be nothing to
  see. Own has seven sets of six, close to real pigments.
- **When the window changes its shape the page stays where it is.** While only the longer side changes, it moves by
  whole texels (`inkCarryFragment`), because a filter would sharpen the picture again on every frame of the drag.
  Where there is new paper the old picture ends along a line that wanders, and not along the old edge. The
  brushes are put down at their new places, or each would draw a bar there.
- **In silence the painting stays**, and goes on at the pace of somebody who has time. It fades at a seventh of
  the speed. Two brushes draw long lines that swell and thin out, now and then the large one lays a pale wash
  over them, and the pigments change every 14 seconds. The busiest twentieth of the picture changes by 2.5 to 4%
  within a second, after half a minute as after five.
- **With Reduce Motion** everything goes by half of the Pulse: the push of the water, the brushes and the blots.
  `FrameComposer` leaves a quarter of it and `InkHand` takes twice that. It has to happen in one place. When the
  push was halved once more, there was no beat to be seen.
- **Where only the Hits lead** no movement goes by the Count, which waits. The brushes go on at the tempo, and
  every Hit is a surge.
- **It can paint all night.** The way of a brush is a `Double`, and everything random goes by a number that
  starts over.
- **Options.** Flow is how far the water goes. It ends at 1.3 and can't get past that together with
  Speed either, because then the page flashes and is a few huge slabs. At 1.4 a Drop after a Build of
  only four bars was at 27% of a 10° field. Swirl is how many curls there are and how frayed the edges
  get: at 0 the paint runs like silk. Pigment is how much is on the brushes, and Paper how rough the
  sheet is and how much pigment lies in its valleys.
- **What it costs**: 0.7 ms of GPU time at 2880 × 1800 on an M6 and 1.4 ms at 5120 × 2880, and
  142 MB. The two layers have two thirds of the canvas's pixels a side, at least 720 on the shorter one if the
  canvas has them, and never more than 1,200, because wet paint has nothing sharper. The water costs the same at
  any size. While a page is painted a frame has eight steps at 60 frames a second and costs that much more, for a
  fifth of a second at the start and two thirds after another Palette.

### Ferrofluid (`FerrofluidVisualizer` + `FerroPool` + the `ferro…` shaders)

A pool of black liquid over a magnet that the music feeds, seen up close. It stands up in a lattice of spikes, the
bass in the middle and the treble at the rim. The liquid itself is black, so all one sees of it is what it mirrors:
two colored lights that go around the pool, sharp lines on the spikes and long images on what is flat.

1. **`FerroPool`** is the CPU half and a pure value: the magnet, the lamps and the camera. It takes the uniforms and
   the bands of a frame and gives back a `Frame`, which the shaders read as `FerroFrame`.
2. **`ferroCells`** works out how high each spike is, one texel for each in a table of 96 × 96.
3. **The world** is one pass with a depth buffer and four samples per pixel: a hexagon for every spike, bent into
   shape in the vertex stage, and then the pool as far as one can see, with the lamps behind it. Late in a Build a pass
   at half the size comes first, with the spikes upside down, as the pool mirrors them.
4. **A depth of field**, at a third of the size: `ferroShrinkFragment`, `ferroLensFragment`, which makes a disk of every
   point of light, and `ferroFillFragment`. `ferroFocusFragment` puts it over what isn't sharp.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

How it is made:

- **There is no texture of heights.** `ferroSurface` adds up one curve for each of the three spikes around a place, so
  it knows the height and the slope exactly at any size, and roughly how much the surface bends. The vertex stage asks
  it where a point is, the fragment stage what it mirrors. Normals out of a texture are as coarse as its texels, and a
  mirror shows every one of those.
- **Two meshes, and both have 30 sides.** The spikes near the camera have more rings than the others. With fewer sides
  as well, the two didn't meet along the edge they share, and one saw through the liquid.
- **The lamps are worked out along the mirrored ray.** Five stand around the pool and a wide cloth hangs above it.
  How much a surface bends says how far apart the rays of a pixel go, and a lamp gets as soft as that. Hence the thin
  lines on a cone and the calm images on the pool, both without a dotted edge.
- **The key light is a wall behind the camera**, with one of the two colors on either side. A steep spike mirrors
  what is level with it, so that is what gives it a body. A tall one mirrors it over the heads of the others
  (`clear` in `ferroLiquid`). With lamps only, a spike was a few lines on black, and the tallest was the dullest.
- **The cloth has the colors of the lamps at its ends, and only the liquid between spikes mirrors it** (`canopy`). It is
  what one sees there. On open water its image was a pale smear over half of the near pool, so that stays black, and in
  a quiet part the cloth is nearly dark.
- **The edge of a spike may be no brighter than what stands behind it.** A mirror seen at a flat angle shows what is right
  behind it, and the lamp there came out brighter than the lamp itself, in one or two samples of a pixel. That made
  a dotted outline, which looks like a mistake of the depth of field and isn't one.
- **The pool pass and the mesh have to agree** about everything on what is flat, the mound under the spikes included,
  or one sees where the mesh ends. The last hexagons are empty ones, because a spike reaches into those around it. The
  pool pass draws the lamps as far down as they glow. An edge at a fixed height was a seam in wide windows.
- **The camera is focused on the spike in the middle**, and more is sharp in front of it than behind. The ring around it
  comes toward the camera as it grows, and its front spikes were the blurred ones.
- **What is sharp keeps out of the blur.** `a` says how unsharp a pixel is, and the small picture is weighed by it.
  Otherwise every spike in focus had a halo. Along its edge a pixel is partly spike and partly the lamp behind it, and
  `ferroFocusFragment` leaves such a pixel as it is.

What the music does:

- **Every band has its ring.** The pool is as wide as the window, so the treble is in the picture in a square one as
  well. In a very wide one there are more spikes and not longer ones, and the lamps stand farther away (`room`), or the
  last spikes would be behind them. The spikes in the middle are twice as far apart as those at the rim.
- **No tip leaves the picture.** `ferroCeiling` knows how high a spike in its place may stand, and what would be higher
  grows less and less.
- **Every beat sends out a wave.** All spikes jump a little at once, and a ring of it runs to the rim, fast at first.
  The colored lamps flare, and they and the lattice turn by a bit. The waves have ages of their own and not the
  Count's phase. Where only the Hits lead the Count waits, and a wave would stand still with it.
- **What a beat pushes is added up exactly.** `u.beat` has been falling since the beat, for longer at 30 frames a second
  than at 120, so `FerroPool` takes that back out before it uses it. Without that the lamps went around faster at 120.
- **A quiet part is an island** of spikes in open water, with the camera a little closer (`quiet`). The Energy takes some
  seconds to say that it is one. The bass is gone at once, so that counts too.
- **A Build draws the liquid to the middle**, the rim first, where it piles up into one spike, into three, or into one
  with six around it. The rest runs toward it in low swells, which break the images of the lamps, or a wide window would
  be empty. With a Song Map a crown comes up around it toward the end. Without one a Drop comes at about
  half of `build`, so the figure is finished by then. Every beat stretches it.
- **Spikes have a mirror image only when the pool around them is flat**, so from 0.7 of `drawn`. Before that the spikes in
  front cut it into blades and fins, and between two that stand close it showed as pale discs. `mirrors` is
  exactly 0 the rest of the time, and there is no such pass then.
- **On the Drop it falls and all spikes come up in one wave with light in it** (`shine`). The Drops take turns: one
  wave comes from the middle and the next two from either side. Behind it the lamps come up, for some seconds a bit
  brighter than usual. `sinceDrop` may go back a little when a position in the song is corrected, and that isn't a
  Drop.
- **Every Section has another shot, other lamps and other colors.** There are three shots, one of them from above, and
  three kinds of lamps: panels, tubes and rings. It takes nine Sections until a shot has the same lamps again. The
  brightness is evened out for every pair of colors, because a blue lamp is darker than an orange one.
- **Lamps and colors change in one step, with a Drop or without one** (`isCut`), and only the camera glides. A fade of
  the colors went through gray on the very beat that counts. A tube on its way to a ring was a wide pill, and that
  flashed: on 30% of a 10° field in Mono with Lamps at 1.6, where the step makes 16%. Only another Palette or another
  cover fades in.
- **By the Hits nobody knows of a Drop, but one hears the bass come back** after a quieter stretch (`Rise`). That makes a
  smaller wave and goes on to the next `scene`. It compares the bass with its average over the last six seconds. When
  the visualizer has just come on, that is the average since then, so it hears most of those that come a few seconds
  later. The Hits also make a Section every 30 seconds, whatever the music does, and that counts only when the last
  change is 45 seconds ago. In a loud part without Hits slow waves run through the spikes and the lamps go around by
  themselves (`lonely`).

What keeps it from flashing:

- **A Drop begins dark.** It comes out of a Build that has drawn the light in, and the camera takes the lamps and their
  images through the picture. So the lamps behind the pool begin at 0.4 and need two seconds (`behind`), the light in
  the wave needs 0.3 (`shine`), and a beat pushes the lamps less for a second and a half (`sweep`). With a brighter
  start and no ramp macOS's detector saw flashes in a 32:9 window, up to 16 of 100, and 10 is the limit.
  `make visualizers` doesn't ask it about a window that wide, so after a change here do that yourself, while nothing
  else uses the GPU. Without `sweep` a square window flashes on 12% of a field in place of 8%.
- **The ripples of a beat stay small when Pool goes up**, and get smaller at a low Speed. They bend the image of a lamp
  on the open pool, and it blinked near the camera, above all when the lamp hardly moved on.
- **Lamps above 1 leaves the cloth and the light of a Drop as they are.** The spikes at the rim rise in front of the
  cloth's image and made that flash.

The rest:

- **The lamps start at 0.8 of a radian** (`lamps`), where the picture is about as bright as on average. From 0 it was
  40% brighter a second after coming in than later. On its first frame everything is where the song has it, the bands
  included.
- **In silence the pool breathes**: low spikes that rise and sink in slow waves.
- **With Reduce Motion** the camera stands still in the first shot, for a Build as well.
- **It can run all night.** Whatever travels is a `Double` and starts over after a full turn.
- **Options.** Spikes is how high they are. Pool is how much of it is open: at 0 there are spikes up to the edge of
  the picture, and at 2 they are an island in moving water. Lamps is how bright those are. Film is a film of oil,
  whose colors take over from those of the lamps, as in a soap bubble. At 0 the colors are only those of the Palette.
- **What it costs**: 2.4 ms at 2880 × 1800 on an M6 and 6.5 ms at 5120 × 2880, and 115 MB with the canvas. The
  depth of field is about a sixth of the time. Fewer lamps, a coarser mesh, or two samples for a pixel in place of
  four, saved next to nothing.

### Pulsar (`PulsarVisualizer` + `PulsarChart` + `PulsarColors` + the `pulsar…` shaders)

The last eighteen beats as fine lines on black, one behind the other, in the manner of the plot of the pulsar
CP 1919 that everybody knows from a record sleeve. What is flat is dark, what rises shines, and every line hides
what is behind it. It is the calmest one, for quiet music, and the one to read for lines that are neither thinner
than a pixel nor a flicker.

1. **`pulsarShapeKernel`** works out how high every line is at every column, and its light. A point costs some
   lookups in [the past of the spectrum](#several-passes-light-and-the-past) and some noise. There are at most
   74,000 of them with the usual 72 lines, however large the window is.
2. **The lines** are drawn from the last to the first, each as a strip along its curve and black from there down to
   where it would lie without any sound. The strip only says where a line can be. Its pixels work out how far they are
   from the curve, so there are no samples and no depth buffer.
3. **`HDRFinish`** adds a little glow and brings it to the canvas.

- **The lines stand still, and the music runs back through them**, like paper through a chart recorder. The paper
  doesn't run evenly: every beat pulls it on by four lines, and then it all but rests. That is the beat, more than the
  light is. `PulsarChart` keeps a mark for every quarter of a line that the paper has moved, so each line knows
  which moment it shows. It is always a whole number of lines to a beat, so a beat always lies between the same two
  lines, and a line shows the loudest of all that falls between it and the one behind. Without that a hi-hat got lost
  between two of them.
- **Light runs back through them on every beat**, as a ring from the middle of the front line. The first beat of a bar
  is in color and stays so until it is out of sight, so one can count the bars that are in the picture. It takes three
  or four lines, and never more than five, however many there are to a beat. Whoever picks Pulsar in the middle of a
  song gets the bars that have been in color as well.
- **Where only the Hits lead, a bar is a guess**: it ends with the fourth Hit, or with the next one after four and a
  half beats, or after six beats without any. There are few Hits in the loudest part of a song, four in twelve seconds
  of the house after its second Drop. While every bar took four of them, the front had no color for most of that time.
- **Each third of the spectrum has a place and a shape**: wide hills of bass, crags of the middle, needles of
  treble. Which place that is depends on the Section. The bass stands in the middle, or on both sides of a valley,
  or on the left of a slope that ends in the treble on the right. The next Section also has another accent: orange,
  blue or rose. Both are written on the paper, so the old arrangement travels away and the new one comes after it. A
  bar has one accent and never a mixture of two.
- **A break gets all of the width.** Many have no hi-hats and no kick, and there was nothing where they would stand:
  a gray lump on the left, or two towers with a hole between them. So the paper also knows which part of the spectrum
  had something in it (`part`), and that part is as wide as the whole one otherwise. It takes over a second to
  open and a quarter of one to go back.
- **A mountain has to last.** Hills and crags stay for a beat, which is four lines, so one sees the same mountain on
  all of them. When they changed twice as often, no two lines had their peaks in the same place. The middle of the
  picture was a net then, and nobody could follow a single line in it.
- **A line as large as this shows every corner.** `bandAt` and `bandAgo` go straight from one of the 64 bands to the
  next, which is a corner every 15 to 25 pixels. So `pulsarHeard` puts a cubic B-spline through them, which takes two samples
  in the place of one. The crests are rounded, and what is as loud as it gets comes to rest gently and not at a limit.
- **Loud and quiet parts differ on the paper.** Every line knows how much was going on in the song when it was
  in front (`loud`), and its height and its light come from that. The bands don't say it, because the automatic gain
  lifts those of a break to where those of a chorus are. The next loud part then rises out of flat ground, and that
  is all one gets of a Drop where only the Hits lead.
- **A Build is a skyline.** The camera sinks to the height of the lines and the dark comes from the back. From a third
  of `build` on it also comes close, and with a Song Map, where `build` gets to 1, the last seconds are a few lines
  from one side of the picture to the other, a third higher than usual. At first it only sank and went dark, and what
  was left of a Build of eight bars was a small gray lump in the middle.
- **On a Drop** the camera is up in the very frame, and only the rest of the way swings. When it flew there, the ridge
  was above the top edge for its first moments, and hid the lines behind it just when they light up. The dark goes in a
  tenth of a second. The light of the Drop comes up as fast, is at the last line after 0.4 seconds, and has faded to a
  third after one. In front a ridge rises in the accent of the new Section. It takes eight lines, and it is on the paper
  too, so it travels away for the next four bars, and is the only thing that doesn't turn gray on the way.
- **In silence it records the star itself**: a few peaks in the middle and flat lines on both sides, as on the sleeve,
  at less than half the pace. When the music begins, that runs out at the back.
- **The accents have to differ from the lines, and that depends on the Palette.** The lines get what all colors of a
  Palette come to, but pale, and the accents are the three that are furthest from that and from each other
  (`PulsarColors`). With fixed places in the Palette, Ocean had blue ridges on blue lines. In Mono there is nothing
  to pick, so the lines of a bar are 1.4 times as thick as the others, and brighter at the back. They can't be the
  brightest in front, because thick white lines flashed on up to 66% of a small window.
- **A steep stretch of a line has less light than a flat one**, as with the beam of an oscilloscope, which leaves
  less where it goes faster (`beam` in `pulsarLineFragment`). It looks finer, and it is what keeps the picture from
  flashing. Peaks change places with every line that the paper moves. Without this a small window flashed on up to 47%
  of a 10° field, and on 75% with Height at 2. Don't take it out.
- **In a dark picture little light is a lot**, at least for macOS's detector. At a low Sensitivity the light of a Drop
  was most of what there was to see, and in Mono the detector said 81 of 100 where 10 is the limit. So that light and
  the ridge get smaller with the Sensitivity, in proportion, while the mountains only do so by its root. At 0.2 the
  detector says 1.5 now, and there still is a picture.
- **Lines are stripes**, and more than five bright ones side by side can bother people even if nothing moves. Nothing
  in `make visualizers` measures [that](#stripes-that-stand-still). What counts is whether they
  differ by a tenth of white. So only the lines in front are white, and all peaks behind them are just below that
  tenth, however high they are. That way one can follow the beats to the last line, and the only ones that stand
  out there are the bars. More than five that stand out by a tenth cover 7 to 13% of the picture as a rule and
  25% at the worst moment of the test songs.
- **The ends of the sliders cost light** (`PulsarChart.light`). A small Height is the hardest, because then
  nothing hides anything and the picture is nothing but stripes: it was 49% with Height at 0.3 and Tilt at 1.3. A high
  Speed has a dozen lines to a beat with the same mountains on them, and was 32%. So Height below and above 1, Tilt and
  Sensitivity above 1, and Speed above 1 all take some light away. At none of their ends it is more than 26% now.
- **Where only the Hits lead**, the Count waits for the next one, and the paper goes on at the tempo without it. Every
  Hit gives it a push that is used up after half a second. When the clock finds the beat, the paper gains a little until
  the beats fit again, and it never runs back.
- **With Reduce Motion** the paper runs evenly and slower, no beat pulls at it, and the camera stays where it is.
- **It can't go as slowly as one likes.** There are 32 beats of music in the past, so that is as far as Speed gets: the
  picture never shows more than 31.
- **What is the same for a whole line isn't `flat` in `PulsarStrip`.** With `[[flat]]` an M6 with macOS 27.2.1 left out
  stretches of some lines, other ones in every run. `[[center_no_perspective]]` and a rounded number do the same
  without that.
- **It can run all night.** The noise goes by the beat that a moment had. That starts over after 1,024 of them, and the
  noise with it, so there is no seam.
- **It costs less than Night Drive**: 0.8 ms at 2880 × 1800 and 1.9 ms at 5120 × 2880. It has 95 MB at 2880 × 1800, the canvas included.

Its Options: **Lines**, how many there are, which show the same beats finer or coarser. It is fifteen to twenty-two of
them, because a beat always takes whole lines. **Height** of the ridges; **Tilt**, from low over the lines, where they lie
close together, to further up, where they are spread over more of the picture and the ridges are lower; and **Color**,
from none at all over the first beat of every bar at 1 to all the peaks at 2.

### Kaleido (`KaleidoVisualizer` + `KaleidoScope` + `KaleidoColors` + the `kaleido…` shaders)

A mandala that grows by one ring of petals a beat. New light gets in at a few lines around the middle, and everything
there already is moves outward. It is video feedback: every frame is the last one, a little larger, with a little more
in it.

1. **`kaleidoStepFragment`** makes the picture one frame later. It reads the last one a little farther in and adds the
   light of six figures. A figure is a closed wavy line around the middle that stays about where it is while the picture
   goes past it.
2. **Its mipmaps**, because near the middle many of its rows share a pixel.
3. **`kaleidoShowFragment`** folds it into a circle and gives it its colors, the heart in the middle and the light on
   the spokes.
4. **`HDRFinish`** makes it glow and brings it to the canvas.

- **The picture is not kept the way it looks.** Its columns are the angle within half a fold and its rows the logarithm
  of the distance from the middle, 384 × 5230 of them whatever the canvas has. Growing is a move along the rows there,
  and turning is nothing at all, because only the third pass has to know. On the canvas both are another blur with every
  frame, and after a second nothing sharp would be left.
- **Rows and columns are equally far apart with eight folds and with no other number.** So the third pass reads the
  picture with a gradient for each of the two. One mipmap for both left teeth on the edges of the petals with four folds
  and made them soft with sixteen.
- **Its channels are four lights and not three colors:** bass, middle, treble and what is around the heart. The Palette
  comes in on the way to the canvas. So another one is there at once, in what is old as well, and so are the colors of
  another Section.
- **`KaleidoColors` has five colors for every Palette**, and a Section decides which light gets which. For Ember, Ocean,
  Violet and Mono the places on the circle are picked by hand. Fifths of it always hit the beige or the gray stretch
  that most of them have.
- **Where there is little light the color is another one**, a darker and a cooler one, as in a painter's shadows. Gold
  goes to a dark wine, magenta to plum and teal to deep blue (`dim`). With only less light in it gold is brown and teal
  is gray, and that was a quarter of the first look. A Palette without hues only gets darker.
- **Where two lights are on top of each other the stronger one decides** about the color, because the sum of gold and
  blue is gray. It must not do so too sharply, or the border between two dim ones is as hard as torn paper.
- **Each third of the spectrum is a figure.** The bass is the large petals, the middle the flower inside of them and
  what the corners are made of, and the treble the filigree around the heart and the lace on the edges of the others.
  The louder it is, the farther a figure swings and the brighter it is. Each turns its waves at a pace of its own. Paces
  that have a common multiple brought the same picture back after thirty beats.
- **One figure is on the edge of the canvas however wide that is.** It is there while the picture falls inward and in a
  Build. Without it a window of 32:9 had nothing at its sides then, because nothing comes from the middle. In a Build
  the lines in the corners are brighter as well. Both get dark again in the two beats before a Drop that a Song Map
  knows of.
- **A wide window needs four more things.** What has come far is old and has faded, so the light goes up with the
  distance, more of it beyond the corners of a usual window. What falls in over the edge of the picture goes on like its
  last row and gets darker, or every line there ends in a cut. While a Drop throws the picture outward, the figure on
  the edge brings nothing and what is far out fades (`farFade`), or both sides of the window light up at once. macOS's
  detector gave that a 40 out of 100. And a window more than about four times as wide as it is high shows all of it
  smaller, because the picture ends there.
- **A petal is what a figure leaves behind in one step.** `KaleidoScope` counts steps, one for each beat, and most of a
  step happens in the first tenth of a second. What goes past a figure then is bright, and it gets darker toward the
  next beat. So the edge of every petal is where a beat was.
- **A ring can begin in the middle of a frame.** What crosses the figure before and what crosses it after that are two
  amounts, each with its own level. With one level for both there was a black hairline around every petal.
- **A line is drawn along the whole way that the picture moves in a frame**, as an integral and not as a dot at its end.
  A beat moves the picture by forty rows in a frame and a Drop by some two hundred, and dots with gaps between them
  flicker. It also makes the picture the same at 30 and at 120 frames a second.
- **A figure fills in one direction only.** One that swings back would fill everything twice, with a second edge next to
  the first. For the same reason the bass swings back slowly.
- **What bends the picture on its way ends at the mirrors.** Whatever goes across one comes out as a row of boxes along
  it.
- **The song decides more than the beat does.** During a Build the picture nearly stops and the figures draw together.
  If a Song Map says when the Drop comes, the last two beats pull everything into the middle, no deeper with more Speed
  or Zoom than without. A Drop throws the picture three and a half steps outward in two tenths of a second, and for the
  next four bars it falls inward. The treble is then drawn on the outside, or its light would be gone before anybody
  sees it. Another Section has another number of folds, other waves and other colors, and they spread from the middle.
  With neither a Drop nor a Rise they take a seventh of a second to the edge of a square canvas (`usualFront`). At three
  times that pace it was a flash with four folds. With a Drop they are there after 0.04 s and with a Rise after 0.07 s
  (`riseFront`), together with the throw. It takes thirty Sections until one comes back.
- **A Drop has to be brighter than its Build**, and with a Song Map it was the darkest moment. Three things are there
  for that. The throw goes far enough to get what the Build has drawn together out to the edges. For six beats the
  petals have more light and stay bright to their ends (`surge`), and the throw begins a new ring, because on a first
  play the Drop is known a tenth of a second late and the ring of that beat is halfway to its dark end by then. And the
  light of a Build is about the same for every set of colors (`buildShare`), because nearly all of it is one of the
  five, and teal and gold made it twice as bright as azure. In every Palette the Drops of the test songs now get to at
  least one and a half times the light of their Builds.
- **A Drop doesn't begin with its fastest frame** (`thrown`). It takes two frames to get going, or the Drop of the waltz
  with a map is a flash of a single frame.
- **All thirty have about as much light.** The six sets of waves fill more or less of the picture, and `Look.light`
  makes up for that. The five sets of colors differ more: large petals in gold made a Section half as bright again as
  blue ones, and the same song was 22% brighter after ten minutes. So `KaleidoColors.lights` weighs the five by how much
  of the picture each has and gives every set as much as they have on the average. Whoever changes a color doesn't have
  to do anything for that. Whoever changes a figure has to measure the shares again.
- **With a clock the light fades by the way that the picture goes**, and hardly by the time. Most of the way is in the
  first tenth of a second of a beat. When the light went on fading after that, all of the canvas got a third darker
  between two beats.
- **Where only the Hits lead**, the picture creeps on at the tempo and every Hit gives it a push. A ring begins with a
  Hit unless the last one has only just begun. Hits less than half a second apart push less. With the whole push for
  each, the snares before a Drop in the drum and bass had 28% of a 10° field flash in Mono.
- **By the Hits the loudest part of a song can be the darkest**, because it often has the fewest of them. Three things
  are there against that. After a second without a Hit the picture goes faster by itself. Its light lasts by the way
  that it goes there as well. And `energy` leads: what is quiet draws together and gets darker, as in a Build.
- **That is only so where nobody listens for the beat** (`u.listens`). Where somebody does, the Energy of a loud song is
  about a half until the first Reading hears the drums. Every song began in the dark for that.
- **Silence is not quiet music.** What the figures don't hear is made up for by light of their own, or a canvas without
  music would be nearly black.
- **There is no Drop by the Hits.** Where the bass comes back after a quiet part (`u.riseHit`), the picture is
  thrown two steps outward, into the next look. The throw goes slower than after a Build (`risePace`), because the
  figures are drawn together less and leave light all over the canvas. The same goes for a Drop without a Build,
  which a song has on a first play whose bass first comes in after a while. After a Build of only four bars the
  figures are half drawn together, so there the throw is something between the two. When it was a whole one, macOS's
  detector said 44. The first Hit after a break begins a Section, and the Rise follows a moment later, so whichever
  comes second within twelve seconds brings no other look.
- **Nothing large may go past too often.** What flashes here is not a light that goes on and off but petals that move
  past, and the waltz at 140 beats a minute is the worst. So a beat never makes the picture larger by more than
  `longestStep`, what Speed has above 1 counts for half and in the growth for a quarter, and the larger the steps, the
  Trails or the Sensitivity, the less light each petal has. A petal gets nearly dark toward its end, but with long steps
  it doesn't, because then there is one petal on half of the canvas. Gold and teal are as dark as they are because of
  it, and so is all of Mono. Before that, up to 42% of a 10° field flashed in Mono with long Trails. Now it is 22% at
  most, over all sliders and Palettes.
- **A Drop on top of a Build is where it flashes most.** The rings of the Build are thin and many, and all of them go
  past the same places within a few frames, so they fade on their way out, more with long Trails and high Sensitivity.
  Without that 37% of a 10° field flashed in Mono. In a Build the beat gets as dim as the picture, or the picture swings
  by half with it. The light of a Build lasts equally long whatever Trails say, because the figures stand still: with
  short ones it was nearly black after every beat, and with long ones brighter than the Drop. While the picture falls
  inward every petal has a quarter less light, because there are more of them. And the breath before a Drop is no deeper
  with more Speed or Zoom, or half of the canvas goes one way and then the other.
- **macOS's detector goes by how dark it was before the Drop** and by how much of the Drop is in one frame. So whoever
  changes the light of a Build or of a Drop has to ask it with every slider at its ends and in between, with and without
  a Song Map, in our own colors and in Mono, at 480 × 480 and in a large window. The hard cases were the waltz at 51 s
  with a map in our own colors, with Speed 3, Trails 0 or Sensitivity 0.2 (17 to 73 of 100 at both sizes), the house at
  32 s in Mono with the least Sensitivity (37 at 1920 × 1200), and 2560 × 720 with a map and Zoom 2 (40). The 10° fields
  saw nothing in any of them. Later came the drum and bass at 26.8 s by the Hits, with Sensitivity 0.2 in Mono (24) and
  with four folds (21), a Drop that comes without a Build (25), and the waltz at 51 s by the Hits with Sensitivity 0.2
  to 0.3 in Mono (13), where the next look, its front and the burst all begin in one frame. That is why the throw is
  slower where no Build came before it (`risePace`), and so are the front of a Rise (`riseFront`) and that of a Section
  with neither (`usualFront`). The highest now is 7.5, the house at 32 s in Mono with Sensitivity 0.2, after a Build
  that only got to 0.34.
- **Less Sensitivity is less movement and not less light.** The figures are followed without it, and it comes in where
  they are used. When it was in what is followed, turning it down made the picture twice as bright for seconds.
- **The petals side by side are stripes**, and nothing measures
  [that](#stripes-that-stand-still). Counted in nine pictures with a small script, more than
  five pairs that are about equally wide are next to each other over 1% to 15% of the picture. All of them are side by
  side around the middle and next to none one behind the other. They flow one way.
- **It begins with a whole mandala.** `begin` draws nine beats before the first picture, with the sound of that one.
  Otherwise there would be a dot that takes seconds to get to the corners. They are spread over three frames, three
  passes each, because this can happen while two other visualizers draw.
- **With Reduce Motion** nothing grows, not on a Drop either. The picture dissolves into the one that is a step larger,
  by the same share with every beat, and the circle and the waves of the figures turn slowly. The treble stays in the
  middle after a Drop, because nothing falls inward to fill the hole. Another Section has no front that runs through the
  picture. All of it turns into the next look within two seconds. The average of two such pictures is gray halfway, so
  each place has the one that is brighter there.
- **What it costs:** 1.8 ms at 2880 × 1800 on an M6 and 3.6 ms at 5120 × 2880, and 139 MB with the canvas. 43 of those
  are the two copies of the picture. The first pass is always the
  same, because its two million pixels don't go by the size of the canvas.
- **It can run all night.** Steps start over at every ring and angles at every turn, and what goes by the beats is
  counted in Doubles.

Its Options are Folds (With the Song, or 4 to 16), Zoom, which is how far a beat goes, Trails, which is how long the
light lasts, and Spokes, the light of a beat that runs out along the mirrors. Above 1 those are drawn as well. No shader
reads their slots: `KaleidoScope` makes something else of each.

### Laser Show (`LaserShowVisualizer` + `LaserDesk` + the `laser…` shaders)

A club, seen from the crowd. Lasers hang above the stage and stand on it, and cut fans, sheets and tunnels into the
fog. Behind them is a wall of LEDs, in front of it somebody who plays, and in front of the camera people with their
arms and phones up. Every bar has another cue, as if somebody ran the show, and `LaserDesk` does.

1. **`LaserDesk`** is the CPU half and a pure value. It takes the uniforms, the bands and the beats of a frame, and
   says where every laser points and what it draws. A real show laser is one beam and two small mirrors, so a head
   here has an aim and a figure that it scans around it, a line or a circle. Its beams are places on that figure,
   and a sheet of light is all of it.
2. **The wall** is a small texture with a pixel for each LED, at most 56 of them high. Its four clips are drawn there.
   The haze reads it as well, and so the wall lights the room.
3. **The haze and the sheets** are drawn at a quarter of the width and height. The fog is a cube of noise that is
   made once and tiles in all directions. A sheet of light is a flat piece of geometry that looks up the fog where
   it cuts through it. That cut is what makes it look like one: glow alone looks like colored paper. Its two edges
   are drawn with the beams at full size (`stripsEach`), because at a quarter of it they had stairs.
4. **The scene** is one pass with a depth buffer. A box in everybody's back comes first and hides what is behind it,
   then the room, whoever plays, the beams, the jets of fog, and the crowd from the last row to the first.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **On the beat every laser sweeps one step, and a shot of light runs out along its beams.** That is all the beat
  does to the light. To make all beams brighter on the beat is the obvious thing to do and flashes.
- **A bar line cuts to the next cue**, and the beams grow out of their lasers again. There are seven cues: fans that
  cross, sheets just over the heads, a cone that one looks into, beams that meet in one point, upright sheets,
  zigzags and a cage.
- **A Section has four cues, two colors, a clip on the wall and other people on somebody's shoulders.** There are
  three lists of cues, four clips and five pairs of colors, so it takes 60 Sections until all of them come together
  again. How many lasers are on, how many beams they have and how much light is in the air comes from `u.energy`.
  Light can cut and people can't: those on somebody's shoulders get down first, and then others get up.
- **How many beams a laser has and which of the two colors only changes with a cut, or while it is out.** Between four
  beams and seven nothing is where it belongs. So where nothing cuts (Reduce Motion, or no Hit for a while) a laser
  goes out, changes and comes back. The size of the window counts once a bar for the same reason: the Render Scale can
  change twice a second, and every fan and the grid of the LEDs would change with it. With another cover the colors do
  change while the lasers are on, within a quarter of a second. The desk keeps the two that are showing, because
  halfway from one cover to the next another color of the Palette can fit better, and half of the picture jumped to it.
- **Every part of the sound has its place.** The lasers from below are the bass and those from above the treble. The
  beams in the middle of a fan have the lowest bands and those at its ends the highest, on both sides the same. So
  have the sheets and the light around the lasers, only slower (`Head.glow`), because they are large. The bass is what
  is under 240 Hz, and that ends at 0.13 of the bands: the FFT has few bins there. The middle is how thick the light
  in the fog is. On the wall is the spectrum, as columns, as rays around a sun, or as lines and hexagons that set out
  on every beat and carry the sound of that beat away. The front of the booth has the waveform, and some in the crowd
  wear a ribbon that follows a band.
- **`frame.music.beats` isn't on the beat.** It counts from whenever the canvas came up. `LaserDesk.onTheBeat` finds
  out how far it is off, from the Count or from the last Hit, and makes up for that slowly, or lines on the wall would
  go backward. `Frame.sway` is a whole number on every beat after that. What sets out on one listens for another 0.12
  beats (`laserOnset`), because a kick is loudest a moment after it.
- **On the wall one line sets out per beat, not two.** In a small window an LED is large and a line is thick, and two
  for every beat flashed on 28% of a 10° field. On its way up a line crosses a dark part of the wall, so until it is
  there it has half its light. Without that it was 23% with the Sensitivity at its end.
- **A Build closes.** On every beat all beams come closer together and the wall gets lower, until there are only a few
  narrow bundles left. Those hop on every beat up to the Drop, in one of three ways: they cross in one place that goes
  around, they lean over like columns, or they go from one side of the crowd to the other. The shots go on as well. If
  a Song Map says when the Drop comes, the lights go out for the last beat.
- **A Drop opens at once, with all lasers.** The song's energy comes up a moment later and dips once more, so for 16
  beats it counts as 0.9 at the least. There are five cues to open with, never the one that was on, and three
  directions for the jets. Which of them comes first depends on the bar and the Section that the canvas came up in:
  every canvas has a new desk, and with the Director most Drops are the first that one sees.
- **For half a second after a Drop nothing closes.** `u.build` takes a moment to go down, and the next beat can come in
  that moment, for example when somebody has clicked on the Drop in the timeline. The lasers folded up again right on
  it.
- **Beams may come on in a single frame, and what is large may not.** The light in the air (`Head.air`), its colors
  and on a Drop the wall follow them within about half a second, and after a cut the shot takes a tenth of one. With
  all of it at once the counts find no flash, but macOS's detector does: 12 of 100 on a bar line where a song got
  louder, and 45 on a Drop that turned the room from blue to red. The limit is 10.
- **The jets of fog are the largest bright thing in the picture**, so they are where a Drop flashes next. In a square
  window there are four, six in most and eight in a very wide one (`LaserDesk.jets`): six in a square stood so close
  that they were one white wall, and the detector said 10. Next to a strong laser they don't get as bright as they
  could. The two in the middle never cross, because whoever plays is behind them.
- **Where only the Hits lead** the show steps on by itself when no Hit comes for a second, with a sweep instead of a
  jump. The crowd sways by `frame.music.beats`, which doesn't wait. Nobody knows of a Drop there, and `riseHit` stands
  for it. One that comes within ten seconds of the last isn't made up for later. The wall stays on then, because no Build has closed it.
- **Beams and dots are drawn as if they were behind the crowd** (`laserBehind`), although some come over the heads.
  The boxes in people's backs are nearer than their outlines, so a beam in between showed as a window in somebody's
  back.
- **The people are outlines and not a texture.** Each has a head, shoulders, sleeves and hands of their own, is up to
  85 ms late, makes more or less of the beat and now and then nothing, and does one of five things with their hands.
  They are almost black: with more light on them they were dolls. The stage lights their upper edges, and there one
  sees hair, shirts and skin. How steep an edge is comes from a second look at the outline. The GPU's own derivatives
  are the same for 2 × 2 pixels and gave the fingers teeth. Their phones show the stage as it is at that moment, so
  they go dark with it.
- **Whoever changes an arm or a head runs `nobodyIsCutOff`.** Everybody is drawn in a rectangle that is no larger than
  they need (`laserCorner`), because there is a lot to work out in it. The test walks around it for everybody in every
  pose. Without it hands ended in a straight line.
- **Jumps are over within 0.29 s, and who jumps is settled on the beat.** Two Pulses can be 0.34 s apart. With longer
  jumps an early Hit put everybody back on the floor out of the air.
- **What comes out of a vertex shader as a whole number needs `rint`**, if it is a kind or a seed. Whoever is cut
  off by the edge of the picture gets new corners, and there it was 1.9999999. A phone flickered.
- **No two colors of a Section are opposites.** Where their light meets in the fog, those are gray. The second one
  is looked for along the Palette, 55 to 115° from the first if there is any. Light that is thrown about by the fog
  is purer than that of the beam (`laserDeep`), or an orange haze is brown. And a deep blue gets some white, or
  nobody sees it as a beam.
- **A beam that points at the camera is left out** (`laserStrip`). It has all of its light in one spot, which was
  a white blob and at worst not a number.
- **The shape of the window decides how many lasers there are**, 5, 9 or 13, and its size how many beams each has. The
  stage is as wide as the window lets it, and so is the wall.
- **In silence the whole rig is on.** Its lasers glide from one place to the next every few seconds, and a slow wave
  goes through the bands that the beams and the wall get. For the clips that show the past, `laserPast` has the same
  wave.
- **What it costs**: 2.3 ms at 2880 × 1800 and 6.1 ms at 5120 × 2880 while the jets are on, about two thirds of that
  otherwise, and 99 MB. Beams look up
  the fog at 65 places along their way and not in every pixel, the sheets are at a quarter of the size, the jets are
  drawn in a shape as narrow as they are, and nothing is drawn behind somebody's back. Without the last the crowd
  alone cost more than all the light.
- **With Reduce Motion** the lasers change their places with a Section and glide there. Nobody jumps and the camera
  stands still. The shots still run, the crowd moves with the beat, a Build closes, and there are more or fewer lasers
  as the song gets louder or quieter. A Drop is a dissolve in two halves: every other laser is in its new place at
  once and fades in there, while the rest go out and come back after them. With all of them going out first, the Drop
  was darker than the Build.

Options: **Beams** is how many each laser has, **Fog** how much light hangs in the air (at 0 only the beams are left,
and the stage still lights the crowd), **Wall** how bright the LEDs are, and **Crowd** how many came. At 0 one sees
the stage.

### Medusa (`MedusaVisualizer` + `MedusaSmack` + the `medusa…` shaders)

Jellyfish in the deep, as in a film about the sea: a large one, a few more around it, and small blue ones far behind
them, out of focus. Their bells are glass with a bright rim, with ribs and organs that shine through, frilled arms, and
long tentacles that follow late. Shafts of light come down from the surface, and fine snow drifts in the water. Every
beat is a stroke of some of them.

1. **The deep** is the water with its shafts of light, at a quarter of the width and height. The far jellyfish are drawn
   into it, and a blur puts them out of focus. One that is too close to the camera gets a small picture of its own,
   which is blurred more.
2. **The world** is one pass with 4× MSAA: the deep, the snow behind, the jellyfish from the farthest to the closest,
   the snow in front, and what is too close. Each jellyfish is drawn from its back to its front: the tentacles behind
   it, the far side of both skins, organs, arms, the near side, and the tentacles in front.
3. **`HDRFinish`** makes it glow and brings it to the canvas.

- **Nothing that hangs from a bell is simulated.** Every point of a tentacle or an arm is where the edge of the bell was
  a moment ago, as with a rope that is towed. `MedusaSmack` writes down 60 times a second where each of them was, how
  far it was closed and how loud its bands were, and keeps 17 seconds of that. So a tentacle has the same shape at any
  frame rate, and 13 seconds are made up before the first frame, or they would all hang there as stumps. Frames don't
  come with those steps, so everything is measured from where a bell is at the moment of the frame (`Picture.knots`). It
  was the place of the last step once, and at any rate but 60 Hz all tentacles shook by up to a dozen pixels.
- **A stroke runs down a tentacle as a wave**, much faster than the water goes by. When every point simply had the width
  that the bell had back then, there was a sharp kink wherever the edge had moved in faster than the bell had got on.
  Further down it is the softer `slack` that counts. At its root a tentacle is exactly as late as the skin is there
  (`kMedusaLate`). It was two thousandths of a second off once, and on every stroke the ends stood in the water beside
  the bell. Look at the first quarter of a second of a Drop after touching this.
- **Everything is clear, so there is no depth buffer.** The passes above depend on the order in which
  `MedusaSmack.picture` sorts them, and on front and back faces within a bell. A new part of a jellyfish has to find its
  place in that order.
- **An arm is a veil and has no thickness.** Where its way bends sharply, one side of it folded over the other, and it
  looked like broken glass. So its middle is smoothed over three points, its sides are carried along by the shortest
  turn, and it is narrower in a bend than the bend is wide. How much light the eye gathers along its edge has a limit as
  well, or the tips ended in white dashes.
- **What the shaders pass on is `centroid_perspective`.** The frills of the arms have triangles that are thinner than a
  pixel. With 4× MSAA the middle of the pixel is outside of those, and there the light came out below zero. It took away
  light from what was behind it, as single black pixels.
- **Beat: on every one of them some take a stroke**, the large one on the odd ones, the next two on the even ones, and
  the small ones on each. A stroke closes the bell in 0.13 seconds, whatever the tempo is, and opens it for most of the
  time until the next one. The light in the bell follows it, and rises in 20 ms, because light that is there in a single
  frame counts as a flash. Three beats don't go by twos. So in a waltz the large one takes a stroke on every beat, half
  as deep, and the next two on the second and the third.
- **Each has a band of its own**, from bass for the large one to treble for the smallest. It glows with that, and what
  was loud runs down its tentacles as rings of light. Most bands never get quiet, and a tentacle was equally bright from
  one end to the other. So what runs down is where the band is between its loudest and its quietest of the last seconds.
  The large one glows with the bass and nothing else, also with Count at 1, and lets go sooner than the others. Take the
  bass away and it is a pale outline. Treble also glitters in the speckles of the glass and in part of the snow.
- **In a Build the light from above goes out.** They sink, come together, dim, and take shallower strokes. If it is
  known when the Drop comes, they hold their breath for the last two beats, wide open. A song that somebody stops there
  doesn't leave them like that: after three seconds of silence they let go. After half a second they did it in every
  song that is silent for a bar before its Drop, and the light had nothing left to do.
- **On the Drop they all take one deep stroke together, and the light comes back from above** and moves down through the
  water (`medusaLight`), which takes a second. It begins just above what one can see, and that depends on how far up the
  camera looks. From below, all of it was there in a single frame. The daylight starts on the beat, and what a Drop has
  on top of it takes 0.7 s (`frame.flood`). Both at once were a 46 of 100 to macOS's detector in the waltz, with a map
  and Sensitivity at 0.4, and a 0 at 0.35 and at 0.45. A slower way down helped too, but then nothing happened in the
  first quarter of a second. For 1.6 beats nobody takes another stroke. When the next beats came right after it, the
  edge of the large bell crossed the same places three times and flashed.
- **Sixty small ones rise with that.** There are four formations: a carpet, a fountain, two flocks from the sides, and a
  ring that turns. Which one it is follows from the bar that the Drop is in, and it is never the same twice in a row.
  After two and a half seconds they part, each to a place of its own (`homes`) with water around it, and from the
  seventh second on one after the other gets lost in the distance. As long as they stayed in formation there were piles
  and columns of them, and when all of them stayed for as long, they looked like confetti. Behind a large bell one can't
  see them, or they were bubbles in its glass.
- **Every Section looks from another place.** There are five arrangements (`poses`), each of them also in a mirror, and
  the camera looks up, down or straight ahead. After a Drop the old view stays for two beats, so that everybody sees who
  takes that stroke. Then `turn` picks the picture or its mirror image, whichever has fewer of them pass the large one
  on their way. Those that still would, three at the most, vanish where they are and come back in their new place.
  Without that they swam right through its bell in front of everybody. The view turns at the same pace after a Drop as
  at any other time. Twice as fast, while all of them stroke, their edges flashed on a quarter of the field.
- **From below they swim against the light.** Where it falls in, one sees the surface, broken by its waves, and all
  around it the water gets dark. With light water in all of the picture it looked like a wall. Looking up also shows
  more light than looking down, so `picture` evens that out.
- **With only the Hits** nobody says when a Drop is, or a Build. Where nobody listens, a quiet part takes over some of
  what a Build does (`night`): it is darker there, and they are closer together. When the bass comes back after one
  (`Rise`, as in Event Horizon), that is the Drop, with a bloom of 36 and another view. The music gets louder in the
  bars before a Drop, and a new Section often begins there. So neither may bring the light: the night only goes away
  slowly by itself, and a Section turns the view and nothing else. It did bring a bloom once, three seconds before the
  Drop. In a song where the bass never goes away, 24 small ones come eight seconds after a Section, and no light with
  them. They stroke on the Hits, the three largest at most every 0.8 seconds. A roll of the snare had them go to and fro
  three times a second, and their edges flashed on a fifth of a 10° field. Where no Hit comes for two seconds or so, one
  after the other goes at its own pace, sooner while its bands are loud.
- **Whoever comes or goes does it by the haze** (`Body.haze`), which takes the daylight on the glass along. By their own
  light alone there was still a pale bell left, and that was gone from one frame to the next.
- **What is far away is blue**, in Own, because water takes the other colors first (`MedusaDyes.far`). In every Palette
  it is the color of the light that falls into the water.
- **The water takes its color from the darkest part of the Palette**, and the large one the hue that is least like the
  water (`MedusaDyes`). Nearly white and nearly black places of the Palette count for little there. In Ember the large
  one was as white as a bone, and it still was when the average of two good places, a gold and a magenta, went right
  through white. Water that isn't blue is darker, because the same amount of a red or a gray is a wall and no depth.
- **What flashes here is edges and not light.** The rim of a large bell that goes to and fro over the same place counts
  the same as a lamp. The tightest passage is an ordinary one: the waltz with a clock, 20 seconds in, seen from below,
  where it is 14% of a 10° field in a window of 1920 × 1080. The report only sees each song in the views of its own
  Sections. So after any change to strokes, `poses` or tentacles set `view` to each of the five and measure that
  passage, and a snare roll by the Hits. Three limits hold because somebody measured what is beyond them, and each has a
  test: how fast the view turns after a Drop, how large anybody gets with Depth, and how large in a wide window. In a
  window that isn't wide all of them are smaller for the same reason, and in a very wide one the large one is no larger
  than at 16:10.
- **Cost.** 2.2 ms at 2880 × 1800 on an M6 right after a Drop, 4.2 ms at 5120 × 2880, and 114 MB with the canvas. Most of it is the glow and the glass of the large one. Who gets
  the fine mesh goes by who it is, the three largest, and not by how large it is at the moment. When it did, a bell
  changed its lines while everybody looked at it. The far ones and the small ones of a bloom are all drawn at once, with
  eight tentacles each.
- **With Reduce Motion** they stay where they are, with the camera straight ahead in every Section. Their strokes are
  half as deep and take twice as long. The large ones take one in a bar and the small ones one in two beats. After a
  Drop the small ones don't rise. They come into sight where they are, and the light comes down half as fast and half as
  bright.
- **It can run all night.** Whatever moves evenly starts over where every multiple of it that the shaders use is whole
  (`MedusaSmack.circles`): `drift` after 640, the way of the camera after 64, `sway` after twenty turns. The shaders get
  positions from there and never the time. A new factor in `medusaLayers`, `medusaRoof`, `medusaSway` or `medusaFloat`
  has to fit into that, and a test asks each of them at both ends of the circle.
- **Options.** Count is how many of them there are, in any window, and one alone is always the large one. A wide window
  has more of the far ones instead. Tentacles is how long the tentacles are, and the arms get half of that. Light is how
  much comes from above, and at 0 they only have their own. Depth is how much smaller the far ones are than the near
  ones, how much haze lies between them and how many there are in the distance. At 0 the water is clear, and nothing is
  too close to the camera. Above 1 the far ones shrink and the large one keeps its size, because its edge flashed when
  it grew as well. The small ones of a bloom don't get larger toward 0 for the same reason.

### Marbling (`MarblingVisualizer` + `MarblingBath` + the `marbling…` shaders)

Marbled paper, as in the endpapers of old books, while it is being made. Paint falls on water with every beat, opens and
pushes aside what is there, and combs that go through all of it make hearts, feathers, waves and peacocks' eyes of it.
It is flat and bright, with a fine line between two colors, on paper with a tooth. It is no light, so nothing glows, and
it doesn't end with `HDRFinish`.

Nothing moves paint around. `MarblingBath` keeps a list of everything that was done, and every pixel goes back through
it from the newest to the oldest: a comb that has pulled the paint along is pulled back, and where a drop has pushed
everything aside the place moves toward its middle. Once it lies inside of a drop, that is its paint. The formulas are
exact (Aubrey Jaffer's ["Mathematics of Marbling"](https://people.csail.mit.edu/jaffer/Marbling/Mathematics)), so an
edge is as sharp after ten combs as before the first.

1. **`marblingSheetKernel`** goes back through what has come to rest, two to four hundred drops and combs, and writes
   the sheet: a strip of it in each frame, all of it in 0.7 seconds, and then the next one. There are two, and the
   finished one is shown.
2. **`marblingNetKernel`** undoes what is still moving, some 25 of them, for every fourth pixel of every fourth row:
   the knots of a net. Each says where on the sheet its paint is.
3. **`marblingShowFragment`** has every pixel look between its four knots, and reads the sheet there. Then it adds the
   grain of the paper, which `marblingPaperKernel` drew once into a tile.

What the paint does:

- **There has to be something to rest the eye on.** A set has four colors and an ink, and the bare paper is as much of a
  color as those: some stones are of nothing else, and others have a heart of it. With seven colors and no paper the
  page was as loud everywhere, and no two of them could be told apart in Mono. A quarter to a half of the page has
  no edge near it now, as a rule.
- **A comb comes when enough paint has fallen** (`Tool.needs`, a quarter of a page or a third), at the beginning of a
  bar, and takes that bar to go through. A comb a bar was too many. Wherever little paint falls, in a quiet song, with
  Reduce Motion or while nothing plays, the page ended as threads far below a pixel within a minute.
- **`MarblingBath.recipes` has seven patterns**, named as marblers do. Another Section has the next one and other
  paints, and in a Section of more than 50 seconds that happens by itself: with the clock on one can last for minutes.
  By the Hits another begins every half a minute. The first pattern has hearts. Where a comb with wide gaps is next, the
  stones fall where its tines will go (`spot`), and it parts them in the middle. That is about half of all stones, and
  the others lie where there is most room. A comb whose tines are close together only leaves a pattern if it pulls much
  further than they lie apart. Otherwise it looks like a fault in the picture.
- **No stone falls on its own color.** The bath looks up what lies there (`ground`), as it will be once everything has
  opened, and takes a paint that stands out from it, or a light rim on something dark.
- **Each third of the spectrum has paint of its own.** Bass is the large stones. The middle is smaller drops between
  them, and now and then one in the heart of a stone. They have the strongest paint of the set to themselves (`.warm`),
  so one sees at once what belongs to them: when stones had it as well, a quiet middle left the picture as it was.
  Hi-hats are flecks from a whisk, white and gold, where it was shaken, four times a second at the most. Louder is
  larger in all of them. Where it is quiet there is one stone a beat that is still large enough to look at, and no
  specks.
- **A fleck lies on one paint** (`hasRoom`). They push nothing aside and have the color of the paper or of the gold
  stones, so one that lay across an outline looked like a piece bitten out of it. `fleck` in Swift and `marblingFleck`
  in the shader say where each would lie, and the op has a bit for every one that does.
- **Paint on water goes on spreading.** A drop has six sevenths of its area in half a second, and the rest creeps until
  the next beat (`Pace.spreading`). The water never stands quite still either, and moves further in loud music. Without
  the two of them the page was a photograph between two pieces of paint. By the Hits that was more than half of the
  time.
- **In a Build no comb comes.** Paint falls into the same two or three places, ring in ring, more with every beat, and
  squeezes the old paint together between them. They lie in one of three ways, and never in the middle: a single one
  there is a target and no marbled paper. Neighbors have two grounds, blue or green and bare paper, and the next Build
  has two others or has them the other way round. With one ground for all of them a long Build turned the page nearly
  black, the next one nearly white, and the brightness of a song swung by a quarter. If a Section begins in the middle
  of a Build, the grounds change as well. The rings are fine lines, as in Japanese _suminagashi_. When they were as wide
  as the bands between them, the whirl of the Drop turned them past every place six times a second, and up to 95% of a
  10° field flashed. Of the two kinds of lines only one is much lighter or darker than the ground, because every beat
  pushes each line to where the next one was.
- **On the Drop new paints cover a third of the page at once, and one stroke goes through all of it for two bars**: a
  whirl, two that turn against each other (more in a wide window), feathers as high as the page, or waves. They take
  turns, and the bar in which the first one comes says with which they begin. After four of them each comes again the
  other way: a whirl turns back, and what went across goes down. The last beat before a Drop that a Song Map knows of is
  silent.
- **What a stroke drags along flashes first**, because it is full of fine stripes. So no paint falls in its first beats,
  and a whirl goes no further in a second of a fast song than in one of a slow song. After changing anything there, look
  at all eight strokes after all three Builds.
- **At any other time it is the edges that count.** Each drop pushes all of the page about, and each ring of a stone
  runs over the same place within a beat. So there is only so much paint in a second (`perSecond` in `strike`), about a
  quarter of a page and less with a Comb above the usual one. Drop Size then takes from the small drops what it gives to
  the stones. And a stone with three rings has no small drop in its heart. With a third of a page and such hearts, 42%
  of a 10° field flashed with Sensitivity at 2. How the paint goes on spreading, and how far the water moves, make no
  difference to that. Where paint falls is chance, so one course of it proves little. The limits come from all twelve
  openings, each in all eight passages, and from the sliders at their ends.
- **Where only the Hits lead**, every Hit is a beat, and the bath counts its bars itself, because the Count gets to its
  beat some frames after the Hit. While none comes, stones fall by themselves now and then, softly, so that they look
  like no beat, and the pattern goes on. But it waits for a beat that is only late (`patience`): one and a half times
  the longest of the last pauses. After a second, whatever the pauses were, it took half of the paint of a kick that
  came every 1.4 seconds, just before it did. `Rise` hears the bass come back, and that is a smaller Drop of one bar.
- **With Reduce Motion** stones are as large as otherwise, but there is one on every other beat only, and it opens
  slowly. Those that fall by themselves are counted apart. With one count for both, a page could stay as it was for as
  long as nothing played. There are no flecks, combs move at an even pace, and the strokes of a Drop go less than half
  as far.
- **Whatever is under way goes by its age**, and began exactly on the beat, so it is the same at any frame rate. **The
  first frame has a finished sheet**, marbled for seven bars that nobody has heard (`rehearse`) while the visualizer is
  made. If the window gets much larger later, stones that have already opened go where there is nothing yet (`widen`).
- **There are twelve openings** (`MarblingVisualizer.openings`): another first page, in other paints, and other chances
  after it. The app deals one each time, and the tool and the tests always get the first. All twelve were looked at and
  measured, so whoever adds one has to do that too.
- **Options.** Drop Size: below the usual one everything that falls is smaller, and above it the stones are larger. The
  small drops never grow, and shrink for them when it is loud. Comb is how far the combs pull, and up to the usual one
  the strokes of a Drop too. At 0 only stones are left, as on the oldest papers, except on the page it opens with. Grain
  is the paper's. Paper is its color, which shows through all paints a little.

How it is drawn:

- **The sheet has no colors in it.** A texture with a picture on it blurs wherever a comb still pulls at it, and has
  steps where it is enlarged. A texel says which paint is there, which ones are to its two sides, how far away those
  edges are and in which direction, in 32 bits. So the picture draws the edges anew as wide as its own pixels. It is a
  little larger than the window, because combs pull paint in from there, and stops at 1,800 texels for the shorter side.
- **Threads thinner than a texel are the hard part.** Two edges don't say enough there. Such a texel gets a close-up:
  which paint is at sixteen places in it, no two of them in a row or a column, and a pixel looks at sixteen places in
  the same way (`marblingCloseUp`). In the test songs one or two texels in a hundred needed one. Before, they had the
  mixture of their paints. That was smooth, but blurred as soon as a comb pulled it apart, and fine lines were gone at
  full size. The picture was compared with one that is four times as large in both directions: the pixels that are far
  off (90 of 255) went from 0.24% to 0.003%. Close-ups go on a list that all of a threadgroup works off. Side by side
  with the others they had everybody wait, and the sheet took twice as long.
- **The threadgroups at the end of a strip are smaller than the others.** Whoever shares work among 256 threads there
  leaves some of it undone.
- **A pixel close to an edge that isn't on the sheet yet goes down the list alone**: at the rim of a new drop, at a
  fleck, and where a tine is thin for the size of a pixel. A knot knows of all edges within a mesh of it, so one in five
  pixels does that and none by mistake. The net halved the cost of the picture. A knot also says how its place goes on
  in both directions, and with half of that added between them (`marblingBetween`) ninety-nine in a hundred of the
  others are off by less than a quarter of a texel. A test asks both ways.
- **Every step hands on how much it stretches a pixel** (`MarblingTrail`), and all edges are as wide as that says. A
  tool with a wrong derivative looks right and has rough edges. A test compares each with its own differences.
- **Paints are mixed as the eye sees them**, not as light. In light a thin dark line that lies between two rows of
  pixels is much paler than one on a row.
- **Paint that falls while a comb is under way goes beneath it in the list.** On top, its drops were round holes in the
  pattern. That is also why the comb, which takes a whole bar, doesn't keep everything after it off the sheet.
- **What nobody can see any more is taken off the list, and somebody has to look.** With each sheet the bath goes down
  the list for 120 places on the page (`landing`, which has the formulas of the shaders in Swift; a test compares the
  two). What was in none of them for eight sheets and has more than a page of paint above it goes. Going by the paint
  above it alone took large pieces out that had only been left by chance, and the page got emptier the longer nothing
  played. The list and the sheet lose them in the same frame, or pixels that go down the list see something else than
  their neighbors.
- **The list never gets longer than its buffers.** There is room for 512, and the newest are the ones that would be cut
  off. In quiet music it gets to `most`, and then the oldest go whether they can be seen or not, which changes a
  thousandth of the page. Hi-hats without any bass filled it with flecks once, so only the newest hundred stay.
- **A window that gets larger than the sheet gets another one at once**, in a fifth of the time (`isOutgrown`). Until
  then every pixel beyond the old one goes down the whole list.
- **The paints are a table** (`MarblingPaints`), and the sheet has only their numbers. So another Palette or cover
  colors everything at once. The table has the paper and room for three sets. A new set takes the place of the one of
  which least can be seen, with its final colors from the first frame on, and if that is more than 4% of the page
  everything stays as it is. It takes some five hundred places to count so little. With room for two sets a Drop colored
  the paint of the last Section where it lay. Own has six sets, by hand. From another Palette come the four hues that
  are furthest apart. Each paint has a lightness of its own, and the hues are handed out so that each gets one that
  suits it: yellow is a brown when it has to be dark.
- **It waits for a cover to hold still** (`MarblingTable`). `FrameComposer` takes 0.8 seconds from one to the next, and
  the four hues that are furthest apart are other ones in nearly every frame of that, so all of the page jumped from
  color to color. Now they are picked once, at the end, and the page turns into them within half a second.
- **What it costs:** 1.0 ms at 2880 × 1800 on an M6 and 2.1 ms at 5120 × 2880, and 134 MB with the canvas.

### Murmuration (`MurmurationVisualizer` + `StarlingFlight` + `WinterDusk` + `WinterShore` + the `starling…` shaders)

An evening in winter over a pond, and 130,000 starlings in front of it. They are one body that folds, stretches and pours, nearly
black where it is dense and like smoke where it is thin. On a large display every one of them has wings. The sky is the other half
of the picture: the sun has just gone down, high clouds still catch its light from below, and the pond mirrors all of it.

1. **The birds** take steps of 1/60 s on the GPU, 0 to 6 of them a frame. In each step they are counted into a grid of 80 × 44 ×
   40 cells, and a kernel makes a texture of it: how many birds there are around each cell and which way they fly. Every bird
   samples that seven times and goes with its neighbors, toward them where there are few and away from them where there are many.
   Nobody has to look for neighbors. **The grid has no end**: a bird that leaves it on one side is counted on the other, so every
   bird has neighbors wherever it is. When the grid moved along with the flock, whatever the flock left behind in a wide window
   lost them and turned to dust.
2. **The flock in the pond** is drawn on its own, at a fifth of the width, one bird out of eight, as soft spots that add up.
3. **The sky and its clouds** are drawn at half the width and height, because there is nothing sharp in them and the pond needs
   them a second time. That saves a quarter of the GPU time. The clouds come from one tile of 512 × 512 that is made once, before
   the first frame. Where the flock mostly flies they are thin and have no edges, or one sees them through it as bands. A pass
   over the whole picture then adds the stars, the hills and the pond.
4. **What stands against the light** goes on top, in the same pass: bare trees and their mirror image, the birds, the falcon, and
   the reeds in front. Everything there is made of strokes or wings with an edge that is worked out rather than sampled, and that
   is thinner than a pixel by being fainter.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **A beat is a surge.** Between two beats the flock nearly hangs in the air, and on a Pulse it flies almost seven times as fast.
  `StarlingFlight` adds up how much of each Pulse has gone by and hands it to the steps, so the flock gets as far at 30 frames a
  second as at 120.
- **Every beat also sends a wave through it.** It sets out from the end that is nearer to the falcon. Where the flock is thin, the
  birds that it reaches bank and show their whole wings, and the wave is dark. Where so many birds are behind one another that it
  is black already, nobody would see that. There they turn edge-on, and the wave is a band in which the sky shines through. How
  crowded it is around a bird is known from the grid. The band is one as it is seen from here, so all birds behind one another
  turn at the same time. Birds are small, so these waves can follow every Pulse without flashing. They are most of what one sees
  of the beat from far away. All of them bank a little at once as well, and the light over the sun swells.
- **Bass opens the flock.** It makes the ribbon that the birds are drawn to up to three and a half times as wide, has them fly
  farther apart, and has all of the flock swell. The birds are a little larger then as well, or a wide flock would only be a paler
  one. Without bass they are a narrow, dense band. **The middle stretches it**: the ribbon gets more than twice as long. **Treble
  ruffles it**: where the flock is thin, single birds are thrown about, all of them beat their wings harder and rock from side to
  side. A flock with ragged edges is hard to see from the sofa, so treble is on the pond as well. The more there is, the more
  slivers of light lie under the sun, and the more the water breaks up what is mirrored in it. The middle and the treble are at
  0.1 to 0.3 in most music, and `StarlingFlight.lifted` makes as much of that as of a loud bass.
- **What holds it together is a ribbon** of sixteen places. It follows its head through the sky, turns over on the way, is wide
  here and narrow there, and comes to a point at both ends. The birds are drawn to their places on it, but only softly, so the
  forms are their own. They come from the neighbors, from the ribbon, and from five long waves of air. In each of those the air
  moves along the crests, so none of them can press the flock together or tear it apart. With noise instead it fell to dust or
  into boxes.
- **Every bird wants another amount of room.** Those in the heart of the flock fly close together, and the farther out one belongs
  the more room it takes. With the same room for all, they gathered at the surface, and the flock was a bag with a dark seam and
  nothing in it.
- **The ribbon never goes faster than a bird can.** A wide window has more sky, not a faster flock. A Build calls the ribbon to
  another place, a Drop throws it apart, and in a wide window it can turn back so far that it has to be moved into the picture.
  Whatever moves it, its middle covers no more in a step than the fastest bird, and if it is late for that reason it is drawn
  together until it fits in where it is. Whoever is far behind hurries. In the widest window the ribbon used to be a picture's
  height and a half ahead of the birds, and the falcon hunted there, where nobody was.
- **It stays in the picture**, in any shape of window, by two means. The ribbon as a whole is moved and, if there is no room,
  drawn together, and so no place on it is pressed against an edge. The birds turn back from where they are about to be, and the
  nearer to the edge one is, the slower it flies toward it. That edge is as round as the window lets it be, has waves in it and is
  a little different for each of them, because a flock that comes to a straight one gets a straight side. In the three test songs,
  in windows from 1:1 to 32:9, no bird was outside in any tenth of a second.
- **A Build winds the flock up into a coil.** Its head goes round, reels in the rest, and one looks up into a ring that turns, with
  the sky in its eye and in every wave that runs through it. It was a ball once, and that was a black spot with nothing to see in
  it. This takes the first half of a Build. The second half is for songs with a Song Map, because without one a Build never gets
  above 0.6. In it the coil gets half as wide, turns faster and comes to hang over the last light, the falcon closes in on it, and
  night comes down from the top of the sky. In the last beat before the Drop the flock holds its breath.
- **The Drop splits it in two**, and the falcon dives through the gap with its wings drawn in and is gone. Each bird goes with the
  side that it is on, the halves fly mirrored for a bar, and from the fourth beat to the twelfth they find each other again. After
  that the falcon comes back from the side. Light runs up the clouds from the sun. There are four ways to part, which lie at four
  angles in the room that the window has, and no Drop is like the one before it.
- **Without a clock** it lives on what there is. `riseHit` stands for a Drop, and then the flock parts a little less far and the clouds get
  six tenths of the light. `WinterDusk` asks `StarlingFlight` whether that was one, so both have the same answer. In a dense mix
  there can be no Hit for half a minute, and that is the loudest part of it. After a second or two without one the energy moves the
  flock on instead, and where the bass rises the flock surges and a wave sets out, no more often than Pulses come. Without that it
  nearly stood still there and was at its fastest in the quiet parts.
- **Each Section is another moment of the evening**, from the last rim of the sun to the first stars, with the sun in another
  place. All of those are about equally bright, and so are the Palettes: each color of the sky has the luminance of its own one.
  `WinterDusk` also takes a pure red a little toward blue, or `mildRed` makes an orange of it, and Ember is orange all over. And
  it takes most of the green out of the horizon, where Prism has a lime that no evening has.
- **The falcon** goes through the middle of the flock on the first beat of every second bar, and the birds make room for it, also
  where it is about to be. It goes round in loops, and no faster than 2.4 heights of the picture a second, or it would seem to
  jump. Not every frame has a step, so the falcon, the birds and their picture in the pond are all drawn as far between the last
  two steps as the time is. Without that the falcon stood still in every second frame at 120 a second.
- **With Reduce Motion** there are no waves and no banking, the flock surges far less, and little is left of the light on a Drop.
- **A new flock flies 150 steps before anybody sees it**, on a queue of its own, off the main thread. It would need two seconds to
  stop looking like a ribbon. Somebody who wants more birds gets them out of the flock: each new one comes from behind one that is
  there already. Those that aren't drawn stay where they were left, and would come back as a second flock.
- **No two visits begin alike.** The 150 steps are always the same ones, and then the time and the beat of the first frame say
  where the flock goes from there within its first second, which pass of the falcon comes next and which clouds are up. The same
  moment of a song is still the same picture, so `make visualizers --compare` works.
- **There are always clouds.** They go over in patches that are smaller than the sky. With patches of its own size the sky was
  empty for minutes and then full, and after ten minutes the picture was 14% brighter than before.
- **Speed has less to give at its end.** At three times the speed the flock got so far on every beat that a small window flickered:
  in 30% of it instead of 12%. So it gets half of what the slider has above 1.
- **It can run all night.** The way of the flock, the air, the gusts, the clouds and the waves are added up on the CPU, and each
  starts over where everything that moves with it has come round.

Options: _Birds_ is how many there are, up to 208,000. Where there are few they are a little larger. _Hour_ makes it earlier or
later than the Section has it: at its left end the sun is still on the horizon, and at its right end it is the blue hour. _Falcon_
is how much they fear it, and at 0 there is none.

### Cathedral (`CathedralVisualizer` + `CathedralStone` + `CathedralWalk` + the `cathedral…` shaders)

A flight down the nave of a Gothic cathedral that never ends, in the light that the music sends through its
windows. The three rows of windows are the three thirds of the spectrum: bass in the aisles, the middle in the
gallery, treble under the vault. Their colored light falls in shafts through dusty air onto piers and floor, and
between the shafts it is dark. What one hears now is next to the camera, and what one heard before runs on ahead,
so the last four beats can be seen down the nave.

1. **The notes** are a table of 128 pitches by the last five beats, with how bright a note makes the glass and how
   much light it sends into the nave. Both ask the history of the spectrum over and over, and the glass alone is a
   few hundred thousand pixels, so it is worked out once per frame.
2. **The light behind the windows** is a picture of the wall of the nave, 24 bays by 28 meters, with the glass
   on it as bright as the music makes it (1536 × 512). Its mipmaps are the same light, blurred. All that is lit
   asks this one picture. The great rose has a second one of its own (256 × 256).
3. **The air** is a grid of 160 × 100 × 64 over what the camera sees, as wide and as high as the picture and
   deeper with every slice. A kernel goes down every column and adds up how much light the dust sends back. A
   place in the air follows the sun of each row of windows back to the wall, and finds there what comes
   through. Whatever is drawn later only has to look up how far away it is.
4. **The church** is one pass with a depth buffer and four samples per pixel: stone, floor, glass and grains
   of dust. The stone finds the sun in the same way as the air.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **There are no shadow maps.** The only thing that could throw a shadow is the wall that the windows are in,
  and that is what the picture of the light is. The arches between the piers are a formula, and the
  further a place is from the glass, the blurrier a mipmap it asks for.
- **The glass is quick and the light is slow.** Glass shows how much louder a note is than it was on average over
  the last four beats, because most of a song is loud all the time and the windows would only be lamps
  (`cathedralStruck`). It goes dark within half a beat. The light that falls on stone and hangs in the air is slow
  to go out (`cathedralLoud`). With one speed for both, the hi-hats in the upper windows lit up half of the
  picture, and it flashed.
- **A quiet part is a church at night, not a black picture.** `CathedralWalk.lively` says how much is going on, from
  `energy`, with one range where somebody listens for the beat and another where nobody does. The less there is, the
  less the sun does, but the glass then glows by itself, some daylight stays on the stone, and a Build takes only a
  third of that away. So piers, ribs and windows are there in silence and in a breakdown as well.
- **One bay in three is in the sun.** Of the two upper rows only those let a shaft through, two to four bays apart
  and never two in a row (`cathedralIsSunny`). With light from all of them the air was one bright
  slab. The lower row has only the seventh of the spectrum in which the kick is, because above that the bass is always
  loud.
- **How bright it is goes by the music and not by the place.** When chance alone said which bays are in the sun,
  there were stretches of half a minute with many and others with few. A song that played again was up to a quarter
  brighter or darker, and one moment of it had a spread of 15 to 18% over the places in the church. So there are as
  many shafts everywhere, every Section has its own exposure, and the eye gets used to a shaft that falls right in
  front of the camera and to a great rose that comes near (`CathedralWalk.pupil`). What is left is 9 to 13%, and that
  is as it should be: one flies through light and dark.
- **Every Pulse sends a ring of light down the nave**, five bays a beat, so it is as far as the sound that was
  heard with it. One can follow it over glass, stone and floor from arch to arch until the next one comes. The
  first beat of a bar has more of it. It isn't in the picture of the light: that is blurred over several bays, and
  the whole church blinked.
- **The great rose** stands in a wall across the nave, and the camera flies through the arch under it. There is
  one every 48 bays, a minute and a half or two apart, and the first one is in sight from the start. A hand goes
  around in it once in four beats, bass in the middle and treble at the rim. A petal shows the sixteenth in which
  the hand was there, brightest right then and darker and darker until it comes again. The polished floor shows the
  rose as well. That ray goes through the bent nave (`cathedralMirrorRose`), because in a straight one the rose would
  be in the floor around every corner.
- **`CathedralWalk` flies.** With the Beat Clock a beat is a bit more than a fifth of a bay, and the camera
  leaps ahead with it, as in Night Drive. Where only the Hits lead, it goes on at the tempo and every Hit
  pushes it. On its way it goes from one side of the nave to the other, up and down, and looks where it goes. So
  something new comes into view within a Section as well.
- **The shaders bend the church, not the camera.** Everything is worked out in a straight nave. On its way
  into the picture a place is turned around the axis of the nave, 9 meters up, and then laid on a circle.
  `cathedralUnbend` is the way back, for the air. So a spiral or a curve costs nothing, and the sun still
  finds its windows.
- **A Section is another place in it.** There are six: next to the gallery in a long curve, on the floor, a
  spiral, under the vault, between the piers, and a spiral that climbs. The camera glides there, the sun goes to
  the other side, and a front runs down the nave behind which the windows have other colors. The Palette stands in
  another order on the wall in each of three moods. The next Section waits until the front has come to the end of the
  nave, three seconds.
- **Halfway between blue and orange is gray.** So no pane fades from one color to the other: each has a moment of its
  own and is quick (`cathedralTurnedAt`). In windows so far away that no pane can be told from the next, the new
  color fills them from the sill up, and the great rose from the middle out. When all of a window went dark in
  between, every new Section took a third of the light away and the beat with it.
- **A Build has two halves, because nobody may know how it ends.** On a first play the Drop comes when `build` is
  between a third and a half. At a third the light has gone down, the nave is straight and narrow, the camera has sunk
  and the ribs of the vault have folded up. If a Song Map knows when the Drop comes, the second half follows: the windows go out from
  the far end on, and the lens narrows, until only the nearest ones and the great rose are left.
- **A Drop** throws the camera half a bay ahead, and its light runs down the nave, seven bays a second, and is gone
  after some three seconds. The windows and the air can't get as bright as that, so the eye opens along with it
  (`exposure`). The ribs unfold, and the nave swings into its next bend, one Drop to the left and the next to the
  right. The camera leans into it a moment later, or the corners of the picture would jump. By the Hits alone the
  bass that comes back does the same, at 0.6 of it (`Rise`).
- **The light of a Drop takes most of a second to come.** At twice the speed and one and a half times the
  brightness no patch of the picture flashed, but macOS's detector gave it 20 to 45 of 100 in Mono, and the limit
  is 10. How dark it is before counts as well, so a Build leaves two thirds of the daylight. With a low Sensitivity
  there is little light anyway, and there a Build takes less, and beats and Drops bring less.
- **What goes by close to the camera is held down by how bright it is to the eye** (`cathedralHeld`). At four
  meters the bars and panes of a window cross the same place of the picture several times a second, and so do the
  patches of sun on the piers. They may have any color, but only a little luminance. What counts is how many meters
  of the wall one patch of the picture has in it: at the edges of a 32:9 window that is many, and between the piers a
  wide one flashed in 48% of its patches before the stone was held down as well. At a crawl it goes for windows
  further away too, because then a pane stays where it is and flickers with every eighth note of the treble. Above
  1 the flight gets faster by only three quarters of what the slider says. **Whether it flashes depends on where in
  the church it is**, so after a change to the light measure from several start places, in every pose, and in a wide
  window. A visit begins at one of the six that were measured (`CathedralWalk.beginnings`), 17 and 20 being the worst.
- **White glass is darker than blue, and none is darker than `kDarkest`** (`cathedralGlassIn`). In a pale Palette it
  would let through three times as much, and every beat would be three times as strong. Ocean and Violet are nearly
  black in one place, and there a whole row of windows was. Such glass is lifted, with white where the color has none
  left to give. Gold is never in the middle row, because the air of the nave has the color of that one and
  would be brown.
- **The stone is triangles**, one bay of one side, which `CathedralStone` builds in some 10 ms off the main thread
  and the GPU draws 44 times: 24,000 triangles for the first six bays and 8,000 further away, where nobody sees one
  take the place of the other. Everything in it is the same pointed arch, wide or narrow: between the piers, around
  the windows, across the vault. Nothing is stored in the app. Each corner has the share of the windows that it sees,
  by row and side, which a kernel works out once with 256 rays. So the stone next to a window has its color, and a
  corner behind a pier is dark.
- **One must not see through the joints.** Glass is a hundred times as bright as stone, so a gap of a pixel is
  a spark. Pieces of a molding are joined by themselves, a wall next to a molding has as many steps as the
  molding, and the wall over the upper windows ends behind the vault. Moldings and the wall beside them go on below
  the sill and are closed there, the floor goes on under the wall of the aisle, and the glass of the rose under the
  ring around it. `nobodySeesThroughTheStone` draws a black church in front of a green end, where only the far end of
  the nave may be green. The normal and the light of a corner are read at the centroid (`centroid_perspective`): at
  the edge of a narrow triangle they were negative and left black dots.
- **Which way a surface faces is decided once for all of it.** Many a molding turns back into the wall at its edge.
  When every corner was asked by itself whether it looks toward the air, the last one of those was turned over, and
  there was a dotted line of light on every ledge. A strip that is only a few millimeters wide does the same, so
  pieces that almost meet are moved together. And on a surface that is less than four pixels wide the sun fades
  out (`broad`). The back of the stone isn't drawn at all, because the light on it shone through along the outline of
  every ledge. So the way around of a triangle counts, and a test asks it of every one.
- **The picture of the light has 64 texels for each bay.** All of it moves on by one bay when the camera comes into
  the next. With 56 the coarse mipmaps were another average each time, and the light on the stone jumped.
- **The air is read through a cubic B-spline.** Its columns are a dozen pixels wide, and in a straight line from one
  to the next the edge of a shaft went in steps.
- **From 88 meters on the church turns into the light at its far end**, whatever Haze is. Without dust one saw where
  the stone stops.
- **The first three frames are black.** What is worked out once is split over them, because another visualizer is
  drawing in the same frames.
- **With Reduce Motion** it goes at an even pace and nothing leaps, sways or turns. The nave keeps its curve
  and doesn't become a spiral, only every other beat sends a ring, and the light of a Drop is a third of what
  it is.
- **It can run all night.** Which window has which glass goes by the number of the bay, and those start over
  after 4,080, which is 85 great roses. The dust comes back after four bays, and `drift` starts over as well.
- **It costs 2.6 ms at 2880 × 1800, 5.4 ms at 5120 × 2880, and 121 MB.** Nearly 1 ms of that is what the stone does at every pixel,
  0.4 the air and 0.15 the picture of the light. The last two don't depend on the size of the window. Fewer triangles
  far away, fewer suns and leaving out the air outside the walls were all tried and save next to nothing.

**Options.** _Light_ is how bright the windows are, _Haze_ how much dust is in the air, down to none at all,
and _Stone_ how much pattern the masonry has, from plaster to deep joints. Speed is that of the flight.

### Lissajous (`LissajousVisualizer` + `Oscilloscope` + `Intervals` + the `scope…` shaders)

An old oscilloscope, whose three beams draw the figures of the intervals that are being played: the bass is the large
one, the middle is inside of it, and the treble inside of that. What they leave behind glows on in the phosphor and
gets darker and deeper. The only one that hears left and right.

1. **`Intervals` listens.** One transform of the last 4,096 samples of both channels says which two notes are the
   strongest in each third of the spectrum, and where each is between left and right. Their frequencies are as good as
   never in the ratio of two small numbers, so each pair gets the closest of ten that do, from 1:1 to 5:6. A simple
   one may be off by a little more. It takes 11 µs a frame.
2. **`Oscilloscope` knows what stands on the tube.** The lower note moves the light from side to side and the higher
   one up and down. A note on the left pulls the figure flat, and one on the right pulls it upright. A figure is a sum
   of six waves, each going around once more than the one before, so it is closed, whatever is in it.
3. **The phosphor** is a texture of half the size that stays from one frame to the next. A little of its light goes,
   and the beams add theirs. It has a channel for each beam and no colors, because those belong to the tube.
4. **The tube** is one pass: the glass, its grid, the phosphor in the colors of the Section, and then the beams once
   more, as bright as they are now.
5. **`HDRFinish`** makes it glow and brings it to the canvas.

- **Left against right by themselves are a scribble.** That is what the first try drew. In the test songs the last
  samples only ever make a figure in the bass, because everything else has more than two notes, and most music has
  nearly the same on both sides. So the figures are those of the notes. Don't expect them to name a chord: the bass is
  often a single note, and the strongest two in the treble are often neighbors in the noise of a cymbal.
- **No figure comes twice in a row.** A chord lasts for several beats, and when it was the same figure for all of
  them, nobody saw that there had been a beat. So each beat has the closest that isn't there already: the interval
  itself and what comes second take turns. A single note is a ring that leans, an octave or a fifth in turns.
- **The treble has only the figures with few lines** (`Ratio.open`), and so has everything in a quiet passage. In a
  cymbal the two strongest are next to each other, which is 5:6, a net. As small as that beam is, it was a ball of
  wool, nearly always the same one.
- **The sound itself shakes the middle and the treble**, both channels of it (`frame.music.stereo`), and only across
  the way of the beam. Along it, the beam ran back over itself, and the line looked like beads. As on a real one there
  is a trigger: the way around begins at a crest of the beam's stronger note and has whole waves of it, or it would be
  another scribble in every frame. It takes the middle 6% of its size from its place at the most and the treble 8%, in
  a soft song as in a loud one. The bass isn't shaken at all.
- **The beams are light and not lines.** A soft spot runs along the figure at the speed of its waves, and every piece
  of the way gets the light that falls on it: the integral of a Gauss along a straight line, which is two `erf`. So it
  is bright where it turns around and thin where it flies, no joint shows, and a longer line has no more light than a
  short one. Fewer pieces than there are now make corners. More of them cost most where the spot is slow, because they
  lie on top of each other there.
- **In the phosphor a beam has been everywhere between the last frame and this one** (`Oscilloscope.before`), which is
  the same integral once more, across the line. With only the places of the frames, everything that grew left a set of
  thin lines behind it, one for each frame, and another number of them at another frame rate. A figure that has jumped
  has no way between.
- **What goes from the vertices to the fragments isn't `[[flat]]`.** On the M6, instanced strips with it lose some of
  their pieces.
- **A figure jumps once per beat, within a single frame, and in between it only turns.** This is what keeps it from
  flashing, so leave it. At first the figures followed the notes all the time and went over into each other for a
  tenth of a second. Their lines then passed the same places several times for every beat, and up to 95% of a 10°
  field flashed. What stood there before is in the phosphor, so it doesn't look like a cut. For the same reason the
  light of a beam follows its third by most of a second, a beat makes the lines a third wider and half as bright again
  and hardly any larger, and the nets of ratios with larger numbers aren't on the list.
- **It jumps 30 ms after the beat and not on it.** On the beat nobody can hear yet which notes it brings. The window
  of `Intervals` therefore isn't the same on both sides: it comes up over 3,000 samples and goes down over the
  last 500. With the usual one, the figures of a beat nearly always were those of the notes before it.
- **At a fast tempo it leaves out beats, and always the same ones.** From 143 BPM on it goes by every second beat from
  the bar line on, or by the bar line alone in a waltz. By the Hits it is 0.4 s at the least. If it went by the time
  with a clock too, a frame more or less would decide at 150 BPM which beats count. Where nobody hears a beat it
  changes once a second. In silence the three make room for one slow figure, that of a fifth.
- **A quiet passage is dimmer, thinner, slower and simpler than a loud one, and only a fifth smaller**, by `energy`,
  because the bands say the same about both after the automatic gain. That is also what tells the parts of a song
  apart in a shipped app with system audio. Those parts once had figures of less than half the size, and most of the
  glass was empty for as long as they took. The bass is always at least half as wide as the window, and each figure is
  at most seven tenths of the one around it. If there is no bass, the middle has its room.
- **A Build closes all three to rings.** They become ovals first, on a beat, because any other figure on its way to a
  ring is a ring with dents. They are closed when `build` is at 0.3, because on a first play it stays between a third
  and a half. With each beat they lean over like a gyroscope, and a wide ring runs in from the rim and gets to them
  when the beat comes.
- **Then they draw together.** With a Song Map `build` says how far. On a first play nothing does, and the same three
  rings stood there for up to 18 s. So every beat winds them up a little, by less and less, and after 32 beats it has
  leveled off (`wound`).
- **On a Drop the figures get a mirrored twin** for 12 beats, which fades until the 24th. The two of the bass cross in
  the middle. In their heart are either those of the middle, with the treble on both sides, or those of the treble,
  with the middle on both sides, and the next Drop has the other. When all of them were apart, or when two rings stood
  next to each other, they were a pair of eyes. A ring runs over the glass and dies in the rim, which lights up where
  it is hit.
- **With a Song Map the figures change 30 ms after the beat of the Drop, and on a first play at once.** There the Drop
  is only known 70 ms after its beat, so its notes are too, and whatever is added is late. Until the figures change
  the rings stay as they are, although `build` is over on the beat. They once jumped back to twice their size for two
  frames.
- **The figures of a Drop grow along with its ring**, within half a second. When they had all of their size and light
  in one frame, macOS's detector took a Drop after a Build for flashing (30 of 100 in the waltz, in a small window),
  although none of the tool's own counts did. The ring is only as bright as the beams for the same reason, and the
  beat of the Drop lights up nothing until the picture changes.
- **By the Hits there is a Drop too.** While there is no beat to go by (`clockConfidence` 0) nobody hears a Drop, and
  `Comeback` takes its place: the bass that is back after four seconds without any. In the test songs it finds every
  Drop within 20 ms. It also finds where the bass first comes in, and that may stay.
- **Without a Build the light of a Drop takes a moment.** Then there are no rings that the twin and the ring could take
  the place of, so all of it was added to the figures in one frame, and macOS's detector gave that 14 of 100, and 41 in
  Mono. The twin is still there at once. But the ring, and what it adds to the beams, the glass and the rim, comes up
  over 0.15 s then (`surprise`). It is always so by the Hits, and also on a first play when the bass of a song first
  comes in after a while.
- **Every Section has another tube**: green, amber, blue. All of their colors are about as bright as each other for
  the eye, also in the Palettes. There, a tube is three places next to each other, and the table in `scopeColor` says
  where they begin, because every Palette has places that are gray or nearly black. One Section in three used to be a
  dark one. The tube changes with the figures and at once, because halfway from amber to blue is gray.
- **It fills any window.** The bass takes most of the width up to 32 × 9, the two inside of it are up to 1.6 times as
  wide as high, and rings get wider only in a very wide window. In a narrow one all lines are finer and have less
  light.
- **With Reduce Motion** nothing jumps, swings or runs over the glass. What a beam has drawn goes out where it is
  while the next figure comes up (`leaving`), in 0.9 s, one beam after the other, or all three for a Drop, a Build and
  a new Section. There is always at least three quarters of the light. They went dark before they changed once, and
  then a Drop was a black screen for a second. The tremor has a fifth of its size, and the phosphor glows two and a
  half times as long.
- **Options.** Tube is how round the glass is and how much it mirrors. Afterglow is how long the phosphor glows (at 1
  it is down to a third after half a beat) and somewhat how brightly, because twice as long and half as bright looked
  like nothing at all. Focus is how wide the spot is, and Grid how bright the grid is.
- **It costs** 1.1 ms at 2880 × 1800 and 2.9 ms at 5120 × 2880, and 105 MB with the canvas. A twin doubles the beams, and with
  Reduce Motion the old figures are drawn beside the new ones for 0.9 s.

### Rain (`RainVisualizer` + `RainEvening`, `RainStreet`, `RainNight` and `RainPane` + the `rain…` shaders)

A street at night behind a wet window. The eye is on the glass, so everything out there is a disk of light, and the
drops on the pane each show the whole street upside down. On a Drop a gust blows the water off, and for a bar or two
the street is in focus: houses, shops with people at their tables, neon signs, cars at a crossing, people under
umbrellas and the towers behind them.

1. **The street** is drawn once, when the visualizer is made: walls, road and sky into a picture of 3,000 × 1,500 that
   has the light of the lamps, of the shops and of the sky in three of its channels, and in the fourth how well each
   place mirrors. In a frame it only gets its colors, and out of focus is one of its mipmaps.
2. **The lights** are strips of two triangles, some 450 of them. What the eye sees of a light is its shape spread by
   a circle of confusion, so it is a rectangle with round corners. With a large circle that is a disk with a slightly
   brighter rim, and with none it is a window or a sign with something painted on it. The rim gets wider and weaker
   the larger the light itself is, or a sign has a line inside of its disk. So the street comes into focus without a
   blur over the picture, and in between everything is as sharp as it should be. What is nearer than 20 m keeps a
   small circle even then, which is what makes it look like a photograph. The road has the same lights once more,
   drawn out downward.
3. **The same street, 320 pixels high and always sharp**, is what the drops show.
4. **The water** is a sum of bumps in a texture of half the size, once a frame, with the size of each drop beside it.
   Where the sum is above an edge there is water, so two drops that touch have a neck. What has wiped the mist is in
   another texture, and beside it where a drop lies, because a small bead under a large one made a crease in it.
5. **The glass** goes over the street: mist, which is the street from small mipmaps and gets a texture of a quarter of
   the size, and the drops as lenses. The mist is as soft as something 38 pixels high, whatever the size of the
   canvas. By the number of a mipmap the lights in it got sharper with every pixel more, and kept their edges on a
   display with 5K.
6. **`HDRFinish`** makes it glow and brings it to the canvas.

- **The street is the spectrum.** Bass is in the large windows and lamps next to the window, the middle in the signs
  and shops further down, and treble in the windows of the towers. Each light listens to a few bands around its own
  place. Whatever is large does that slowly (`Afterglow`). The towers and the bulbs on their wires are small enough to
  follow the bands of the moment, and they get only a third of the beat, or nobody could tell the hats in them from
  the kick. Music has less and less the higher up one listens, so what is quiet up there counts for more
  (`rainHeard`). The drops sparkle with the treble as well, each part of the window with bands of its own.
- **A beat runs down the street.** On every Pulse the lights on one side flare, the near ones first and the last ones
  0.2 s later, and on the next one those on the other side. On the first beat of a bar it is both. Drops land on the
  glass at that moment, always at least one and usually three or four, and what slides goes a stretch and stops. In a
  roll without a clock, where Hits come as fast as Pulses can, each one lights less.
- **It doesn't wait for a beat to rain.** By the Hits there can be half a minute between two Pulses, in the loudest
  part of a song and right after the gust. The glass stayed empty and stood still. After 1.25 s without a beat single
  drops land and run at times of their own, more of them the louder it is. Until then a large drop lands on a beat or
  not at all, because nobody could tap along to others.
- **In focus the beat is on the walls and on the road**, because a sharp lamp is too small to carry it. A sharp lamp
  rests at a seventh of its light so that its flare can be seen at all, its light on the walls and the sidewalk swells
  with it, and a bright place runs along every reflection toward the eye. The bulbs on the wires hardly have a beat,
  so they rest at 0.7, or they look switched off.
- **Mist is for the quiet.** It belongs to a quiet song and to a Build. Through a loud verse there is half as much and
  fewer beads, and the dark sky always has fewer of both, so that the picture has a place where nothing happens.
- **A Build holds the water back.** More rain comes down and nothing runs any more, so the drops swell. The glass
  mists up, the lights get dimmer and the cars wait at a red light. How far it gets depends on what is known: on a
  first play the Drop comes when `build` is at about a half, and with a Song Map at 1.
- **The Drop is a gust.** It crosses the pane in 0.4 s and takes nearly all of the water with it. Four of them in a
  row come from four sides. The street is in focus behind it for six beats, the traffic light turns green in the same
  frame, and then the mist comes back. Where only the Hits lead, nobody knows of a Drop, and it is the bass that comes
  back (`riseHit`). Then it stays in focus for four of their beats, which with most songs is the
  least there is, 2.2 s.
- **Another Section is another hour and another chair**: sodium lamps under a blue sky, cold white ones, or a violet
  night that belongs to the signs. In the Palette Own the signs trade their colors with it. There are three hours and
  five chairs, so it takes fifteen Sections until a picture comes back. On a Drop the chair is a cut, which the mist
  hides, and the colors take as long as the gust. When all of them changed in one frame, macOS's detector gave the
  waltz 17 to 20 of 100 in the Palette Violet. Between Drops all of it drifts.
- **Every evening is another one** (`RainEvening`). Its number deals the street, which is one of five, the first of
  the fifteen pictures, where the drops land, and which cars and people are out. Tests and `make visualizers` always
  get evening 0 (`Dealing`). Not every seed makes a good street, so look at a new one from every chair, sharp and out
  of focus, before it goes on the list.
- **Nothing that is sharp may move or flare much.** With the street in focus the camera only sways by half a percent
  of the height, because the signs near the end of the street crossed from cell to cell of the flash check while it
  drifted. A sharp sign gets half of the light that a beat gives a disk, and a window a quarter. While the gust is on
  its way the lights hold back as well.
- **What hangs on a wall is a trapezoid.** Its far edge is shorter than the near one by as much as it is further away.
  With the same height on both sides every shop leaned out of its house.
- **Whatever stands in the street is sorted by how far away it is**, in every frame: the cars, the people, and the
  lamps with their posts, which people walk behind. The light that cars throw on the road comes before all of them.
  People walk from 92 m, where they come out of the haze, to 2.9 m, which is outside of the picture in every window.
- **Of a car that drives away one sees the back.** What its headlights throw on the road is ahead of it, around its
  dark outline, and behind it there is only the red of its tail lamps. Such a car begins 14 m behind the window, so
  that its light comes up into the picture from below. It began 4 m in front of it, and its light was there from one
  frame to the next. There are three outlines, a low one, a high one and a van, each with tail lamps of its own, and
  some of them are taxis.
- **`RainPane` has the water**, and everything in it is exact for the seconds that it is told: a push from a beat is
  used up at 6 a second, whatever the frame rate. A usual window has 370 to 590 drops on it and 900 at the end of a
  Build, and only a Build at 32:9 with Rain at 2 comes near the 2,400 that there can be. A drop that lands on a beat
  takes in the ones that are in its way, and at the limit it takes the place of the smallest one. With a limit of 620
  a wide window was full, and the beats were gone from the glass.
- **The small beads are on nobody's list.** Each has a place and a time of its own out of its number, and the vertex
  shader leaves out those that something has wiped away. They are counted from the middle of the window, so they stay
  where they are while it gets wider. How far apart they are goes by the height of the canvas (`grain`), and that only
  changes behind a gust, when none are left. When it followed the Render Scale all of them slid outward. Each new life
  of a bead, every gust and every evening has other numbers, or the same drops come back at the same places. They come
  in patches, or the window looks like a glass of soda.
- **A lamp in a dark Palette gets some white** (`rainPaint`). Deep blue and violet are dark however strong they are,
  so in Violet the lamps were darker than what they light up.
- **A copy of the street that is used between two mipmaps shows its texels as a grid**, and as rays around every light
  where the mist changes how soft it is. So the mist only mixes whole levels, each with a cubic filter.
- **With Reduce Motion** there is no gust and no cut. The street comes into focus over a second, seen from the same
  chair, and the next one waits until it is out of focus again. The view doesn't sway, and everything goes at half of
  its pace. `FrameComposer` halves the Speed for that, and it leaves a quarter of a Pulse, which is meant for light.
  The water takes three times that, and slows down no further by itself, or it stands.
- **It can run all night.** The clock goes in a circle of 1,024 seconds. The beads, the people and the falling rain go
  through theirs a whole number of times in it.

Options: **Rain** is how much falls and runs. At 0 there are still a hundred drops or two, and one lands on every
beat. **Mist** is how much of the glass is foggy, and at 0 every light keeps its rim. **Lights** is how large the disks
are. **Wind** is which way the water leans.

At 2880 × 1800 on an M6 it takes 1.8 ms with the street in focus, right after a Drop, and 4.8 ms at 5120 × 2880. A verse
takes about a sixth more than that, and a Build a quarter. It has 148 MB with the canvas.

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
       // The rings run outward, and most of the way on the beat. The Count can wait, so a little goes by the time.
       float way = (leaps(u) + 0.2 * u.time) * u.speed;
       float ring = 0.5 + 0.5 * sin((r * u.p[kRippleCount] - way) * 6.2832);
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
   `cymaticsSeed`/`cymaticsStep` first: `GPUParticleSystem` will run them for you,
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
   over a drawable. [Several passes, light and the past](#several-passes-light-and-the-past)
   has one to copy.

3. **Register it.** Give `RippleVisualizer.descriptor` a line in
   `VisualizerRegistry.swift` (or call `VisualizerRegistry.shared.register(_:)` at
   startup — the hook a future external-bundle loader would use). `make screenshots`
   reads that file too, which is why it is one line per visualizer. Then give it a
   row in the table of `optionSlotsMatchTheShaderConstants` in `VizUniformsTests`.
   That test compares its slots with the row, so copy the numbers from the constants
   in your `.metal` file. It fails until the row is there.

4. **Check it.** `make visualizers ARGS=ripple` draws it to three test songs, without the
   app, and measures it. See [Checking a visualizer](#checking-a-visualizer). With
   `--thumbnails` it makes the picture that `VisualizerRegistryTests` asks for. Somebody who has
   never seen it chooses it in the gallery by that picture, which can be as small as 96 points
   across, and reads the tagline once the pointer is on it.

5. **Put it on the site.** Give it a line in `web/scripts/pictures.json`, with a moment of a test
   song and what is to be seen then, and run `npm run pictures ripple` in `web/`. The page takes its
   name and tagline from the descriptor and makes room for it.

That's the whole job. The Xcode project includes every file under `Synesthia/` by itself
(don't edit `project.pbxproj`), and the gallery, the Visualizer menu, options UI, and settings
persistence all follow from the descriptor. So does a shortcut, for the first nine in the registry:
⌘1 to ⌘9, and there is no ⌘10.

### Several passes, light and the past

What to start from when one fragment function isn't enough. `NightDriveVisualizer` is all of this in use.

```swift
final class RippleVisualizer: Visualizer {
    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let rings: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            rings = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "rippleFragment", pixelFormat: HDRFinish.format)  // of the scene, not of the canvas
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try RippleVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
    }

    func draw(_ frame: VisualizerFrame) {
        guard let scene = finish.scene(for: frame.target),
            let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene]))
        else { return }
        encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
        encoder.setFragmentTexture(frame.music.past, index: 0)
        encoder.setFragmentBytes(of: frame.music.now, index: 3)  // the inputs take 0 to 2
        encoder.drawFullscreen(pipelines.rings)
        encoder.endEncoding()
        finish.draw(frame, HDRFinish.Look(exposure: 0.9 * frame.uniforms.intro))  // last: it asks for the canvas
    }
}
```

And in a `.metal` file of its own:

```metal
#include "Shared.h"

// Rings of bass that run outward, four beats from the middle to the corners or so.
fragment float4 rippleFragment(FSQuadOut in [[stage_in]],
                               constant VizUniforms& u [[buffer(0)]],
                               constant float& now [[buffer(3)]],
                               texture2d<float> past [[texture(0)]]) {
    float away = length((in.uv - 0.5) * float2(u.resolution.x / u.resolution.y, 1.0));
    float bass = heard(u, bandAgo(past, now, 0.08, away * 4.5));
    // Light, so there is no curve here and no sRGB.
    return float4(tint(u, 0.6 * away, float3(0.05, 0.40, 1.00)) * bass * bass, 1.0);
}
```

The order of a frame is always the same: whatever has a memory moves on by `dt`, then kernels and small
textures, then the picture into `scene`, then the finish.

- **Put what has a memory into a value of its own** that takes `VizUniforms` and gives back what the
  shaders need, like `NightRide` or `HearthFire`. It is tested without a GPU. Mirror its struct in the
  `.metal` file, all of it `Float`s, with a `static_assert` on the size there. Two fields that changed places
  have the same size, so a test on this side writes a number into each and asks the shader for it by name.
  `SharedShader.File` in the tests does that, and lets a test call any other function of your file too.
- **What travels must not stop when the Count does.** Every shipped build has only the kicks to go by in system audio,
  and there `u.beats` and `leaps` wait for the next one. The first Night Drive stood still in almost half of the frames of the
  waltz. Give such a thing an odometer. `frame.music.beats` is one: it goes on at the tempo while the Count waits. With
  a beat to go by it is as fast as the Count, but its whole numbers aren't the beats.
  If something has to arrive on the beat, do as `NightRide.drive` does: go by the Count while `clockConfidence` is above
  0, go on at the tempo otherwise, and catch up when the clock comes back. The tool plays the songs without the
  clock too, but it has no limit for this. So test it with a `SongFollower` that nobody listens for (`of: nil`) and
  kicks 1 and 1.5 s apart, as `theCarGoesOnWhileTheCountWaits` does.
- **In `scene` a color is an amount of light**, and nothing in it is encoded or tone-mapped. `HDRFinish`
  adds the glow, applies the film curve, turns the sum into sRGB and dithers it. The dither comes last,
  because any filter or blend after it would undo it.
- **Strong isn't the same as colorful.** Everything far above 1 comes out white. A line that should be pink
  stays at 1 or so in its strongest channel and gets its strength from the glow around it. Keep the
  hot white for the one thing that deserves it.
- **A pure red comes out as orange or pink**, or it would flash long before any other color does. `HDRFinish` sees to
  that with `mildRed` from `MildRed.h`, whatever the Palette and the sliders are. `Look(mildness: 0)` keeps it red. That is
  for red lights that are small or stay on, and has to be measured in every Palette.
- **A picture on paper**, with ink and not with light, needs neither glow nor curve. It works in light all
  the same, draws straight into `frame.target`, and ends its fragment function with
  `encoded`, `mildRed` from `MildRed.h` and `dithered`, in this order, as Ink and Marbling do.
- **For depths or several samples** make an `OffscreenTarget` with `format: .depth32Float` or
  `samples: 4`. Those stay in the GPU's tile memory and cost next to nothing. Resolve the samples into `scene`
  (`storeAction = .multisampleResolve`), and tell every pipeline of the pass the same `depthFormat` and
  `samples`. Let depth run from 1 in front to 0 far away (`clearDepth = 0`, `.greaterEqual`). The other way
  around, distant things have no precision left and flicker.
- **`dfdx` and `fwidth` are wrong now and then where two triangles share a pixel**, if it has several samples.
  On the hills of Night Drive that made dark dots along the seams. `nightLandFragment` asks an
  `interpolant` for the value at two sides of the pixel instead, which costs nothing that can be
  measured. What isn't a position is `[[centroid_perspective]]`: the middle of a pixel can lie outside of a
  triangle that covers it, and seen from the side the value there can be anything.
- **Draw a line no thinner than a pixel, and make it dimmer instead.** Where lines lie closer together than
  two pixels, return their average. `nightLandFragment` does both, and without it a grid boils
  toward the horizon.
- **Whatever scrolls for hours gets its randomness from `scatter`** and the number of its row. `hash21` loses
  its precision with a large float, and the noise turns into stripes.
- **Look at every Palette.** Mono, Ocean and a pale cover are lighter than what you design with. At first Night
  Drive had a milky sky and lines without a color in them. Its lights are now brought up to what their
  strongest channel can do, with a limit on how much light that may be (`nightNeon`), and its sky is the Palette
  squared (`nightShade`).
- **Two opposite colors meet in gray.** A blue sun that turns golden within a second is a gray one for half
  of that. Make such a change in a tenth of a second or send it through a third color.
- **Whatever passes the camera counts as flashing**, even if nothing lights up: a bright line that sweeps
  over a spot is a rise and a fall. With two rows and four hi-hats a second and a light on every beat,
  Night Drive had seven of those right after a Drop, on 55% of a 10° field. Dim what is close, and see to
  it that treble also has something steady, because brightness that hops around with every hi-hat is the first
  thing that has to go.
- **What comes toward the camera is out of the picture before it gets there.** So something that has to
  arrive on a beat arrives some way ahead. The first gate of Night Drive stood where the camera would be on
  the Drop, and it had left the picture three beats before. The second stood on the row that a beat
  lights up, where all but the legs of it was outside. Work out where the thing is in the picture, at 1:1
  too, and let a test do the same. `NightRideTests` asks the shader's own `nightProject`.

### Checking a visualizer

`make visualizers` compiles the app's shaders and visualizers into a small tool and draws from
that, so what it shows is what the app will show. All of it takes a quarter of an hour to twenty minutes for one
visualizer, most of that for the sliders and the evening, and just the pictures take a few seconds.

```bash
make visualizers ARGS="ripple --only sheet"           # its contact sheet, to look at
make visualizers ARGS=ripple                          # every check there is
make visualizers ARGS="ripple --only beat,small"      # beat and flashing again
make visualizers ARGS="ripple --only palettes"        # flashing in the other Palettes
make visualizers ARGS="ripple --only sliders"         # … and with every slider at its ends
make visualizers ARGS="ripple --only between"         # … and at three places on the way to each
make visualizers ARGS="ripple --only evening"         # … and in whole songs, one after another
make visualizers ARGS="ripple --only beat --draft"    # a number while working, without waiting
make visualizers ARGS="ripple --only entry --thumbnails"
make visualizers ARGS=--help
```

- **Look at `sheet.jpg` first.** It has the same visualizer in silence, a verse, a Build, a Drop
  and a break, with Reduce Motion, without the Beat Clock, in a small and in a wide window, and
  without the bass, the middle and the treble. The last row has a Build, the moment before its Drop, the Drop
  and the break in a song that has a Song Map. `options.jpg` has Sensitivity, Speed and every option
  at both ends and every Palette, with a made-up cover for Cover.
- **Then read `report.md`.** Each number stands next to its limit: whether the picture follows the beat, whether it
  flashes, what it does with each third of the spectrum, what it costs, and whether it holds up at 30 and 120 frames a
  second, in silence and after ten minutes. [When one is done](#when-one-is-done)
  explains the limits. Every built-in passes all of them. For flashing that means every Palette with the sliders where
  they start, every end of a slider in the visualizer's own Palette and in Mono, and three places on the way to each end
  in its own. "Not checked", above the table, is what you have to see to yourself.
- **What it draws to is what the app would know.** The test songs are played through the app's own Beat
  Clock and `SongFollower`, a buffer of sound at a time, with Readings that were stored once. Nothing
  in it goes by the time of day, so the same code always gets the same song.
- **Beat and flashing are measured twice**, with the Beat Clock and by the Hits alone ("by Hits"). For
  flashing every Pulse is as strong as it can get ("strongest"), because the next song may have that
  much energy all the way through.
- **Flashing is also looked for in the last six seconds of three Builds and the Drops after them**, and there
  once more "with a map". Only with a Song Map does `build` get to 1, and only then does `toDrop` say
  anything. And once more "without a Build", at 480 × 480. That is a song on its first play whose bass first
  comes in after a while: there is a Drop, and `build` has been 0 all the time. None of the test songs has
  one, so the tool takes the Build away from those that they have. "With a short Build" is the same with one
  that began only four bars before the Drop.
- **Red counts by two definitions**, whichever finds more. WCAG 2.2 goes by how far a color moves in
  the CIE diagram, and WCAG 2.0 by how much red comes and goes. Each finds a strobe that the other one
  misses ([Red close to black](#red-close-to-black)).
- **Flashing is also measured in every other Palette**, at 480 × 480. In a large window nobody looks
  at those.
- **And with each slider and each option at its ends**, one at a time and at that size, in the visualizer's
  own Palette and in Mono, the lightest, there only in the Builds. With two sliders at once, with one in some
  other Palette or with one in a large window, it can still flash.
- **And with each slider in between**, at a quarter, half and three quarters of the way to each end, in the Builds and
  their Drops. Both ends can pass when what is between them doesn't: macOS's detector gave Bars 26 of 100 at a
  Sensitivity of 0.4 and 8 at 0.2, and Spectrum Tunnel 15 at a Speed of 0.4 and nothing at 0.2 or 1. If a visualizer gets
  a high number there, go through that slider in small steps.
- **The passages come at different times after launch**, from none to fifty minutes, because what
  drifts looks different then.
- **An evening is all three songs from beginning to end, and once more**, without a break. A visualizer that
  goes somewhere is somewhere else after some minutes, and every passage begins in the same place. The neon sign
  that is in Rain's picture in the second round of the house song lit up a third of a 10° field with every stroke of a
  roll, and Event Horizon's camera dived into its disk by the Hits as it does on a Drop. Both had passed
  everything else.
- **macOS's detector is only right while nothing else uses the GPU.** Then it says the same about the same frames
  every time, to the last digit. Next to other measurements it said anything from 0 to 32 of 100 about frames that
  are a 0, and 0 to 18 about an 18, so there neither a miss nor a pass counts. How busy the CPU is doesn't matter.
  The tool asks two that take turns with every frame. If they don't agree, it draws the passage again, up to four
  times, until they have said the same twice in a row. If they never do, that is a 100 of 100, and the terminal says
  that something else used the GPU. It isn't in the report. A 100 without that is a flash, or a picture that macOS
  can't judge. That they agree is no proof, because both can miss the same flash. So quit whatever draws before a
  whole run.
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

- **`--draft` is for working on one.** It leaves out GPU time, which is too high while others draw, and macOS's
  detector, which is wrong then. So it needn't wait until other checkouts have measured, and several can run at once.
  But it disturbs a whole run on the same Mac, so start none while one is measuring. All the other numbers are the same.
  The last run has to be a whole one.

Everything lands in `build/visualizers/runs/`, a folder per run and about 55 MB per visualizer.
`build/visualizers/latest` is the last one. Costs only compare on one Mac, and while it has nothing
else to do.

### When one is done

This goes for every visualizer, built in or new, and `make visualizers` checks all of it. The report has the number of
the point next to each result.

"The passages" are ten seconds each, on a First Play and at 1920 × 1200. They begin at 14 and at 37.9 seconds in the
house, at 13 and at 32.8 in the drum and bass, and at 20 in the waltz. Those at 37.9 and 32.8 begin with a Drop.

1. **On the beat.** In every passage at least 0.40 of all that gets brighter or darker goes by the place in the beat
   (the beat share), and the 50 ms with the most change begin within 50 ms of a true beat.
2. **No flashing** in the passages, by [all four limits](#the-limits-for-flashing). It also passes at 480 × 480, because
   a small window is harder, and there in every Palette and with each slider at either end. The passages come at
   different times after launch, up to fifty minutes. Two of macOS's detectors look at each of them. If they don't agree,
   something else used the GPU, and the passage is drawn again, up to four times. The passages also pass without the
   clock, as a shipped build draws system audio. So do the last six seconds of three Builds with the Drops after them,
   with the clock, without it and in a song that has a map, and Drops that have no Build before them or only four bars of
   one. In those Builds every slider passes at a quarter, half and three quarters of the way to each end too, and in Mono
   at the ends. And all three songs pass by our own counts from beginning to end, twice without a break, at 480 × 480 with
   the clock and at 2560 × 720 without it.
3. **All three thirds of the spectrum.** With the bass, the middle or the treble filtered out of the sound, the busiest
   twentieth of the picture changes by at least 3% in every passage. At 3 to 5% one sees the difference when one knows
   where to look, and at 11% nobody could miss it. The filters cut at 240 Hz and at 2 kHz, the clock and the song stay
   as they are, and the automatic gain is off, or it would turn up what is left. 640 × 400 is enough for it.
4. **At most 3 ms** at 2880 × 1800, as the median of 60 frames right after the first Drop in the house, and at most
   250 MB of GPU memory. That is for the M6 in a Mac mini, and only a report from there counts. If an M1 is four times
   slower, that is 12 ms and still fits 60 frames a second. [Nobody has tried one](roadmap.md#what-nobody-has-measured).
   During a Crossfade two of them share a frame.
5. **At any frame rate.** At 30 and at 120 frames a second, beat share and brightness are within a tenth of what they are
   at 60, over the moments that all three have in common.
6. **In silence** it goes on moving. The busiest twentieth of the picture changes by at least 1% within a second. The
   brightness is between 1% and 95%, there and in the passages.
7. **For ten minutes**, if it keeps a picture or particles from one frame to the next. With 75 seconds of the house on
   repeat at 640 × 400, the round after ten minutes is as bright as the second one, to within a tenth.
8. **From the start.** After five seconds of drawing along unseen and one more on the canvas, it is at most a third
   brighter or darker than a run that has been playing for 20 seconds. That is checked at 25, 37.9 and 60 seconds of
   the house, at 640 × 400.
9. **At most eight Options**, with a row for their slots in `VizUniformsTests`, a tagline, a default Palette, a
   thumbnail, and tests for its CPU half if it has one.

The rest takes eyes and ears.

- You can tap along to ten seconds of it with the sound off, and with the sound on the two belong together.
- You can tell which part moves with the bass, which with the middle and which with the treble.
- A Build, a Drop and a new Section each look different, also the first time a song plays.
- Nothing important is cut off or missing at 480 × 480 and at 32:9.
- No more than five bright stripes stand side by side over a large part of the picture, because
  [no check looks for that](#stripes-that-stand-still).
- It is good to look at, for some minutes, with music you like. That goes for a local build started with
  `-playerIntegration NO` as well.

The 0.40 and the 50 ms are somebody's reading of many pictures. Below 0.40 one can watch for a while without knowing
where the beat is. The measure isn't fooled easily: the same frames sorted by a tempo that the song doesn't have get 0.12
at most, and a pulse that comes half a beat late in the house is found to be 234 ms off.

#### The limits for flashing

`Flash.swift` in `scripts/visualizers` has four. Three come from WCAG, and the fourth is macOS's. To pass them is a good
sign and no proof of conforming to WCAG.

[Success criterion 2.3.1](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html) allows more
than three flashes in a second only on less than a quarter of any 10° of the view. A flash is a pair of opposite changes
of at least 10% of full luminance, with the darker side below 80%, or a pair of changes to and from a saturated red. The
picture is averaged over 160 × 100 cells, and 10° are taken as a fifth of its width, as on a 27-inch display at arm's
length.

Taken by the letter, with cells this small, that forbids nearly everything that moves, because every thin line that passes
a cell makes it flash. So there are three counts, and none may cover more than 25% of any 10°.

| Count            | Limit     | What it finds                                                                                                                                                                                                       |
| ---------------- | --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| In step          | 25%       | Cells that flash too often and turn at the same moment, whichever way. So strobes, also when half of the stripes get brighter while the others get darker. Above seven flashes a second it has to be the same frame |
| In patches       | 25%       | Patches of 1.25° that flash too often, together or not. Fine lines average out in them                                                                                                                              |
| Red              | 25%       | Cells or patches that go to or from a saturated red too often, counted in both of these ways and [by two definitions](#red-close-to-black)                                                                          |
| macOS's detector | 10 of 100 | `MAFlashingLightsProcessor` in MediaAccessibility, with which macOS dims flashing video. It gives each frame a number. A picture that it can't judge fails                                                          |

- **macOS's is stricter in one way and blind in others.** It gives a strobe over the whole screen at 2 Hz 53 of 100, and
  WCAG allows that. It misses a strobe between two grays or two reds, and stripes that trade places.
- **It wants the Mac to itself.** The same ten seconds got 0, 0 and 10 while three other checks were running. That is why
  runs take turns and why two detectors have to agree.
- **Strobes check the check.** `make visualizers ARGS=--self-test` draws some that have to fail, each by the counts that
  are there for it and by no others, and soft pulses that have to pass. A count that breaks shows there.
- **Every Pulse is at its strongest**, although the app has it follow the energy from 0.3 to 1, because the next song may
  have that much all the way through.
- **Builds are looked at three times**: on a First Play, by the Hits, where a roll of the snare makes two to three Pulses a
  second, and with a map, because only that brings `build` to 1. Each of the three has found flashing that the other two
  missed. With a map only the Builds are looked at, though. The rest of the song was once, in six visualizers, and none was
  over the limit.
- **The first minute isn't enough.** A picture that drifts can flash after 100 seconds and not before, as the first Nebula
  did.
- **One slider at a time.** Two at their ends at once can still flash, and nobody checks that.

#### Red close to black

Black has no place in the CIE 1976 diagram, and by that WCAG 2.2 says when red flashes. It took three attempts to deal with
that.

**The first rule jumped.** It put everything darker than 0.5% of white where white is, and everything else where its color
is. So a wall in a steady dark red, a trace brighter in one frame and a trace darker in the next, went from white to full
red and back, and counted as a strobe. Nobody can see that.

**The second lost something.** Every color gets 0.13% of white added before it is looked up, as if the display reflected a
little of the room. That takes the jump away and still finds a red strobe out of black, from 2.32% of the full red on. But
it asks for a dark end that is practically black, below 0.2% of the full red. A strobe between 1% and 40% of it didn't count
as red, because both have the same place in the diagram, and it didn't count as light either, because that is 8% of white.

**So there are two definitions now, and either is enough.** The other one is from
[WCAG 2.0](https://www.w3.org/TR/WCAG20/#general-thresholddef): one end is a red with at least 80% of its light in the red,
as in the first, and R − G − B changes by more than a sixteenth of the full red. It has no trouble with black, and none with
two reds in the same place. But it doesn't see a red below that sixteenth, so neither could go.

Three pictures of the self-test hold them there:

- `strobe-dark-red` goes between black and 3% of the full red. Only the diagram finds it.
- `strobe-deep-red` goes between 1.8% and 25% of it. Only R − G − B does.
- `embers` goes between 1.8% and 4.2% of it and must not count. By the first rule it had 100%.

**Nobody would call all of that a flash.** The definition was made for a whole screen. By R − G − B, orange flames that lick
over dark red bricks counted as a strobe, because the bricks have more than 80% of their light in the red and the flames
have less. It stays as it is all the same, and turning the light down is no way out: what passes that way leaves nothing to
look at. What helps is a red that isn't pure, and [Showing the beat](#showing-the-beat) says how that is done.

#### Stripes that stand still

[ITU-R BT.1702](https://www.itu.int/rec/R-REC-BT.1702) warns of more than five pairs of light and dark stripes when they fill
more than 40% of the screen, or 25% when they jump or trade places. What flows smoothly one way is exempt. No check here
looks for that, so whoever draws stripes has to count them. Pulsar is the one to worry about, and what was counted in
it is [with it](#pulsar-pulsarvisualizer--pulsarchart--pulsarcolors--the-pulsar-shaders).

### Ground rules

- **At most eight options.** Nobody looks through more, and `VisualizerRegistryTests`
  holds every visualizer to it.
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
- **End with tone mapping** if you add up light: `HDRFinish`, or `col / (1.0 + col)` in a
  single fullscreen shader.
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
- **`toDrop` jumps on the frame of a Drop**, from 0 to the next one or to 1,000. Whatever follows it jumps along, just
  when the camera shakes too, and bright lines that sweep the picture count as flashing.
- **Never multiply `time` by something that the music changes.** That jumps farther the longer the app runs. Nebula
  once did it with the treble and flashed from 100 seconds after launch on. Add it up over `dt` instead.
- **Simulate on the GPU, not in `draw`.** Anything per-element and parallel
  belongs in a compute kernel; `GPUParticleSystem` already has the buffers, the
  ping-pong, and the dispatch. A CPU loop in `draw` spends main-thread time
  inside the frame and caps out a couple of orders of magnitude earlier. State
  with a _time constant_ but no parallelism (Bars' meter ballistics) is the
  exception that stays on the CPU.
- **No code from Shadertoy.** Its shaders belong to their authors, and its default license rules out commercial use. Work
  from papers and formulas, and link to them in the visualizer's section here.
- **A name for a type can be taken** in the tool that draws visualizers, because it compiles everything in
  `Synesthia/Visualizers` together with `scripts/visualizers`. `Stage`, `Run`, `Picture`, `Report`, `Voice` and `Passage`
  are. The functions in `Shared.h` are `static inline`, and an entry point needs a name that is unique in the app.
