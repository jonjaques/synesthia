/**
 * Derives every image the site serves from the two sources of truth:
 *
 *   assets/Icon Exports/…    the app icon, from `make app-icon`
 *   src/assets/visualizers/  the app's own visualizers, from `npm run pictures`
 *
 * Nothing here is hand-drawn. Run with `npm run assets` after either changes.
 */

import sharp from "sharp";
import { mkdir } from "node:fs/promises";

const SRC = "../assets";
const ICON = `${SRC}/Icon Exports/Icon-iOS-Default-1024x1024@1x.png`;
const PICTURE = "./src/assets/film.avif";
const OUT = "./public";

await mkdir(`${OUT}/img`, { recursive: true });

// --- App icon at the sizes the page and browsers need -----------------------
// The 32/64/128 trio backs the <img srcset> in the header and footer mark; the
// rest are favicons, the touch icon, and the web manifest.
const sizes = [
  [512, `${OUT}/img/icon-512.png`],
  [256, `${OUT}/img/icon-256.png`],
  [192, `${OUT}/img/icon-192.png`],
  [180, `${OUT}/apple-touch-icon.png`],
  [128, `${OUT}/img/icon-128.png`],
  [64, `${OUT}/img/icon-64.png`],
  [48, `${OUT}/favicon-48.png`],
  [32, `${OUT}/favicon-32.png`],
  [16, `${OUT}/favicon-16.png`],
];
for (const [size, dest] of sizes) {
  await sharp(ICON)
    .resize(size, size, { fit: "cover" })
    .png({ compressionLevel: 9 })
    .toFile(dest);
}

// --- Open Graph card --------------------------------------------------------
// The first frame of the film, with the icon and the name under it. The film is
// wider than the card, so it loses a little on both sides. Its glow goes down to its
// edge, where it would end in a line, so the frame turns black before that.
const W = 1200;
const H = 630;
const FRAME = 470;
const FADE = 80;

const fade =
  Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${FADE}">
  <linearGradient id="fade" x2="0" y2="1">
    <stop offset="0" stop-opacity="0"/>
    <stop offset="1"/>
  </linearGradient>
  <rect width="${W}" height="${FADE}" fill="url(#fade)"/>
</svg>`);
const frame = await sharp(PICTURE)
  .resize(W, FRAME, { fit: "cover", position: "centre" })
  .composite([{ input: fade, top: FRAME - FADE, left: 0 }])
  .toBuffer();

const mark = await sharp(ICON).resize(132, 132).toBuffer();

const type =
  Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}">
  <g font-family="Helvetica Neue, Helvetica, Arial" fill="#FFFFFF">
    <text x="216" y="536" font-size="60" font-weight="700" letter-spacing="-2">Synesthia</text>
    <text x="218" y="580" font-size="29" font-weight="400" fill="#C2B9BF">Music you can see. A visualizer for the Mac.</text>
  </g>
</svg>`);

await sharp({
  create: { width: W, height: H, channels: 3, background: "#000000" },
})
  .composite([
    { input: frame, top: 0, left: 0 },
    { input: mark, top: 466, left: 60 },
    { input: type, top: 0, left: 0 },
  ])
  .jpeg({ quality: 86, chromaSubsampling: "4:4:4", mozjpeg: true })
  .toFile(`${OUT}/img/og.jpg`);

console.log("assets written");
