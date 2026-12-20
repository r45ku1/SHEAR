/**
 * Runtime scratch for tests. ownTemp() records a path from mkdtemp under
 * os.tmpdir(). The test file removes it with after(() => sweepOwnedTemps())
 * or a finally that calls sweepOwnedTemps(), so the path is removed on pass
 * and on fail. A script that calls process.exit() registers sweepOwnedTemps
 * on the exit event, because process.exit skips finally.
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const owned = [];
// PROT9-2: set by keepOwnedTemps; the exit hook then keeps the key folder too.
let keepAll = false;
let keyFolder = '';

// A test datadir's book.seal key is written outside the datadir, in
// SHEAR_SEAL_KEY_DIR, else under the home folder (node/src/book_seal_key.js).
// Every test process that uses this scratch keeps those keys in scratch too:
// a folder of its own, removed when the process exits. Children inherit it.
// A test that names its own folder keeps it.
if (!String(process.env.SHEAR_SEAL_KEY_DIR || '').trim()) {
  const keys = fs.mkdtempSync(path.join(os.tmpdir(), 'shear-test-seal-keys-'));
  process.env.SHEAR_SEAL_KEY_DIR = keys;
  keyFolder = keys;
  process.on('exit', () => {
    if (keepAll) return;
    try {
      fs.rmSync(keys, { recursive: true, force: true, maxRetries: 3 });
    } catch {
      /* a leftover stays for the guard to see */
    }
  });
}

export function ownTemp(p) {
  if (typeof p === 'string' && p.length > 0) owned.push(p);
  return p;
}

/**
 * PROT9-2: a red whose state must be read (a node booted on its kept datadir) keeps every scratch
 * folder of this process: the owned temps, and the seal key folder their datadirs' book.seal keys
 * sit in (without it the node writes a new key and every MAC fails). Returns the kept folders; a
 * caller logs their names only, never the paths.
 */
export function keepOwnedTemps() {
  keepAll = true;
  const kept = owned.splice(0, owned.length);
  return keyFolder ? [...kept, keyFolder] : kept;
}

export function sweepOwnedTemps() {
  if (keepAll) return;
  const batch = owned.splice(0, owned.length);
  for (const p of batch) {
    try {
      fs.rmSync(p, { recursive: true, force: true, maxRetries: 3 });
    } catch {
      /* a leftover stays for the guard to see */
    }
  }
}
