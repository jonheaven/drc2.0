// Generates everything that comes from the packed-call layouts (PACKED.md §7):
//   node tools/packed/gen.mjs           write the generated files
//   node tools/packed/gen.mjs --check   fail if any is missing or out of date
// Inputs: packed/<Contract>.json. Outputs: contracts/generated/<Contract>Packed.sol,
// vectors/packed_<contract>.json, packed/LAYOUTS.md and, when ../../wow exists, the
// wallet's wow/packages/wowweb/src/lib/drc2PackedLayouts.ts. No dependencies.
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  EXPRESS_MAX_CALLDATA,
  PackedError,
  TYPES,
  decodeCall,
  encodeCall,
  encodeField,
  hexOf,
  leb,
  maxCallSize,
  maxFieldSize,
  opByte,
} from './codec.mjs';

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
const WOW_LIB = resolve(ROOT, '..', '..', 'wow', 'packages', 'wowweb', 'src', 'lib');

// ------------------------------------------------------------------ layouts

export function loadLayouts(root = ROOT) {
  const dir = join(root, 'packed');
  return readdirSync(dir)
    .filter((f) => f.endsWith('.json'))
    .sort()
    .map((f) => JSON.parse(readFileSync(join(dir, f), 'utf8')));
}

const IDENT = /^[a-z][A-Za-z0-9]*$/;

/** Every rule of PACKED.md that a layout can break, as a list of problems. */
export function layoutProblems(layout) {
  const p = [];
  const at = (op) => `${layout.contract}.${op.name ?? '?'}`;
  if (!/^[A-Z][A-Za-z0-9]*$/.test(layout.contract ?? '')) p.push('contract name must be PascalCase');
  const bytes = new Set();
  const names = new Set();
  for (const op of layout.ops ?? []) {
    const b = opByte(op);
    if (!Number.isInteger(b) || b < 1 || b > 255) p.push(`${at(op)}: op must be 0x01..0xff`);
    if (bytes.has(b)) p.push(`${at(op)}: op byte used twice`);
    bytes.add(b);
    if (!IDENT.test(op.name ?? '') || names.has(op.name)) p.push(`${at(op)}: name must be a unique camelCase word`);
    names.add(op.name);
    const fields = new Set();
    for (const f of op.fields ?? []) {
      if (!IDENT.test(f.name ?? '') || fields.has(f.name)) p.push(`${at(op)}.${f.name}: field names must be unique camelCase words`);
      fields.add(f.name);
      if (!TYPES.includes(f.type)) p.push(`${at(op)}.${f.name}: unknown type ${f.type}`);
      if (f.role === 'deadline' && f.type !== 'uint32') p.push(`${at(op)}.${f.name}: a deadline is a uint32 block height`);
      if (f.role === 'slippage' && f.type !== 'uint16') p.push(`${at(op)}.${f.name}: slippage is uint16 basis points`);
      if (f.role && !['deadline', 'slippage'].includes(f.role)) p.push(`${at(op)}.${f.name}: unknown role ${f.role}`);
    }
    if (op.trade) {
      const hasDeadline = op.fields.some((f) => f.role === 'deadline');
      const hasFloor = op.fields.some((f) => f.type === 'floor' || f.role === 'slippage');
      if (!hasDeadline || !hasFloor) p.push(`${at(op)}: a trade needs a deadline and a floor or slippage (PACKED.md §4)`);
    }
    if (TYPES.length && (op.fields ?? []).every((f) => TYPES.includes(f.type))) {
      const max = maxCallSize(op);
      if (max > EXPRESS_MAX_CALLDATA) p.push(`${at(op)}: up to ${max} bytes, over the ${EXPRESS_MAX_CALLDATA}-byte Express limit`);
    }
    for (const ex of op.examples ?? []) {
      try {
        encodeCall(layout, op.name, ex);
      } catch (e) {
        p.push(`${at(op)}: example ${JSON.stringify(ex)} does not encode: ${e.message}`);
      }
    }
  }
  return p;
}

/** Op bytes that equal the first byte of a function selector (PACKED.md §6). */
export function selectorClashes(layout, methodIdentifiers) {
  const first = new Map();
  for (const [sig, sel] of Object.entries(methodIdentifiers)) first.set(parseInt(sel.slice(0, 2), 16), sig);
  const used = new Set(first.keys());
  const free = [];
  for (let b = 1; b < 256 && free.length < 8; b++) if (!used.has(b)) free.push(hex2(b));
  return layout.ops
    .filter((op) => first.has(opByte(op)))
    .map((op) => `${layout.contract}.${op.name} op ${hex2(opByte(op))} clashes with ${first.get(opByte(op))}; free bytes: ${free.join(' ')}`);
}

