---
name: Synesthia
description: A darkened listening room. The chrome and the site are black and white so that the app's own light is the only color in the frame.
colors:
  ink: "#000000"
  raised: "#1c0a18"
  line: "#3b3038"
  line-soft: "#241d22"
  paper: "#ffffff"
  dim: "#c2b9bf"
  mute: "#978d94"
  accent: "#ff52b4"
  accent-lift: "#ff82c8"
  plum: "#2e0024"
  capture-tint: "#7163ff"
typography:
  display:
    fontFamily: "Syne, Helvetica Neue, Helvetica, sans-serif"
    fontSize: "clamp(2.75rem, 6.4vw, 6rem)"
    fontWeight: 700
    lineHeight: 1
    letterSpacing: "-0.035em"
  headline:
    fontFamily: "Syne, Helvetica Neue, Helvetica, sans-serif"
    fontSize: "clamp(2rem, 4.2vw, 3.75rem)"
    fontWeight: 700
    lineHeight: 1
    letterSpacing: "-0.035em"
  title:
    fontFamily: "IBM Plex Sans, Helvetica Neue, sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 600
    lineHeight: 1.35
    letterSpacing: "normal"
  body:
    fontFamily: "IBM Plex Sans, Helvetica Neue, sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 400
    lineHeight: 1.6
    letterSpacing: "normal"
  key:
    fontFamily: "-apple-system, system-ui, sans-serif"
    fontSize: "0.8125rem"
    fontWeight: 400
    lineHeight: 1.6
    letterSpacing: "normal"
rounded:
  xs: "0.375rem"
  sm: "0.5rem"
  md: "0.625rem"
  capsule: "9999px"
  app-pod: "16px"
  app-pod-inner: "10px"
  app-card: "24px"
spacing:
  rail: "clamp(1.25rem, 4vw, 4rem)"
  container: "90rem"
  pod-height: "56px"
  pod-inset: "6px"
  pod-gap: "12px"
  chrome-inset-x: "16px"
  chrome-inset-bottom: "20px"
components:
  button-primary:
    backgroundColor: "{colors.accent}"
    textColor: "{colors.ink}"
    rounded: "{rounded.md}"
    padding: "0.95rem 1.35rem"
  button-primary-hover:
    backgroundColor: "{colors.accent-lift}"
    textColor: "{colors.ink}"
  button-secondary:
    backgroundColor: "rgb(255 255 255 / 0.14)"
    textColor: "{colors.paper}"
    rounded: "{rounded.md}"
    padding: "0.95rem 1.35rem"
  button-secondary-hover:
    backgroundColor: "rgb(255 255 255 / 0.24)"
    textColor: "{colors.paper}"
  button-compact:
    backgroundColor: "{colors.accent}"
    textColor: "{colors.ink}"
    rounded: "{rounded.md}"
    padding: "0.6rem 0.95rem"
  film-button:
    backgroundColor: "rgb(255 255 255 / 0.14)"
    textColor: "{colors.paper}"
    rounded: "{rounded.sm}"
    height: "2.25rem"
  wall-picture:
    backgroundColor: "{colors.ink}"
    rounded: "{rounded.sm}"
  kbd:
    backgroundColor: "rgb(255 255 255 / 0.14)"
    textColor: "{colors.paper}"
    typography: "{typography.key}"
    rounded: "{rounded.xs}"
    padding: "0.2rem 0.45rem"
  chrome-pod:
    backgroundColor: "transparent"
    textColor: "{colors.paper}"
    rounded: "{rounded.app-pod}"
    padding: "{spacing.pod-inset}"
    height: "{spacing.pod-height}"
  gallery:
    backgroundColor: "transparent"
    textColor: "{colors.paper}"
    rounded: "{rounded.app-card}"
    padding: "14px"
  chrome-icon-button:
    backgroundColor: "transparent"
    textColor: "{colors.paper}"
    rounded: "{rounded.capsule}"
    size: "32px"
  permission-card:
    backgroundColor: "transparent"
    textColor: "{colors.paper}"
    rounded: "{rounded.app-card}"
    padding: "28px 32px"
    width: "430px"
---

# Design System: Synesthia

## Overview

**Creative North Star: "The Darkened Listening Room"**

Synesthia's interface is an unlit room, and the app's own output is the only light source in it. That single idea generates every decision below. The room is black because the canvas is: most visualizers draw on black, so their pictures have no edge in it and need no frame to sit in.

