// Quantum-resistant chain: the proof of work (whitepaper sections 2 and 5; docs/qr/QR-DESIGN.md
// section 29). ShearHash-v3, unchanged, over the 128-byte header, for a block and for a share
// alike: a share is a candidate header, and a block is a share whose same hash also meets the
// block target.
//
// ShearHash keys RandomX from header bytes 4 to 99 and 108 to 111. In this header those are the
// parent's hash, the body root and the target: the key is the block's own contents and holds
// no time and no nonce, so one search keeps one key. A share's commitment is under its body
// root, so every share has its own key.
import { randomBytes } from 'node:crypto';
import { shearHash, shearHashBatch, shearHashBatchNow, hashBatchNowBytes, hashBatchBytesFor, hashBatchWorkers, hashBackendKind, hashBackendName, hashKeyBuilds } from '../shear_hash.js';
import { verifySpareBytes } from '../hash_lane.js';
import { QHEADER_LEN } from './block.js';
import { REAL_POW, HASH_ANEW, HASH_AHEAD, HASH_AHEAD_LATER, HASH_AHEAD_DROP, BESIDE } from './ledger.js';

// How many headers' hashes are kept. A share has its own RandomX key, so its hash costs a key
// set-up each time (section 29); the same header is asked for more than once (a share when a
// template is made and again in its block, a header in a sync alone and again with its body,
// a held block when it is held and again when its branch is taken).
export const POW_MEMO = 4096;
const memo = new Map();
const stats = { hashed: 0, reused: 0, covered: 0, waited: 0, ahead: 0, later: 0, dropped: 0 };
// The headers whose kept hash was made ahead of its check (shearHashPowAhead) and has not been
// asked for since. One that is asked for, hashed by itself or no longer kept is not among them.
const unasked = new Set();
const keep = (key, hash) => {
  if (!memo.has(key) && memo.size >= POW_MEMO) {
    const oldest = memo.keys().next().value;
    memo.delete(oldest);
    unasked.delete(oldest);
  }
  memo.set(key, Buffer.from(hash));
  unasked.delete(key);
};

