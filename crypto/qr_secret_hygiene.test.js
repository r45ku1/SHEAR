// Secrets that leave use are wiped, and the HQC module is loaded from one place (C-853 item
// 12). What can be watched is watched: every wipe of a buffer in this process, and what module
// a node loads. What is on a native stack cannot be watched from here; for the C and Rust
// sources this test reads the text, so that a wipe taken out again does not pass unseen.
import test from 'node:test';
import assert from 'node:assert/strict';
import { hkdfSync, randomBytes } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { readFileSync, mkdirSync, writeFileSync, copyFileSync, rmSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, join } from 'node:path';

import { LinkEnd, linkKeys } from './qr/link.js';
import { hqcKeygen, hqcKeygenFrom, hqcEncaps, hqcEncapsFrom, hqcDecaps } from './qr/hqc.js';
import { QR_REGTEST_BOOK as BOOK } from './qr/params.js';

const here = dirname(fileURLToPath(import.meta.url));
const WORK = join(process.env.QUILL_WORK_DIR ?? here, `.qr-hygiene-${process.pid}`);
test.after(() => rmSync(WORK, { recursive: true, force: true }));

// Every buffer that held something and was wiped while `run` ran, as it was before the wipe.
function wipes(run) {
  const seen = [];
  const { fill } = Buffer.prototype;
  Buffer.prototype.fill = function watched(...args) {
    if (args.length === 1 && args[0] === 0 && this.some((b) => b !== 0)) seen.push(Buffer.from(this));
    return fill.apply(this, args);
  };
  try {
    run();
  } finally {
    Buffer.prototype.fill = fill;
  }
  return seen;
}
const has = (list, bytes) => list.some((b) => b.equals(bytes));

test('the link wipes the key material it has done with: what its keys were made from, and each key it renews', () => {
  const [x, hqc, transcript] = [randomBytes(32), randomBytes(32), randomBytes(48)];
  const okm = Buffer.from(hkdfSync('sha384', Buffer.concat([x, hqc]), transcript, Buffer.from('QUILL link v1 keys', 'ascii'), 112));
  let keys;
  const made = wipes(() => { keys = linkKeys({ x25519: Buffer.from(x), hqc: Buffer.from(hqc), transcript }); });
  // The two secrets side by side, and all the bytes drawn from them: wiped. The keys given
  // are their own bytes, and whole.
  assert.ok(has(made, Buffer.concat([x, hqc])), 'the secrets side by side');
  assert.ok(has(made, okm), 'the bytes the keys were cut from');
  assert.deepEqual([keys.toResponder, keys.toInitiator, keys.sessionId], [okm.subarray(0, 32), okm.subarray(32, 64), okm.subarray(64)]);

  // A key that is renewed: the old one is wiped at both ends, sender and receiver.
  const i = new LinkEnd({ role: 'initiator', book: BOOK, rekeyFrames: 2 });
  const r = new LinkEnd({ role: 'responder', book: BOOK, rekeyFrames: 2 });
  const toI = r.feed(i.start()).send;
  const toR = toI.flatMap((bytes) => i.feed(bytes).send);
  for (const bytes of toR) r.feed(bytes);
  assert.deepEqual([i.open, r.open], [true, true]);
  const renewed = wipes(() => {
    for (let n = 0; n < 4; n++) assert.equal(r.feed(i.seal(Buffer.from(`frame ${n}`))).frames.length, 1);
  });
  assert.deepEqual([i.rekeys.out, r.rekeys.in], [2, 2]);
  const old = renewed.filter((b) => b.length === 32);
  assert.equal(old.length, 4);
  // Each old key twice (once at each end), and the two renewals had different keys.
  const distinct = new Set(old.map((b) => b.toString('hex')));
  assert.equal(distinct.size, 2);
  for (const k of distinct) assert.equal(old.filter((b) => b.toString('hex') === k).length, 2);
});

