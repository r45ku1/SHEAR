// When a node shows what came into the open to whoever asks. A
// node tells each peer of a payment after a random wait; a list the node gives when it is asked
// keeps to the same rule: an entry is in it only once the asker's own wait for that entry is
// over, and from the longest wait on it is in every asker's list.
// An asker is an address group, not a connection: every link from one place, to the node's peer
// port or its wallet port, sees an entry at the same moment. Its wait for an entry is drawn from
// a secret the node keeps for the group, so it is the same each time it is worked out, asking
// often changes nothing, and nothing is kept for each entry.
import { createHmac, randomBytes } from 'node:crypto';

// The longest wait, ms (peer.js `fluffMaxMs`): from then on an entry is shown to all.
export const SHOWN_MAX_MS = 15_000;
// The most address groups whose secret is kept, the one used longest ago forgotten first.
export const ASKERS_MAX = 1024;
const SALT_BYTES = 32;

// The secrets of the askers, by address group (peer.js peerAskerGroup). random(n): n secret
// bytes. A connection reads its own once and keeps it while it is open.
export class Askers {
  #salts = new Map();

  constructor({ max = ASKERS_MAX, random = randomBytes } = {}) {
    if (!Number.isSafeInteger(max) || max < 1 || typeof random !== 'function') throw new Error('qr_askers');
    this.max = max;
    this.random = random;
  }

  get size() {
    return this.#salts.size;
  }

  of(group) {
    const salt = this.#salts.get(group) ?? this.random(SALT_BYTES);
    this.#salts.delete(group);
    if (this.#salts.size >= this.max) this.#salts.delete(this.#salts.keys().next().value);
    this.#salts.set(group, salt);
    return salt;
  }
}

// How long after it came into the open an entry (`id`: its digest, hex) is first shown to this
// asker, ms: exponential of mean `fluffMeanMs` and at most `fluffMaxMs`. A peer is told of the
// entry after this same wait (peer.js #openIn).
export function shownWait(asker, id, { fluffMeanMs, fluffMaxMs }) {
  if (fluffMeanMs <= 0) return 0;
  const u = (createHmac('sha384', asker).update(id).digest().readUIntBE(0, 6) + 1) / 2 ** 48;
  return Math.min(fluffMaxMs, -Math.log(u) * fluffMeanMs);
}

// Is `entry` ({ id, since }: since when it is in the open here, ms) shown to this asker at `now`,
// on the clock `since` was read on?
export function shownTo(asker, entry, now, limits) {
  // (Past the longest wait nothing is drawn: a long list costs no hash for what is old.)
  return now >= entry.since + limits.fluffMaxMs || now >= entry.since + shownWait(asker, entry.id, limits);
}
