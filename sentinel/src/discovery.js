// Shear Sentinel: how a node keeps finding peers, with the seeds or without them. It dials:
//
//   - the peers its operator named (--peer, --addnode), always; with --connect those and no
//     others, and nothing below;
//   - while it has fewer peers of its own dialling than it keeps places for: the seeds (the
//     shipped ones, a seed's name when its address does not answer, and the operator's own
//     --seed), and addresses from its book (crypto/qr/peer_book.js), each of another address
//     group;
//   - one address it was told of and has not yet seen for itself, to look at it (a probe).
//
// The book is the node's own record of where nodes of its chain are: what it dialled with
// success, and what its peers told it of. It is saved in the chain folder (peers.json) and
// read at the next start, so a node that has been on the network once finds it again when
// every seed is gone. It is no part of the chain and nothing in it is trusted: a file that is
// not what this program writes is put aside and the node starts with none.
//
// A named peer is never put in the book and never told to anyone: it is the operator's own.
// A log line names no address.
import { readFileSync, openSync, writeFileSync, fsyncSync, closeSync, renameSync, rmSync } from 'node:fs';
import { isIP } from 'node:net';
import { join } from 'node:path';

import { PeerBook, plainHost, publicAddress } from '../../crypto/qr/peer_book.js';
import { NETWORKS } from './config.js';

export const PEERS_FILE = 'peers.json';
// The book is written at most this often while it changes, and when the node stops.
export const SAVE_MS = 30_000;

// (An address is compared in the one form the book keeps it in, however it was written.)
const keyOf = (p) => `${plainHost(p.host)}:${p.port}`;
// (And a key the peer layer wrote, 'host:port', in that form.)
const sameForm = (key) => {
  const i = key.lastIndexOf(':');
  return i <= 0 || key.includes('/') ? key : `${plainHost(key.slice(0, i))}:${key.slice(i + 1)}`;
};