The room exists across two very different media, and it behaves the same in both. In the app, the chrome is glass floating over a live Metal canvas: two pods along the bottom edge, one for the sound and one for the picture, a status line at the top, and after three seconds of pointer stillness all of it fades out and the room goes dark except for the visual. On the site, the first thing is a film of the canvas at full width, with a timeline under it like the one in the app, and everything after that is large pictures and few words. Nothing on the site stands in for the product. The app's own code draws every picture and film there.

The voice is precise and says how things work, because somebody who cares that the picture really follows the music is who this is for. What the site shows first is not a number but what the numbers are good for: the same song in different eyes, and the moment of a Drop in each of them. Three things this system is explicitly not: the neon VJ/EDM aesthetic (no synthwave grids, no glowing gradient chrome, because saturation belongs to the canvas), the SaaS landing page (no gradient mesh, no floating 3D mockups, no logo wall, no testimonial cards, no pill buttons), and any simulated product output whatsoever.

**Key Characteristics:**

- Black, and white on it. The color budget goes to what the app draws
- One color of its own, the icon's magenta, on what downloads the app and on what has the focus
- Flat. No shadows, no frames, no cards on the site
- Chrome that can disappear completely, and does
- One wide, slightly odd display face, and a plain one for everything that has to be read
- Every picture of the product is drawn by the product

## Colors

Black, white, three grays with a little of the icon's magenta in them, and that magenta itself. The icon has been magenta on plum since 2.0. Up to 1.4 it was indigo, and so was the site.

### Primary

- **Icon Magenta** (`#ff52b4`): The outer ring of the icon, and the only saturated value on the site. It is the fill of the button that downloads the app, the focus ring (2px, 3px offset), the selection, and the line that marks the Drop among the moments of a song. On hover the button goes to `#ff82c8`. It has 7.1:1 against black, so it could be text, and it still isn't: it means that something can be done here, or that this is the Drop.
- **Icon Plum** (`#2e0024`): What is behind the rings in the icon, and one band of the site: the last one, with the download. Nowhere else, or it stops being the end of the page.
- **Capture Purple** (`#7163ff`): App only. The disc behind the symbol of the Source while the app listens to it, matched to macOS's own menu-bar audio-capture pill rather than to `.systemIndigo` (`#5856d6`), which is visibly darker than the chip it sits beside. The one place in the app that overrides a system color, and the comment in `SourceButton` explains why.

### Neutral

- **Black** (`#000000`): The room. Page background, the backing of every picture, and the browser's theme color.
- **White** (`#ffffff`): Primary text on the site, and everything on glass in the app, where the canvas behind it is arbitrary and only full white with a shadow is sure to be legible.
- **Dim** (`#c2b9bf`): Prose, descriptions, links at rest.
- **Mute** (`#978d94`): What may be overlooked: the underline of links, the footer, "Last updated".
- **Line** (`#3b3038`) and **Soft Line** (`#241d22`): Rules between rows, and the edge of the header on the text pages.
- **White at 14%**, 24% on hover: The surface of every quiet control on the site, as in the app's own chrome.

### Named Rules

**The Color Belongs to the Product Rule.** No surface, border, glow or wash on the site has a color, except for the plum of the last band. If a part of the page feels dull, the answer is a larger picture of the app, not a more colorful page.

**The Magenta Means Something Rule.** Icon Magenta is for the download, the focus and the Drop. It is never decoration, never a heading and never an accent on a word.

**The Palette Coefficients Are Canonical Rule.** The app's five fixed palettes (Prism, Ember, Ocean, Violet, Mono) are cosine palettes, `a + b·cos(2π(t + d))` per channel, defined once in `Palettes.wave` and mirrored in `Shared.h`. (Own and Cover have none: one is a visualizer's own colors, the other comes from the cover that is showing.) Those coefficients are the only source of truth. The site has no swatches of its own. Its picture of the Palettes is one frame of a visualizer in each of them, drawn by the app's code, so it can't differ.

## Typography

**Display Font:** Syne (with Helvetica Neue, Helvetica, sans-serif)
**Body Font:** IBM Plex Sans (with Helvetica Neue, sans-serif)

**Character:** Syne was drawn for an art center outside Paris that is called Synesthésies. Its bold is wide and a little wrong in the right places, which is enough of a voice for a page that is otherwise black. Plex Sans does the talking.

