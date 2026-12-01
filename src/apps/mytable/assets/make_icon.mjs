#!/usr/bin/env node
// Generates icon.ico for the mytable workbench: the dark app badge (#1A1E26,
// the same ink the sidebar / title bar paint with) carrying a teal 2x2
// cell grid - a data table, the thing the app shows - with the accent
// teal as one filled cell (the "connected" cell).
//
//   node src/apps/mytable/assets/make_icon.mjs
//
// The .ico embeds 32 bpp DIBs (bottom-up BGRA + a 1 bpp AND mask), which
// LoadImageW accepts for the title bar, Alt+Tab and the taskbar - the
// Windows stand-ins for the app and dock icons.
import { writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const outPath = join(here, "icon.ico");

const SIZES = [16, 32, 48];

// mytable's theme (src/apps/mytable/components/sidebar.tsx).
const ink = [0x1A, 0x1E, 0x26];
const teal = [0x2D, 0xD4, 0xBF];

function canvas(size) {
  return { size, px: new Uint8ClampedArray(size * size * 4) };
}

// Design coordinates live on a 48x48 unit grid and scale to the target size;
// supersampling with 4x4 subpixels keeps the small sizes crisp.
const UNITS = 48;
const SUB = 4;

function roundedSquare(u, v, r) {
  const dx = Math.min(u - r, UNITS - r - u);
  const dy = Math.min(v - r, UNITS - r - v);
  if (dx < 0 || dy < 0) return true; // covers the corners' outer area
  return dx * dx + dy * dy <= r * r;
}

// One rounded cell of the table grid. `filled` turns the whole cell teal.
function cell(u, v, left, top, filled) {
  const s = 11.5; // cell size
  const g = 3.75; // gap between cells, painted ink
  const r = 2.0;  // cell corner radius
  const x0 = left, y0 = top, x1 = left + s, y1 = top + s;
  if (u < x0 || u > x1 || v < y0 || v > y1) return false;
  const dx = Math.max(0, Math.min(u - x0, x1 - u) - (s / 2 - r));
  const dy = Math.max(0, Math.min(v - y0, y1 - v) - (s / 2 - r));
  return dx * dx + dy * dy <= r * r;
}

// The 48px design: dark badge to the edge (what Windows shows in the
// taskbar / Alt+Tab), a 2x2 grid - three outline cells (teal) and the
// top-left one solid (the "connected" cell).
function design48(u, v) {
  if (!roundedSquare(u, v, 9)) return { color: [0, 0, 0], hit: false };
  const o = 9.5; // grid origin: cells + gaps centered (2*11.5 + 3.75 = 26.75)
  const s = 11.5, g = 3.75;
  // Solid first cell: inside the rounded cell box.
  if (cell(u, v, o, o, true)) return { color: teal, hit: true };
  // The three outline cells: teal inside the box but outside the inner
  // inset box (a 1.75-unit ring).
  const ring = 1.75;
  const outline = (l, t) => {
    if (!cell(u, v, l, t, false)) return false;
    const inInner =
      u > l + ring && u < l + s - ring && v > t + ring && v < t + s - ring;
    return !inInner;
  };
  if (outline(o + s + g, o) ||
      outline(o, o + s + g) ||
      outline(o + s + g, o + s + g)) {
    return { color: teal, hit: true };
  }
  return { color: ink, hit: true };
}

// Scaled: shrink the badge slightly (0.94) so the rounded corners stay
// visible against any background.
function scaledDesign(u, v) {
  const m = UNITS * 0.03;
  const s = (UNITS - 2 * m) / UNITS;
  const su = (u - UNITS / 2) / s + UNITS / 2;
  const sv = (v - UNITS / 2) / s + UNITS / 2;
  if (su < 0 || su > UNITS || sv < 0 || sv > UNITS) return { color: [0, 0, 0], hit: false };
  return design48(su, sv);
}

// Paint each pixel: average the design's color over subpixels.
function render(size) {
  const c = canvas(size);
  const step = UNITS / size;
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      let r = 0, g = 0, b = 0, a = 0;
      for (let sy = 0; sy < SUB; sy++) {
        for (let sx = 0; sx < SUB; sx++) {
          const u = (x + (sx + 0.5) / SUB) * step;
          const v = (y + (sy + 0.5) / SUB) * step;
          const d = scaledDesign(u, v);
          if (d.hit) {
            r += d.color[0]; g += d.color[1]; b += d.color[2]; a += 255;
          }
        }
      }
      const n = SUB * SUB;
      const i = (y * size + x) * 4;
      c.px[i + 0] = b / n;
      c.px[i + 1] = g / n;
      c.px[i + 2] = r / n;
      c.px[i + 3] = a / n;
    }
  }
  return c;
}

// --- ICO container ---------------------------------------------------------

function u16(n) { const b = Buffer.alloc(2); b.writeUInt16LE(n); return b; }
function u32(n) { const b = Buffer.alloc(4); b.writeUInt32LE(n); return b; }

function dib(c) {
  const { size } = c;
  const header = Buffer.concat([
    u32(40),            // BITMAPINFOHEADER size
    u32(size),          // width
    u32(size * 2),      // height doubled: pixels + AND mask
    u16(1),             // planes
    u16(32),            // bits per pixel
    u32(0),             // BI_RGB
    u32(size * size * 4 + Math.ceil(size / 32) * 4 * size),
    u32(0), u32(0), u32(0), u32(0),
  ]);
  const rows = [];
  const maskBytesPerRow = Math.ceil(size / 8 / 4) * 4;
  for (let y = size - 1; y >= 0; y--) {
    const row = Buffer.alloc(size * 4);
    for (let x = 0; x < size; x++) {
      const s = (y * size + x) * 4; // source is top-down BGRA
      const d = x * 4;
      row[d + 0] = c.px[s + 0]; // B
      row[d + 1] = c.px[s + 1]; // G
      row[d + 2] = c.px[s + 2]; // R
      row[d + 3] = c.px[s + 3]; // A
    }
    rows.push(row);
  }
  for (let y = size - 1; y >= 0; y--) {
    const m = Buffer.alloc(maskBytesPerRow);
    for (let x = 0; x < size; x++) {
      const alpha = c.px[(y * size + x) * 4 + 3];
      if (alpha < 128) {
        m[Math.floor(x / 8)] |= 0x80 >> (x % 8);
      }
    }
    rows.push(m);
  }
  return Buffer.concat([header, ...rows]);
}

const canvases = SIZES.map(render);
const dibs = canvases.map(dib);

const header = Buffer.concat([u16(0), u16(1), u16(dibs.length)]); // ICONDIR
let offset = header.length + 16 * dibs.length;
const entries = dibs.map((d, i) => {
  const size = SIZES[i];
  const e = Buffer.concat([
    Buffer.from([size === 256 ? 0 : size, size === 256 ? 0 : size, 0, 0]),
    u16(1),
    u16(32),
    u32(d.length),
    u32(offset),
  ]);
  offset += d.length;
  return e;
});

writeFileSync(outPath, Buffer.concat([header, ...entries, ...dibs]));
console.log(`wrote ${outPath} (${SIZES.length} sizes: ${SIZES.join(", ")})`);
