// The peers a node knows of (its address book), so that it finds the network again with no
// seed: every address it has dialled with success, and the addresses its peers told it of.
// Nothing here is consensus, and nothing here is trusted: an address is only a place to dial,
// and whatever answers there is judged as any peer is (peer.js).
//
// Two kinds of entry. `tried`: this node dialled it and was greeted by a node of its own chain.
// The rest are only heard of. A node passes on tried addresses and no others (give), so what
// it tells its peers is what it has seen for itself, never what it was told.
//
// What keeps one party from filling the book, and so from choosing a node's peers:
//   - one address group (an IPv4 /24; an IPv6 /32, since one site is commonly given a /48 and
//     with it 65,536 /64s) holds at most BOOK.perGroup entries, and addresses only heard of
//     do not keep out one of their group that the node dialled itself;
//   - what one source (the group of the peer that told of them) has put in is at most
//     BOOK.perSource entries, whether they answered since or not;
//   - the dials picked from the book go to different groups (pick), tried addresses first;
//   - an answer holds few addresses, of different groups (give), and for a day it is the
//     same draw for every asker: asking again, on a new connection or from another address,
//     reads no more of the book. On a public network only addresses on the network's own
//     port are told (`tellPort`), so a port cannot be made a mark that tells one node from
//     another; and only on that port is an address taken from a peer that tells of another
//     (heard), so no peer has this node dial a port of its choosing;
//   - an address that is not a public one is never taken, but on a developer chain of one
//     machine (`local`), where every node is a port of the loopback address.
import { isIP } from 'node:net';
import { createHash, randomBytes } from 'node:crypto';

import { peerNetGroup, peerAddrBytes, peerAddrText } from './peer.js';

export const BOOK = Object.freeze({
  max: 1024,
  perGroup: 8,
  // Of one site (an IPv6 /48) inside its group: so one customer of a provider does not hold
  // the provider's whole group.
  perSite: 2,
  perSource: 64,
  // An answer to a peer that asks: at most so many, and so many of one group.
  giveMost: 24,
  givePerGroup: 2,
  // What is told is one draw from the book for this long, for every asker.
  giveMs: 24 * 3600_000,
  // A dial that failed is not made again for this long, doubled with each failure after the
  // first, up to the longest wait. (This node's own pace: it keeps no one out.)
  retryMs: 60_000,
  retryMaxMs: 6 * 3600_000,
  // An address that was heard of and never answered is forgotten after so many dials; one that
  // did answer once is kept until it has failed so many times and for so long, and is told to
  // peers only for so long after it last answered (give).
  newFails: 3,
  triedFails: 12,
  triedKeepMs: 30 * 24 * 3600_000,
  fileVersion: 1,
  fileMost: 1024 * 1024,
});

const v4 = (host) => host.split('.').map(Number);
// An address as it is kept: an IPv4 address that came over IPv6 is that IPv4 address; no zone;
// an IPv6 address in the one long form the wire gives (peerAddrText), however it was written.
export function plainHost(host) {
  const a = String(host ?? '').trim().toLowerCase().replace(/%.*$/, '').replace(/^\[(.*)\]$/, '$1');
  if (a.startsWith('::ffff:') && isIP(a.slice(7)) === 4) return a.slice(7);
  if (isIP(a) !== 6) return a;
  const bytes = peerAddrBytes(a);
  return bytes === null ? a : peerAddrText(bytes);
}
// The group an address counts in, in the book: an IPv4 /24, an IPv6 /32.
function bookGroup(host) {
  const a = plainHost(host);
  return isIP(a) === 6 ? `${a.split(':').slice(0, 2).join(':')}::/32` : peerNetGroup(a);
}

