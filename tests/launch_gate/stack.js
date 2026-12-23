// The live developer-network stack the launch-gate end-to-end test runs on: shear-regtest-q1, on
// loopback ports the system picks. Nothing in it is a stand-in. The Shear Sentinel node is the
// program as an operator starts it, with the built proof verifier and ShearHash. ShearK-Miner is
// the program as a miner starts it, mining on the node's miner port with a wallet's claim key.
// The follower is a node in this process, of the same chain, with the same verifier and hash,
// that syncs from the Sentinel over the peer link: the test reads the chain from it, and builds
// its transactions against its ledger with the builder kit. Every transaction goes in through
// the Sentinel's wallet port, as a wallet's does.
//
// Every process started here is recorded by its pid and stopped by that pid in closeAll(); one
// left running when this process ends is killed then.
import { fork, spawn } from 'node:child_process';
import net from 'node:net';
import { existsSync, mkdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';

import { QNode } from '../../crypto/qr/node.js';
import { QPeers } from '../../crypto/qr/peer.js';
import { MemoryStore } from '../../crypto/qr/store.js';
import { biniusVerifiers, biniusProver } from '../../crypto/qr/binius.js';
import { shearHashPow } from '../../crypto/qr/pow.js';
import { setHashBackend } from '../../crypto/shear_hash.js';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { blockBody, itemDigest } from '../../crypto/qr/block.js';
import { anchorHeights } from '../../crypto/qr/ledger.js';
import { nullifier } from '../../crypto/qr/note.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { claimKeySecret, claimKeyTag, claimNullifier } from '../../crypto/qr/dins.js';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { networkOf } from '../../sentinel/src/sentinel.js';
import { sentinelConfig } from '../../sentinel/src/config.js';
import { WALLET_MSG as W } from '../../sentinel/src/wallet_service.js';

export const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const SENTINEL = join(ROOT, 'sentinel', 'bin', 'shear-sentinel.js');
const SHEARK = join(ROOT, 'sheark-miner', 'quill', 'main.js');
export const POOL_MAIN = join(ROOT, 'pool', 'src', 'main.js');
const OUT_KEPT = 1 << 20;

export const sleep = (ms) => new Promise((done) => { setTimeout(done, ms); });
export const hex = (b) => Buffer.from(b).toString('hex');

// Wait until check() gives something true, and give it; past `ms` it throws with `what`.
export async function until(what, check, { ms = 15 * 60_000, every = 200 } = {}) {
  const end = Date.now() + ms;
  for (;;) {
    const r = await check();
    if (r) return r;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await sleep(every);
  }
}

// The processes of one test file. A process started in a group of its own (`group`: a program
// that starts children of its own) is stopped with its whole group.
export class Procs {
  constructor() {
    this.live = new Map();
    this.started = [];
    this.onExit = () => {
      for (const p of this.live.values()) signal(p, 'SIGKILL');
    };
    process.once('exit', this.onExit);
  }

  fork(cmd, args, { env = {}, name }) {
    const child = fork(cmd, args, { cwd: ROOT, stdio: ['ignore', 'pipe', 'pipe', 'ipc'], env: { ...process.env, ...env } });
    return this.#wrap(child, name, false);
  }

  spawn(cmd, args, { env = {}, cwd = ROOT, name, group = false }) {
    const child = spawn(cmd, args, { cwd, stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env, ...env }, detached: group });
    return this.#wrap(child, name, group);
  }

  #wrap(child, name, group) {
    let text = '';
    const take = (d) => {
      text += String(d);
      if (text.length > OUT_KEPT) text = text.slice(-OUT_KEPT);
    };
    child.stdout.on('data', take);
    child.stderr.on('data', take);
    const p = { child, pid: child.pid, name, group, exit: null, out: () => text, tail: (n = 3000) => text.slice(-n) };
    if (!Number.isInteger(p.pid)) throw new Error(`${name} did not start`);
    p.gone = new Promise((done) => {
      child.once('exit', (code, sig) => {
        p.exit = { code, signal: sig };
        this.live.delete(p.pid);
        done(p.exit);
      });
    });
    this.live.set(p.pid, p);
    this.started.push({ pid: p.pid, name });
    return p;
  }

  // Stop one process by its pid: SIGTERM, then SIGKILL after `graceMs`. Gives how it ended.
  async stop(p, { graceMs = 30_000 } = {}) {
    if (p.exit === null) {
      signal(p, 'SIGTERM');
      const ended = await Promise.race([p.gone, sleep(graceMs).then(() => null)]);
      if (ended === null) {
        signal(p, 'SIGKILL');
        await p.gone;
      }
    }
    // A group's other members go with its first.
    if (p.group) signal(p, 'SIGKILL');
    return p.exit;
  }

  async closeAll() {
    for (const p of [...this.live.values()].reverse()) await this.stop(p, { graceMs: 15_000 });
    process.off('exit', this.onExit);
  }
}

