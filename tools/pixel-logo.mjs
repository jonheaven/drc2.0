// Shrinks an upscaled pixel-art PNG back to its real pixel grid, as a small indexed PNG
// that is cheap to inscribe:
//   node tools/pixel-logo.mjs brand/dfart/logo.png brand/dfart/logo-64.png [cells=64]
// Reads 8-bit RGB/RGBA, non-interlaced PNGs. For each grid cell it takes the most common
// colour in the cell's middle (edges blur in upscaled art), snapping colours to 4 bits per
// channel first so near-identical shades merge. The grid offset is searched so cells line
// up with the art's own pixels. Same input = same bytes out.
import { readFileSync, writeFileSync } from 'node:fs';
import zlib from 'node:zlib';

const [src, dst, cellsArg = '64'] = process.argv.slice(2);
if (!src || !dst) throw new Error('usage: pixel-logo.mjs in.png out.png [cells]');
const CELLS = Number(cellsArg);

// ---------------------------------------------------------------- decode
const buf = readFileSync(src);
let pos = 8;
let w = 0, h = 0, type = 0;
const idat = [];
while (pos < buf.length) {
  const len = buf.readUInt32BE(pos);
  const kind = buf.toString('latin1', pos + 4, pos + 8);
  const data = buf.subarray(pos + 8, pos + 8 + len);
  if (kind === 'IHDR') {
    w = data.readUInt32BE(0);
    h = data.readUInt32BE(4);
    type = data[9];
    if (data[8] !== 8 || (type !== 2 && type !== 6) || data[12] !== 0) throw new Error('need 8-bit RGB/RGBA, not interlaced');
  } else if (kind === 'IDAT') idat.push(data);
  pos += 12 + len;
}
const bpp = type === 6 ? 4 : 3;
const raw = zlib.inflateSync(Buffer.concat(idat));
const stride = w * bpp;
const px = Buffer.alloc(h * stride);
for (let y = 0; y < h; y++) {
  const f = raw[y * (stride + 1)];
  const line = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
  for (let x = 0; x < stride; x++) {
    const a = x >= bpp ? px[y * stride + x - bpp] : 0;
    const b = y > 0 ? px[(y - 1) * stride + x] : 0;
    const c = x >= bpp && y > 0 ? px[(y - 1) * stride + x - bpp] : 0;
    let v = line[x];
    if (f === 1) v += a;
    else if (f === 2) v += b;
    else if (f === 3) v += (a + b) >> 1;
    else if (f === 4) {
      const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
      v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
    }
    px[y * stride + x] = v & 255;
  }
}
const snap = (x, y) => {
  const i = y * stride + x * bpp;
  return ((px[i] >> 4) << 8) | ((px[i + 1] >> 4) << 4) | (px[i + 2] >> 4);
};

// ---------------------------------------------------------------- grid
const cell = w / CELLS;
if (!Number.isInteger(cell) || h / CELLS !== cell) throw new Error(`${w}x${h} does not split into ${CELLS} cells`);
const lo = Math.floor(cell / 4), hi = Math.ceil((cell * 3) / 4);
function sample(ox, oy) {
  const out = new Array(CELLS * CELLS);
  let agree = 0;
  for (let cy = 0; cy < CELLS; cy++) {
    for (let cx = 0; cx < CELLS; cx++) {
      const count = new Map();
      for (let y = lo; y < hi; y++) {
        for (let x = lo; x < hi; x++) {
          const X = Math.min(w - 1, cx * cell + x + ox), Y = Math.min(h - 1, cy * cell + y + oy);
          const k = snap(X, Y);
          count.set(k, (count.get(k) ?? 0) + 1);
        }
      }
      let best = 0, n = -1;
      for (const [k, c] of count) if (c > n || (c === n && k < best)) (best = k), (n = c);
      out[cy * CELLS + cx] = best;
      agree += n;
    }
  }
  return { out, agree };
}
let pick = null;
for (let oy = -Math.floor(cell / 2); oy < Math.ceil(cell / 2); oy++) {
  for (let ox = -Math.floor(cell / 2); ox < Math.ceil(cell / 2); ox++) {
    const s = sample(ox, oy);
    if (!pick || s.agree > pick.agree) pick = { ...s, ox, oy };
  }
}

// ---------------------------------------------------------------- encode
const palette = [...new Set(pick.out)].sort((a, b) => a - b);
if (palette.length > 256) throw new Error(`${palette.length} colours: too many for an indexed PNG`);
const index = new Map(palette.map((k, i) => [k, i]));
const rows = Buffer.alloc(CELLS * (CELLS + 1));
for (let y = 0; y < CELLS; y++) {
  rows[y * (CELLS + 1)] = 0;
  for (let x = 0; x < CELLS; x++) rows[y * (CELLS + 1) + 1 + x] = index.get(pick.out[y * CELLS + x]);
}
const crcTable = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
const crc = (b) => {
  let c = 0xffffffff;
  for (const x of b) c = crcTable[(c ^ x) & 255] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
};
const chunk = (kind, data) => {
  const head = Buffer.alloc(8);
  head.writeUInt32BE(data.length, 0);
  head.write(kind, 4, 'latin1');
  const tail = Buffer.alloc(4);
  tail.writeUInt32BE(crc(Buffer.concat([head.subarray(4), data])), 0);
  return Buffer.concat([head, data, tail]);
};
const ihdr = Buffer.alloc(13);
ihdr.writeUInt32BE(CELLS, 0);
ihdr.writeUInt32BE(CELLS, 4);
ihdr.set([8, 3, 0, 0, 0], 8);
const plte = Buffer.from(palette.flatMap((k) => [((k >> 8) & 15) * 17, ((k >> 4) & 15) * 17, (k & 15) * 17]));
const png = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  chunk('IHDR', ihdr),
  chunk('PLTE', plte),
  chunk('IDAT', zlib.deflateSync(rows, { level: 9 })),
  chunk('IEND', Buffer.alloc(0)),
]);
writeFileSync(dst, png);
console.log(`${dst}: ${CELLS}x${CELLS}, ${palette.length} colours, ${png.length} bytes (grid offset ${pick.ox},${pick.oy})`);