// Is this an address of the public internet? (Not this machine, not a private network, not a
// range kept for papers and tests.)
export function publicAddress(host) {
  const a = plainHost(host);
  const kind = isIP(a);
  if (kind === 4) {
    const [p, q, r] = v4(a);
    if (p === 0 || p === 10 || p === 127 || p >= 224) return false;
    if (p === 100 && q >= 64 && q <= 127) return false;
    if (p === 169 && q === 254) return false;
    if (p === 172 && q >= 16 && q <= 31) return false;
    if (p === 192 && q === 168) return false;
    if (p === 192 && q === 0 && (r === 0 || r === 2)) return false;
    if (p === 198 && (q === 18 || q === 19)) return false;
    if (p === 198 && q === 51 && r === 100) return false;
    if (p === 203 && q === 0 && r === 113) return false;
    return true;
  }
  if (kind === 6) {
    // Global unicast only (2000::/3), and not the range kept for papers (2001:db8::/32).
    const first = parseInt(a.split(':')[0] || '0', 16);
    if (!(first >= 0x2000 && first <= 0x3fff)) return false;
    return !/^2001:0?db8:/.test(a);
  }
  return false;
}

const keyOf = (host, port) => `${host}:${port}`;
const portOk = (port) => Number.isInteger(port) && port >= 1 && port <= 65535;

export class PeerBook {
  // now(): wall clock, ms. random(): a number in [0, 1). local: a developer chain of one
  // machine (any IP address is taken, and each address with its port is a group of its own).
  // own(host, port): is this address this node's own?
  // tellPort: the network's own port (null: none): on a public network only addresses on it
  // are told to peers.
  constructor({ now = () => Date.now(), random = Math.random, local = false, own = () => false, tellPort = null, limits = {} } = {}) {
    if (Object.keys(limits).some((k) => !Object.hasOwn(BOOK, k) || typeof limits[k] !== 'number')) throw new Error('qr_peer_book');
    this.now = now;
    this.random = random;
    this.local = local === true;
    this.own = own;
    this.tellPort = tellPort;
    this.limits = { ...BOOK, ...limits };
    // (The draw of what is told: when it was made, and its salt.)
    this.draw = null;
    // key -> { host, port, tried, lastOk, lastTry, fails, source }
    this.entries = new Map();
    this.dirty = false;
  }

  get size() {
    return this.entries.size;
  }

  group(host, port) {
    return this.local ? keyOf(plainHost(host), port) : bookGroup(host);
  }

  // May this address be in the book at all?
  takes(host, port) {
    if (typeof host !== 'string' || !portOk(port)) return false;
    const a = plainHost(host);
    if (isIP(a) === 0) return false;
    if (!this.local && !publicAddress(a)) return false;
    return !this.own(a, port);
  }