function signal(p, sig) {
  try {
    process.kill(p.group ? -p.pid : p.pid, sig);
  } catch {
    // Already gone.
  }
}

// A wallet of the test: its keys, its claim key and mining tag, and where its miner keeps the
// secret of each share it finds.
export function regtestWallet(name, dir, seed = randomBytes(32)) {
  const keys = walletKeys(seed);
  const cks = claimKeySecret(keys.sk, 0);
  return { name, seed, keys, cks, tag: encodeClaimTag(claimKeyTag(cks)), shares: join(dir, `${name}-shares.jsonl`) };
}

// The shares a miner kept for a wallet: commitment (hex) -> secret.
export function keptShares(wallet) {
  const out = new Map();
  if (!existsSync(wallet.shares)) return out;
  for (const line of readFileSync(wallet.shares, 'utf8').split('\n')) {
    if (line === '') continue;
    let r;
    try {
      r = JSON.parse(line);
    } catch {
      continue;
    }
    if (typeof r.s === 'string' && typeof r.commitment === 'string') out.set(r.commitment, Buffer.from(r.s, 'hex'));
  }
  return out;
}

// The Sentinel node, started from its command. Resolves once it says it is up.
// `peers`: ports of other Sentinels on 127.0.0.1 it dials. Started again on the same `dir`, it is
// the same node come back.
export async function startSentinel(procs, { bin, dir, genesis, peers = [], name = 'sentinel' }) {
  const p = procs.fork(SENTINEL, [
    '--network', 'regtest', '--regtest-genesis', genesis, '--verifier', bin, '--datadir', dir,
    '--listen', '127.0.0.1:0', '--wallet-listen', '127.0.0.1:0', '--miner-listen', '127.0.0.1:0', '--own-peer', '127.0.0.1',
    ...peers.flatMap((port) => ['--peer', `127.0.0.1:${port}`]),
  ], { name });
  const up = await new Promise((done, failed) => {
    p.child.once('message', (m) => (m?.type === 'up' ? done(m) : failed(new Error(`the Sentinel's first message: ${JSON.stringify(m)}`))));
    p.gone.then((r) => failed(new Error(`the Sentinel ended before it was up: ${JSON.stringify(r)} ${p.tail()}`)));
  });
  // How the node stands, asked over the process channel the test made.
  const status = () => new Promise((done, failed) => {
    const take = (m) => {
      if (m?.type !== 'status') return;
      p.child.off('message', take);
      done(m);
    };
    p.child.on('message', take);
    p.child.send({ type: 'status' }, (e) => {
      if (e) failed(e);
    });
  });
  return { proc: p, name, dir, port: up.port, walletPort: up.walletPort, minerPort: up.minerPort, height: up.height, upAt: Date.now(), status };
}

// A node of the chain in this process (real verifier, ShearHash), on a store of its own.
// `events` keeps what its peer layer said of faults and refusals. This module runs on the test
// process's main thread only (no worker thread imports it): it puts the process on RandomX light
// on the JIT, as the Sentinel node checks with (the addon starts on the interpreter).
function chainNode({ bin, work, genesis, name, trace = false }) {
  setHashBackend('jit');
  const chain = networkOf(sentinelConfig(['--network', 'regtest', '--regtest-genesis', genesis]));
  const verifyDir = join(work, `${name}-verify`);
  mkdirSync(verifyDir, { recursive: true, mode: 0o700 });
  const verifier = biniusVerifiers({ bin, workDir: verifyDir });
  const node = new QNode({
    name: chain.name,
    book: chain.book,
    genesis: chain.genesis,
    reserve: chain.reserve,
    verifiers: verifier.verifiers,
    proofBytes: verifier.proofBytes,
    proofWire: verifier.proofWire,
    shareHash: shearHashPow,
    now: () => BigInt(Date.now()),
    store: new MemoryStore(),
    minPrunedWork: chain.minPrunedWork,
  });
  const events = [];
  const peers = new QPeers({ node, onEvent: (e) => { if (e.type === 'fault' || e.type === 'refused' || e.type === 'error') events.push({ ...e, at: name }); } });
  return { node, peers, verifier, events, timeline: trace ? traceHeld(node, peers) : null };
}

