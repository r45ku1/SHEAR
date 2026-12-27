// The miner port's room and its checking time. There is no ban list, and no honest share is
// lost to either: a connection that asks for more than its part waits for it (Owner ruling
// C-1244 card P1, the peer layer's pacing model of C-874/C-894).
//
// Serving space: SERVE_BUDGET bytes of answers the pool holds for its connections, shared out
// over the live ones and never less than one share's bytes (a header and its coinbase) each.
// The port holds as many connections as the space has shares (MAX_SOCKETS); a connection whose
// answers fill its part is not read until it reads them (shear_login.js).
//
// Checking time: one budget for the whole port, PORT_CHECK_MS_PER_SEC of each second, sized
// from twice the honest share rate (the network's FLOOR_SHARES a block interval) at
// SHARE_CHECK_MS a check, less the time the pool's node spent checking its own peers' shares,
// but never less than PORT_MINER_MS_PER_SEC, half of it (the Owner's card R4-3): however much
// the peers take, the miners keep their half. It is held up to PORT_CHECK_BURST_MS, and a debt
// is held to as much again. The addresses with a share waiting take turns at it (CheckTurns below; Owner ruling
// C-1246 card Q1), each the same part of it a round, and the connections of one address take
// turns inside its part. A new address starts owing the dearest check of the last
// CHECK_COST_WINDOW_MS, so connecting again from a new address buys no check, and another
// connection of an address takes nothing new. And a
// connection makes at most SHARES_PER_SECOND share attempts in any second: past that its
// shares wait their time. A miner sends a share when it finds one: at the share floor the
// whole network finds about one and a half a second, so an honest miner never waits long.
import { performance } from 'node:perf_hooks';
import { QHEADER_LEN } from '../../crypto/qr/block.js';
import { BLOCK_INTERVAL_MS } from '../../crypto/qr/difficulty.js';
import { COINBASE_LEN, FLOOR_SHARES } from '../../crypto/qr/share_dag.js';

export const SHARE_WIRE = QHEADER_LEN + COINBASE_LEN;
export const SERVE_BUDGET = 1 << 20;
export const MAX_SOCKETS = Math.floor(SERVE_BUDGET / SHARE_WIRE);
export const SHARES_PER_SECOND = 16;
export const SHARE_CHECK_MS = 230;
export const PORT_CHECK_MS_PER_SEC = Math.ceil(((2 * Number(FLOOR_SHARES) * 1000) / Number(BLOCK_INTERVAL_MS)) * SHARE_CHECK_MS);
export const PORT_MINER_MS_PER_SEC = Math.ceil(PORT_CHECK_MS_PER_SEC / 2);
export const PORT_CHECK_BURST_MS = 2000;
export const CHECK_COST_WINDOW_MS = 60_000;

// The time the thread has been busy in all (ms): the event loop's own count, which holds every
// piece of work on it (the port's checks, the node's peers' checks and the answers it builds
// them, the stats service, the jobs).
export function threadBusyMs() {
  return performance.eventLoopUtilization().active;
}
// The thread's time on other than the port's own checks (ms in all), for the port's turns to
// take out of its budget: busy(), less what turns' checks took, never going back (the busy
// count of a check can come in after the check is counted).
export function otherThreadMs(busy, turns) {
  // (From now: the thread's time before the port started is no one's peer time.)
  const base = busy() - turns.checkedMs;
  let most = 0;
  return () => {
    const now = busy() - turns.checkedMs - base;
    if (now > most) most = now;
    return most;
  };
}

export function fairServeBytes(live, budget = SERVE_BUDGET) {
  if (!Number.isInteger(live) || live < 1) throw new Error('fair_live');
  return Math.max(SHARE_WIRE, Math.floor(budget / live));
}

