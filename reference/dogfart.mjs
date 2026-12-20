// Reference model of DogFart (contracts/DogFart.sol, DFART.md): the batch clearing rule,
// each order's share, and graduation, in BigInt with the contract's exact rounding.
// Written separately from the Solidity so the two can be checked against each other.
//
//   node reference/dogfart.mjs           # check vectors/dog_fart.json (exit 1 on mismatch)
//   node reference/dogfart.mjs --write   # regenerate it
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const E18 = 10n ** 18n;
export const OPEN_HEIGHT = 6_530_400n;
export const MAX_SUPPLY = 1_000_000_000n * E18;
export const X0 = 4_800_000n * E18;
export const Y0 = (3_200_000_000n * E18) / 3n;
export const GRADUATION_RAISE = 14_400_000n * E18;
export const X_END = X0 + GRADUATION_RAISE;
const MOVE_NUM = 105n;
const MOVE_DEN = 100n;

/** Floor square root, the same Babylonian steps as the contract's `_sqrt`. */
export function sqrt(v) {
  if (v === 0n) return 0n;
  let z = v;
  let t = v / 2n + 1n;
  while (t < z) {
    z = t;
    t = (v / t + t) / 2n;
  }
  return z;
}

/** Highest x a batch may end at: spot up 5%, or graduation. */
export function upper(x) {
  const up = sqrt((x * x * MOVE_NUM) / MOVE_DEN);
  return up > X_END ? X_END : up;
}

/** Lowest x a batch may end at: spot down 5%, never below X0. */
export function lower(x) {
  const sq = (x * x * MOVE_DEN + MOVE_NUM - 1n) / MOVE_NUM;
  let lo = sqrt(sq);
  if (lo * lo < sq) lo += 1n;
  return lo < X0 ? X0 : lo;
}

/** The clearing rule: one price p = (x + B) / (y + D) for the whole batch, limited to a 5% spot move. */
export function clear(x, y, B, D) {
  const r = { inBorkin: B, fillBorkin: 0n, inDfart: D, fillDfart: 0n, num: 0n, den: 0n };
  if (B === 0n && D === 0n) return { r, x1: x, y1: y, graduates: false, capped: null };
  let fillB = B;
  let fillD = D;
  let graduates = false;
  let capped = null;
  const up = upper(x);
  const lo = lower(x);
  if ((x + B) * y > up * (y + D)) {
    const t = (up * (y + D)) / y;
    fillB = t > x ? t - x : 0n;
    if (up === X_END) graduates = true;
    capped = up === X_END ? 'graduation' : 'buys';
  } else if ((x + B) * y < lo * (y + D)) {
    const t = ((x + B) * y) / lo;
    fillD = t > y ? t - y : 0n;
    capped = 'sells';
  }
  const num = x + fillB;
  const den = y + fillD;
  const bought = (fillB * den) / num;
  const sold = (fillD * num) / den;
  const x1 = num - sold;
  const y1 = den - bought;
  if (x1 >= X_END) graduates = true;
  Object.assign(r, { fillBorkin: fillB, fillDfart: fillD, num, den });
  return { r, x1, y1, graduates, capped };
}

/** One order's share of its batch; every share rounds down. */
export function fill(order, r) {
  if (order.sell) {
    const sold = (order.amount * r.fillDfart) / r.inDfart;
    return { dfart: (order.amount * (r.inDfart - r.fillDfart)) / r.inDfart, borkin: (sold * r.num) / r.den };
  }
  const spent = (order.amount * r.fillBorkin) / r.inBorkin;
  return { borkin: (order.amount * (r.inBorkin - r.fillBorkin)) / r.inBorkin, dfart: (spent * r.den) / r.num };
}

/** Pool seed at graduation: all real BORKIN and DFART at the curve's last price. */
export function seed(x, y) {
  const borkin = x - X0;
  let dfart = (borkin * y) / x;
  const room = MAX_SUPPLY - (Y0 - y);
  if (dfart > room) dfart = room;
  return { borkin, dfart };
}

// ------------------------------------------------------------------ walk-through

const T = (n) => BigInt(n) * E18; // whole tokens
const s = (v) => v.toString();

