// Quantum-resistant coin rules: the hash suite (docs/qr/QR-DESIGN.md, sections 3 and 4).
// One standard hash: SHA-384 (the SHA-512 function, 512-bit state, cut to 48 bytes), so a
// collision costs a quantum attacker about 2^128. No curve, no algebraic hash.
// A digest is SHA-384(domain byte || input). Every domain has its own byte and a fixed input
// length, so two domains or two layouts can never share a preimage.
import { createHash } from 'node:crypto';

export const QR_SUITE_ID = 'shear-qil1-sha384';
export const DIGEST_LEN = 48;
export const SECRET_LEN = 32;

// domain -> [domain byte, input length in bytes (null = any length)]
// Inputs of at most 110 bytes take one SHA-512 compression with the domain byte.
const SPEC = {
  sk: [0x01, 32],
  nk: [0x02, 48],
  div: [0x03, 36],
  addr: [0x04, 96],
  cm: [0x05, 184],
  nf: [0x06, 96],
  rho: [0x07, 97],
  node: [0x09, 96],
  emptyLeaf: [0x0a, 0],
  ct: [0x0b, 4873],
  tx: [0x0c, 396],
  book: [0x0d, null],
  dummy: [0x0e, 97],
  lockCm: [0x0f, 136],
  lockRho: [0x10, 97],
  lockTx: [0x11, 1118],
  batch: [0x12, null],
  asset: [0x13, null],
  claimKey: [0x14, 52],
  claimTag: [0x15, 48],
  shareCm: [0x16, 80],
  claimLeaf: [0x17, 56],
  claimNf: [0x18, 80],
  claimRho: [0x19, 1248],
  claimTx: [0x1a, 1452],
  bodyCore: [0x1b, null],
  bodyCt: [0x1c, null],
  bodyProof: [0x1d, null],
  bodyNode: [0x1e, 96],
  body: [0x1f, 560],
  header: [0x20, 128],
  lockLeaf: [0x21, 112],
  lockNf: [0x22, 96],
  rsvRho: [0x23, 97],
  rsvTx: [0x24, 455],
  ballotTag: [0x25, 104],
  coinbase: [0x26, 99],
  dag: [0x27, 96],
  dagNode: [0x28, 96],
  // A node of a proof's own Merkle trees (crypto/native/qr/binius-spend/src/main.rs).
  proofNode: [0x29, 96],
  // The next-body list a block names (R163): a count and the digests, in order.
  nextBody: [0x2a, null],
  // The share seats a block names (R163, SY-15 A): a count and the share ids, in order.
  seats: [0x2b, null],
  // The genesis allocation note, one domain each, over the 2,370-byte pay code.
  genesisRho: [0x2c, 2370],
  genesisR: [0x2d, 2370],
  genesisEph: [0x2e, 2370],
  genesisM: [0x2f, 2370],
  genesisSalt: [0x30, 2370],
  // The second ballot tag of a lock of 5.17 SHE (reserve_tx.js ballotTag): what ballotTag takes.
  ballotTag2: [0x31, 104],
  // A token's creator fingerprint (docs/qr/R09-QUILL-TOKEN-SPEC.md section 2.4, C-958): over the
  // creator secret (48) and the token's name as its length byte and the name padded with zeros to
  // 12 bytes. The chain keeps it in the token's registry entry; a later issuance proves knowledge
  // of the secret under it. Not used by any rule of the launch chain (no `issue` kind yet).
  tokenFp: [0x32, 61],
  // Wallet-only domains, 0xf0 and up: no chain rule and no proof uses them (owner rulings C-1068,
  // C-1069). The key that seals a note to its owner: both shared secrets (X25519 32, HQC-1 32),
  // the sender's one-time X25519 key, the HQC-1 ciphertext, the owner's X25519 and HQC-1 keys.
  noteKey: [0xf0, 32 + 32 + 32 + 4433 + 32 + 2241],
  // A wallet's delivery key pair of one index, from its seed: the X25519 secret and the HQC seed.
  deliverX: [0xf1, 36],
  deliverH: [0xf2, 36],
  // The fingerprint shown beside a payment code: over the whole code.
  payFp: [0xf3, 2370],
  // The blinding a wallet gives a lock commitment of its own: its nullifier key and the
  // commitment's rho (lock.js lockBlind). A wallet finds its locks again from its seed with it.
  lockBlind: [0xf4, 96],
  // The token creator phrase (R09 section 2.4, C-958, C-959; crypto/qr/token.js): its checksum
  // byte over the phrase's 32 bytes, the start of the stretch, and one round of the stretch (the
  // state and the round number).
  creatorSum: [0xf5, 32],
  creatorKey: [0xf6, 32],
  creatorStretch: [0xf7, 52],
  // The hash of a vortice's code as the wallet ships it (R09 section 2.7, C-954): the program id
  // and its files (wallet/tool/launchpad_code.mjs).
  vortCode: [0xf8, null],
};

export function domainByte(name) {
  if (!Object.hasOwn(SPEC, name)) throw new Error(`qr_domain:${name}`);
  return SPEC[name][0];
}

export function H(name, ...parts) {
  if (!Object.hasOwn(SPEC, name)) throw new Error(`qr_domain:${name}`);
  for (const p of parts) if (!Buffer.isBuffer(p)) throw new Error(`qr_hash_input:${name}`);
  const msg = Buffer.concat(parts);
  const [tag, want] = SPEC[name];
  if (want !== null && msg.length !== want) throw new Error(`qr_hash_len:${name}:${msg.length}`);
  return createHash('sha384').update(Buffer.from([tag])).update(msg).digest();
}

// A 48-byte digest: commitments, nullifiers, owner tags, tree nodes, derived keys.
export function need48(b, what) {
  if (!Buffer.isBuffer(b) || b.length !== DIGEST_LEN) throw new Error(`qr_bytes48:${what}`);
  return b;
}

// A 32-byte secret: the wallet seed and a note blind.
export function need32(b, what) {
  if (!Buffer.isBuffer(b) || b.length !== SECRET_LEN) throw new Error(`qr_bytes32:${what}`);
  return b;
}

export const U64_MAX = (1n << 64n) - 1n;

export function u64le(v, what = 'u64') {
  if (typeof v !== 'bigint' || v < 0n || v > U64_MAX) throw new Error(`qr_u64:${what}`);
  const b = Buffer.alloc(8);
  b.writeBigUInt64LE(v, 0);
  return b;
}

export function u32le(v, what = 'u32') {
  if (!Number.isInteger(v) || v < 0 || v > 0xffffffff) throw new Error(`qr_u32:${what}`);
  const b = Buffer.alloc(4);
  b.writeUInt32LE(v, 0);
  return b;
}
