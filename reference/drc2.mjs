// DRC2.0 reference helpers. No dependencies beyond Node's `crypto`
// (sha256, ripemd160). Every function here is pinned by vectors/*.json:
// `node reference/vectors.mjs` checks them, `--write` regenerates.
//
// CC0 1.0. Not production wallet code: no key handling, no network calls.

import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { encodeCall } from '../tools/packed/codec.mjs';

export const MODULE_NAME = 'DRC20PROG';
export const PROG_P = 'drc20-prog';
export const MODULE_P = 'drc20-module';
export const CHAIN_ID_MAINNET = 0x4452433230n; // "DRC20"
export const CHAIN_ID_TESTNET = 0x445243323074n; // "DRC20t"
export const GAS_PER_BYTE = 12000;
export const EXPRESS_CODE = 0xd4;
export const EXPRESS_VERSION = 0x01;
export const EXPRESS_OP_CALL = 0x01;
export const EXPRESS_MAX_DATA = 80;
export const EXPRESS_HEADER = 24;
export const DOGECOIN_MESSAGE_MAGIC = 'Dogecoin Signed Message:\n';
export const P2PKH_VERSION = 0x1e;
export const P2SH_VERSION = 0x16;

export const hex = (b) => Buffer.from(b).toString('hex');
export const unhex = (h) => Buffer.from(h.replace(/^0x/, ''), 'hex');

export const sha256 = (b) => createHash('sha256').update(b).digest();
export const sha256d = (b) => sha256(sha256(b));
export const hash160 = (b) => createHash('ripemd160').update(sha256(b)).digest();

// ---------------------------------------------------------------- keccak256

const RC = [
  0x0000000000000001n, 0x0000000000008082n, 0x800000000000808an, 0x8000000080008000n,
  0x000000000000808bn, 0x0000000080000001n, 0x8000000080008081n, 0x8000000000008009n,
  0x000000000000008an, 0x0000000000000088n, 0x0000000080008009n, 0x000000008000000an,
  0x000000008000808bn, 0x800000000000008bn, 0x8000000000008089n, 0x8000000000008003n,
  0x8000000000008002n, 0x8000000000000080n, 0x000000000000800an, 0x800000008000000an,
  0x8000000080008081n, 0x8000000000008080n, 0x0000000080000001n, 0x8000000080008008n,
];
const ROT = [
  [0, 36, 3, 41, 18],
  [1, 44, 10, 45, 2],
  [62, 6, 43, 15, 61],
  [28, 55, 25, 21, 56],
  [27, 20, 39, 8, 14],
];
const MASK = (1n << 64n) - 1n;
const rotl = (v, n) => (n === 0n ? v : ((v << n) | (v >> (64n - n))) & MASK);

function keccakF(s) {
  for (let round = 0; round < 24; round++) {
    const C = [0, 1, 2, 3, 4].map((x) => s[x] ^ s[x + 5] ^ s[x + 10] ^ s[x + 15] ^ s[x + 20]);
    const D = [0, 1, 2, 3, 4].map((x) => C[(x + 4) % 5] ^ rotl(C[(x + 1) % 5], 1n));
    for (let i = 0; i < 25; i++) s[i] ^= D[i % 5];
    const B = new Array(25);
    for (let x = 0; x < 5; x++) for (let y = 0; y < 5; y++) B[y + 5 * ((2 * x + 3 * y) % 5)] = rotl(s[x + 5 * y], BigInt(ROT[x][y]));
    for (let x = 0; x < 5; x++) for (let y = 0; y < 5; y++) s[x + 5 * y] = B[x + 5 * y] ^ (~B[((x + 1) % 5) + 5 * y] & MASK & B[((x + 2) % 5) + 5 * y]);
    s[0] ^= RC[round];
  }
}

/** Ethereum keccak256 (original Keccak padding 0x01, not SHA3's 0x06). */
export function keccak256(data) {
  const rate = 136;
  const msg = Buffer.from(data);
  const padLen = rate - (msg.length % rate);
  const padded = Buffer.concat([msg, Buffer.alloc(padLen)]);
  padded[msg.length] ^= 0x01;
  padded[padded.length - 1] ^= 0x80;
  const s = new Array(25).fill(0n);
  for (let off = 0; off < padded.length; off += rate) {
    for (let i = 0; i < rate / 8; i++) s[i] ^= padded.readBigUInt64LE(off + i * 8);
    keccakF(s);
  }
  const out = Buffer.alloc(32);
  for (let i = 0; i < 4; i++) out.writeBigUInt64LE(s[i], i * 8);
  return out;
}