// What a node's own getHeld rounds do, read from outside its peer layer (peer.js is not
// changed): when it asks (its mempool read for the digests it names, from #askHeld), when an
// answer is read (a proof taken off the wire in #onHeld), each check of what came in the open
// (verifyAnew from #openRead), what it took, and, at each change, the check time of its dialled
// link and of the two sides. `from` is set when the reading starts (start()); stop() ends the
// sampling. Rows: { ms, row }.
function traceHeld(node, peers) {
  const t = { from: null, rows: [], timer: null };
  const at = () => (t.from === null ? null : Date.now() - t.from);
  const push = (row) => {
    if (t.from !== null) t.rows.push({ ms: at(), row });
  };
  const dialled = () => [...peers.peers].find((p) => p.outbound && p.hello);
  const byRate = node.mempool.byRate.bind(node.mempool);
  node.mempool.byRate = (...a) => {
    if (new Error().stack.includes('askHeld')) push(`ask round ${(dialled()?.heldRounds ?? 0) + 1}, naming ${node.mempool.size}`);
    return byRate(...a);
  };
  const fromWire = node.proofFromWire;
  node.proofFromWire = (p) => {
    if (new Error().stack.includes('onHeld')) push(`answer read: a proof of ${p?.length ?? '?'} bytes`);
    return fromWire(p);
  };
  const anew = node.verifyAnew.bind(node);
  node.verifyAnew = (fn, keep) => {
    const open = new Error().stack.includes('openRead');
    const s = at();
    try {
      return anew(fn, keep);
    } finally {
      if (open) push(`check ${s}..${at()} (${at() - s} ms)`);
    }
  };
  const submit = node.submitTx.bind(node);
  node.submitTx = (tx) => {
    const r = submit(tx);
    push(`took ${hex(itemDigestOf(node, tx)).slice(0, 12)} ok=${r.ok}${r.ok ? '' : ` ${r.reason}`}`);
    return r;
  };
  let last = '';
  t.start = () => {
    t.from = Date.now();
    t.timer = setInterval(() => {
      const p = dialled();
      const ct = peers.checkTime;
      const row = p === undefined ? 'no dialled peer' : `state link ms=${Math.round(p.checkTime.ms)} owes=${p.checkTime.owes} asked=${p.asked?.kind ?? '-'} rounds=${p.heldRounds ?? 0} done=${Boolean(p.heldDone)} out=${Math.round(ct.out.ms)} in=${Math.round(ct.in.ms)} timer=${peers.considerTimer !== null}`;
      if (row !== last) push(row);
      last = row;
    }, 20);
  };
  t.stop = () => clearInterval(t.timer);
  return t;
}
const itemDigestOf = (node, tx) => itemDigest(tx, node.ledger.book);

// A probe: a node that reads what one Sentinel holds in the open the way any node does, by the
// peer protocol. It is brought level with the chain from `syncPort`, then let go of every peer
// while it holds no waiting transaction. Linked later to the node to read (read()), it asks
// that node once, being level with it, for what it holds in the open (getHeld), and hears what
// that node opens after; nothing else reaches it. holds(digest) is then whether that node held
// the transaction in the open.
export async function startProbe({ bin, work, genesis, syncPort, height, name, trace = false }) {
  const { node, peers, events, timeline } = chainNode({ bin, work, genesis, name, trace });
  await peers.connect('127.0.0.1', syncPort);
  await until(`${name} level at block ${height}`, () => node.height === height, { ms: 10 * 60_000, every: 100 });
  peers.disconnect(`127.0.0.1:${syncPort}`);
  await until(`${name} on its own`, () => peers.list().length === 0, { ms: 30_000 });
  if (node.mempool.size !== 0) throw new Error(`${name} came level holding ${node.mempool.size} waiting transactions`);
  return {
    node,
    events,
    // (trace: what its getHeld rounds did, from the read on; see traceHeld.)
    timeline,
    async read(port) {
      timeline?.start();
      const key = await peers.connect('127.0.0.1', port);
      if (key === null) throw new Error(`${name} could not link to 127.0.0.1:${port}`);
    },
    holds: (digest) => node.mempool.entries.some((e) => e.id === digest),
    close() {
      timeline?.stop();
      peers.close();
      node.close();
    },
  };
}

