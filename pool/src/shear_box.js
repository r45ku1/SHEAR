// The pool's pickup boxes (Owner ruling C-1174): a miner leaves a sealed receipt for each share
// the pool took, under its worker name, and the miner's wallet fetches them from anywhere
// (crypto/qr/share_pickup.js). The pool keeps bytes it cannot open: a session header sealed to
// the wallet's pickup key, and receipts sealed under that session's key. It is given no share
// secret, no claim key, no pickup key and nothing of a wallet.
//
// Who may write: the pool's answer to a share it took carries a one-time token, so a box grows
// by at most one receipt for each share taken, and only the miner that sent that share can
// write it. Who may read: anyone who names the worker name; what is read is sealed.
//
// Boxes are kept in memory and are bounded: so many receipts and session headers a worker name
// (the oldest go first), so many worker names, and so many bytes over all. When the names or
// the bytes are used up, the box written to longest ago goes, whole, to make room: a miner
// that still mines keeps its box, and a new miner is never shut out by boxes nobody writes
// to. Reading a box does not keep it. A pool that starts again starts new boxes, and a box
// that went and came back is a new one; every box has an id, so a wallet sees that and
// reads from the start. The shares file a miner keeps is what holds a
// share's secret for good.
//
// A box is read as it stood when the minute began, as a name's counts are (shear_stats.js):
// a receipt left in a minute is read from the next, and a box made in a minute is no box
// until then, so that no answer tells when within a minute a share was taken (for the
// miners' privacy: do not make it finer). The answer to a receipt left says only that it was
// kept, and no count of the box, for the same reason.
import { randomBytes } from 'node:crypto';
import { PICKUP_RECEIPT_BYTES, PICKUP_SESSION_BYTES, PICKUP_SID_BYTES } from '../../crypto/qr/share_pickup.js';
import { STATS_MINUTE_MS } from './shear_stats.js';

const minute = (t) => t - (t % STATS_MINUTE_MS);

export const BOX_RECEIPTS_MAX = 16_384;
export const BOX_SESSIONS_MAX = 64;
export const BOX_NAMES_MAX = 4096;
export const BOX_BYTES_MAX = 1024 * 1024 * 1024;
export const BOX_TOKEN_MS = 600_000;
export const BOX_TOKENS_MAX = 65_536;
export const BOX_PAGE = 256;
// The id a worker name with no box is answered with. A real box never has it.
export const BOX_NONE = '0000000000000000';
const TOKEN = /^[0-9a-f]{32}$/;

const refuse = (reason) => ({ ok: false, reason });

