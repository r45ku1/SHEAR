// The shares a pool holds at its stop, kept from one run to the next. A share that is in the open
// and in no block yet is in the share pool of the pool's node, which is in memory alone: a pool
// that started again had none of them, and the next block it put together left them out. And a
// share no node could be sent at the stop (the pool's node above was away) was in no other place
// at all. Both are written here as the pool closes (once before it tells its node of them and
// once after, so a stop that is cut short has kept them all the same) and taken up as it starts
// (shear_boot.js).
// Shares are public once they are in the open: each is then told to every node. The file is the
// pool's owner's alone all the same, as its other files are; it names no worker (a share's
// coinbase holds a commitment made afresh for it, which the chain shows too once the share is in
// a block).
// A file that is no list of shares is removed as it is found, so it stops one start and no
// more; one that cannot be opened is set aside (`.unread`), for its shares may be whole. A
// file that reads stays until every share of it was taken up (dropKeptShares): a pool that is
// killed while it takes them up has them all at its next start, and a share taken up twice is
// known to every node that has it. A share that is stale by then is refused as any stale share is.
import { closeSync, constants, fsyncSync, lstatSync, openSync, readFileSync, renameSync, rmSync, writeSync } from 'node:fs';
import { join } from 'node:path';
import { wireDecode, wireEncode } from '../../crypto/qr/wire.js';

export const KEPT_SHARES_FILE = 'pool-kept-shares.bin';
const FORM = 'shearPoolKeptShares1';
// No more than a node's share pool holds, and a start reads no more bytes than these.
export const KEPT_SHARES_MAX = 16_384;
const KEPT_BYTES_MAX = 256 * 1024 * 1024;

// A share as it goes on the wire between nodes (crypto/qr/peer.js bare): its three parts, and
// records without the keys that hold nothing.
function plain(v) {
  if (Array.isArray(v)) return v.map(plain);
  if (v === null || typeof v !== 'object' || Buffer.isBuffer(v)) return v;
  return Object.fromEntries(Object.entries(v).filter(([, x]) => x !== undefined).map(([k, x]) => [k, plain(x)]));
}
const bare = ({ header, coinbase, template }) => plain({ header, coinbase, template });

// The file: the form's name and a line end, then each share by itself, as a node writes a share
// on the wire (crypto/qr/wire.js), after the four bytes of its length. (Each by itself: the wire
// form takes values only so deep, and a list of shares is deeper than a share.)
const HEAD = Buffer.from(`${FORM}\n`, 'latin1');