// A wallet's link to the node's wallet port: dial, open, ask; answers come in order.
export function dialWallet(port, book) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1');
    const waiting = [];
    const frames = [];
    let closed = false;
    const link = linkOver(socket, {
      role: 'initiator',
      book,
      onOpen: () => resolve(api),
      onFrame: (f) => {
        const msg = wireDecode(f);
        if (waiting.length) waiting.shift()(msg);
        else frames.push(msg);
      },
      onClose: (reason) => {
        closed = true;
        for (const w of waiting.splice(0)) w(null);
        reject(new Error(`the wallet link closed before it opened: ${reason}`));
      },
    });
    socket.on('error', () => {});
    const api = {
      say: (msg) => link.send(wireEncode(msg)),
      next: () => (frames.length ? Promise.resolve(frames.shift()) : closed ? Promise.resolve(null) : new Promise((r) => waiting.push(r))),
      close: () => link.close?.('done') ?? socket.destroy(),
    };
  });
}

// What a block of the chain was when the follower read it.
// { h, id, size, root, claimSize, claimRoot, credits: [{ commitment (hex), amount, index }] }
export async function startFollower({ bin, work, genesis, sentinel }) {
  const { node, peers, verifier, events } = chainNode({ bin, work, genesis, name: 'follower' });
  const prover = biniusProver({ bin, workDir: work });
  const key = `127.0.0.1:${sentinel.port}`;
  const dial = () => {
    if (!peers.list().some((p) => p.key === key)) peers.connect('127.0.0.1', sentinel.port).catch(() => null);
  };
  dial();
  const redial = setInterval(dial, 2000);
  const step0 = node.ledger.steps.get(0);
  const log = [{ h: 0, id: hex(node.tip.id), size: step0.size, root: step0.root, claimSize: step0.claimSize, claimRoot: step0.claimRoot, credits: [] }];
  let fault = null;
  const record = () => {
    try {
      for (let h = log.length; h <= node.height; h++) {
        const step = node.ledger.steps.get(h);
        if (!step) throw new Error(`the follower no longer holds the record of block ${h}`);
        const head = node.store.head(h);
        const before = log[h - 1].claimSize;
        const credits = (head.credits ?? []).map((c, i) => ({ commitment: hex(c.commitment), amount: c.amount, index: before + i }));
        if (before + credits.length !== step.claimSize) throw new Error(`block ${h}: ${credits.length} credits, the claim tree grew by ${step.claimSize - before}`);
        log.push({ h, id: hex(head.id), size: step.size, root: step.root, claimSize: step.claimSize, claimRoot: step.claimRoot, credits });
      }
      // The blocks read stay the chain's: one developer chain, one miner at a time, no reorg.
      for (let h = Math.max(1, node.height - 3); h <= node.height && h < log.length; h++) {
        if (log[h].id !== hex(node.store.head(h).id)) throw new Error(`block ${h} was replaced after it was read`);
      }
    } catch (e) {
      fault ??= e.message;
    }
  };
  const reading = setInterval(record, 100);

  const f = {
    node,
    peers,
    events,
    log,
    verifier,
    prover,
    book: node.ledger.book,
    get fault() {
      return fault;
    },
    // The Sentinel's tip, once the follower is there too (and has read it into its log).
    async synced() {
      const s = await sentinel.status();
      await until(`the follower at the Sentinel's block ${s.height}`, () => {
        record();
        return node.height === s.height && hex(node.tip.id) === s.tip && log.length === s.height + 1;
      }, { ms: 5 * 60_000, every: 100 });
      if (fault) throw new Error(fault);
      return s.height;
    },
    // A transaction handed to the Sentinel through its wallet port: ok, or the reason.
    async submit(tx) {
      const item = blockBody([tx], verifier.proofWire).items[0];
      const w = await dialWallet(sentinel.walletPort, f.book);
      try {
        w.say({ t: W.submit, item });
        const said = await w.next();
        if (said === null || said.t !== W.submitted) throw new Error(`the wallet port did not answer the submit: ${JSON.stringify(said)}`);
        return said.ok ? { ok: true } : { ok: false, reason: Buffer.from(said.reason).toString('latin1') };
      } finally {
        w.close();
      }
    },
    // Does the follower's mempool hold a transaction that makes the note `cm` (hex)?
    inMempool(cm) {
      return node.mempool.entries.some((e) => [e.tx.cm, ...(e.tx.cms ?? [])].filter(Boolean).map(hex).includes(cm));
    },
    // The note tree place of `cm` (hex), or -1.
    position(cm) {
      const leaves = node.ledger.tree.done[0] ?? [];
      for (let i = leaves.length - 1; i >= 0; i--) if (hex(leaves[i]) === cm) return i;
      return -1;
    },
    // The block that put the note `cm` in the tree, or null while none has.
    landedAt(cm) {
      record();
      const p = f.position(cm);
      if (p < 0) return null;
      for (let h = 1; h < log.length; h++) if (log[h].size > p) return h;
      return null;
    },
    // Does the anchor a block at `height` may use newest hold the tree place `p`? (From the
    // ledger's own anchor rule and the sizes the follower read.)
    newestHolds(height, p) {
      const [h] = anchorHeights(height);
      return h !== undefined && log[h].size > p;
    },
    // A wallet's credits on the chain, oldest first, with each one's secret when its miner kept
    // it: { h, index, amount, commitment, s }.
    credits(wallet) {
      record();
      const kept = keptShares(wallet);
      const out = [];
      for (const b of log) for (const c of b.credits) if (kept.has(c.commitment)) out.push({ ...c, h: b.h, s: kept.get(c.commitment) });
      return out;
    },
    // Has the chain collected the credit of this share?
    collected(wallet, credit) {
      return node.ledger.claimed.has(hex(claimNullifier(wallet.cks, credit.s)));
    },
    unclaimed(wallet) {
      return f.credits(wallet).filter((c) => !f.collected(wallet, c));
    },
    spent(wallet, note) {
      return node.ledger.spent.has(hex(nullifier(wallet.keys.nk, note.rho)));
    },
    close() {
      clearInterval(redial);
      clearInterval(reading);
      peers.close();
      node.close();
    },
  };
  await until('the follower linked to the Sentinel', () => peers.list().some((p) => p.key === key), { ms: 60_000 });
  return f;
}