// ------------------------------------------------------------------ helpers

const hex2 = (b) => '0x' + b.toString(16).padStart(2, '0');
const pascal = (s) => s[0].toUpperCase() + s.slice(1);
const constCase = (s) => s.replace(/([a-z0-9])([A-Z])/g, '$1_$2').toUpperCase();
const SOL_TYPE = { uint8: 'uint8', uint16: 'uint16', uint32: 'uint32', uint64: 'uint64', bool: 'bool', amount: 'uint256', floor: 'uint256', address: 'address', bytes32: 'bytes32' };
const UINT_BITS = { uint8: 8, uint16: 16, uint32: 32, uint64: 64 };
const jsonSafe = (args) => Object.fromEntries(Object.entries(args).map(([k, v]) => [k, typeof v === 'bigint' ? v.toString() : v]));

// ------------------------------------------------------------------ Solidity

function solDecodeLine(f) {
  const t = f.type;
  if (t in UINT_BITS) return [`(v, at) = PackedCalls.readUint(d, at, ${UINT_BITS[t]});`, `c.${f.name} = ${t}(v);`];
  if (t === 'bool') return [`(c.${f.name}, at) = PackedCalls.readBool(d, at);`];
  if (t === 'amount') return [`(c.${f.name}, at) = PackedCalls.readDecimal(d, at, PackedCalls.AMOUNT);`];
  if (t === 'floor') return [`(c.${f.name}, at) = PackedCalls.readDecimal(d, at, PackedCalls.FLOOR);`];
  if (t === 'address') return [`(c.${f.name}, at) = PackedCalls.readAddress(d, at);`];
  return [`(c.${f.name}, at) = PackedCalls.readBytes32(d, at);`];
}

function guardConditions(op) {
  if (!op.trade) return [];
  return op.fields.flatMap((f) => {
    if (f.role === 'deadline' || f.type === 'floor') return [`c.${f.name} == 0`];
    if (f.role === 'slippage') return [`c.${f.name} >= 10_000`];
    return [];
  });
}

export function renderSol(layout) {
  const C = layout.contract;
  const L = [];
  L.push('// SPDX-License-Identifier: MIT');
  L.push(`// GENERATED by tools/packed/gen.mjs from packed/${C}.json. Do not edit: change the layout and run the generator.`);
  L.push('pragma solidity 0.8.28;');
  L.push('');
  L.push('import {PackedCalls} from "../PackedCalls.sol";');
  L.push('');
  L.push(`/// @notice ${C} packed calls (PACKED.md), each small enough for one Express OP_RETURN.`);
  L.push(`/// ${C} implements one \`_packed<Op>\` hook per op; this contract decodes and checks.`);
  L.push(`abstract contract ${C}Packed {`);
  L.push('    /// @notice Packed-call format version (PACKED.md). Wallets read it before sending packed calls.');
  L.push('    uint256 public constant PACKED_CALLS = 1;');
  L.push('');
  for (const op of layout.ops.filter((o) => o.fields.length)) {
    L.push(`    /// @dev ${hex2(opByte(op))} ${op.name}: at most ${maxCallSize(op)} bytes.`);
    L.push(`    struct ${pascal(op.name)}Call {`);
    for (const f of op.fields) L.push(`        ${SOL_TYPE[f.type]} ${f.name};`);
    L.push('    }');
    L.push('');
  }
  for (const op of layout.ops) {
    const arg = op.fields.length ? `${pascal(op.name)}Call memory c` : '';
    L.push(`    function _packed${pascal(op.name)}(${arg}) internal virtual returns (bytes memory);`);
  }
  L.push('');
  L.push('    fallback(bytes calldata data) external returns (bytes memory) {');
  L.push('        if (data.length == 0) revert PackedCalls.BadPacked();');
  L.push('        uint8 op = uint8(data[0]);');
  for (const op of layout.ops) {
    const P = pascal(op.name);
    if (op.fields.length) {
      L.push(`        if (op == ${hex2(opByte(op))}) return _packed${P}(_decode${P}(data));`);
    } else {
      L.push(`        if (op == ${hex2(opByte(op))}) {`);
      L.push('            PackedCalls.done(data, 1);');
      L.push(`            return _packed${P}();`);
      L.push('        }');
    }
  }
  L.push('        revert PackedCalls.BadPacked();');
  L.push('    }');
  for (const op of layout.ops.filter((o) => o.fields.length)) {
    const P = pascal(op.name);
    L.push('');
    L.push(`    function _decode${P}(bytes calldata d) private pure returns (${P}Call memory c) {`);
    L.push('        uint256 at = 1;');
    if (op.fields.some((f) => f.type in UINT_BITS)) L.push('        uint256 v;');
    for (const f of op.fields) for (const line of solDecodeLine(f)) L.push(`        ${line}`);
    L.push('        PackedCalls.done(d, at);');
    const g = guardConditions(op);
    if (g.length) L.push(`        if (${g.join(' || ')}) revert PackedCalls.Unguarded();`);
    L.push('    }');
  }
  L.push('}');
  return L.join('\n') + '\n';
}

