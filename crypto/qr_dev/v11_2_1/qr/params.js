// Quantum-resistant coin rules: the parameters the owner locked on 11 Dec 2026 after Stop Point 1
// (docs/qr/STOP-POINT-1.md, card Q10). Each is a consensus parameter.
import { H, need48 } from './suite.js';

// The spend proof: Binius64, ADMITv3's rules as a SHA-384 hash statement, zero-knowledge on, a
// 128-bit query target (the Binius64 pin ships 96; the 128-bit build changes that one constant),
// code rate 1/8, and the proof's own trees and transcript over SHA-384 as well (C-888; the pin
// ships SHA-256 for them). Measured at these settings: 462,736 bytes, prove 1.28 s on one
// thread and 0.68 s on four, verify 0.34 s (351,152 bytes, 0.68 s, 0.42 s and 0.33 s over
// SHA-256, same host).
export const SPEND_PROOF = Object.freeze({
  system: 'binius64',
  pin: '487127b4af96f5d0c0bf2c960fcd0c706ef13b11',
  statementHash: 'sha384',
  securityBits: 128,
  zeroKnowledge: true,
  logInvRate: 3,
});

// Units: 1 SHE is 10^11 rho (whitepaper, section 3). Every amount in the coin rules is in rho.
export const RHO_PER_SHE = 100_000_000_000n;

// The levy every transaction pays (whitepaper line 83; specs/law.md LEVY_CAP). The chain keeps
// the floor and the cap; the wallet picks the fee between them.
export const LEVY_FLOOR_RHO = 1n;
export const LEVY_CAP_RHO = RHO_PER_SHE / 1000n;

// Speeding up a waiting send (whitepaper sections 3 and 4; R99): a replacement raises the levy
// by at least 100 rho (Owner ruling SY-5 A, C-940: the figure of the 14 Dec ruling, the v12
// weight floor; QUILL's own levy floor, LEVY_FLOOR_RHO, stays 1 rho), and a send is replaced at
// most three times. A wallet offers larger raises above the minimum as the mempool fills.
// Mempool rules, not consensus: a block is valid or not whatever any mempool held.
export const REPLACE_MIN_RAISE_RHO = 100n;
export const REPLACE_MAX = 3;

// The hidden asset tag every note carries inside its commitment from genesis (whitepaper section
// 3, Confidential tokens). SHE is the first asset. The tag is never public.
export function assetTag(name) {
  const text = Buffer.from(String(name), 'utf8');
  if (typeof name !== 'string' || text.length < 1 || text.length > 64) throw new Error('qr_asset_name');
  return H('asset', Buffer.from([text.length]), text);
}
export const SHE_ASSET = assetTag('SHE');
// Until tokens exist every transaction moves SHE only, and its proof says so.
export const isShe = (asset) => Buffer.isBuffer(asset) && asset.equals(SHE_ASSET);

// Note delivery (ruling Q6; whitepaper section 3, point 4). Every note a transaction makes is
// delivered in one ciphertext of one fixed length, so no one can tell a note with a memo from a
// note without: the X25519 half and the HQC-1 half of the hybrid KEM, then the sealed note
// fields (value, asset, diversifier, r), a 256-byte memo slot (a length byte and up to 255 bytes,
// empty when unused) and the cipher's tag. The coin rules fix the length; they never open it.
export const MEMO_SLOT_BYTES = 256;
export const DELIVERY_PARTS = Object.freeze({ x25519: 32, hqc1: 4433, value: 8, asset: 48, d: 48, r: 32, memo: MEMO_SLOT_BYTES, tag: 16 });
export const DELIVERY_CT_BYTES = Object.values(DELIVERY_PARTS).reduce((a, b) => a + b, 0);
// The hash of one delivery ciphertext inside a transaction digest; refuses any other length.
export function ctHash(ct) {
  if (!Buffer.isBuffer(ct)) throw new Error('qr_tx_ct');
  if (ct.length !== DELIVERY_CT_BYTES) throw new Error('qr_tx_ct_len');
  return H('ct', ct);
}