test('the HQC module is the one beside the code: nothing in the environment names another, and its folder may have any name', () => {
  mkdirSync(WORK, { recursive: true, mode: 0o700 });
  const run = (dir, env) => spawnSync(process.execPath, ['--input-type=module', '-e', `
    const m = await import(${JSON.stringify(pathToFileURL(join(dir, 'qr', 'hqc.js')).href)});
    const made = m.hqcKeygenFrom(Buffer.alloc(32, 7));
    console.log(String(made.publicKey.length ?? made.publicKey));
  `], { env: { ...process.env, ...env }, encoding: 'utf8', timeout: 60_000 });
  // A file that stands in for the module, and would hand out a key of its maker's choosing.
  const other = join(WORK, 'other.cjs');
  writeFileSync(other, 'module.exports = { keygen: () => ({ publicKey: "not the module", secretKey: "" }) };\n');
  const named = run(here, { QUILL_HQC_ADDON: other });
  assert.equal(named.stdout.trim(), '2241', named.stderr);
  // The code and its module in a folder whose name has a space and a percent sign in it.
  const odd = join(WORK, 'a folder 100%');
  mkdirSync(join(odd, 'qr'), { recursive: true });
  mkdirSync(join(odd, 'native', 'qr', 'hqc'), { recursive: true });
  copyFileSync(join(here, 'qr', 'hqc.js'), join(odd, 'qr', 'hqc.js'));
  copyFileSync(join(here, 'native', 'qr', 'hqc', 'shearhqc.node'), join(odd, 'native', 'qr', 'hqc', 'shearhqc.node'));
  const moved = run(odd, {});
  assert.equal(moved.stdout.trim(), '2241', moved.stderr);
  assert.equal(/process\.env/.test(readFileSync(join(here, 'qr', 'hqc.js'), 'utf8')), false);
});

test('the native HQC code wipes every secret it held: the C file on each way out, the Rust file by type', () => {
  const c = readFileSync(join(here, 'native', 'qr', 'hqc', 'hqc_napi.c'), 'utf8');
  // No plain memset (a compiler may drop one that is the last use of a buffer): one wipe that
  // it may not drop.
  assert.equal(/\bmemset\s*\(/.test(c), false);
  assert.match(c, /static void wipe\(void \*p, size_t n\) \{\s*volatile uint8_t \*v = \(volatile uint8_t \*\)p;\s*while \(n--\) \*v\+\+ = 0;\s*\}/);
  // Each function has one way out after its secret is declared, and wipes it before.
  const secrets = { keygen_fn: ['sk'], encaps_fn: ['ss'], decaps_fn: ['ss'] };
  for (const [name, held] of Object.entries(secrets)) {
    const body = c.slice(c.indexOf(`static napi_value ${name}(`), c.indexOf('\n}\n', c.indexOf(`static napi_value ${name}(`)));
    for (const s of held) {
      const after = body.slice(body.search(new RegExp(`uint8_t [^;]*\\b${s}\\[`)));
      const outs = after.match(/\breturn\b/g) ?? [];
      assert.equal(outs.length, 1, `${name}: one way out once ${s} is held`);
      assert.ok(after.indexOf(`wipe(${s}, sizeof ${s});`) >= 0 && after.indexOf(`wipe(${s}, sizeof ${s});`) < after.search(/\breturn\b/), `${name} wipes ${s}`);
    }
  }
  const rust = readFileSync(join(here, 'native', 'qr', 'hqc', 'src', 'lib.rs'), 'utf8');
  const code = rust.slice(0, rust.indexOf('#[cfg(test)]'));
  assert.match(code, /use zeroize::Zeroizing;/);
  // A secret key, a shared secret, and the caller's seed, message and secret key as copied
  // in: none of them in a plain array.
  for (const plain of [/=\s*\[0u8; SECRET_KEY\]/, /=\s*\[0u8; SHARED_SECRET\]/, /=\s*unsafe \{ \*\(seed as/, /=\s*unsafe \{ \*\(m as/, /=\s*unsafe \{ \*\(sk as/]) assert.equal(plain.test(code), false, String(plain));
  assert.equal((code.match(/Zeroizing::new\(/g) ?? []).length, 6);
  assert.match(readFileSync(join(here, 'native', 'qr', 'hqc', 'Cargo.toml'), 'utf8'), /\nzeroize = \{ version = "=1\.9\.2", default-features = false \}\n/);
});

test('what a fresh HQC key pair and a fresh ciphertext were drawn from is wiped: the seed of the keys, and the message the secret is made from', () => {
  // The seed gives the secret key again, and the message gives the shared secret again
  // (with the salt, which the ciphertext carries in the open). Neither is left in memory
  // once the native module has used it (C-854 item 4).
  let pair = null;
  const drawn = wipes(() => { pair = hqcKeygen(); });
  assert.deepEqual(drawn.map((b) => b.length), [32]);
  assert.deepEqual(hqcKeygenFrom(drawn[0]), pair);

  let sent = null;
  const used = wipes(() => { sent = hqcEncaps(pair.publicKey); });
  assert.deepEqual(used.map((b) => b.length), [16]);
  const salt = sent.ciphertext.subarray(sent.ciphertext.length - 16);
  assert.deepEqual(hqcEncapsFrom(pair.publicKey, used[0], Buffer.from(salt)), sent);
  assert.deepEqual(hqcDecaps(pair.secretKey, sent.ciphertext), sent.secret);
  // What is given back is whole: wiping what it was drawn from took nothing from it.
  assert.equal(sent.secret.some((b) => b !== 0) && pair.secretKey.some((b) => b !== 0), true);
});
