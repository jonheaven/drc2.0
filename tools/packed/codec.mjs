// Reference encoder and decoder for DRC2.0 packed calls (PACKED.md). No dependencies.
// Layouts are packed/<Contract>.json. Values: integers as bigint, number or decimal string;
// bool as boolean; address and bytes32 as 0x-hex strings.

export const EXPRESS_MAX_CALLDATA = 56;
export const AMOUNT_MAX = (1n << 128n) - 1n;
export const FLOOR_MAX_MANTISSA = 999_999n;

const UINT_BITS = { uint8: 8, uint16: 16, uint32: 32, uint64: 64 };
const FIXED = { bool: 1, address: 20, bytes32: 32 };
export const TYPES = ['uint8', 'uint16', 'uint32', 'uint64', 'bool', 'amount', 'floor', 'address', 'bytes32'];

export class PackedError extends Error {
  constructor(kind, message) {
    super(`${kind}: ${message}`);
    this.kind = kind; // 'BadPacked' | 'Unguarded' | 'Layout'
  }
}
const bad = (m) => new PackedError('BadPacked', m);

/** Largest encoding of one field, in bytes. */
export function maxFieldSize(type) {
  if (type in UINT_BITS) return Math.ceil(UINT_BITS[type] / 7);
  if (type in FIXED) return FIXED[type];
  if (type === 'amount') return Math.ceil(133 / 7); // x < 2^133
  if (type === 'floor') return lebLength((FLOOR_MAX_MANTISSA << 5n) | 31n);
  throw new PackedError('Layout', `unknown type ${type}`);
}

export function maxCallSize(op) {
  return 1 + op.fields.reduce((n, f) => n + maxFieldSize(f.type), 0);
}

// ------------------------------------------------------------------ LEB128

export function leb(v) {
  let n = BigInt(v);
  if (n < 0n) throw bad('negative');
  const out = [];
  do {
    let b = Number(n & 0x7fn);
    n >>= 7n;
    if (n) b |= 0x80;
    out.push(b);
  } while (n);
  return out;
}

function lebLength(v) {
  return leb(v).length;
}

export function readLeb(bytes, at, bits) {
  let v = 0n;
  let shift = 0n;
  for (;;) {
    if (at >= bytes.length) throw bad('truncated number');
    const b = bytes[at++];
    v |= BigInt(b & 0x7f) << shift;
    if (b < 0x80) {
      if (b === 0 && shift !== 0n) throw bad('number not minimal');
      break;
    }
    shift += 7n;
    if (shift >= BigInt(bits)) throw bad('number too long');
  }
  if (v >> BigInt(bits)) throw bad('number out of range');
  return [v, at];
}

// ------------------------------------------------------------------ decimals

/** Rounds down to 6 significant digits (never up): the encoding of a `floor`. */
export function roundFloor(v) {
  let n = BigInt(v);
  const digits = n.toString().length;
  if (digits <= 6) return n;
  const p = 10n ** BigInt(digits - 6);
  return (n / p) * p;
}

export function encodeDecimal(v, kind) {
  let n = BigInt(v);
  if (n < 0n || n > AMOUNT_MAX) throw bad(`${kind} out of range`);
  if (kind === 'floor') n = roundFloor(n);
  if (n === 0n) return [0];
  let e = 0n;
  while (n % 10n === 0n && e < 31n) {
    n /= 10n;
    e++;
  }
  if (kind === 'floor' && n > FLOOR_MAX_MANTISSA) throw bad('floor above 10^37');
  return leb((n << 5n) | e);
}

export function readDecimal(bytes, at, kind) {
  let x;
  [x, at] = readLeb(bytes, at, 133);
  const m = x >> 5n;
  const e = x & 31n;
  if (m === 0n) {
    if (e !== 0n) throw bad('zero with an exponent');
    return [0n, at];
  }
  const max = kind === 'floor' ? FLOOR_MAX_MANTISSA : AMOUNT_MAX;
  if (m > max) throw bad(`${kind} mantissa too large`);
  if (m % 10n === 0n && e !== 31n) throw bad('decimal not canonical');
  const v = m * 10n ** e;
  if (v > AMOUNT_MAX) throw bad(`${kind} out of range`);
  return [v, at];
}

// ------------------------------------------------------------------ fields

function hexBytes(s, len, what) {
  const h = String(s).replace(/^0x/i, '');
  if (!/^[0-9a-fA-F]*$/.test(h) || h.length !== len * 2) throw bad(`${what} must be ${len} bytes of hex`);
  return Array.from({ length: len }, (_, i) => parseInt(h.slice(i * 2, i * 2 + 2), 16));
}