// The proof-of-work hash of a header: 32 bytes. Throws when no digest could be made; it never
// returns a made-up one. The hash of a header is a fixed value: one made before is given
// again, the caller's own copy each time. Only a digest is kept, never a failure.
// (`kept` false: a hash made here is not kept, node.js QNode.unkept. `timed`: a hash made
// here is made as one made anew is, below; a node's checks ask for that, a search does not.)
export function shearHashPow(header, kept = true, timed = false) {
  if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) throw new Error('qr_header_len');
  const key = header.toString('latin1');
  const held = memo.get(key);
  if (held !== undefined) {
    // (Not kept: what is kept is left as it was found, one made ahead and not asked for
    // since still to be dropped with its sync.)
    if (kept) {
      memo.delete(key);
      memo.set(key, held);
      unasked.delete(key);
    }
    stats.reused += 1;
    return Buffer.from(held);
  }
  // For a node's check, made as one made anew is (hashAnew): a header whose key the addon
  // has in place waits the set-up out. The key in place is that of the header hashed last
  // on this thread, whatever became of that hash, and the cost of a check is not to depend
  // on what the node hashed before it. A header's key is its own, so a block's seats and a
  // sync's headers wait for nothing. A search (many nonces under one key) is not a check.
  if (timed) return hashAnew(header, kept, false);
  const hash = hashNow(header);
  if (kept) keep(key, hash);
  return hash;
}
// The hash made now, whatever is kept, and not kept itself.
function hashNow(header) {
  if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) throw new Error('qr_header_len');
  const hash = shearHash(header);
  // A failed hash must never read as a digest: all zeros would meet any target.
  if (!Buffer.isBuffer(hash) || hash.length !== 32 || hash.every((b) => b === 0)) throw new Error('qr_pow_hash');
  stats.hashed += 1;
  return hash;
}
// The hash made anew: at the cost of a header never seen, whatever was hashed or is kept. A
// node asks for it where its check of a header must cost what it costs a node that never
// saw the header: answered sooner, the time would tell that it had (a share it holds on its
// stem). A header never seen costs one key set-up and one hash: a share has its own key
// (above), and the ShearHash addon keeps only the key it used last. So (owner ruling, C-885:
// "size the budget for the stem-route cost so those nodes also get 2x, and skip re-checking
// a share that was already checked privately"; C-893: "while a share is held, its open copy
// is checked anew (no memo shortcut) so holders time the same as non-holders"):
// - the header is hashed, kept or not: after it the key in place is the header's own, as at
//   a node that never saw it, so that the next header of that key (another nonce of the
//   share's search) costs both the same (C-897 item 1: a kept header was not hashed, a
//   header of a key drawn here was in its place, and that key was left in place: the
//   next header of the share's key cost a set-up at a node that held the share and none
//   at one that did not);
// - where the header's key was the one in place, the set-up it did not need is waited
//   out, so that this is not sooner either. The wait is on the node's thread, as the
//   set-up would be: it is the time on that thread that a peer can see.
// How long a set-up takes is timed on every hash made anew that needed one: the wait is the
// middle one of the last COVER_SAMPLES such times on this backend. One slow one (a pause of
// the runtime in the middle of a hash) does not move it, and on a host where a set-up is
// slow the wait is as long as a set-up is there. It is never more than ANEW_WAIT_TIMES
// the quickest of those times, or that many times ANEW_CHECK_MS where that is more, so
// that a run of slow ones does not hold the thread for as long while a quick one is
// among them. (C-894 item 3 had the quickest of the last five and never more than 460
// ms: on a host whose set-up takes longer, a header with its key in place was answered
// sooner than one with a new key.) Before the first hash made anew on a backend two
// headers of keys drawn here are hashed (the covers): the first is the first hash of that
// backend and is not counted, the second is the first time.
// (The miner binary, used where there is no addon, sets its key up for every hash and
// keeps none: there the header is hashed.)
// The clock the hashes and the waits are timed by, in ms, and the addon's count of key
// set-ups. (A test holds them.)
export const powClock = { now: () => Number(process.hrtime.bigint()) / 1e6 };
export const powProbe = { builds: () => hashKeyBuilds() };
// A set-up is taken for the header's own when the addon's count of set-ups rose while it
// was hashed and the hash took more than this part of the wait. The count alone is not
// enough: it is the whole process's, and a key set up elsewhere in that time (a miner's,
// ahead of time, on its own thread) would let a header with its key in place go without
// its wait and put its short time among the set-ups timed (C-898 item 1). A set-up that
// was quicker than that is taken for none, on the safe side: it is waited out as well,
// and not timed. So that the wait still follows a host that grows quicker, a header of a
// key drawn here (a cover: a set-up for certain, and no one else's) is hashed and timed
// once every COVER_EVERY_MS, before the header that comes then.
export const KEY_IN_PLACE = 0.6;
export const COVER_EVERY_MS = 60_000;
// The least part of a set-up's cost (ANEW_CHECK_MS, or the wait where that is shorter) a hash
// takes when its key was set up for it on a host grown quicker (hashTimed); a hash with its
// key in place takes far less.
export const QUICK_SET_UP = 0.25;
// How many set-ups' times are kept; what a share's check is taken to cost (peer.js
// shareCheckMs, which a test holds equal); and how many times that, or the quickest
// set-up timed, the wait may be at the most.
export const COVER_SAMPLES = 5;
export const ANEW_CHECK_MS = 230;
export const ANEW_WAIT_TIMES = 2;
// What the last set-ups took, in ms, and the backend they were made on.
const setUps = { backend: null, ms: [], at: 0, quick: 0 };
const timed = (took) => {
  setUps.ms.push(took);
  if (setUps.ms.length > COVER_SAMPLES) setUps.ms.shift();
};
function cover() {
  const from = powClock.now();
  shearHash(randomBytes(QHEADER_LEN));
  stats.covered += 1;
  return powClock.now() - from;
}
// (`kept` false: the hash is not kept either, node.js verifyAnew.)
function hashAnew(header, kept = true, periodic = true) {
  if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) throw new Error('qr_header_len');
  if (hashBackendKind() !== 'native') return hashNow(header);
  // While this program does work for a sync beside its one thread (hashes on the addon's
  // threads, shearHashPowLater; a verifier process that checks proofs ahead, BESIDE), a set-up
  // takes longer than one made alone, and the wait of a header with its key in place, which
  // is as long as set-ups made alone were, would be the shorter: the time would tell that the
  // key was in place (PA rounds 2 and 3). So a header of a key drawn here is hashed first: the
  // header then needs its set-up at every node, made under the same load, and none waits.
  // Nothing of it is timed. It costs one more set-up and hash for as long as that work runs.
  if (powLater.flying > 0 || BESIDE.size > 0) {
    cover();
    const hash = hashNow(header);
    if (kept) keep(header.toString('latin1'), hash);
    return hash;
  }
  return hashTimed(header, kept, periodic);
}
function hashTimed(header, kept = true, periodic = true) {
  const backend = hashBackendName();
  const now = powClock.now();
  // (`periodic` false, the node's plain checks: the cover that is timed once a minute is
  // not made here. It belongs to the hashes made anew, which every node makes for what
  // its peers send; made in the judging of a block as well, it would fall there at one
  // node and not at another, by what each was sent in the minute before.)
  if (setUps.backend !== backend) {
    setUps.backend = backend;
    setUps.ms = [];
    setUps.at = now;
    setUps.quick = 0;
    cover();
    timed(cover());
  } else if (periodic && now - setUps.at >= COVER_EVERY_MS) {
    setUps.at = now;
    timed(cover());
  }
  const sorted = [...setUps.ms].sort((a, b) => a - b);
  const setUp = Math.min(sorted[Math.floor((sorted.length - 1) / 2)], ANEW_WAIT_TIMES * Math.max(ANEW_CHECK_MS, sorted[0]));
  const builds = powProbe.builds();
  const from = powClock.now();
  const hash = hashNow(header);
  const took = powClock.now() - from;
  const made = powProbe.builds() !== builds;
  if (made && took >= KEY_IN_PLACE * setUp) {
    setUps.quick = 0;
    timed(took);
  } else {
    stats.waited += 1;
    while (powClock.now() - from < setUp);
    // A set-up that was made here, and was quicker than the wait takes one to be: the times
    // were taken when the host was slower. After as many of these in a row as times are
    // kept, the next hash takes them anew (its two covers), so a wait learnt under a
    // moment's load does not stay for a whole sync of headers. It is told from a header
    // whose key was in place by its time, not by the count of set-ups, which rises as well
    // when a miner beside the node sets a key up: a hash alone takes a small part of what
    // a set-up is taken to cost (under QUICK_SET_UP of ANEW_CHECK_MS, or of the wait where
    // that is shorter), however long the wait has grown. They are counted since the last
    // set-up timed, with nothing in between setting the count back.
    if (made && took >= QUICK_SET_UP * Math.min(setUp, ANEW_CHECK_MS) && ++setUps.quick >= COVER_SAMPLES) setUps.backend = null;
  }
  if (kept) keep(header.toString('latin1'), hash);
  return hash;
}
Object.defineProperty(shearHashPow, HASH_ANEW, { value: hashAnew });