// config: the node's settings. seeds: the shipped seeds ([{ host, port, name? }]). own: this
// machine's addresses. log(line). read/write: the file, for tests.
export function openDiscovery({
  config, seeds = [], own = new Set(), now = () => Date.now(), log = () => {}, random = Math.random,
  read = (p) => readFileSync(p, 'utf8'),
  write = (p, text) => {
    // (Written out to the disk before it takes the old file's name: a machine that loses
    // power leaves the old book or the new, not an empty one.)
    const fd = openSync(`${p}.tmp`, 'w', 0o600);
    try {
      // (All of it, or an error: a disk that is full leaves the old book in its place.)
      writeFileSync(fd, text);
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(`${p}.tmp`, p);
  },
  remove = (p) => rmSync(p, { force: true }),
} = {}) {
  const local = config.network === 'regtest';
  const file = join(config.chainDir, PEERS_FILE);
  const named = config.connect.length > 0 ? config.connect : config.peers;
  const namedKeys = new Set(named.map(keyOf));
  // The addresses the names of named peers gave, learned while each is up: the named peer's too.
  const namedAddrs = new Set();
  const isNamed = (p) => namedKeys.has(keyOf(p)) || namedAddrs.has(keyOf(p));
  // This machine's addresses, and the ones this node dialled and found to be itself.
  const mine = new Set([...own].map(plainHost));
  // Addresses this node dialled and found to be itself ('host:port' -> until when): left out
  // of the book for an hour. Never a reason not to dial a seed: who answers a dial is not proved.
  const selfUntil = new Map();
  // Dials of addresses of the book that have not ended yet ('host:port').
  const bookDials = new Map();
  const SELF_MS = 3600_000;
  const allSeeds = [...seeds.map((s) => ({ ...s, failed: false })), ...config.seedNodes.map((s) => ({ ...s, failed: false }))];
  const seedKeys = new Set(allSeeds.flatMap((s) => (s.name === undefined ? [keyOf(s)] : [keyOf(s), `${s.name}:${s.port}`, keyOf({ host: s.name, port: s.port })])));
  let listenPort = 0;
  let peers = null;
  let savedAt = 0;
  let probing = false;
  // When this node last saw for itself that its dials go out (a dial or a look of its own
  // that was answered), and when it last looked to find out.
  let provenAt = null;
  let checkedAt = null;
  const PROVEN_MS = 5 * 60_000;
  const CHECK_MS = 60_000;
  const within = (at, ms) => at !== null && now() - at >= 0 && now() - at < ms;

  // The node's own address: on a developer chain the port it listens on at this machine (its
  // other nodes are other ports); else any address of this machine.
  const isOwn = (host, port) => (local ? port === listenPort && (mine.has(host) || /^127\./.test(host)) : mine.has(host));
  const book = config.peerExchange ? new PeerBook({ now, random, local, own: isOwn, tellPort: NETWORKS[config.network]?.port ?? null }) : null;
  // A node that keeps no book leaves none of an earlier run on the disk (nor what was put
  // aside of one): the nodes it dialled then, and when each last answered. Taken away once
  // the node is up (`start`), not as it opens: until it has opened the chain the folder may be
  // that of a node that runs, whose book a start by mistake must leave alone.
  const dropBook = () => {
    for (const p of [file, `${file}.tmp`, `${file}.bad`]) {
      try {
        remove(p);
      } catch {
        // (A file that cannot be taken away stops no node.)
      }
    }
  };
  if (book !== null) {
    let text = null;
    try {
      text = read(file);
    } catch {
      text = null;
    }
    if (text !== null) {
      try {
        book.load(text);
      } catch {
        // Not a file of this program: it is put aside, never read again, and the node goes on.
        try {
          renameSync(file, `${file}.bad`);
        } catch {
          rmSync(file, { force: true });
        }
        log('the saved peers file was not readable: starting with none');
      }
    }
  }

  // What the peer layer is given (peer.js `addrs`), or null for a node that does not exchange.
  const hooks = book === null ? null : {
    port: () => (config.announce ? listenPort : 0),
    give: (asker) => book.give({ not: `${plainHost(asker.host)}:${asker.port}` }).filter((p) => !isNamed(p)),
    heard: (list, from) => {
      for (const p of list) if (!isNamed(p) && !selfUntil.has(keyOf(p))) book.heard(p.host, p.port, from);
    },
  };

  const save = (force = false) => {
    // (A clock that was set back: the book is not left unsaved until the time comes round again.)
    const since = now() - savedAt;
    if (book === null || !book.dirty || (!force && since >= 0 && since < SAVE_MS)) return;
    try {
      write(file, book.toText());
      book.dirty = false;
      savedAt = now();
    } catch {
      // A book that cannot be saved is the node's own loss at its next start, and no more.
      savedAt = now();
    }
  };

  // One round of dialling. want: the peers of its own dialling the node keeps places for.
  const dial = (want) => {
    if (peers === null) return;
    const list = peers.places();
    // (Each key as the peer layer wrote it and in the one form the book keeps addresses in:
    // an IPv6 address, or a name, is the same peer however it was written.)
    const up = new Set(list.flatMap((p) => [p.key, sameForm(p.key)]));
    // A peer that came and says where it listens is up at that address too: not dialled again.
    const there = new Set([...up, ...list.map((p) => p.listens).filter((k) => k !== null).flatMap((k) => [k, sameForm(k)])]);
    const outbound = list.filter((p) => p.outbound);
    // What the peer layer learned since: an address that is this node's own, and the address
    // a named peer's name gave. Neither is kept in the book.
    for (const [k, until] of selfUntil) if (now() >= until) selfUntil.delete(k);
    for (const key of peers.selves?.() ?? []) {
      const i = key.lastIndexOf(':');
      const host = plainHost(key.slice(0, i));
      if (isIP(host) === 0) continue;
      const port = Number(key.slice(i + 1));
      selfUntil.set(keyOf({ host, port }), now() + SELF_MS);
      book?.forget(host, port);
    }
    for (const p of outbound) {
      const port = Number(p.key.slice(p.key.lastIndexOf(':') + 1));
      if (namedKeys.has(keyOf({ host: p.host, port })) && typeof p.addr === 'string' && isIP(p.addr) !== 0) {
        namedAddrs.add(keyOf({ host: p.addr, port }));
        book?.forget(p.addr, port);
      } else book?.seen(p.host, port);
    }
    // (A dial the peer layer would not make now is not asked for: one never made did not fail.)
    // (peers: null once the node is stopped; what a dial still on its way comes to then is nothing.)
    // Is this node's own way out known to work? It is while it has a peer of its own dialling
    // beyond this machine and private networks (a public address, or a name: a name is reached
    // through the proxy or the name service). A peer that came says nothing of the way out,
    // which may be a proxy that is down. Without such a peer a dial that fails says nothing of
    // the address: nothing is counted against it (book.missed), so an outage forgets no
    // address and leaves none waiting longer than a minute. On a developer chain of one
    // machine: any peer of its own dialling. A node whose peers all came to it has no such
    // peer: for five minutes after a dial or a look of its own was answered the way out is
    // known to work as well, and such a node looks to find out (below).
    const lineUp = () => peers !== null && (within(provenAt, PROVEN_MS) || peers.places().some((q) => {
      if (!q.outbound) return false;
      if (local) return true;
      const a = plainHost(typeof q.addr === 'string' && isIP(q.addr) !== 0 ? q.addr : q.host);
      return isIP(a) === 0 || publicAddress(a);
    }));
    const may = (p, look = false) => peers !== null && (peers.mayDial === undefined || peers.mayDial(p.host, p.port, look));
    for (const p of named) if (!up.has(keyOf(p)) && !up.has(`${p.host}:${p.port}`)) peers.connect(p.host, p.port).catch(() => null);
    if (config.connect.length > 0) return;
    const marked = (p) => (key) => {
      if (book === null || isIP(p.host) === 0 || isNamed(p)) return;
      // (A dial given up because the node's places filled meanwhile is no failure of the address.)
      if (peers === null || (key === null && !may(p))) return;
      if (key === null) {
        if (lineUp()) book.failed(p.host, p.port);
        else book.missed(p.host, p.port);
      } else {
        // (An answer from afar is proof that this node's dials go out; one from a private
        // network, a seed of the operator's own there, is not.)
        if (local || publicAddress(p.host)) provenAt = now();
        book.good(p.host, p.port);
      }
    };
    // The seeds have the places that named peers and seeds do not hold: a peer of the book
    // never takes a seed's place, so a node whose seeds were down for a while goes back to
    // them. The book fills what all the peers of this node's dialling leave.
    const ofBook = (p) => {
      const k = keyOf({ host: p.host, port: Number(p.key.slice(p.key.lastIndexOf(':') + 1)) });
      return !namedKeys.has(k) && !seedKeys.has(k) && !namedKeys.has(p.key) && !seedKeys.has(p.key);
    };
    // (And it leaves a place or two for seeds that are not up, so that with every other place
    // taken a seed that comes back is dialled.)
    // (A seed is up only by a dial of this node's own: one that came to this node is no first
    // hop of a payment, crypto/qr/peer.js, so it is dialled all the same. `dialled`: by this round.)
    const dialled = new Set();
    const seedUp = (s) => up.has(keyOf(s)) || dialled.has(keyOf(s));
    // A seed's name is up when a link dialled by it is; it is the seed's own link only where
    // its socket is joined to the seed's address (peer.js `connect`, `unless`). At any other
    // address, or behind a proxy where the address is not known, the link is a found node's:
    // the seed's address is dialled on beside it, so that whoever answers for the name does
    // not keep this node from its seed.
    const nameKey = (s) => keyOf({ host: s.name, port: s.port });
    const nameUp = (s) => s.name !== undefined && up.has(nameKey(s));
    const nameIsSeed = (s) => nameUp(s) && list.some((p) => p.outbound && sameForm(p.key) === nameKey(s) && typeof p.addr === 'string' && plainHost(p.addr) === plainHost(s.host));
    const seedsDown = allSeeds.filter((s) => !seedUp(s) && !nameIsSeed(s) && !isNamed(s) && (local || !mine.has(plainHost(s.host)))).length;
    // (Dials of the book still on their way are counted as if they had come to a peer.)
    for (const k of bookDials.keys()) if (up.has(k)) bookDials.delete(k);
    let room = want - outbound.length - bookDials.size - Math.min(2, seedsDown);
    if (want - outbound.filter((p) => !ofBook(p)).length > 0) {
      for (const s of allSeeds) {
        // A seed's name is dialled in place of its address when the address did not answer,
        // turn about, and neither while the other is up as the seed. By its name it is a node
        // that was found unless the name gives the seed's address: the name service does not
        // choose the first hop of this node's own payments.
        const byName = s.name !== undefined && s.failed && !nameUp(s);
        const at = byName ? { host: s.name, port: s.port } : { host: s.host, port: s.port };
        if (seedUp(s) || nameIsSeed(s) || isNamed(s)) continue;
        if (!local && mine.has(plainHost(s.host))) continue;
        if (!may(at)) continue;
        there.add(keyOf(at));
        dialled.add(keyOf(s));
        // (Where the operator named a peer, the named peers alone are the first hops of this
        // node's own payments: a seed is dialled as a node that was found is, peer.js.)
        peers.connect(at.host, at.port, named.length > 0 ? { found: true } : byName ? { found: true, unless: s.host } : undefined).then((key) => {
          s.failed = key === null ? !s.failed : false;
          marked(at)(key);
        }, () => null);
      }
    }
    if (room > 0) {
      if (book !== null) {
        const groups = new Set(outbound.map((p) => book.group(typeof p.addr === 'string' && isIP(p.addr) !== 0 ? p.addr : p.host, Number(p.key.slice(p.key.lastIndexOf(':') + 1)))));
        // (A dial still on its way holds its group as a peer does.)
        for (const q of bookDials.values()) groups.add(book.group(q.host, q.port));
        for (const p of book.pick(room, { skip: new Set([...there, ...seedKeys, ...namedKeys, ...namedAddrs, ...selfUntil.keys(), ...bookDials.keys()]), groups })) {
          if (!may(p)) continue;
          room -= 1;
          there.add(keyOf(p));
          const k = keyOf(p);
          bookDials.set(k, p);
          const over = marked(p);
          // (Found by peer exchange, chosen by no one: no first hop of this node's own payments where a node was chosen, until their wait for one is over, peer.js.)
          peers.connect(p.host, p.port, { found: true }).then((key) => {
            bookDials.delete(k);
            over(key);
          }, () => { bookDials.delete(k); });
        }
      }
    }
    if (book !== null && !probing) {
      // (A peer this node dialled is known already. One that came is looked at where it says it
      // listens: until then this node has only its word for it.)
      // (Nor is an address this round dials looked at as well.)
      const dialledNow = [...there].filter((k) => !up.has(k) && !list.some((q) => q.listens !== null && (q.listens === k || sameForm(q.listens) === k)));
      let p = null;
      let check = false;
      // The way out is not known to work (no peer of this node's own dialling from afar, and
      // nothing of its own answered of late): once a minute the look goes to a peer that came,
      // at the address it listens at, where this node has reached it before. If that answers,
      // this node's dials go out, and a dial that fails after it is the address's own failure.
      if (!lineUp() && !within(checkedAt, CHECK_MS)) {
        const known = list.filter((q) => !q.outbound && q.listens !== null && book.entries.get(sameForm(q.listens))?.tried === true);
        if (known.length > 0) {
          const k = sameForm(known[Math.floor(random() * known.length) % known.length].listens);
          p = { host: k.slice(0, k.lastIndexOf(':')), port: Number(k.slice(k.lastIndexOf(':') + 1)) };
          check = true;
        }
      }
      if (p === null) p = book.probeNext({ skip: new Set([...outbound.map((q) => q.key), ...namedKeys, ...namedAddrs, ...dialledNow, ...bookDials.keys()]) });
      if (p !== null && may(p, true)) {
        probing = true;
        if (check) checkedAt = now();
        peers.probe(p.host, p.port).then((ok) => {
          probing = false;
          // (Once the node is stopped, what a look comes to is nothing.)
          if (peers === null) return;
          if (ok === true) provenAt = now();
          // (A look to find out whether the dials go out changes nothing of the address.)
          if (check) return;
          // (null: the look was not made. It is no failure of the address.)
          if (ok === true) book.good(p.host, p.port);
          else if (ok === false && lineUp()) book.failed(p.host, p.port);
          else if (ok === false) book.missed(p.host, p.port);
        }, () => { probing = false; });
      }
    }
    save();
  };

  return {
    book,
    hooks,
    seeds: allSeeds.length,
    // Was a node chosen for this one to hand its own payments to (crypto/qr/peer.js, `chosen`)?
    // A peer the operator named (then no seed is one, `dial`), or a seed that is not this node
    // itself: by its machine's addresses, or found to be itself when it dialled it. (Whoever answers at a seed's address
    // can make the node take the seed for itself. It gains nothing by that: with the rule on, it
    // would be given the payment as the seed; with it off, a node the book gave is.)
    chosen: () => named.length > 0 || allSeeds.some((s) => local || (!mine.has(plainHost(s.host)) && !selfUntil.has(keyOf(s)))),
    saved: book === null ? 0 : book.size,
    // The peer layer, once it listens.
    start(qpeers, port) {
      peers = qpeers;
      listenPort = port;
      if (book === null) dropBook();
    },
    dial,
    save,
    stop() {
      save(true);
      peers = null;
      bookDials.clear();
    },
  };
}