function walk() {
  let x = X0;
  let y = Y0;
  const steps = [];
  const batches = [
    {
      block: 6_530_400,
      note: 'opening batch: three pre-orders sent before OPEN_HEIGHT, cleared together; buys over the 5% limit fill pro rata',
      orders: [
        { who: 'A', sell: false, amount: T(1_000_000) },
        { who: 'B', sell: false, amount: T(500_000) },
        { who: 'C', sell: false, amount: T(10_000) },
      ],
    },
    {
      block: 6_530_401,
      note: 'a quiet block: buys and a sell inside the limit, everyone at one price',
      orders: [
        { who: 'D', sell: false, amount: T(20_000) },
        { who: 'A', sell: true, amount: T(1_000_000) },
      ],
    },
    {
      block: 6_530_402,
      note: 'everyone dumps at once: sells over the 5% limit fill pro rata, the rest of the DFART comes back',
      orders: [
        { who: 'A', sell: true, amount: T(16_000_000) },
        { who: 'B', sell: true, amount: T(8_500_000) },
        { who: 'D', sell: true, amount: T(4_200_000) },
        { who: 'E', sell: false, amount: T(1_000) },
      ],
    },
  ];
  for (const b of batches) {
    const B = b.orders.filter((o) => !o.sell).reduce((a, o) => a + o.amount, 0n);
    const D = b.orders.filter((o) => o.sell).reduce((a, o) => a + o.amount, 0n);
    const before = { x: s(x), y: s(y), upper: s(upper(x)), lower: s(lower(x)) };
    const c = clear(x, y, B, D);
    steps.push({
      block: b.block,
      note: b.note,
      before,
      orders: b.orders.map((o) => {
        const f = fill(o, c.r);
        return { who: o.who, side: o.sell ? 'sell' : 'buy', amount: s(o.amount), dfart_out: s(f.dfart), borkin_out: s(f.borkin) };
      }),
      result: Object.fromEntries(Object.entries(c.r).map(([k, v]) => [k, s(v)])),
      capped: c.capped,
      after: { x: s(c.x1), y: s(c.y1) },
      graduates: c.graduates,
    });
    x = c.x1;
    y = c.y1;
  }
  return steps;
}

function graduation() {
  // Start one block from the end: x just under X_END, then a buy batch larger than what is left.
  const x = X_END - T(100_000);
  const y = (X0 * Y0) / x + 1n; // x·y ≥ k, as the contract keeps it
  const B = T(1_000_000);
  const c = clear(x, y, B, 0n);
  const sd = seed(c.x1, c.y1);
  return {
    note: 'buys pass the graduation point: they fill pro rata up to it, then the pool is seeded at the last curve price',
    before: { x: s(x), y: s(y), upper: s(upper(x)) },
    order: { who: 'F', side: 'buy', amount: s(B), ...Object.fromEntries(Object.entries(fill({ sell: false, amount: B }, c.r)).map(([k, v]) => [k === 'dfart' ? 'dfart_out' : 'borkin_out', s(v)])) },
    result: Object.fromEntries(Object.entries(c.r).map(([k, v]) => [k, s(v)])),
    capped: c.capped,
    after: { x: s(c.x1), y: s(c.y1) },
    graduates: c.graduates,
    pool_seed: { borkin: s(sd.borkin), dfart: s(sd.dfart) },
  };
}

function curvePoints() {
  // Spot price (BORKIN per DFART, ×1e18) and DFART sold at round raise levels.
  const k = X0 * Y0;
  return [0n, 1_440_000n, 3_600_000n, 7_200_000n, 14_400_000n].map((raised) => {
    const x = X0 + raised * E18;
    const y = k / x;
    return { borkin_raised: s(raised * E18), dfart_sold: s(Y0 - y), spot_e18: s((x * E18) / y) };
  });
}

export function build() {
  return {
    description:
      'DogFart (DFART.md): the batch clearing rule, order shares and graduation, computed by reference/dogfart.mjs independently of the contract. Amounts are 18-decimal units; integer division rounds down exactly where the contract does. Express/packed vectors: vectors/packed_dogfart.json (generated from packed/DogFart.json).',
    constants: {
      OPEN_HEIGHT: s(OPEN_HEIGHT),
      MAX_SUPPLY: s(MAX_SUPPLY),
      X0: s(X0),
      Y0: s(Y0),
      GRADUATION_RAISE: s(GRADUATION_RAISE),
      X_END: s(X_END),
      MOVE: '105/100 (spot price), applied to x as sqrt(x^2 * 105 / 100)',
    },
    curve: curvePoints(),
    batches: walk(),
    graduation: graduation(),
  };
}

const isMain = process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1];
if (isMain) {
  const file = join(dirname(fileURLToPath(import.meta.url)), '..', 'vectors', 'dog_fart.json');
  const text = JSON.stringify(build(), null, 2) + '\n';
  if (process.argv.includes('--write')) {
    writeFileSync(file, text);
    console.log(`wrote ${file}`);
  } else {
    // Compare parsed JSON, so a CRLF checkout still matches.
    const ok = JSON.stringify(JSON.parse(readFileSync(file, 'utf8'))) === JSON.stringify(JSON.parse(text));
    console.log(ok ? 'dog_fart.json: ok' : 'dog_fart.json: MISMATCH');
    process.exit(ok ? 0 : 1);
  }
}
