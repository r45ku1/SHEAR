// ShearK-Miner on a pool: leaving each share's receipt for the wallet (Owner ruling C-1174;
// crypto/qr/share_pickup.js, pool/src/shear_box.js).
//
// The miner is given the wallet's pickup key, which is public, and holds nothing else of the
// wallet. One run is one session: a fresh session key, sealed to the pickup key, sent with the
// first receipt. For each share the pool takes, its answer carries a one-time token; the miner
// seals the share's secret and commitment under the session key and leaves them at the pool
// with that token. The pool cannot open them. The shares file is written first, as ever, and
// holds every secret whether or not the receipt arrives: a receipt that cannot be left is told
// and never stops or slows the mining.
//
// A pool that cannot be reached, or cannot take a receipt now, is tried again, with a longer
// wait each time, for as long as the token lives. When the miner is stopped, the receipts on
// their way are given one last try before it ends (drain).
import { pickupSession, sealReceipt } from '../../crypto/qr/share_pickup.js';
import { pickupApi } from './config.js';

export const UPLOAD_MS = 10_000;
export const RETRY_FIRST_MS = 5_000;
export const RETRY_MAX_MS = 60_000;
// How long a receipt is tried for: under the ten minutes a pool keeps its token.
export const TOKEN_LIFE_MS = 540_000;
const TOKEN = /^[0-9a-f]{32}$/;
const REASON = /^[a-z0-9_]{1,40}$/;

// One POST of JSON: { status, body } with the answer's JSON (or null), or it throws.
async function postJson(url, body, ms) {
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
    redirect: 'error',
    signal: AbortSignal.timeout(ms),
  });
  let answer = null;
  try {
    answer = await res.json();
  } catch {
    answer = null;
  }
  return { status: res.status, body: answer };
}

// to: the wallet's pickup key ({ xPublic, hqcPublic }). api: the origin receipts go to.
// worker: the worker name the miner logs in with. post, clock: for tests.
// onEvent({ type: 'receipt' }) for one that was left; ({ type: 'receipt_retry', reason }) for
// one that will be tried again; ({ type: 'receipt_failed', reason }) for one that was given
// up. No event holds a secret, a commitment, a token or the pickup key.
// Returns { accepted({ s, commitment, reply }), drain(ms), stats }: accepted is poolMiner's
// onAccepted; drain gives every receipt on its way one last try and waits for them, ms at most.
export function pickupUploader({
  to, api, worker, post = postJson, timeoutMs = UPLOAD_MS, retryMs = RETRY_FIRST_MS, retryMaxMs = RETRY_MAX_MS, tokenMs = TOKEN_LIFE_MS,
  clock = () => Date.now(), onEvent = () => {},
}) {
  const origin = pickupApi(api);
  if (origin === null) throw new Error('sheark_pickup_api');
  const url = `${origin}/api/miner/${encodeURIComponent(worker)}/receipts`;
  const session = pickupSession(to);
  const header = session.header.toString('base64');
  let seq = 0;
  // Whether the pool is known to hold this session's header.
  let held = false;
  let closing = false;
  const pending = new Set();
  const wakers = new Set();
  const stats = { left: 0, failed: 0, retries: 0 };
  const failed = (reason) => {
    stats.failed += 1;
    onEvent({ type: 'receipt_failed', reason });
  };
  // A wait that drain cuts short.
  const wait = (ms) => new Promise((resolve) => {
    if (closing) {
      resolve();
      return;
    }
    const done = () => {
      clearTimeout(timer);
      wakers.delete(done);
      resolve();
    };
    const timer = setTimeout(done, ms);
    wakers.add(done);
  });

  async function leave(token, receipt, since) {
    let withHeader = !held;
    let delay = retryMs;
    for (;;) {
      let res = null;
      let reason = 'pool_unreached';
      try {
        res = await post(url, withHeader ? { token, receipt, session: header } : { token, receipt }, timeoutMs);
      } catch {
        res = null;
      }
      if (res !== null) {
        if (res.status === 200 && res.body?.ok === true) {
          held = true;
          stats.left += 1;
          onEvent({ type: 'receipt' });
          return;
        }
        reason = typeof res.body?.reason === 'string' && REASON.test(res.body.reason) ? res.body.reason : `http_${res.status}`;
        // The pool started again and lost the header: the token is not used up, so once more with it.
        if (reason === 'receipt_session' && !withHeader) {
          held = false;
          withHeader = true;
          continue;
        }
        // Refused for what it is: trying again would get the same answer.
        if (res.status < 500 && res.status !== 429) {
          failed(reason);
          return;
        }
      }
      // Not reached, or not taken now: again, while the token lives and the miner runs.
      if (closing || clock() + delay - since > tokenMs) {
        failed(reason);
        return;
      }
      stats.retries += 1;
      onEvent({ type: 'receipt_retry', reason });
      await wait(delay);
      delay = Math.min(delay * 2, retryMaxMs);
      withHeader = withHeader || !held;
    }
  }

  return {
    stats,
    accepted({ s, commitment, reply }) {
      const token = reply?.receipt;
      // A pool that keeps no boxes gives no token: there is nowhere to leave a receipt.
      if (typeof token !== 'string' || !TOKEN.test(token)) return Promise.resolve();
      const receipt = sealReceipt({ key: session.key, sid: session.sid, seq, s, commitment }).toString('base64');
      seq += 1;
      const going = leave(token, receipt, clock()).catch(() => failed('sheark_pickup_fault'));
      pending.add(going);
      going.finally(() => pending.delete(going));
      return going;
    },
    async drain(ms = UPLOAD_MS) {
      closing = true;
      for (const wake of [...wakers]) wake();
      let timer;
      await Promise.race([Promise.allSettled([...pending]), new Promise((r) => { timer = setTimeout(r, ms); })]);
      clearTimeout(timer);
    },
  };
}