// The turns at the port's checking time: a deficit round robin over the addresses that have a
// share waiting, and a plain round robin over that address's connections with one waiting.
// Each visit in its round gives an address one quantum, the dearest check of late; one of its
// connections is checked while the address is owed time, and what a check took is taken from
// what the address is owed and from the port's budget. A connection whose answers are not read
// (hold), or that is at the cap of attempts in the last second, is passed over: it keeps its
// place and gets nothing; an address with no connection that can go is passed over too. A
// group may hold more than one address (the port's one group of unproven addresses): inside it
// the network blocks take turns, the addresses of each block inside its turn, and each
// address's connections inside the address's.
//   join(group, sub, block) a turn for a new connection of that group (a string key, kept in
//                           memory only; no key: a group of its own), of the address `sub`
//                           inside it (by default the group's own key; null: one of its own),
//                           and of the network block `block` (by default the address alone).
//                           A new group owes the dearest check of late; another connection of
//                           one that has one shares what it is owed.
//   want(turn)              it has a share waiting
//   hold(turn, held)        its answers are not read (true), or are again (false)
//   next()                  { turn } to check now, { waitMs } to try again after, or {} when
//                           no one can be checked until something changes
//   charge(turn, ms, more)  a check of turn took ms; more: it has another share waiting
//   regroup(turn, group, sub, block) the connection takes its turns in that group, as that
//                           address of that block, from now (as join); a share waiting goes
//                           with it
//   leave(turn)             the connection is gone
//   bill(turn, ms)          time spent for it past its check, taken as a check's is
//   owe(turn, parts)        its group is passed over for that many more of its visits (the
//                           Owner's card K8-4); what an address owes stays with its key while
//                           it has no connection, at most OWED_MAX keys, the oldest let go
//   upcoming(turn, n, pass) up to n other turns that could be checked now, in the order they
//                           are served, for a look ahead that changes nothing; none that
//                           pass(turn) says to pass over; LOOK_AHEAD_TURNS turns are looked
//                           at, at most, those passed over counted
export const OWED_MAX = 65_536;
export const OWED_PARTS_MAX = 64;
export const LOOK_AHEAD_TURNS = 64;
export class CheckTurns {
  #now;
  #peerMs;
  #rate;
  #minerRate;
  #burst;
  #cap;
  #bucket;
  #at;
  #peerAt;
  // Peer time read but not yet taken out (at most one burst), and the time the checks took.
  #peerOwed = 0;
  #checked = 0;
  // The addresses with a share waiting, in their round, and every address with a connection.
  #ring = [];
  #next = 0;
  #groups = new Map();
  // What the addresses with no connection owe: key -> parts.
  #owing = new Map();
  // The checks of the window, dearest first: a cheaper check is not kept behind a dearer one.
  #costs = [];

  constructor({ now, peerMs = () => 0, rateMsPerSec = PORT_CHECK_MS_PER_SEC, minerMsPerSec = rateMsPerSec === PORT_CHECK_MS_PER_SEC ? PORT_MINER_MS_PER_SEC : Math.ceil(rateMsPerSec / 2), burstMs = PORT_CHECK_BURST_MS, capPerSec = SHARES_PER_SECOND } = {}) {
    if (typeof now !== 'function' || typeof peerMs !== 'function') throw new Error('turns_clock');
    if (!(rateMsPerSec > 0) || !(minerMsPerSec > 0) || minerMsPerSec > rateMsPerSec || !(burstMs >= rateMsPerSec) || !Number.isInteger(capPerSec) || capPerSec < 1) throw new Error('turns_budget');
    this.#now = now;
    this.#peerMs = peerMs;
    this.#rate = rateMsPerSec;
    this.#minerRate = minerMsPerSec;
    this.#burst = burstMs;
    this.#cap = capPerSec;
    this.#bucket = burstMs;
    this.#at = now();
    this.#peerAt = peerMs();
  }

  // The time the port's checks have taken in all (ms).
  get checkedMs() {
    return this.#checked;
  }

