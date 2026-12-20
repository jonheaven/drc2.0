// Compiles a contract with the pinned settings every DRC2.0 artifact in this repo uses
// (solc 0.8.28, optimizer 200 runs, evmVersion cancun, no viaIR) and writes
// contracts/out/<Name>.json in the shape tools/deploy-body.mjs reads:
//   npm i --no-save solc@0.8.28
//   node tools/compile.mjs contracts/DogeSwap.sol
//   node tools/deploy-body.mjs contracts/out/DogeSwap.json
// Same source + same settings = same bytecode, so anyone can check a deployed contract.
//
// It first regenerates the packed-call code (tools/packed/gen.mjs), and if the contract has
// a layout in packed/, it refuses a build whose op bytes clash with a function selector
// (PACKED.md §6).
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, normalize } from 'node:path';
import solc from 'solc';
import { generate, loadLayouts, selectorClashes } from './packed/gen.mjs';

const [src] = process.argv.slice(2);
if (!src) throw new Error('usage: node tools/compile.mjs contracts/<Name>.sol');
const name = basename(src, '.sol');
const contractsDir = dirname(src);

const wrote = generate();
if (wrote.length) console.log(`packed: regenerated ${wrote.length} file(s); commit them with the build`);

const settings = {
  optimizer: { enabled: true, runs: 200 },
  evmVersion: 'cancun',
  viaIR: false,
  outputSelection: { '*': { '*': ['abi', 'evm.bytecode.object', 'evm.deployedBytecode.object', 'evm.methodIdentifiers'] } },
};
const input = { language: 'Solidity', sources: { [basename(src)]: { content: readFileSync(src, 'utf8') } }, settings };
// Imports resolve inside contracts/ (e.g. ./generated/DogeSwapPacked.sol, ../PackedCalls.sol).
const findImports = (path) => {
  const file = join(contractsDir, normalize(path));
  return existsSync(file) ? { contents: readFileSync(file, 'utf8') } : { error: `not found: ${path}` };
};
const out = JSON.parse(solc.compile(JSON.stringify(input), { import: findImports }));
const errors = (out.errors ?? []).filter((e) => e.severity === 'error');
for (const e of out.errors ?? []) console.error(e.formattedMessage);
if (errors.length) process.exit(1);
const version = solc.version();
if (!version.startsWith('0.8.28+')) throw new Error(`solc ${version}: install solc@0.8.28`);
const c = out.contracts[basename(src)][name];

const layout = loadLayouts().find((l) => l.contract === name);
if (layout) {
  const clashes = selectorClashes(layout, c.evm.methodIdentifiers);
  if (clashes.length) {
    console.error('packed op bytes clash with function selectors (PACKED.md §6):\n  ' + clashes.join('\n  '));
    process.exit(1);
  }
}

const dir = join(contractsDir, 'out');
mkdirSync(dir, { recursive: true });
const artifact = {
  contractName: name,
  compiler: `solc ${version}`,
  settings,
  abi: c.abi,
  bytecode: '0x' + c.evm.bytecode.object,
  deployedBytecode: '0x' + c.evm.deployedBytecode.object,
  methodIdentifiers: c.evm.methodIdentifiers,
};
writeFileSync(join(dir, `${name}.json`), JSON.stringify(artifact, null, 2) + '\n');
console.log(`${name}: ${c.evm.deployedBytecode.object.length / 2} runtime bytes -> ${join(dir, `${name}.json`)}`);
