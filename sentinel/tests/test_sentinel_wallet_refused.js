// A hand-in's ok says the node holds the payment, on its stem; whether its mempool takes it is
// found when the stem ends. Not taken, the link it was handed in
// on is told, with the mempool's reason, when it next asks (getRefused); no other link is, and
// nothing outlives the link. And what is not taken was never in the open mempool, so no wallet was
// shown it as arriving (getWaiting).
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { QR_REGTEST_BOOK, REPLACE_MIN_RAISE_RHO } from '../../crypto/qr/params.js';
import { blockBody, prunedTxs, itemDigest } from '../../crypto/qr/block.js';
import { PEER } from '../../crypto/qr/peer.js';
import { shownWait } from '../../crypto/qr/shown.js';
import { walletKeys, honestQTx, honestQReplace, attackQTx } from '../../crypto/qr/dev_kit.js';
import { newClock, closePeers, peerNode, peerTime } from '../../crypto/qr_dev/peer_kit.js';
import { walletService, walletRequest, WALLET_MSG as W, WALLET_REFUSED_MAX } from '../src/wallet_service.js';

test.after(closePeers);

function dial(port) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    const waiting = [];
    const frames = [];
    let over = false;
    const link = linkOver(socket, {
      role: 'initiator',
      book: QR_REGTEST_BOOK,
      onOpen: () => resolve(api),
      onFrame: (f) => (waiting.length ? waiting.shift()(wireDecode(f)) : frames.push(wireDecode(f))),
      onClose: (reason) => {
        over = true;
        for (const w of waiting.splice(0)) w(null);
        reject(new Error(`closed before open: ${reason}`));
      },
    });
    socket.on('error', () => {});
    const api = {
      say: (msg) => link.send(wireEncode(msg)),
      next: () => (frames.length ? Promise.resolve(frames.shift()) : over ? Promise.resolve(null) : new Promise((r) => waiting.push(r))),
      close: () => link.close('done'),
    };
  });
}

const DRAWS = { early: 0.1, late: 0.5 };
const waitOf = (draw) => -Math.log(1 - draw) * 600_000;

// A node with `coins` of its wallet and its wallet service, on a clock the test moves; a payment
// handed in waits as `x.draw` says. What it shows, it shows at once, or after waits of this mean.
async function serving(coins, fn, fluffMeanMs = 0) {
  const time = peerTime();
  const x = await peerNode(newClock(), { time, limits: { fluffMeanMs, embargoMeanMs: 600_000, embargoMaxMs: 1e9, epochMs: 1e9 } });
  x.time = time;
  x.draw = DRAWS.late;
  x.peers.random = () => x.draw;
  x.coins = x.fund(coins);
  const svc = walletService({ node: x.node, book: QR_REGTEST_BOOK, peers: x.peers, host: '127.0.0.1', port: 0 });
  const port = await svc.listen();
  try {
    await fn(x, port, svc);
  } finally {
    await svc.close();
  }
}
const idOf = (x, tx) => itemDigest(tx, x.node.ledger.book).toString('hex');
async function handIn(x, w, tx, draw = DRAWS.late) {
  x.draw = draw;
  w.say({ t: W.submit, item: blockBody([tx], x.node.proofWire).items[0] });
  const said = await w.next();
  assert.equal(said.t, W.submitted);
  return said.ok ? 'ok' : said.reason.toString('latin1');
}
async function refusedOn(w) {
  w.say({ t: W.getRefused });
  const said = await w.next();
  assert.deepEqual([said.t, Object.keys(said).sort()], [W.refused, ['items', 't']]);
  return said.items.map((i) => {
    assert.deepEqual(Object.keys(i).sort(), ['id', 'reason']);
    return [i.id.toString('hex'), i.reason.toString('latin1')];
  });
}
// What a wallet is shown as arriving, and what is gone of it: digests.
async function waitingOn(x, w) {
  w.say({ t: W.getWaiting });
  const shown = [];
  for (;;) {
    const m = await w.next();
    if (m.t === W.waitingEnd) return { shown, gone: m.gone.map((d) => d.toString('hex')) };
    shown.push(...prunedTxs({ items: m.items, proofRoot: Buffer.alloc(48) }).map((tx) => idOf(x, tx)));
  }
}
function sendOf(x, coin, fee = 100n) {
  const outputs = [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_000n - fee }];
  return { inputs: [coin], outputs, fee, ...honestQTx({ ledger: x.node.ledger, inputs: [coin], outputs, fee }) };
}
const bump = (x, sent) => honestQReplace({ ledger: x.node.ledger, inputs: sent.inputs, outputs: sent.outputs, fee: sent.fee, raise: REPLACE_MIN_RAISE_RHO }).tx;