In the app there is no custom typography at all: every label uses a SwiftUI semantic text style (`.headline`, `.callout`, `.subheadline`, `.caption`, `.title3`, `.largeTitle`, and `.callout.monospacedDigit()` for the values of the options). That is a deliberate native-first choice — it inherits San Francisco, Dynamic-Type-adjacent behaviour, and the user's own accessibility text settings for free.

### Hierarchy

- **Display** (700, `clamp(2.75rem, 6.4vw, 6rem)`, 1, −0.035em, balanced wrap): One per page, and once more over the download. "Music you can see."
- **Headline** (700, `clamp(2rem, 4.2vw, 3.75rem)`, 1, −0.035em): Section headings. Nothing above them: a heading that needs a label over it says too little.
- **Title** (Plex 600, 1.0625rem, 1.35): Names of visualizers and sources, and the questions on the support page.
- **Body** (400, 1.0625rem, 1.6): Prose in Dim. The measure is capped at the point of use, between `42ch` and `56ch`.
- **Keys** (the system's own face, 0.8125rem): Keycaps, because ⌘ and ⇧ look right in no other.

### Named Rules

**The One Weight Rule.** The display face ships exactly one weight (700) and the body face two (400 and 600), because no others are asked for. Every weight is a font download on every visit. Check `astro.config.mjs` before you set one.

**The App Never Names a Size Rule.** No `Font.system(size:)` for text in the app. Semantic styles only, so the user's text-size and accessibility settings reach the UI. (Icon glyphs are the sole exception — `ChromeIconButtonStyle` sizes symbols explicitly, because those are drawn shapes, not type.)

## Layout

**The site** has one gutter. `.rail` (`padding-inline: clamp(1.25rem, 4vw, 4rem)`, `max-width: 90rem`, auto margins) holds the header, every section and the footer, so nothing can drift a few pixels out of alignment. The film is the exception and goes from edge to edge, and it gives way before the words do: on a laptop the name, the sentence and the button are on the first screen together with it. The wall of visualizers is a grid of six columns in a pattern of twelve that repeats, with one large picture and two small ones beside it in every second row. Whatever is left over fills the last row, so any number of visualizers fits. On a phone the first of every three takes the width and the other two share a row.

**The app** lays out on width thresholds measured from its own content, not device classes. From 860pt on, the pod for the sound is at the leading edge and the one for the picture at the trailing edge. That is where both fit with all that can be in them: the buttons of a Player and a timeline, or the longest sentence about what to do. Below that they lie on top of one another in the middle, equally wide, and the Source loses its name and keeps its symbol. A window can't be smaller than 460×380 (`minimumContentSize`). The gallery takes the place of both pods. It is as wide as its pictures need, up to the margins, and covers at most 64% of the height, so that there is always some canvas to judge a pick by. The card for a missing permission is in the middle of what the pods leave free, never under them. The bottom band sits 16pt from the side edges and 20pt from the bottom, with 12pt between pods. Everything in that band is exactly 56pt tall.

### Named Rules

**The One Rail Rule.** Every full-width band on the site uses `.rail`. A section that sets its own horizontal padding is a bug, not a variant.

**The One Height Rule.** Every pod in the app's bottom chrome is exactly 56pt (`chromePodHeight`), set by the tallest content (two lines of text beside a cover). Pods sizing themselves to their contents is what made the band read as three unrelated objects; do not let a new pod opt out.

**The Measure Rule.** Prose is capped in characters, never in pixels, and never left to the container.

## Elevation & Depth

Flat. The site has no shadows, no frames and no cards. A picture of the canvas is on black as the canvas is, and rows of text are separated by a line or by room.

The app's chrome is the exception that proves the rule: it floats over a live canvas, so it has to be a material rather than a tone. That is real Liquid Glass (`.glassEffect`, `.interactive()` on the two pods). Route every new chrome background through the `chromeGlass` modifier; nothing else in the app is allowed to call `glassEffect` directly.

### Shadow Vocabulary

- **Glyph shadow** (`shadow(color: .black.opacity(0.35), radius: 3, y: 1)`): App only, applied by `chromeForeground()` _inside_ the glass so it lands on the glyphs and not on the capsule. Invisible against dark material; the entire point is the frame where a bright canvas pushes the glass light and white-on-glass has no guaranteed contrast.

### Named Rules

**The Light Comes From the Work Rule.** On the site nothing gets a shadow or a glow, a picture of the app included. What is bright in it is bright enough.

**The Glass Is One Modifier Rule.** All chrome material in the app goes through `chromeGlass(in:interactive:)`. It owns how the chrome looks; a direct `glassEffect` call compiles fine and goes its own way the next time that changes, which nothing catches.

## Shapes

Rounded rectangles, and circles only for what is a symbol and nothing else. The site's radii are modest, because this is the page of a Mac app and its controls should look like they came from the same place as the app's: keycaps 0.375rem, pictures on the wall and the buttons of the film 0.5rem, buttons 0.625rem. The film and the rows of moments have none. Nothing on the site is a pill.

In the app, both pods have the same 16pt corners (`PodShape`). They used to be a rounded badge between two capsules, which read as three things that had met by accident. Each now begins with a square picture, the cover on the one and the visualizer on the other, and a square needs a corner that its own can follow. The status banner has the same 16pt, and the gallery and the permission card, which are larger, have 24pt. Buttons that are only a symbol are circles.

Borders are hairlines: 1px of Line on the site, `.white.opacity(0.14)` on glass, `0.5pt` white at 16% around artwork, 1pt around the pictures in the gallery, and a 1px soft-white capsule (18% white) instead of a `Divider()` inside pods — the system separator colour reads as a hard dark scratch over glass.

### Named Rules

**The Concentric Rule.** A shape nested inside a rounded shape takes the outer radius minus the inset, so the curves stay parallel. A pod is the reference implementation: 16pt outer, 6pt inset, 10pt for the picture in it. The gallery does the same with 24, 14 and 10. Never nest a radius by eye.

**The Rounded Rect, Not Pill Rule.** Site controls are rounded rectangles (0.625rem), and so is whatever has words on it in the app. Only a symbol by itself gets a circle.

## Components

**Character: tactile and confident.** Controls should have presence at rest — a legible surface, a real edge, an unmistakable affordance — and should reward a press. This is the system's target, and the site's buttons already meet it.

**Where the implementation lags — read this before "matching the existing style".** Parts of the current build are markedly more reticent than the doctrine above, and reproducing them is not the same as being consistent:

- `ChromeIconButtonStyle` renders non-prominent glyphs at 78% white with a fully transparent backing disc at rest (`0` opacity, 10% on hover, 18% pressed). Its scale-on-press (0.96) is the tactile part; the resting invisibility is not.
- `PodDivider` and the pod menus rely on 18–72% white overlays rather than any surface of their own.

Closing that gap is future work with a real constraint: these controls sit on glass over arbitrary moving color, so "more presence" must come from the pod's own material and geometry, not from raising opacity until the glyph glows. Any change here is verified against a bright canvas frame, not a dark one.

### Buttons

- **Shape:** Gently rounded rectangle (0.625rem), inline-flex, 0.5rem gap between icon and label, `line-height: 1`, never wrapping.
- **Primary:** Icon Magenta fill, black text, `0.95rem 1.35rem` padding. It is the download and nothing else, once in the header, once in the hero and once at the end. It always names the channel ("Download on the Mac App Store", "Download for macOS") except in the header, where a bare "Download" is unambiguous because only one is shown.
- **Hover / Focus:** The fill lifts to `#ff82c8`, and the secondary's from 14% to 24% white, over 0.18s. Focus is the global ring, 2px of Icon Magenta at 3px, never removed and never restyled per component.
- **Secondary:** White at 14%, white text, same padding and radius. The second download channel, the button that turns on the film's sound, and those in the viewer. Only ever one magenta button in a pair.
- **Icons:** Inline SVG at `1.125rem` (`1rem` compact), `fill-current`, `aria-hidden`. Never an icon font, never an `<img>`.

### App chrome buttons

- **Shape:** 32×32pt circle, semibold SF Symbol at 15pt; the prominent variant (play and pause) is a filled disc at `size + 6`. A click counts up to 4pt around it, which is up to the next one.
- **States:** Hover disc at 10% white, press at 18%, scale 0.96 on press, 0.12s/0.1s ease-out. Prominent variants stay at full white and take no backing disc.
- **With words:** "Connect Music", "Listen" and "Choose…" in the pod for the sound have a surface at rest, because they have to be found and not remembered: 16% white, 24% on hover, 32% pressed with a scale of 0.97. Their corner is the pod's minus their own inset, 6pt.
- **Distinctive:** The symbol of the Source is the only colored control in the app: white on a Capture Purple disc while the app listens, matching macOS's own capture chip. It says that somebody is being heard, so nothing else may have that color.
- **Contrast:** White comes from `.ink(_:)` and light surfaces from `.wash(_:)`, each with how much of it. With Increase Contrast the faint ones come up to nearly the rest. Never write `.white.opacity` for text in the chrome.

### Cards / Containers

The site has none. In the app, the card for a missing permission has 24pt corners, glass, `.white.opacity(0.14)` for its border and 28pt by 32pt of padding.

### Rows and lists

- **Style:** Rows and not cards. Each has a line above it, the first one too, and there is none below the last.
- **Order:** A source has its name above what it is. A key is at the right of what it does, as in a menu, and is still the term and comes first in the markup.

### Navigation

- **Site header:** `h-14`, on black, and it scrolls away with the page: the picture under it is what counts. The mark at 28px with the wordmark in the display face. Section links are Dim and white on hover, and hide below `sm`. The compact download button stays at every width. On the text pages the current one is marked with `aria-current="page"` and white.
- **App:** No navigation. There is no title bar text, no sidebar, no tab bar — the Source is a menu in the one pod, the visualizers are a gallery that opens from the other, and the traffic lights float directly on the canvas (`ChromelessWindow`).
- **Skip link:** First focusable element on every page, visually hidden until focused, then a white block at top-left.

### The Film (signature component)

What somebody sees first: 27 seconds of the Demo Track in several visualizers, cut the way the Director does it, on bar lines and on the Drop. It plays without sound, because a page that makes a noise by itself is closed, and "Play with sound" starts it from the beginning with it. Under it is the timeline of the app's own pod, with ticks for Sections and a dot for the Drop, taken from the Song Map. It is a real slider, which the arrow keys move by a second. The film stops when it is scrolled away, and it has a button to stop it. With Reduce Motion it doesn't start by itself. Phones get a smaller one.

### The Score (signature component)

The same five moments of one song, from a quiet one through the Build to the Drop and the calm after it, in as many visualizers as pictures.json has. The columns are the moments and the rows are the visualizers. It says without a sentence what the app does with a song, and it only works with frames of the same song at the same times.

### The Wall and the Viewer (signature component)

Every visualizer that the app has, in the order of the app, with its name and the line that the app itself says about it. Pointing at one plays it. Where nothing can point, the large picture in the middle of the screen plays, one at a time. A click opens it large, in a `<dialog>` with arrows and arrow keys. A link is named after its visualizer, so that it can be asked for by name, and what is to be seen is the picture's alternative text. Names, lines and order come out of the app's registry, and nobody types them in. The pictures come out of `npm run pictures`.

### The Artwork Tile (signature component)

The square at the leading edge of the pod for the sound, and the system's one piece of generative color. With real cover art it shows it; without — for every Player in the App Store build, and for Spotify in everything that ships — it draws a two-stop gradient sampled from the _current visualizer's_ palette at an offset derived from the album name via FNV-1a (not `String.hashValue`, which is per-process seeded and would recolor the same album every launch), plus a top-leading highlight at 22% white and the reporting player's icon in the corner over a blurred black scrim. It is a designed answer, not a placeholder: the tile belongs to the same picture as the canvas, is stable per album, and the player icon answers the question real artwork would have. Without a Player there is a music note in the middle, or a waveform for a microphone. It is never the symbol of the Source, which is at its own button in the same pod.

### The Gallery (signature component)

All visualizers at once, in the place of the pods. It is a tray and not a sheet: it covers no more of the canvas than it has to, and what somebody picks is to be seen above it while it stays open for the next one.

- **A picture** is 16:10 with a 10pt corner and its name below it, from 96 to 220pt wide. `GalleryGrid` puts them in as few rows as it can without making them smaller than 130pt, or than 80% of what would fit. Every row covers up to a fifth of the canvas. So six are in one row in any window from 890pt of width on, and in two rows of three below that. Five and one never happens unless they scroll, which is below 440pt of height in a window narrower than 690pt. 22 fit from about 900×550 on, and scroll in most that are narrower. Where they scroll, the last row in sight is cut through the middle of its pictures, or nobody would know that there are more.
- **The one that is on** has a 3pt white border and a bold name. **The one that the keys or the pointer are on** has a plate at 20% white behind it, and its two buttons on dark discs: the eye at the top leading corner, the heart at the top trailing one. Each has its corner for good, so what is hidden and what is a favorite can be told apart without reading the symbol. What is set stays to be seen on all the others: a filled heart, a crossed-out eye, and a picture at 35%.
- **The header** says the name and one sentence about it, and has the switch for "Change with the Music". Its text begins where the first picture does. The sentence is never cut: it has the room of the longest one (460pt), or two lines in a gallery that is too narrow for that. The keys are written next to it from 1020pt of gallery on, and otherwise in a line of their own below the pictures. `GalleryLayout` decides by how wide the gallery is, not the window.
- **Order:** favorites first, then that of the registry. It doesn't change while the gallery is open, or a picture would run away from the hand that marked it.

### The Timeline (signature component)

One 3pt line in the pod for the sound, where the artist is otherwise: a 9pt tick for every Section, an 8pt dot for every Drop, cut out of the line, and a 13pt head. What has been played is at 95% white and the rest at 28%. Under the pointer the mark that a click would mean grows, and the line above says where it goes ("Drop at 1:16"). The time at the end is always where the music is, and has room for the longest that this song can show, so the line keeps its length. It is there only for a song with a Song Map, and it has no loading state: without one, the artist is there.

### Inputs / Fields

- The app's options popover (360pt wide) is where the controls are, in three groups with a sentence-case header in secondary: Palette, Motion and what only this visualizer has. A control is one line: its name in a column of 104pt, a native `Slider` and its value with two decimals in monospaced digits. Once a value differs from its default by more than 0.005, a click on it puts it back, and an arrow says so.
- The palette picker is a row of 26pt-tall gradient swatches at 6pt radius, one for each palette the visualizer can have, each sampling nine stops of it; selection is a 2px white border against 1px at 15% white, plus an `.isSelected` accessibility trait.
- **The site has no inputs** except for the slider under the film: no forms, no search, no newsletter.

## Do's and Don'ts

### Do:

- **Do** put every full-width band inside `.rail`, and cap prose in `ch`.
- **Do** spend the color budget on the product. If a section feels flat, the fix is a larger picture, not a gradient.
- **Do** run new app chrome backgrounds through `chromeGlass(in:interactive:)`, and apply `chromeForeground()` inside it so the glyph shadow lands on the glyphs.
- **Do** keep every pod in the app's bottom band at exactly 56pt (`chromePodHeight`).
- **Do** derive a nested radius as outer minus inset (pod: 16 − 6 = 10).
- **Do** give every animated thing a stop: the film has a button, and with `prefers-reduced-motion` nothing on the site plays by itself. The app honors Reduce Motion by damping beat-driven flashing and smoothing brightness — a new visual with transient-driven luminance must too.
- **Do** keep the app's chrome pinned when VoiceOver or Switch Control is running (`CanvasChrome.isAssistedNow`) — auto-hide on pointer idle is hostile to anyone who never moves a pointer.
- **Do** ship real alt text that describes what the visualizer looks like, not "screenshot of the app".
- **Do** check `astro.config.mjs` before using a font weight; the display face ships one and the body face two.
- **Do** close the tactile-vs-reticent gap named in Components, verified against a bright canvas frame.

### Don't:

- **Don't** put a color on the site that isn't the icon's magenta or plum, and don't use those two for decoration.
- **Don't** put a label above a heading, or a word in another color inside one.
- **Don't** add a shadow to anything on the site.
- **Don't** use pills on the site or for the app's pods.
- **Don't** call `glassEffect` directly; `chromeGlass` does.
- **Don't** simulate, illustrate, mock up, or re-create the app's output. Pictures of the canvas come from `npm run pictures`, which runs the app's own code, and pictures of the window from `make screenshots`. Say which one it is only where somebody could take it for the other.
- **Don't** hardcode a text size in the app; semantic styles only (icon glyph sizes excepted).
- **Don't** use `Divider()` inside a glass pod — the system separator reads as a dark scratch. Use the soft-white capsule rule.
- **Don't** reach for the SaaS landing-page kit: gradient mesh, floating 3D device mockups, logo walls, testimonial cards, animated counters. None of it is in this world.
- **Don't** import the visualizer's own look into the interface. No synthwave grids, no neon glow chrome, no rainbow gradients on type.
- **Don't** make a control's only affordance a hover state; the chrome fades out entirely, so every function needs a keyboard path.
