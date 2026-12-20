// Quantum-resistant node: where a node keeps its chain (docs/qr/QR-DESIGN.md section 30). A
// store holds, by height, each block's head (id, header, coinbase, template, shares) and its
// body, the height up to which bodies have had their proofs dropped, and snapshots of the
// node's whole state. MemoryStore keeps them in memory; DiskStore keeps them in a folder, each
// file sealed (state_codec.js) and put in place whole, so a stop at any moment leaves either
// the old file or the new one. Both give back a fresh copy of what was put.
// The folder is the node's alone: its folders are made for the owner only (0700) and one that
// others can enter is not taken; its files are the owner's only (0600); and it has one writer
// at a time (the files `lock.<n>`, below).
import { mkdirSync, readdirSync, readFileSync, renameSync, rmSync, openSync, writeSync, fsyncSync, closeSync, existsSync, statSync, linkSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { join, resolve } from 'node:path';
import { encodeState, decodeState, seal, sealed } from './state_codec.js';

// How a node snapshots its state: one every `snapshotEvery` blocks; the newest `keepRecent` of
// them are kept, and of the older ones each that stands on a multiple of `sparseEvery`. A
// snapshot is the whole state, so it is not written for every block: coming back, or going
// back to a fork, applies at most 63 stored blocks again.
const POLICY = { snapshotEvery: 64, keepRecent: 16, sparseEvery: 64 };
function policy(given) {
  const p = { ...POLICY, ...given };
  if (Object.keys(p).length !== 3 || Object.values(p).some((n) => !Number.isSafeInteger(n) || n < 1)) throw new Error('qr_store');
  return p;
}

const sameChain = (a, b) => encodeState(a).equals(encodeState(b));

export class MemoryStore {
  constructor(opts = {}) {
    Object.assign(this, policy(opts));
    this.chain = null;
    this.heads = [];
    this.bodies = [];
    this.snaps = new Map();
    this.pruned = 0;
  }

  // chain: what names the chain this store is of (book and genesis). A store is of one chain.
  open(chain) {
    if (this.chain !== null && !sameChain(this.chain, chain)) throw new Error('qr_store_chain');
    this.chain = decodeState(encodeState(chain));
  }

  height() {
    return this.heads.length;
  }

  putBlock(height, head, body) {
    if (height !== this.heads.length + 1) throw new Error('qr_store_height');
    this.heads.push(encodeState(head));
    this.bodies.push(encodeState(body));
  }

  putBody(height, body) {
    if (height < 1 || height > this.heads.length) throw new Error('qr_store_height');
    this.bodies[height - 1] = encodeState(body);
  }

  head(height) {
    if (height < 1 || height > this.heads.length) throw new Error('qr_store_height');
    return decodeState(this.heads[height - 1]);
  }

  body(height) {
    if (height < 1 || height > this.heads.length) throw new Error('qr_store_height');
    return decodeState(this.bodies[height - 1]);
  }

  // Forget every block from `height` up.
  dropFrom(height) {
    this.heads.length = Math.min(this.heads.length, height - 1);
    this.bodies.length = this.heads.length;
    this.pruned = Math.min(this.pruned, this.heads.length);
  }

  prunedTo() {
    return this.pruned;
  }

  setPrunedTo(height) {
    this.pruned = height;
  }

  putState(height, state) {
    this.snaps.set(height, encodeState(state));
  }

  // The heights that have a snapshot, newest first.
  states() {
    return [...this.snaps.keys()].sort((a, b) => b - a);
  }

  state(height) {
    if (!this.snaps.has(height)) throw new Error('qr_store_state');
    return decodeState(this.snaps.get(height));
  }

  dropState(height) {
    this.snaps.delete(height);
  }

  // A second, empty store of the same chain, to build another chain in while this one stands
  // (a node that leaves its chain for a heavier one from genesis). adopt(next) puts the staged
  // chain in this store's place, whole; until then nothing of this store has changed.
  stage() {
    const next = new MemoryStore({ snapshotEvery: this.snapshotEvery, keepRecent: this.keepRecent, sparseEvery: this.sparseEvery });
    next.open(this.chain);
    return next;
  }

  adopt(next) {
    Object.assign(this, { heads: next.heads, bodies: next.bodies, snaps: next.snaps, pruned: next.pruned });
  }

  // Give up a staged chain.
  unstage() {}

  close() {}
}

const name = (height) => String(height).padStart(9, '0');

// The stores this process has open on disk, by folder: the newest one opened on a folder is
// its writer.
const writers = new Map();
const alive = (pid) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    // No such process: gone. Not allowed to signal it: it is there.
    return e.code === 'EPERM';
  }
};
// Who holds a folder. A holder puts a file `lock.<n>` in it, n one more than the highest
// there, and the file comes into being whole and only if no file of that name is there (a
// hard link to a file written beside it: of many that try for the same n, one succeeds). The
// folder's holder is the one named in the file with the highest n. So taking a folder, a free
// one or one whose holder is gone, is one step that only one process can make, and nothing is
// ever removed that another process may just have made. A holder that gives the folder up
// writes "no one" into its own file. The record names the process, when it started and the
// machine's boot, so a process id used again by another process is not taken for the holder.
const LOCK_NAME = /^lock\.(\d{12})$/;
const lockName = (n) => `lock.${String(n).padStart(12, '0')}`;
const bootId = () => {
  try {
    return readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim();
  } catch {
    return '';
  }
};
// When a process started, as the system counts it; '' where that cannot be read.
const startOf = (pid) => {
  try {
    const stat = readFileSync(`/proc/${pid}/stat`, 'utf8');
    return stat.slice(stat.lastIndexOf(')') + 2).split(' ')[19] ?? '';
  } catch {
    return '';
  }
};
// The record a holder writes: process id, start, boot, and the store's own token.
export function lockRecord(pid, token) {
  return `${pid}\n${startOf(pid)}\n${bootId()}\n${token}\n`;
}
const NO_ONE = '0\n\n\n\n';
// The highest lock file of a folder and what it says: { n, pid, start, boot, token }, n 0 when
// there is none. A record that does not read is no one's.
function topLock(dir) {
  let n = 0;
  for (const f of readdirSync(dir)) {
    const m = LOCK_NAME.exec(f);
    if (m && Number(m[1]) > n) n = Number(m[1]);
  }
  const none = { n, pid: 0, start: '', boot: '', token: '' };
  if (n === 0) return none;
  let lines;
  try {
    lines = readFileSync(join(dir, lockName(n)), 'utf8').split('\n');
  } catch {
    return none;
  }
  const pid = Number(lines[0]);
  if (lines.length !== 5 || !Number.isSafeInteger(pid) || pid < 1) return none;
  return { n, pid, start: lines[1], boot: lines[2], token: lines[3] };
}
// Is the process a record names still there? Its id is in use, by a process that started when
// the record says, on this boot of the machine.
function holderLives(rec) {
  if (rec.pid < 1 || !alive(rec.pid)) return false;
  const boot = bootId();
  if (rec.boot !== '' && boot !== '' && rec.boot !== boot) return false;
  const start = startOf(rec.pid);
  return rec.start === '' || start === '' || rec.start === start;
}
// The process that holds a store's folder, or null: { pid }.
export function holder(dir) {
  let rec;
  try {
    rec = topLock(dir);
  } catch {
    return null;
  }
  return holderLives(rec) ? { pid: rec.pid } : null;
}

