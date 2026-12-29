// One node code (pool/NODE-FILES.md): the node files the pool runs are the Sentinel's own, and
// the eight places in them that are for a pool alone are off unless asked for. Only the pool
// asks: the Sentinel's own code names none of them, so none of them changes what a Sentinel
// does. Whoever makes the Sentinel ask for one by its name, or gives its node or its peer layer
// an option that is not in the lists below, changes what a node does, and meets this test.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
// What asking looks like in code: the option or the call, by its name. (Nine names for the eight
// places: heldPace is of the same place as openHeld.)
const ASKS = {
  openHeld: /\bopenHeld\b/,
  givenTip: /\bgivenTip\b/,
  unheld: /\bunheld\b/,
  openShare: /\bopenShare\b/,
  heldPace: /\bheldPace\b/,
  keepProofs: /\bkeepProofs\b/,
  allBeside: /\ballBeside\b/,
  checkingAhead: /\bcheckingAhead\b/,
  nodeAbove: /\bnodeAbove\b/,
};
// Every option the Sentinel gives the node it makes (crypto/qr/node.js QNode) and its peer layer
// (crypto/qr/peer.js QPeers).
const GIVES = {
  QNode: ['name', 'book', 'genesis', 'genesisPay', 'genesisNote', 'reserve', 'verifiers', 'proofBytes', 'proofWire', 'proofsAhead', 'aheadThreads', 'proofLater', 'shareHash', 'now', 'store', 'minPrunedWork', 'checkpoint'],
  QPeers: ['node', 'host', 'port', 'now', 'ownPeers', 'addrs', 'proxy', 'chosen', 'limits', 'onEvent'],
};
function codeFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    if (name === 'node_modules' || name === 'tests') continue;
    const at = join(dir, name);
    if (statSync(at).isDirectory()) out.push(...codeFiles(at));
    else if (/\.(js|mjs|cjs)$/.test(name)) out.push(at);
  }
  return out;
}
// The code of a file without its comments (a line's `//` to its end, and `/* */`): a name that
// stands in a comment alone asks for nothing.
const uncommented = (text) => text.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:'"`\\])\/\/.*$/gm, '$1');
const named = (dir, read = (t) => t) => {
  const found = new Map();
  for (const file of codeFiles(join(ROOT, dir))) {
    const text = read(readFileSync(file, 'utf8'));
    for (const [what, re] of Object.entries(ASKS)) if (re.test(text)) found.set(what, file.slice(ROOT.length + 1).replaceAll('\\', '/'));
  }
  return found;
};

// The names of the options in each `new <what>({ ... })` of a code without comments, one list for
// each. A spread is named '...', and anything else that is no plain name by its first sign.
function optionsOf(code, what) {
  return code.split(new RegExp(`\\bnew\\s+${what}\\s*\\(`)).slice(1).map((rest) => {
    const parts = [''];
    let depth = 0;
    let quote = null;
    for (let i = 0; i < rest.length; i++) {
      const c = rest[i];
      if (quote !== null) {
        if (c === '\\') i += 1;
        else if (c === quote) quote = null;
        continue;
      }
      if (c === '\'' || c === '"' || c === '`') quote = c;
      if ('([{'.includes(c)) {
        depth += 1;
        if (depth === 1) continue;
      }
      if (')]}'.includes(c)) depth -= 1;
      if (depth <= 0) break;
      if (c === ',' && depth === 1) parts.push('');
      else parts[parts.length - 1] += c;
    }
    return parts.map((p) => p.trim()).filter(Boolean).map((p) => /^(\.\.\.|[\w$]+|.)/.exec(p)[0]);
  });
}

test('the Sentinel asks for none of the places that are for a pool alone', () => {
  const files = codeFiles(join(ROOT, 'sentinel'));
  assert.ok(files.length > 3, 'the Sentinel\'s code is read');
  assert.deepEqual([...named('sentinel', uncommented)], []);
});

test('the Sentinel gives its node and its peer layer the options of the lists here, and no other', () => {
  assert.deepEqual(optionsOf("x = new QNode({ a, ...b, c: d(1, { e: 2 }), f: 'g, h', [i]: 3 }); y = new QNode(z);", 'QNode'), [['a', '...', 'c', 'f', '['], []]);
  const code = codeFiles(join(ROOT, 'sentinel')).map((file) => uncommented(readFileSync(file, 'utf8'))).join('\n');
  for (const [what, names] of Object.entries(GIVES)) assert.deepEqual(optionsOf(code, what).map((l) => l.sort()), [[...names].sort()], what);
});

test('the pool\'s code asks for each of them, and the node files\' code has each (a comment is no code)', () => {
  assert.equal(uncommented('a(); // keepProofs\n/* unheld */ b();\n').includes('keepProofs') || uncommented('/* unheld */ b();').includes('unheld'), false);
  assert.match(uncommented("const u = 'http://x'; f({ keepProofs: true });"), /keepProofs/);
  assert.deepEqual([...named('pool/src', uncommented).keys()].sort(), Object.keys(ASKS).sort());
  const node = uncommented(readFileSync(join(ROOT, 'crypto/qr/node.js'), 'utf8') + readFileSync(join(ROOT, 'crypto/qr/peer.js'), 'utf8'));
  for (const [what, re] of Object.entries(ASKS)) assert.ok(re.test(node), what);
});
