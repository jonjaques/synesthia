/**
 * Draws every picture and film on the landing page, with the app's own visualizers:
 *
 *     npm run pictures                     all of them, half an hour to an hour
 *     npm run pictures -- stills loops     only these, out of film, score, palettes, stills and loops
 *     npm run pictures -- ink rain         only the still and the loop of these visualizers
 *
 * What to draw, and which moment of which song, is in pictures.json. Which visualizers there are is
 * up to the app: its VisualizerRegistry says so, and one without a line in pictures.json is drawn at
 * the usual moment. So after a new visualizer this only has to run again.
 *
 * The frames come from the tool behind `make visualizers` (scripts/visualizers/Draw.swift), which
 * plays a song through the app's own code without the app and without sound. It needs a Mac with
 * Xcode and its Metal toolchain, and ffmpeg with SVT-AV1 and x265 (`brew install ffmpeg`).
 *
 * Everything goes to src/, so that Astro gives it a name with a hash in it:
 *
 *     src/data/visualizers.json            id, name, tagline and alt text, in the order of the app
 *     src/data/film.json                   what is on the film when, and the marks of its timeline
 *     src/assets/visualizers/<id>.avif     a large still of each, from which Astro makes the sizes
 *     src/assets/loops/<id>.{av1,hevc}.mp4
 *     src/assets/film.{av1,hevc}.mp4       with the sound of the Demo Track
 *     src/assets/film.small.*.mp4          the same for phones
 *     src/assets/film.avif                 its first frame
 *     src/assets/score/<id>.avif           a row of moments
 *     src/assets/palettes.avif             one frame in every Palette
 */
