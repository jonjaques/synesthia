#!/usr/bin/env node
// Makes the app icon: Synesthia/Icon.icon, and Synesthia/IconDebug.icon for local builds, which is
// the same in other colors. Run it with `make app-icon`.
//
// It also has Icon Composer draw them:
// - assets/Icon Exports/ gets Icon.icon as iOS shows it. The site's images are made from that, with
//   `npm run assets` in web/.
// - build/app-icon/ gets both as macOS shows them, only to look at.
//
// The bundles are generated. Change this file and run it again rather than editing icon.json.
//
// The icon is four soft rings of glass, each the one around it turned by the same angle and shrunk
// by the same factor, on one shared center. The outermost points up and the innermost down.

import { execFileSync } from "node:child_process";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

// ── The design ───────────────────────────────────────────────────────────────

const SIZE = 1024;
const CENTER = [512, 549]; // below the middle, because one lobe points up and two point down
const RADIUS = 434; // center to the tip of a lobe, in the outermost ring

// Degrees counterclockwise from each ring to the next, and how much smaller that is. A triangle is
// upside down after 60°, so three turns of 20° take it there. Together with the widths, SHRINK
// decides how far the lobes climb onto the ring below. Above 0.77 the dark gaps close.
const TURN = 20;
const SHRINK = 0.75;

// The outline, which is a circle that swells by LOBE toward three tips. PLUMP below zero makes the
// tips narrower and the sides longer and flatter; at 0 and a LOBE of 0.1 they are straight.
// The sides must never cave in. With a LOBE of 0.14 and a PLUMP of 0.22 they did, which made
// folds around a round hole in pink, and that looks like a part of the body.
const LOBE = 0.125;
const PLUMP = -0.25;

// Outermost first. `tip` and `waist` are how wide the band is there. They are close enough to each
// other for the hole to stay a triangle, and leave room for the dark gaps between the rings.
// `from` and `to` are where its two colors are, as parts of the canvas. `mono` is the ring in the
// tinted appearances, where only lightness counts: brighter inward. All icons look alike there.
const RINGS = [
  {
    tip: 112,
    waist: 76,
    from: [0.12, 0.8],
    to: [0.88, 0.5],
    mono: [0.42, 0.56],
    lens: { from: [0.12, 0.8], to: [0.88, 0.3], opacity: 0.6, deep: 54 },
    shadow: { kind: "layer-color", opacity: 0.8 },
  },
  {
    tip: 90,
    waist: 62,
    from: [0.28, 0.72],
    to: [0.8, 0.6],
    mono: [0.56, 0.7],
    shadow: { kind: "layer-color", opacity: 0.8 },
  },
  {
    tip: 70,
    waist: 50,
    from: [0.33, 0.38],
    to: [0.7, 0.62],
    mono: [0.7, 0.84],
    shadow: { kind: "neutral", opacity: 0.6 },
  },
  {
    // Its shadow is neutral because a chromatic one turns the hollow center brown.
    tip: 52,
    waist: 38,
    from: [0.5, 0.4],
    to: [0.5, 0.7],
    mono: [0.86, 1.0],
    // On "screen" and bent by the glass, magenta behind it turns amber into pink flesh.
    material: { "blend-mode": "normal" },
    overlap: 0.4,
    lens: { from: [0.5, 0.38], to: [0.5, 0.7], opacity: 0.8, deep: 26 },
    shadow: { kind: "neutral", opacity: 0.6 },
  },
];

// The colors, in Display P3, except for those of the lenses. They are in the artwork, as sRGB.
// What tells the two apart in the Dock is the outermost ring and the background.
const ICONS = {
  Icon: {
    background: {
      light: [
        [0.26, 0.0, 0.2],
        [0.07, 0.0, 0.07],
      ],
      dark: [
        [0.155, 0.0, 0.12],
        [0.03, 0.0, 0.03],
      ],
    },
    rings: [
      {
        name: "Magenta",
        from: [0.62, 0.03, 0.6],
        to: [0.95, 0.06, 0.45],
        lens: ["#ff6bf0", "#ff7fb0"],
      },
      { name: "Violet", from: [0.42, 0.12, 0.85], to: [0.62, 0.25, 0.95] },
      { name: "Blue", from: [0.0, 0.3, 0.9], to: [0.0, 0.6, 0.95] },
      {
        name: "Mint",
        from: [0.1, 0.85, 0.55],
        to: [0.65, 1.0, 0.5],
        lens: ["#5fffc0", "#e4ffa0"],
      },
    ],
  },
  IconDebug: {
    background: {
      light: [
        [0.085, 0.02, 0.36],
        [0.015, 0.0, 0.11],
      ],
      dark: [
        [0.05, 0.012, 0.21],
        [0.006, 0.0, 0.045],
      ],
    },
    rings: [
      {
        name: "Blue",
        from: [0.2, 0.08, 0.84],
        to: [0.02, 0.28, 0.95],
        lens: ["#8f6bff", "#3fb4ff"],
      },
      { name: "Cyan", from: [0.02, 0.42, 0.68], to: [0.01, 0.76, 0.7] },
      { name: "Magenta", from: [0.6, 0.06, 0.8], to: [0.95, 0.1, 0.42] },
      {
        name: "Amber",
        from: [0.95, 0.36, 0.05],
        to: [1.0, 0.64, 0.03],
        lens: ["#ff8a3d", "#ffe27a"],
      },
    ],
  },
};

