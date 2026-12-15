// Builds the DRC2.0 deploy inscription body for a compiled contract:
//   node tools/deploy-body.mjs contracts/out/DogeSwap.json [constructorArgsHex]
// Writes <name>.deploy.json next to the artifact. Calldata is sent as "b":
// base64 (no padding) of one compression byte (0x00 raw, 0x02 zstd) + data,
// whichever is shorter. Needs Node 23.8+ for zstd; falls back to raw.
import { readFileSync, writeFileSync } from 'node:fs';
import zlib from 'node:zlib';

const [artifactPath, args = ''] = process.argv.slice(2);
const art = JSON.parse(readFileSync(artifactPath, 'utf8'));
const code = Buffer.from((art.bytecode + args.replace(/^0x/, '')).replace(/^0x/, ''), 'hex');
const candidates = [Buffer.concat([Buffer.from([0]), code])];
if (typeof zlib.zstdCompressSync === 'function') {
  const z = zlib.zstdCompressSync(code, { params: { [zlib.constants.ZSTD_c_compressionLevel]: 19 } });
  candidates.push(Buffer.concat([Buffer.from([2]), z]));
}
const best = candidates.sort((a, b) => a.length - b.length)[0];
const b = best.toString('base64').replace(/=+$/, '');
const body = JSON.stringify({ p: 'drc20-prog', op: 'deploy', b });
const out = artifactPath.replace(/\.json$/, '.deploy.json');
writeFileSync(out, JSON.stringify({ contract: art.contractName, encoding: best[0] === 2 ? 'zstd' : 'raw', code_bytes: code.length, body_bytes: body.length, gas_limit: body.length * 12000, body }, null, 2) + '\n');
console.log(`${art.contractName}: ${code.length} code bytes -> ${body.length} body bytes (${best[0] === 2 ? 'zstd' : 'raw'}) -> ${out}`);
