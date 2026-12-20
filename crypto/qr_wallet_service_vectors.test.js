// The wallet service vector (crypto/vectors/qr_wallet_service.json) says what the node says now.
// Its chain was mined with fresh share secrets, so it is not made again byte for byte: every
// request is checked against the service's parser, and every answer against the chain in the file
// with the chain's own rules (headers, header checks, scan-only bodies).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE } from './vectors/qr_wallet_service.mjs';
import { walletRequest, WALLET_MSG as W, WALLET_RANGE } from '../sentinel/src/wallet_service.js';
import { wireDecode, wireEncode } from './qr/wire.js';
import { devNode } from './qr/dev_kit.js';
import { scanBlock } from './qr/scan.js';
import { NoteTree } from './qr/tree.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const buf = (h) => Buffer.from(h, 'hex');

test('every request is one the service takes, and every refused one it hangs up on', () => {
  assert.deepEqual(v.msg, { ...W });
  assert.equal(v.range, WALLET_RANGE);
  for (const x of v.exchanges) {
    const msg = walletRequest(buf(x.request));
    assert.ok(msg, x.name);
    assert.equal(wireEncode(msg).toString('hex'), x.request, `${x.name}: the one form`);
  }
  for (const x of v.refused) assert.equal(walletRequest(buf(x.request)), null, x.name);
});

test('the answers are the chain in the file, as the chain\'s rules read it', () => {
  const headers = v.headers.map(buf);
  const { node, clock } = devNode({ genesisTimeMs: BigInt(v.genesis.timeMs) });
  clock.ms = BigInt(v.nowMs);
  assert.equal(node.genesis.id.toString('hex'), v.genesis.id);
  assert.ok(node.checkHeaders(headers, 0).ok);
  const tree = new NoteTree();
  const claimTree = new NoteTree();
  let scanned = 0;
  for (const x of v.exchanges) {
    const msg = wireDecode(buf(x.request));
    const answers = x.answers.map((a) => wireDecode(buf(a)));
    if (msg.t === W.hello) {
      assert.deepEqual(answers, [{ t: W.status, height: headers.length, range: WALLET_RANGE, start: BigInt(v.genesis.timeMs) }]);
      continue;
    }
    const last = Math.min(headers.length, msg.from + WALLET_RANGE - 1);
    const count = Math.max(0, last - msg.from + 1);
    if (msg.t === W.getHeaders) {
      assert.equal(answers.length, 1);
      assert.deepEqual(answers[0], { t: W.headers, from: msg.from, headers: headers.slice(msg.from - 1, msg.from - 1 + count) });
      continue;
    }
    assert.equal(answers.length, count + 1, x.name);
    assert.deepEqual(answers.at(-1), { t: W.scanEnd, from: msg.from, count });
    for (const [i, a] of answers.slice(0, -1).entries()) {
      assert.equal(a.t, W.scan);
      assert.equal(a.height, msg.from + i);
      assert.deepEqual(Object.keys(a).sort(), ['height', 'served', 't']);
      // Each body is the one its header names, read onto the tree in order from block 1.
      if (a.height === scanned + 1) {
        const r = scanBlock(headers[a.height - 1], a.served, tree, claimTree);
        assert.ok(r.ok, `${x.name} ${a.height}: ${r.reason}`);
        scanned = a.height;
      }
    }
  }
  assert.equal(scanned, headers.length, 'every block was read');
});
