// What the proof binary (crypto/native/qr/binius-spend) is built from (order C-1123 item 10;
// rulings C-914 row 13, C-974, C-975). It takes Binius64's proof system and nothing of its
// example programs: that crate was a dependency for two set-up functions of a few lines, and
// brought with it two GPL-3.0 crates, an elliptic curve, a web client and its TLS stack. The
// chain's proofs are SHA-384 and Binius64 alone: no curve is in the build.
// Reads the crate's manifest, lock file and source as text. Needs no build.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const CRATE = join(HERE, 'native', 'qr', 'binius-spend');
const read = (name) => readFileSync(join(CRATE, name), 'utf8');
// Manifest lines that are not comments.
const lines = (text) => text.split(/\r?\n/).filter((l) => !l.trim().startsWith('#'));
const locked = () => [...read('Cargo.lock').matchAll(/^name = "([^"]+)"$/gm)].map((m) => m[1]);

test('the proof binary does not depend on the Binius64 examples crate', () => {
  const manifest = lines(read('Cargo.toml')).join('\n');
  assert.equal(/binius-examples/.test(manifest), false, 'Cargo.toml names binius-examples');
  assert.equal(locked().includes('binius-examples'), false, 'Cargo.lock holds binius-examples');
  const code = read('src/main.rs').split(/\r?\n/).filter((l) => !l.trim().startsWith('//')).join('\n');
  assert.equal(/binius_examples/.test(code), false, 'src/main.rs uses binius_examples');
  // The two set-up functions it took from there are its own now, and say where they are from.
  assert.match(code, /fn setup_zk</);
  assert.match(code, /fn setup_zk_verifier</);
  assert.match(read('src/main.rs'), /Binius64[^\n]*crates\/examples\/src\/lib\.rs/);
});

test('no GPL crate, no elliptic curve, no web client and no TLS stack is in the proof binary\'s lock file', () => {
  const names = locked();
  assert.ok(names.includes('binius-verifier') && names.includes('binius-prover') && names.includes('sha2'), 'the lock file was read');
  const refused = [
    // GPL-3.0 (C-976).
    'ethsign', 'ethsign-crypto',
    // Elliptic curves and their parts.
    'k256', 'p256', 'elliptic-curve', 'primeorder', 'ecdsa', 'secp256k1', 'secp256k1-sys', 'curve25519-dalek', 'ed25519-dalek', 'ed25519-compact', 'bitcoin', 'bitcoin_hashes',
    // A web client and TLS.
    'ureq', 'rustls', 'rustls-webpki', 'webpki-roots', 'ring', 'aws-lc-rs', 'aws-lc-sys', 'jwt-simple',
  ];
  assert.deepEqual(names.filter((n) => refused.includes(n)), []);
});