// ------------------------------------------------------------------ vectors

function fieldBytes(op, args) {
  return op.fields.map((f) => encodeField(f.type, args[f.name]));
}

function join1(op, parts) {
  return Uint8Array.from([opByte(op), ...parts.flat()]);
}

function invalidFor(layout, op) {
  const out = [];
  const ex = op.examples?.[0];
  if (!ex) return out;
  const parts = fieldBytes(op, ex);
  const valid = join1(op, parts);
  const add = (label, bytes, error) => out.push({ label: `${op.name}: ${label}`, calldata: hexOf(bytes), error });
  add('one extra byte', Uint8Array.from([...valid, 0]), 'BadPacked');
  if (op.fields.length) add('last byte missing', valid.slice(0, -1), 'BadPacked');
  const num = op.fields.findIndex((f) => f.type in UINT_BITS || f.type === 'amount' || f.type === 'floor');
  if (num >= 0) {
    const p = parts.map((x) => [...x]);
    p[num][p[num].length - 1] |= 0x80;
    p[num].push(0);
    add(`${op.fields[num].name} not minimal`, join1(op, p), 'BadPacked');
  }
  const bool = op.fields.findIndex((f) => f.type === 'bool');
  if (bool >= 0) {
    const p = parts.map((x) => [...x]);
    p[bool] = [2];
    add(`${op.fields[bool].name} is 2`, join1(op, p), 'BadPacked');
  }
  const amt = op.fields.findIndex((f) => f.type === 'amount' && BigInt(ex[f.name]) > 0n);
  if (amt >= 0) {
    // Same field as m × 10 with e − 1 (or e = 0): a second spelling, never canonical.
    const v = BigInt(ex[op.fields[amt].name]);
    let m = v;
    let e = 0n;
    while (m % 10n === 0n && e < 31n) {
      m /= 10n;
      e++;
    }
    const p = parts.map((x) => [...x]);
    p[amt] = leb(((m * 10n) << 5n) | (e > 0n ? e - 1n : 0n));
    add(`${op.fields[amt].name} not canonical`, join1(op, p), 'BadPacked');
  }
  const floor = op.fields.findIndex((f) => f.type === 'floor');
  if (floor >= 0) {
    const p = parts.map((x) => [...x]);
    p[floor] = leb(1_000_001n << 5n);
    add(`${op.fields[floor].name} has 7 significant digits`, join1(op, p), 'BadPacked');
  }
  if (op.trade) {
    for (const [i, f] of op.fields.entries()) {
      const p = parts.map((x) => [...x]);
      if (f.role === 'deadline' || f.type === 'floor') p[i] = [0];
      else if (f.role === 'slippage') p[i] = leb(10_000n);
      else continue;
      add(`${f.name} ${f.role === 'slippage' ? 'is 10000' : 'is 0'}`, join1(op, p), 'Unguarded');
    }
  }
  return out;
}

export function renderVectors(layout) {
  const valid = [];
  for (const op of layout.ops) {
    for (const ex of op.examples ?? []) {
      const bytes = encodeCall(layout, op.name, ex);
      const back = decodeCall(layout, bytes);
      valid.push({ label: `${op.name} ${JSON.stringify(jsonSafe(back.args))}`, op: op.name, args: jsonSafe(back.args), calldata: hexOf(bytes), bytes: bytes.length });
    }
  }
  const invalid = [
    { label: 'empty call', calldata: '0x', error: 'BadPacked' },
    { label: 'op 0x00 (reserved)', calldata: '0x00', error: 'BadPacked' },
    ...layout.ops.flatMap((op) => invalidFor(layout, op)),
  ];
  for (const v of invalid) {
    // The generator checks its own vectors: each must fail the way it says.
    let kind = null;
    try {
      decodeCall(layout, v.calldata === '0x' ? new Uint8Array(0) : v.calldata);
    } catch (e) {
      if (!(e instanceof PackedError)) throw e;
      kind = e.kind;
    }
    if (kind !== v.error) throw new Error(`vector "${v.label}" gives ${kind ?? 'no error'}, expected ${v.error}`);
  }
  const doc = {
    description: `${layout.contract} packed calls (PACKED.md). GENERATED by tools/packed/gen.mjs from packed/${layout.contract}.json. 'args' are the decoded values (floors rounded down to 6 significant digits). Every invalid call must revert with the named error.`,
    contract: layout.contract,
    ops: layout.ops.map((op) => ({ op: hex2(opByte(op)), name: op.name, trade: !!op.trade, max_bytes: maxCallSize(op) })),
    valid,
    invalid,
  };
  return JSON.stringify(doc, null, 2) + '\n';
}