// ---------------------------------------------------------------- addresses

const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

export function base58check(version, payload) {
  const data = Buffer.concat([Buffer.from([version]), payload]);
  const full = Buffer.concat([data, sha256d(data).subarray(0, 4)]);
  let n = BigInt('0x' + full.toString('hex'));
  let s = '';
  while (n > 0n) {
    s = B58[Number(n % 58n)] + s;
    n /= 58n;
  }
  for (const b of full) {
    if (b !== 0) break;
    s = '1' + s;
  }
  return s;
}

export function decodeBase58check(s) {
  let n = 0n;
  for (const c of s) {
    const i = B58.indexOf(c);
    if (i < 0) throw new Error('bad base58');
    n = n * 58n + BigInt(i);
  }
  let h = n.toString(16);
  if (h.length % 2) h = '0' + h;
  let bytes = Buffer.from(h, 'hex');
  const lead = s.match(/^1*/)[0].length;
  bytes = Buffer.concat([Buffer.alloc(lead), bytes]);
  const data = bytes.subarray(0, -4);
  if (!sha256d(data).subarray(0, 4).equals(bytes.subarray(-4))) throw new Error('bad checksum');
  return { version: data[0], payload: data.subarray(1) };
}

export const p2pkhScript = (h160) => Buffer.concat([Buffer.from([0x76, 0xa9, 0x14]), h160, Buffer.from([0x88, 0xac])]);
export const p2shScript = (h160) => Buffer.concat([Buffer.from([0xa9, 0x14]), h160, Buffer.from([0x87])]);

/** Script of a Dogecoin mainnet P2PKH (`D…`) or P2SH (`9…`/`A…`) address. */
export function addressToScript(address) {
  const { version, payload } = decodeBase58check(address);
  if (payload.length !== 20) throw new Error('not a hash160 address');
  if (version === P2PKH_VERSION) return p2pkhScript(payload);
  if (version === P2SH_VERSION) return p2shScript(payload);
  throw new Error(`unsupported version ${version}`);
}

/** DRC2.0 account of a script: `keccak256(script)[12..]` (spec §3.1). */
export const evmAddressOfScript = (script) => '0x' + hex(keccak256(script).subarray(12));
export const evmAddressOf = (address) => evmAddressOfScript(addressToScript(address));

// ---------------------------------------------------------------- module

export const moduleScript = () => Buffer.concat([Buffer.from([0x6a, MODULE_NAME.length]), Buffer.from(MODULE_NAME)]);
/** DRC-20 ledger key of the module script (`hash160`, hex). */
export const moduleLedgerKey = () => hex(hash160(moduleScript()));

// ---------------------------------------------------------------- bodies

export const gasLimit = (byteLen) => byteLen * GAS_PER_BYTE;

/** 18-decimal engine units of a DRC-20 base amount with `dec` decimals. */
export const toEngineUnits = (base, dec) => {
  if (dec > 18) throw new Error('dec > 18');
  return BigInt(base) * 10n ** BigInt(18 - dec);
};

/** `"b"` form: base64 without padding of (encoding byte ‖ data). */
export const b64Field = (enc, data) => Buffer.concat([Buffer.from([enc]), Buffer.from(data)]).toString('base64').replace(/=+$/, '');

export const deployBody = (b) => JSON.stringify({ p: PROG_P, op: 'deploy', b });
export const callBody = (contract, b) => JSON.stringify({ p: PROG_P, op: 'call', c: contract.toLowerCase(), b });
export const withdrawBody = (tick, amt) => JSON.stringify({ p: MODULE_P, op: 'withdraw', tick, amt, module: MODULE_NAME });

// ---------------------------------------------------------------- express

/** OP_RETURN data of an Express call (spec §6). */
export function expressData(contract, enc, payload) {
  const c = unhex(contract);
  if (c.length !== 20) throw new Error('contract must be 20 bytes');
  if (enc > 2) throw new Error('enc must be 0, 1 or 2');
  const d = Buffer.concat([Buffer.from([EXPRESS_CODE, EXPRESS_VERSION, EXPRESS_OP_CALL]), c, Buffer.from([enc]), Buffer.from(payload)]);
  if (d.length > EXPRESS_MAX_DATA) throw new Error(`express data ${d.length} > ${EXPRESS_MAX_DATA}`);
  return d;
}

