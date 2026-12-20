// Random, valid packed calls for the benchmark (bench/regtest). Same seed, same cases.
//   node tools/packed/cases.mjs --n 1000 --seed 1 > bench/out/cases.json
// Amounts mix round numbers (what people type), unround ones (computed outputs) and the
// largest values the format allows, so the measured sizes cover the whole range.
import { decodeCall, encodeCall, hexOf, maxCallSize, opByte } from './codec.mjs';
import { loadLayouts } from './gen.mjs';

const arg = (name, dflt) => {
  const i = process.argv.indexOf(`--${name}`);
  return i > 0 ? process.argv[i + 1] : dflt;
};
const N = Number(arg('n', '1000'));
const SEED = Number(arg('seed', '1'));

// mulberry32: small, fast, and the same in every Node version.
function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const rand = rng(SEED);
const int = (lo, hi) => lo + Math.floor(rand() * (hi - lo + 1));
const bigBelow = (bits) => {
  let v = 0n;
  for (let i = 0; i < bits; i += 16) v = (v << 16n) | BigInt(int(0, 0xffff));
  return v & ((1n << BigInt(bits)) - 1n);
};
const MAX128 = (1n << 128n) - 1n;

function amount() {
  const r = rand();
  if (r < 0.5) return BigInt(int(1, 9999)) * 10n ** BigInt(int(14, 24)); // typed: "1,234.5 tokens"
  if (r < 0.9) return bigBelow(int(40, 80)) + 1n; // computed: quotes, shares
  return MAX128 - bigBelow(64); // the largest the format allows
}

function value(field) {
  const t = field.type;
  if (field.role === 'deadline') return int(6_500_000, 7_500_000);
  if (field.role === 'slippage') return int(1, 1000);
  if (t === 'bool') return rand() < 0.5;
  if (t === 'uint8') return int(0, 255);
  if (t === 'uint16') return int(0, 0xffff);
  if (t === 'uint32') return rand() < 0.7 ? int(1, 500) : Number(bigBelow(32));
  if (t === 'uint64') return bigBelow(64);
  if (t === 'amount') return amount();
  // Floors reach 10^36 at most (PACKED.md §3: six digits times 10^31).
  if (t === 'floor') return amount() % 10n ** 36n || 1n;
  const len = t === 'address' ? 20 : 32;
  return hexOf(Uint8Array.from({ length: len }, () => int(0, 255)));
}

const cases = [];
const summary = [];
for (const layout of loadLayouts()) {
  for (const op of layout.ops) {
    const sizes = [];
    for (let i = 0; i < N; i++) {
      const args = Object.fromEntries(op.fields.map((f) => [f.name, value(f)]));
      const bytes = encodeCall(layout, op.name, args);
      decodeCall(layout, bytes); // round trip, same checks as the contract
      sizes.push(bytes.length);
      cases.push({ contract: layout.contract, op: op.name, calldata: hexOf(bytes), bytes: bytes.length });
    }
    sizes.sort((a, b) => a - b);
    summary.push({
      contract: layout.contract,
      op: op.name,
      op_byte: '0x' + opByte(op).toString(16).padStart(2, '0'),
      n: N,
      min: sizes[0],
      median: sizes[Math.floor(N / 2)],
      max: sizes[N - 1],
      format_max: maxCallSize(op),
    });
  }
}
process.stdout.write(JSON.stringify({ seed: SEED, n: N, summary, cases }, null, 1) + '\n');