// The one miner that mines on the Sentinel at a time: ShearK-Miner with a wallet's claim key. It
// is stopped (its process ends, with 0) and started again on the same shares file, which it adds
// to: a miner stopped while a proof is made leaves the chain where it was, as a block every 90
// seconds of a public network would, nearly.
export class MinerSlot {
  constructor(procs, minerPort) {
    this.procs = procs;
    this.minerPort = minerPort;
    this.proc = null;
    this.wallet = null;
    this.runs = [];
  }

  async run(wallet) {
    if (this.proc) throw new Error('a miner is running');
    this.wallet = wallet;
    mkdirSync(dirname(wallet.shares), { recursive: true });
    const p = this.procs.fork(SHEARK, ['--network', 'regtest', '--node', `127.0.0.1:${this.minerPort}`, '--claim-key', wallet.tag, '--worker', `lg-${wallet.name}`, '--shares', wallet.shares], { name: `miner-${wallet.name}` });
    this.proc = p;
    this.runs.push({ pid: p.pid, wallet: wallet.name });
    await until(`ShearK-Miner for ${wallet.name} to start`, () => {
      if (p.exit !== null) throw new Error(`ShearK-Miner ended at its start: ${JSON.stringify(p.exit)} ${p.tail()}`);
      return p.out().includes('mining on 127.0.0.1:');
    }, { ms: 120_000 });
  }

  async pause() {
    const p = this.proc;
    if (!p) return;
    this.proc = null;
    const r = await this.procs.stop(p);
    if (r.code !== 0 || /mining stopped/.test(p.out())) throw new Error(`ShearK-Miner did not stop as asked: ${JSON.stringify(r)} ${p.tail()}`);
  }

  async resume() {
    await this.run(this.wallet);
  }

  async switch(wallet) {
    await this.pause();
    await this.run(wallet);
  }
}