  // The entry of this address on any port ({ k, e }), or null.
  #atHost(a) {
    for (const [k, e] of this.entries) if (e.host === a) return { k, e };
    return null;
  }

  // The site of an IPv6 address (its /48); null for any other.
  #site(a) {
    return !this.local && isIP(a) === 6 ? a.split(':').slice(0, 3).join(':') : null;
  }

  #siteFull(a) {
    const site = this.#site(a);
    if (site === null) return false;
    let n = 0;
    for (const e of this.entries.values()) if (this.#site(e.host) === site) n += 1;
    return n >= this.limits.perSite;
  }

  #inGroup(group) {
    let n = 0;
    for (const e of this.entries.values()) if (this.group(e.host, e.port) === group) n += 1;
    return n;
  }

  // Room for one more: a full book lets go of an address that was only heard of (the one that
  // failed most; among equals, any). A book of tried addresses alone takes no more.
  #room() {
    if (this.entries.size < this.limits.max) return true;
    let worst = null;
    for (const [key, e] of this.entries) {
      if (e.tried) continue;
      if (worst === null || e.fails > worst.e.fails || (e.fails === worst.e.fails && this.random() < 0.5)) worst = { key, e };
    }
    if (worst === null) return false;
    this.entries.delete(worst.key);
    return true;
  }

  // A peer told of this address (from: the address of that peer; an address a peer names as
  // its own comes from itself). true: it is new to the book and was taken.
  heard(host, port, from) {
    if (!this.takes(host, port)) return false;
    const a = plainHost(host);
    const key = keyOf(a, port);
    if (this.entries.has(key)) return false;
    // (An address a peer names as its own is no one's telling: it is under no source's bound.)
    const self = typeof from === 'string' && plainHost(from) === a;
    // (What an honest node tells of is on the network's port, give: nothing else is taken
    // from another's telling.)
    if (!self && !this.local && this.tellPort !== null && port !== this.tellPort) return false;
    // On a public network an address has one entry, whatever ports it is said to have. The
    // node at the address, naming itself, is heard all the same: in the place of an entry
    // that was only told of, or, on the network's own port, beside one on another port until
    // this node has seen it there (good).
    const other = this.local ? null : this.#atHost(a);
    let drop = null;
    if (other !== null) {
      if (!self) return false;
      if (!other.e.tried && !other.e.self) drop = other.k;
      else if (!(port === this.tellPort && other.e.port !== this.tellPort)) return false;
    } else if (this.#siteFull(a)) {
      // (A site that is full: likewise, in the place of one of it that was only told of.)
      if (!self) return false;
      for (const [k, x] of this.entries) if (!x.tried && !x.self && this.#site(x.host) === this.#site(a)) drop = k;
      if (drop === null) return false;
    }
    const source = self ? null : bookGroup(from);
    if (!self) {
      let fromSource = 0;
      for (const e of this.entries.values()) if (e.source === source) fromSource += 1;
      if (fromSource >= this.limits.perSource) return false;
    }
    if (drop !== null) this.entries.delete(drop);
    const group = this.group(a, port);
    if (this.#inGroup(group) >= this.limits.perGroup) {
      // A full group: a node that names itself takes the place of an address that was only
      // told of by another (the one that failed most); one more that is only told of does not.
      if (!self) return false;
      let worst = null;
      for (const [k, x] of this.entries) if (!x.tried && !x.self && this.group(x.host, x.port) === group && (worst === null || x.fails > worst.x.fails)) worst = { k, x };
      if (worst === null) return false;
      this.entries.delete(worst.k);
    } else if (!this.#room()) return false;
    this.entries.set(key, { host: a, port, tried: false, lastOk: 0, lastTry: 0, fails: 0, source, self });
    this.dirty = true;
    return true;
  }

  // This node dialled the address and was greeted by a node of its chain.
  good(host, port) {
    if (!this.takes(host, port)) return false;
    const a = plainHost(host);
    const key = keyOf(a, port);
    let e = this.entries.get(key);
    if (e === undefined) {
      // An address has one entry on a public network: the one on the network's own port, or
      // else the one this node saw first for itself.
      const other = this.local ? null : this.#atHost(a);
      if (other !== null) {
        if (other.e.tried && !(port === this.tellPort && other.e.port !== this.tellPort)) return false;
        this.entries.delete(other.k);
      }
      if (this.#siteFull(a)) {
        let let_go = null;
        for (const [k, x] of this.entries) if (!x.tried && this.#site(x.host) === this.#site(a)) let_go = k;
        if (let_go === null) return false;
        this.entries.delete(let_go);
      }
      // A group that is full lets go of an address that was only heard of, for one this node
      // saw for itself; a group of addresses it saw takes no more.
      const group = this.group(a, port);
      if (this.#inGroup(group) >= this.limits.perGroup) {
        let worst = null;
        for (const [k, x] of this.entries) if (!x.tried && this.group(x.host, x.port) === group && (worst === null || x.fails > worst.x.fails)) worst = { k, x };
        if (worst === null) return false;
        this.entries.delete(worst.k);
      } else if (!this.#room()) return false;
      e = { host: a, port, tried: false, lastOk: 0, lastTry: 0, fails: 0, source: null, self: false };
      this.entries.set(key, e);
    }
    e.tried = true;
    // (Seen on the network's own port: an entry of the address on another port is let go.)
    if (!this.local && port === this.tellPort) for (const [k, x] of this.entries) if (x.host === a && k !== key) this.entries.delete(k);
    e.lastOk = this.now();
    e.lastTry = e.lastOk;
    e.fails = 0;
    e.missed = false;
    this.dirty = true;
    return true;
  }

  // A peer this node dialled is still up at the address: it answered now. (Written down no
  // more than once an hour.)
  seen(host, port) {
    const e = this.entries.get(keyOf(plainHost(host), port));
    if (e === undefined || !e.tried) return;
    const now = this.now();
    if (now - e.lastOk >= 3600_000) this.dirty = true;
    e.lastOk = Math.max(e.lastOk, now);
    e.fails = 0;
    e.missed = false;
  }

  // The address is not kept (it turned out to be this node's own, or an operator's named peer).
  forget(host, port) {
    if (this.entries.delete(keyOf(plainHost(host), port))) this.dirty = true;
  }

  // A dial of the address failed.
  failed(host, port) {
    const key = keyOf(plainHost(host), port);
    const e = this.entries.get(key);
    if (e === undefined) return;
    e.fails += 1;
    e.missed = false;
    e.lastTry = this.now();
    const { newFails, triedFails, triedKeepMs } = this.limits;
    if ((!e.tried && e.fails >= newFails) || (e.tried && e.fails >= triedFails && e.lastTry - e.lastOk >= triedKeepMs)) this.entries.delete(key);
    this.dirty = true;
  }

  // A dial of the address came to nothing while the node could not tell its own line from
  // the address (it had no peer of its own dialling beyond this machine). Nothing is counted
  // against the address: it is only not dialled again for the shortest wait, so that the
  // dials go round the whole book and not to the same few. (In memory: not saved.)
  missed(host, port) {
    const e = this.entries.get(keyOf(plainHost(host), port));
    if (e === undefined) return;
    e.missed = true;
    e.lastTry = this.now();
  }

  // May the address be dialled now (its wait after a failure is over)?
  #due(e) {
    if (e.fails === 0 && e.missed !== true) return true;
    // (After a miss the shortest wait, whatever the address failed before: its own wait was over
    // when it was dialled.)
    const wait = e.missed === true ? this.limits.retryMs : Math.min(this.limits.retryMaxMs, this.limits.retryMs * 2 ** Math.min(30, e.fails - 1));
    // (A clock that was set back: the wait is not made longer by it.)
    const since = this.now() - e.lastTry;
    return since < 0 || since >= wait;
  }

  #shuffled(list) {
    const out = [...list];
    for (let i = out.length - 1; i > 0; i--) {
      const j = Math.floor(this.random() * (i + 1));
      [out[i], out[j]] = [out[j], out[i]];
    }
    return out;
  }

  // Up to n addresses to dial: tried ones first, each of a group no other pick and no peer
  // that is up has. skip: keys ('host:port') not to pick. groups: the groups of the peers this
  // node has dialled and that are up.
  pick(n, { skip = new Set(), groups = new Set() } = {}) {
    const out = [];
    const used = new Set(groups);
    const all = [...this.entries.values()].filter((e) => !skip.has(keyOf(e.host, e.port)) && this.#due(e));
    for (const e of [...this.#shuffled(all.filter((x) => x.tried)), ...this.#shuffled(all.filter((x) => !x.tried))]) {
      if (out.length >= n) break;
      const g = this.group(e.host, e.port);
      if (used.has(g)) continue;
      used.add(g);
      out.push({ host: e.host, port: e.port });
    }
    return out;
  }

  // One address that was heard of and never dialled with success, to be looked at (probed):
  // the one not dialled for longest. null: none is due.
  probeNext({ skip = new Set() } = {}) {
    let best = null;
    for (const e of this.entries.values()) {
      if (e.tried || skip.has(keyOf(e.host, e.port)) || !this.#due(e)) continue;
      if (best === null || e.lastTry < best.lastTry) best = e;
    }
    return best === null ? null : { host: best.host, port: best.port };
  }

  // What a peer that asks is told: tried addresses, few of one group, in an order drawn once
  // for `giveMs` and the same for every asker in that time. not: an address ('host:port')
  // left out (the asker's own). Only what answered this node within `triedKeepMs`: an address
  // it has not dialled since (its own dials being full, say) is not passed on without end.
  // That time is judged once, when the draw is made, for the end of the draw (`draw.old`: what
  // is out of it), so an address is in a draw or out of it for the whole of it: one that asks
  // again and again does not see an address go, nor one that answered again come back, and so
  // does not learn when this node last reached it. (One that answers for the first time comes
  // into the running draw: a young network finds itself by that.)
  give({ not = null, most = this.limits.giveMost } = {}) {
    const now = this.now();
    // (An answer from a time ahead of the clock, which ran ahead then: it counts from now.)
    for (const e of this.entries.values()) if (e.lastOk > now) e.lastOk = now;
    if (this.draw === null || now < this.draw.at || now - this.draw.at >= this.limits.giveMs) {
      const old = [...this.entries.values()].filter((x) => x.tried && now + this.limits.giveMs - x.lastOk >= this.limits.triedKeepMs).map((x) => keyOf(x.host, x.port));
      this.draw = { at: now, salt: `${randomBytes(16).toString('hex')}:${this.random()}`, old: new Set(old) };
    }
    const rank = (e) => createHash('sha256').update(`${this.draw.salt}|${keyOf(e.host, e.port)}`).digest('hex');
    const told = [...this.entries.values()].filter((x) => x.tried && !this.draw.old.has(keyOf(x.host, x.port)) && (this.local || this.tellPort === null || x.port === this.tellPort)).map((e) => ({ e, r: rank(e) }));
    told.sort((x, y) => (x.r < y.r ? -1 : x.r > y.r ? 1 : 0));
    const out = [];
    const per = new Map();
    for (const { e } of told) {
      if (out.length >= Math.min(most, this.limits.giveMost)) break;
      if (keyOf(e.host, e.port) === not) continue;
      const g = this.group(e.host, e.port);
      const n = per.get(g) ?? 0;
      if (n >= this.limits.givePerGroup) continue;
      per.set(g, n + 1);
      out.push({ host: e.host, port: e.port });
    }
    return out;
  }

  // The book as the text of its file.
  toText() {
    // (source: the group of the peer that told of it, so that a restart gives no source its bound again.)
    const peers = [...this.entries.values()].map((e) => ({ host: e.host, port: e.port, tried: e.tried, lastOk: e.lastOk, fails: e.fails, source: e.source ?? null }));
    return `${JSON.stringify({ v: this.limits.fileVersion, peers }, null, 1)}\n`;
  }

  // Take the entries of a file's text. A file that is not what this node writes is refused
  // whole (it throws, and the book is left as it was): a node then starts with an empty book.
  // An entry this node would not take now (not a public address, its own) is passed over.
  // Gives how many were taken.
  load(text) {
    const bad = () => new Error('qr_peer_book_file');
    if (typeof text !== 'string' || text.length > this.limits.fileMost) throw bad();
    let doc;
    try {
      doc = JSON.parse(text);
    } catch {
      throw bad();
    }
    if (doc === null || typeof doc !== 'object' || Array.isArray(doc) || doc.v !== this.limits.fileVersion || !Array.isArray(doc.peers) || Object.keys(doc).length !== 2) throw bad();
    const whole = (v) => Number.isSafeInteger(v) && v >= 0;
    for (const p of doc.peers) {
      if (p === null || typeof p !== 'object' || Array.isArray(p) || !['fails,host,lastOk,port,tried', 'fails,host,lastOk,port,source,tried'].includes(Object.keys(p).sort().join(','))) throw bad();
      // (A source is an address group, or the name a peer was dialled by: no longer than a name.)
      if (p.source !== undefined && p.source !== null && (typeof p.source !== 'string' || p.source.length > 255)) throw bad();
      if (typeof p.host !== 'string' || isIP(p.host) === 0 || !portOk(p.port) || typeof p.tried !== 'boolean' || !whole(p.lastOk) || !whole(p.fails)) throw bad();
    }
    let taken = 0;
    for (const p of doc.peers) {
      if (!this.takes(p.host, p.port)) continue;
      const a = plainHost(p.host);
      const key = keyOf(a, p.port);
      if (this.entries.has(key) || this.entries.size >= this.limits.max || this.#inGroup(this.group(a, p.port)) >= this.limits.perGroup || (!this.local && this.#atHost(a) !== null) || this.#siteFull(a)) continue;
      // (A wait after old failures is not carried over a restart: the node dials at once.)
      // (A time that has not come yet, from a clock that was wrong or a file that was edited, is now.)
      this.entries.set(key, { host: a, port: p.port, tried: p.tried, lastOk: Math.min(p.lastOk, this.now()), lastTry: 0, fails: 0, source: p.source ?? null, self: false });
      taken += 1;
    }
    return taken;
  }
}