  // The dearest check of the window, at most half the burst.
  #dearest(now) {
    while (this.#costs.length > 0 && now - this.#costs[0].at >= CHECK_COST_WINDOW_MS) this.#costs.shift();
    return Math.min(this.#burst / 2, this.#costs.length > 0 ? this.#costs[0].ms : 0);
  }

  // The budget as of now: back at its rate, less the peer time since it was last read, and never
  // at less than the miners' rate; held between one burst owed and one burst in hand. Peer time
  // comes in lumps: what one interval cannot take out is taken out in the next ones, up to one
  // burst of it; past that it is the peers' own.
  #refill(now) {
    const peer = this.#peerMs();
    const elapsed = Math.max(0, now - this.#at);
    this.#peerOwed = Math.min(this.#burst, this.#peerOwed + Math.max(0, peer - this.#peerAt));
    const peerTook = Math.min(this.#peerOwed, (elapsed * (this.#rate - this.#minerRate)) / 1000);
    this.#peerOwed -= peerTook;
    const gained = (elapsed * this.#rate) / 1000 - peerTook;
    this.#at = now;
    this.#peerAt = peer;
    this.#bucket = Math.max(-this.#burst, Math.min(this.#burst, this.#bucket + gained));
  }

  // How long until the budget has come back by `owed` ms, at the rate it comes back at: the
  // miners' rate while peer time owed is taken out, the full rate after.
  #waitFor(owed) {
    const r = this.#rate;
    const m = this.#minerRate;
    const peer = this.#peerOwed;
    const ms = peer * m >= owed * (r - m) ? (owed * 1000) / m : ((owed + peer) * 1000) / r;
    return Math.max(1, Math.ceil(ms));
  }

  // How long until the turn may make its next attempt: 0 for now.
  #capWait(turn, now) {
    while (turn.tries.length > 0 && now - turn.tries[0] >= 1000) turn.tries.shift();
    return turn.tries.length < this.#cap ? 0 : turn.tries[0] + 1000 - now;
  }

  #dropGroup(group) {
    group.waiting = false;
    group.visited = false;
    const i = this.#ring.indexOf(group);
    if (i < 0) return;
    this.#ring.splice(i, 1);
    if (i < this.#next) this.#next -= 1;
    if (this.#next >= this.#ring.length) this.#next = 0;
  }

  #drop(turn) {
    turn.waiting = false;
    const g = turn.group;
    const s = g.subs.get(turn.sub);
    if (!s) return;
    const i = s.turns.indexOf(turn);
    if (i < 0) return;
    s.turns.splice(i, 1);
    if (i < s.next) s.next -= 1;
    if (s.next >= s.turns.length) s.next = 0;
    if (s.turns.length === 0) {
      g.subs.delete(turn.sub);
      const b = g.blocks.get(s.block);
      const k = b.order.indexOf(turn.sub);
      b.order.splice(k, 1);
      if (k < b.next) b.next -= 1;
      if (b.next >= b.order.length) b.next = 0;
      if (b.order.length === 0) {
        g.blocks.delete(s.block);
        const j = g.order.indexOf(s.block);
        g.order.splice(j, 1);
        if (j < g.next) g.next -= 1;
        if (g.next >= g.order.length) g.next = 0;
      }
    }
    if (g.order.length === 0) {
      g.owed = Math.min(g.owed, 0);
      this.#dropGroup(g);
    }
  }

  // The connection of the group to check next, or null where none can go now: the network
  // blocks in their turn, the addresses of each in theirs, and the connections of each address
  // in theirs.
  #open(group, now) {
    const n = group.order.length;
    for (let c = 0; c < n; c++) {
      const bat = (group.next + c) % n;
      const b = group.blocks.get(group.order[bat]);
      const m = b.order.length;
      for (let a = 0; a < m; a++) {
        const at = (b.next + a) % m;
        const s = group.subs.get(b.order[at]);
        for (let k = 0; k < s.turns.length; k++) {
          const i = (s.next + k) % s.turns.length;
          const t = s.turns[i];
          if (!t.held && this.#capWait(t, now) === 0) {
            // Where it was found, so its charge finds it without a look.
            group.at = bat;
            b.at = at;
            s.at = i;
            return t;
          }
        }
      }
    }
    return null;
  }

