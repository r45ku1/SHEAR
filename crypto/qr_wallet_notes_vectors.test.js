// The wallet-notes vector (crypto/vectors/qr_wallet_notes.json) says what the chain library says
// now: the reference wallet, run again on the recorded blocks, finds every wallet's notes and
// Spendable exactly as the file has them (the maker checked them against the builders' record).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VECTOR_FILE, walletView } from './vectors/qr_wallet_notes.mjs';
import { wireDecode } from './qr/wire.js';
import { scanBlock } from './qr/scan.js';
import { NoteTree } from './qr/tree.js';
import { deliveryKeys, openNote } from './qr/note_seal.js';

const v = JSON.parse(fs.readFileSync(VECTOR_FILE, 'utf8'));
const all = Array.from({ length: 9 }, (_, i) => i);
const slots = {
  alice: (h) => (h >= v.wallets.alice.privateAt ? [0, 1] : [0]),
  aliceRestored: () => all,
  aliceNeverMade: () => [0],
  bob: () => [0],
  carol: () => all,
};

test('every wallet\'s notes and Spendable are what the chain gives', () => {
  for (const [name, w] of Object.entries(v.wallets)) {
    assert.deepEqual(walletView({ blocks: v.blocks, seed: Buffer.from(w.seed, 'hex'), slotsAt: slots[name] }), w.view, name);
    const branch = v.blocks.slice(0, v.fork).concat(v.branch);
    assert.deepEqual(walletView({ blocks: branch, seed: Buffer.from(w.seed, 'hex'), slotsAt: slots[name] }), w.branchView, `${name} on the branch`);
  }
});

test('the vector holds what it is for', () => {
  const { alice, aliceRestored, aliceNeverMade, bob, carol } = v.wallets;
  assert.ok(alice.view.notes.some((n) => n.slot === 1), 'a note to a private code');
  assert.ok(alice.view.notes.some((n) => n.spentAt !== null) && bob.view.notes.some((n) => n.spentAt !== null), 'spent notes');
  assert.deepEqual(aliceRestored.view, alice.view, 'a restore finds what the wallet had');
  assert.ok(BigInt(aliceNeverMade.view.spendable.at(-1)) < BigInt(alice.view.spendable.at(-1)), 'the tick hides the private code\'s coins');
  assert.equal(carol.view.notes.length, 0);
  assert.ok(carol.view.spendable.every((s) => s === '0'));
  // The lying sender's note opens with alice's main key, and she does not count it.
  const tree = new NoteTree();
  const claimTree = new NoteTree();
  let lie = null;
  for (const b of v.blocks.slice(0, v.lyingAt.height)) {
    const r = scanBlock(Buffer.from(b.header, 'hex'), wireDecode(Buffer.from(b.served, 'hex')), tree, claimTree);
    assert.ok(r.ok);
    if (b.height === v.lyingAt.height) lie = r.notes.find((n) => n.position === v.lyingAt.position);
  }
  assert.ok(lie);
  const opened = openNote(deliveryKeys(Buffer.from(alice.seed, 'hex'), 0), lie.ct);
  assert.ok(opened, 'the lie opens for alice');
  assert.ok(!alice.view.notes.some((n) => n.position === v.lyingAt.position), 'and is not counted');
  // The branch takes back alice's batch and lock: what she spent there is hers again.
  assert.ok(alice.view.notes.some((n) => n.height > v.fork));
  assert.ok(!alice.branchView.notes.some((n) => n.height > v.fork));
  assert.ok(alice.branchView.notes.some((n) => n.spentAt === null && alice.view.notes.find((m) => m.nf === n.nf).spentAt > v.fork));
  assert.equal(v.branch[0].height, v.fork + 1);
  assert.ok(v.branch.length > v.blocks.length - v.fork);
  // Spendable waits for the anchor. A note is not spendable in the block it is mined in.
  const first = alice.view.notes[0];
  assert.equal(alice.view.spendable[first.height - 1], '0');
  assert.ok(alice.view.spendable.some((s) => s !== '0'));
});
