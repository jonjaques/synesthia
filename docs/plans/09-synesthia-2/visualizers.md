# The seventeen visualizers

Part of [Plan 9](../09-synesthia-2.md). Every one of these has been drawn already, from real sound,
by a sketch in [`sketches/`](sketches/README.md). The picture shows one frame of each.

![One frame of each of the seventeen](visualizers.jpg)

A sketch shows that the idea works and roughly what it costs. It is not the visualizer. Most of them
ignore the Palette, and they know nothing of Reduce Motion.

They do know the song, as far as the app will on its first play. The next picture was drawn with
nothing but what is known up to each moment.

![Six sketches in a verse, a build, a Drop and a break, on a first play](first-play.jpg)

## What the sketches do today

Measured on the Mac mini (M6), before any optimizing. The last three columns have the worst of five
passages in three songs. [measurements.md](measurements.md#whether-one-can-see-the-beat) says how
they come about.

- **GPU ms** of a frame at 2880 × 1800 with bloom, right after a Drop. At most 3 is the limit for
  now. At 5120 × 2880 it is 2.3 to 2.8 times as much.
- **Beat share** is how much of what changes in the picture repeats with the beat. Under 0.40 the
  beat is hard to see.
- **Flashing** is the share of the worst 10° of the view that flashes more than three times a
  second. 25% is the limit.
- **Bass / middle / treble** says what happens when that third of the spectrum is filtered out of
  the sound. It is the change in the busiest twentieth of the picture, in percent of full
  brightness. At 3% one can see it.

| Wave   | Visualizer    | Size |   GPU ms | Memory | Beat share | Flashing | Bass / middle / treble |
| ------ | ------------- | ---- | -------: | -----: | ---------: | -------: | ---------------------: |
| First  | Night Drive   | L    |      0.8 | 102 MB |       0.61 |      12% |        5.6 / 6.4 / 0.0 |
|        | Event Horizon | M    |      1.8 |  49 MB |       0.53 |       0% |        4.4 / 6.3 / 0.1 |
|        | Silk          | M    |      2.0 | 228 MB |       0.52 |       0% |              0 / 0 / 0 |
|        | Cymatics      | M    |      2.4 | 131 MB |       0.54 |       0% |        2.1 / 0.1 / 0.2 |
|        | Fireworks     | M    |      2.9 | 126 MB |       0.49 |      17% |              0 / 0 / 0 |
|        | Mycelium      | M    |  **4.3** | 247 MB |       0.50 |       0% |        6.3 / 6.9 / 5.5 |
| Second | Ink           | M    |      1.3 | 120 MB |       0.68 |       3% |        8.1 / 8.1 / 4.1 |
|        | Ferrofluid    | L    | **10.3** |  81 MB |       0.60 |       8% |        2.6 / 4.1 / 0.0 |
|        | Pulsar        | L    | **10.2** |  81 MB |       0.53 |       8% |       10.8 / 8.4 / 1.2 |
|        | Kaleido       | M    |      2.5 | 165 MB |       0.59 |       8% |       5.7 / 11.2 / 1.1 |
|        | Laser Show    | L    |  **8.7** |  57 MB |       0.43 |      22% |        1.8 / 2.5 / 0.5 |
|        | Medusa        | L    |  **3.3** |  49 MB |       0.49 |       2% |        5.5 / 0.7 / 0.1 |
| Third  | Marbling      | L    | **11.0** |  81 MB |       0.79 |      11% |              0 / 0 / 0 |
|        | Murmuration   | M    |      1.2 |  88 MB |       0.72 |       0% |              0 / 0 / 0 |
|        | Cathedral     | M    |      2.6 |  49 MB |       0.42 |       3% |        1.0 / 0.7 / 0.0 |
|        | Lissajous     | L    |      0.9 | 103 MB |       0.46 |      14% |       20.2 / 7.5 / 7.0 |
|        | Rain          | M    |  **3.9** |  96 MB |       0.57 |       5% |        8.7 / 6.6 / 0.2 |

Bold costs too much, and the entries below say what to do about it. L means that the drawing has to
work in another way than in the sketch, or that the app needs something new for it. The five
visualizers in 1.4 cost 0.11 to 0.19 ms on an M5, so even the cheapest of these asks for four times
as much. That is why there is a limit.

The beat is done. In all of them the picture changes most right on the beat of the song. The 50 ms
in which that happens begin at most 14 ms from it, and in Lissajous 42, because its trace is the
sound itself and follows loud kicks that fall between two beats. All of them pass the flash check at
this size. In a window of 480 × 480 two don't, Pulsar and Laser Show.

**The bands are not.** Four sketches don't listen to them at all, Cymatics only hears how loud it
is, and only Mycelium, Ink and Lissajous react to all three thirds. Treble is weak nearly
everywhere. "Reactive means banded" is the rule this app is built on, so in most entries this is the
larger part of what is left to do.

## When one is done

This goes for every visualizer. An agent can check all of it with `make visualizers` (package 2).
Its numbers go into [progress.md](progress.md).

"The passages" are ten seconds each, on a first play and at 1920 × 1200. They begin at 14 and at
37.9 seconds in the house, at 13 and at 32.8 in the drum and bass, and at 20 in the waltz. The two
that begin at 37.9 and 32.8 begin with a Drop.

1. **On the beat.** In every passage the beat share is at least 0.40, and the 50 ms with the most
   change begin within 50 ms of a true beat.
2. **No flashing** in the passages, by [all four limits](measurements.md#flashing). It also passes
   at 480 × 480, because a small window is harder, and there in every Palette and with each slider at
   either end. In the Builds each slider also passes at a quarter, half and three quarters of the way
   to each end. The passages come at different times after launch, up to fifty minutes. Two of macOS's
   detectors look at every frame in turns. If they don't agree, something else was using the GPU, and
   the tool draws the passage again, up to four times, until they have said the same twice in a row. If
   they never do, it counts as 100. The passages also pass without the clock, as
   [a shipped build](../09-synesthia-2.md#without-the-clock) draws system audio. So do the last six
   seconds of three Builds with the Drops after them, with the clock, without it and in a song that has
   a map, and Drops that have no Build before them or only four bars of one. In those Builds every end of
   a slider passes in Mono as well. And all three songs pass by our own counts from beginning to end,
   twice without a break, at 480 × 480 with the clock and at 2560 × 720 without it.
3. **All three thirds of the spectrum.** With the bass, the middle or the treble filtered out of the
   sound, the busiest twentieth of the picture changes by at least 3% in every passage. The filters
   cut at 240 Hz and at 2 kHz, the clock and the song stay as they are, and the automatic gain is
   off. 640 × 400 is enough for it.
4. **At most 3 ms** at 2880 × 1800, as the median of 60 frames right after the first Drop in the
   house, and at most 250 MB of GPU memory. That is for the M6 in the mini, and only a report from
   there counts. If an M1 is four times slower, that is 12 ms and still fits 60 frames a second.
   Package 0 tries the sketches on the MacBook Air and may change the number.
5. **At any frame rate.** At 30 and at 120 frames a second, beat share and brightness are within a
   tenth of what they are at 60, over the moments that all three have in common.
6. **In silence** it goes on moving. The busiest twentieth of the picture changes by at least 1%
   within a second. The brightness is between 1% and 95%, there and in the passages.
7. **For ten minutes**, if it keeps a picture or particles from one frame to the next. With 75
   seconds of the house on repeat at 640 × 400, the round after ten minutes is as bright as the
   second one, to within a tenth.
8. **From the start.** After five seconds of drawing along unseen and one more on the canvas, it is
   at most a third brighter or darker than a run that has been playing for 20 seconds. That is
   checked at 25, 37.9 and 60 seconds of the house, at 640 × 400.
9. **At most eight Options**, with a row for their slots in `VizUniformsTests`, a tagline, a default
   Palette, a thumbnail, and tests for its CPU half if it has one.

The rest takes eyes and ears. Judge it yourself from the contact sheets and go on. What only music
and a person can tell goes into one issue for all seventeen, at the end of the run.

- You can tap along to ten seconds of it with the sound off, and with the sound on the two belong
  together.
- You can tell which part moves with the bass, which with the middle and which with the treble.
- A build, a Drop and a new Section each look different, also the first time a song plays.
- Nothing important is cut off or missing at 480 × 480 and at 32:9, and with Reduce Motion it is as
  its entry says under "Calm".
- No more than five bright stripes stand side by side over a large part of the picture, because the
  check can't see [that risk](measurements.md#not-measured).
- It is good to look at, for some minutes, with music you like. That goes for a local build started
  with `-playerIntegration NO` as well.

## Showing the beat

The clock says when, the bands say what and how hard. How to say "when" was the hardest part of the
sketches, and these are the lessons.

- **Move on the beat, and rest in between.** It works better than anything that lights up.
  `leaps(u)` is the beat count as something that jumps ahead on every beat and nearly stands until
  the next. Give it to whatever turns, flies or flows. But by the Hits it waits for the next one, and
  [whatever travels must not](../../visualizers.md#several-passes-light-and-the-past).
- **Light has to travel or stay small.** A picture that gets brighter as a whole on every beat trips
  macOS's flash detector. A ring, a shot along a beam or a wave through a flock doesn't.
- **Large areas are never a pure red.** It flashes sooner than any other color, and also where something
  orange moves over it. [`MildRed.h`](../../../Synesthia/Visualizers/MildRed.h) takes the purity out of it.
- **Let areas grow and not radii.** Most of a ring that opens evenly appears at the end, about 70 ms
  after the beat. Work out the area first and take the square root.
- **Do the same on every beat.** Fireworks opened three shells on some beats and one on others, and
  nobody could have tapped along. With two on every beat, and larger ones on the first of a bar, one
  can.
- **Everything else holds still.** Twinkle, noise and slow drift drown the beat. Cut them by half
  and look again.
- **Scale it by `beatStrength`.** It is low while the clock is unsure and in calm parts, and 0 when
  there is no beat.

## Porting a sketch

One commit or branch per visualizer: `<Name>Visualizer.swift`, `<Name>.metal`, a line in the
registry and a row in `VizUniformsTests`. Those last two will conflict when several are open, and
whoever merges them keeps both. The sketch's uniforms map onto the app's like this.

| Sketch                                              | App                                                                      |
| --------------------------------------------------- | ------------------------------------------------------------------------ |
| `beat`, `strength`                                  | `beat`, `beatStrength`                                                   |
| `beats`, `beatPhase`, `bar`, `barPhase`             | the same names                                                           |
| `beatInBar`, `perBar`                               | `beatInBar`, `beatsPerBar`                                               |
| `sinceBeat`, `toBeat`, `sinceBar`, `leaps`, `inBar` | the helpers of those names in `Shared.h`                                 |
| `section`, `secPhase`                               | `section`, `sectionPhase`                                                |
| `energy`, `build`, `drop`                           | the same names                                                           |
| `sinceDrop`, `toDrop`, in seconds                   | the same names, counted in beats. "Not known" is 99 here and 1,000 there |
| `vocal`, `drum`, `bassI`, `other`                   | `vocal`, `drum`, `bassLine`, `other`                                     |
| `kick`, `hat`                                       | `kick` and `trebleBeat`, the Analyzer's Envelopes                        |
| `bass`, `mid`, `treble`, `level`, `bands`           | the same names                                                           |
| `hist`, `wave`, `xy` (textures and buffer)          | `frame.music`, and for `xy` see Lissajous                                |
| `neon(t)`                                           | `tint(u, t, own)`: the Palette, or `own` when it is set to Own           |
| `fsPost`                                            | `HDRFinish`                                                              |
| `fsPostFlat`, for pictures on paper                 | `displayed` from `Shared.h`, straight into the canvas                    |

Things that will go wrong otherwise:

- **The sketches run at exactly 60 frames a second.** The app draws up to 120, and 30 behind other
  apps. A trail that fades by `* .905` a frame, or an agent that takes one step a frame, is twice as
  fast on a MacBook Pro. Simulations take fixed steps of 1/60 s, none or several per frame. Fades
  become `pow(k, dt * 60)`.
- **A first play has no warning.** On a song the app doesn't know, `toDrop` says nothing, `build` is
  somewhere between 0.35 and 0.56 when the Drop comes, and the Drop is known about 0.07 s after it
  lands. So the look of a build has to be there at 0.3, and it has to last when the build goes on
  for longer than expected.
- **Many people have no clock.** In a shipped build system audio only has
  [the Hits](../09-synesthia-2.md#without-the-clock). The values mean the same, but beats come
  unevenly, a Drop never does, `build` stays 0, and who is playing isn't known. A visualizer that
  keeps its best for the Drop has to be worth watching without one. In the sketches Kaleido flashes
  too much that way, and Cathedral does in a small window.
- **Who is playing comes late.** On a first play `vocal`, `drum`, `bassLine` and `other` follow a
  new part of the song after 2 to 7 seconds. They can set a mood. What has to happen at once goes by
  the beat, the bands or a Hit.
- **`beats` is a Float.** After two hours of music it moves in steps of 1/1000 beat, and after ten
  in steps of 1/128. Whatever has to glide with the beat uses `beatPhase`.
- **The canvas changes size while it plays**, with the window and with Render Scale. A texture that
  carries state has to be resampled into the new size. `OffscreenTarget` hands back undefined
  contents.
- **`bgra8Unorm` is not sRGB.** The sketches write linear light into an sRGB target. `HDRFinish` has
  to do that conversion itself.
- **Beat 8 needn't begin a bar.** The number of a beat says nothing about bars, and a waltz has
  three beats in one. Night Drive, Marbling and Fireworks take the first beat of a bar from `inBar`,
  which works for past and coming beats too. Whatever sweeps in 8 or 16 beats, as the ring in
  Kaleido does, ignores the bars.
- **CPU-written buffers** need one copy per frame in flight. The sketches wait for the GPU and get
  away with one.
- **Warm-up.** Ink, Mycelium, Murmuration and Kaleido need 6 to 14 seconds until they look like
  their pictures. Before an automatic switch they draw along unseen for five. After a pick by hand
  they come in at once, so the picture has to be worth watching while it grows.
- **Windows have other shapes.** In a square one, Event Horizon's disk and Ferrofluid's pool are cut
  off at the sides. At 32:9 one can see where Night Drive's hills end, and Kaleido and Mycelium
  leave the sides empty.

**No code from Shadertoy.** Its shaders belong to their authors, and as far as I know the default
license rules out commercial use. The sketches were written from the papers and formulas linked
below. Rain and Cathedral had come too close to well-known shaders, so I wrote both again from the
geometry.

In the entries, whatever isn't marked "to do" can be watched in the sketch. "Calm" is what Reduce
Motion changes on top of what the host does, which is to soften pulses and halve the speed.

## First wave

### Night Drive

A synthwave road toward a striped sun. The road moves exactly one grid row per beat.

- **Beat.** The row in front of you lights up, brighter and pink on the first of a bar.
- **Bands.** The hills. Bass raises the ridge beside the road, and the slopes behind it belong to
  the middle. The peaks at the edge belong to treble, and they are too low and too far out to be
  seen. The newest sound stands next to you and runs off to the horizon.
- **Build and Drop.** The sun sinks and the land gets dark. On the Drop the sun is back within a
  beat and bounces, and a ripple of light runs down road and hills. Sections change the hour, from
  dusk to night to dawn.
- **How.** A grid of 88 × 110 cells, raised in the vertex shader by the last 32 beats of spectrum,
  with anti-aliased lines.
- **Left to do.** Bring treble closer to the road and give it a height of its own. More hills for
  wide windows. It is the cheapest of the six and goes first, to prove the whole path, so
  `HDRFinish` and `MusicTextures` are part of it.
- **Calm.** Every second row lights up, and the camera doesn't sway.
- **Options.** Hills, Sun, Haze, Grid.

### Event Horizon

A black hole with its light properly bent, so the far side of the disk shows above and below it.

- **Beat.** A bright ring runs outward through the disk. The last four are still on their way.
- **Bands.** Each radius of the disk glows with its own band, bass next to the hole and the middle
  further out. Treble is at the rim, where the disk is too thin to show it.
- **Build and Drop.** The camera backs away and the disk goes dim. On the Drop the camera falls in,
  the disk flares, and a wide wave runs out through it.
- **How.** Up to 150 steps along a bent ray of light per pixel, at half size, after
  [Bruneton](https://ebruneton.github.io/black_hole_shader/paper.pdf). The tables in that paper
  would make it cheaper still.
- **Left to do.** Treble needs another place, such as sparks along the edge of the hole. Detail in
  the disk at full size, for which MetalFX upscaling is the first thing to try. In a narrow window
  the camera has to back away.
- **Calm.** The camera keeps its distance.
- **Options.** Tilt, Disk Size, Stars, Ring Strength.

### Silk

Close to three million points a frame settle into sheets and threads of light.

- **Beat.** The figure lights up and is tugged out of shape, as hard as the drums play.
- **Bands.** To do. Bass widens the sheets, voice and middle light the slow, dense strands, treble
  the fast thin threads. Today only the drums do anything.
- **Build and Drop.** The figure draws itself together. The Drop lets go, and it is another one.
- **How.** The shape is a [Clifford attractor](https://paulbourke.net/fractals/clifford/). 140,000
  seeds take 28 steps each in a compute kernel, and all but the first 8 add a point to a buffer.
  Every four bars the points are handed over to another attractor. Blending the parameters instead
  makes the figure collapse on the way. Six figures have their center and size measured.
- **Left to do.** The bands. More than six figures.
- **Calm.** It changes figure once per Section, and nothing tugs.
- **Options.** Threads, Afterglow, Spin.

### Cymatics

Sand on a vibrating plate. The bar picks the figure, the beat shakes it loose.

- **Beat.** The grains jump off their lines, and the plate glows between them.
- **Bands.** To do. The bass of a bar sets how many folds the next figure has, the middle how fine
  its pattern is, treble how far the grains jump. The sketch goes through eight fixed figures and
  only trembles more the louder it is.
- **Build and Drop.** The plate shakes harder until the lines blur into a haze of sand. On the Drop
  it stops, and a figure with twelve folds snaps together and stays for four bars.
- **How.** 900,000 grains walk down the slope of a standing wave's square, plus noise. The figures
  are sums of 3 to 8 plane waves, which look richer than the
  [textbook Chladni plates](https://github.com/luciopaiva/chladni).
- **Left to do.** The bands.
- **Calm.** A figure lasts four bars.
- **Options.** Grains, Shake, Plate, Symmetry.

### Fireworks

Rockets that leave early, so that the shells open on the beat.

- **Beat.** Two shells open, larger ones on the first of a bar, and their flash lights the smoke,
  the houses and the water. Their rockets took off about a second before. That only works because
  the clock knows the beat a second ahead.
- **Bands.** To do. Bass sets how large the shells are, the middle of what kind, treble how much the
  sparks crackle.
- **Build and Drop.** During a build the rockets climb and hang there, a few more with every bar.
  The Drop opens them all.
- **How.** Closed-form ballistics for every spark, so nothing is stored and any moment can be drawn
  directly. Each spark has a tail of 14 points. A small feedback texture is the smoke.
- **Left to do.** The bands. A rocket needs a memory. In the sketch its place, kind and size follow
  what plays right now, so it can jump or vanish in the air when the music changes. Settle all of it
  at launch, and let only the moment of opening move when the clock changes its mind. A test shows
  that a rocket in the air survives a change of energy. More kinds of shell: willow, palm,
  crossette, crackle. The flash goes through all 48 shells for every pixel, and only those that just
  opened matter.
- **Calm.** One shell per bar, slower and larger.
- **Options.** Shells, Smoke, City, Wind.

### Mycelium

Three colonies grow toward their own scent and away from each other's, like slime mold.

- **Beat.** A ring of light runs out from the center and pushes everything ahead of it.
- **Bands.** Bass, middle and treble each feed one colony.
- **Build and Drop.** The colonies are drawn toward the center. On the Drop they burst, and the
  empty middle fills again over the next bars. Every four bars they steer differently, so nets turn
  into rivers and back.
- **How.** 1.2 million agents after Jeff Jones, with the rules varied over time as in
  [interactive-physarum](https://github.com/Bleuje/interactive-physarum), lit as if the trails had
  height.
- **Left to do.** 4.3 ms. The pattern is soft, so the trails can live at two thirds of the canvas,
  with fewer agents on them. It also grows slowly. After ten seconds of music it is still a quarter
  too dark, and after five it can be less than half as bright as it should be. So it has to start
  from something that looks grown, such as agents set out along a net and not in three round clouds.
- **Calm.** The ring only glows and doesn't push.
- **Options.** Colonies, Reach, Wander, Relief.

## Second wave

### Ink

Pigment in water on wet paper. It is a bright picture, which the app doesn't have yet.

- **Beat.** The water surges, and a drop of pigment falls into it, larger on the first of a bar.
- **Bands.** Five brushes circle the page, each with a band of its own, from bass to treble. The
  pigments change every two bars.
- **Build and Drop.** The brushes come a little closer together. To do: on the Drop all five let go
  at once in opposite directions.
- **How.** Stam's stable fluid, as in
  [FluidDynamicsMetal](https://github.com/andreipitis/FluidDynamicsMetal), on a 384 × 216 grid with
  22 pressure steps. The dye lives at two thirds of the canvas and is read with a sharper filter, so
  it stays crisp.
- **Left to do.** The Drop. The page fills up over time, so pigment has to fade faster when a lot of
  it is there. In silence it is an empty sheet, and a brush should go on drawing faint lines.
- **Calm.** Half the push.
- **Options.** Flow, Pigment, Paper, Swirl.

### Ferrofluid

A pool of black liquid over a magnet, with a ring of spikes for every band.

- **Beat.** A wave runs through the spikes from the middle out, and two colored lamps flare in the
  liquid.
- **Bands.** Each ring stands as high as its band, with bass in the middle. The rim only gets as far
  as two thirds of the spectrum, so treble is missing, and the bass could do a little more.
- **Build and Drop.** The spikes draw back to the middle, and one grows taller than all others. On
  the Drop it falls, and a wave runs to the rim.
- **How.** A ray march over a height field, up to 110 steps. The idea is from
  [this shader](https://www.shadcn.io/shaders/ferrofluid-shader).
- **Left to do.** Rings for treble. And 10.3 ms, but a height field can be a mesh, with its normals
  from a texture of heights. A mesh is also what made Spectrum Tunnel cheap.
- **Calm.** The camera stands still.
- **Options.** Spikes, Pool, Lamps, Film.

### Pulsar

Seventy-four ridgelines in the manner of the
[1970 plot of the pulsar CP 1919](https://www.scientificamerican.com/blog/sa-visual/pop-culture-pulsar-origin-story-of-joy-division-s-unknown-pleasures-album-cover-video/).

- **Beat.** Light runs back through the lines.
- **Bands.** Every line is a spectrum, with bass in the middle and treble at both ends. The lines
  stand still, and the last eighteen beats move back through them.
- **Build and Drop.** The camera sinks to the height of the lines and they dim. On the Drop all of
  them light up, and it stays as a ridge you can watch travel away.
- **How.** A loop over all lines for every pixel.
- **Left to do.** 10.2 ms. Draw the lines as strips, front to back and with a depth buffer, each
  with a black skirt that hides the ones behind. They are as many pixels wide in a small window as
  in a large one, and at 480 × 480 so thick that they fail the flash check with 98%. Let the width
  follow the window. And keep a line darker than a tenth of full brightness where nothing rises. 74
  bright lines on black are the kind of [stripes](measurements.md#not-measured) that some people
  can't bear even when they stand still.
- **Calm.** Nothing more to do. It is the calmest of all.
- **Options.** Lines, Height, Tilt, Color.

### Kaleido

Video feedback folded into a mandala.

- **Beat.** The mandala grows and turns by one step, and its figures are drawn brightest.
- **Bands.** Five circles swell, each with its band, from bass to treble. A ring is the waveform.
- **Build and Drop.** It nearly stops growing. A Drop begins a Section, and every Section folds the
  picture another number of times. To do: the Drop turns the zoom around.
- **How.** A feedback texture with a slight warp, which is the idea behind
  [MilkDrop](https://www.geisswerks.com/milkdrop/milkdrop_preset_authoring.html), and a fold when it
  is shown. The average brightness rides along in the alpha channel to hold the exposure. What is
  drawn has to stay inside the wedge that gets folded, or the picture goes black.
- **Left to do.** The Drop, more treble, and colors from the Palette. Two things keep it from
  flickering, so keep them. It moves in steps on the beat, and each line is drawn along the whole
  way that the picture moves in a frame. Drawn in one place, the lines leave a comb behind. That
  failed the flash check, and its gaps change with the frame rate.
- **Calm.** No zoom, only the turn.
- **Options.** Folds, Zoom, Trails, Spokes.

### Laser Show

A club stage in fog, with a new cue every bar.

- **Beat.** The beams sweep one step, and a shot of light runs out along each.
- **Bands.** The LED wall is the spectrum, and too small to count. To do: the lower lasers follow
  the bass, the upper ones treble, and the fog the middle.
- **Build and Drop.** All beams close to narrow fans and the wall goes dark. On the Drop they open
  across the room.
- **How.** Nine lasers with 59 beams run through four cues, all worked out per pixel, with noise for
  the fog. The crowd bobs with the drums.
- **Left to do.** 8.7 ms. Drawing each beam as a quad does away with most of it. Making all beams
  brighter on the beat fails the flash check at 66 of 100, so don't. At 480 × 480 it already fails
  by one percent, with 26% in step after a Drop.
- **Calm.** Beams stand still, and only the shots run.
- **Options.** Beams, Fog, Wall, Crowd.

### Medusa

Five jellyfish that take one stroke every two beats.

- **Beat.** Three of them stroke on the odd beats and two on the even ones, so every beat has its
  stroke. The tentacles trail behind.
- **Bands.** Each is meant to glow with a band of its own. Only the one in front does so for all to
  see, and that is the bass.
- **Build and Drop.** The light from above goes out, and they sink and dim. On the Drop it floods
  the water. To do: they all take one stroke together.
- **How.** A ray march through glowing bells and tentacles at half size, up to 54 steps for each.
- **Left to do.** The glow of the other four. And 3.3 ms, most of it in the tentacles. Draw those as
  ribbons and leave only the bells to the march.
- **Calm.** Slower strokes, and they stay where they are.
- **Options.** Count, Tentacles, Light, Depth.

## Third wave

### Marbling

Paint dropped on water once per beat and combed once per bar, as on the endpapers of old books.

- **Beat.** Two rings of paint open and push everything else aside. With three, a waltz flashed. On
  the last beat of a bar a comb or a swirl goes through all of it.
- **Bands.** To do. Bass, voice and hi-hats each get paint of their own color and size.
- **Build and Drop.** The comb stays away and the paint piles up. On the Drop one long stroke goes
  through all of it, over two bars, because a faster one flashes.
- **How.** Exact inverse maps after
  [Jaffer](https://people.csail.mit.edu/jaffer/Marbling/Mathematics), up to 200 of them per pixel.
  The picture follows from the beat count and from what each beat was like.
- **Left to do.** The bands. And 11.0 ms, because every pixel goes back through everything. Strokes
  that have come to rest can go into a texture, drawn from scratch each time so that it never blurs,
  a strip per frame. That is nearly all of them. A comb rests after 2.5 beats, and the stroke of a
  Drop after 8. The texture has to be larger than the window, because strokes pull paint in from
  outside.
- **Calm.** Paint falls on every second beat and opens slowly.
- **Options.** Drop Size, Comb, Grain, Paper.

### Murmuration

130,000 starlings over a sunset.

- **Beat.** The flock surges, and a dark wave of banking birds runs through it, which is what real
  ones do when a falcon strikes.
- **Bands.** To do. Bass pushes the heart of the flock, the middle stretches it, treble ruffles its
  edge. Today only the drums do anything.
- **Build and Drop.** To do. The flock tightens to a dark ball. The Drop splits it in two, and it
  finds itself again over the next bars. Sections move the sun.
- **How.** Birds steer by the average speed and density in a coarse 3D grid, so none of them has to
  look for its neighbors.
- **Left to do.** All of the above.
- **Calm.** No waves.
- **Options.** Birds, Hour, Falcon.

### Cathedral

A flight down the nave of a building that is folded out of itself.

- **Beat.** The flight leaps ahead, and a ring of light runs on in front.
- **Bands.** The windows, each with a band of its own, but so faintly that hardly anything can be
  seen of it. To do: sort them by height, with bass near the floor and treble under the roof, and
  let them shine.
- **Build and Drop.** The light goes down until little more than the windows is left. On the Drop
  everything shines. The flight goes by beats, so a faster song flies faster.
- **How.** Seven rounds of reflection in a box and in a sphere, marched at half size, with a tube
  kept free for the camera.
- **Left to do.** At 0.42 its beat is among the hardest to see. Large smooth walls show terraces,
  because the shading counts steps. Take the shade in corners from a few samples of the distance
  instead.
- **Calm.** Half the speed. The horizon doesn't roll.
- **Options.** Speed, Light, Haze, Stone.

### Lissajous

An old oscilloscope that draws the left channel against the right. It is named after the figures
that come out.

- **Beat.** The trace swells and the glass glows. The afterglow takes half a beat to fall to a
  third. With a shorter one the trace flashes.
- **Bands.** The trace is the sound itself, so all three thirds are in it, but nobody can tell them
  apart. To do: low, middle and high get a beam each, with a color, a size and a focus of its own.
- **Build and Drop.** The trace closes to a circle. The Drop doubles it, mirrored. Sections change
  the tube from green to amber to blue.
- **How.** The last 760 samples are one beam of 6,000 short quads, brighter where it is slow, with
  an afterglow. Mono music would only be a diagonal line, so part of a delayed copy is mixed in. The
  size of the trace is evened out within a tenth of a second, so that the swell decides how large it
  is, and not a kick between two beats.
- **Left to do.** The bands. It is the only one that needs stereo, which the app mixes away today.
  Every Source, `TapFeed` and the Analyzer have to pass on two channels, and the last 4,096 samples
  of both go into a buffer, delayed like everything else. That is why it is an L. In a window of 480
  × 480 its change is up to 170 ms off the beat. In silence it is a dot, where a slow figure would
  be better.
- **Calm.** A longer afterglow.
- **Options.** Tube, Afterglow, Focus, Grid.

### Rain

City lights through a wet window, for the quiet end of the evening.

- **Beat.** Half of the lights flare.
- **Bands.** Every light out there belongs to a band, from bass to treble. To do: bass gets the
  large ones and treble the small ones, so that one can tell.
- **Build and Drop.** The rain gets heavier. On the Drop a gust clears the glass, and the street is
  in focus for a bar or two before it mists up again.
- **How.** The water is a height, and the glass bends light by its slope. Each drop is a small lens.
  Behind it is a layer of lights out of focus.
- **Left to do.** Treble, which doesn't show. And 3.9 ms. The height is worked out three times per
  pixel. Once, into a texture, is enough.
- **Calm.** No gust.
- **Options.** Rain, Mist, Lights, Wind.

## Not sketched

Ideas that came up in the research and may follow once these are in: a skyline equalizer, a lava
lamp, a Tesla globe, hexagonal pillars, code rain, stained glass, moiré, a soap film, light on the
floor of a pool, coral, paper cutouts, a pendulum wave, clockwork, a warp starfield, a circuit
board, a broken broadcast, storm clouds, magma.
