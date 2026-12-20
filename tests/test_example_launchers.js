// Every example launcher in the tree (example.sh, example.bat and their -name kin) is safe to
// ship on mainnet as it is: it names no testnet network and no testnet port, no host of ours,
// and no address but this machine's (127.0.0.1, 0.0.0.0). A launcher that must reach a pool or
// a node holds a placeholder the launcher refuses until it is edited (each program's own test
// runs it). The list below is the whole set: a new launcher is added here, and so is checked.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { hostAddressLines, root } from './host_addresses.js';

const LAUNCHERS = [
  'miner/example.bat',
  'miner/example.sh',
  'pool/example.bat',
  'pool/example.sh',
  'sentinel/pack/example.bat',
  'sentinel/pack/example.sh',
  'sheark-miner/example.bat',
  'sheark-miner/example.sh',
  'sheark-miner/pack/quill/example.bat',
  'sheark-miner/pack/quill/example.sh',
];
const DIRS = ['miner', 'pool', 'sentinel', 'sheark-miner', 'scripts', 'wallet/pack', 'deploy'];
const NAME = /^example(-[a-z]+)?\.(sh|bat|cmd|ps1)$/;

function found(dir, out) {
  for (const ent of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    if (ent.name === 'node_modules' || ent.name.startsWith('.') || ent.name === 'build') continue;
    const rel = `${dir}/${ent.name}`;
    if (ent.isDirectory()) found(rel, out);
    else if (NAME.test(ent.name)) out.push(rel);
  }
  return out;
}

describe('example launchers', () => {
  it('the list is every launcher in the tree', () => {
    const all = DIRS.filter((d) => fs.existsSync(path.join(root, d))).flatMap((d) => found(d, [])).sort();
    assert.deepEqual(all, LAUNCHERS);
  });

  for (const rel of LAUNCHERS) {
    it(`${rel} names no testnet, no host of ours and no address but this machine's`, () => {
      const text = fs.readFileSync(path.join(root, rel), 'utf8');
      assert.doesNotMatch(text, /testnet/i, 'no testnet network');
      assert.doesNotMatch(text, /\b(2690|2974|30405|1111)\b/, 'no testnet port');
      assert.doesNotMatch(text, /\bshear\.digital\b/i, 'no host of ours: a pool or node is a placeholder');
      const ips = (text.match(/\b\d{1,3}(\.\d{1,3}){3}\b/g) ?? []).filter((a) => a !== '127.0.0.1' && a !== '0.0.0.0');
      assert.deepEqual(ips, [], 'no address but this machine\'s');
      assert.deepEqual(hostAddressLines(text), [], 'no host address');
    });
  }
});