// Write the shares (each { header, coinbase, template }) to the folder, whole or not at all.
// Returns how many were written. Throws what the file system throws.
export function keepShares(dir, shares) {
  const parts = [HEAD];
  let count = 0;
  // (The first of the list: a stop puts first what no node was sent.)
  for (const share of shares.slice(0, KEPT_SHARES_MAX)) {
    let bytes;
    try {
      bytes = wireEncode(bare(share));
    } catch {
      // (What is no share as the wire carries one is left out; the rest is kept.)
      continue;
    }
    const size = Buffer.alloc(4);
    size.writeUInt32BE(bytes.length, 0);
    parts.push(size, bytes);
    count += 1;
  }
  const bytes = Buffer.concat(parts);
  const file = join(dir, KEPT_SHARES_FILE);
  const part = `${file}.part`;
  const fd = openSync(part, constants.O_WRONLY | constants.O_CREAT | constants.O_TRUNC | (constants.O_NOFOLLOW ?? 0), 0o600);
  try {
    let at = 0;
    while (at < bytes.length) at += writeSync(fd, bytes, at, bytes.length - at);
    fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
  renameSync(part, file);
  // (The folder's entry too, where the system lets a folder be opened: a power cut after this
  // finds the file.)
  try {
    const d = openSync(dir, constants.O_RDONLY);
    try {
      fsyncSync(d);
    } finally {
      closeSync(d);
    }
  } catch {
    // (Not on every system.)
  }
  return count;
}

// What a kept file that could not be opened is renamed to: `pool-kept-shares.bin.unread`.
export const KEPT_UNREAD = '.unread';

// Remove what was kept, and a part of a file a stop did not finish. (A file set aside is left.)
export function dropKeptShares(dir) {
  const file = join(dir, KEPT_SHARES_FILE);
  try {
    rmSync(file, { force: true });
    rmSync(`${file}.part`, { force: true });
  } catch {
    // (A file that cannot be removed is read again at the next start: its shares are known or stale by then.)
  }
}

function sharesOf(bytes) {
  if (bytes.length > KEPT_BYTES_MAX || bytes.length < HEAD.length || !bytes.subarray(0, HEAD.length).equals(HEAD)) return null;
  const shares = [];
  try {
    for (let at = HEAD.length; at < bytes.length;) {
      if (at + 4 > bytes.length || shares.length >= KEPT_SHARES_MAX) return null;
      const size = bytes.readUInt32BE(at);
      at += 4;
      if (at + size > bytes.length) return null;
      const share = wireDecode(Buffer.from(bytes.subarray(at, at + size)));
      at += size;
      if (!share || typeof share !== 'object' || !Buffer.isBuffer(share.header) || !share.coinbase) return null;
      shares.push(share);
    }
  } catch {
    return null;
  }
  return shares;
}

// Read what was kept: { shares, fault }. A file that reads stays where it is (dropKeptShares
// when its shares are taken up); one that is no list of shares is removed here, and one that
// cannot be opened is set aside.
// A file set aside at a start before (`.unread`) is read too, once it can be: its shares are
// put into the kept file with the others, and it goes. So the owner only puts its rights
// right; he moves no file, and no stop writes over it meanwhile.
// fault: null, or why nothing was read of a kept file that was there ('unread', 'form').
// read: how a file's bytes are read, for a test of a read that fails.
export function readKeptShares(dir, { read = readFileSync } = {}) {
  const now = readKept(dir, read);
  const aside = `${join(dir, KEPT_SHARES_FILE)}${KEPT_UNREAD}`;
  // (Set aside in this very call: it is not opened again now.)
  if (now.fault === 'unread') return now;
  // aside: what became of it, where there was one: 'taken' (its shares are in the kept file now,
  // and it is gone), 'left' (it is still there: it cannot be opened, or could not be removed, or
  // the kept file could not be written; in the last case its shares are taken up all the same),
  // 'removed' (it held no share, or was no list of shares).
  let more = null;
  try {
    const is = lstatSync(aside);
    if (is.isFile() && is.size <= KEPT_BYTES_MAX) more = sharesOf(read(aside));
  } catch (err) {
    // (Not there; or still not the pool's to read: it is left.)
    return err?.code === 'ENOENT' ? now : { ...now, aside: 'left' };
  }
  if (more === null || more.length === 0) {
    try {
      rmSync(aside, { force: true });
    } catch {
      // (It is looked at again at the next start.)
      return { ...now, aside: 'left' };
    }
    return { ...now, aside: 'removed' };
  }
  const seen = new Set(now.shares.map((s) => Buffer.from(s.header).toString('hex')));
  const all = [...now.shares, ...more.filter((s) => !seen.has(Buffer.from(s.header).toString('hex')))];
  try {
    // (Into the kept file first, then the file set aside goes: a pool killed in between reads
    // them again.)
    keepShares(dir, all);
    rmSync(aside, { force: true });
  } catch {
    // (It stays set aside, and is read again at the next start; its shares are taken up now.)
    return { shares: all, fault: now.fault, aside: 'left' };
  }
  return { shares: all, fault: now.fault, aside: 'taken' };
}

function readKept(dir, read) {
  const file = join(dir, KEPT_SHARES_FILE);
  try {
    rmSync(`${file}.part`, { force: true });
  } catch {
    // (It is written over by the next stop.)
  }
  let bytes;
  try {
    // (No more is read than a kept file may hold: the size is looked at first.)
    // (And only a plain file is read: a link is not followed, and a pipe in the file's place
    // would hold the start for ever.)
    const is = lstatSync(file);
    if (!is.isFile() || is.size > KEPT_BYTES_MAX) {
      dropKeptShares(dir);
      return { shares: [], fault: 'form' };
    }
    bytes = read(file);
  } catch (err) {
    if (err?.code === 'ENOENT') return { shares: [], fault: null };
    // (Not the pool's to read, or a fault of the disk: its shares may be whole. It is set aside
    // under a name of its own, where the next stop does not write over it.)
    try {
      renameSync(file, `${file}${KEPT_UNREAD}`);
    } catch {
      // (It stays where it is; the next stop writes over it.)
    }
    return { shares: [], fault: 'unread' };
  }
  const shares = sharesOf(bytes);
  if (shares === null) {
    dropKeptShares(dir);
    return { shares: [], fault: 'form' };
  }
  return { shares, fault: null };
}