test('a payment answered ok that the mempool does not take when its stem ends is told to each link it was handed in on, once, with the reason; to no other link', async () => {
  await serving(1, async (x, port) => {
    const [a, b, c, d] = [await dial(port), await dial(port), await dial(port), await dial(port)];
    const sent = sendOf(x, x.coins[0]);
    const more = bump(x, sent);
    assert.equal(await handIn(x, a, more, DRAWS.early), 'ok');
    assert.equal(await handIn(x, b, sent.tx), 'ok', 'whatever else of its coin is held');
    assert.equal(await handIn(x, c, sent.tx), 'ok');
    for (const w of [a, b, c, d]) assert.deepEqual(await refusedOn(w), [], 'both are held');
    x.time.to(x.time.ms + waitOf(DRAWS.early) + 10);
    for (const w of [a, b, c, d]) assert.deepEqual(await refusedOn(w), [], 'one is taken, one is held');
    x.time.to(x.time.ms + waitOf(DRAWS.late));
    assert.equal(x.peers.stem.size, 0);
    const told = [[idOf(x, sent.tx), 'replace_levy']];
    assert.deepEqual([await refusedOn(d), await refusedOn(a), await refusedOn(b), await refusedOn(c)], [[], [], told, told]);
    assert.deepEqual([await refusedOn(b), await refusedOn(c)], [[], []], 'once');
    for (const w of [a, b, c, d]) w.close();
  });
});

// Give this machine's address group a secret with which its wait for each of these entries is
// within its bounds ([id, lo, hi], ms): the first whole ms at which each is shown.
function waitsFor(x, bounds) {
  for (let i = 0; i < 1_000_000; i++) {
    const salt = Buffer.alloc(32);
    salt.writeUInt32BE(i);
    const waits = bounds.map(([id]) => shownWait(salt, id, PEER));
    if (!waits.every((w, k) => w >= bounds[k][1] && w <= bounds[k][2])) continue;
    const { askers } = x.peers;
    const { random } = askers;
    askers.random = () => salt;
    askers.of('here');
    askers.random = random;
    return waits.map(Math.ceil);
  }
  throw new Error('no such secret');
}

test('that a payment was not taken is told no sooner than the asker\'s own wait for it is over, and no sooner than the payment that stood in its way is shown to the asker', async () => {
  const [short, long] = [[1_000, 4_000], [7_000, 12_000]];
  for (const [own, other] of [[long, short], [short, long]]) {
    await serving(1, async (x, port) => {
      const sent = sendOf(x, x.coins[0]);
      const more = bump(x, sent);
      // (Before the link: a link reads its group's secret once, as it opens.)
      const waits = waitsFor(x, [[idOf(x, sent.tx), ...own], [idOf(x, more), ...other]]);
      const w = await dial(port);
      assert.equal(await handIn(x, w, more, DRAWS.early), 'ok');
      assert.equal(await handIn(x, w, sent.tx), 'ok');
      // Both stems end at one moment of the node's clock: one is taken, one is not.
      x.time.to(x.time.ms + waitOf(DRAWS.late) + 10);
      assert.deepEqual([x.peers.stem.size, x.node.mempool.entries.map((e) => e.id)], [0, [idOf(x, more)]]);
      const start = x.clock.ms;
      const at = Math.max(...waits);
      for (const ms of [0, Math.min(...waits), at - 1]) {
        x.clock.ms = start + BigInt(ms);
        assert.deepEqual(await refusedOn(w), [], `at ${ms} ms`);
      }
      x.clock.ms = start + BigInt(at);
      assert.deepEqual(await refusedOn(w), [[idOf(x, sent.tx), 'replace_levy']]);
      assert.deepEqual(await refusedOn(w), []);
      w.close();
    }, PEER.fluffMeanMs);
  }
});

test('a payment is not told as refused where the mempool holds that same payment with another proof', async () => {
  await serving(1, async (x, port) => {
    const w = await dial(port);
    const { tx } = sendOf(x, x.coins[0]);
    assert.equal(await handIn(x, w, tx), 'ok');
    // (The proof is not part of what a payment is named by: the same payment, its proof read into
    // other bytes, comes into the open here.)
    const again = attackQTx(tx, 'proof', (proof) => ({ ...proof }));
    const { proofWire } = x.node;
    x.node.proofWire = (proof) => (proof === again.proof ? Buffer.concat([proofWire(proof), Buffer.alloc(1)]) : proofWire(proof));
    assert.deepEqual(x.node.submitTx(again), { ok: true });
    assert.deepEqual(x.node.mempool.entries.map((e) => e.id), [idOf(x, tx)]);
    x.time.to(x.time.ms + waitOf(DRAWS.late) + 10);
    assert.deepEqual([x.peers.stem.size, x.events.filter((e) => e.type === 'open').map((e) => e.ok)], [0, [false]], 'control: not taken');
    assert.deepEqual(await refusedOn(w), []);
    w.close();
  });
});