const hexOf = (bytes) => '0x' + Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');

export function encodeField(type, value) {
  if (type in UINT_BITS) {
    const n = BigInt(value);
    if (n < 0n || n >> BigInt(UINT_BITS[type])) throw bad(`${type} out of range`);
    return leb(n);
  }
  switch (type) {
    case 'bool':
      if (typeof value !== 'boolean') throw bad('bool must be true or false');
      return [value ? 1 : 0];
    case 'amount':
    case 'floor':
      return encodeDecimal(value, type);
    case 'address':
      return hexBytes(value, 20, 'address');
    case 'bytes32':
      return hexBytes(value, 32, 'bytes32');
    default:
      throw new PackedError('Layout', `unknown type ${type}`);
  }
}

export function readField(type, bytes, at) {
  if (type in UINT_BITS) {
    const [v, next] = readLeb(bytes, at, UINT_BITS[type]);
    return [type === 'uint64' ? v : Number(v), next];
  }
  switch (type) {
    case 'bool':
      if (at >= bytes.length) throw bad('truncated bool');
      if (bytes[at] > 1) throw bad('bool not 0 or 1');
      return [bytes[at] === 1, at + 1];
    case 'amount':
    case 'floor':
      return readDecimal(bytes, at, type);
    case 'address':
    case 'bytes32': {
      const len = FIXED[type];
      if (at + len > bytes.length) throw bad(`truncated ${type}`);
      return [hexOf(bytes.slice(at, at + len)), at + len];
    }
    default:
      throw new PackedError('Layout', `unknown type ${type}`);
  }
}

// ------------------------------------------------------------------ guards

/** Throws Unguarded when a trade op lacks a live floor or deadline (PACKED.md §4). */
export function checkGuards(op, args) {
  if (!op.trade) return;
  for (const f of op.fields) {
    const v = args[f.name];
    if (f.role === 'deadline' && BigInt(v) === 0n) throw new PackedError('Unguarded', `${op.name}: deadline is 0`);
    if (f.role === 'slippage' && BigInt(v) >= 10_000n) throw new PackedError('Unguarded', `${op.name}: slippage is 100%`);
    if (f.type === 'floor' && BigInt(v) === 0n) throw new PackedError('Unguarded', `${op.name}: ${f.name} is 0`);
  }
}

// ------------------------------------------------------------------ calls

export const opByte = (op) => (typeof op.op === 'number' ? op.op : parseInt(op.op, 16));

function findOp(layout, name) {
  const op = layout.ops.find((o) => o.name === name);
  if (!op) throw new PackedError('Layout', `${layout.contract} has no op ${name}`);
  return op;
}

/** Packed calldata for `layout`'s op `name`. Floors are rounded down to 6 significant digits. */
export function encodeCall(layout, name, args = {}) {
  const op = findOp(layout, name);
  const out = [opByte(op)];
  for (const f of op.fields) {
    if (!(f.name in args)) throw bad(`${op.name}: missing ${f.name}`);
    out.push(...encodeField(f.type, args[f.name]));
  }
  const decoded = decodeArgs(op, Uint8Array.from(out));
  checkGuards(op, decoded);
  if (out.length > EXPRESS_MAX_CALLDATA) throw bad(`${op.name}: ${out.length} bytes, over ${EXPRESS_MAX_CALLDATA}`);
  return Uint8Array.from(out);
}

function decodeArgs(op, bytes) {
  const args = {};
  let at = 1;
  for (const f of op.fields) [args[f.name], at] = readField(f.type, bytes, at);
  if (at !== bytes.length) throw bad(`${op.name}: ${bytes.length - at} extra bytes`);
  return args;
}

/** Decodes and checks a packed call exactly as the contract does. */
export function decodeCall(layout, data) {
  const bytes = data instanceof Uint8Array ? data : Uint8Array.from(hexBytes(data, String(data).replace(/^0x/i, '').length / 2, 'calldata'));
  if (bytes.length === 0) throw bad('empty call');
  const op = layout.ops.find((o) => opByte(o) === bytes[0]);
  if (!op) throw bad(`unknown op 0x${bytes[0].toString(16).padStart(2, '0')}`);
  const args = decodeArgs(op, bytes);
  checkGuards(op, args);
  return { op: opByte(op), name: op.name, args };
}

export { hexOf };