// The material, the same for every ring:
// - "screen" adds the light of a ring to what it covers, so overlaps glow.
// - Refraction bends what is behind along the outer rim, as the edge of a thick lens does. That is
//   what a negative strength means. The blur keeps it smooth: below 0.1 there are stripes, and
//   kinks where the picture folds.
// - BODY is how solid the glass is. At 0.7 the amber is brown.
// - Translucency would show what is behind as well, but it fades each ring toward its bottom, and
//   over a background this dark that is mud.
const GLASS = {
  "blend-mode": "screen",
  "blur-material": 0.12,
  lighting: "individual",
  refractivity: { enabled: true, strength: -0.5, depth: 0.6 },
  specular: true,
  "specular-highlight-placement": "automatic",
  translucency: { enabled: false, value: 0 },
};
const BODY = 0.88;

// Where a ring covers the one below, that one shines through in its own color, up to its edge.
// The glass would show it too, but its refraction moves the edge and its blur hides it. `mono` is
// how light that is in the tinted appearances.
const OVERLAP = { opacity: 0.85, mono: 0.3 };

// ── The outline ──────────────────────────────────────────────────────────────

// An edge of a ring as a function of the angle from the tip of its first lobe: the point, and the
// way it moves there.
function edge(index, tip, waist) {
  const middle = (tip + waist) / 2;
  const swell = (tip - waist) / 2;
  const top = Math.PI / 2 + (index * TURN * Math.PI) / 180;
  return (t) => {
    const phase = 3 * t - PLUMP * Math.sin(3 * t);
    const r = middle + swell * Math.cos(phase);
    const dr = -swell * Math.sin(phase) * 3 * (1 - PLUMP * Math.cos(3 * t));
    const [cos, sin] = [Math.cos(top + t), Math.sin(top + t)];
    return {
      at: [CENTER[0] + r * cos, CENTER[1] - r * sin],
      along: [dr * cos - r * sin, -dr * sin - r * cos],
    };
  };
}

function edges(index) {
  const { tip, waist } = RINGS[index];
  const outer = RADIUS * SHRINK ** index;
  const inner = (outer * (1 - LOBE)) / (1 + LOBE);
  return {
    outline: edge(index, outer, inner),
    hole: edge(index, outer - tip, inner - waist),
  };
}

// An edge as Béziers. A hole goes the other way round.
function contour(point, direction) {
  const segments = 36;
  const step = (direction * 2 * Math.PI) / segments;
  const write = (p) => p.map((v) => v.toFixed(2)).join(" ");
  const move = ({ at, along }, by) =>
    write(at.map((v, n) => v + along[n] * by));
  const nodes = Array.from({ length: segments + 1 }, (_, k) => point(k * step));
  const curves = nodes.slice(1).map((next, k) => {
    return `C${move(nodes[k], step / 3)} ${move(next, -step / 3)} ${write(next.at)}`;
  });
  return `M${write(nodes[0].at)}${curves.join("")}Z`;
}

function ring(index) {
  const { outline, hole } = edges(index);
  return contour(outline, 1) + contour(hole, -1);
}

// ── The artwork ──────────────────────────────────────────────────────────────

const svg = (body) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="${SIZE}" height="${SIZE}" viewBox="0 0 ${SIZE} ${SIZE}">${body}</svg>\n`;

// What a ring shares with the one below.
const overlap = (index) =>
  svg(
    `<defs><clipPath id="ring"><path d="${ring(index)}"/></clipPath></defs>` +
      `<path fill="#fff" clip-path="url(#ring)" d="${ring(index - 1)}"/>`,
  );

// Refraction shows only what other groups put behind a ring. Behind the outermost is nothing, and
// what is behind the innermost doesn't suit it. So the `lens` of those two is painted: light that
// fades from the rim inward, all the way around, over `deep` points. Spots of light instead look
// like plastic.
//
// It is strokes on top of each other, because Icon Composer ignores SVG's blur. The colors are in the
// artwork because a `fill` in icon.json would throw the transparency away.
function lens(index, colors) {
  const { from, to, deep } = RINGS[index].lens;
  const { outline } = edges(index);
  const [x1, y1, x2, y2] = [...from, ...to].map((v) => v * SIZE);
  const steps = 27;
  const strokes = Array.from({ length: steps }, (_, k) => {
    const width = (2 * deep * (k + 1)) / steps; // half of it is outside, and clipped
    return `<path d="${contour(outline, 1)}" stroke-width="${width}"/>`;
  });
  return svg(
    `<defs><clipPath id="ring"><path d="${ring(index)}"/></clipPath>` +
      `<linearGradient id="light" gradientUnits="userSpaceOnUse" x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}">` +
      `<stop offset="0" stop-color="${colors[0]}"/><stop offset="1" stop-color="${colors[1]}"/></linearGradient></defs>` +
      `<g clip-path="url(#ring)" fill="none" stroke="url(#light)" stroke-opacity="0.06">${strokes.join("")}</g>`,
  );
}