test('what a link was not told yet goes with it: a new link from the same address is told nothing, and the payment handed in again is answered with the reason that is true then', async () => {
  await serving(1, async (x, port, svc) => {
    const gone = await dial(port);
    const sent = sendOf(x, x.coins[0]);
    const more = bump(x, sent);
    assert.equal(await handIn(x, gone, sent.tx), 'ok');
    assert.equal(await handIn(x, gone, more, DRAWS.early), 'ok');
    gone.close();
    for (const end = Date.now() + 10_000; svc.connections > 0;) {
      assert.ok(Date.now() < end, 'closed in time');
      await new Promise((r) => { setTimeout(r, 5); });
    }
    x.time.to(x.time.ms + waitOf(DRAWS.late) + 10);
    assert.equal(x.peers.stem.size, 0);
    const w = await dial(port);
    // (As a wallet does: a link it hands in on begins with what waits.)
    await waitingOn(x, w);
    assert.deepEqual(await refusedOn(w), []);
    assert.equal(await handIn(x, w, sent.tx), 'replace_levy');
    assert.equal(await handIn(x, w, more), 'ok');
    w.close();
  });
});

test('a payment refused and then handed in again and held is not told as refused; refused once more, it is', async () => {
  await serving(1, async (x, port) => {
    const w = await dial(port);
    const { tx } = sendOf(x, x.coins[0]);
    const room = x.node.mempool.maxBytes;
    x.node.mempool.maxBytes = 10;
    assert.equal(await handIn(x, w, tx), 'ok');
    x.time.to(x.time.ms + waitOf(DRAWS.late) + 10);
    assert.equal(await handIn(x, w, tx), 'ok');
    assert.deepEqual(await refusedOn(w), []);
    x.time.to(x.time.ms + waitOf(DRAWS.late) + 10);
    assert.deepEqual(await refusedOn(w), [[idOf(x, tx), 'mempool_full']]);
    x.node.mempool.maxBytes = room;
    assert.equal(await handIn(x, w, tx), 'ok');
    x.time.to(x.time.ms + waitOf(DRAWS.late) + 10);
    assert.deepEqual([await refusedOn(w), x.node.mempool.entries.length], [[], 1], 'taken');
    w.close();
  });
});

test('a link keeps no more than WALLET_REFUSED_MAX to be told of, the oldest forgotten first; getRefused names nothing', async () => {
  for (const bad of [{ t: W.getRefused, id: Buffer.alloc(48, 1) }, { t: W.getRefused, from: 1 }]) assert.equal(walletRequest(wireEncode(bad)), null);
  assert.deepEqual(walletRequest(wireEncode({ t: W.getRefused })), { t: W.getRefused });
  await serving(1, async (x, port) => {
    const w = await dial(port);
    let tell = null;
    x.peers.submitTx = (tx, notTaken) => {
      tell = notTaken;
      return { ok: true };
    };
    assert.equal(await handIn(x, w, sendOf(x, x.coins[0]).tx), 'ok');
    const ids = Array.from({ length: WALLET_REFUSED_MAX + 3 }, (_, i) => Buffer.alloc(48, i + 1));
    for (const id of ids) tell(id, 'mempool_full');
    assert.deepEqual(await refusedOn(w), ids.slice(3).map((id) => [id.toString('hex'), 'mempool_full']));
    assert.deepEqual(await refusedOn(w), []);
    w.close();
  });
});

test('a payment not taken when its stem ends was never shown to a wallet as arriving; one taken and then replaced is gone in the very answer that shows its replacement', async () => {
  await serving(2, async (x, port) => {
    const [payer, payee] = [await dial(port), await dial(port)];
    // The one that pays more opens first: the other is never listed.
    const first = sendOf(x, x.coins[0]);
    const more = bump(x, first);
    assert.equal(await handIn(x, payer, first.tx), 'ok');
    assert.equal(await handIn(x, payer, more, DRAWS.early), 'ok');
    assert.deepEqual(await waitingOn(x, payee), { shown: [], gone: [] });
    x.time.to(x.time.ms + waitOf(DRAWS.early) + 10);
    assert.deepEqual(await waitingOn(x, payee), { shown: [idOf(x, more)], gone: [] });
    x.time.to(x.time.ms + waitOf(DRAWS.late));
    assert.deepEqual(await waitingOn(x, payee), { shown: [], gone: [] });
    assert.deepEqual(await refusedOn(payer), [[idOf(x, first.tx), 'replace_levy']]);
    // It opens second: the first is listed, and then replaced, as any replacement in the open is.
    const next = sendOf(x, x.coins[1]);
    const raised = bump(x, next);
    assert.equal(await handIn(x, payer, next.tx, DRAWS.early), 'ok');
    assert.equal(await handIn(x, payer, raised), 'ok');
    x.time.to(x.time.ms + waitOf(DRAWS.early) + 10);
    assert.deepEqual(await waitingOn(x, payee), { shown: [idOf(x, next.tx)], gone: [] });
    x.time.to(x.time.ms + waitOf(DRAWS.late));
    assert.deepEqual(await waitingOn(x, payee), { shown: [idOf(x, raised)], gone: [idOf(x, next.tx)] });
    assert.deepEqual(await refusedOn(payer), []);
    payer.close();
    payee.close();
  });
});