export function openShearBox({
  now = () => Date.now(), random = randomBytes, receiptsMax = BOX_RECEIPTS_MAX, sessionsMax = BOX_SESSIONS_MAX, namesMax = BOX_NAMES_MAX,
  bytesMax = BOX_BYTES_MAX, tokenMs = BOX_TOKEN_MS, tokensMax = BOX_TOKENS_MAX, page = BOX_PAGE,
} = {}) {
  // Worker name -> { id, next, receipts: [{ seq, sid, receipt }], sessions: Map(sid hex -> { header, held }) }.
  const boxes = new Map();
  // Token -> { tag, at }, the oldest first.
  const tokens = new Map();
  let bytes = 0;

  function dropReceipt(box) {
    const old = box.receipts.shift();
    bytes -= PICKUP_RECEIPT_BYTES;
    const session = box.sessions.get(old.sid);
    session.held -= 1;
    if (session.held === 0) {
      box.sessions.delete(old.sid);
      bytes -= PICKUP_SESSION_BYTES;
    }
  }
  // The oldest session goes with every receipt of it: without its header they open for nobody.
  function dropSession(box) {
    const sid = box.sessions.keys().next().value;
    const kept = box.receipts.filter((r) => r.sid !== sid);
    bytes -= (box.receipts.length - kept.length) * PICKUP_RECEIPT_BYTES + PICKUP_SESSION_BYTES;
    box.receipts = kept;
    box.sessions.delete(sid);
  }

  function dropBox(tag) {
    const box = boxes.get(tag);
    // Read as it stood when the minute began until the minute ends (held aside, read only).
    const m = minute(now());
    const view = viewOf(box, m);
    for (const [name, was] of letGo) {
      if (was.minute >= m && letGo.size < namesMax) break;
      letGo.delete(name);
    }
    letGo.set(tag, view);
    bytes -= box.receipts.length * PICKUP_RECEIPT_BYTES + box.sessions.size * PICKUP_SESSION_BYTES;
    boxes.delete(tag);
  }

  // A box as it is read in the minute `m`: as it stood when that minute began, made before its
  // first change or read in the minute. What is let go in the minute (receipts, sessions, the
  // box) is held in it, read only, until the minute ends.
  function viewOf(box, m) {
    if (box.view && box.view.minute === m) return box.view;
    const receipts = box.receipts.filter((r) => r.at < m);
    const headers = new Map();
    for (const r of receipts) if (!headers.has(r.sid)) headers.set(r.sid, box.sessions.get(r.sid).header);
    box.view = { minute: m, id: box.id, born: box.born, oldest: box.receipts.length === 0 ? box.next : box.receipts[0].seq, receipts, headers };
    return box.view;
  }
  // Boxes let go in this minute, by worker name: their views.
  const letGo = new Map();

  return {
    get bytes() {
      return bytes;
    },
    // The token for one receipt, given to the miner whose share under `tag` was just taken.
    token(tag) {
      const at = now();
      for (const [t, v] of tokens) {
        if (at - v.at <= tokenMs && tokens.size < tokensMax) break;
        tokens.delete(t);
      }
      const t = random(16).toString('hex');
      tokens.set(t, { tag, at });
      return t;
    },
    // Keep one receipt. receipt: PICKUP_RECEIPT_BYTES; session: that receipt's session header,
    // or null where the box holds it already. Returns { ok: true } or { ok: false, reason }:
    // no count of the box (for the miners' privacy, as above: do not add one).
    put(tag, { token, receipt, session = null }) {
      if (typeof token !== 'string' || !TOKEN.test(token)) return refuse('receipt_form');
      if (!Buffer.isBuffer(receipt) || receipt.length !== PICKUP_RECEIPT_BYTES) return refuse('receipt_form');
      if (session !== null && (!Buffer.isBuffer(session) || session.length !== PICKUP_SESSION_BYTES)) return refuse('receipt_form');
      const held = tokens.get(token);
      if (held === undefined || held.tag !== tag || now() - held.at > tokenMs) return refuse('receipt_token');
      const sid = receipt.subarray(0, PICKUP_SID_BYTES).toString('hex');
      let box = boxes.get(tag) ?? null;
      const known = box !== null && box.sessions.has(sid);
      // What a page reads in this minute is made before the box changes.
      if (box !== null) viewOf(box, minute(now()));
      if (!known && (session === null || session.subarray(0, PICKUP_SID_BYTES).toString('hex') !== sid)) return refuse('receipt_session');
      const more = PICKUP_RECEIPT_BYTES + (known ? 0 : PICKUP_SESSION_BYTES);
      // Room is made from the other names, the one written to longest ago first (the map
      // holds them in that order). A name that fills the pool by itself is refused.
      while (bytes + more > bytesMax || (box === null && boxes.size >= namesMax)) {
        let oldest = null;
        for (const name of boxes.keys()) {
          if (name !== tag) {
            oldest = name;
            break;
          }
        }
        if (oldest === null) return refuse('receipt_full');
        dropBox(oldest);
      }
      tokens.delete(token);
      if (box === null) {
        let id = random(8).toString('hex');
        if (id === BOX_NONE) id = '0000000000000001';
        box = { id, next: 1, receipts: [], sessions: new Map(), born: now() };
        boxes.set(tag, box);
      }
      if (!known) box.sessions.set(sid, { header: Buffer.from(session), held: 0 });
      box.sessions.get(sid).held += 1;
      const seq = box.next;
      box.next += 1;
      box.receipts.push({ seq, sid, receipt: Buffer.from(receipt), at: now() });
      bytes += more;
      while (box.sessions.size > sessionsMax) dropSession(box);
      while (box.receipts.length > receiptsMax) dropReceipt(box);
      // Written to last: it is now the last to go.
      boxes.delete(tag);
      boxes.set(tag, box);
      return { ok: true };
    },
    // What a wallet reads: the receipts after `after`, the oldest first, a page at a time,
    // with the header of every session they name. The same shape for a name with no box.
    page(tag, after = 0) {
      if (!Number.isSafeInteger(after) || after < 0) return refuse('receipt_form');
      const m = minute(now());
      // A box let go in this minute is read as it stood when the minute began; one let go
      // before is no box.
      let view = null;
      const was = letGo.get(tag);
      if (was !== undefined) {
        if (was.minute === m) view = was;
        else letGo.delete(tag);
      }
      const box = boxes.get(tag);
      if (view === null && box !== undefined) view = viewOf(box, m);
      if (view === null || view.born >= m) return { ok: true, box: BOX_NONE, oldest: 1, next: 0, receipts: [], sessions: {} };
      // The receipts left before this minute began (they are in the order they were left).
      const first = view.receipts.findIndex((r) => r.seq > after);
      const got = first < 0 ? [] : view.receipts.slice(first, first + page);
      const sessions = {};
      for (const r of got) sessions[r.sid] ??= view.headers.get(r.sid).toString('base64');
      return {
        ok: true,
        box: view.id,
        oldest: view.oldest,
        next: got.length === 0 ? after : got[got.length - 1].seq,
        receipts: got.map((r) => ({ seq: r.seq, receipt: r.receipt.toString('base64') })),
        sessions,
      };
    },
  };
}