import { execFileSync, spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync } from "node:fs";
import {
  mkdir,
  mkdtemp,
  readFile,
  readdir,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { format } from "prettier";
import sharp from "sharp";

const web = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const root = resolve(web, "..");
const assets = join(web, "src/assets");
const data = join(web, "src/data");
const tool = join(root, "build/visualizers/tool/visualizers");
const plan = JSON.parse(
  await readFile(join(web, "scripts/pictures.json"), "utf8"),
);

/** Frames a second. The tool draws 60, and hands over every other one. */
const rate = 30;

execFileSync(join(root, "scripts/visualizers/build.sh"), { stdio: "inherit" });
const registry = JSON.parse(
  execFileSync(tool, ["--list"], { encoding: "utf8" }),
);
const ids = registry.map((entry) => entry.id);

const parts = ["film", "score", "palettes", "stills", "loops"];
const wanted = process.argv.slice(2);
const unknown = wanted.filter((it) => !parts.includes(it) && !ids.includes(it));
if (unknown.length > 0) {
  console.error(
    `There is no ${unknown.join(", ")}. There is ${[...parts, ...ids].join(", ")}.`,
  );
  process.exit(2);
}
const only = wanted.filter((it) => ids.includes(it));
const does = (part) => {
  if (wanted.length === 0 || wanted.includes(part)) return true;
  const each = ["stills", "loops"];
  return (
    each.includes(part) &&
    only.length > 0 &&
    !each.some((it) => wanted.includes(it))
  );
};
const chosen = only.length > 0 ? only : ids;
for (const id of Object.keys(plan.visualizers)) {
  if (!ids.includes(id))
    console.warn(`${id} is in pictures.json and not in the app`);
}

const work = await mkdtemp(join(tmpdir(), "synesthia-pictures-"));
const moment = (id) => ({ ...plan.usual, ...plan.visualizers[id] });

/* ----------------------------------------------------------------- drawing */

/** One frame, as something that sharp can read. */
async function frame(request) {
  const child = spawn(tool, ["--draw", JSON.stringify(request)], {
    stdio: ["ignore", "pipe", "inherit"],
  });
  const chunks = [];
  child.stdout.on("data", (chunk) => chunks.push(chunk));
  const [code] = await once(child, "close");
  if (code !== 0) throw new Error(`couldn't draw ${JSON.stringify(request)}`);
  const bytes = Buffer.concat(chunks);
  const { width, height } = request;
  if (bytes.length !== width * height * 4)
    throw new Error("that isn't one frame");
  // BGRA, and the fourth byte means nothing.
  for (let at = 0; at < bytes.length; at += 4) {
    [bytes[at], bytes[at + 2]] = [bytes[at + 2], bytes[at]];
    bytes[at + 3] = 255;
  }
  return sharp(bytes, { raw: { width, height, channels: 4 } }).removeAlpha();
}

/** A piece of a song, without loss. It is drawn at twice the size, or thin lines crawl. */
async function clip(request, [width, height], file) {
  const large = { ...request, width: width * 2, height: height * 2, rate };
  const child = spawn(tool, ["--draw", JSON.stringify(large)], {
    stdio: ["ignore", "pipe", "inherit"],
  });
  const encoder = spawn(
    "ffmpeg",
    [
      ...["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra"],
      ...["-s", `${large.width}x${large.height}`, "-r", `${rate}`, "-i", "-"],
      ...["-vf", `scale=${width}:${height}:flags=lanczos`],
      ...["-c:v", "libx264rgb", "-qp", "0", "-preset", "ultrafast", file],
    ],
    { stdio: [child.stdout, "inherit", "inherit"] },
  );
  // Not "close", which waits for somebody here to read what goes to ffmpeg.
  const [[drew], [encoded]] = await Promise.all([
    once(child, "exit"),
    once(encoder, "exit"),
  ]);
  if (drew !== 0 || encoded !== 0)
    throw new Error(`couldn't draw ${JSON.stringify(request)}`);
}

/* ---------------------------------------------------------------- encoding */

/**
 * AV1 for every browser but Safari on a Mac before the M3, and HEVC for that one. Whoever plays
 * neither sees the still.
 *
 * In the dark around a light both codecs save where nobody should notice, and one sees squares when
 * the film is as wide as the window, or a loop as large as the viewer shows it. So such places get
 * more of the bits here, and AV1 has the player add a little noise, which hides the steps between two
 * shades.
 */
async function encode(
  inputs,
  filter,
  name,
  crf,
  { sound = [], kilobits = 128 } = {},
) {
  const colors = [
    ...["-colorspace", "bt709", "-color_primaries", "bt709"],
    ...["-color_trc", "bt709", "-color_range", "tv"],
  ];
  const codecs = {
    av1: [
      ...["-c:v", "libsvtav1", "-crf", `${crf}`, "-preset", "3"],
      "-svtav1-params",
      "tune=0:enable-variance-boost=1:film-grain=8:film-grain-denoise=0",
      ...["-pix_fmt", "yuv420p10le"],
    ],
    hevc: [
      ...["-c:v", "libx265", "-crf", `${crf - 18}`, "-preset", "slower"],
      "-x265-params",
      "log-level=error:aq-mode=3:aq-strength=1.4:no-sao=1",
      ...["-tag:v", "hvc1"],
      ...["-pix_fmt", "yuv420p10le"],
    ],
  };
  for (const [codec, flags] of Object.entries(codecs)) {
    const file = `${name}.${codec}.mp4`;
    await mkdir(dirname(file), { recursive: true });
    execFileSync(
      "ffmpeg",
      [
        ...["-y", "-loglevel", "error", ...inputs, ...sound],
        ...[
          "-filter_complex",
          `${filter},scale=out_color_matrix=bt709:out_range=tv[out]`,
        ],
        ...["-map", "[out]", ...flags, ...colors],
        ...(sound.length > 0
          ? ["-map", `${inputs.filter((it) => it === "-i").length}:a`]
          : []),
        ...(sound.length > 0
          ? ["-c:a", "aac_at", "-b:a", `${kilobits}k`, "-shortest"]
          : []),
        ...["-movflags", "+faststart", file],
      ],
      { stdio: "inherit", env: { ...process.env, SVT_LOG: "1" } },
    );
    console.log(
      `${file.slice(web.length + 1)}  ${kilobytes(await stat(file))}`,
    );
  }
}

const kilobytes = ({ size }) => `${Math.round(size / 1000)} kB`;

async function keep(image, file) {
  await mkdir(dirname(file), { recursive: true });
  await image
    .avif({ quality: 72, chromaSubsampling: "4:4:4", effort: 5 })
    .toFile(file);
  console.log(`${file.slice(web.length + 1)}  ${kilobytes(await stat(file))}`);
}

/** Formatted, because `npm run check` looks at these files too. */
async function write(name, value) {
  const text = await format(JSON.stringify(value, null, 2), { parser: "json" });
  await writeFile(join(data, name), text);
}

/* ---------------------------------------------------------------- the film */

/** Scenes that change where the app would: a cut on a bar line, a dissolve that ends on one. */
async function film() {
  const { scenes, size, crf, small } = plan.film;
  const song = JSON.parse(
    await readFile(join(root, "SynesthiaTests/Songs/demo-truth.json"), "utf8"),
  );
  // Everything counts in frames of the film, or picture and sound drift apart.
  const at = (bar) => Math.round(song.bars[bar] * rate);
  const first = at(scenes[0].bars[0]);
  const last = at(scenes.at(-1).bars[1]);
  const inputs = [];
  const steps = [];
  for (const [index, scene] of scenes.entries()) {
    const fade = (scene.fade ?? 0) * rate;
    const start = at(scene.bars[0]) - fade;
    const file = join(work, `scene-${index}.mkv`);
    const seconds = (at(scene.bars[1]) - start) / rate;
    console.log(`film: ${scene.id}, ${seconds.toFixed(1)} s`);
    await clip(
      { visualizer: scene.id, song: "demo", at: start / rate, seconds },
      size,
      file,
    );
    inputs.push("-i", file);
    const before = index === 0 ? null : `[s${index - 1}]`;
    const here = `[${index}:v]settb=1/${rate},setpts=PTS-STARTPTS[v${index}]`;
    if (!before) steps.push(here.replace("[v0]", "[s0]"));
    else if (fade > 0)
      steps.push(
        here,
        `${before}[v${index}]xfade=duration=${fade / rate}:offset=${(start - first) / rate}[s${index}]`,
      );
    else
      steps.push(
        here,
        `${before}[v${index}]concat=n=2:v=1,settb=1/${rate}[s${index}]`,
      );
  }
  const whole = `${steps.join(";")};[s${scenes.length - 1}]`;
  const sound = [
    ...["-ss", `${first / rate}`, "-t", `${(last - first) / rate}`],
    ...["-i", join(root, "Synesthia/Resources/DemoLoop.m4a")],
  ];
  await encode(inputs, `${whole}null`, join(assets, "film"), crf, { sound });
  await encode(
    inputs,
    `${whole}scale=${small.size.join(":")}:flags=lanczos`,
    join(assets, "film.small"),
    small.crf,
    { sound, kilobits: 96 },
  );
  const [width, height] = [size[0] * 2, size[1] * 2];
  const opening = {
    visualizer: scenes[0].id,
    song: "demo",
    at: first / rate,
    width,
    height,
  };
  await keep(await frame(opening), join(assets, "film.avif"));
  const within = (time) =>
    time >= first / rate - 0.01 && time < last / rate - 0.01;
  const mark = (time) => Math.max(Number((time - first / rate).toFixed(3)), 0);
  await write("film.json", {
    length: (last - first) / rate,
    scenes: scenes.map(({ id, bars }) => ({
      id,
      at: (at(bars[0]) - first) / rate,
    })),
    sections: song.sections
      .map((it) => it.start)
      .filter(within)
      .map(mark),
    drops: song.drops.filter(within).map(mark),
  });
}

/* ------------------------------------------------------------ the pictures */

/** One picture out of several that lie side by side. */
async function row(images, width, height) {
  const cells = [];
  for (const image of images) cells.push(await image.png().toBuffer());
  return sharp({
    create: {
      width: width * cells.length,
      height,
      channels: 3,
      background: "#000",
    },
  }).composite(
    cells.map((input, index) => ({ input, left: index * width, top: 0 })),
  );
}

async function score() {
  const { rows, moments, size } = plan.score;
  const [width, height] = size;
  for (const id of rows) {
    const images = [];
    for (const { at } of moments) {
      const large = { width: width * 2, height: height * 2 };
      const image = await frame({
        visualizer: id,
        song: "demo",
        at,
        warmUp: 12,
        ...large,
      });
      images.push(image.resize(width, height));
    }
    await keep(
      await row(images, width, height),
      join(assets, "score", `${id}.avif`),
    );
  }
}

async function palettes() {
  const { id, at, size, names } = plan.palettes;
  const [width, height] = size;
  const slice = width / names.length;
  const images = [];
  for (const [index, palette] of names.entries()) {
    const image = await frame({
      visualizer: id,
      song: "demo",
      at,
      palette,
      width,
      height,
    });
    images.push(
      image.extract({ left: index * slice, top: 0, width: slice, height }),
    );
  }
  await keep(await row(images, slice, height), join(assets, "palettes.avif"));
}

async function still(id) {
  const [width, height] = plan.still;
  const { song, at } = moment(id);
  const image = await frame({
    visualizer: id,
    song,
    at,
    width,
    height,
    warmUp: 12,
  });
  await keep(image, join(assets, "visualizers", `${id}.avif`));
}

/** Begins with the still, and at the end dissolves into what comes before it, so that it has no seam. */
async function loop(id) {
  const { size, seconds } = plan.loop;
  // Fine lines and sparks cost twice as much, and sand five times. Those get a number of their own.
  const { song, at, crf } = { ...plan.loop, ...moment(id) };
  const fade = 0.5;
  const file = join(work, `${id}.mkv`);
  await clip(
    {
      visualizer: id,
      song,
      at: at - fade,
      seconds: seconds + fade,
      warmUp: 12 - fade,
    },
    size,
    file,
  );
  const cut = (from, to, name) =>
    `trim=${from}:${to},setpts=PTS-STARTPTS,settb=1/${rate}[${name}]`;
  await encode(
    ["-i", file],
    `[0:v]split[a][b];[a]${cut(fade, seconds + fade, "long")};[b]${cut(0, fade, "start")};` +
      `[long][start]xfade=duration=${fade}:offset=${seconds - fade}`,
    join(assets, "loops", id),
    crf,
  );
  await rm(file);
}

/* --------------------------------------------------------------------- run */

try {
  await mkdir(data, { recursive: true });
  const entries = registry.map(({ id, name, tagline }) => ({
    id,
    name,
    tagline,
    alt: plan.visualizers[id]?.alt ?? `${name}: ${tagline}.`,
  }));
  await write("visualizers.json", entries);

  if (does("film")) await film();
  if (does("score")) await score();
  if (does("palettes")) await palettes();
  for (const id of chosen) {
    if (does("stills")) await still(id);
    if (does("loops")) await loop(id);
  }

  // What is left of a visualizer that isn't in the app anymore.
  for (const folder of ["visualizers", "loops"]) {
    if (!existsSync(join(assets, folder))) continue;
    for (const file of await readdir(join(assets, folder))) {
      if (!ids.includes(file.split(".")[0]))
        await rm(join(assets, folder, file));
    }
  }
} finally {
  await rm(work, { recursive: true, force: true });
}