  join(address = null, sub = undefined, block = undefined) {
    const key = address ?? null;
    let group = key === null ? null : this.#groups.get(key);
    if (!group) {
      group = { key, owed: -this.#dearest(this.#now()), subs: new Map(), blocks: new Map(), order: [], next: 0, at: 0, waiting: false, visited: false, members: 0, skip: 0 };
      if (key !== null) {
        this.#groups.set(key, group);
        group.skip = this.#owing.get(key) ?? 0;
        this.#owing.delete(key);
      }
    }
    group.members += 1;
    const turn = { group, sub: null, block: null, waiting: false, held: false, gone: false, tries: [] };
    turn.sub = sub === undefined ? (key ?? turn) : (sub ?? turn);
    turn.block = block ?? turn.sub;
    return turn;
  }

  want(turn) {
    if (turn.gone || turn.waiting) return;
    turn.waiting = true;
    const g = turn.group;
    let s = g.subs.get(turn.sub);
    if (!s) {
      // (An address is of one block: its first connection's, while any waits.)
      s = { turns: [], next: 0, at: 0, block: turn.block };
      g.subs.set(turn.sub, s);
      let b = g.blocks.get(s.block);
      if (!b) {
        b = { order: [], next: 0, at: 0 };
        g.blocks.set(s.block, b);
        g.order.push(s.block);
      }
      b.order.push(turn.sub);
    }
    s.turns.push(turn);
    if (!g.waiting) {
      g.waiting = true;
      g.visited = false;
      this.#ring.push(g);
    }
  }

  hold(turn, held) {
    turn.held = held === true;
  }

  regroup(turn, address = null, sub = undefined, block = undefined) {
    if (turn.gone) return;
    const key = address ?? null;
    const as = sub === undefined ? (key ?? turn) : (sub ?? turn);
    const in_ = block ?? as;
    const g = turn.group;
    if (g.key === key && (key !== null || g.members === 1) && turn.sub === as && turn.block === in_) return;
    const waiting = turn.waiting;
    this.#drop(turn);
    g.members -= 1;
    if (g.members <= 0 && g.key !== null && this.#groups.get(g.key) === g) this.#gone(g);
    turn.group = this.join(key, null).group;
    turn.sub = as;
    turn.block = in_;
    if (waiting) this.want(turn);
  }

  leave(turn) {
    if (turn.gone) return;
    turn.gone = true;
    this.#drop(turn);
    const g = turn.group;
    g.members -= 1;
    if (g.members <= 0 && g.key !== null && this.#groups.get(g.key) === g) this.#gone(g);
  }

  // A group with no connection left: what it owes is kept by its key.
  #gone(g) {
    this.#groups.delete(g.key);
    if (g.skip <= 0) return;
    this.#owing.delete(g.key);
    this.#owing.set(g.key, g.skip);
    while (this.#owing.size > OWED_MAX) this.#owing.delete(this.#owing.keys().next().value);
  }

  owe(turn, parts) {
    if (!Number.isInteger(parts) || parts <= 0) return;
    const g = turn.group;
    g.skip = Math.min(OWED_PARTS_MAX, g.skip + parts);
  }

  upcoming(turn, n, pass = null) {
    const out = [];
    if (!(n > 0) || this.#ring.length === 0) return out;
    const now = this.#now();
    // In the order they are served: the groups in their round from the next, each group's
    // blocks from its next, each block's addresses from its next, one turn of each address.
    // Whatever waits, one look costs LOOK_AHEAD_TURNS turns at most: a share further on is
    // hashed in its own check.
    let looked = 0;
    for (let c = 0; c < this.#ring.length && out.length < n; c++) {
      const g = this.#ring[(this.#next + c) % this.#ring.length];
      const nb = g.order.length;
      for (let bi = 0; bi < nb && out.length < n; bi++) {
        const b = g.blocks.get(g.order[(g.next + bi) % nb]);
        const m = b.order.length;
        for (let a = 0; a < m && out.length < n; a++) {
          const s = g.subs.get(b.order[(b.next + a) % m]);
          for (let k = 0; k < s.turns.length; k++) {
            const t = s.turns[(s.next + k) % s.turns.length];
            if (t === turn) continue;
            if (looked >= LOOK_AHEAD_TURNS) return out;
            looked += 1;
            // (pass: one whose share needs no look ahead, as one already hashed.)
            if (t.held || this.#capWait(t, now) > 0 || (pass !== null && pass(t))) continue;
            out.push(t);
            break;
          }
        }
      }
    }
    return out;
  }

  next() {
    if (this.#ring.length === 0) return {};
    const now = this.#now();
    this.#refill(now);
    if (this.#bucket <= 0) return { waitMs: this.#waitFor(-this.#bucket) };
    // Is any open? The first found ends the look (a look over all is had only when none is,
    // and then the port waits).
    let soonest = Infinity;
    let open = 0;
    look: for (const g of this.#ring) {
      for (const s of g.subs.values()) {
        for (const t of s.turns) {
          if (t.held) continue;
          const wait = this.#capWait(t, now);
          if (wait > 0) soonest = Math.min(soonest, wait);
          else {
            open = 1;
            break look;
          }
        }
      }
    }
    if (open === 0) return Number.isFinite(soonest) ? { waitMs: Math.max(1, Math.ceil(soonest)) } : {};
    const q = Math.max(1, this.#dearest(now));
    // A debt is held to one quantum, so an open address is checked within two visits of it;
    // and so is a credit: an address passed over (at its attempt cap, or with its answers
    // unread) while it was owed, or whose checks cost nothing, banks no more than one quantum.
    for (;;) {
      const g = this.#ring[this.#next];
      const t = this.#open(g, now);
      if (t !== null) {
        if (!g.visited) {
          g.visited = true;
          // A group that owes parts is passed over for one of them: no quantum this visit.
          if (g.skip > 0) {
            g.skip -= 1;
            g.owed = Math.min(g.owed, 0);
          } else g.owed = Math.min(q, Math.max(g.owed, -q) + q);
        }
        if (g.owed > 0) return { turn: t };
      }
      g.visited = false;
      this.#next = (this.#next + 1) % this.#ring.length;
    }
  }

  // Time the thread spent for the turn past its check (reading its frames, its answer, its
  // counts): taken from its group's turns and from the port's budget, as a check's is, and
  // counted as checking (so not taken again as other time). Nothing else of the turn moves.
  bill(turn, ms) {
    const took = Number.isFinite(ms) && ms > 0 ? ms : 0;
    if (took === 0) return;
    const now = this.#now();
    this.#checked += took;
    this.#refill(now);
    this.#bucket -= took;
    turn.group.owed -= took;
  }

  charge(turn, ms, more) {
    const now = this.#now();
    const took = Number.isFinite(ms) && ms > 0 ? ms : 0;
    // (Counted first: the thread's other time is its busy time less these.)
    this.#checked += took;
    this.#refill(now);
    this.#bucket -= took;
    const g = turn.group;
    g.owed -= took;
    turn.tries.push(now - took);
    while (this.#costs.length > 0 && this.#costs[this.#costs.length - 1].ms <= took) this.#costs.pop();
    this.#costs.push({ at: now, ms: took });
    // Where the checked turn is: its block in the group, its address in the block.
    const s = g.subs.get(turn.sub);
    const bk = s ? s.block : turn.block;
    const b = g.blocks.get(bk);
    const j = g.order[g.at] === bk ? g.at : g.order.indexOf(bk);
    const k = b ? (b.order[b.at] === turn.sub ? b.at : b.order.indexOf(turn.sub)) : -1;
    if (!more) {
      this.#drop(turn);
      // The block's next address goes next in the block's turn, and the group's next block in
      // the group's.
      if (b && g.blocks.get(bk) === b && b.order.length > 0) {
        const still = b.order.indexOf(turn.sub);
        b.next = still >= 0 ? (still + 1) % b.order.length : k % b.order.length;
      }
      if (g.order.length > 0) {
        const still = g.order.indexOf(bk);
        g.next = still >= 0 ? (still + 1) % g.order.length : j % g.order.length;
      }
      return;
    }
    // The next of the address's connections goes next in its turn, the block's next address in
    // the block's, and the group's next block in the group's.
    if (s) {
      const i = s.turns[s.at] === turn ? s.at : s.turns.indexOf(turn);
      if (i >= 0) s.next = (i + 1) % s.turns.length;
    }
    if (b && k >= 0) b.next = (k + 1) % b.order.length;
    if (j >= 0) g.next = (j + 1) % g.order.length;
  }
}

// The network block of an address key (the Owner's card K7-2): an IPv4 address's /24, and an
// IPv6 key as it is (its /48); null for none. Memory only.
export function networkBlock(key) {
  if (typeof key !== 'string') return null;
  if (key.startsWith('v4:')) return `v4b:${key.slice(3, key.lastIndexOf('.'))}`;
  return key;
}

// The key an address takes its turns and its room by: an IPv4 address by itself, an IPv6 one
// by its /48 (what one site is given, as the TLS front counts it; the Owner's card R4-2), and
// an IPv4 one written as IPv6, in any form, by itself. Held in memory only: never logged or
// saved.
export function addressKey(ip) {
  if (typeof ip !== 'string' || ip === '') return null;
  const quad = (text) => {
    const parts = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(text);
    if (!parts) return null;
    const bytes = parts.slice(1).map(Number);
    return bytes.every((b) => b <= 255) ? bytes : null;
  };
  const four = quad(ip);
  if (four) return `v4:${four.join('.')}`;
  // A zone names the link a host is on, not the host: it is left off.
  const zone = ip.indexOf('%');
  const text = (zone < 0 ? ip : zone > 0 && zone < ip.length - 1 ? ip.slice(0, zone) : '').toLowerCase();
  if (!text.includes(':') || text.split('::').length > 2) return null;
  // An IPv4 tail is the last two words.
  let body = text;
  const last = text.slice(text.lastIndexOf(':') + 1);
  if (last.includes('.')) {
    const b = quad(last);
    if (!b) return null;
    body = `${text.slice(0, text.lastIndexOf(':') + 1)}${((b[0] << 8) | b[1]).toString(16)}:${((b[2] << 8) | b[3]).toString(16)}`;
  }
  const [head, tail = null] = body.split('::');
  const h = head ? head.split(':') : [];
  const t = tail ? tail.split(':') : [];
  if (tail !== null && h.length + t.length > 7) return null;
  const words = tail === null ? h : [...h, ...Array(8 - h.length - t.length).fill('0'), ...t];
  if (words.length !== 8 || !words.every((w) => /^[0-9a-f]{1,4}$/.test(w))) return null;
  const n = words.map((w) => parseInt(w, 16));
  // An IPv4 address written as IPv6, in hex words or with its dotted tail.
  if (n.slice(0, 5).every((x) => x === 0) && n[5] === 0xffff) return `v4:${n[6] >> 8}.${n[6] & 0xff}.${n[7] >> 8}.${n[7] & 0xff}`;
  return `v6:${n.slice(0, 3).map((x) => x.toString(16)).join(':')}`;
}
