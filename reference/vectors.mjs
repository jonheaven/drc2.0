// Checks vectors/*.json against reference/drc2.mjs. `--write` regenerates them.
//   node reference/vectors.mjs          # check (exit 1 on any mismatch)
//   node reference/vectors.mjs --write  # regenerate
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as d from './drc2.mjs';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const write = process.argv.includes('--write');

const G_PKH = d.hash160(d.unhex('0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798'));
const ONES = Buffer.alloc(20, 0x11);
const TWOS = Buffer.alloc(20, 0x22);

function build() {
  const accounts = [
    { label: 'P2PKH of the secp256k1 generator point (compressed)', address: d.base58check(d.P2PKH_VERSION, G_PKH) },
    { label: 'P2PKH, hash160 = 0x11 x 20', address: d.base58check(d.P2PKH_VERSION, ONES) },
    { label: 'P2SH, hash160 = 0x22 x 20', address: d.base58check(d.P2SH_VERSION, TWOS) },
  ].map((a) => {
    const script = d.addressToScript(a.address);
    return { ...a, pkscript: d.hex(script), evm_address: d.evmAddressOfScript(script) };
  });

  const module = {
    name: d.MODULE_NAME,
    script: d.hex(d.moduleScript()),
    ledger_key_hash160: d.moduleLedgerKey(),
    note: 'A DRC-20 ledger keyed like wonky-dogeord stores non-standard scripts under hex hash160(script).',
  };

  const chain = {
    chain_id_mainnet: '0x' + d.CHAIN_ID_MAINNET.toString(16),
    chain_id_mainnet_decimal: d.CHAIN_ID_MAINNET.toString(),
    chain_id_mainnet_ascii: Buffer.from(d.CHAIN_ID_MAINNET.toString(16), 'hex').toString(),
    chain_id_testnet: '0x' + d.CHAIN_ID_TESTNET.toString(16),
    chain_id_testnet_ascii: Buffer.from(d.CHAIN_ID_TESTNET.toString(16), 'hex').toString(),
    gas_per_byte: d.GAS_PER_BYTE,
    gas: [1, 100, 4541, 65536].map((n) => ({ byte_len: n, gas_limit: d.gasLimit(n) })),
    engine_units: [
      { base: '150000000', dec: 8, units_18: d.toEngineUnits(150000000n, 8).toString() },
      { base: '1', dec: 0, units_18: d.toEngineUnits(1n, 0).toString() },
      { base: '42', dec: 18, units_18: d.toEngineUnits(42n, 18).toString() },
    ],
  };

  const contract = '0x' + '5a'.repeat(20);
  const swap = d.dogeswapPackedSwap(1, true, 10n ** 18n, 99n * 10n ** 16n, 6510000);
  const express = [
    { label: 'raw calldata, 2 bytes', contract, enc: 0, payload: 'aabb' },
    { label: 'DogeSwap packed swap (PACKED.md): pool 1, token0 -> token1, 1e18 in, min 0.99e18 out, deadline 6,510,000', contract, enc: 0, payload: d.hex(swap) },
    { label: 'empty calldata (fallback / receive)', contract, enc: 0, payload: '' },
  ].map((x) => {
    const data = d.expressData(x.contract, x.enc, d.unhex(x.payload));
    return { ...x, data: d.hex(data), data_len: data.length, script: d.hex(d.opReturnScript(data)), b64: d.b64Field(x.enc, d.unhex(x.payload)) };
  });
  const express_invalid = [
    { label: 'data longer than 80 bytes', script: d.hex(d.opReturnScript(Buffer.concat([d.expressData(contract, 0, Buffer.alloc(56)), Buffer.alloc(1)]))) },
    { label: 'encoding byte 0x03', script: d.hex(d.opReturnScript(Buffer.concat([Buffer.from([0xd4, 0x01, 0x01]), Buffer.alloc(20, 0x5a), Buffer.from([0x03])]))) },
    { label: 'version 0x02', script: d.hex(d.opReturnScript(Buffer.concat([Buffer.from([0xd4, 0x02, 0x01]), Buffer.alloc(20, 0x5a), Buffer.from([0x00])]))) },
    { label: 'header cut short (23 bytes)', script: d.hex(d.opReturnScript(Buffer.concat([Buffer.from([0xd4, 0x01, 0x01]), Buffer.alloc(20, 0x5a)]))) },
    { label: 'trailing byte after the push', script: d.hex(d.opReturnScript(d.expressData(contract, 0, Buffer.alloc(0)))) + '00' },
  ];

  const messages = ['', 'hello', 'DRC2.0 on Dogecoin', 'x'.repeat(300)].map((m) => ({
    message: m.length > 40 ? `"x" x ${m.length}` : m,
    message_hex: d.hex(Buffer.from(m)),
    digest: d.hex(d.dogecoinMessageDigest(m)),
  }));

  const g = d.p2pkhScript(G_PKH);
  const locks = [1, 16, 17, 127, 128, 255, 32768, 6_600_000, 499_999_999].map((h) => ({
    pkscript: d.hex(g),
    unlock_height: h,
    redeem_script: d.hex(d.cltvRedeemScript(g, h)),
    locked_pkscript: d.hex(d.cltvLockedScript(g, h)),
    locked_address: d.base58check(d.P2SH_VERSION, d.hash160(d.cltvRedeemScript(g, h))),
  }));

  const bodies = {
    withdraw: d.withdrawBody('WOWDOG', '1000'),
    call_by_address: d.callBody(contract, d.b64Field(0, swap)),
  };

  return {
    'accounts.json': { description: 'DRC2.0 account of a Dogecoin address: keccak256(pkscript)[12..] (spec §3.1)', vectors: accounts },
    'module.json': { description: 'The module script every DRC2.0 inscription is sent to (spec §4.2)', ...module },
    'chain.json': { description: 'Chain id, gas and amount scaling (spec §2, §5, §8)', ...chain },
    'express.json': { description: 'Express OP_RETURN calls (spec §6)', valid: express, invalid: express_invalid },
    'message_digest.json': { description: '0xfe precompile digest: sha256d(CompactSize(25) || "Dogecoin Signed Message:\\n" || CompactSize(len) || msg) (spec §7.1)', vectors: messages },
    'cltv_lock.json': { description: '0xfb precompile: P2SH(<h> CLTV DROP DUP HASH160 <pkh> EQUALVERIFY CHECKSIG) (spec §7.2)', vectors: locks },
    'bodies.json': { description: 'Inscription bodies built by the reference helpers (spec §4.1, §5.2)', ...bodies },
  };
}

const files = build();
let bad = 0;
mkdirSync(join(root, 'vectors'), { recursive: true });
for (const [name, value] of Object.entries(files)) {
  const path = join(root, 'vectors', name);
  const text = JSON.stringify(value, null, 2) + '\n';
  if (write) {
    writeFileSync(path, text);
    console.log('wrote', name);
    continue;
  }
  let have = '';
  try {
    have = readFileSync(path, 'utf8').replace(/\r\n/g, '\n');
  } catch {
    /* missing */
  }
  if (have === text) console.log('ok  ', name);
  else {
    console.log('FAIL', name);
    bad++;
  }
}
if (bad) process.exit(1);