// Several headers' hashes made at once, on the addon's own threads, and kept: the hash of
// each is then given by shearHashPow at no cost (C-1117 item 9; section 29). A share has its
// own RandomX key, so each costs a key set-up and they are independent: the addon's threads
// each hold a RandomX cache of their own, apart from the one the hashes above use, so the
// key in place there is not moved. The call does not return until they are made, as one
// hash does not: nothing else of this process runs in between.
// What is kept is a digest the same ShearHash made, and only a whole one (never all zeros,
// which would meet any target). Where the addon has no such way, where it fails, or where
// the memory is not there, nothing is made and 0 is returned: each header is then hashed by
// itself when it is asked for. Returns how many were made.
// The threads' caches are held once they are made (the addon says how much): only where
// that much and AHEAD_SPARE_BYTES more is free, read when they are first wanted and again
// each time while they are not held. SHEAR_HASH_AHEAD=off turns the way off.
export const AHEAD_SPARE_BYTES = 512 * 1024 * 1024;
export const powAhead = { held: false, spare: () => verifySpareBytes(), env: () => process.env };
function aheadMay() {
  const asked = String(powAhead.env()?.SHEAR_HASH_AHEAD || '').trim().toLowerCase();
  if (asked === 'off' || asked === '0') return false;
  if (powAhead.held) return true;
  // (The same threads' caches as shearHashPowLater's: where it has filled them all, they are held.)
  const workers = powLater.workers();
  if (workers !== null && powLater.held >= workers) return true;
  const cost = hashBatchNowBytes();
  return cost !== null && powAhead.spare() >= cost + AHEAD_SPARE_BYTES;
}
export function shearHashPowAhead(headers) {
  if (!Array.isArray(headers)) return 0;
  const need = new Map();
  for (const header of headers) {
    if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) continue;
    const key = header.toString('latin1');
    if (!memo.has(key)) need.set(key, header);
  }
  if (need.size < 2 || !aheadMay()) return 0;
  let digests;
  try {
    digests = shearHashBatchNow([...need.values()]);
  } catch {
    return 0;
  }
  if (digests === null) return 0;
  powAhead.held = true;
  // (The same threads' caches as shearHashPowLater's: those this batch filled are held.)
  powLater.held = Math.max(powLater.held, Math.min(need.size, powLater.workers() ?? 0));
  let made = 0;
  [...need.keys()].forEach((key, i) => {
    const hash = digests[i];
    if (!Buffer.isBuffer(hash) || hash.length !== 32 || hash.every((b) => b === 0)) return;
    keep(key, hash);
    unasked.add(key);
    made += 1;
  });
  stats.hashed += made;
  stats.ahead += made;
  return made;
}
Object.defineProperty(shearHashPow, HASH_AHEAD, { value: shearHashPowAhead });
// The same hashes made off the caller's thread: the promise resolves when they are made and
// kept (to how many), and the caller's thread runs meanwhile. For a node that syncs: the hashes
// of a run of headers, and of the seats of the blocks that wait, are made here before their
// checks, which then read them at no cost: headers are hashed off the node's thread, in
// batches, so the node keeps serving its wallets and peers while it checks.
// threads: the most of the addon's threads to use at once, so that the machine keeps a core for
// the caller and for what else it runs: the headers are handed over that many at a time, and
// the addon uses no more threads than a batch has headers. The same rules as above: only a
// whole digest is kept, what is made is marked as never asked for (shearHashPowDrop lets go of
// it), and where the addon has no such way, where it fails or where the memory is not there,
// nothing is made. With memory for fewer threads than were asked for, fewer are used
// (laterThreads).
// The promise never rejects. It has stop(): no more batches are begun.
// flying: how many batches are on the addon's threads now (hashAnew reads it).
export const powLater = {
  held: 0,
  flying: 0,
  bytes: (threads) => hashBatchBytesFor(threads),
  workers: () => hashBatchWorkers(),
  batch: (headers) => shearHashBatch(headers),
};
// How many threads the hashes are made on: as many as were asked for, no more than the addon
// has (a batch of more headers than it has threads is no quicker, and its headers wait in it
// where they cannot be stopped), and no more than there is memory for: each thread that has
// not hashed yet needs its cache, with AHEAD_SPARE_BYTES left free. 0: none, the way is off.
function laterThreads(threads) {
  const asked = String(powAhead.env()?.SHEAR_HASH_AHEAD || '').trim().toLowerCase();
  if (asked === 'off' || asked === '0') return 0;
  const workers = powLater.workers();
  if (workers === null) return 0;
  let n = Math.min(threads, workers);
  if (n <= powLater.held) return n;
  const spare = powAhead.spare();
  for (; n > powLater.held; n--) {
    const cost = powLater.bytes(n);
    const held = powLater.held > 0 ? powLater.bytes(powLater.held) : 0;
    if (cost !== null && held !== null && spare >= cost - held + AHEAD_SPARE_BYTES) return n;
  }
  return powLater.held;
}
export function shearHashPowLater(headers, threads = 1) {
  let stopped = false;
  const made = (async () => {
    if (!Array.isArray(headers) || !Number.isSafeInteger(threads) || threads < 1) return 0;
    const need = new Map();
    for (const header of headers) {
      if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) continue;
      const key = header.toString('latin1');
      if (!memo.has(key)) need.set(key, header);
    }
    const width = need.size === 0 ? 0 : laterThreads(threads);
    if (width === 0) return 0;
    const list = [...need];
    let count = 0;
    for (let i = 0; i < list.length && !stopped; i += width) {
      const part = list.slice(i, i + width);
      let digests;
      try {
        powLater.flying += 1;
        digests = await powLater.batch(part.map(([, header]) => header));
      } catch {
        return count;
      } finally {
        powLater.flying -= 1;
      }
      if (!Array.isArray(digests) || digests.length !== part.length) return count;
      powLater.held = Math.max(powLater.held, part.length);
      part.forEach(([key], k) => {
        const hash = digests[k];
        // (One the caller's thread hashed meanwhile is its own: asked for, and kept as that.)
        if (!Buffer.isBuffer(hash) || hash.length !== 32 || hash.every((b) => b === 0) || memo.has(key)) return;
        keep(key, hash);
        unasked.add(key);
        count += 1;
      });
      stats.hashed += part.length;
      stats.later += part.length;
    }
    return count;
  })().catch(() => 0);
  made.stop = () => {
    stopped = true;
  };
  return made;
}
Object.defineProperty(shearHashPow, HASH_AHEAD_LATER, { value: shearHashPowLater });
// What was made ahead for these headers and never asked for is kept no longer
// (HASH_AHEAD_DROP, ledger.js). A list of seats that is refused part way has seats after the
// refused one whose hashes were made with its round. Hashed one at a time they would not have
// been hashed at all; kept, they would be given at no cost when the same seats come again, and
// a peer could tell by the time that this node had seen them. A hash that was asked for, or
// made by itself, stays: the node would hold it either way. Returns how many it dropped.
export function shearHashPowDrop(headers) {
  if (!Array.isArray(headers)) return 0;
  let dropped = 0;
  for (const header of headers) {
    if (!Buffer.isBuffer(header) || header.length !== QHEADER_LEN) continue;
    const key = header.toString('latin1');
    if (!unasked.delete(key)) continue;
    memo.delete(key);
    dropped += 1;
  }
  stats.dropped += dropped;
  return dropped;
}
Object.defineProperty(shearHashPow, HASH_AHEAD_DROP, { value: shearHashPowDrop });
// How many hashes were made, how many were given again, how many covers were hashed (to
// time a set-up on a backend), how many set-ups were waited out, how many of the hashes were
// made several at once, how many of those were dropped unasked, how many hashes are kept.
export function powStats() {
  return { ...stats, kept: memo.size };
}
// The mark a share DAG asks for on every network but the developer network's (ledger.js).
Object.defineProperty(shearHashPow, REAL_POW, { value: true });