// A folder for the owner alone. One that is there already and lets others in is refused.
function privateDir(dir) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  if (process.platform === 'win32') return;
  const st = statSync(dir);
  if ((st.mode & 0o077) !== 0 || st.uid !== process.getuid()) throw new Error('qr_store_private');
}
// A rename or a removal is on disk once its folder is. (Windows gives no handle to a folder.)
function syncDir(dir) {
  if (process.platform === 'win32') return;
  const fd = openSync(dir, 'r');
  try {
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
}

export class DiskStore {
  // dir: the folder of this chain. It is made if it is not there.
  constructor({ dir, ...opts } = {}) {
    if (typeof dir !== 'string' || dir.length === 0) throw new Error('qr_store');
    Object.assign(this, policy(opts));
    this.dir = dir;
    this.blocks = join(dir, 'blocks');
    this.stateDir = join(dir, 'state');
    this.top = 0;
    this.chain = null;
    this.key = resolve(dir);
    this.token = null;
    this.staged = false;
    this.lockFile = null;
  }

  // Only the folder's writer changes it.
  #mine() {
    if (this.token === null || writers.get(this.key) !== this.token) throw new Error('qr_store_lock');
  }

  // Take the folder: no other live process holds it. Another store of this process on the
  // same folder is superseded and can write no more. A staged store is inside its parent's
  // folder and under its parent's lock.
  #lock() {
    for (let tries = 0; tries < 64; tries++) {
      const top = topLock(this.dir);
      if (top.pid !== process.pid && holderLives(top)) throw new Error('qr_store_locked');
      // Free, left by a process that is gone, or this process's own: the next file is tried
      // for. It is written whole beside its place first, then linked into place, which fails
      // when another process got there first.
      const token = randomBytes(8).toString('hex');
      // (Not a `.tmp` name: the holder clears those when it opens, and this file is another
      // process's until that process is gone.)
      const tmp = join(this.dir, `lock.${process.pid}.${randomBytes(6).toString('hex')}.new`);
      const fd = openSync(tmp, 'wx', 0o600);
      try {
        writeSync(fd, lockRecord(process.pid, token));
        fsyncSync(fd);
      } finally {
        closeSync(fd);
      }
      let mine = true;
      try {
        linkSync(tmp, join(this.dir, lockName(top.n + 1)));
      } catch (e) {
        if (e.code !== 'EEXIST') throw e;
        mine = false;
      } finally {
        rmSync(tmp, { force: true });
      }
      if (!mine) continue;
      // The holder is the highest file: this one, unless this process took it again since.
      const now = topLock(this.dir);
      if (now.n !== top.n + 1 || now.token !== token) continue;
      this.token = token;
      this.lockFile = join(this.dir, lockName(now.n));
      writers.set(this.key, token);
      // The files below it say nothing any more.
      for (const f of readdirSync(this.dir)) {
        const m = LOCK_NAME.exec(f);
        if (m && Number(m[1]) < now.n) rmSync(join(this.dir, f), { force: true });
        // Nor does what a process that is gone left half made.
        const half = /^lock\.(\d+)\.[0-9a-f]{12}\.new$/.exec(f);
        if (half && Number(half[1]) !== process.pid && !alive(Number(half[1]))) rmSync(join(this.dir, f), { force: true });
      }
      syncDir(this.dir);
      return;
    }
    throw new Error('qr_store_locked');
  }

  // Give the folder up: the store's own lock file then names no one. (It stays, so the next
  // holder's file is one higher.)
  close() {
    if (this.token === null || writers.get(this.key) !== this.token) return;
    if (!this.staged) {
      const top = topLock(this.dir);
      if (top.token === this.token) this.#write(this.lockFile, Buffer.from(NO_ONE));
    }
    writers.delete(this.key);
    this.token = null;
  }

  // A staged chain (stage()) lives in the folder `next` inside this one. It takes this
  // store's place in one step that a stop cannot leave half done: the file `adopt` is written
  // first, and from then on the move is finished by whoever opens the folder next.
  #finishAdopt() {
    const next = join(this.dir, 'next');
    for (const part of ['blocks', 'state']) {
      if (!existsSync(join(next, part))) continue;
      rmSync(join(this.dir, part), { recursive: true, force: true });
      renameSync(join(next, part), join(this.dir, part));
    }
    if (existsSync(join(next, 'pruned'))) renameSync(join(next, 'pruned'), join(this.dir, 'pruned'));
    rmSync(next, { recursive: true, force: true });
    rmSync(join(this.dir, 'adopt'), { force: true });
    syncDir(this.dir);
  }

  stage() {
    if (this.chain === null) throw new Error('qr_store');
    const dir = join(this.dir, 'next');
    this.#mine();
    rmSync(dir, { recursive: true, force: true });
    const next = new DiskStore({ dir, snapshotEvery: this.snapshotEvery, keepRecent: this.keepRecent, sparseEvery: this.sparseEvery });
    next.staged = true;
    next.open(this.chain);
    // The mark is always there, so the move can tell a mark not yet moved from none.
    next.setPrunedTo(0);
    return next;
  }

  adopt(next) {
    if (!(next instanceof DiskStore) || next.dir !== join(this.dir, 'next')) throw new Error('qr_store');
    this.#write(join(this.dir, 'adopt'), seal('adopt', { top: next.top }));
    next.close();
    this.#finishAdopt();
    this.top = next.top;
  }

  unstage() {
    this.#mine();
    rmSync(join(this.dir, 'next'), { recursive: true, force: true });
    writers.delete(resolve(join(this.dir, 'next')));
    syncDir(this.dir);
  }

  // The whole file or nothing: written beside its place, flushed, then moved into place.
  // The file beside it has a name of its own and is the owner's alone from the start.
  #write(path, bytes, syncNow = true) {
    this.#mine();
    const tmp = `${path}.${process.pid}.${randomBytes(6).toString('hex')}.tmp`;
    const fd = openSync(tmp, 'wx', 0o600);
    try {
      writeSync(fd, bytes);
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, path);
    if (syncNow) syncDir(join(path, '..'));
  }

  open(chain) {
    privateDir(this.dir);
    if (this.staged) {
      this.token = randomBytes(8).toString('hex');
      writers.set(this.key, this.token);
    } else {
      this.#lock();
    }
    // A store that does not open holds no folder.
    try {
      this.#opened(chain);
    } catch (e) {
      try {
        this.close();
      } catch {
        // The first fault is the one to report.
      }
      throw e;
    }
  }

  #opened(chain) {
    privateDir(this.blocks);
    privateDir(this.stateDir);
    const file = join(this.dir, 'chain');
    if (existsSync(file)) {
      let held;
      try {
        held = sealed('chain', readFileSync(file));
      } catch {
        throw new Error('qr_store_chain');
      }
      if (!sameChain(held, chain)) throw new Error('qr_store_chain');
    } else {
      this.#write(file, seal('chain', chain));
    }
    this.chain = decodeState(encodeState(chain));
    // A staged chain that was being put in place is put in place; one that was not is gone.
    if (existsSync(join(this.dir, 'adopt'))) this.#finishAdopt();
    else rmSync(join(this.dir, 'next'), { recursive: true, force: true });
    privateDir(this.blocks);
    privateDir(this.stateDir);
    // What a stop left half done goes: a file not yet moved into place, and any block that
    // does not stand on an unbroken run of whole blocks from block 1.
    for (const d of [this.dir, this.blocks, this.stateDir]) for (const f of readdirSync(d)) if (f.endsWith('.tmp')) rmSync(join(d, f), { force: true });
    const have = new Set(readdirSync(this.blocks));
    let top = 0;
    while (have.has(`${name(top + 1)}.head`) && have.has(`${name(top + 1)}.body`)) top += 1;
    this.top = top;
    for (const f of have) if (Number(f.slice(0, 9)) > top) rmSync(join(this.blocks, f), { force: true });
    if (this.prunedTo() > top) this.setPrunedTo(top);
  }

  height() {
    return this.top;
  }

  putBlock(height, head, body) {
    if (height !== this.top + 1) throw new Error('qr_store_height');
    this.#write(join(this.blocks, `${name(height)}.head`), seal('head', head), false);
    // The body goes in last: a block is there once both files are.
    this.#write(join(this.blocks, `${name(height)}.body`), seal('body', body));
    this.top = height;
  }

  putBody(height, body) {
    if (height < 1 || height > this.top) throw new Error('qr_store_height');
    this.#write(join(this.blocks, `${name(height)}.body`), seal('body', body));
  }

  head(height) {
    if (height < 1 || height > this.top) throw new Error('qr_store_height');
    return sealed('head', readFileSync(join(this.blocks, `${name(height)}.head`)));
  }

  body(height) {
    if (height < 1 || height > this.top) throw new Error('qr_store_height');
    return sealed('body', readFileSync(join(this.blocks, `${name(height)}.body`)));
  }

  dropFrom(height) {
    this.#mine();
    const from = this.top;
    for (let h = this.top; h >= height && h >= 1; h--) {
      // The body goes first, so a stop half way leaves no block that looks whole.
      rmSync(join(this.blocks, `${name(h)}.body`), { force: true });
      rmSync(join(this.blocks, `${name(h)}.head`), { force: true });
      this.top = h - 1;
    }
    if (this.top !== from) syncDir(this.blocks);
    if (this.prunedTo() > this.top) this.setPrunedTo(this.top);
  }

  prunedTo() {
    try {
      return sealed('pruned', readFileSync(join(this.dir, 'pruned'))).to;
    } catch {
      // No mark, or one that does not read back: nothing is taken as pruned, and the pruning
      // job looks at every body again.
      return 0;
    }
  }

  setPrunedTo(height) {
    this.#write(join(this.dir, 'pruned'), seal('pruned', { to: height }));
  }

  putState(height, state) {
    this.#write(join(this.stateDir, `${name(height)}.state`), seal('state', state));
  }

  states() {
    return readdirSync(this.stateDir).filter((f) => /^\d{9}\.state$/.test(f)).map((f) => Number(f.slice(0, 9))).sort((a, b) => b - a);
  }

  state(height) {
    let bytes;
    try {
      bytes = readFileSync(join(this.stateDir, `${name(height)}.state`));
    } catch (e) {
      // No such snapshot. Any other fault is the disk's, and is passed on as it is.
      if (e.code !== 'ENOENT') throw e;
      throw new Error('qr_store_state');
    }
    return sealed('state', bytes);
  }

  dropState(height) {
    this.#mine();
    rmSync(join(this.stateDir, `${name(height)}.state`), { force: true });
    syncDir(this.stateDir);
  }
}