// A Reserve lock is exactly one unit. Unit 0 is pi SHE (whitepaper section 10: 3.14159265358
// SHE); unit 1 is 5.17 SHE (owner ruling C-830). A holder locks multiples of either.
export const RESERVE_LOCK_UNITS = Object.freeze([314_159_265_358n, 517_000_000_000n]);
export const RESERVE_LOCK_RHO = RESERVE_LOCK_UNITS[0];
// The votes a lock of each unit has on a ballot (Owner ruling C-1125): one for pi SHE, two for
// 5.17 SHE. A vote does not show its lock's unit, so a lock of 5.17 SHE does not cast one
// ballot of weight two: it has two tags on a ballot, each counted as one vote (reserve_tx.js).
export const RESERVE_LOCK_VOTES = Object.freeze([1n, 2n]);
// The size of a unit in rho; any other unit number is refused.
export function lockUnitRho(unit) {
  if (!Number.isInteger(unit) || !Object.hasOwn(RESERVE_LOCK_UNITS, unit)) throw new Error('qr_lock_unit');
  return RESERVE_LOCK_UNITS[unit];
}

// A book id names one network and its genesis. Every transaction digest carries it, so a proof
// made for one book is not valid on another (specs/law.md: network name and genesis hash).
export function bookId(name, genesisHash) {
  const text = Buffer.from(String(name), 'utf8');
  if (typeof name !== 'string' || text.length < 1 || text.length > 64) throw new Error('qr_book_name');
  return H('book', Buffer.from([text.length]), text, need48(genesisHash, 'genesis'));
}

// The public networks. The genesis date is a config value, not a date in the code: it stays
// unset until the owner sets it, and a network without one has no genesis header and no book
// (block.js). genesisBits is the day-0 difficulty seed (17 bits, packed Q16.16, as in v12).
export const GENESIS_UNSET = Symbol('qr-genesis-unset');
const net = (name) => Object.freeze({ name, genesis: GENESIS_UNSET, genesisBits: 0x00110000 });
export const QR_NETWORKS = Object.freeze({ testnet: net('shear-testnet-q1'), mainnet: net('shear-mainnet-q1') });

// A genesis date is a whole UTC second written YYYY-MM-DDTHH:MM:SSZ, after these rules were written.
const GENESIS_DATE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/;
const GENESIS_EARLIEST_MS = Date.UTC(2026, 11, 12);
function genesisDateMs(date) {
  if (typeof date !== 'string' || !GENESIS_DATE.test(date)) throw new Error('qr_genesis_date');
  const ms = Date.parse(date);
  if (!Number.isSafeInteger(ms) || new Date(ms).toISOString() !== date.replace('Z', '.000Z') || ms < GENESIS_EARLIEST_MS) throw new Error('qr_genesis_date');
  return BigInt(ms);
}

// The network with its genesis date set. The listed network is not changed.
export function withGenesis(network, date) {
  genesisDateMs(date);
  return Object.freeze({ ...network, genesis: date });
}

// The genesis time in Unix milliseconds. An unset date is an error, never 0.
export function genesisTimeMs(network) {
  if (!network || network.genesis === GENESIS_UNSET || network.genesis === undefined) throw new Error('qr_genesis_unset');
  return genesisDateMs(network.genesis);
}

// The public testnet's genesis, pinned (Owner GO, card G; C-1165; the new start of 20 Dec 2026, C-1225): its header id, its time and
// the commitment of its one opening note. The three are public, and they are the three the
// wallet pins (wallet/lib/qr/qr_networks.dart; crypto/vectors/qr_networks.json holds the two
// to one value). The start-payment code is not here, and a node does not need it: the id is
// the header of the time, the day-0 bits and the note (block.js genesisHeaderOf), and a node
// checks that it is.
//
// Mainnet's genesis, pinned (Owner ruling D1, 20 Dec 2026): 2026-12-21T00:00:00Z at the day-0
// bits. Mainnet opens with no allocation (block.js), so its ledger opens empty and its pin has
// no opening note: the id is the header of the time and the bits alone.
const GENESIS_PIN = Object.freeze({
  testnet: Object.freeze({
    id: 'f39e539f915c74e6949a7aa16730d373c4781bc823ebc2863c027015356a1eec01d2645b5d108d555b6a261b2eafeabb',
    timeMs: 1797726300000n,
    note: 'd64c7c80545f8dcc95c8d32246d3e73f5e0702bfa22ea36e2e5ada0647fb7ccf777ebeb89c5308a58ed5fc28d2a99d9d',
  }),
  mainnet: Object.freeze({
    id: 'cd81cb4d46e7d662d032de67d477fcd47c639080c9a5c84c94256e977918983f1393ff8e4eb3fefe4ab00b1084a8d6ab',
    timeMs: 1797811200000n,
    note: null,
  }),
});