// ── The document ─────────────────────────────────────────────────────────────

const p3 = (rgb) =>
  `display-p3:${rgb.map((v) => v.toFixed(5)).join(",")},1.00000`;
const gray = (v) => `gray:${v.toFixed(5)},1.00000`;
const point = ([x, y]) => ({ x, y });

const gradient = ({ from, to }, colors) => ({
  "linear-gradient": colors,
  orientation: { start: point(from), stop: point(to) },
});

function group(design, index, rings) {
  const { mono, shadow } = design;
  const { name } = rings[index];
  const file = `${name.toLowerCase()}.svg`;
  const fill = (n) => gradient(RINGS[n], [rings[n].from, rings[n].to].map(p3));
  const glass = {
    "fill-specializations": [
      { value: fill(index) },
      { appearance: "tinted", value: gradient(design, mono.map(gray)) },
    ],
    glass: true,
    opacity: BODY,
    "image-name": file,
    name,
  };
  const lens = {
    "blend-mode": "screen",
    glass: false,
    "image-name": `lens-${file}`,
    name: "Lens",
    opacity: design.lens?.opacity,
  };
  const overlap = {
    "blend-mode": "screen",
    "fill-specializations": [
      { value: fill(Math.max(index - 1, 0)) },
      { appearance: "tinted", value: { solid: gray(OVERLAP.mono) } },
    ],
    glass: false,
    "image-name": `overlap-${file}`,
    name: "Overlap",
    opacity: design.overlap ?? OVERLAP.opacity,
  };
  // The first layer is the one in front.
  const layers = [design.lens && lens, index > 0 && overlap, glass].filter(
    Boolean,
  );
  return { ...GLASS, ...design.material, layers, name, shadow };
}

const documentJSON = ({ background, rings }) => ({
  // Icon Composer 1 would drop the refraction without a word. This makes it refuse to open.
  features: ["refractivity", "specular-location"],
  "fill-specializations": [
    { value: { "linear-gradient": background.light.map(p3) } },
    {
      appearance: "dark",
      value: { "linear-gradient": background.dark.map(p3) },
    },
  ],
  // The first group is the one in front.
  groups: RINGS.map((design, index) => group(design, index, rings)).reverse(),
  "supported-platforms": { circles: ["watchOS"], squares: "shared" },
});

for (const [icon, design] of Object.entries(ICONS)) {
  const bundle = join(root, `Synesthia/${icon}.icon`);
  const write = (path, text) => writeFileSync(join(bundle, path), text);
  rmSync(bundle, { recursive: true, force: true });
  mkdirSync(join(bundle, "Assets"), { recursive: true });
  design.rings.forEach((colors, index) => {
    const file = `${colors.name.toLowerCase()}.svg`;
    write(`Assets/${file}`, svg(`<path fill="#fff" d="${ring(index)}"/>`));
    if (colors.lens) write(`Assets/lens-${file}`, lens(index, colors.lens));
    if (index > 0) write(`Assets/overlap-${file}`, overlap(index));
  });
  write("icon.json", JSON.stringify(documentJSON(design), null, 2) + "\n");
}

// ── The pictures ─────────────────────────────────────────────────────────────

const xcode = execFileSync("xcode-select", ["-p"], { encoding: "utf8" }).trim();
const ictool = join(
  xcode,
  "../Applications/Icon Composer.app/Contents/Executables/ictool",
);

const LOOKS = [
  "Default",
  "Dark",
  "TintedLight",
  "TintedDark",
  "ClearLight",
  "ClearDark",
];

// The names are those that Icon Composer gives the files when it exports them itself.
function draw(icon, platform, folder) {
  mkdirSync(join(root, folder), { recursive: true });
  for (const look of LOOKS) {
    const file = `${folder}/${icon}-${platform}-${look}-1024x1024@1x.png`;
    execFileSync(ictool, [
      join(root, `Synesthia/${icon}.icon`),
      ...["--export-image", "--output-file", join(root, file)],
      ...["--platform", platform, "--rendition", look],
      ...["--width", "1024", "--height", "1024", "--scale", "1"],
    ]);
    console.log(file);
  }
}

draw("Icon", "iOS", "assets/Icon Exports");
for (const icon of Object.keys(ICONS)) draw(icon, "macOS", "build/app-icon");