// ------------------------------------------------------------------ docs and wallet copy

const FIELD_DOC = (f) => `\`${f.name}:${f.type}\`` + (f.role ? ` (${f.role})` : '');

export function renderLayoutsMd(layouts) {
  const L = ['# Packed-call layouts', '', 'GENERATED by `tools/packed/gen.mjs` from `packed/*.json`. Format: [PACKED.md](../PACKED.md).', ''];
  L.push(`Every op fits the ${EXPRESS_MAX_CALLDATA}-byte Express limit at its largest. Trade ops carry a floor and a deadline (PACKED.md §4).`, '');
  for (const layout of layouts) {
    L.push(`## ${layout.contract}`, '', '| Op | Name | Fields | Max bytes | Trade |', '| --- | --- | --- | --- | --- |');
    for (const op of layout.ops) {
      L.push(`| \`${hex2(opByte(op))}\` | ${op.name} | ${op.fields.map(FIELD_DOC).join(' ') || '(none)'} | ${maxCallSize(op)} | ${op.trade ? 'yes' : ''} |`);
    }
    L.push('');
    for (const op of layout.ops) L.push(`* **${op.name}**: ${op.doc ?? ''}`);
    L.push('', `Vectors: [vectors/packed_${layout.contract.toLowerCase()}.json](../vectors/packed_${layout.contract.toLowerCase()}.json).`, '');
  }
  return L.join('\n');
}

export function walletLayout(layout) {
  return {
    contract: layout.contract,
    ops: layout.ops.map((op) => ({
      op: opByte(op),
      name: op.name,
      trade: !!op.trade,
      fields: op.fields.map((f) => (f.role ? { name: f.name, type: f.type, role: f.role } : { name: f.name, type: f.type })),
    })),
  };
}

export function renderWowTs(layouts) {
  const L = [
    '// GENERATED by specs/drc2.0/tools/packed/gen.mjs from specs/drc2.0/packed/*.json. Do not edit:',
    '// change the layout in the specs repo and run the generator. Format: specs/drc2.0/PACKED.md.',
    "import type { PackedLayout } from './drc2Packed';",
    '',
  ];
  for (const layout of layouts) {
    L.push(`export const ${constCase(layout.contract)}_PACKED: PackedLayout = ${JSON.stringify(walletLayout(layout), null, 2)};`, '');
  }
  return L.join('\n');
}

// ------------------------------------------------------------------ main

export function outputs(root = ROOT) {
  const layouts = loadLayouts(root);
  const problems = layouts.flatMap(layoutProblems);
  if (problems.length) throw new Error('packed layouts:\n  ' + problems.join('\n  '));
  const files = new Map();
  for (const layout of layouts) {
    files.set(join(root, 'contracts', 'generated', `${layout.contract}Packed.sol`), renderSol(layout));
    files.set(join(root, 'vectors', `packed_${layout.contract.toLowerCase()}.json`), renderVectors(layout));
  }
  files.set(join(root, 'packed', 'LAYOUTS.md'), renderLayoutsMd(layouts));
  if (root === ROOT && existsSync(WOW_LIB)) files.set(join(WOW_LIB, 'drc2PackedLayouts.ts'), renderWowTs(layouts));
  return files;
}

/** Writes the generated files (or, with check, lists the stale ones). */
export function generate({ check = false, root = ROOT } = {}) {
  const stale = [];
  for (const [path, content] of outputs(root)) {
    const now = existsSync(path) ? readFileSync(path, 'utf8').replace(/\r\n/g, '\n') : null;
    if (now === content) continue;
    stale.push(path);
    if (!check) {
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, content);
    }
  }
  return stale;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const check = process.argv.includes('--check');
  const stale = generate({ check });
  if (check && stale.length) {
    console.error('out of date (run node tools/packed/gen.mjs):\n  ' + stale.join('\n  '));
    process.exit(1);
  }
  console.log(check ? 'packed: all generated files are current' : stale.length ? `packed: wrote ${stale.length} file(s)` : 'packed: nothing to do');
}
