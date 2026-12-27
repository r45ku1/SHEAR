// The explorer's supply cards are painted from /api/explorer/circulation alone: the figures the
// Public Supply Audit replayed (shear_supply.js), in rho as decimal text, with the audit's own
// status. Rho to SHE is integer arithmetic (10^11 rho a SHE, params.js RHO_PER_SHE), so a large
// figure keeps every digit, and a card shows no figure where the pool gave none.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { QR_REGTEST_NAME, RHO_PER_SHE } from '../../crypto/qr/params.js';
import { peerNode, closePeers, settled, newClock } from '../../crypto/qr_dev/peer_kit.js';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const page = readFileSync(join(repo, 'pool/public/explorer.html'), 'utf8');
const script = page.slice(page.lastIndexOf('<script>') + '<script>'.length, page.lastIndexOf('</script>'));

// A function of the page's script, as the page has it (each is indented four spaces).
function pick(name) {
  const m = script.match(new RegExp(`\\n    function ${name}\\([^)]*\\) \\{[\\s\\S]*?\\n    \\}`));
  assert.ok(m, `the explorer has function ${name}`);
  return m[0];
}
const fns = () => new Function(`${pick('rhoShe')}\n${pick('supplyWord')}\n${pick('supplyCards')}\nreturn { rhoShe, supplyWord, supplyCards };`)();

const CARDS = ['ex-circ-she', 'ex-avg-reward', 'ex-reserve-vault', 'ex-circulating', 'ex-emitted', 'ex-note-count', 'ex-reserve-minted'];
const SHE = (n) => (BigInt(n) * RHO_PER_SHE).toString();

test('rho is shown as SHE with every digit, to eight places, and anything that is no figure is none', () => {
  const { rhoShe } = fns();
  // Always eight places, so a figure never looks rounder than it is.
  assert.equal(rhoShe('0'), '0.00000000');
  assert.equal(rhoShe(SHE(1)), '1.00000000');
  assert.equal(rhoShe('150000000000'), '1.50000000');
  // 21 digits: past what a double holds. The page keeps them all.
  assert.equal(rhoShe('123456789012345678901'), '1234567890.12345678');
  assert.equal(rhoShe('999999999999999999999999'), '9999999999999.99999999');
  // Under a hundred-millionth of a SHE: something, though too small to show.
  assert.equal(rhoShe('1'), '0.00000000');
  for (const bad of [null, undefined, '', '-1', '01', '1.5', '1e3', ' 1', 5, 5n, {}]) assert.equal(rhoShe(bad), null, String(bad));
});

test('the supply cards read the audit\'s figures and status, and never the stale stats fields', () => {
  const { supplyCards, supplyWord } = fns();
  for (const w of ['verified', 'unproven', 'mismatch', 'pending']) assert.equal(supplyWord(w), w);
  for (const w of [undefined, null, '', 'unverifiable', 'ok']) assert.equal(supplyWord(w), null);
  const circ = {
    ok: true, status: 'verified', height: 4, tipHeight: 4,
    circulating: SHE(4), potEmitted: SHE(3), hashBonusEmitted: SHE(1),
    lockedShe: '50000000000', lockedReturnAccrued: '1000', lockedReturnMinted: '0', burned: '0',
  };
  const shown = supplyCards(circ);
  assert.deepEqual(Object.keys(shown).sort(), [...CARDS].sort());
  assert.deepEqual(shown, {
    'ex-circ-she': '4.00000000 SHE · verified at #4',
    'ex-circulating': '4.00000000 SHE · verified at #4',
    'ex-emitted': '4.00000000 SHE · verified at #4',
    'ex-avg-reward': '1.00000000 SHE · verified at #4',
    'ex-reserve-vault': '0.50000000 SHE · verified at #4',
    'ex-reserve-minted': '0.00000000 SHE · verified at #4',
    // The pool gives no count of notes: no figure, not a zero.
    'ex-note-count': '—',
  });
  // Every proof could not be checked again: the figures stand, and say so.
  assert.equal(supplyCards({ ...circ, status: 'unproven' })['ex-circulating'], '4.00000000 SHE · unproven at #4');
  // A broken rule: the figures are of the chain before it, and say so.
  assert.equal(supplyCards({ ...circ, status: 'mismatch' })['ex-circulating'], '4.00000000 SHE · mismatch at #4');
  // Not caught up: the figures checked so far are shown, with the height they are of.
  const behind = supplyCards({ ...circ, status: 'pending', height: 3, tipHeight: 4 });
  assert.equal(behind['ex-circulating'], '4.00000000 SHE · pending at #3');
  for (const k of CARDS.filter((x) => x !== 'ex-note-count')) assert.match(behind[k], / SHE · pending at #3$/, k);
  // No answer, an unknown status, or a field that is no figure: no figure, never a zero.
  for (const none of [{ holders: [] }, {}, null, { ...circ, status: 'unverifiable' }]) {
    for (const k of CARDS) assert.equal(supplyCards(none)[k], '—', `${JSON.stringify(none)} ${k}`);
  }
  assert.equal(supplyCards({ ...circ, circulating: 4 })['ex-circulating'], '—');
  assert.equal(supplyCards({ ...circ, height: 0 })['ex-avg-reward'], '—');
  // The stale v12 stats fields are gone from the page.
  for (const stale of ['circulatingNanos', 'supplyStatus', 'reserveMintedNanos', 'reserveVaultNanos', 'potEmittedNanos', 'hashBonusEmittedNanos', 'circ.emitted']) {
    assert.equal(script.includes(stale), false, stale);
  }
});

test('the explorer paints a live pool\'s circulation answer as verified, with the replay\'s own figures', async (t) => {
  t.after(closePeers);
  const { supplyCards, rhoShe } = fns();
  const { startShearPool } = await import('../src/shear_boot.js');
  const clock = newClock();
  const up = await peerNode(clock);
  for (let i = 0; i < 6; i++) up.mine();
  const live = await startShearPool({ book: QR_REGTEST_NAME, sentinel: { host: '127.0.0.1', port: up.port }, clock, stats: { host: '127.0.0.1', port: 0 } });
  try {
    await settled(() => live.node.height === 6, 'pool at its node\'s height');
    let circ = null;
    const from = Date.now();
    while (!(circ && circ.height === 6 && circ.status !== 'pending')) {
      if (Date.now() - from > 20_000) throw new Error('the replay is not at the tip');
      await new Promise((r) => setTimeout(r, 20));
      circ = await (await fetch(`http://127.0.0.1:${live.statsPort}/api/explorer/circulation`)).json();
    }
    assert.equal(circ.status, 'verified');
    const shown = supplyCards(circ);
    assert.equal(shown['ex-circulating'], `${rhoShe(circ.circulating)} SHE · verified at #6`);
    assert.equal(shown['ex-emitted'], `${rhoShe((BigInt(circ.potEmitted) + BigInt(circ.hashBonusEmitted)).toString())} SHE · verified at #6`);
    assert.equal(shown['ex-reserve-minted'], `${rhoShe(circ.lockedReturnMinted)} SHE · verified at #6`);
    assert.notEqual(rhoShe(circ.circulating), '0.00000000');
    for (const k of CARDS) assert.doesNotMatch(shown[k], /mismatch/, k);
  } finally {
    await live.close();
  }
});
