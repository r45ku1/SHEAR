// How long a ShearHash takes with its key kept, with a new key, and made anew (pow.js
// hashAnew: one key set-up and one hash, whatever is kept; before the first of them on a
// backend two headers of keys drawn there are hashed, to time a set-up), for each backend
// this machine has.
// The figures in QR-DESIGN section 34 come from this. It hashes for a second or so: run it
// on a test host, not beside a miner.
//   node crypto/qr_dev/time_hash_anew.mjs [log]
// One line of JSON for each backend, printed, and added to the file `log` when one is named.
import { appendFileSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { setHashBackend, hashBackendName, hashBackendKind, shearHash, hashKeyBuilds } from '../shear_hash.js';
import { shearHashPow } from '../qr/pow.js';
import { HASH_ANEW } from '../qr/ledger.js';

const anew = shearHashPow[HASH_ANEW];
const log = process.argv[2];
const RUNS = 8;
const ms = (f) => {
  const from = process.hrtime.bigint();
  f();
  return Number(process.hrtime.bigint() - from) / 1e6;
};
const stat = (times) => {
  times.sort((a, b) => a - b);
  return { min: times[0].toFixed(1), median: times[times.length >> 1].toFixed(1), max: times.at(-1).toFixed(1) };
};
const timed = (f) => stat(Array.from({ length: RUNS }, () => ms(f)));

for (const backend of ['interpreter', 'jit']) {
  setHashBackend(backend);
  const header = randomBytes(128);
  shearHash(header);
  const sameKeyHash = timed(() => shearHash(header));
  const newKeyHash = timed(() => shearHash(randomBytes(128)));
  const builds = hashKeyBuilds();
  const hashAnew = timed(() => anew(header));
  const line = JSON.stringify({ backend: hashBackendName(), kind: hashBackendKind(), sameKeyHash, newKeyHash, hashAnew, keyBuildsPerAnew: (hashKeyBuilds() - builds) / RUNS });
  console.log(line);
  if (log) appendFileSync(log, `${line}\n`);
}
