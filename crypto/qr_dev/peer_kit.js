// Test-only helpers for the peer layer (peer.js): real nodes with their own peers on this
// machine's loopback, each on a port the system picks, and a peer that says whatever a test
// makes it say. Never part of a node.
import assert from 'node:assert/strict';
import net from 'node:net';
import { randomBytes } from 'node:crypto';

import { QPeers, PEER, PEER_MSG as T, peerFrame, peerSay, shortBlock } from '../qr/peer.js';
import { headerId } from '../qr/block.js';
import { linkOver } from '../qr/link.js';
import { wireDecode } from '../qr/wire.js';
import { QR_REGTEST_BOOK as BOOK } from '../qr/params.js';
import { shareTopTier } from '../qr/share_dag.js';
import { encodeState } from '../qr/state_codec.js';
import {
  walletKeys, devNode, honestNodeBlock, honestNodeMiner, honestQClaim, honestQTx,
  referenceVerifySpend, referenceVerifyLock, referenceVerifyBatch, referenceVerifyClaim, referenceVerifyReserve,
} from '../qr/dev_kit.js';

export const pause = (ms) => new Promise((done) => { setTimeout(done, ms); });
export async function settled(check, what = 'settled', ms = 20_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what} in time`);
    await pause(5);
  }
}
export const stateOf = (node) => encodeState(node.dumpState());
export const same = (a, b) => a.node.height === b.node.height && a.node.work === b.node.work && a.node.tip.id.equals(b.node.tip.id) && stateOf(a.node).equals(stateOf(b.node));
export const newClock = () => ({ ms: 1_800_000_000_000n });

// A clock for a node's peer layer that the test moves (QPeers `now` and `timers`, peerNode's
// `time`). It stands still while the test waits on the wire, and moves only when the test
// moves it, each timer due by then run at its own time, in the order set; a timer due at once
// runs at once, at the time it is. So what a rule of time reads (how long a peer of a sync
// has had, how fast it brings) is what the test made it, whatever the load on the machine;
// and a check the node makes takes no time on it.
export function peerTime(ms = 1_000_000) {
  const due = [];
  let seq = 0;
  // (While timers fire late: one they set to run at once waits for the next move.)
  let holding = false;
  const run = (timer) => {
    const i = due.indexOf(timer);
    if (i < 0) return;
    due.splice(i, 1);
    t.ms = Math.max(t.ms, timer.at);
    timer.fn();
  };
  const t = {
    ms,
    now: () => t.ms,
    timers: {
      set: (fn, wait) => {
        const timer = { at: t.ms + Math.max(0, Number(wait) || 0), seq: seq++, fn };
        due.push(timer);
        if (timer.at <= t.ms && !holding) setImmediate(() => run(timer));
        return timer;
      },
      clear: (timer) => {
        const i = due.indexOf(timer);
        if (i >= 0) due.splice(i, 1);
      },
    },
    // When the next timer is due (null: none is).
    next: () => (due.length === 0 ? null : Math.min(...due.map((x) => x.at))),
    // Run each timer due by `to`, at its time and in order, and stand at `to`.
    to: (to) => {
      for (;;) {
        const first = due.filter((x) => x.at <= to).sort((x, y) => x.at - y.at || x.seq - y.seq)[0];
        if (first === undefined) break;
        run(first);
      }
      t.ms = Math.max(t.ms, to);
    },
    // Stand at `to` first, then run each timer due by then, in order: every one fires late,
    // at `to`, as on a host too loaded to run a timer at its time (PROT round 7 P3-3). A timer
    // they set to run at once waits for the test's next move (`to`, timeTo), as Node's own
    // loop runs it only after the I/O that waits: the test lets the node read first.
    late: (to) => {
      t.ms = Math.max(t.ms, to);
      const before = seq;
      holding = true;
      try {
        for (;;) {
          const first = due.filter((x) => x.seq < before && x.at <= to).sort((x, y) => x.at - y.at || x.seq - y.seq)[0];
          if (first === undefined) break;
          run(first);
        }
      } finally {
        holding = false;
      }
    },
  };
  return t;
}
// Move a peerTime clock on to `to`, a due time at a time: after each, `between` is awaited
// (what the test's peers say then, and the wait until the node has read it).
export async function timeTo(time, to, between = async () => {}) {
  for (let at = time.next(); at !== null && at <= to; at = time.next()) {
    time.to(at);
    await between();
  }
  time.to(to);
  await between();
}
// Move a peerTime clock on, a due time at a time, until `check` holds (each time after
// `between`), and no further than `most` ms on: the time it held at.
export async function timeUntil(time, check, most, between = async () => {}, what = 'held') {
  const end = time.ms + most;
  await between();
  while (!check()) {
    const at = time.next();
    if (at === null || at > end) throw new Error(`not ${what} within ${most} ms`);
    time.to(at);
    await between();
  }
  return time.ms;
}
// Everything these rogues sent before is read by the node, and everything the node sent them
// before it read that has come: each is answered a ping in turn (a link keeps its order). Not
// for a rogue whose socket the test holds back.
export async function readAll(rs) {
  const live = rs.filter((r) => r.closed === null);
  const had = live.map((r) => r.asked(T.pong).length);
  for (const r of live) r.send({ t: T.ping });
  await settled(() => live.every((r, i) => r.closed !== null || r.asked(T.pong).length > had[i]), 'read by the node');
}

const open = [];
const servers = [];
// Close every node and listener a test file opened.
export async function closePeers() {
  for (const x of open.splice(0)) await x.peers.close();
  for (const s of servers.splice(0)) await s.close();
}

// A node with its peer layer, listening. Nodes of one test share one clock. What it tells its
// peers in the open goes at once, and a stem waits long for its embargo, unless `limits` say
// otherwise. `log`: a list every node's events are added to, with the node's name. `time`: a
// peerTime clock the peer layer reads, in place of the machine's.
export async function peerNode(clock, { limits = {}, node: nodeOpts = {}, random, name = `n${open.length}`, log, host, ownMachineGroups = true, time, ownPeers, addrs, proxy, chosen, allBeside, nodeAbove, Peers = QPeers } = {}) {
  const calls = { n: 0 };
  const count = (verify) => (pub, proof) => {
    calls.n += 1;
    return verify(pub, proof);
  };
  const made = devNode({
    clock,
    verifiers: { verifySpend: count(referenceVerifySpend), verifyLock: count(referenceVerifyLock), verifyBatch: count(referenceVerifyBatch), verifyClaim: count(referenceVerifyClaim), verifyReserve: count(referenceVerifyReserve) },
    ...nodeOpts,
  });
  const events = [];
  // (Peers: the peer layer's class; another release's, for a test of two releases together.)
  const peers = new Peers({
    node: made.node,
    // (Peers start with egress tokens to spare: a test that looks at pacing, which a clock that
    // stands still would hold up, sets serveStartBytes itself; crypto/qr_peer_egress.test.js.)
    limits: { fluffMeanMs: 0, embargoMeanMs: 600_000, serveStartBytes: 2 ** 40, ...(Peers === QPeers ? { serveStartBlocks: 2 ** 40 } : {}), ...limits },
    // (All the nodes and peers of these tests are on one machine, and so of one address
    // group: each is a group of its own for the way a stem goes, as a developer network
    // on one machine has it, unless a test says otherwise. C-892.)
    ownMachineGroups,
    ...(random ? { random } : {}),
    ...(host ? { host } : {}),
    ...(ownPeers ? { ownPeers } : {}),
    // (A book of other nodes' addresses, and a proxy to dial through: crypto/qr_peer_addrs.test.js.)
    ...(addrs ? { addrs } : {}),
    ...(proxy ? { proxy } : {}),
    ...(chosen !== undefined ? { chosen } : {}),
    // (A node that waits for no proof on its thread, as a pool's does: crypto/qr_named_fetch_peer.test.js.)
    ...(allBeside !== undefined ? { allBeside } : {}),
    // (A pool's node names its own node above it: crypto/qr_peer_node_above.test.js.)
    ...(nodeAbove !== undefined ? { nodeAbove } : {}),
    ...(time ? { now: time.now, timers: time.timers } : {}),
    onEvent: (e) => {
      events.push(e);
      if (log) log.push({ at: name, ...e });
    },
  });
  const x = { name, node: made.node, clock, peers, events, keys: walletKeys(), calls };
  x.port = await peers.listen();
  x.key = `127.0.0.1:${x.port}`;
  x.faults = () => events.filter((e) => e.type === 'fault').map((e) => e.reason);
  // This node's own miner: its blocks reach the node through the peer layer, which tells them.
  x.miner = honestNodeMiner({ node: x.node, keys: x.keys, clock, accept: (block) => peers.acceptBlock(block) });
  // Mine one block on this node, without keeping what it earns.
  x.mine = (more = {}) => {
    const { gapMs = 90_000n, ...rest } = more;
    const timeMs = x.node.tip.timeMs + gapMs;
    if (timeMs > clock.ms) clock.ms = timeMs;
    const block = honestNodeBlock({ node: x.node, keys: x.keys, timeMs, pool: true, tier: shareTopTier(x.node.dag.bitsRule(x.node.tip, timeMs)), ...rest });
    const r = peers.acceptBlock(block.block);
    assert.equal(r.ok, true, r.reason);
    return block;
  };
  // Mine blocks on this node until every transaction it holds now is in one (R163: a block
  // names what the next holds): that block.
  x.mineHeld = (more = {}) => {
    const txs = x.node.mempool.entries.map((e) => e.tx);
    for (let n = 0; n < 3; n++) {
      const made = x.mine(more);
      if (txs.every((tx) => made.txs.includes(tx))) return made;
    }
    throw new Error('qr_kit_not_mined');
  };
  // Mine with the keeping miner until the node's wallet holds `count` coins a spend can use.
  x.fund = (count) => {
    const { miner } = x;
    while (miner.credits.length < count) miner.mine({ pool: true });
    miner.settle();
    const { d, addr } = x.keys.address(0);
    const claims = miner.credits.splice(0, count).map((share) => honestQClaim({ ledger: x.node.ledger, shares: [share], addr, fee: 1n }));
    for (const c of claims) assert.deepEqual(x.node.submitTx(c.tx), { ok: true });
    const mined = miner.mineIn(claims.map((c) => c.tx), { pool: true, limit: x.node.ledger.blockBytesLimit() });
    assert.equal(mined.txs.length, count);
    miner.settle();
    return claims.map((c) => ({ keys: x.keys, note: { ...c.note, d }, index: miner.placed(mined, c.tx).positions[0] }));
  };
  // A spend of one coin of this node's wallet: 1,000 to another wallet, the rest back.
  x.spend = (coin, fee = 100n) => honestQTx({ ledger: x.node.ledger, inputs: [coin], fee, outputs: [{ addr: walletKeys().address(1).addr, value: 1_000n }, { addr: x.keys.address(2).addr, value: coin.note.value - 1_000n - fee }] }).tx;
  open.push(x);
  return x;
}

export async function join(a, b) {
  assert.equal(await a.peers.connect('127.0.0.1', b.port), b.key);
  await settled(() => b.peers.list().some((p) => p.key === a.key), 'greeted');
}
export async function part(a, b) {
  a.peers.disconnect(b.key);
  b.peers.disconnect(a.key);
  await settled(() => !a.peers.list().some((p) => p.key === b.key) && !b.peers.list().some((p) => p.key === a.key), 'parted');
}

// A peer that says whatever a test makes it say: one end of a real link, and nothing behind
// it. It dials `target`, or (listen: true) listens for `target` to dial it.
// (The port a peer that dials says it listens on is out of this count. A node names a peer of
// its own machine by that port, so the count keeps below the ports a system gives a listening
// socket: 32768 and up on Linux, 49152 and up elsewhere. Within them a peer that dials and one
// that listens could be given one name, and the node would hang up on the second.)
let roguePort = 20_000;
function rogueEnd(target, socket, role, r) {
  const link = linkOver(socket, {
    role,
    book: BOOK,
    onFrame: (f) => {
      const decoded = wireDecode(f);
      // Item 4 counts chunk frames and drops their bodies. Every other frame is kept,
      // and a rogue that does not ask for counts keeps the chunks too.
      if (r.keepCounts && decoded.t === T.chunk) {
        r.framesKept += 1;
        r.bytesKept += f.length;
        return;
      }
      r.frames.push(Buffer.from(f));
      r.got.push(decoded);
      // Asked for what it holds in the open (getHeld), a rogue answers as an honest peer that
      // holds nothing does, so the node is free to ask it the next thing; `answerHeld: false`
      // leaves the answer to the test.
      if (decoded.t === T.getHeld && r.answerHeld) link.send(peerFrame({ t: T.held, ['txs']: [] }));
    },
    onClose: (reason) => { r.closed = reason; },
  });
  r.socket = socket;
  r.send = (msg) => link.send(peerFrame(msg));
  r.raw = (frame) => link.send(frame);
  r.isOpen = () => link.open;
  r.hello = (over = {}) => r.send({ t: T.hello, v: PEER.version, genesis: target.node.genesis.id, tip: target.node.genesis.id, height: 0, work: 0n, port: r.port, nonce: randomBytes(8), ...over });
}
// A socket to the node that says nothing: no link, no greeting. from: the address of this
// machine it comes from.
export function knock(target, from = '127.0.0.1') {
  const socket = net.connect({ port: target.port, host: '127.0.0.1', localAddress: from });
  const k = { socket, closed: false };
  socket.on('close', () => { k.closed = true; });
  socket.on('error', () => {});
  servers.push({ close: async () => socket.destroy() });
  return k;
}
// via: the address of this machine the rogue is reached at or reaches the node at (loopback
// unless given). from: the address of this machine it dials from. A rogue the node has
// greeted is handed to the test when its connection has made up what a new one owes of
// the time for checks (peer.js #checkTimeLeft; a few ms where checks cost what they cost
// in tests), so that what it sends at once is read; or after 100 ms where it has not by
// then (a node whose clock the test holds, a debt that is the test's own matter, a
// greeting the node does not take).
export async function rogue(target, { hello = {}, greet = true, listen = false, via = '127.0.0.1', from, answerHeld = true } = {}) {
  const r = { got: [], frames: [], framesKept: 0, bytesKept: 0, closed: null, port: roguePort++, answerHeld };
  // The faults the node had laid on anyone before this rogue said a word (thrownOut).
  r.faultsFrom = { target, count: target.faults().length };
  r.asked = (t) => r.got.filter((m) => m.t === t);
  if (listen) {
    const server = net.createServer((socket) => rogueEnd(target, socket, 'responder', r));
    servers.push({ close: () => new Promise((done) => { server.close(() => done()); server.closeAllConnections?.(); }) });
    await new Promise((done) => { server.listen(0, via, done); });
    r.port = server.address().port;
    r.key = `${via}:${r.port}`;
    const dialled = target.peers.connect(via, r.port);
    await settled(() => r.isOpen?.(), 'linked');
    r.hello(hello);
    assert.equal(await dialled, r.key);
    await paid(target, r, from);
    return r;
  }
  r.key = `127.0.0.1:${r.port}`;
  rogueEnd(target, net.connect({ port: target.port, host: via, ...(from ? { localAddress: from } : {}) }), 'initiator', r);
  await settled(() => r.isOpen(), 'linked');
  if (greet) {
    r.hello(hello);
    await settled(() => r.asked(T.hello).length === 1, 'greeted by the node');
    await paid(target, r, from);
  }
  return r;
}
async function paid(target, r, from) {
  // (A peer that came from another address of this machine is known by that address.)
  const key = from ? `${from}:${r.port}` : r.key;
  const end = Date.now() + 100;
  while (r.closed === null && !target.peers.paidUp(key) && Date.now() < end) await pause(2);
}

// A block given to `target` in short form by a peer that holds none of the transactions it
// names for the next one: the node takes it, asks that peer for them (C-1003, getNamed), is
// told it has none, and the peer goes. So the node still lacks them, whatever the block's
// miner holds, with no race. (Whether the empty answer is read before the link ends or not,
// the node is left the same: nothing asked, no one at fault.) Returns the peer, which keeps
// what it was asked.
export async function fromBare(target, block, height, work) {
  const id = headerId(block.header);
  const r = await rogue(target);
  r.send(shortBlock(block, target.node.proofWire, height, work));
  await settled(() => r.asked(T.getNamed).length === 1, 'asked for what the block names');
  assert.ok(target.node.tip.id.equals(id));
  r.send(peerSay.named(id, []));
  target.peers.disconnect(r.key);
  await settled(() => r.closed !== null, 'the bare peer gone');
  return r;
}

export const mark = (x) => ({ state: stateOf(x.node), height: x.node.height });
// The same peer again (it names the port the rogue named), taken as a peer at once: a node
// keeps no one out. Returns the new rogue.
export async function back(target, r) {
  const again = await rogue(target, { hello: { port: r.port } });
  again.port = r.port;
  again.key = r.key;
  await settled(() => target.peers.list().some((p) => p.key === r.key), 'taken as a peer again at once', 3000);
  return again;
}
// The node hung up on the rogue for `reason`, and is itself as it was. The fault is a new
// one: exactly one was laid since the rogue was set up (rogue), and it is `reason`. (The
// last fault alone could be an older one, where the link ended for another cause or for
// none.) A rogue of this kit, of this node, only.
export async function thrownOut(target, r, reason, before) {
  assert.equal(r.faultsFrom?.target, target, 'a rogue of this node, set up by rogue()');
  await settled(() => r.closed !== null, `dropped for ${reason}`);
  assert.deepEqual(target.faults().slice(r.faultsFrom.count), [reason]);
  if (before) {
    assert.ok(stateOf(target.node).equals(before.state));
    assert.deepEqual([target.node.height, target.node.store.height()], [before.height, before.height]);
  }
}
