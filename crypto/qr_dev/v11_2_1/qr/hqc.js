// HQC-1, the code-based half of the hybrid key exchange (X25519 plus HQC: roadmap R164, rulings
// C-851 and C-852; note delivery uses the same scheme, QR-DESIGN section 7). The scheme itself
// is the native module built from crypto/native/qr/hqc (the RustCrypto `hqc-kem` crate, FIPS
// 207 draft, pinned). There is no other implementation behind it: without the module nothing
// here works, and nothing pretends to.
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';

export const HQC1 = Object.freeze({ publicKey: 2241, secretKey: 2321, ciphertext: 4433, sharedSecret: 32 });
const SEED = 32;
const MESSAGE = 16;
const SALT = 16;

let native = null;
function hqc() {
  if (native) return native;
  // The module beside this code, and no other: nothing outside the code names the file a
  // node takes its key exchange from. (A file path, not a URL's: the folder may have a space
  // or a percent sign in its name, and a drive letter on Windows.)
  const path = fileURLToPath(new URL('../native/qr/hqc/shearhqc.node', import.meta.url));
  try {
    native = createRequire(import.meta.url)(path);
  } catch {
    throw new Error('qr_hqc_missing');
  }
  return native;
}

// Whether the HQC library loads: a program checks it at its start, since no link can be made
// without it.
export function hqcAvailable() {
  try {
    hqc();
    return true;
  } catch {
    return false;
  }
}

const whole = (b, len) => {
  if (!Buffer.isBuffer(b) || b.length !== len) throw new Error('qr_hqc_len');
  return b;
};

// A key pair from a 32-byte seed, and a ciphertext from a 16-byte message and a 16-byte salt:
// the scheme as a function of its randomness. The known-answer test uses these; a key exchange
// uses the two below, which draw from the system.
export function hqcKeygenFrom(seed) {
  return hqc().keygen(whole(seed, SEED));
}
export function hqcEncapsFrom(publicKey, m, salt) {
  return hqc().encaps(whole(publicKey, HQC1.publicKey), whole(m, MESSAGE), whole(salt, SALT));
}

// A fresh key pair: { publicKey, secretKey }. The seed gives the secret key again: it is
// wiped once the pair is made, or could not be.
export function hqcKeygen() {
  const seed = randomBytes(SEED);
  try {
    return hqcKeygenFrom(seed);
  } finally {
    seed.fill(0);
  }
}
// A fresh ciphertext to a public key and the secret it carries: { ciphertext, secret }.
// The message gives the secret again: it is wiped once the ciphertext is made, or could not
// be. (The salt is no secret: the ciphertext carries it.)
export function hqcEncaps(publicKey) {
  whole(publicKey, HQC1.publicKey);
  const message = randomBytes(MESSAGE);
  try {
    return hqcEncapsFrom(publicKey, message, randomBytes(SALT));
  } finally {
    message.fill(0);
  }
}
// The secret a ciphertext carries to this key. A ciphertext made to another key, or changed on
// the way, opens to another secret, never to an error: that is the scheme's rule.
export function hqcDecaps(secretKey, ciphertext) {
  return hqc().decaps(whole(secretKey, HQC1.secretKey), whole(ciphertext, HQC1.ciphertext));
}