// The pinned genesis of a public network ('testnet' or 'mainnet'), or null while it has none:
// { name, id, bits, timeMs, note, book }; note is null for a network that opens with an empty
// ledger. The bytes are the caller's own.
export function pinnedGenesis(network) {
  if (typeof network !== 'string' || !Object.hasOwn(GENESIS_PIN, network)) throw new Error('qr_network');
  const pin = GENESIS_PIN[network];
  if (pin === null) return null;
  const { name, genesisBits } = QR_NETWORKS[network];
  const id = Buffer.from(pin.id, 'hex');
  return { name, id, bits: genesisBits, timeMs: pin.timeMs, note: pin.note === null ? null : Buffer.from(pin.note, 'hex'), book: bookId(name, id) };
}

// A block of a public network's chain, pinned (security audit #2): its height, its id and the
// work of the chain up to it (the sum of blockWork over its headers). A node of the network
// follows no chain with another block at that height (node.js checkpoint), and takes a body
// without its proofs only on a chain that holds it, with that work as the floor. Mainnet pins
// block 224, as all four public nodes served it on 21 Dec 2026, the block the wallet pins
// (wallet/lib/shear_checkpoint.dart); crypto/vectors/qr_mainnet_checkpoint.json holds headers 1
// to 224. The testnet pins none.
const CHECKPOINT_PIN = Object.freeze({
  testnet: null,
  mainnet: Object.freeze({
    height: 224,
    id: 'b49892d72141c0521c916f6e041d43ab6b3f2dbe11ed7b93f9618116832edec178b5b6949065e0c473008a66dff2dd83',
    work: 1374003n,
  }),
});

// The pinned block of a public network ('testnet' or 'mainnet'), or null while it has none:
// { height, id, work }. The bytes are the caller's own.
export function pinnedCheckpoint(network) {
  if (typeof network !== 'string' || !Object.hasOwn(CHECKPOINT_PIN, network)) throw new Error('qr_network');
  const pin = CHECKPOINT_PIN[network];
  if (pin === null) return null;
  return { height: pin.height, id: Buffer.from(pin.id, 'hex'), work: pin.work };
}

// The developer network (regtest) of the quantum-resistant rules. It has no genesis header of
// its own: its book names the empty leaf as its genesis hash, its chain starts at 6 bits (64
// hashes a block), and a developer picks the genesis time when a chain is started.
export const QR_REGTEST_NAME = 'shear-regtest-q1';
export const QR_REGTEST_BOOK = bookId(QR_REGTEST_NAME, H('emptyLeaf'));
export const QR_REGTEST = Object.freeze({ name: QR_REGTEST_NAME, genesisId: H('emptyLeaf'), genesisBits: 0x00060000 });

// The most bytes a fresh block may carry (C-808: sized from the measured proofs; C-819: 48 MiB).
export const MAX_FRESH_BLOCK_BYTES = 48 * 1024 * 1024;

export function freshBlockBytesOk(bytes) {
  return Number.isSafeInteger(bytes) && bytes >= 0 && bytes <= MAX_FRESH_BLOCK_BYTES;
}

// Under the ceiling a block may be at most twice the median of the last 100 block sizes (owner
// ruling C-829): the median is never below a 6 MiB floor, and blocks before genesis count as
// empty. Above the median a block pays a size penalty (payout.js).
export const SIZE_MEDIAN_BLOCKS = 100;
export const SIZE_FLOOR_BYTES = 6 * 1024 * 1024;
export const SIZE_GROWTH = 2;
export function sizeMedian(sizes) {
  const last = sizes.slice(-SIZE_MEDIAN_BLOCKS);
  while (last.length < SIZE_MEDIAN_BLOCKS) last.push(0);
  last.sort((a, b) => a - b);
  return Math.max(last[SIZE_MEDIAN_BLOCKS / 2], SIZE_FLOOR_BYTES);
}