export function opReturnScript(data) {
  const d = Buffer.from(data);
  const push = d.length <= 75 ? Buffer.from([d.length]) : Buffer.from([0x4c, d.length]);
  return Buffer.concat([Buffer.from([0x6a]), push, d]);
}

// DogeSwap packed ops: the packed-call format (PACKED.md), layout packed/DogeSwap.json.
// `deadline` is a Dogecoin block height and must not be 0; floors round down to 6 digits.

const DOGESWAP = JSON.parse(readFileSync(new URL('../packed/DogeSwap.json', import.meta.url), 'utf8'));
const dogeswap = (op, args) => Buffer.from(encodeCall(DOGESWAP, op, args));

export const dogeswapPackedSwap = (id, zeroForOne, amountIn, minOut, deadline) =>
  dogeswap('swap', { id, zeroForOne, amountIn, minOut, deadline });
export const dogeswapPackedSwap2 = (id1, zeroForOne1, id2, zeroForOne2, amountIn, minOut, deadline) =>
  dogeswap('swap2', { id1, zeroForOne1, id2, zeroForOne2, amountIn, minOut, deadline });
export const dogeswapPackedRemove = (id, shares, min0, min1, deadline) =>
  dogeswap('remove', { id, shares, min0, min1, deadline });
export const dogeswapPackedAdd = (id, amount0, amount1, slippageBps, deadline) =>
  dogeswap('add', { id, amount0, amount1, slippageBps, deadline });
export const dogeswapPackedCreate = (tokenA, tokenB) => dogeswap('create', { tokenA, tokenB });

/** DogeSwap quote: 30 bps of the input stays in the pool, nobody else is paid. */
export function dogeswapQuote(amountIn, reserveIn, reserveOut) {
  const a = BigInt(amountIn), rIn = BigInt(reserveIn), rOut = BigInt(reserveOut);
  if (a <= 0n || rIn <= 0n || rOut <= 0n) return 0n;
  const inWithFee = a * 9970n;
  return (inWithFee * rOut) / (rIn * 10000n + inWithFee);
}

// ---------------------------------------------------------------- 0xfe message digest

function compactSize(n) {
  if (n < 0xfd) return Buffer.from([n]);
  if (n <= 0xffff) {
    const b = Buffer.alloc(3);
    b[0] = 0xfd;
    b.writeUInt16LE(n, 1);
    return b;
  }
  const b = Buffer.alloc(5);
  b[0] = 0xfe;
  b.writeUInt32LE(n, 1);
  return b;
}

/** Digest a Dogecoin wallet signs for `signmessage` (spec §7.1). */
export function dogecoinMessageDigest(message) {
  const magic = Buffer.from(DOGECOIN_MESSAGE_MAGIC);
  const msg = Buffer.from(message);
  return sha256d(Buffer.concat([compactSize(magic.length), magic, compactSize(msg.length), msg]));
}

// ---------------------------------------------------------------- 0xfb CLTV lock

function scriptNum(n) {
  if (n === 0) return Buffer.alloc(0);
  const out = [];
  let v = n;
  while (v > 0) {
    out.push(v & 0xff);
    v = Math.floor(v / 256);
  }
  if (out[out.length - 1] & 0x80) out.push(0x00);
  return Buffer.from(out);
}

function pushInt(n) {
  if (n >= 1 && n <= 16) return Buffer.from([0x50 + n]);
  const b = scriptNum(n);
  return Buffer.concat([Buffer.from([b.length]), b]);
}

/** Redeem script of a CLTV lock: `<h> CLTV DROP DUP HASH160 <pkh> EQUALVERIFY CHECKSIG` (spec §7.2). */
export function cltvRedeemScript(p2pkhScriptBytes, unlockHeight) {
  const s = Buffer.from(p2pkhScriptBytes);
  if (s.length !== 25 || s[0] !== 0x76) throw new Error('P2PKH only');
  if (unlockHeight < 1 || unlockHeight >= 500_000_000) throw new Error('height out of range');
  return Buffer.concat([pushInt(unlockHeight), Buffer.from([0xb1, 0x75, 0x76, 0xa9, 0x14]), s.subarray(3, 23), Buffer.from([0x88, 0xac])]);
}

export const cltvLockedScript = (p2pkhScriptBytes, unlockHeight) => p2shScript(hash160(cltvRedeemScript(p2pkhScriptBytes, unlockHeight)));
