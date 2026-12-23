# Quantum-resistant Shear: design note (draft Q1)

Status: design and first build slice on branch `claude/qr-shear`, base `feat/shear-testnet-v12` at
`02668a333a03bcf5af0a69767056222059fc25a8`. Held for evaluation. Nothing here is pinned, pushed or
merged. Every choice marked CARD was an owner decision; section 13 lists the rulings of
10 Dec 2026, and the text below follows them.

This branch is kept apart from combined-1120. It adds new files and a new book; it does not edit
the ADMITv3 path.

## 1. Goal and hard rules

A Shear whose every consensus rule and every privacy property holds against a quantum attacker,
launched from genesis, with a testnet period first.

Rules carried over unchanged:

- The whitepaper's privacy goal: hidden amounts, hidden sender, hidden receiver.
- Full-membership privacy: every spend hides among every note on the chain, spent ones included.
  No rings, decoys, buckets, sampled subsets or epochs.
- No lattice schemes. No trusted setup. No Cairo in consensus.
- No premine, dev fee or coinbase tax. CPU mining.
- No hard fork after mainnet, so everything below must be in the genesis rules.

## 2. What a quantum attacker breaks today

Every item is replaced on this branch (file inventory: `docs/r70-pq-genesis-plan.md`, section B).

| Today (v12) | Broken by Shor | Replacement here |
| --- | --- | --- |
| Pedersen note commitment on ristretto255 | binding and hiding | hash commitment |
| Range proof (per-bit OR proof, 14,433 B per output) | soundness | range check inside the spend proof |
| FS-1 membership and spend proof on Selene/Helios (ADMITv3) | soundness and privacy | hash-based zero-knowledge proof over a hash tree |
| Spend tag (ristretto key image) | linkable, forgeable | hash nullifier |
| Ed25519 spend, lock-owner, mine-base and login signatures | forgery | knowledge of a hash preimage, proven inside the spend proof |
| X25519 scan key and ristretto note wrap | harvest now, decrypt later | code-based KEM (HQC) plus a symmetric cipher |
| secp256k1 EIP-712 (pool withdraw, already refused) | forgery | removed |

Not broken, kept: ShearHash-v3 proof of work (RandomX light), SHA-256 and SHA-512 header and key
hashing, ASERT, the emission schedule, DINS, the levy.

## 3. Assumptions

The whole design rests on three things only:

1. One standard hash function, modelled as a random oracle: SHA-384, which is the SHA-512
   function cut to 48 bytes (rulings Q1b and Q2).
2. HQC for the confidentiality of note delivery only. A break of HQC opens note contents to the
   breaker; it cannot forge, inflate or double-spend.
3. The proof-of-work function.

No algebraic hash (Poseidon2, Rescue, Tip5) is used for anything the chain keeps forever. Reason:
Poseidon2 took new attacks on reduced instances in 2026 and Ethereum dropped Poseidon for its base
layer in August 2026; with no hard fork after mainnet, a later break of an algebraic hash would be
undetectable inflation with no repair path.

## 4. Coins

Every hash is SHA-384 over one domain byte followed by a fixed-length input. `||` is
concatenation. Digests are 48 bytes, so a collision costs a quantum attacker about 2^128.
BLAKE3 was measured first but has a 256-bit state, so a wider BLAKE3 digest adds no collision
strength; the owner ruled the wide-state standard hash.

Keys, from the wallet seed:

- `sk`: 48-byte spend secret, derived from the 32-byte seed.
- `nk = H_nk(sk)`: nullifier key. A view-only wallet holds `nk` and the KEM secret; it cannot spend.
- `d`: 48-byte diversifier, one per address.
- `addr = H_addr(nk || d)`: the 48-byte owner tag inside a note. Two addresses of one wallet are
  unlinkable.
- KEM key pair for note delivery (section 7).

Payment code (off chain): version, `addr`, KEM public key.

Note: `(value u64, addr, rho, r)` with a 32-byte random blind `r`.

- Commitment: `cm = H_cm(value_le8 || addr || rho || r)`.
- `rho` is public and unique: for output `i` of a transaction, `rho = H_rho(nf_0 || nf_1 || i)`;
  for coinbase output `i` at height `h`, `rho = H_rho_cb(h || i)`. Uniqueness of nullifiers gives
  uniqueness of `rho`, which closes the same-nullifier ("faerie gold") attack.
- Nullifier: `nf = H_nf(nk || rho)`. The sender does not know `nk`, so the sender cannot see when
  the note is spent.

Note set: one append-only binary hash tree of every commitment, depth 40 (about 1.1e12 notes),
node `H_node(left || right)`, empty leaves a fixed constant. Notes join in block, transaction,
output order. The root after each block is in the header. Spent notes stay in the tree.

Spent set: the set of nullifiers. A repeated nullifier is a double spend.

## 5. The spend statement

One zero-knowledge proof per transaction. Shape is uniform: 2 inputs, 2 outputs (ruling Q5). A dummy
input has value 0 and skips the membership check; its nullifier is still unique.

Public: anchor root, `nf_0`, `nf_1`, `cm_out_0`, `cm_out_1`, fee, transaction digest.

The proof shows knowledge of secrets such that, for each input: `nk = H_nk(sk)`,
`addr = H_addr(nk || d)`, `cm = H_cm(value || addr || rho || r)`, `cm` is a leaf under the anchor
root (or the input is a dummy with value 0), `nf = H_nf(nk || rho)`; for each output:
`cm_out = H_cm(value || addr || rho_i || r)` with the public `rho_i`; every value is below 2^64;
and `in_0 + in_1 = out_0 + out_1 + fee` over the integers.

Spend authorisation is knowledge of `sk` inside the proof. The proof is bound to the transaction
digest through its transcript. There is no signature anywhere in consensus.

Hash work in SHA-512 compressions: a tree node, `nk`, `addr` and `nf` take one each (inputs of at
most 110 bytes), a note commitment takes two. That is 45 per input and 2 per output, 94 in all,
padded to 128.

## 6. Proof system

Rulings Q3 and Q4: Plonky3, hand-written circuit, binary-field path (multilinear STARK with the
folding commitment), proven (not conjectured) soundness of at least 100 bits, zero-knowledge on.
The proof's own Merkle trees and transcript use the same SHA-384 so the chain keeps one hash
assumption; this makes each opened path 1.5 times larger than in the BLAKE3 runs below.

As built (owner ruling C-888: "move the Binius64 proof transcript from SHA-256 to SHA-384";
C-899). The Binius64 pin ships SHA-256 for both, and until C-899 the prover and the checker
ran on it. Now, in `crypto/native/qr/binius-spend/src/main.rs`: a leaf of a proof's trees is
SHA-384 of the leaf's values, a node is SHA-384(0x29 || left || right) (the `proofNode`
domain of `crypto/qr/suite.js`; one SHA-512 compression), and the transcript the challenges
are drawn from is the pin's hash challenger over SHA-384. `verify` and `verify-block` take
SHA-384 and no other hash; a proof whose transcript, trees or both are SHA-256 is refused,
alone, in a block and by a node (`circuit.test.mjs`, `regtest_e2e.test.mjs`). The pin's
prover holds tree nodes in a buffer pool that takes only elements whose size is a power of
two, and a SHA-384 digest is 48 bytes: `binius64-digest48.patch`, the second patch on the
pin, lets any other size through unpooled (a plain allocation, as the pin's own global
allocator gives). The pin's 128-bit field word compares with SSE4.1 PTEST and interleaves
with SSSE3 PSHUFB and asks the CPU nothing first; `binius64-baseline.patch`, the third patch,
does both in SSE2, so the prover and the verifier run on any x86-64 CPU. The pin works out the
number of FRI test queries in floating point with the platform's `log2`; `binius64-queries.patch`,
the fourth patch, puts the same counts in a fixed table (309, 189, 155 and 141 queries at rates
1/2, 1/4, 1/8 and 1/16, 128 bits) and refuses any other rate, so a number every verifier must agree
on does not rest on a maths library. The pin has batched SHA-256 kernels (SHA-NI) and none for SHA-512; the
SHA-384 trees are hashed one message at a time by the `sha2` crate. What the move costs,
same host (AMD EPYC-Milan), same inputs, the middle one of three runs, fresh verifier
process:

| Shape | Proof bytes, SHA-256 | Proof bytes, SHA-384 | Prove, 1 thread | Prove, 4 threads | Verify, 1 thread |
|---|---|---|---|---|---|
| spend (and each Reserve shape) | 351,152 | 462,736 | 0.68 s to 1.28 s | 0.42 s to 0.68 s | 0.33 s to 0.34 s |
| lock (16 slots) | 356,176 | 470,240 | 0.82 s to 1.59 s | 0.48 s to 0.81 s | 0.35 s to 0.35 s |
| batch of 2 | 356,224 | 470,288 | 0.84 s to 1.61 s | 0.48 s to 0.82 s | 0.35 s to 0.36 s |
| batch of 3 | 386,080 | 508,336 | 1.16 s to 2.35 s | 0.62 s to 1.12 s | 0.38 s to 0.38 s |
| batch of 5 | 420,976 | 550,672 | 1.81 s to 3.82 s | 0.89 s to 1.77 s | 0.44 s to 0.44 s |
| batch of 8 | 421,024 | 550,720 | 1.93 s to 3.94 s | 0.94 s to 1.84 s | 0.48 s to 0.49 s |
| claim (8 shares) | 386,128 | 508,384 | 1.20 s to 2.39 s | 0.64 s to 1.14 s | 0.40 s to 0.41 s |

A proof is 1.31 to 1.32 times the size (owner ruling C-900: "proofs moving to 462736 is
ok"), proving takes 1.9 to 2.1 times as long on one thread and 1.6 to 2.0 times on four, and
checking is within 4% of what it was. The sizes the coin rules count
(`REFERENCE_*_PROOF_BYTES`) are the SHA-384 ones, and no proof is larger than 655,360 bytes
(`BINIUS_MAX_PROOF_BYTES`; 524,288 before). Every size and time elsewhere in this document
and in STOP-POINT-1.md that was measured before C-899 is of the SHA-256 build. Not moved:
the aggregation probe's inner proof (C-819), which the pin's recursion
circuit checks and which is written for the pin's SHA-256 trees and transcript; an aggregate
for the chain needs that circuit over SHA-384 first.

The SHA-512 circuit is built (`crypto/native/qr/sha512-air`, slice 2a) and measured; see the
second table below.

Measured on the pool server, 3 cores pinned, Plonky3 commit
`0d803737b681774186cd283b1fd2d8e493655c82`, stock example circuits, 128 hash compressions (the
size of one 2-in/2-out spend). Runs `qr-p3-measure1` and `qr-p3-measure2`, 10 Dec 2026.

| Circuit | Commitment | Proof bytes | Security reported | Prove | Verify |
| --- | --- | --- | --- | --- | --- |
| BLAKE3, binary field | folding, rate 1/2 | 496,519 | 101.27 bits composed | 25 ms | 18 ms |
| BLAKE3, binary field | folding, rate 1/4 | 402,873 | 101.03 | 26 ms | 17 ms |
| BLAKE3, binary field | folding, rate 1/8 | 381,971 | 101.27 | 29 ms | 17 ms |
| SHA-256, binary field | folding, rate 1/8 | 629,628 | 101.26 | 60 ms | 29 ms |
| BLAKE3, KoalaBear field | FRI, stock | 3,517,622 | 58 proven, 100 conjectured | under 0.1 s | not split |
| Poseidon2, KoalaBear field | FRI, stock | 531,365 | 58 proven, 100 conjectured | under 0.15 s | not split |
| Poseidon2, KoalaBear field | STIR, stock | 229,853 | 100 conjectured only | under 0.4 s | not split |

SHA-512 compressions, the ruled hash, our circuit at commit `9e020255`, run `qr-sha512-measure3`,
same prover, BLAKE3 Merkle trees, not zero-knowledge:

| Layout | Rows x columns | Rate | Proof bytes | Security | Prove | Verify | Memory |
| --- | --- | --- | --- | --- | --- | --- | --- |
| one compression per row | 128 x 59,968 | 1/2 | 1,388,420 | 101.26 | 1.51 s | 91 ms | 157 MB |
| one compression per row | 128 x 59,968 | 1/4 | 1,307,670 | 101.03 | 1.49 s | 90 ms | 158 MB |
| one compression per row | 128 x 59,968 | 1/8 | 1,290,717 | 101.25 | 1.54 s | 104 ms | 157 MB |
| one compression per row | 64 x 59,968 | 1/8 | 1,271,953 | 101.26 | 0.80 s | 87 ms | 133 MB |
| one compression per row | 256 x 59,968 | 1/8 | 1,307,989 | 101.24 | 1.72 s | 89 ms | 177 MB |

A 128-bit target is refused by this prover at this size ("exceeds the 106 bits the field
leaves"), so 128 proven bits would need a larger field.

Proof size follows the column count, not the row count: across the BLAKE3 (11,536 columns),
SHA-256 (23,712) and SHA-512 (59,968) circuits it is about 19 bytes per column plus about
160 kB. So slice 2b lays the compression out narrow: one round per row, 3,403 columns, 80 rows
per compression, rows linked by next-row constraints, idle rows after the last compression.
Run `qr-round-wt4`, same prover and settings:

| Layout | Compressions | Rows x columns | Rate | Proof bytes | Security | Prove | Verify | Memory |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| one round per row | 1 | 128 x 3,403 | 1/8 | 222,642 | 101.27 | 0.22 s | 7 ms | 27 MB |
| one round per row | 6 | 512 x 3,403 | 1/8 | 263,641 | 101.27 | 0.28 s | 9 ms | 29 MB |
| one round per row | 102 | 8,192 x 3,403 | 1/8 | 341,938 | 101.22 | 4.73 s | 10 ms | 170 MB |
| one round per row | 102 | 8,192 x 3,403 | 1/2 | 472,334 | 101.26 | 4.03 s | 11 ms | 129 MB |
| one round per row | 204 | 16,384 x 3,403 | 1/8 | 365,358 | 101.16 | 9.14 s | 20 ms | 294 MB |

A spend needs 94 compressions, so the 8,192-row line is the size of one spend's hashing:
342 kB, a quarter of the wide layout, at three times the proving time (three pinned cores).
The spend wiring of slice 2c adds columns and will move this figure; zero-knowledge will too.

Two properties of the pinned prover found while measuring, both now in the circuit and its tests:

- Next-row openings are batched only when every column is declared as read on the next row. A
  partial list costs one reduction per column: the same circuit measured 11.9 MB that way.
- The prover counts row selectors in the constraint degree. A hint of 2 is refused; the hint is 3.

Commitment-only sizes at a 100-bit target, 32 columns, heights 2^11 to 2^14 (same tool): FRI
75,680 to 144,610 bytes, STIR 56,740 to 103,580 bytes. These are the floor a narrow prime-field
circuit could approach; they are not a spend.

What the numbers say:

- Proving and verifying are fast enough for phones and for two-core nodes. Size is the cost.
- A spend with a 256-bit standard hash is about 380 to 630 kB before zero-knowledge is added.
  The ruled 384-bit hash will be larger (estimate above).
- The stock circuits are not a spend and are not zero-knowledge. The spend circuit, its
  zero-knowledge mode and its measured size are build slices 2 and 3 (section 12).

Known risks, stated plainly:

- Zero-knowledge on the binary-field path is a reference implementation in the pinned tree
  (current-row circuits only). The prime-field hiding commitment is older but had a deadlock and a
  lookup leak reported in 2026. Whichever path is used, the hiding layer needs its own review lane
  and tests that a proof reveals nothing about the witness.
- Plonky3's published audit covers the non-hiding prime-field prover only.
- WHIR in the proven regime failed its own budget check at these sizes in run 2 (274 opened
  positions against a budget of 200; 97.06 bits against a 100-bit target). It needs retuning
  before it can be scored.

Fallback, in order: the Plonky3 prime-field path with the same circuit; Stwo with a
hand-written circuit.

## 7. Note delivery

Ruling Q6: X25519 plus HQC-1 hybrid KEM, then an
authenticated symmetric cipher over the note fields (value, `d`, `r`, memo). HQC-1 ciphertext is
4,433 bytes per output, so about 8.9 kB per transaction. The X25519 half adds 32 bytes and protects
only against a classical break of HQC; nothing in consensus depends on it.

Scanning: trial decapsulation of every output. No public view tag, because any public tag derived
from the address links payments.

## 8. Blocks

Three kinds of data with three lifetimes:

| Tier | Contents | Bytes per transaction | Kept |
| --- | --- | --- | --- |
| Core | 2 nullifiers, 2 commitments, anchor, fee | 252 | forever, every node |
| Delivery | 2 note ciphertexts | about 9,000 | forever on archive nodes; prunable on others |
| Proof | the spend proof | 342 kB measured for a spend's hashing (narrow layout), before spend wiring and zero-knowledge | until buried, then prunable |

The header commits to each tier separately (core root, delivery root, proof root) and to the note
tree root and the nullifier count, so a node that has dropped a tier can still check the rest.

Parameters (draft; each is a fingerprint token):

| Parameter | v12 today | This branch | Why |
| --- | --- | --- | --- |
| Block time | 90 s | 90 s | verification of a full block is well under a second; no reason to move |
| Proof of work | ShearHash-v3 | ShearHash-v3 | hash-only; Grover gives no practical edge |
| Difficulty | aserti3-2d, tau 2 h | unchanged | |
| Header | 128 B | 128 B | one body root covers the tier roots and the ledger roots (section 21) |
| Max block bytes | 9,425,064 | 48 MiB fresh; about 200 kB after pruning | a peer frame is 16 MiB at most; a longer block crosses in pieces (section 34) |
| Transactions per block | about 176 reference sends by bytes (9.4 MB at 53 kB) | about 20 at 350 to 400 kB each | ruling Q7; block cap to be set once 2c and zero-knowledge are measured |
| Transaction shape | up to 8 in, 8 out | 2 in, 2 out, uniform | one circuit, no shape leak |
| Note tree | curve tree, depth 7, 1.2e10 leaves | binary hash tree, depth 40, 1.1e12 leaves | |
| Anchor | height in [H-73, H-9], multiple of 8 | any root from the last 64 blocks | hash roots are cheap to keep |
| Spendable depth | 9 | 9 | unchanged |
| Proof pruning depth | n/a | 1,000 blocks | matches the existing 1,000-confirmation prune |
| Digest width | 32 B | 48 B | ruling Q2 |
| Emission, DINS, levy | as built | unchanged rules, new note format | |

Throughput. At 8 MiB of fresh block every 90 s and about 350 to 400 kB per spend (342 kB
measured for the hashing alone), a block holds about 20 spends: 0.23 per second, about 20,000 a
day. A v12 block holds about 176 reference sends by bytes. This is the main cost of the ruled
design (48-byte standard hash, proven soundness, one proof per spend) and it makes the aggregate
slot of ruling Q7 the most important later slice. Verification is cheap (10 ms per proof), so a
larger block cap is a bandwidth and storage question, not a CPU one; it comes back to the owner
as a card once the spend wiring and zero-knowledge are measured.

Lean chain. After 1,000 blocks a node keeps 252 bytes per transaction plus, if it serves wallets,
the 9 kB of ciphertexts. Proofs are dropped.

Syncing after pruning. A new node cannot re-check proofs that every node has dropped. Two answers,
both needed:

- Archive nodes keep proofs; a node that wants to check everything from genesis fetches them.
- A checkpoint proof: one proof that all spend proofs of a span of blocks verified. It is made
  after the fact by anyone, outside the mining race, so it does not centralise mining. It needs
  proof recursion over the SHA-512 circuit. The binary-field prover did 128 BLAKE3 compressions in 25 ms on one
  core in run 2, which makes recursion plausible on a CPU; that is an estimate until slice 5
  measures it.

Raising throughput means letting one proof stand for many spends inside a fresh block
(aggregation). Because there is no hard fork after mainnet, the aggregate verifier has to be in
the genesis rules. Ruling Q7: launch with per-spend proofs; the aggregate verifier goes into
genesis as a switched-off slot only if it is measured sound before the pin.

## 9. Coinbase and mining payouts

Mining privacy is kept: every payout row is a hidden note. The template builder makes one coinbase
proof: each row commitment is well formed, each amount is below 2^64, and the amounts sum to the
public total (pot, hash bonus, levy). It is built before hashing starts, like the per-spend proofs,
and costs 2 compressions per row. Miners hash; they do not prove.

Mine-base registration and pool login today are Ed25519. Here a miner registers an `addr` and
proves control with the same in-proof preimage check, or with SLH-DSA where a plain signature is
needed off consensus (pool login). The R70 seed rule (one seed deriving an SLH-DSA key and a FAEST
key) is kept for those off-consensus signatures.

## 10. Vault and Reserve

The Reserve contract checks the lock owner through an Ed25519 precompile and vault proofs through
a second precompile. On this branch both become a hash-preimage check: the lock names an `addr`,
and every owner action carries a proof of knowledge of its `sk` bound to the action. Lock amount
qualification (the pi proof) and reward claims become statements in the same proof system. This is
slice 6; nothing of it is built yet.

## 11. Where it fits and how it merges

- New book: magic `shear-testnet-q1` (ruling Q8), with its own fingerprint tokens:
  `ADMIT=QIL1`, `NOTE=sha384-cm-v1`, `NULLIFIER=sha384-nf-v1`, `NOTE_TREE=sha384-bin-d40`,
  `SPEND_PROOF=<proof system id and parameter digest>`, `SPEND_SIG=none`, `NOTE_KEM=x25519-hqc1`,
  `TX_SHAPE=2x2`, `HEADER=320`. Public copy says "Shear's Quantum-Immune Ledger Locks" in full.
- The builder kit (`crypto/qr/tx_build.js`) is what a wallet loads: it assumes no prover and
  holds no clear-witness proof. The clear-witness reference proofs and verifiers of the
  developer tests are in the test kit (`crypto/qr/dev_kit.js`), which no rule, wallet or node
  module loads; a ledger refuses a clear-witness verifier on any book but regtest's.
- New code only, beside the old: `crypto/qr/` (JavaScript rules and the builder kit),
  `crypto/native/qr/` (Rust prover and verifier, N-API and C ABI like the admit crate),
  `wallet/lib/qr/` (Dart, FFI to the same crate). The node picks the rule set by book magic, so the
  v12 books behave exactly as before.
- Merge order: combined-1120 lands, then DINS, then this branch merges `feat/shear-testnet-v12` in
  with a signed-off merge commit. Expected conflict sites are few and known: the fingerprint list
  in `crypto/asert.js`, the body dispatch in `node/src/chain.js`, `crypto/mempool.js`, the book
  list in `crypto/reserve_books.js`, and the wallet send path.
- It replaces roadmap rows R70 (genesis hooks) and R154 (block proof research) and changes R14
  (the public testnet pin move) into the pin of this book. R164 (hybrid P2P links) and R168 are
  unchanged.
- The genesis date is a network config value and is not set on this branch (section 23).
  Ruling Q9: the testnet starts on these rules once slices 2 to 4 are green, and the genesis
  date is reviewed then.

## 12. Build slices

1. Coin rules in JavaScript (this commit series): hash suite, keys, note, nullifier, tree,
   transaction core, the reference statement check, the shared builder kit and its check test.
2. The spend circuit in Rust on the pinned Plonky3, without zero-knowledge. 2a (done): the
   SHA-512 compression circuit, wide layout, tested against FIPS answers and measured. 2b (done): the
   narrow layout, one round per row with next-row links, measured. 2c: the spend wiring (membership path, nullifiers,
   commitments, balance, range) checked against `statementHolds` in `crypto/qr/tx.js`; measured
   bytes, prove and verify time, memory, on the pool and on a phone.
3. Zero-knowledge on, with a witness-independence test; the hiding review lane.
4. Node wiring on the new book: header, block body, mempool, pruning, the coinbase proof; regtest
   end to end.
5. Checkpoint proof (recursion), measured.
6. Wallet (Dart FFI, HQC delivery, scan, send), then Vault and Reserve.

## 13. Owner rulings, 10 Dec 2026

| Card | Ruling |
| --- | --- |
| Q1, Q1b hash | SHA-512 family cut to 48 bytes (SHA-384). First answer was BLAKE3; changed because of Q2 |
| Q2 digest width | 48 bytes |
| Q3 proof system | Plonky3, binary-field path, hand-written circuit |
| Q4 security | proven soundness, at least 100 bits |
| Q5 shape | uniform 2 inputs, 2 outputs |
| Q6 note delivery | X25519 plus HQC-1 |
| Q7 throughput | per-spend proofs; aggregate slot in genesis only if measured sound before the pin |
| Q8 book | new book `shear-testnet-q1` beside v12 |
| Q9 schedule | testnet first on these rules, genesis date reviewed then |

Open, to come back as cards with measured numbers: the block cap and the per-spend size once the
SHA-512 circuit is measured (slice 2); the aggregate slot (slice 5).

## 14. Owner rulings, 11 Dec 2026 (after Stop Point 1, docs/qr/STOP-POINT-1.md)

These replace the text above wherever the two differ; sections 6 and 8 are to be rewritten to
them in the next slice.

| Card | Ruling |
| --- | --- |
| Q10 proof system | Binius64 with ADMITv3's rules kept as a SHA-384 hash statement (replaces Q3) |
| Q10.1 security | 128-bit target by default: 351,152 bytes per spend measured |
| Q10.2 block | 48 MiB fresh block (C-819, 11 Dec; replaces the 16 MiB ruling of the same day and the 8 MiB draft) |
| Q10.3 generations | 2^34 notes (17.2 billion) per Generation, 64 Generations under one anchor (C-810) |
| Q10.4 shape | 2 inputs, 2 outputs kept; the Reserve multi-lock fit is checked in STOP-POINT-1 section 9 |
| Q11 Reserve lock | L1: a second fixed shape for Reserve lock transactions (2 inputs, 16 lock slots, change); built, section 15 |
| Q12 aggregation | G1: no block-level proof aggregation at launch; one proof per spend; a header field stays reserved for a later block proof (STOP-POINT-1 section 10) |

In code: `crypto/qr/params.js`, `crypto/qr/tree.js`.

Whitepaper 3.3 rules taken into the coin rules after the rulings (each red test first):

- Levy: floor 1 rho, cap 0.001 SHE; a transaction outside them is refused (`levy_floor`, `levy_cap`).
- Book: every transaction digest carries the book id (network name and genesis hash), so a proof
  for one network fails on another (`spend_proof:binding`).
- Dummy input: derived from the wallet's spend secret and the real input's nullifier, so a rebuilt
  spend shows the same two nullifiers. A transaction has at least one real input.
- Anchor: a multiple of 8, 9 to 73 blocks back (replaces the 64-root window of section 8).
- Asset tag: every note commits to (value, asset tag, owner tag, rho, blind); the tag is 48 bytes,
  hidden inside the commitment and never public. SHE is the first asset (`SHE_ASSET`). Until tokens
  exist, the spend, batch and lock proofs show that every input, output and change note is SHE
  (`asset`). A lock is not a note and has no tag. Cost: 44 AND constraints per spend (85,590 for a
  spend, 112,928 for a lock transaction); proof sizes unchanged. Token transfers will need their
  own statement (per-asset balance); the note format does not change for them.

## 15. The Reserve lock transaction (ruling Q11, shape L1)

Rules: `crypto/qr/lock.js`. Circuit: `crypto/native/qr/binius-spend` (an inputs file with
`"shape": "lock"`). Tests: `crypto/qr_lock.test.js` (through the ledger) and
`crypto/native/qr/binius-spend/circuit.test.mjs` (the real prover and a fresh verifier process).

- Shape: 2 inputs (the second may be a dummy), 16 lock slots, one change note. Every lock
  transaction has the same core (973 bytes) and the same proof size.
- A slot holds exactly pi SHE (314,159,265,358 rho) or 0. The proof shows each slot is one of the
  two, that the slots sum to the public lock count times pi SHE, and that the inputs equal the
  locked amount plus the change plus the fee.
- The lock count (1 to 16) is public: the whitepaper keeps the number of live locks and the SHE
  put into locks public (sections 6 and 11). Which slots are real is hidden; all 16 commitments
  become leaves of the Reserve's lock tree.
- A lock commitment has its own hash domain, so a lock is never a money note. The change is an
  ordinary note and joins the note tree.
- The proof is bound to the transaction digest, which carries the core, both delivery
  ciphertexts and the book.

Measured on the pool server (cores 0-3 slice, 128-bit target, rate 1/8, zero-knowledge on, fresh
verifier process): 112,892 AND constraints, proof 356,176 bytes for 1 lock and for 16 locks alike.
Prove 0.48 s on four threads, 0.68 s on two, 0.79 s on one; verify 0.36 s on one thread; peak
memory 849 MB proving and 375 MB verifying. The spend, same run: 85,546 AND constraints, 351,152
bytes.

## 16. Wallet batching: one proof over 2 to 8 spends of one wallet

Rules: `crypto/qr/batch.js`. Circuit: the same binary, an inputs file with `"shape": "batch"`.
Tests: `crypto/qr_batch.test.js` (through the ledger) and `circuit.test.mjs` (the real prover).

- A batch is a block item that holds 2 to 8 plain 2-in 2-out spends and one proof. Each spend
  keeps its own core, its own delivery ciphertexts and the rules of a single spend (levy cap,
  anchor, fresh nullifiers). The levy floor is over the batch: n spends pay at least n rho in
  all, split any way, so a spend of it may pay 0 (Owner ruling C-957). No nullifier may repeat
  inside a batch.
- The proof shows every spend's own statement. Value cannot move between the spends of a batch.
  It is bound to the batch digest: the count and every spend's transaction digest, in order.
  A spend taken out of a batch has no proof; a batch with a spend dropped, added or moved fails.
- Only a wallet can batch, and only its own spends: the prover needs every witness. A block
  builder cannot. This is not block aggregation (ruling Q12 stands).
- What a batch shows: that its spends were made together by one wallet, and how many. It does
  not show amounts, receivers or which notes were spent. The wallet batches only spends it would
  send together anyway (several receivers paid at once, or its own notes merged); a single spend
  stays the default. Whether the wallet offers batching by default is a wallet-slice decision.

Measured on the pool server (cores 0-3 slice, 128-bit target, rate 1/8, zero-knowledge on; prove
on four threads, verify in a fresh process on one thread):

| Spends | AND constraints | Proof bytes | Bytes per spend | Prove | Verify | Peak memory prove / verify |
| --- | --- | --- | --- | --- | --- | --- |
| 1 (single spend) | 85,546 | 351,152 | 351,152 | 0.48 s | 0.36 s | 0.72 GB / 0.34 GB |
| 2 | 171,082 | 356,224 | 178,112 | 0.47 s | 0.36 s | 0.91 GB / 0.40 GB |
| 3 | 256,618 | 386,080 | 128,694 | 0.58 s | 0.37 s | 1.17 GB / 0.48 GB |
| 4 | 342,154 | 386,160 | 96,540 | 0.63 s | 0.40 s | 1.33 GB / 0.56 GB |
| 5 | 427,690 | 420,976 | 84,196 | 0.86 s | 0.44 s | 1.73 GB / 0.67 GB |
| 6 | 513,226 | 420,976 | 70,163 | 0.88 s | 0.45 s | 1.87 GB / 0.79 GB |
| 7 | 598,762 | 421,024 | 60,147 | 0.92 s | 0.46 s | 2.02 GB / 0.91 GB |
| 8 | 684,298 | 421,024 | 52,628 | 0.94 s | 0.52 s | 2.16 GB / 1.03 GB |

The times are the prover's and verifier's own; building the circuit and the verifier's setup come
on top once per process (3.1 s to build the 8-spend circuit). A node keeps one setup per batch
size. Sixteen spends in one proof are refused by the prover at this pin (STOP-POINT-1 section
10.2), so 8 is the most.

## 17. DINS credit and claims (replaces section 9)

Rules: `crypto/qr/dins.js`, `crypto/qr/ledger.js`. Circuit: an inputs file with `"shape": "claim"`.
Tests: `crypto/qr_claim.test.js` (through the ledger) and `circuit.test.mjs` (the real prover).

Section 9 paid hidden coinbase notes directly. The whitepaper (section 5) pays credit instead,
and that is what is built:

- A block carries its total as a list of credits, one per credited share: a share commitment
  and an amount. No note is created by a block reward, the coinbase carries no proof, and credit
  takes no space in a block. Each credit becomes a leaf of the claim tree (a second append-only
  hash tree, depth 40). A share commitment is credited once. The sum of all credit is public.
- A share commitment is `H(claim key tag, share secret)`, made afresh for every share. The claim
  key tag is the hash of a claim key secret derived from the wallet's spend secret. A miner opens
  a share to its pool with the tag and the share secret; neither lets the pool claim. A pool fee
  is a second credit under the pool's own fee-key commitment.
- A claim transaction has 8 share slots, one hidden note and the levy. Its proof shows, for each
  slot, a leaf under an anchor of the claim tree (hidden which) or a dummy of credit 0, and one
  nullifier fixed by the claim key secret and the share secret; and that the note is SHE and holds
  the summed credit less the levy. The anchor follows the spend's anchor rule (a multiple of 8,
  9 to 73 blocks back). A claim nullifier is spent once. One share or eight, the claim is the
  same 492-byte core and the same proof size.
- A wallet's notes now come only from claims, spends and lock change. The test kit funds a
  wallet by mining: credit, anchor, claim, anchor (`honestFunding`).

The share DAG, the credit windows, the share floor and the rule for when a share is final are
in section 26: they decide the credit list, and every node recomputes it. Section 19 has the
block total the list adds up to.

Measured on the pool server (cores 0-3 slice, 128-bit target, rate 1/8, zero-knowledge on):
322,084 AND constraints, proof 386,128 bytes for one share and for eight alike, prove 0.62 s on
four threads, verify 0.40 s in a fresh process on one thread, peak memory 1.27 GB proving and
0.53 GB verifying.

## 18. Miner login (replaces the login text of section 9)

Rule: `crypto/qr/miner_login.js`; test `crypto/qr_miner_login.test.js`. A miner logs in to a pool
with a worker name only (whitepaper section 8): 1 to 32 characters of letters, digits, `_` and
`-`. A login with any other field (an address, a key, a signature, a password) is refused, and so
is a name that is a wallet name (`shear1`, `she1`, `ssa1`) or 32 hex characters. No address is
registered and nothing is signed, so no SLH-DSA login key is needed. A block's credit is a share
commitment and an amount and nothing else; a credit with a miner name or address is refused.

## 19. Block total and size penalty

Rules: `crypto/qr/payout.js` (`QPayout.applyBlock`); test `crypto/qr_block_total.test.js`.

- Each block pays its whole total: pot + hash bonus + levy, less its own size penalty, plus the
  parts of earlier penalties released at its height. The pot is 1 SHE less 0.01 SHE per epoch,
  0.20 SHE from epoch 80; the epoch length is a network parameter, not a constant in the code.
  The hash bonus is the voted rate (it may be 0) times the work of the shares the block commits
  for the first time. The levy is the sum of the block's transaction fees.
- The total is split across the block's work window at one rate per unit of work, in window
  order, to the last rho. A block states no amounts and has no finder-only part: the finder's
  share is one share of the window. So a participant's share earns pot and levy as well as the
  hash bonus, and is still paid when the hash bonus is 0 (owner ruling of 12 Dec 2026).
- A share mined through a pool pays that pool at most 2% out of its own credit, to a second
  commitment made for the pool. The share's maker picks that commitment and the window is not
  the block maker's to choose, so a pool commitment that collides never makes a block invalid:
  a fee is paid only to a pool commitment that is no share of the window, no earlier fee's
  commitment in it, and not matured or maturing; any other fee is not taken and stays in the
  share's own credit. A pool admits only shares that name a fresh commitment of its own.
- A share is paid by every block whose window holds it. When it has left every window its whole
  accrued credit enters the claim tree as one leaf (section 17), once, and it is never paid again.
- Block size: free up to the median of the last 100 block sizes (never below the floor), a
  penalty above it, no block over twice the median or over the 48 MiB ceiling. The penalty is
  taken from the block's own total and released in equal whole-rho parts over the next 100
  blocks, the remainder in the last; none is burned.
- The ledger keeps both size limits for every block, however it arrives
  (`QLedger.checkBlock`: `block_bytes` over the ceiling, `block_size_limit` over twice the
  median); the payout works out the penalty. So the 48 MiB ceiling binds only once the median
  has grown to 24 MiB.

The numbers (the whitepaper gives the shape, not the numbers) are the owner's ruling C-829 of
12 Dec 2026: median window 100 blocks; floor 6 MiB; growth limit twice the median; penalty
pot x (excess / median)^2, rounded down; release over 100 blocks.

The window, the averaging over the units of the finder's share and the rule for when a share
has left every window are the share DAG's (section 26). A `QPayout` that holds a share DAG takes
the block (header, coinbase, shares) and works the pay statement out itself; a pay statement
handed in from outside is refused. Without a DAG it takes a statement as given, for tests of the
split alone; a node always gives it the DAG. With the DAG a pool commitment seen before is
refused when the share enters, so the collision rule above is a second line.

### The Public Supply Audit (R69; Owner ruling SY-4 B, C-939)

No block states a supply figure: every node works each block's total out itself, so a block
cannot mis-state issuance, and the audit adds nothing to consensus. It is a replay
(`crypto/qr/supply.js`): a ledger, share DAG and payout of its own, built from the network's
settings, take every block from genesis as a node takes it, share hashes checked again and the
proofs of every body that still has them. A body without its proofs (dropped 1,000 blocks down)
is taken on its header's work, as a node takes it; its proofs are not checked, and the audit
says so (below). Each figure is worked out a second time and held to the block:
- the pot, by the schedule;
- the hash bonus, at a rate the replay steps itself by each ended epoch's ballot, times the work
  of the shares the block commits first. The replay finds that work from the block itself, not
  from the DAG: the tiers of the shares it carries and of the block before's own header share.
  It keeps the ids it has counted for as long as a share can be committed (its parent one of
  the 8 blocks before), and a share counted twice is a mismatch (share_repeat);
- the size penalty, against the median of the sizes before, and the release parts this replay
  scheduled;
- the levy, from each transaction's public fee;
- the block total, paid as credit, and the credit paid so far;
- the locked return minted, never more than the full periods permit. A period's room, by unit,
  is the locks that held it in full: those live as it ended, less those whose terms (as the
  ledger gave them when each lock was made) start after it. So a lock made in an epoch's grace
  window, the deposit that opens an epoch and a lock made in a period's last block count from
  the period their terms name, and a lock that withdrew before a period ended does not count for
  it. Which lock claims is not shown on chain, and a lock that is behind names the last period that ended
  once for each period it held, so the replay holds each claim, with the claims before it, to its
  epoch: the claims naming a period or one before it are never more than the locks those periods
  held, unit by unit. The room of every ended period, each at its epoch's rate, is the locked
  return accrued, and the mint is never more than that;
- the SHE in locks, from the locks each lock transaction makes and each withdrawal ends, equal
  to the ledger's and never more than circulating supply.

Circulating supply is pot emitted + hash bonus emitted - penalty still carried + locked return
minted - burned. Burned is 0: no transaction burns SHE (Owner ruling SY-20, C-963, keeps it so;
coin sent to an address no one holds stays counted). It must also equal the credit paid less the levies
(existing coin moved) plus the locked return minted: the identity, checked both ways at every
block. The penalty term follows the whitepaper's "each block's total counts as circulating from
the block that pays it": a penalty is counted when it is released, not before.

The published fields are circulating, potEmitted, hashBonusEmitted, lockedShe,
lockedReturnAccrued, lockedReturnMinted, burned,
the height, the id of the block at that height (tip: the figures are of the chain to it), the
network's name, book and genesis, the runs of heights whose proofs were checked
again (proofsChecked) and whose were not (proofsUnchecked), and the status:
- verified: every block passed with its proofs checked again, and every figure shown equals the
  replay's;
- unproven: as verified, but some block came without its proofs (proofsUnchecked is not empty):
  its figures hold on its header's work alone;
- mismatch: with the block and the figure that broke a rule (`at`, `check`; the height, tip and
  figures are then those of the chain to the block before it, all taken before that block, and
  the tool's difference is null: those figures are of another height than the ones shown), or a
  shown figure that differs by even one rho (difference: shown circulating less the replay's, at
  the shown height);
- pending: a block up to the shown height could not be had, or came without its delivery
  ciphertexts as well (lean_body), which the replay cannot check, or the replay itself could not
  judge it (no_verdict: its own share hash failed or a verifier gave no verdict). A served header
  whose time is ahead of the replay's clock, even 2^64 - 1 ms, is no_verdict as well, never a
  mismatch (Owner ruling, Supply round 8 N5): a block from the future cannot be judged on this
  clock, and a server could withhold the block to the same effect. A published pending result
  (QNode.supplyAudit, auditSupply) carries the fixed reason alone, no_verdict included: which
  refusal it was would tell the auditor's hasher and verifier health and its clock, so it is
  named only on a replay's own step (`refused`, supplyReplay and replaySupply). No result is
  kept for it, and the replay goes on from there at the next call: the node's own, and the
  tool's when the replay its pending result hands back is passed in;
lockedReturnAccrued is a bound, not an amount owed: the most the periods ended so far permit
to be claimed, at each epoch's rate, from the locks that held them in full. Which locks have yet
to claim is not shown on chain, so the figure says nothing of what any lock is owed or will claim; the
minted figure is what has been claimed.

What the replay can and cannot find: it works each figure out with the same rule code the node
uses (potRho, sizePenalty, releaseParts, stepHashBonus, periodReturnRho and the ledger and DAG
themselves), so it finds a node, a store or a served chain that drifted from those rules, and a
block whose figures break them. It cannot find a fault in a rule both share: that is what the
fixed vectors beside the audit's tests are for (the pot, the hash bonus step, the size penalty
and its release, written out from the whitepaper and ruling C-829).

- unverifiable: the figures are of another network than the one replayed, or name another block
  at their height than the one replayed to, or none (reason tip): they are of another branch, or
  bound to no block, and no verdict is given on them.

A node publishes its own (`QNode.supplyAudit`, a replay of its stored chain), and a tool
replays any node's served blocks, whole or without their proofs, against what that node shows
(`auditSupply`). The node's audit is for its operator and tools alone: no peer message asks for
it and the peer code never runs it. It replays a block at a time (`supplyReplay`) in slices of
at most 20 ms by default, letting the node's other work go on between them, and stops as pending
when it has run its time budget (60 s by default, reason time_budget) or the heap has grown past
its memory budget (1 GiB by default, reason memory_budget). The replay is kept only while it
is stopped short of the tip (C-1005, SY-28 A item 8): the next call goes on from where the last
stopped, or starts again from genesis when the chain no longer holds the block it reached (a
reorg); a failed read of that block leaves the audit pending (fetch_failed) with the replay
kept. Once it reaches the tip, or a broken rule ends it, the replay is let go and only its
result is kept, for that tip: a call at the same tip answers with it at once and reads no block;
a call at another tip replays from genesis. A tool's `auditSupply` keeps the same budgets: past
one, or on a block it could not have (not there, failing to read, or lean) or could not judge,
it gives pending with the replay, which the tool passes back to go on. A budget never stops a
call before it has taken one block; a call that cannot have or judge the next block, or read
the one its replay reached, returns pending without moving, and the next call asks again. A
replay passed back goes on only on the network it was made for (one of another name, book or
genesis is refused: two networks may share a genesis and differ in book), and by the rule the
node keeps its own by (`replayHolds`): one above the published height (decided by the height
before any block is read), one the served chain no longer holds (a reorg under it, also to a
heavier branch with fewer blocks than it reached) and one a broken rule ended start again from
genesis. The locked return accrued is a running sum, not worked out again each block.

## 20. Fixed delivery ciphertext length

Rule: `DELIVERY_CT_BYTES` and `ctHash` in `crypto/qr/params.js`; test `crypto/qr_delivery.test.js`.
Every note a transaction makes (two for a spend, two for a lock transaction, one for a claim) is
delivered in one ciphertext of exactly 4,873 bytes: X25519 32, HQC-1 4,433, then the sealed note
fields (value 8, asset 48, diversifier 48, r 32), a 256-byte memo slot (a length byte and up to
255 bytes, empty when unused) and a 16-byte tag. A ciphertext of any other length is refused
before any proof is checked. So every transaction of one kind is the same size on the wire: a
plain spend is 351,152 + 252 + 9,746 bytes, and a memo cannot be told from no memo. The coin
rules fix the length and never open the ciphertext; the cipher itself comes with the wallet work.

## 21. Header fields and pruning (replaces the 320-byte header of section 8)

Rules: `crypto/qr/block.js`; test `crypto/qr_block.test.js`. The whitepaper's header is 128 bytes
(previous hash, one root for the block, timestamp, target, nonce), so the 320-byte header is
dropped. Layout: version 4, previous block's hash 48, body root 48, timestamp 8, bits 4, nonce 8,
reserved 8 (zero). Timestamp, bits and nonce sit at the v12 offsets.

The body root is one hash over the core root, the delivery root and the proof root (each a
binary hash tree over the block's items in order), the note, claim and lock tree roots after the
block, the share DAG root, the coinbase digest, a reserved block-proof slot (zero, ruling Q12),
the next-body root (section 37) and the item, nullifier and claim-nullifier counts, and the bytes the size rules counted for
the block (ruling C-846, section 32). A body whose proofs were dropped keeps the
proof root and still checks against the header; so does one that also dropped its ciphertexts
(252 bytes are left of a spend). A wallet's scan-only body is the first of these. A tier is
whole or dropped, never part of each.

A wallet restores from scan-only bodies (R158): `QNode.serveScan` serves a block's cores and
delivery ciphertexts with the proofs dropped and their root kept, with the block's coinbase and
template, and only for a block whose proofs the node checked when it took it (a block taken
without its proofs in a sync is refused, `scan_unchecked`). The wallet (`crypto/qr/scan.js`)
reads the body only when the template and coinbase make the header's body root and the items
make the template's three tier roots, and appends the block's money notes to its own note tree
only when they make the template's note root; a note it opens from a ciphertext counts only when
its commitment is the one at that place. v12's v3 transaction digest is not needed: the body
root binds the three tiers apart. Test: `crypto/qr_scan_body_node.test.js`.

Ruled (C-831 card B): proofs may be dropped 1,000 blocks below the tip (`PROOF_PRUNE_DEPTH`,
about 25 hours at 90 s blocks). A node that syncs after that cannot re-check those proofs itself
unless an archive node serves them (STOP-POINT-1 gap 13).

The coinbase and share DAG encodings are in section 26; they enter the body root as two
digests. The node's store and its pruning job are in section 27.

## 22. Reserve integration

Rules: `crypto/qr/reserve.js`; the ballot is chain state in `crypto/qr/ledger.js`, and
`crypto/qr/payout.js` reads its result. Tests: `crypto/qr_reserve.test.js`,
`crypto/qr_reserve_vote.test.js`.

Built (the whitepaper fixes each of these):

- The epoch clock (ruling C-832) at 960 blocks a day, 16 periods an epoch. Epoch 0 starts at
  block 0; when each later epoch starts is in section 25 ("When an epoch starts").
  Testnet: 4 days (3,840 blocks, periods of 240), grace 80 blocks, cutoff the last 480 blocks,
  votes open for the first 3,360 blocks. Mainnet, as whitepaper 3.3: 150 days (144,000 blocks,
  periods of 9,000), grace 1,920 blocks, cutoff the last 28 days, votes open for the first 122
  days. The developer network: 480 blocks (periods of 30), grace 10, cutoff the last 60, votes
  open for the first 420. The block pot steps once every epoch length counted in blocks from
  genesis, whether or not a Reserve epoch is running, so supply is a function of height alone
  (ruling C-838).
- The periods a lock is held for: full periods only, period 1 inside the grace window, nothing
  in an epoch for a lock made in its cutoff.
- The ballot: up, hold or down under a per-lock, per-ballot tag; at most eight ballots a lock,
  the last one counts; never more voting locks than the locks live at any point while the
  ballot was open. A lock vote counts in the epoch it is cast, unless it is cast inside that
  epoch's cutoff, in which case it counts for the next epoch (whitepaper 3.3.3 section 10;
  owner rulings C-1014, C-1017). A lock may vote in the epoch it was made in, from the block its
  leaf sits under an allowed lock anchor. The choice with a unique larger count wins, even by
  one vote; any tie for first, or no votes, holds. No quorum, no two-thirds bar (owner rulings
  C-799, C-801 to C-804).
- A passed ballot moves the hash bonus by 1 rho once its epoch has ended, never below 1 rho
  (owner ruling C-792), and
  the block total (section 19) pays the new rate from the first block after that epoch.
- A ballot reaches the count only as a proven vote in a block (section 25). There is no other
  way in.
- The ledger counts the SHE held in locks, per unit.

The three private Reserve transactions (stake claim, vote, withdrawal), the Reserve rate and
the second lock unit: section 25 (rulings C-830 and C-831 card A).

## 23. Genesis date

Rule: `QR_NETWORKS`, `withGenesis`, `genesisTimeMs` in `crypto/qr/params.js`; `genesisHeader` and
`genesisBook` in `crypto/qr/block.js`; test `crypto/qr_genesis.test.js`. Testnet and mainnet are
listed with the genesis date unset. No date sits in the code: the earlier "Q2 2027" in this
document is withdrawn, and the date pinned in `specs/law.md` belongs to the v12 book. A network
with no date has no genesis header and no book, and an unset date is an error, never 0. Setting
it (a whole UTC second, `YYYY-MM-DDTHH:MM:SSZ`) gives the genesis header (no previous block, an
empty body over an empty ledger) and the book id that every transaction digest carries.
The network names `shear-testnet-q1` and `shear-mainnet-q1` are ruled (C-831 card C).

## 24. Full-block verification, measured (12 Dec 2026)

Tool: the binary's `verify-block` mode (one process; each circuit shape and its verifier built
once; `QUILL_BLOCK_THREADS` worker threads, one proof per thread) and `block_bench.mjs`, which
fills the 48 MiB fresh block (50,331,648 bytes) with one kind of transaction. Every proof is a
real proof at the 128-bit target, rate 1/8, zero-knowledge on. Measured on the pool server
inside threads 0-3. The time is the whole check: reading the files, building the circuit and
the verifier, and verifying every proof. Two runs each; the slower is shown.

| Block | Transactions | Bytes | 1 thread (`taskset -c 0`) | 2 threads (`taskset -c 0-1`) | Peak memory (1 / 2 threads) |
| --- | --- | --- | --- | --- | --- |
| Plain spends | 139 | 50,199,850 | 46.8 s | 33.5 s | 416 MB / 525 MB |
| Batches of 8 (800 spends) | 100 | 50,100,800 | 52.1 s | 42.1 s | 1.09 GB / 1.09 GB |
| Claims (8 shares each) | 128 | 50,111,104 | 52.4 s | 40.1 s | 606 MB / 717 MB |

Every case is inside the 90-second block time: the slowest full block takes 52.4 s on one
thread, 58% of the block time. Setup is 0.7 s (spend), 1.9 s (claim) and 3.8 s (batch of 8) of
those figures; a verifier process pays it once for the list it is given (a node that syncs
gives it a stretch of blocks at a time: "In the node" below). The rule checks outside the proofs
(transaction digests, the nullifier set, tree appends) take 5 to 47 ms for a full block.

On this server threads 0 and 1 are the two halves of one physical core, so two threads there
give only 1.3 to 1.4 times the speed. For comparison, the same blocks on two physical cores
(threads 0 and 2) take 24.7 s, 29.2 s and 28.3 s, and on four threads (0-3) 18.4 s, 23.8 s and
21.9 s. Splitting the two threads inside each proof instead of across proofs gives no gain.

A proof above 8 spends does not exist (section 16), so the batch of 8 is the densest block:
800 spends per block is 8.9 spends a second.

**In the node.** A node that catches up with its tip uses this mode for the
blocks it takes whole (the last 1,000 of a chain): the proofs of a stretch of served blocks (16
blocks at most, 4,096 proofs at most) are handed to one `verify-block` process for each 64 MiB of
proofs, off the node's one thread (`biniusVerifiers().ahead` in `crypto/qr/binius.js`,
`QNode.workAhead` in `crypto/qr/node.js`, `#proofsAhead` in `crypto/qr/peer.js`), so the
node keeps serving its wallets and peers while they are checked. What a block must pass is
unchanged. Only the proofs of a block whose checked header names them are handed over, and only
for a chain that shows the work the node asks of a chain; a proof that verified there is given
to the ledger's check when the block is taken, in place of a run of `verify`; any other proof,
one that did not verify above all, is judged by `verify` itself as before; and a verdict no
check asked for is dropped when the stretch has been taken or refused. The public inputs of a
Reserve proof carry what the chain mints for it: it is checked ahead with what the chain would
mint as the ledger stands. An action the chain would not take yet, one after a period or an
epoch that ends inside the stretch, is not checked ahead, and `verify` runs for it when its
block is taken; so it does where the check then has other public inputs.

The ShearHash of a sync's headers and of the shares its blocks seat is made the same way, off
the node's thread, before the check that reads it (section 29: `shearHashPowLater` in
`crypto/qr/pow.js`, `QNode.hashesAhead`): the headers of a run 32 at a time, the seats with
the proofs of their stretch. The node then takes the blocks 4 at a time and lets whatever else
waits on its thread (a wallet's read, a peer) run in between. A header that is, byte for
byte, the block of the node's own chain at its height is not hashed at all, ahead or in the
check: its work was shown when the block was taken.

The machine is left room: the node has one queue for this work, so hashes and proofs are made
one piece at a time however many peers answer, and headers that several peers send are hashed
once. Proofs are checked on one thread fewer than the machine has cores and 8 at most (the
Sentinel's `--sync-threads`), hashes on that many and no more than the addon's 4 threads, fewer
where the memory for their caches is not free; the verifier process runs at a lower priority
than the node, one process at a time, and each process builds its circuits once for its list
(the set-up is paid for every stretch, not for every proof); a check that is let go (the sync
ended, the node stopped) is stopped. Headers are hashed ahead only where they join their chain
by what they show without a hash and state enough work in all (section 34), the first slice of
a run is one header, its heaviest, and each next one twice the last up to 32, and a stretch is
no more blocks than seat 256 shares among them (one block at least, with all its seats), so
what is hashed ahead for any giver is bounded.
No seat is hashed ahead and no proof is checked ahead before every part given for the block,
its body too, is seen to be what its header names; none where a
share or seat is dated ahead of the clock. A block so read that the sync then refuses by a
verdict gets no work ahead again, whoever gives it (the node remembers the last 1,024 such
blocks, in memory only: a node started again has none). A refusal that is no verdict (a
check that could not be made, the clock), or one of something a peer gave that is not what
the header names, is not remembered. And a remembered block that is given again, and is
again read as what its header names, is not judged again: the sync answers with the reason
it was refused for, at no hash and no proof check, on the node's thread or off it (22 Dec
2026). A block refused by a verdict on what its header names can never
hold on that parent, so a node with this memory answers as a node without it does; to keep
that so, only a reason the judging of the block itself gave is said again: not one the sync
gives before it judges (the work a chain must show for bodies without proofs), not one
that can also name a fault of this node (`malformed`, public inputs that could not be
written, a verifier it does not have), and what a whole body was refused for is not said
of a body without proofs, nor the other way round. Such a block is judged again each
time, without work ahead. So a block really mined costs a node its work once; given again
it costs its reading, which is charged to its giver's connection like any check's time.
The same memory is asked and filled where no work was done ahead: the node reads what was
given for a block it remembers, or has just refused, when it comes to it in a sync, and a
block that comes fresh on its tip likewise. A block is held to its header before it is judged, in a sync and fresh
on the tip, as a block on a branch is before it is held: every part given for it is read
as what the header names (its own coinbase and template, its shares and seats by their
roots and each whole, its body by the template's roots, count and bytes), at no hash and
no proof check, and a copy with a part that is not is refused for that part.
So a peer that changes something under an honest block's header costs
the node the reading alone, and only the block a header names is ever judged.
A block refused because a share or a seat it names is dated ahead of the clock is no
verdict on the block and is not kept as one; but it is not judged again while a copy that
names such a share or seat is still ahead: the clock is asked each time, and the entry
ends when the time has come. A block on a branch is held only when every share
and seat given with it is whole (`block_parts` otherwise), so that what the branch is
refused for is the header's own before its id is kept in `bad`; and no id is kept there
for a reason that can also name a fault of this node (such a branch is tried again when
it is given again, but not on the same tip within `REORG_AGAIN_MS`, 30 seconds: section 31). What the share DAG refuses before it looks at a seat is remembered also
where a share or seat the block names is dated ahead. A copy with a part that is not the
header's is refused for that part, before the memory is asked. And the seats given for a
block are held to the template's seat root before one of them is hashed, in a sync and
fresh: a list that is not the template's costs the node no hash. A block whose template counts more bytes than a fresh block may is never judged:
the reading refuses it (`block_bytes`). Tests:
crypto/qr_node_reorg.test.js, crypto/qr_node_refused_memory.test.js, qr_node_work_ahead.test.js,
qr_peer_proofs_ahead.test.js.

What stays on the node's thread, and what waits. Before a stretch's work is handed over the
node reads its blocks (16 at most) in one step, to bind each to its header. A piece of work
waits for the one before it: the headers of a heavier chain wait for the proof list being
checked (one stretch's). While any of this work runs, a hash the stem times (`hashAnew`) is
made after a header of a key drawn there: the header then needs its key set-up at every node,
under the same load, whether its key was in place or not, so the time tells nothing of a share
the node holds. That costs one more set-up and hash (about twice the time) for each such hash
while the work runs, on every platform; nothing is paused. The time for the checks of shares,
stems and those in the open, is sized for one set-up and one hash at twice the honest share
rate (sections 29 and 34, C-885): while a sync's work runs it gives somewhat less than the
honest rate, 64 to 83% of it as timed with the interpreter, and so while a
payment's proof is checked. So while shares wait for their check no check of a payment begins
beside another, nor for six seconds after one. A share that shows its work and comes before its
time is remembered until that time (4,096 of them at most), and no copy of it is read until then. With less than about 640 MiB free
(130 MiB for one hash thread and 512 MiB left over), where no hash thread holds its memory
yet, none is used and the hashes are made on the node's thread. Tests: `crypto/qr_binius_ahead.test.js`,
`crypto/qr_node_work_ahead.test.js`, `crypto/qr_pow_later.test.js`,
`crypto/qr_peer_proofs_ahead.test.js`, `crypto/qr_peer_headers_ahead.test.js`,
`crypto/qr_peer_headers_stated.test.js`,
`sentinel/tests/test_sentinel_sync_wiring.js`.

## 25. Private Reserve, hash-only (rulings C-830, C-831 card A, C-832)

Everything here is SHA-384 and one Binius64 proof at the 128-bit target. No curve.

### Lock units

A lock is exactly one unit. There are two units: pi SHE (314,159,265,358 rho) and 5.17 SHE
(517,000,000,000 rho). A lock transaction (section 15) names its unit in the clear and every
real slot holds exactly that unit; a slot of any other size has no proof. The chain counts live
locks per unit, so the two groups are visible (allowed by C-830).

A lock of pi SHE is one vote and a lock of 5.17 SHE is two (Owner ruling C-1125). A vote shows
nothing of its lock's size, so the larger lock does not cast one ballot of weight two. It has
two ballot tags on each ballot where the smaller lock has one, and every tag counts one vote.
The second tag is the hash of the same three things as the first (the owner's spend secret,
the lock's id and the number the ballot's votes name) under a domain of its own (`ballotTag2`,
0x31), so the two are as far apart as the tags of two locks. The vote proof shows that the tag
is the lock's first, or that it is its second and the lock is of 5.17 SHE; which of the two is
secret, as the unit is. So no one can tell which ballots are a larger lock's, nor that two
ballots are one lock's. A ballot holds at most as many tags as its live locks have votes
(`QLedger.liveVotes`). Each tag keeps its own last choice, so a lock of 5.17 SHE may split its
two votes. Each ballot is a vote transaction of its own, cast through the leaf the one before
it put back, and pays its own levy.

### A lock is a leaf that is spent and re-made

The open point of section 22 was how to keep a withdrawn lock out of later ballots, claims
and votes when a proof hides which lock it opens. The answer is the one the coins already use:
a lock's state is a leaf of the lock tree, and every Reserve action spends that leaf by showing
its nullifier. A claim or a vote puts a fresh leaf for the same lock back; a withdrawal does
not. A withdrawn lock therefore has no unspent leaf, and nothing can be proven for it again.
No list of withdrawn locks is kept and no proof of absence is needed.

- Leaf: `H(lockLeaf, lock commitment, id, unlock epoch, next period)`. The node makes the first
  leaf of each slot when the lock transaction is mined: id is the slot's first commitment,
  unlock epoch is the epoch after the one it was made in, next period is the first full period
  it is held for (the grace window and the cutoff of section 22 decide it). Periods are
  numbered 16 an epoch; the heights of a period come from where its epoch started.
- Lock nullifier: `H(lockNf, nullifier key, rho of that leaf's commitment)`, in its own spent
  set. Two leaves of one lock have different rho, so two actions of one lock cannot be
  linked, save one case: a vote, a withdrawal or a claim shown and never held (section 37)
  leaves its leaf unspent, so the lock's next action shows the same lock nullifier.
- A re-made leaf keeps the value, the owner, the id and the unlock epoch; only rho, the blind
  and (after a claim) the next period change. The proof shows this; the chain sees only a new
  leaf.
- An unused slot of a lock transaction holds 0 and can do nothing: every action shows the
  lock's value is one of the two units.

### One transaction shape for the three actions

A Reserve action has one lock leaf in, one note in (real or a dummy of value 0), at most one
lock leaf out and one note out. Public: both anchors, both nullifiers, the new leaf, the note
commitment, the fee, a number (a period or an epoch), the unit, the ballot tag and choice, and
the amount the chain mints. The proof shows the leaf is under the lock anchor and owned by the
prover, both nullifiers, the new leaf, the note, and `note in + minted = note out + fee`.

| Action | Number | Minted | Unit shown | Leaf out | Extra rule in the proof |
| --- | --- | --- | --- | --- | --- |
| Withdrawal | current epoch | the unit | yes | none | unlock epoch <= epoch |
| Stake claim | the last period ended | one period's locked return | yes | next period + 1 | next period in the same epoch as the number, and not after it |
| Vote | the epoch its ballot's result takes effect in | 0 | no | unlock epoch = number, period unchanged | unlock epoch <= number; tag |

- Withdrawal: allowed from the epoch after the lock was made (the lock unlocks at the end of
  its epoch). The note out holds the unit less the fee. Live locks of that unit fall by one.
- Stake claim: one lock, one period, in order. The claim does not show which period it takes.
  It shows the last period that had ended when it was made (ruling C-841); the chain checks
  that period has ended and mints the fixed amount for (unit, that epoch's rate); the proof
  shows the lock's own next period is in the same epoch and not after the one shown. So every
  claim made in the same period shows the same number, a run of catch-up claims does not count
  back to the block the lock was made in, a claim does not go stale when a period ends, and
  the amount shows the unit and the epoch, never the lock or its period. A period cannot be claimed twice: the old leaf is spent and the new one names the next
  period. Nothing is forfeited by claiming late. A period the lock was not held for in full is
  never reached, because the lock must be unspent when it claims.
- Vote: the number is the epoch the ballot's result takes effect in, the one after the ballot's
  own: a vote cast inside epoch E's vote window counts for E's ballot and names E + 1; one cast
  inside E's cutoff counts for E + 1's ballot and names E + 2 (C-1014, C-1017). The chain takes
  only that number. The lock's unlock epoch is the one after it was made, so `unlock epoch <=
  number` lets a lock vote in the epoch it was made in, the cutoff included, from the block its
  leaf sits under an allowed lock anchor; the proof is unchanged. While an epoch waits for its
  first deposit the rule names no epoch to cast in, and no vote is taken (`reserve_waiting`).
  The ballot tag is `H(ballotTag, spend secret, id, number)`, computed inside the proof: one
  lock has exactly one tag in a ballot, the same on every one of its ballots there, and tags of
  different ballots or locks cannot be linked, save the case of the lock nullifier above (a
  dead vote, withdrawal or claim and the lock's next action). The leaf put back keeps the id,
  so the lock's next ballot has the same tag: a lock never counts twice. The chain keeps the rules of
  section 22 (eight ballots a tag in a ballot, cutoff and next epoch together, the last counts,
  one ballot of a tag a block, never more tags than the ballot's locks). The note in pays the
  levy, as the whitepaper asks of every vote. The unit stays hidden: the proof shows the lock is
  of one of the two units, not which (save the case of the lock nullifier above: a dead vote,
  withdrawal or claim is linked to the lock's next action, and a claim or a withdrawal shows
  the unit).
  The choice is public and bound by the transaction digest.

### When an epoch starts (rulings C-836, C-838)

Epoch 0 starts at block 0 and runs one epoch length. Every later epoch starts with the block
that holds the first lock deposit mined after the epoch before it ended; that block is the
epoch's block 1. No number of blocks without a deposit starts an epoch, so no empty epoch rolls
forward. A lock carried over from an earlier epoch does not start one; only a new deposit does.
The ledger records where each epoch started, and every window (grace, cutoff, vote, the 16
periods) is counted from there.

While an epoch waits for its first deposit:

- locks made in ended epochs are unlocked and can be withdrawn (the withdrawal names the epoch
  that waits);
- periods that ended can be claimed; no period of the waiting epoch has begun, so nothing
  accrues;
- no vote is taken, the block that holds the starting deposit included: the rule names no
  epoch to cast in until the epoch starts (`reserve_waiting`). The votes cast in the cutoff of
  the epoch before stand in the waiting epoch's ballot.

When the deposit comes, locks carried over accrue from period 1. The epoch's ballot is the one
the cutoff before it opened: the locks live when that cutoff began and every lock made since,
a lock withdrawn during the cutoff or the wait included, so the votes it cast there are within
the count. The lock that starts the epoch is in its grace window (held from period 1), may vote
in the epoch, and, like every lock, unlocks in the epoch after the one it was made in. The rate
of an epoch and the ballot result of the one before are fixed when the earlier epoch ends, not
when the next one starts.

The block pot does not wait: it steps once every epoch length in blocks from genesis.

A ledger is told its network's Reserve settings (the clock and the initial rate); it assumes
none. One table maps each network name to its settings, and a ledger built without them is an
error, never the developer network's clock.

### Reserve rate

The rate is a whole number of basis points for one epoch, fixed by rule when the last block of
the epoch before is applied, and unchanged for that epoch. Nothing else can set it: there is no setter, no
vote, no field in a block. The rule is handed the epoch, the rate of the epoch before and the
network's settings, and nothing of the ballot: no ballot result changes the rate (whitepaper
section 10; ruling C-838). The initial rate is a setting of each network; it is carried forward
from epoch to epoch. On all three networks it is 281 for now, the genesis figure of the attested
bundle in the repo's Reserve specs, a placeholder until the mainnet figure is decided (ruling
C-836). A lock's return for one full
period is `floor(unit * rate / (10,000 * 16))` rho. A claim for an epoch whose rate is not
fixed yet is refused; an unknown rate is never read as 0. The chain keeps the public sum of all
locked return minted.

### What follows from the design, for the record

- A lock stays live, and keeps accruing, until it is withdrawn.
- A wallet claims its ended periods before it withdraws; after the withdrawal no claim exists.
- A lock that votes and is withdrawn later keeps the ballots it cast, and stays in that
  ballot's count; it cannot cast another (the ballot spent its leaf and a withdrawal puts none
  back). A lock withdrawn before a ballot opens is not in that ballot's count.
- A lock that has voted cannot be withdrawn until that ballot has closed: the leaf a vote puts
  back names the epoch the vote names as its unlock epoch (Owner ruling C-1223 P2), so a unit
  cannot vote, leave, be locked again and vote a second time on one ballot.
- After an action the new leaf is usable once an anchor holds it (9 to 16 blocks), the same
  wait as a note.
- Each action adds one leaf to the lock tree and one nullifier to the lock spent set.

Rules: `crypto/qr/reserve.js`, `crypto/qr/reserve_tx.js`, `crypto/qr/ledger.js`. Circuit:
`crypto/native/qr/binius-spend` (one shape per action: `reserve-withdraw`, `reserve-claim`,
`reserve-vote`; each proof is 351,152 bytes, the size of a spend). Tests:
`crypto/qr_reserve_tx.test.js`, `crypto/qr_reserve_claim.test.js`,
`crypto/qr_reserve_vote.test.js`, `crypto/qr_reserve_epoch.test.js` and the real-prover tests.

## 26. The share DAG and the credit windows (whitepaper section 5; rulings C-843, C-844)

Rules: `crypto/qr/share_dag.js`, wired into `QPayout` (`crypto/qr/payout.js`). Test:
`crypto/qr_share_dag.test.js`. Ruled numbers (C-844): a window of 8 times the block's target
work; a share floor that follows from the block's own target with 128 floor shares a block; pool
fee rates of 0.5%, 1%, 1.5% and 2%.

### Work, tiers and the floor

- A block's target work is `2^bits` units, rounded down, where bits is the header's base-2
  logarithm with 16 fraction bits (as in v12). It is worked out in whole numbers only, so every
  node finds the same figure.
- A share of tier t is `2^t` units of work. The tier is the high byte of the header's nonce and
  is also in the coinbase, so it is inside the share hash twice over.
- The share floor is the lowest tier at which a block's worth of work is at most 128 floor
  shares. It has no state of its own: the difficulty rule already follows the hashrate, so the
  floor does too. No tier is above the block's target work. At 17 bits the floor is tier 10 and
  the top tier is 17.
- A hash meets w units of work when the hash, read as a whole number, times w is below the size
  of the hash space. The proof-of-work hash is handed to the DAG as a function, as the proof
  verifiers are handed to the ledger; the coin rules do not hash. On every book but regtest's
  it is ShearHash and nothing else (section 29); the developer stand-in (SHA-256, test kit
  only) is for regtest.

### A share

A share is a candidate header and its coinbase. The coinbase is 99 bytes: the share's
commitment 48, tier 1, pool fee rate 2 (basis points, 0 or one of the four listed rates), pool
commitment 48 (zero without a fee). Its digest is the coinbase digest under the header's body
root, so the commitment, the tier and the fee are inside the share hash: a new commitment needs
new work, and a share cannot be shown again at another tier or with a fee added.

A share is checked with its header, its coinbase and its template (the other parts of the body
root: three tier roots, three ledger roots, the DAG root, three counts, the counted bytes), never with a body. It
enters the DAG when:

- its coinbase is under its header, and the nonce's tier byte is the coinbase tier;
- it builds on one of the last eight blocks (as many as the payout window is long, C-845), and
  its target is the one the difficulty rule
  gives after that block at its timestamp;
- its tier is at or above the floor and not above the block target, and its hash meets its tier;
- its commitment is not zero and was never seen before, as a share's or as a pool's;
- with a fee, its pool commitment is not zero, not its own and never seen before; without a
  fee it has none;
- the share (its id and its hash) is not in the DAG already.

A node keeps every commitment for good. It keeps a share's id and hash only while the share's
parent is one of the last eight blocks: after that the share is refused as stale whatever its
id, so the two sets do not grow with the chain (C-845). That holds for a share on the oldest
of the eight too: the block that commits it pushes its parent out, and its id and hash go in
that same step (C-847 item 4).

### What a block commits

A block's own header is a share of its finder, with the same checks, built on the tip, and its
same hash also meets the block target. The block lists the other shares it commits for the
first time, in ascending order of share id (the hash of the header), so the order is not the
block maker's choice. Its DAG root is one hash over the previous block's DAG root and a binary
hash tree of the ids it commits for the first time: the listed shares and the previous block's
own header share. A block that leaves that header share out, or states any other root, is
refused.

A block lists at most 1,024 shares (what a window holds in floor shares), and their work
together is less than the block's window, 8 x target work (C-845). So every unit of every share
a block commits is inside at least one of that block's windows: no share can be final before a
block has paid it while its hash bonus goes to others. A block with more is refused
(`block_share_count`, before any share is hashed; `block_share_work`). A share that does not
fit waits for the next block. The cap is on share work, not bytes: a share takes no space in a
block's body and is not counted in the block's size or its size penalty.

### The line of credited work and the windows

Every node keeps the committed shares on one line of credited work: a block's listed shares in
id order, then the block's own header share. Units of work are counted along the line.

A block with a finder's share of `top` units pays `top` windows, one ending with each unit of
that share; each window is the most recent 8 x target work units up to and with that unit. The
block's total is split by how many of those windows each unit is in, which is the whitepaper's
average: a unit `d` places above the start of the first window is in `min(d, top)` of them. The
weights are whole numbers and add up to `top x window`, and the total is split in line order
with the finder's share last (section 19), so a block pays exactly its total to the last rho.

- Work the line does not hold (a young chain) is credited to the finder's share.
- The hash bonus is paid once per unit: on the work a block commits for the first time, the
  previous block's header share among it.
- A share is final when its last unit is behind the start of a block's first window. Its whole
  accrued credit then enters the claim tree as one leaf (section 17), and its pool's fee as
  another. A share that was paid nothing has no leaf.
- The start of the windows never moves back. If the target rises and a later window would
  reach behind work that is already final, that part is credited to the finder's share
  instead. So a final share is never paid again and a claim tree leaf is never added to.

`QPayout.applyBlock(txs, block)` checks the block against the DAG, takes the pay statement it
gives, applies the ledger and the payout, then commits the DAG. A refused block changes nothing
in any of the three.

What a share's template shows: everything a header covers besides the share's commitment,
tier, fee rate, pool commitment and nonce is the same for every share built on one template.
So any node can group the shares of one template with each other, and when a solo block's
announcing node is seen as its finder, the other shares of that block's template can be seen as
that node's too. Such a group is never linked to its maker's claims or wallet: claims are
zero-knowledge. This is the disclosure whitepaper section 5 states; mining software limits it
by taking a new template often.

The difficulty rule and the binding of a block's template to its own body and ledger are in
section 27. Shares between peers, and the pool of shares a node holds for its next block, are
in section 34.

## 27. The node's chain: header, body, mempool and pruning (C-843 item 4b)

Rules: `crypto/qr/node.js` (`QNode`), `crypto/qr/difficulty.js`, `crypto/qr/mempool.js`, with
`QPayout.applyBlock` and `QPayout.candidate` (`crypto/qr/payout.js`) and `QLedger.stateAfter`
(`crypto/qr/ledger.js`). Tests: `crypto/qr_node.test.js`, `crypto/qr_node_cycle.test.js`,
`crypto/qr_node_hardening.test.js`, `crypto/qr_ledger_atomic.test.js`.

### Difficulty

ASERT anchored at genesis, in whole numbers: the bits of the block after a parent are the
genesis bits plus `(parent height x 90 s - (parent time - genesis time)) / 2 h`, in 1/65536 of
a bit, rounded to the nearest. A parent on schedule gives the genesis bits; two hours ahead of
schedule doubles the work. Bits stay between 4 and 62.99. A header's time must be after its
parent's, and it does not move the header's own target, so a share's maker cannot pick its
target by its timestamp. The two-hour half-life and the 4-bit minimum are v12's; v12's
emergency ease is not carried over (the whitepaper has none). Regtest starts at 6 bits.

### What a block is, and what its header commits to

A block on the wire is `{ header, coinbase, template, shares, txs, next }`. The template is the
eleven parts of the body root that are neither the DAG root nor the coinbase digest: the three
tier roots of the body (cores, ciphertexts, proofs), the note, claim and lock tree roots after
the block, the next-body root (section 37), the item, nullifier and claim-nullifier counts, and
the bytes the block counts; with it the DAG root. `next` is the list the next-body root is of.

### The kinds a block item may be (R43)

The set of transaction kinds is closed. A block item is a plain spend (it names no kind), a
Reserve lock transaction (`lock`), a batch of 2 to 8 plain spends (`batch`), a DINS claim
(`claim`) or a Reserve claim, vote or withdrawal (`reserve`); a spend inside a batch names no
kind. `QLedger.checkBlock` refuses any other kind before anything else of the item is read
(`tx_kind`, with the item's index), so the mempool, a block and a sync refuse it alike (test
`crypto/qr_tx_kind_node.test.js`). A new kind is a hard fork: every node must take it, so it
comes only with a rule change all nodes run, from a height ruled for it, never as a kind a node
may skip. (A kind reserved now and refused until such a height, as card SY-11 asks for the
Shear Buidl, would still need that change to turn it on.)

`QPayout.applyBlock(txs, block)` takes a block or leaves everything as it was:

1. The share DAG checks the block's own header share first (its proof of work is the cheapest
   check), then its shares, the DAG root and the windows (section 26).
2. The ledger checks the transactions (`checkBlock`); the payout works out the total and the
   credits that are final.
3. The template must be exactly what these transactions and this ledger give:
   `bodyTemplate(blockBody(txs), ledger.stateAfter(checked, credits))`. `stateAfter` works the
   roots and counts after the block out without changing the ledger, final credit included. Any
   other template is refused (`block_template`): the body and the state after it are the
   chain's, not the miner's.
4. Ledger, payout and DAG are committed. The ledger must then stand exactly where the header
   said. If it does not, or anything fails once the commit has begun, that is a fault in these
   rules (`qr_payout_state`), never a refusal of the block: the node stops (`QNode.halted`) and
   from then on takes no block and no transaction and gives no template (`node_halted`).

`QLedger.checkBlock` now refuses everything `commitBlock` could refuse: a block that withdraws
more locks of a unit than the chain holds live is refused in the check
(`reserve_live_locks`), so a commit never stops half way.

`QPayout.candidate(txs, shares, timeMs)` gives a miner the template and the target for a block
on the tip; none of it depends on the miner's own header. `QNode.candidate` fills it from the
mempool.

`QNode.acceptBlock` also refuses a header more than 15 s ahead of the node's clock
(`block_time_ahead`; the block may be offered again; section 31 has the rule), stores the block
(header, coinbase, template, shares, body) and tells the mempool. The pool is not consensus: a
node takes a block on these rules alone.

The order of the checks is cheapest first (C-845): the header and its clock, the block's own
proof of work and its parent, its shares, and only then the body is hashed and a proof checked.
A block with a wrong parent or too little work costs the node one hash. What the node stores is
its own copy, byte for byte: a caller that changes the block it handed over changes nothing in
the store.

### Mempool

The ledger is the only judge. A transaction enters when the ledger would take it alone in the
next block, and leaves when it no longer would (mined, spent by another transaction, anchor too
old). The first transaction to show a nullifier keeps it; a later one is refused, never swapped
in, unless it is a valid replacement of a waiting send (R99; whitepaper sections 3 and 4). A
replacement is a plain send that shows exactly the waiting send's spend tags, dummies included;
has the same number of outputs, none of them an output of the waiting copy; raises the levy by
at least 100 rho (`REPLACE_MIN_RAISE_RHO`; Owner ruling SY-5 A, C-940; the 1-rho levy floor
is unchanged); and comes while
the send has been replaced fewer than three times here. It is judged from public halves alone,
then its new proof is checked, and it takes the waiting copy's place. A waiting batch is
replaced the same way (Owner ruling C-1005, SY-28 A item 9): by a batch that shows exactly the
same set of spend tags over all its spends, has as many spends and each spend as many outputs,
none an output of the waiting batch, and raises the batch's levy by at least 100 rho once for
each spend (one spend may carry the raise of another, C-957; the cap per spend and the floor
are the ledger's, checked after); its copies count toward the same three. The wallet builds it
with `honestQBatchReplace`. The same body again, a partial overlap, a send for a batch or a
batch for a send, and a mining claim, lock or Reserve transaction are conflicts as before.
On the stem (`peer.js`) payments do not compete. Each payment
handed in, or given by a peer, is a stem of its own: it goes by its giver's slot (or the node's
own, for a hand-in), on its own embargo. No stem is compared with
another, so a node that holds a payment of a coin answers another payment of that coin as a node
that holds none does: one check, ok, sent on. Which payment of a coin stands is decided only in
the open, by the rules above, as each is opened: the first in the open keeps the coin, a
replacement must pay more, and what the rules refuse is held no more. So a speed-up stands
whether it opens before or after the payment it replaces, and one that raises the levy by too
little is answered ok and refused as it is opened: a wallet checks the raise before it hands it
in. A payee is shown only what is in the open, so never a payment that is refused as it is opened;
it may be shown one that its replacement then takes the place of. A wallet that raises the levy
only once its payment is in the open adds no such case. A block that spends a coin ends every
held payment of that coin. The stem keeps the group of every peer that gave it a copy (all of
them, each at the cost of a check), and no edge of them is its edge: not
where a copy goes, not where a copy still waits for room, and not where it goes when its edge
goes later. With no other edge it waits
for an edge or for its embargo (C-935 item 1).

The count of copies is each node's own, kept in memory (mempool policy, not consensus: each
spend tag is still spent once on chain). It counts the copies the node took in the open, into its
mempool, and nothing else: what was only ever on a stem uses up none of the
three, and leaves no trace in the count. The mempool records each send's copies by the tags it
shows: each copy's digest and its number, 0 for the first. The record outlives the copy (mined,
out to make room, given back by a reorg). It holds 4,096 sends (`MEMPOOL_COPIES_MAX`) plus the
sends still waiting: when full it forgets the oldest send that does not wait in the mempool. A
restart clears it. A node that saw only later copies counts from there; a send out to make room
and built again by its wallet is a new copy and counts as the next.

A selection for a block is ordered by levy per byte, kept within the size median unless the
miner asks for more, and passed by the ledger as one block; a transaction the ledger will not
take beside the others waits (one ballot of a tag a block, for one). At 192 MiB the mempool
makes room only for a transaction that pays more per byte than the poorest it holds. The
mempool is not consensus.

Hardening (C-845):

- A conflict is found from a transaction's public half before any proof is checked, so a
  second spend of a coin the mempool already holds a spend of costs no verification.
- Equal rates are ordered by transaction digest, never by arrival, in a selection and when
  room is made. A block's order tells nothing of when its maker first saw a transaction.
- After a block the mempool checks only what a block can change for what it holds: the
  nullifiers and the anchors (`QLedger.stillTakes`), and the size limit. The proofs were
  checked on the way in. A Reserve transaction is the exception: whether the Reserve rules
  still take it (the epoch it must name, the ballot it counts in, the ballot counts) moves with
  the height, so it goes through the whole check again. What the chain mints for it does not move:
  the transaction fixes it (nothing for a vote, the lock's unit for a withdrawal, a period's
  return at the rate set once for the epoch a claim names).
- The node remembers a verifier's verdict for the same public inputs and the same proof bytes,
  so a proof taken into the open is verified once across mempool, template and block. (One
  that was on the node's stem is verified there with nothing kept, and once more when it is
  opened or a block brings it: section 34.) Only a verdict is kept: the
  proof verifies, or the verifier refused it. A verifier that could not give one
  (`verifier_error`, `public_inputs`) is asked again the next time. Each verifier's memo holds
  4,096 verdicts and drops the one used longest ago, one at a time. Its key is a hash over a
  fixed tag, the verifier's kind, the proof's length, the proof bytes and the public inputs.

### Pruning (C-831 card B)

`QNode.pruneProofs()` drops the proofs of every stored block 1,000 blocks or more below the
tip and keeps the proof root, so the body still checks against its header. `bodyAllowed`
(`crypto/qr/block.js`) is the rule for a body a node holds, serves or is offered: it must
belong to the header, and a body without its proofs (or its ciphertexts) for a block fewer than
1,000 below the tip is refused (`proofs_pruned_early`, `delivery_pruned_early`). The node never
drops ciphertexts.

The node runs the job itself (owner order C-1194): after a block is taken on the tip, after a
branch is taken, after a sync, and once when it opens; never in the middle of a branch change
or a sync. Each run looks at `PRUNE_STEP` (16) blocks and as many more as the tip just moved
by, so a node far behind with it catches up over the next blocks. A store that cannot read or
write a body does not stop the chain (`pruneFault` holds the reason, and the next run tries
again from the same block). Since every node prunes as its tip moves, a peer may send a block
without its proofs that was still 999 below the tip a sync's headers were given for: the
syncing node ends that sync with no one at fault and begins again on the peer's headers as
they are now (`crypto/qr/peer.js`, `BLOCK_RACES`). Tests: `crypto/qr_node_autoprune.test.js`,
`crypto/qr_peer_prune_race.test.js`.

The disk store and restart are in section 30, fork choice and reorgs in section 31, and sync
from bodies without proofs (STOP-POINT-1 gap 13) in section 32, and peer-to-peer relay with
the stem phase in section 34. Not built here: the claim wallet.

## 28. The real verifier in the node path, and the regtest end-to-end run (C-843 item 4c)

Rules: `crypto/qr/binius.js`, with the public halves in `crypto/qr/spend_export.js`. Tests:
`crypto/qr_binius.test.js` (no binary needed) and
`crypto/native/qr/binius-spend/regtest_e2e.test.mjs` (the real prover and verifier).

- `biniusVerifiers({ bin, workDir })` gives the five verifiers a ledger or a node takes (spend,
  lock, batch, claim, Reserve), with `proofBytes` and `proofWire` for byte-string proofs. Each
  check writes the public half of the circuit's input file from the public inputs the ledger
  worked out, writes the proof bytes beside it, and runs the repo-built 128-bit
  `shear-qr-binius-spend` binary as a fresh process (`verify`). Nothing of a witness reaches it.
- The code rate is pinned at 1/8 (`logInvRate = 3`), the setting of every measured size and of
  the 128-bit figure. It is a constant of the module, not a parameter of a node or a wallet, and
  the module refuses to load if the coin rules name another rate. A proof made at another rate
  does not verify.
- The verifier fails closed. A proof that is not a byte string, is empty or is larger than any
  shape's proof is refused before a process starts; public inputs of another shape are refused.
  The binary and the work folder are named by the caller: there is no default, and no system
  temp folder.
- A verdict is one exact line on the standard output of a process that ended by itself with the
  matching exit code: `VERIFY_OK` with exit code 0, or `VERIFY_REFUSED` with exit code 1 (C-845).
  The process is started without a shell, with a time limit (120 seconds for a check, 600 for a
  proof) after which it is killed, and with a limit on its output. A process that was killed,
  timed out, could not start, ended with another code, printed both verdicts or printed a
  verdict line that is cut short gives `verifier_error`. That is still a refusal, but it is no
  verdict on the proof: the node does not remember it (section 27).
- The work folder is the user's alone. It is made with mode 0700 if it is not there, and a
  folder that a group or others can open, or that another user owns, is refused. Every file is
  made new, with mode 0600, and removed when the call ends, whatever the process did.
- Work files a process left behind when it was killed in the middle of a call are removed
  the next time the folder is set up: the file pairs named for a process that is gone, and
  nothing else (C-847 item 6).
- `biniusProver({ bin, workDir })` is the wallet's side: a builder of the kit leaves the proof
  open (`openProof`) and `seal()` proves the built transaction. The witness file is written to
  the wallet's own work folder for the prover process and removed when the call ends.
- The clear-witness test kit (`crypto/qr/dev_kit.js`) is loaded by test files only. The node,
  the real verifier and the builder kit do not load it, and a ledger refuses a clear-witness
  verifier on any book but regtest's.

The end-to-end test runs the whole cycle on `shear-regtest-q1` through a `QNode` with these
verifiers: mine shares (with a second miner's shares, some through a pool), three DINS claims of
eight shares each, a spend, a Reserve lock, a stake claim, the end of epoch 0 and the deposit
that starts epoch 1, a vote, a withdrawal, and a wallet batch that spends what came back. Every
proof is made by the real prover and checked by a fresh verifier process; every transaction goes
in by the mempool and every block by `acceptBlock`. It also shows the node refusing a
clear-witness proof, another transaction's proof, a changed proof, a changed fee, a proof made
at rate 1/4, and any proof when the verifier cannot run. Measured on the pool server: 544
blocks, 11 proofs, 15 verifier processes, 48 seconds.

The proof of work of that run is real as well since C-845 (section 29): ShearHash over the
128-byte header for every block and share. Its first block comes four hours late, so the target
falls to the lowest (4 bits) and the 544 blocks are mined in minutes.

Not built here: a verifier that stays loaded between proofs (the binary is started once per
proof) and the block verifier of section 24 in the node path.

## 29. The proof of work: ShearHash over the 128-byte header (C-845)

Rules: `crypto/qr/pow.js` (`shearHashPow`), over `crypto/shear_hash.js` and the ShearHash addon.
Tests: `crypto/qr_pow.test.js`, and the end-to-end run of section 28.

- The proof-of-work hash of a block and of a share is ShearHash-v3, unchanged, of the 128-byte
  header. A share is a candidate header; a block is a share whose same hash also meets the
  block target (section 26). The id of a block stays the SHA-384 header hash; the two are
  separate.
- ShearHash keys RandomX from header bytes 4 to 99 and 108 to 111. The header was laid out for
  this (the layout is at the top of `crypto/qr/block.js`): those bytes are the parent's hash, the body
  root and the target. So the key is the block's own contents, as whitepaper section 2 asks, and
  holds no time and no nonce: one search keeps one key. A share's commitment is in its coinbase,
  under its body root, so every share has its own key, and a new commitment needs new work.
- A hash that could not be made is never a digest: `shearHashPow` throws, also on an all-zero
  result, and the share DAG refuses the share or block with `pow_error`, which is this node's
  fault and no verdict on the share.
- Every network but the developer network takes the real things and nothing else. A share DAG
  on such a book asks for the mark `pow.js` puts on ShearHash (`qr_dag_real_pow`). A ledger on
  such a book asks for the mark `binius.js` puts on its verifiers and its `proofBytes`, on all
  five verifiers and none missing (`qr_ledger_real_verifier`). The marks are not registered
  symbols, so other code cannot make them; a wrapper around a real one does not carry it,
  except the node's own verdict memo. The marked test stand-ins are still refused by name
  first (`qr_dag_dev_hash`, `qr_ledger_clear_witness`). Regtest takes any of them.
- The builder kit builds for the book of the ledger it is given. Only a call with bare trees
  and no ledger, a circuit test, falls back to regtest's book.

Measured on the pool server, one core, light mode: 23 ms a hash with the JIT and 91 ms with the
interpreter while the key stays; a new key costs about 140 ms more. A node checks each share
with its own key, so a share costs about 0.16 s (JIT) or 0.23 s (interpreter) to check: about
20 to 30 seconds of one core for a block that commits the expected 128 floor shares, and up to
4 minutes for one that commits the most a block may (1,023). The 140 ms is RandomX light mode
making its 128 MiB cache for a new key, and every share has its own key (above), so a cache
of keys would save nothing: no two shares share one.

What is bounded (C-847 item 6):

- **No header is hashed twice.** `shearHashPow` keeps the hashes of the last 4,096 headers it
  made (a digest only, never a failure; the caller gets its own copy). The same share is asked
  for when a miner's template is made and again in its block, a header in a sync alone and
  again with its body, a held block when it is held and again when its branch is taken: each
  of those now costs one hash, not two.
  The node keeps hashes too, whatever hash it was given (C-853 item 11): the last 8,192, by
  the header's bytes (`HASH_MEMO`, more than a full share pool and a sync's headers
  together). The share pool is judged again by the DAG whenever the chain moves, and that
  used to hash every held share again, up to 4,096 of them for each block; it now costs no
  hash for a share the node holds. A chain that is synced is hashed when its headers are
  checked and not again when its blocks are applied, and a block told by its header first
  is hashed once. One case is left out on purpose: a share a peer hands to a node, as a
  stem or in the open, is hashed anew (`QNode.verifyAnew`, which also goes past the
  hashes ShearHash keeps, by the way it marks with `HASH_ANEW`), so that the answer
  takes a node that holds the share on its stem the time it takes a node that never
  saw it (section 34). A node that never saw a
  share pays one key set-up and one hash for it: every share has its own key, and the
  ShearHash addon keeps only the RandomX key it used last (a header of that key is hashed
  without the set-up, which is most of the cost). So that is what the hash made anew
  costs, whatever came before (but two of each while a sync's work runs: section 24) (owner ruling, C-885: "size the budget for the stem-route
  cost so those nodes also get 2x, and skip re-checking a share that was already checked
  privately"; `pow.js` `hashAnew`). The header is hashed itself, kept or not, so that
  the key in place after it is the header's own, as at a node that never saw it (C-897
  item 1: a header whose hash was kept was not hashed, a header of a key drawn at
  random was in its place, the cover, and that key was left in place; the next header
  of the share's key, another nonce of its search, then cost a set-up at a node that
  held the share and none at one that did not). Where the header's key was not the one
  in place it is set up, and that is the cost. Where it was, the set-up it did not need
  is waited out on the node's thread. A set-up is taken for the header's own when the
  addon's count of set-ups rose while the header was hashed and the hash took more
  than 0.6 of the wait (C-898 item 1: the count alone was taken. It is the whole
  process's count, so a key set up elsewhere in that time, a miner's, made ahead on a
  thread of its own, let a header with its key in place go without its wait and put
  its short time among the set-ups timed). A set-up quicker than that is taken for
  none, on the safe side: waited out as well, and not timed. So that the wait still
  follows a host that grows quicker, a header of a key drawn at random (a cover: a
  set-up for certain, and no one else's) is hashed and timed once a minute, before the
  header that comes then: 228 ms of each minute. That cover is made by the hashes made
  anew (what a peer sends, and every check that keeps nothing), never in the judging of
  a block; and five set-ups in a row that were made and were quicker than that make the
  next hash take the times anew, so a wait learnt in a slow moment does not stay through
  a sync of headers that are hashed on the thread. How long a set-up takes is timed on
  every hash made anew that is taken to have needed one, and on those covers, and the
  wait is the middle one of the last five such times on the backend: one slow one, a pause of the runtime, does not move it, and on
  a host where a set-up is slow the wait is as long as a set-up is there. It is never
  more than twice the quickest of the five, or twice what a share's check is taken to
  cost (230 ms) where that is more, so that a run of slow ones does not hold the
  node's one thread for as long while a quick one is among them. (C-894 item 3 had the
  quickest of the last five and never more than 460 ms: on a host whose set-up takes
  longer than that, a header with its key in place was answered sooner than one with a
  new key. And the first hash of a process, which is slow, was one of the five.) Timed
  on the test host
  (`crypto/qr_dev/time_hash_anew.mjs`): 228 ms with the interpreter, where a hash with a
  new key is 226 and one with the key in place 90; 161 ms with the light JIT (160 and
  10). Before the first one made on a backend two headers of keys drawn at random are
  hashed, once: the first is the first hash of that backend and is not counted, the
  second is the first time. (Before C-885 the cover
  was hashed and then the header itself, each time, held or new: two set-ups and two
  hashes, 436 ms with the interpreter, twice what a share in the open costs.) The addon
  counts its key set-ups (`keyBuilds`: every one, those made for a hash and those a
  miner makes ahead of time for the key that comes next) so that a test can see them.
  The key the addon keeps is one for the whole process, so a hash made anew has an
  effect beyond itself, as any share's hash has: whatever is hashed next in that
  process, by any part of it (a block's check, a miner on the same addon), finds the
  share's key in place of its own and sets its own up again, once. That is
  bounded by the time a node gives to such checks (section 34). `time_hash_anew.mjs`
  prints one line for each backend and, given a path, adds the lines to a log there (a
  run on the test host is kept as `time_hash_anew.log` in its work folder,
  `QUILL_WORK_DIR`).
  **Every hash a node's check makes on its thread is made that way.** The
  node's hash (`hashOnce`, which asks `shearHashPow` for a timed hash), where nothing is
  kept for a header, makes it as one made anew; a miner's search, which asks for the plain
  hash, does not: a header whose key the addon has in place waits the set-up out. The key in
  place is that of the header hashed last, whatever became of that hash, and with the wait
  the cost of a header does not depend on what the node hashed before it. A header's
  key is its own, so a block's seats and a sync's headers wait for nothing; what waits is
  a header hashed twice in a row with nothing kept between.
  Two costs that grew with the square of a size are gone as well (C-854 item 5). The share
  pool no longer copies the marks of everything it holds (some 16,000 in a full pool) for
  each share it takes or judges again: the DAG reads them where they are. And a sync in
  parts reads the checked headers by their place in the run, and no longer copies those
  still to come for each part.
- **A block's share checks are capped by the rules**, not by a clock: at most 1,023 new shares
  and less than a window of new work (section 26). A time budget that refused a valid block
  on a slow machine would split the chain, so there is none.
- **A hash that cannot be made stops nothing for good.** Without the addon the hash comes
  from `ShearK-Miner --verify`; that process now has a time limit (30 s), is killed at it, and
  a process that did not end by itself gives no hash whatever it printed. The node reads that
  as `pow_error`, which is no verdict on the block (section 31).

**A block's seats are hashed on several cores (C-1117 item 9).** Code: `share_dag.js`
(`SHARE_AHEAD`, `checkSeats`), `pow.js` (`shearHashPowAhead`), `shear_hash.js`
(`shearHashBatchNow`), `native/shearhash.c` (`hashBatchNow`). Tests:
`crypto/qr_share_ahead_node.test.js`, `crypto/qr_pow_ahead.test.js`.

- The shares a block seats are the ones a node has to hash when the block comes. Before a
  seat is checked, the DAG offers its header and the next three (a round of `SHARE_AHEAD`,
  4) to the hash's several-core way, marked on the hash as `HASH_AHEAD`. On ShearHash that
  is the addon's four worker threads, each with a RandomX cache of its own. The call does
  not return until the hashes are made, so nothing in the node changes order.
- No check changed. The several-core way gives nothing to its caller: it keeps what it made
  in the hash's own memo, and each seat is then checked as before and reads its hash from
  the hash function. What is kept is a digest the same ShearHash made, and never all zeros.
  Where the addon has no such call, where it fails, or where it is off, nothing is made and
  each share is hashed by itself.
- What a bad list can cost is bounded. A seat that fails before its hash (a repeat, a stale
  parent, a bad tier) is never offered, and a seat that misses its work stops the list
  within its round: at most three hashes more than one at a time.
- A refused list leaves nothing behind that one hash at a time would not have left. The
  seats after the one refused were hashed with its round and never checked. The DAG tells
  the hash which headers the round offered (`HASH_AHEAD_DROP`, `shearHashPowDrop`), and the
  hash keeps no longer those it made ahead and was never asked for. Kept, the same seats
  would be answered sooner when they came again, and the time would tell a peer that this
  node had seen them. A hash that was asked for stays, as it would have.
  One case keeps them: a sync given up for a heavier run (peer.js `#lead`). The blocks of
  the run given up are mined blocks that may be given again, by the peer that led it or
  another, and their seats would be hashed again each time a run takes over; so the
  hashes made ahead for it stay where the hash keeps them, under its own bound (22 Dec
  2026). What they tell is that this node was syncing that run, which the peers that
  gave it know.
- A check made anew (`QNode.verifyAnew`, the open copies of section 34) offers nothing: it is
  to cost what one hash at a time costs. The workers' caches are apart from the one the
  one-at-a-time hash uses, so the key in place there is not moved.
- A worker's cache is allocated without the JIT flag and set up outside the addon's JIT
  lock; only the making of a JIT VM is under it. A light VM compiles its own code from the
  cache's programs and does not use the cache's compiled code. Before this the whole key
  set-up was under the lock, and the light JIT gained nothing from the workers.
- The workers hold about 130 MiB each once they have hashed (about 0.5 GiB; the addon gives
  the figure). They are first used only where that much and 512 MiB more is free; `SHEAR_HASH_AHEAD=off` turns the way off.

Measured on the pool server, three cores, 24 shares of their own keys: 143 ms a share one at
a time and 79 ms in rounds (light JIT); 264 ms and 132 ms (interpreter).

Still open: a block that seats the most a block may (1,023) is still more than a minute of
those cores. Checking shares as they arrive by gossip, and not when the block comes, is not
built here.

## 30. The node's store on disk, and restart (C-845 item 5a)

Code: `crypto/qr/store.js` (the store), `crypto/qr/state_codec.js` (the file form),
`dump()` and `load()` on the ledger, the share DAG and the payout, `crypto/qr/node.js`
(open, replay, snapshots). Tests: `crypto/qr_node_store.test.js`.

- **What is kept.** By height: each block's head (id, header, coinbase, template, shares) and
  its body, as two files; the height up to which the pruning job has dropped proofs; and
  snapshots of the node's whole state. A snapshot is everything a block can change: the three
  trees, the nullifier sets, the lock and ballot state, the Reserve rates, epoch starts and
  ballot results, the share DAG's window, frontier, commitments, ids and hashes, and the
  payout's pending credits, release times and totals. The mempool is not kept: a node that
  comes back starts with none.
- **The file form.** One header line (kind, byte count, SHA-256 of the body), then the value as
  canonical JSON with integers, byte strings, maps and sets tagged. A file that was cut,
  changed or is of another kind does not read back. Each file is written beside its place,
  flushed, and moved into place, and the folder is flushed after a move or a removal, so a
  stop at any moment leaves the old file or the new one. The file beside its place has a name
  of its own (process id and random bytes). The checksum is against damage, not against
  whoever can write the folder: the folder is the node's own, as its keys are.
- **The node's alone (C-847 item 5).** The folders are made for the owner only (0700) and one
  that is already there and lets others in is not taken (`qr_store_private`); every file is
  the owner's only (0600). A folder has one writer. A folder held by another live process is
  not opened (`qr_store_locked`); one left by a process that is gone is taken. Within one
  process the store opened last on a folder is its writer, and an earlier one can write no
  more (`qr_store_lock`). `close` gives the folder up.
- **Taking a folder is one step (C-848 item 3).** A holder puts a file `lock.<n>` in the
  folder, n one more than the highest there. The file is written whole beside its place and
  then linked into place, which the system does only if no file of that name is there: of
  many processes that try for the same n, one succeeds, and the others look again. The
  folder's holder is the one named in the file with the highest n; files below it are
  cleared by the holder. So a free folder, and one whose holder is gone, is taken by exactly
  one process, and no process ever removes a lock file another may just have made. The
  record names the process id, when that process started, the machine's boot and the store's
  own token: a process id that is in use again by another process, or a record from before
  the machine last started, is no holder. (Start and boot are read on Linux; elsewhere the
  check is that the process id is in use.) A holder that closes writes "no one" into its own
  file.
- **One folder, one chain.** The folder records the book and the genesis; a node of another
  chain does not open it (`qr_store_chain`).
- **Restart.** A node opened on a folder loads the newest snapshot that reads back and is of
  the stored block at its height, then takes every stored block above it through the same
  path a new block takes: proof of work, shares, proofs, header commitments. A snapshot is of
  its block only when the state it gives is the one that block's header commits to: the
  ledger's three roots, its two nullifier counts and its counted bytes, and the share DAG's
  root, against the stored block's template. A snapshot that does not read back, or is not of
  its block, is passed over and removed; with none left the node replays from block 1.
  A snapshot must also name the work its block's own record names.
- **What ends a stored chain, and what does not (C-848 item 2).** Only two things remove a
  stored block when a node opens: the block's file does not read back (its seal or its form is
  wrong), or the block is refused on a verdict. A disk or system error while reading (EIO,
  EMFILE, EBUSY, EACCES), a hash that could not be made, a verifier with no verdict, and
  anything else thrown on the way remove nothing: the node does not open
  (`qr_node_retry:<what>`) and may be opened again. A snapshot the disk could not give is kept
  the same way. A node or a store that does not open gives its folder up at once.
  A stored block that does not read back, or is refused, ends the chain before it: the node
  comes up at the block below and the files above are removed. A body already pruned of its
  proofs cannot be replayed, so the node keeps snapshots that reach below the pruning depth
  (below).
- **Parity.** The test runs two nodes on the same blocks, one in memory and never stopped, one
  on disk and opened anew at every step of a full cycle (shares, DINS claim, spend, Reserve
  lock, stake claim, epoch change, vote, withdraw). After each step the two are equal: the
  encoded state byte for byte, every held value, every stored block, and the next block one
  makes is taken by the other.
- **Snapshots.** One in 64 blocks by default (`snapshotEvery`; C-847 item 5: the whole state
  is not written and flushed for every block). The newest 16 are kept, and of the older ones
  each on a multiple of 64 blocks back to 1,000 blocks and one such step below the tip. So a
  restart, or a reorg, applies at most 63 stored blocks again. A snapshot is the whole state,
  not a difference; its size grows with the chain (commitments, nullifiers and tree nodes are
  kept forever).
- **Plan: what grows with the chain goes out of the snapshot.** Three sets only ever grow:
  the share and pool commitments (two 48-byte values a share at most), the nullifiers, and
  the leaves of the three trees. They are kept in memory and written whole in every snapshot,
  so memory and snapshot size grow with the age of the chain. The plan, not built in this
  slice, is one append-only file for each beside the blocks: a block appends its new entries
  and flushes before its head file is written; a snapshot then records only how many entries
  each file held at its height, so going back cuts the files to those counts and a snapshot
  stays the size of the moving state (windows, the line of shares, ballots, the last 100
  sizes). In memory each set becomes an index over its file: sorted 16-byte prefixes with a
  Bloom filter in front, about 20 bytes an entry in place of the 150 or so a set of hex
  strings takes now, and the trees keep only their right-hand edge and recent anchors. At 960
  blocks a day and the cap of 1,024 shares a block that bounds the commitment index at about
  20 MB a day at the very most, and at the few shares a block of a quiet chain at a few
  kilobytes. Until that is built, a snapshot of a long chain is large, which is the reason it
  is no longer written every block.
- **Pruned bodies.** A body whose proofs were dropped is written back in that form and stays
  so. The store's mark lets the pruning job go on from where it stopped.

## 31. Fork choice and reorgs (C-845 item 5b)

Code: `crypto/qr/node.js` (`acceptBlock`, the held blocks, the reorg), `crypto/qr/share_dag.js`
(the clock rule), `crypto/qr/mempool.js` (`afterReorg`). Tests: `crypto/qr_node_reorg.test.js`.

- **The clock rule is the chain's.** No header more than 15 s ahead of the checking node's
  clock is taken, a block's (`block_time_ahead`) or a share's (`share_time_ahead`). The rule
  is in the share DAG's own check of every header, so the payout, a template and a block all
  apply it; a DAG cannot be made without a clock. The node still asks first, before any other
  work. A header refused for its time may be offered again later. A stored block that is
  ahead of the clock when a node is opened means the clock is wrong: the node does not open
  (`qr_node_clock`) and gives up no block for it.
- **The work of a chain** is the sum of `blockWork(bits)` over its blocks. A node follows the
  chain with the most. Of two chains of equal work it stays on the one it saw first. Length
  does not count: two blocks on time outweigh four that came after a four-hour gap.
- **Held blocks.** A block that builds on a block of the chain no more than 1,000 below the
  tip, or on another held block, is held once its header holds: its time is after its
  parent's, its bits are the ones its parent gives, and its work is done at those bits. So a
  held block costs its maker a block's work. Then every part of it must be the one that header
  names (C-847 item 1), told from the block and its parent alone: the template and coinbase
  are under the header's body root (`share_coinbase`); the shares, each under its own header,
  give the template's DAG root on the parent's (`dag_root`); the seats, by their ids, give its
  seat root (`seat_root`); every share and seat, and the block's own coinbase and template, is
  whole, with nothing beside its parts (`block_parts`); the transactions give the
  template's three body roots, item count and counted bytes (`block_template`), and that is no
  more than the 48 MiB a fresh block may count (`block_bytes`). A block that fails any of these
  is not held and nothing is remembered against its header, so a changed or padded copy of a
  block cannot take the block's place, push other branches out, or get its header refused
  later. The delivery leaf hashes an item's ciphertexts in a row with nothing between them,
  so a body is made, and read back, only from whole ciphertexts: the number its kind has (two
  for a spend or a lock transaction, one for a claim or a Reserve transaction, two a spend
  for a batch), each of exactly 4,873 bytes (`qr_body_cts`). The same bytes cut at other
  places are then no item at all, and the hash format stays as it is (C-848 item 1). The copy
  of the template that is held has the template's own parts and nothing else. Whether a held
  block is valid is not checked yet. A block on an
  unknown parent is refused (`block_orphan`), one already held or on the chain as
  `block_known`. At most 1,024 blocks and 128 MiB are held; when there are more, the end of
  the branch with the least work behind it goes first. Held blocks are in memory only.
- **The reorg.** When a held branch has more work than the chain, the node loads the newest
  snapshot at or below the fork, applies its own stored blocks up to the fork again, and then
  each block of the branch through the same checks as a block on the tip (proof of work,
  shares, proofs, header commitments). Then the store follows: snapshots and blocks above the
  fork go, the branch comes in, so a stop at any moment leaves a chain that ends on the new
  branch. The blocks that were left are held, so the node can come back to them.
- **A branch that does not hold.** If a block of the branch is refused, the node is put back
  exactly where it was (state byte for byte, tip, store, mempool), the block and everything on
  it are dropped, and its id is remembered (`block_known_bad`): a held block is the one its
  header names, so the fault is the header's and no other body mends it. That holds because
  a block is held only when every part given with it is its header's: the lists by their
  roots, and each share and seat whole, its own coinbase and template under its own header
  and nothing beside them (`block_parts` otherwise).
  And the id is not remembered where the reason can also name a fault
  of this node (`malformed`, public inputs that could not be written, a verifier it does not
  have): that branch is tried again when it is given again. The answer is
  `reorg_refused:<reason>`.
  A branch that was tried and not taken for a reason that is no verdict on it (those, and
  the faults of the moment below, a part dated ahead of the clock among them) is not tried
  again on the same tip before `REORG_AGAIN_MS` (30 seconds) have passed: given again
  sooner, its block is answered `reorg_tried`, at no work, which names no fault of the
  block or of its giver. Each try is the way back to the fork and the branch judged, on
  the node's one thread. (The time of a try is charged to no connection: a branch may be
  most of it other peers' blocks.) The note is no verdict: the tip moving or the
  time passing ends it, it is bounded (1,024) and not kept past a restart.
- **A fault of the node is no verdict (C-847 item 3).** Beside the reasons just named, which
  can name a fault of either and for which the branch is dropped, three refusals never say
  anything about the block, and the branch stays held: the node could
  not make a hash (`pow_error`), a verifier gave no verdict
  (`...:verifier_error`: its process could not run or ran out of time), or a header is ahead
  of the node's clock (`block_time_ahead`, `share_time_ahead`). When one of them stops a
  reorg, in a block of the branch or in one of the node's own stored blocks on the way back to
  the fork, the node is put back where it was, the branch stays held, nothing is remembered
  against it, and the node does not stop. The answer is still `reorg_refused:<reason>`; the
  branch is tried again when its last block is offered again. When one of them meets a node
  that is opening on its stored chain, the node does not open (`qr_node_retry:<reason>`, or
  `qr_node_clock`) and no stored block is dropped; it is opened again later.
- **The mempool.** After a reorg everything held is offered to the ledger again as it now
  stands, then the transactions of the blocks that were left, in their order. What the new
  chain already spent or no longer takes is not held; the rest waits for a block again.
  The shares those blocks committed go back to the share pool the same way (C-853 item 7):
  a share the new chain has not committed, and whose parent it has, rides in a later block,
  so a miner does not lose a share because the block that carried it lost.
- **How deep.** A node goes back only as far as it can check: to a fork from whose nearest
  snapshot every stored block still has its proofs. Blocks 1,000 below the tip may have lost
  theirs, so a fork near that depth is refused (`reorg_too_deep`) and one below it is an
  unknown parent. The node then stays on its chain; it would need a fresh sync to follow.
  With the default snapshots (section 30) the reach is about 936 blocks, a day at 90 s.

Asking a peer for the chain behind a block whose parent the node lacks is in section 34. Not
built here: checking a branch's shares or proofs before it outweighs the chain.

## 32. Sync from bodies without proofs (C-845 item 5c; C-831 card B)

Code: `crypto/qr/node.js` (`syncChain`, `serve`, `headers`), `crypto/qr/payout.js` (the pruned
path of `applyBlock`), `crypto/qr/ledger.js` (`checkBlock` with a counted size), `crypto/qr/
block.js` (`prunedTxs`). Tests: `crypto/qr_node_sync.test.js`.

A node that starts after blocks have dropped their proofs cannot check those proofs. It checks
everything else, and takes a body without proofs only under 1,000 blocks of checked work.

- **Headers first.** The node is given the headers from its tip up. Each is checked alone: it
  names its parent, its time is after its parent's and not ahead of the clock, its bits are the
  ones its parent gives, and its work is done. No body is asked for until all of them hold.
- **Then every block, in order.** A block comes as a peer serves it (`serve`): coinbase,
  template, shares, seats, the list of the next block's transactions and its body. It is held
  to its header before it is judged: every part given is read as what the header names, at no
  hash and no proof check, and a copy with a part that is not is refused for that part
  (section 24). Then a body that still has its proofs goes
  through the same path as a new block, at any depth: every proof is checked.
- **A body without proofs** is taken only when its block is 1,000 or more below the last
  checked header (`proofs_pruned_early` otherwise), and never without its ciphertexts
  (`delivery_pruned`). It goes through every check but the proofs: the block's own proof of
  work, every share's, the DAG root, the pay statement, and for each transaction the levy
  bounds, the nullifiers (none spent, none twice), the anchors and the Reserve rules. The
  template the header commits to must be exactly what these cores, these ciphertexts, the
  proof root the body kept, and this ledger give: the three body roots and the note, claim
  and lock roots and counts after the block, and the counted bytes (`block_template`). So a changed core, ciphertext,
  proof root, share or coinbase is refused, and the state the node builds is the state every
  header on the way committed to.
- **All or nothing.** If one block does not hold, the node is put back where it was, store
  included, and the answer names the fault and its height.
- **The result** is the node that saw every proof: the test compares the encoded state byte
  for byte with the archive node's, the work, and every stored block; the synced node then
  refuses a second spend of a coin spent where it saw no proof, takes a spend of a coin made
  there, and takes the next block.
- **Restart.** A stored body without proofs is applied again as it is, with the size its
  template names, when a node has to rebuild from an older snapshot or from none.

**The size of a block without its proofs (owner ruling C-846, option A).** The size penalty
and the 100-block median count every byte of a block, proofs included, and a body without
proofs does not show that number. So the body root commits to it: one 8-byte number, the bytes
the block counted, beside the item and nullifier counts. Every share's template carries it, and
the header stays 128 bytes. For a whole block the node counts the bytes itself and the template
must name exactly that (`block_template`). For a body without proofs the node takes the size
from the template, which is under the header's work with the rest (`share_coinbase` if it is
changed); a peer serves no size of its own. The ledger still never sizes such a body below the
bytes it shows (`block_bytes_claim`).

**A thousand cheap headers are no cover (C-847 item 2).** The difficulty rule lets a chain whose
blocks come hours apart fall to the lowest difficulty, so 1,001 headers can cost almost
nothing. A body without proofs is therefore taken only when, besides the 1,000 headers above
it:

- the headers of the chain being synced show at least `minPrunedWork` in all
  (`pruned_work_floor`). A node of a network must be given that figure, above zero, from the
  chain it means to follow (`qr_node_pruned_work` when it is not); only the developer network
  may run without one;
- the node has seen no chain of checked headers with more work than these
  (`pruned_work_behind`): its own chain, a held branch, or headers given for an earlier sync.

**Leaving a chain from genesis.** A node more than 1,000 blocks up a chain cannot go back to a
fork below that (`block_orphan`, section 31). It is not held there: `syncChain` also takes
headers that start on genesis. If they show strictly more work than the node's own chain
(`sync_not_heavier` otherwise, before any body is asked for), the node builds the other chain
from the empty state in a staged store beside its own (`stage`), under the same checks as any
sync. Its own chain stands until the last block of the other has been checked; then the staged
chain takes the store's place in one step (`adopt`: a mark is written first, and whoever opens
the folder next finishes the move). If a block does not hold, the node is on its own chain
again exactly, in memory and on disk. The transactions of the chain given up are not read back
into the mempool.

The peer-to-peer messages that carry headers and served blocks, choosing among peers, a sync
taken in parts (`take`: the first blocks of the headers are taken and checked with all the
headers above them, and the rest follow in later calls) and a branch that is not on the node's
tip are in section 34.

## 33. The peer link: X25519 plus HQC-1 (roadmap R164; rulings C-851, C-852)

Code: `crypto/qr/link.js`, `crypto/qr/hqc.js`, `crypto/native/qr/hqc/`. Tests:
`crypto/qr_hqc.test.js`, `crypto/qr_link.test.js`, `crypto/qr_link_socket.test.js`, and the
crate's own tests.

Two nodes talk over a link that a listener cannot read, now or with a quantum computer later.
The link is not part of the chain rules: nothing in a block or a hash depends on it.

- **HQC-1.** The code-based half is HQC-1 as in the NIST draft standard FIPS 207 (HQC
  specification v5), from the RustCrypto `hqc-kem` crate pinned to one exact version
  (ruling C-852 Q1 A). Public key 2,241 bytes, ciphertext 4,433 bytes (the length section 20
  fixes for note delivery, which will use the same scheme), shared secret 32 bytes. The node
  reaches it through a small native module; the node draws all randomness itself from the
  system, so the module's functions are pure and the 100 official known-answer vectors run
  through the very calls the node makes. There is no fallback: without the module there is no
  link. The crate is a release candidate without an outside audit, and the standard is a
  draft: a final standard may change bytes.
- **No node identity (C-852 Q2 A).** Each end makes fresh keys for every connection and keeps
  none. The link hides traffic from anyone who records it. It does not prove who the peer is:
  someone who sits in the middle of a connection as it opens can read what is relayed on it.
  They can forge nothing, because every block, share and transaction is judged by the chain
  rules alone.
- **Handshake.** The initiator sends a hello: the text `QUILL-LINK`, a 2-byte version (1), the
  48-byte book id, an X25519 key (32 bytes) and an HQC-1 public key: 2,333 bytes. The responder
  answers with the same head, its X25519 key and an HQC-1 ciphertext to the initiator's key:
  4,525 bytes. A hello or reply of another text, version or book is refused before any key
  work, and so is an X25519 key that gives no secret or the all-zero one.
- **Keys (C-852 Q3 A).** HKDF with SHA-384 over the X25519 secret then the HQC secret, salted
  with the SHA-384 hash of the hello and the reply as each end saw them, gives a key for each
  direction and a 48-byte session id. A handshake changed on the way, even in a bit that
  changes neither secret, gives the two ends different keys. Each end then sends a sealed
  confirmation (the session id); an end is open once the peer's confirmation has checked.
- **Frames.** ChaCha20-Poly1305, one key and one counter for each direction; a counter value
  is used once. A frame goes as its 4-byte length sealed (20 bytes), then the frame sealed
  with its padding (its bucket plus 16). So the length is known and checked against the bound
  (16 MiB, section 8) before any of the frame is read, and a listener sees neither. A frame that was
  changed, repeated, dropped, moved, or made on another link fails its check and ends the
  link (`qr_link_auth`). An end that has seen a fault reads and seals nothing more.
- **Padding (owner ruling in C-853).** Every frame is sealed with zeros after it up to a
  bucket (`linkBucket`), so what crosses the wire has one of 57 sizes and a frame's own size
  does not: 1,024 bytes for anything up to that (a share, a tip, a question), and above it
  four sizes to each doubling (a frame of more than 2^(k-1) and at most 2^k bytes goes up to
  the next multiple of 2^(k-3)), which adds a quarter at most. Transactions of one shape are
  of one bucket, so a watcher of the wire cannot tell one from another by size, nor follow
  one from link to link by it; the confirmations of a handshake are padded like any frame.
  The receiver takes the frame's sealed length, reads its bucket, and looks at nothing after
  the frame. A node's pieces of a long answer (section 34) are sized to fill a bucket of
  1 MiB exactly, so a sync pays next to nothing for it. What padding does not hide: when a
  frame is sent, and how many.
- **Renewing keys.** After 2^32 frames or 1 GiB in one direction (padding counted) that
  direction's key is replaced by HKDF of the old key and the counter starts again. Both ends
  count the same frames, so both renew at the same frame.
- **Secrets that leave use are wiped (C-853 item 12).** The two shared secrets, the bytes
  the keys are cut from, each key when it is renewed and every key when the link ends, in
  this process; in the HQC module the secret key, the shared secret and the seed and message
  they are made from, on every way out (the C file through a volatile pointer, the Rust file
  by `zeroize::Zeroizing`), and in this process too the seed a fresh key pair is drawn from
  and the message a fresh ciphertext is drawn from, once the module has used them (C-854
  item 4). The module is the file beside the code and no other: nothing in
  the environment names it. (A wipe does not reach a copy the runtime made on its own, such
  as a value moved on the stack or a buffer the garbage collector moved; none is claimed.)
- **On a socket (`linkOver`).** The whole handshake has ten seconds, however the bytes come.
  A peer that does not read is dropped once more than two frames' worth is waiting for it.
  A peer is never hung up on for reading slowly (owner ruling, C-861 and C-864 item 5): only
  for reading nothing. Whatever waits to be sent (single frames, and the frames of a long
  answer, `stream`) is given to the socket 16 KiB at a time, each part when the socket has
  taken the one before; while something waits, the socket takes a part within ten minutes,
  or the reader says that bytes came to it, or the link is ended (`send_stall`). Each part
  taken, and each such word, renews the time, however long the whole takes.
  **The reader's word (owner ruling, C-873: "Never hang up on a slow honest reader however
  slow: add a small acknowledgement per slice or chunk so progress is seen, and hang up
  only on a reader that takes nothing at all").** A sender sees a slow reader move only in
  steps: the reader's system says there is room again when about a sixteenth of its buffer
  is free (measured on the test host: steps of 0.5 to 1 MiB; up to 2 MiB with the largest
  buffers), so the socket alone showed a peer that reads less than about 3.5 KiB a second
  as one that reads nothing for ten minutes. So an end says when bytes come to it: a
  word of its own kind, which is no frame and no message (it never reaches what reads
  the link's frames; the sealed length before it has its top bit set, which no frame's
  has), as long on the wire as the shortest frame. It carries how many bytes the end has
  had from its socket in all (C-883 item 2), and the sender believes it only when that
  is more than the word before said and no more than the sender has given its own
  socket: a word tells of bytes that came, so an end that takes nothing has nothing to
  say, and one that says the same again, or what cannot be, is no reader, and the link
  is ended (`ack_false`). (What a sender cannot tell is how much of what its socket took
  its peer has read and how much the systems on the way still hold: an end may say all
  of that, a little at a time, without reading. It holds its own link with it, and what
  waits on that link, which is counted in its own share: no more.) It
  says so when bytes come (whole frames or parts of one) and it has not for 30 seconds:
  twenty times within the sender's ten minutes, for a reader however slow, at 1 KiB each.
  A sender believes at most 20 such words a second (100 at once); more is no reader's
  word, and the link is ended (`ack_flood`). A reader that takes nothing says nothing, and
  is hung up on as before. A word renews only the wait of what is queued: it holds no
  place, no answer and no time for checks. The link turns off the system's holding back of
  short writes (a message behind such a word waited 40 ms for it otherwise). Frames that
  came whole before the bytes that end a link are given first, in their order, and then
  the link is ended for the fault: what a node makes of a peer's bytes does not depend on
  how they were cut on the way. What a
  peer that reads nothing holds meanwhile is small and its own: a piece of the answer in
  its connection's part of the serve space (section 34), and its place among the peers.
  Every part the socket takes lets a waiting answer go on, so an answer that began while
  other frames filled the socket is sent when they have gone.
  Whatever ends a link destroys the socket and is reported once with its reason.

Not built here: node identity keys, cover traffic or delays against a watcher that times
frames, and the Windows build line of the native module.

## 34. Node to node: sync, relay, the stem phase and short-form blocks (slice 5d; rulings C-849, C-851, C-852)

Code: `crypto/qr/peer.js` (`QPeers`), with `wire.js` (the encoding), `share_pool.js` (the shares
a node holds for its next block) and `QNode.syncChain`'s `take` (a sync in parts). Tests:
`qr_peer.test.js`, `qr_peer_relay.test.js`, `qr_peer_compact.test.js`, `qr_wire.test.js`,
`qr_share_pool.test.js`, and the several-process run of section 35. Every peer link is the
link of section 33; nodes on one machine use loopback addresses.

Nodes own the tip. Nothing a peer says is believed: every header, block, share and transaction
is judged by this node's own rules (sections 26 to 32), and what a peer sends reaches the node
and its store only after it was read strictly and has the shape of its kind.

- **Encoding (`wire.js`).** A message is one link frame holding one value: nothing, a flag, a
  number up to 2^53 - 1 (8 bytes), a whole number of up to 32 bytes with no leading zero,
  bytes, a list, or a record whose keys are 1 to 32 letters and digits in ascending order.
  Each has one tag byte; lengths and counts are 4 bytes and are checked against what is left
  of the frame before anything is made from them. Nesting stops at 8 levels. Every value has
  exactly one encoding, and bytes left over refuse the frame. The store's encoding (section
  30) is not used between peers: it is text, and several texts read as one value.
- **Messages.** `hello` (protocol version, genesis id, the sender's tip id, height and work,
  the port it listens on if the peer is on this machine and 0 to any other, and a random
  mark made for that one connection, by which a node knows a dial that reached itself:
  nothing in a greeting lasts beyond the connection, C-852),
  `tip`, `getHeaders` and `headers`, `getBlocks` and `block`, `tx`, `share`, `compact`,
  `getParts` and `parts`, `gone` ("I no longer have what you asked for") and `chunk` (a piece
  of a long answer, below). Each kind has a
  fixed set of keys and a type and a bound for each; a frame that is no value, a value that is
  no message, a message with one key more or less, or anything but `hello` before `hello`,
  is a fault. The book is checked by the link itself before any key work (section 33).
- **Faults: a node hangs up, and keeps no one out (owner ruling, C-861).** A node has no
  bans of any kind. A peer that sends what no honest node sends is hung up on, and so is one
  whose link failed its checks (a changed, replayed or oversized frame): that one connection
  ends, and that is all. Nothing is held against the peer, its address or its address
  group; no fault is remembered; the same peer may come again, and be dialled again, at
  once. No peer is dropped or refused for what another did. What protects a node is what
  each connection may make it do (the bounds in this section: messages and bytes in a
  stretch of time, a share of the checking time and of the serving space, the places one
  address group may take), never a punishment. A peer the node dialled is known by the
  address and port it dialled. A peer that came from the node's own machine is known by its address and
  the port it says it listens on, when it names one; a node names that port only to a peer
  on its own machine (C-852). Any other peer that came is known by its address and the
  port its connection came from, whatever port it names (C-867 item 8: a named port is
  taken at its word only from this machine). Several nodes behind one address are therefore several peers, and
  a peer that comes again while its old connection lingers here (its end gone, the node
  not yet aware) is taken at once (C-864 item 6; before, a second connection from an
  address was refused as `duplicate`). How many connections one address group may have is
  bounded as before (8 of those that came, section 36). When a connection names the port
  of a peer there already is: if that peer was dialled, the newcomer is closed
  (`duplicate`; the node knows where its own dial went); if it came, the newer one is the
  peer and the older is closed (`replaced`). That can only be asked for from this machine:
  a peer at another address that names a port takes no one's place and is shut out by no
  one. What an honest node can
  send by a race is not a fault: a block the node already has or already refused, a block
  whose parent it does not have, a share that came late, a spend that lost to another in the
  mempool, a time ahead of this node's clock, and any refusal that is no verdict (a verifier
  or the proof of work could not be run, the node has halted). A fault of this node's own
  while it handles a message drops the peer without keeping it out.
- **Bounds.** One peer may send 200 frames a second (2,000 at once) and 8 MiB a second (three
  full frames at once); above that it is at fault. Blocks and parts this node asked for are not
  counted: they are bounded by the asking, which is one question to a peer at a time, for at
  most 2,000 headers or 16 blocks. Headers are counted in bytes even when asked for, since how
  many there are in all is the peer's to say. An answer comes within 30 seconds or the peer is
  dropped. An answer that was not asked for is a fault. At most 32 peers.
- **Long answers (C-853).** A block may be 48 MiB and a frame of the link stays at 16 MiB. A
  `block` or `parts` answer longer than 1 MiB is sent as `chunk` messages: the size of the
  whole, where this piece starts, and its bytes. Pieces come in order, each of 1 MiB less
  1,024 bytes but the last (with what is around it, one padded frame of 1 MiB, section 33); the peer that asked holds them only up to the size the first one named (56,642,579 bytes
  at most, about 54.0 MiB: the 48 MiB a fresh block may count, the most shares a block commits
  and the most it seats (1,024 each, each share whole of 968 bytes at most, section 38), the
  next-body list of the most items a block holds (10,328 digests, section 37), and what the
  wire form puts around the block and around each of its transactions, of which a block of
  48 MiB has 10,328 at most, as each counts one whole ciphertext of 4,873 bytes at the least;
  C-861 item 5; `peerBlockMost`), puts them together
  and reads the whole as the one message it is. A piece that was not asked for, is out of
  order, of another size, or whose whole is no `block` or `parts`, is a fault. Blocks are
  asked for by bytes as well as by count (`getBlocks` names 16 MiB): the peer stops after the
  block that reaches the bytes, so one block always comes and both ends know where the answer
  ends. The answering node reads each block from its store only when it is that block's turn
  and less than 2 MiB waits in the socket (`linkOver` `stream`), so a peer that reads slowly
  holds up its own answer and costs the node one block of memory; a block that no longer
  builds on the one sent before it (the chain moved) ends the answer with `gone`. One more
  answer may wait behind the one being sent; a further ask is a fault. Each block of an answer
  has 30 seconds, and so has each piece of a block, counted from the piece before (C-864
  item 5), and those 30 seconds begin anew with every part of a frame that arrives (C-867
  item 2: the link says when bytes of a frame not yet whole have come, `onPart`). So the
  rule for what a node receives is the rule for what it sends: a peer that sends, however
  slowly, is not hung up on for it (a piece of 1 MiB at 8 KiB a second takes two minutes,
  and is taken), and one that sends no byte of an answer for 30 seconds is. Whole messages
  that are no answer (a new tip, say) give an answer no more time. (Before C-864, a block
  in pieces had its size at 64 KiB a second and no more.) A slow answer holds up no one: what it holds is its connection's share of
  the room for pieces, and in a sync another peer is asked for the same blocks (below).
  What a node holds of answers that come in pieces is bounded over all its peers at 128
  MiB, and it is what has come that counts, piece by piece (C-864 item 3): nothing is set
  aside for an answer when it is asked for, so a peer that sends nothing, or stops, holds
  nothing more than it sent. That room is shared out among the connections (C-861 item 4):
  half of it is in equal parts, one for each connection that has greeted, and half is
  spare. A piece goes in the connection's own part while it has room there, and in the
  spare after that; and nothing is taken past the whole, whatever the parts would allow
  (they are worked out as connections come and go). A piece that has no room is no fault of
  its sender: the answer it belongs to is let go. Its remaining pieces still come, in their
  order and their time, and are not kept; at its end the block it was of is left to a sync.
  The bytes of a frame that is not whole yet are held there too, for its connection
  (C-883 item 6: a link takes frames of up to 16 MiB, and a peer that sent one a few
  bytes at a time held that much outside all a node counts, on every link it had). They
  are at most one connection's part of the room when the node has all its 32
  connections, 2 MiB, counted apart from the pieces the connection has room for and
  never in the spare, so an unfinished frame is in no one's way; no node sends a frame
  longer than a piece, 1 MiB. A peer that sends more of one frame than that is hung up
  on (`join_full`): no fault is held against it, and it may come again at once.
  A node does not ask for parts when there is no room even for the first piece. The block of
  a sync comes first: when a piece of it has no room, the parts answers other peers are in
  the middle of are let go until it has: those that hold most of the spare first (an
  answer within its connection's own part is in no one's way). The longest message fits the
  spare half by itself (a node does not start with limits where it would not), so with
  nothing else held a block of a sync always has room.
- **What a node tells all its peers, and a slow reader (C-867 item 5).** A block, a
  transaction, a share or a tip that a node tells its peers unasked is sent as well as may
  be. While 1 MiB or more of such frames waits for one connection (`relayQueueBytes`; with
  the pieces of a long answer that is the connection's own part of the serve room, 4 MiB,
  when the node has its 32 connections), or with no room, such a frame is not put in
  that connection's queue, and the connection stays: a peer that reads slowly is not hung
  up on for what others had the node tell it (before, such frames piled up to
  `send_queue_full`). The others are told as ever. When the connection's socket next
  takes something, it is told the node's tip (as such a frame itself: when there is room
  for it), so that it can ask for the chain from where it is: it is not left behind the
  tip for what it missed. A transaction or share it missed it may have from another peer, or in a block.
  Such a frame is not put in a queue past the link's own bound either (`sendQueueBytes`),
  where the link would be ended. A stem is the one such frame that has one peer to go
  to, its edge: with no room for it on the edge's link it waits for that edge, where it
  is held already (it takes no room for that), and is sent when the edge's socket next
  takes something and there is room, once; if its edge is another by then, it is not
  sent to the first (C-884 item 5: a stem with no room was left out as the others are,
  and went nowhere until its embargo; and one longer than what the link's bound had
  left ended the link of a slow edge, `send_queue_full`).
  What the node must say to one peer is not dropped, and does not end the link of a slow
  reader either (C-883 item 4: with the connection's part of the serve room full of the
  answer it reads, the node's answer that it is there, its own askings, the word `gone`
  or an answer of headers ended the link, `send_queue_full`). Short frames (those, and
  the link's word that bytes came) have a place of their own on each connection, 16 KiB
  (`controlQueueBytes`), used only when the serve room has no place. An answer of
  headers that has no place waits: it is made when the socket has taken enough of what
  waits for the peer that there is room for an answer of its length, for the last
  asking only (C-884 item 7: it was made again each time the socket took a part, the
  headers read and written out to find there was still no room, over a thousand times
  for one answer behind 2 MiB). `send_queue_full` is left for a
  peer that lets even that place fill (it asks and asks and reads nothing), and for a
  link on which more than `sendQueueBytes` waits.
- **A link whose other end is gone (C-867 item 9).** A peer whose machine is off or whose
  line is cut says nothing of it, and a link the node sends nothing on would look like a
  quiet peer for good, and hold one of the node's places. So a peer from which nothing at
  all has come for 2 minutes (`idleMs`) is asked whether it is there (`ping`, a message
  of one byte; a peer answers `pong` at once), and when nothing at all comes in 1 minute
  more (`pingMs`) its link is closed (`dead`): no fault, its place is free, and it may
  come again at once. Anything that comes from a peer is word of it: any message, any
  part of one that is still coming, and its link's word that bytes came to it (C-883
  item 1: a peer that reads a long answer says nothing else), so a peer that is there is
  never closed by this, however slow or quiet it is, and a peer that has something to say
  is never asked. While something waits to be sent to a peer it is not asked either: what
  is asked would wait behind the rest, and the link's own wait (above: ten minutes for a
  part to be taken or a word that bytes came) is what ends a link whose peer takes
  nothing. Bytes the socket has taken that the peer has not said came (in the systems'
  buffers, on their way) do not put the question off (C-894 item 5). A reader says what
  came to it within 30 seconds, and its last bytes too: what came within 30 seconds of
  its last such word is said when that time ends, if nothing more has come and said it
  by then (`link.js`; before, it was never said, and a reader that had taken all it was
  sent looked like one that took nothing). So a peer that takes anything at all is
  heard of well within the two minutes, and one from which nothing comes for two
  minutes and then one more is gone, or takes nothing at all: its place is free after
  three minutes. What it was asked waits behind the bytes on their way; a reader that
  takes them in that minute has its link say so, which is word of it. (C-884 item 4
  left a peer with bytes on their way alone for the link's ten minutes: a reader that
  stood still for two minutes with all of its answer in the systems' buffers had been
  asked, and closed at three. The cost of that was an end that was gone holding its
  place for eleven minutes. A reader that takes nothing for three minutes is now
  closed again, with nothing held against it: it may come again at once.) A
  node that is asked answers whatever else it is doing with that peer; an answer no one
  asked for is no fault, and no word of the peer either (C-883 item 2): only the answer
  to an asking counts as one. No peer that is there loses its place to another by this (that
  question is the owner's, and is not decided here).
- **A peer that asks and does not read (C-854 item 1, C-864 item 3).** The answering node
  gives an answer the time the link allows (`send_stall`, section 33). A peer that lets it
  run out is hung up on, with nothing held against it (it may only be slow): it may come
  again at once. What the node holds of what it serves is bounded at 256 MiB over all
  peers, shared out as the room for pieces is: half in equal parts, one for each connection
  that has greeted, and half spare; and never more than the whole.
  What a connection holds there is what waits on its link to be sent, every byte of it as
  sealed, from when it is queued until the socket has taken it (C-867 item 5; before, one
  frame of a long answer was counted and the rest of what waited, up to 32 MiB a
  connection, was not): the pieces of a long answer, the frames the node tells all its
  peers, its own askings. All of it waits in the connection's own part. The spare half
  is for the long answers that are kept to serve from; of what waits on a link it takes
  one frame of a long answer for each connection, never more, and nothing else (C-884
  item 2: before, all that waited on a link went to the spare when its own part was
  full, up to 32 MiB a connection, so four or five peers that asked for headers again
  and again and read nothing filled it, and no long answer could be kept: each was made
  again for every piece of it). A frame with no room is not queued: what the node tells
  all is left out for that connection, an answer of headers waits (below), a long
  answer waits for the socket, and a short frame the node must send has its own place.
  A long answer (a block, or the parts of one, longer than a piece) is served a piece at a
  time, and a piece is made only while less than `sendAhead` (2 MiB) waits on the link, so
  a connection holds 2 MiB of it and one piece more at most. With no room for the next
  piece while something still waits on its own link, the answer waits for the socket to
  take that; with nothing waiting and no room, it ends with `gone`. The answer itself is
  made once (the block read from the store
  and written out as bytes) and kept, as bytes, where every connection that reads it takes
  its pieces from. What is kept counts in the spare half and never fills more than that.
  An answer that a connection took a piece of within the last 30 seconds is held for
  that reader: it is not put out for another answer. A connection holds one answer so,
  the one it read from last (it reads one long answer at a time), and none once it is
  gone (C-883 item 5: every answer read from within the 30 seconds was held, so one
  connection that read block after block held all that is kept, and the answers of the
  others were made again for every piece). An answer no longer than the shares of the
  connections that read it, taken together, is held for all of the 30 seconds; a share
  is what may be kept, in equal parts, one for each connection (4 MiB with 32). A longer
  one is held for as much less time as it is longer, and for no less than a floor of 10
  seconds (`serveHoldFloorMs`) from when it was last read from: one of 48 MiB that one
  connection reads would be held for 2.5 seconds by its length, and is held for the 10
  (C-894 item 4: at 2.5 seconds a slow reader that took a piece less often had its
  block put out between two pieces whenever another long answer wanted the room, and
  made again for each piece. With the floor a reader that takes a piece within 10
  seconds keeps its answer, and one slower than that has it made again no more often
  than once in 10 seconds. The cost: three connections that each read a piece of a
  different block of the greatest size every 10 seconds hold what is kept, where it
  took a piece every 2.5 seconds before; C-884 item 3: a connection held
  an answer of any length for the 30 seconds, so three connections that each read one
  piece of a different long block every half minute held the whole of what is kept, and
  every other peer's long answer was made again for each of its pieces; now a
  connection must go on reading a long answer to hold it, and one that does, however
  many read other long answers, is not put out by them). Of those that may go, the one
  used longest ago goes first. With no room among those, a new long answer is not kept: it is served all
  the same, made again for each of its pieces, and it puts no reader's answer out. (So
  readers of more long blocks than there is room for do not have each other's blocks made
  again for every piece; and a reader that stops for more than 30 seconds does not hold
  the room against the others.) So peers that ask and do not read hold a piece
  each, in their own parts, and take nothing from anyone: three of them, or thirty, do not
  make the node tell another peer `gone`. A reader whose answer is kept no more when it
  wants its next piece has it made again, under the name it was first made by (a block: its
  height and id; parts: the block's id and the places asked for). If the chain has moved,
  or the block is held in another form by then (its proofs dropped), what is made is not
  what the reader has the first pieces of, and its answer ends with `gone`.
  Making a long answer takes the node's one thread, so after one that took so long the next
  is not begun for as long again: at most half of the thread goes to it, whoever asks and
  however often what is kept is pushed out. An answer that waits for that waits; it is not
  told `gone`. An answer that is kept needs no making and no waiting. The connections
  that wait for an answer to be made have their turns in the order they came to wait, one
  making each: a connection that has one answer after another made waits behind the others
  each time, and a connection asks one thing at a time, so one making waits for it at
  most. A connection that does not take its turn when it comes (its socket is not ready
  for more) holds no one up: the next has the turn, and it waits again when it needs a
  making. One that finds its answer kept by then (made for another) takes it from there.
  A message no longer than a piece is made for its asker and held in the asker's part. How
  long a message may be is known before it is made, from the block's head (its shares, and
  the count and bytes of its transactions that the header-bound template names): with no
  room for it, or for one piece of a long one, it is not made (no block is read for it) and
  the answer ends with `gone`; an answer that was at its end ends as it is. With the 32
  connections a node may have, a part is 4 MiB of the serve room and 2 MiB of the room for
  pieces, and a piece is 1 MiB: every connection has room for its piece at all times. Up to
  128 MiB of long answers are kept, two of the longest there can be. A parts answer, like a
  block, is made only at its turn:
  while it waits behind another answer the block is not read and nothing of it is held, and
  the places it names are looked at then.
- **Whom to follow.** A node keeps each peer's last named tip and work. When peers name
  more work than the node has, it asks them for their headers: every such peer that it
  dialled, and of those that came to it, four at a time. It sends a locator (its
  own chain from the tip down, every block at first, then further apart, genesis last); the
  peer answers with the headers above the highest place they share, 2,000 at a time. (An
  answer that builds on a place of the locator the node has since left, because it took
  another chain while it waited, is of no use and no fault: the peer is asked again, with
  the locator of the chain the node is on now.) Each
  header is judged as it arrives by what it shows without a hash (`QNode.stateHeaders`): it
  builds on the one before it, is not from the node's future, has the difficulty the rule
  gives after its parent, and is not another block at the pinned height. A header that fails is
  a fault. The work the headers state is summed, and none of them is hashed before the run is
  whole and states at least the work its peer named and more than the node's own chain has.
  A run begins where it leaves the node's own chain: blocks of its own at the start of an
  answer, up to the tip the node named when it asked, are no part of it. Then the work is
  looked at (`QNode.showWork`), the heaviest headers first, one at first and each time twice
  as many up to 32: the first that does not show its work ends it (`block_work`), and none
  after its slice is hashed. The node's own blocks among them are not hashed. Headers whose
  work is not all shown are no run: no block is asked for by them, and nothing that takes
  checked headers takes them. This is the order of the checks. Which chain is followed does
  not depend on it: every run whose headers all hold is weighed. Where the node takes another
  chain before all the work is shown, and the block the headers build on is
  its own no more, the peer is asked again, with no fault. The work is looked at for 50 ms at a
  time on the node's thread, and whatever else waits runs in between. A peer that connected
  to the node is asked for more headers when it has time for checks. The node takes no more
  headers than the height the peer named, nor than their own times allow a chain (twice the blocks that the
  time since genesis gives at one a block interval, and 2,880 more: `headers_too_many`). A run of more than 524,288 from a peer that came is followed no further, at no fault of the peer's, which is left alone until its tip moves. A run with a header dated ahead of the node's clock is followed no further once its first header has shown its work (`block_time_ahead`, no fault): the rest of it is not hashed. And
  the headers held count, 128 bytes each, against the bound on what one
  sync may hold (256 MiB): one total over the runs of all its peers, with the blocks that wait where a chain is taken in
  place of the node's own (C-867 item 5; before, each peer's run was counted alone, so a
  node could hold as many times the bound as it had peers). They count from when they come.
  When the total passes the bound, runs whose work is not all shown are let go until it does
  not: first the runs of peers that connected to this node, then those of peers it dialled; of
  each, the longest first, and of two as long the one of the peer asked last. There is no
  fault, and the peer is left alone until its tip moves; the sync goes on with the runs it has. The checked
  headers are kept as a run and the blocks are taken from the run, so each header is hashed
  once however many parts the sync has (and once whoever sends it: the node remembers the
  work it has seen). Which run the sync follows (C-867 item 1): a whole run is weighed
  when it ends (the work of the node's chain at the fork and of the run's headers). With
  less work than its peer named it is no honest answer, since a chain only gains work: the
  peer is hung up on (`work_not_delivered`) before a block of it is asked for. Of the whole
  runs that hold, the sync follows the one with the most work, and of two with the same
  the run of a peer the node dialled. The run that comes first does not bind the sync to
  its peer: while other runs it asked for are awaited the node waits 500 ms for them, then
  begins with the heaviest it has, and every run still to come is read as before. A
  heavier run that ends later is followed from then on: when it is the same chain further
  (the usual case: a peer with part of the chain answered first), nothing that has come or
  is asked for is lost; when it is another chain, the blocks begin again with it. When no
  peer can bring the next block of the run followed (its peers went, or said `gone`), the
  sync goes on with the heaviest other whole run it has that has more work than the node,
  without asking for its headers again (each run is followed once in a sync); with none
  it ends, and the node looks at its peers afresh. A run that builds on a block the node
  is on no more (it went over to another chain in this sync) is not followed: the sync
  ends, and the node asks from where it is. So a peer that answers first with a short chain, and then brings its blocks
  slowly or not at all, holds a node from the heavier chain no longer than the heavier
  chain's own headers take to come. Then, for the run followed, one of three:
  - *the headers build on the node's tip*: blocks are asked for 16 at a time and taken in
    parts by `syncChain` (`take`, and `skip` for the headers of the run already taken), each
    part checked like a whole sync (section 32) with all the headers to the peer's tip above
    it, so a part's old blocks may come without proofs;
  - *they fork below the tip, within the node's reach* (1,000 blocks, section 31): each block
    comes whole and goes to the node's own fork choice, which moves only to more work. A block
    of it without its proofs is otherwise refused (`proofs_pruned_early`), with no fault;
  - *they fork deeper, or a block of the branch is so far below the top of the run that its
    proofs may be gone, and the peer whose headers are followed holds it without them*: that
    peer's chain is asked for from genesis and taken whole or not at all in place of the
    node's own, only if it has more work. It is held in memory first (bound: 256 MiB as sent).
  A peer that named more work than it then shows (no headers, headers that do not join, a
  chain that ends short, no answer) is hung up on. So a peer that only claims work cannot
  hold a node back from the chain that has it.
  No one peer can make a sync wait (owner ruling, C-864: "sync peers should not stall").
  The headers are asked of several peers at once, as above, so a peer that names much work
  and sends nothing is not waited for. The blocks are asked of every peer that is known to
  be on the chain: the peer whose headers are followed, each peer whose own whole run of
  headers is that chain as far as the shorter of the two goes (to there), and each peer
  whose named tip is one of those headers (it stays one when its tip moves on). Each is
  asked for a stretch of 16,
  the peers the node dialled first, and the blocks are taken in their order as they come;
  while more than 64 MiB of blocks wait their turn, only the stretch the node needs next is
  asked for. A peer that has nothing new to be asked for is asked for a stretch another
  peer has not finished (the one fewest peers were asked for a second time, the oldest
  first), and whichever brings a block first, that one is taken. So a peer that is slow, or
  sends nothing, holds nothing up while another peer has the same blocks. The same block
  is waited for from three peers at once (`syncSameAsk`; C-867 item 7: before,
  every free peer was asked, so a node with thirty peers could ask for the same bytes
  thirty times over). So that three peers that bring nothing do not hold a sync up, when
  none of the peers asked for a stretch has brought a whole piece or a whole block for 5
  seconds (`syncSwapMs`) one more free peer is asked for it as well, a dialled one first,
  up to six (`syncSameMost`), and none of them gives its place up for that. What a peer
  has brought is whole pieces and whole blocks only: bytes of a frame that is not whole
  yet are not counted, for they cost nothing to send for ever (C-884 item 1: since C-883
  item 8 any byte was new time, so three peers sending a byte every few seconds held
  the front stretch for good; before that, a peer in the middle of a long block lost its
  place to the clock, and what it had brought was lost). A peer gives its place up only
  when another has brought a whole block: then the others that brought least (the
  fewest pieces and blocks, and of those the one no byte has come from for the longest)
  give theirs up, until three are waited for again. A piece gives its peer new time and
  counts as brought, and no other peer gives its place up for it: what is in a piece
  cannot be checked before its message is whole, so a piece of junk costs its sender as
  little as a byte does (C-894 item 7: before, the first piece of any message made the
  others give their places up, so a peer that sent junk in whole pieces put honest
  peers out of a stretch). A piece that fails the checks a piece has, and the last
  piece of a message that does not hold as one, are nothing brought: their sender is
  hung up on, and the others keep their places. A block that had no room here and was
  not kept counts as a piece does. What is left to a peer that sends junk in pieces is
  the time each piece gives its own place, which is the pace rule's matter, below. With
  six asked and still nothing for 5 seconds, the one that brought least gives its place
  to the next free peer, so that a sync is never left to six peers that bring nothing.
  The pace rule (C-894 item 8; owner: "sync peers should not stall"): a piece every 5
  seconds kept a stretch to its three peers, a megabyte in 5 seconds at best, whatever
  the node's other peers could bring, so three peers held a new node's sync to a crawl
  without ever standing still. A stretch three peers are asked for is now measured
  beside the other peers (the stretch the node needs next, and any it will need: a
  slow one further on is the next one soon). For each peer of the stretch: the bytes of the whole pieces it
  brought since its last whole block (or since it was asked), over that time, when
  that is a second at least (`syncPaceMs`). For the other peers: the bytes of the
  blocks of each that this node took into its chain, over the time they took to come,
  the best of them (C-897 item 2: only blocks that held. A block that had come whole
  and was not checked yet was counted before, so a peer that sent blocks no honest
  node sends, as fast as its line went, set the pace the others were measured by). When every peer of the stretch is under a quarter of that
  (`syncSlowTimes`), a free peer is asked for the stretch as well, a dialled one
  first, without the 5 seconds, up to the six. No one gives its place up for that, and
  no one is hung up on: when the new peer brings a whole block, the ones that brought
  least give theirs up as above, by `cancel`, and are asked again when they are free.
  With no pace to measure by (a new node that has taken no block yet, or one whose
  every peer with a pace is one of the three), a free peer is asked as well when no
  peer of the stretch has brought a whole block for three times the 5 seconds
  (`syncWholeTimes`), counted from when the last of them was asked or brought one, up
  to the six. Pieces do not put that off (C-897 item 2): what is in a piece of a
  message that is not whole cannot be checked, and one peer that sent junk a piece
  every few seconds, on a new node's first stretch, kept it for as long as a whole
  message is, some four minutes for the longest. The cost is to a fair peer whose
  block takes longer than 15 seconds to come: another is asked for it too.
  The limits of it, said plainly. When six are asked for a stretch, one of them that
  sends a piece every few seconds and never a whole block is enough to hold it: the
  one that brought least gives its place up only when none of the six has brought
  anything for 5 seconds, piece or block, and that peer's pieces put it off for all
  six. That is the ceiling as built. It is to be changed after the merge (owner
  ruling, C-898: with all six places full, once three times the wait has passed since
  the last whole block, the peer with the least whole-block progress is told to end
  its answer, never hung up on, and what it sent that checks out is kept). Peers that keep above a quarter of the best
  pace keep the stretch: a sync can be held to a quarter of what its best peer could
  do, not to a crawl. And a fair peer on a slow line, beside a fast one, has the fast
  one asked for its stretch as well: the same bytes may come twice, six times at the
  most, and the slow peer loses nothing but that place.
  A peer gives its place up by being told to end its answer (`cancel`, a message of one
  byte): it sends no more of it, and ends it with `gone` before its next piece (before
  C-883 item 8 its answer went on, up to all the 16 MiB asked for, to a node that no
  longer waited for it). With no answer on its way the word is nothing, and no fault: it
  may have crossed the answer's end. It is never hung up on for being slow, nothing is
  held against it, and it is asked again when it is free: a peer whose line stood still
  for a while is in the rest of the sync as any other. What a peer sends after it gave
  its place up is not waited for, and is no fault. The cost is that a stretch may come
  up to six times while its peers bring nothing, and that three peers that bring nothing
  hold one stretch up for 5 seconds. Nothing is
  remembered against a peer or its address for being slow (the C-861 memory of address
  groups is gone): it is hung up on only by the rule for every answer (section 33), and may
  come again at once.
  The blocks one peer gave, next in order, are checked together and by themselves, all or
  none. Blocks that do not hold are that peer's alone: it is hung up on, the blocks are
  asked of another, and the time their check took is charged to that connection's checking
  time, so the next connection begins with that much to make up (a peer cannot come again
  and again to have the node check what does not hold). Blocks that hold are not charged.
  One case is no fault (C-867 item 1): a block that is not the block of its header
  (`share_coinbase`), from a peer whose own headers these are not. A node is asked for
  blocks by their heights and gives what it has there, so an honest peer whose chain moved
  after it was known to be on this one sends exactly that. It is treated as if it had
  said `gone`: asked no more in this sync, charged the time of the check, and not hung up
  on. The peer whose own headers are followed answers for them, and is hung up on. A
  peer that has given a sync nothing yet is first asked only while it has checking time
  left. A peer that answers `gone` is asked no more in that sync, nor after it while its
  tip is the same; the blocks are asked of another. When no peer is left that is on the
  chain, the sync ends where it is (the blocks taken stay taken), and the node looks at its
  peers afresh. Blocks or headers that come after the sync they were asked in is over are
  not kept, and are no fault. A
  sync that ends without a verdict (the chain is from this node's future) leaves the peer
  alone until its tip moves. After every sync the node tells its peers its tip.
- **Blocks in short form.** A node tells a new tip to each peer that has not shown it knows
  the block, as `compact`: header, coinbase, template, the id of each committed share, the id
  of each share it seats (C-1005, SY-28 A item 7: not the seats whole, which cost up to about
  1 MB a block on every link) and the id of each transaction (SHA-256 of the transaction's
  whole bytes as sent, proof and ciphertexts included). The receiver checks the header alone first (known, parent, time,
  difficulty, work: `QNode.checkHeader`), so a short form that passes cost its sender a
  block's work. It then takes each share and each seat from its share pool (or its tip's
  seats) and each transaction from its mempool by id, asks the sender for the rest by
  position (`getParts`: shares, seats and transactions), checks each answer
  against the id it was asked under, and gives the whole block to the node as if it had come
  whole. Before it asks for anything, it checks that the coinbase and the template are the
  ones the header names (`QNode.templateFault`; else its sender's fault): the template says
  how many bytes the block's transactions are, so the node knows how long the `parts` it
  asks for may be (those bytes less the transactions it holds, the longest share for each
  share and seat it asks for, and what the wire form puts around each transaction), and a
  `parts` answer in pieces that names more than
  that is a fault at its first piece (C-854 item 2).
  A short form the node does not act on is never the end of the block for it (C-861 item
  5): the short form's tip and work are kept as its sender's tip before anything else is
  looked at, and every way the node leaves a short form ends in the choice of whom to follow
  (above), which asks a peer that names more work for its chain. That holds when there is
  no room for the parts; when the short form comes while this peer still owes an answer
  (one thing at a time with each peer: the block is asked for by a sync when that answer
  has come); when the block's parent is unknown; when the node cannot judge the header or
  the template just now (its hash failed to run, say); and when the block put together is
  refused for a reason that is no fault. (A short form of a block the node already has
  needs nothing.)
  A block that fails is its sender's fault. Because the id covers the proof, a node
  that holds the same transaction under another proof asks for the block's. A block on a
  branch is told by `tip` and fetched by a sync. A block is never stemmed.
  The positions in `getParts` are each named once and in ascending order, and none is past
  the end of the block (C-853 item 9): anything else is a fault of the asker (`shape`), so an
  answer is never longer than the block it is of, and its size is known before it is made
  (one longer than a message may be is answered with `gone`). A `compact` whose header is
  not a header is a fault of its sender. A peer that does not read what it is sent, until
  more waits for it than may (two frames), is hung up on, with nothing held against it.
- **Shares.** A node keeps valid shares it hears of in a pool (`share_pool.js`, at most four
  blocks' worth) and its next candidate commits what the windows allow, in share-id order.
- **The stem phase (C-851 Q1 B; values of the current node, C-852).** A transaction from this
  node's wallet, and a share from its own miner, is checked and then held aside: not in the
  mempool or the share pool, so not in a candidate, a short form, an answer to `getParts`, or
  anything else the node serves. It is sent as a stem to one peer. Time is cut in epochs of
  10 minutes plus up to 30 seconds. A stem goes only to
  a peer the node dialled, one of two kept for the epoch, and each source (each peer, and the
  node itself) uses one of the two for the whole epoch. For each peer that gives it stems a
  node also draws, once an epoch, whether it passes that peer's stems on or (with chance 0.2)
  opens them. The node's own are never opened by the epoch: they go to the edge of the node's own
  slot, or wait for an edge or for their embargo.
  *An own peer's stems are the node's own.* A peer the settings name as the node's own
  (`ownPeers`, `--own-peer`: a pool beside its node) gives what is the operator's own, and it
  goes as the node's own does: by the own slot, never opened by the epoch, waiting for an edge
  where there is none, to an edge of any address group, and out of a full stem pool only after
  what other peers gave. Its check is that of any peer's stem.
  *One rule for every node*: whatever peers a node has, and whether or not
  any came to it, its own go down the stem at once. When an edge closes, the node's own and what it
  passes on go to another edge by one rule, and a new epoch moves neither from an edge that is
  still there. A node with no peer port is a pool's, whose one stem edge is its own Sentinel node:
  it hands its own to that node at once, and they go on from there as that node's own. What a node
  holds on its stem is in its memory alone: a node that stops drops it, tells nobody, and writes
  nothing of it. A wallet hands its payment in again, to the same node when it is back on it.
  A stem that was passed on and has no
  edge to go to is opened. The node's own with no edge waits for one, or for its embargo: it
  is not the first to tell its own by choice, and a newly dialled peer gets it only after a
  wait, not with the greeting. Every node that holds a stem opens it itself if it has not
  seen it in the open within its embargo (an exponential wait, mean 39 s). Opened means:
  taken into the mempool or share pool, and told to every peer but its sender, each after
  an exponential wait (mean 2.5 s, at most 15 s), counted from when it came into the open:
  one wait for each address group, for the peers the node dialled and those that came alike,
  so that all connections from one place are told together. It is the wait after which that
  group is shown the entry when it asks (below): one place, one wait. Only what the node took (or a share
  it holds already) is remembered as seen; what it could not take is forgotten, so that it
  is taken when it can be, and no peer keeps a transaction out of a node by sending it too
  early. A transaction is remembered as seen only while the node holds it:
  one the mempool lets go (out to make room, replaced, left out after a reorg, mined) is
  seen no more, and so is a stem copy that ended without being opened.
  Handed in again by a wallet, or sent again by a peer, it is read like a new one: taken
  and told to the peers again, or refused with the reason that is true then; so a wallet
  is told ok only for a send the node holds. A send that is already public, that the node holds no more and that is handed
  in again starts on the stem like a new one: the edge it goes to learns that someone
  before it sent it again, as it does after a restart of the node. A send started on the
  stem while the mempool is full is answered ok (it is held); if there is still no room
  when its stem ends (its embargo is over, or a peer's open copy of it comes first) it
  is held no more, and handed in again it is read again. The same holds for a payment the
  mempool refuses then for any other reason. The wallet link it was handed in on is told,
  with the reason, when it next asks (`getRefused`, `refused`: `wallet_service.js`);
  no other link and no peer is, and what a link was not told goes with it. It is
  told also where the node itself fails as it opens the payment (`node_fault`). It is told only
  once each entry in the open that stood in the payment's way is shown to it (below), and it is
  said of this node's copy alone. The same payment can be handed in
  again, to the same node, where the reason may pass. A
  send handed in again while it is on the node's stem is checked again, with nothing
  kept of the check, and answered ok as before: a hand-in costs the node the same
  whether it holds the bytes on its stem or not, and
  it goes where a first hand-in goes (the edge of the node's own slot, or a chosen peer
  where a node was chosen; an edge is sent
  a stem once). **The proof of a
  payment is checked beside the node's thread**, by a verifier process for each
  (`biniusVerifiers().later`, `QPeers` `#inTurn`): of what a wallet hands in, of what a peer gives
  along the stem, in the open or in answer to `getHeld`, and at the end of a stem, all in one way.
  Every rule but the proof is asked first, and again when the turn comes: what one of them refuses,
  or its giver is shown already, has no check. Two run at once, one on fewer than four cores or where
  little memory is free. Hand-ins, what peers give and the ends of stems each have a line; whose
  turn it is is drawn, and one passed over ten times running is next. In a line the
  address group whose checks took the least time of late is next, and one payment of a peer's is
  checked at a time. When the verdict is there the payment is looked at again by the chain and the
  pools as they stand then. That time is not the thread's and is not taken from `checkMsPerSec`,
  which is for shares and headers. A payment that a block waits for, and a block's own proofs, are
  checked with the block. What a link may hand in is counted for it alone: a few
  with its first request, then one every ten seconds; the first of a link that came when there was none to
  give is held until its own ten seconds are over. A hand-in whose check has not begun 40 s after it came is
  told to come later (`wallet_submit_rate`), whatever the node holds: a wallet waits a minute for its answer.
  A check that could not be made says nothing of a payment: one held on its stem stays held. An
  open copy the mempool had no room for is not read again for 30 s from the address group it came from,
  and whether the node holds it on its stem or not, while the tip stands and nothing
  has left the mempool (room comes when something leaves it; one narrow case more, a
  transaction that comes in and frees one kept for the next block, is not looked for:
  a copy that comes after the 30 s is read as ever); a stem of it that a node holds meanwhile is opened by each node that
  holds it at its own embargo's end, as it is where no open copy comes.
  A share whose difficulty is not the rule's after its parent, or whose time is not
  after its parent's, is a fault of its sender: every node says the same of it.
  **Nothing on the wire counts hops or names a node:** the stem message is the transaction
  (or share) and one flag, and the bytes a node sends for its own are the bytes it sends for
  one it passes on. A node does not use what it holds in a stem to put a short-form block
  together: it asks, as a node that had never seen it would. (The older rule of "three hops"
  put a hop count on the wire, which names the origin to its first peer; the current node
  dropped it and so does this one.)
  **When what is in the open is shown to one that asks** (`crypto/qr/shown.js`): a payment that came into the open at a node is in the node's answer to
  an asker (a peer's `getHeld` or `getNamed`, a wallet's `getWaiting`) only once that asker's
  own random wait for it is over, the same wait after which its peers are told of it; from 15 s
  on it is shown to all. An asker is an address group (an IPv4 /24, an IPv6 /48; all links of the
  node's own machine are one), and its waits come from a secret the node keeps for the group, so
  every link of the group, on the peer port and the wallet port, is told of or shown a payment at
  the same moment and asking often shows it no sooner. What the node itself says it holds when it asks a
  peer keeps to the same wait, and a peer whose `getHeld` was answered before its wait was over
  is told of the payment when it is, or as soon after as its link has room. A payment put out of
  the mempool and taken again is told once, by the wait of the later taking. A copy that was
  replaced stays in the answers to an asker that was shown it until the replacement is shown to
  it, and is gone from then on, so every list an asker reads holds one copy of a send. The node
  keeps replaced copies for that for 15 s at the most and within 48 MiB
  (`MEMPOOL_ASIDE_MAX_BYTES`), the oldest going first; no block of its own holds one. A
  wallet's link is shown a payment it handed in itself no sooner than any other.
  What an asker hands in or gives is answered by the same rule: the same payment, or another
  payment of its coin, is read, checked once, charged and answered as by a node that holds only
  what is shown to that asker by now, and from then on by what the mempool holds. The mempool
  itself goes by all it holds: it takes nothing twice, and what the rules refuse is not taken. A
  share given along the stem, and another share that shows a mark of one held, are read the same
  way. Three things go by all the node holds. A share told in the open is checked once at a
  node. A block in short form is put together from all the node holds in the open, so that no block
  waits. A payment refused for one its giver is not shown yet is refused without notice to its
  giver. The checks of a payment that several peers tell are of each giver's time for checks, within
  `checkMsPerSec` for all of them. A job on the miner port for a machine other than the node's own is built only from
  payments and shares that have been in the open for 15 s (a copy replaced since then in place of
  its replacement); the node's own mining, and miners on its
  machine, use all of them at once. Confirmed payments wait for nothing.
  **A stem copy of what a node holds on its stem** (a loop, a resend, or a prober that knows
  a transaction and asks which nodes hold it) is answered as a new stem of it is by a node
  that does not hold it (the current node's rule, C-853 item 3): it is read and checked once,
  with its proofs verified anew whatever verdict the node remembers (`QNode.verifyAnew`), and
  it then goes the way of the peer that gave the copy (never back to it), or is opened where
  that peer's stems are opened. Every copy is read, whoever gives it and however often it came:
  the peer that gave the stem, its address group and any other are answered alike, each copy
  at one check. Nothing is kept of who was answered, so nothing held or given before changes
  whether a copy is read, what it costs or what its giver is told. A copy does not begin the
  wait of a held stem again, and an edge is sent a stem once. The work is bounded by the time a
  node spends on its peers' checks and by the stems one peer may hand over (both below), not by
  a count of copies. A stem that is opened at once (that
  peer's stems are opened, no edge) is taken in the open in the first place, so that it costs one
  check whether it was held or not. Every check of a stem, of one the node never saw as
  well, is made anew, so a share's hash costs the same in both cases (section 29): one
  key set-up and one hash, which is also what a share in the open costs (C-885; two of
  each while a sync's work runs: section 24).
  **The time a node spends on the checks its peers ask of it is bounded and shared out
  (C-854 item 3, C-861 item 2, C-864 item 1).** The one bound holds for every dear check a
  peer can make a node do unasked: a stem (below), a transaction or a share in the open,
  and the proof of work of a block in short form; and the headers of a sync are taken from
  the same time. One check is outside it: when a stem's wait ends at a node, the node opens it
  and checks it as what it takes into the open. That check is the node's own, at a time the
  node drew, and is charged to no connection; there is one at the most for each stem held.
  A check is dear (a proof, or a ShearHash with its key set up) and a node makes
  it on its one thread. A stem share's hash made anew was two key set-ups and two hashes
  until C-885: 295 ms with the light JIT and 436 ms with the interpreter, as timed on the
  pool machine then. The time below was sized for a share in the open (218 ms), so a
  node on the way of shares' stems read about as many as the honest rate and not twice
  that; and twice the honest rate at 436 ms is 1.24 seconds of hashing in each second,
  which one thread does not have. So the hash made anew now costs one key set-up and one
  hash, held or new (owner ruling, C-885; section 29: 228 ms with the interpreter, timed
  the same way): the cost on the stem route is the cost in the open, and the time below
  gives a node that is handed shares as stems twice the honest rate as well, whether it
  passes them on or opens them (about the honest rate while a sync's work runs: section 24).
  **The open copy of what a node holds on its stem is checked anew too (owner ruling,
  C-893: "while a share is held, its open copy is checked anew (no memo shortcut) so
  holders time the same as non-holders"; C-894 item 1).** A node that holds a share or a
  transaction on its stem has checked it once. Were its answer to an open copy taken from
  that check, it would answer sooner than a node that never saw it, and the time would
  tell which nodes hold it. So the
  open copy of what is held is checked like a stem copy, every proof and hash anew: one
  key set-up and one hash for a share, as at a node that never saw it. Once it is in the
  open at a node, a copy costs nothing there, as at any node.
  (One open copy is not checked at all, by holder and non-holder alike: a transaction's
  that the mempool had no room for a moment ago, above.)
  **What the check of something on the stem makes is not kept.**
  A verdict or a hash made while a transaction or a share stays on a node's stem
  (the check of a stem a peer gave, and of the node's own before its stem begins) serves
  that check and is dropped (`QNode.verifyAnew` with `keep` false, `QNode.unkept`). What a
  node keeps it uses when it judges a block, so it keeps only what every node given the
  same in the open keeps: what it takes into the open, there or later, it checks and
  keeps as every node does (`QNode.keeping`). A node on a stem so checks that proof once
  more when the open copy or a block brings it.
  **And every open copy is checked that way, held or not (owner ruling, C-898: "every
  node checks every share's open copy the same private way (anew with the wait), so
  holders and non-holders time the same (C-893), keeping ordinary nodes at 2x").** The
  two ways were not one cost. Made anew, a hash whose key is in place waits a set-up
  out; the plain way does not, and gives a hash it keeps at no cost. So wherever a
  share's key or hash was there already (a share made in the same process, or one of a
  search whose header was hashed last), a node that held it took a set-up's time and
  one that did not took none. Now what a peer sends in the open goes the one way at
  every node. For an ordinary node the cost is what it was, one set-up and one hash a
  share, since every share has its own key: with the cover that is timed once a
  minute, twice the honest rate needs 658 ms of checking in each second, and the node
  has 684 (below; about the honest rate while a sync's work runs: section 24).
  **How much time (owner rulings, C-874: "Size the share-intake check budget from the
  measured single-share check cost times at least 2x the 128-per-block rate, so every
  honest share is checked; junk still only gets each connection's fair share"; C-882:
  "Adjust peers to fit the timings"; C-893: "resize the budget to keep the 2x").** A
  share costs a node one hash with its own key set up, in the open and on the stem alike.
  Measured on the test host, on four of its cores, with the hash backend a node runs
  (the interpreter): 218 ms at first (median of 24 shares, each with a key of its own;
  213 to 227 ms), and 226 to 228 ms when timed again for C-885 (section 29). It is taken
  as 230 ms (`shareCheckMs`). The share floor is 128 shares a block (section 31) and a
  block is 90 seconds, 1.42 shares a second: twice that rate is 2.84 shares a second,
  which needs 654 ms of checking in each second at 230 ms a check. All its peers
  together may make a node spend 684 ms of each second on
  those checks, and 2 seconds at once: twice the honest rate at 240 ms a check, a margin
  of 4% over the 230 (the tests take 235: a node with peers on both sides keeps a little
  of each side back for its own). (Before C-894 item 2: 626 ms, sized at 220 ms a check with no margin, which
  gave 1.93 times the honest rate at the 228 ms measured. Before C-874: 500 ms, of which
  the peers that came had 250, enough for 1.1 shares a second.)
  The open copy of a share a node holds on its stem costs it a second check (C-893,
  above). A node on no stem's way pays one check a share. A node that passes on every
  share of the network as a stem (the one edge a pool's node with all the hash rate
  sends its stems to, for an epoch) and is sent each in the open while it holds it pays
  two: at the honest rate that is 668 ms a second at 235 ms a check, which it has; at
  twice the rate it would be 1.34 seconds of hashing in each second, which one thread
  does not have. (Where no open copy comes first, the second check is the node's own, when the
  stem's wait ends, and is charged to no connection.)
  Such a node reads the honest rate twice over, and not twice the rate;
  a node that passes on a part of the shares is in between. That is accepted (owner
  ruling, C-896: "accept about 1x for nodes that check a held share twice and document
  it; ordinary nodes keep 2x; revisit a second-thread checker before mainnet only if
  load tests show late shares"). An ordinary node, which checks each share once, has
  twice the honest rate. A node that checks a held share twice has about the honest
  rate once; past its time it reads what its peers send later, and no one is hung up
  on for that, by it or on it. The checks are on the node's one thread: a second
  thread for them is not built, and is to be looked at again before mainnet only if
  load tests show shares that come late. (The test of that rate is in
  `qr_peer_check_time.test.js`: every share passed on as a stem and sent back in the
  open, read at the honest rate at 235 ms a check.)
  That time is in two sides, half each: one is kept for the peers the node dialled,
  which no one else chooses; the peers that came have the other. A side's time does not grow while a check is made from it, so a
  side that is asked all the while gives less than its rate says: r ms a second give
  r / (1 + r / 1000). The limits are set for that: 520 ms a second for each side
  (`checkMsPerSec` 1040, `checkOutboundMsPerSec` 520) give 342 each, 684 together.
  Within a side each connection has an equal part of its own, and a
  check may begin while the connection owes nothing of it. Past its part a peer's stem is
  still read while half of what its side may spend at once is there, so what the others
  leave unused is not lost; and then while half of what the other side may spend at once
  is there, taken from that side (C-874): honest shares come from whichever peers have
  them first, and the whole of the time is there for them on either side, while each
  side keeps its half back and each connection its own part. A side with no peer has no
  one to keep anything for, and lends all it has (C-883 item 3): a node whose peers are
  all of one kind (a miner's node that only dials, a node all of whose peers came) has
  the same 684 ms a second, also when all its shares come from one peer. (Before, such
  a node had one side's time alone: one and a half times the honest rate.) Otherwise the stem is not
  read, the node counts it
  (`stats.stemsUnread`) and says so to itself (the event `stem_unread`), and the peer stays
  (whoever holds the stem opens it after its embargo). A stem from a connection that
  still owes what it started with (below) is kept instead, held here or not, as what comes
  in the open is (64 for a connection, 256 KiB), and read when the connection has made
  that up (C-873): that debt is the node's doing, and the giver gives a stem once. A node
  hands the stems that waited for an edge to the peer it has just dialled, whose
  connection is new there; dropped, each waited for its embargo and was opened where it
  came from. So a peer that hands over stem after
  stem takes its own part and what is spare, never another peer's part. A new connection
  starts owing the dearest check the node has made of late (at most a second), for a peer
  or for itself (a hand-in, its own miner's share, a stem it opens), and makes
  that up from its own part alone: until it has, nothing of what is spare is for it (C-867
  item 6; before, a new connection was read from the spare at once, whatever it owed, so a
  peer that came again and again had all that the others left unused, check after check).
  So coming again and again buys no check: a peer that sends junk, is hung up on and comes
  again, over and over, has nothing read after the first, the spare stays for the peers
  that are there, and the node's one thread is never held by it. "Of late" is the present minute and the one before (C-864 item 1): one slow
  check is not owed by every newcomer for good. It is the dearest of those and not their
  average, because a peer can have any number of checks made that cost nothing (a share
  whose id the node has seen), which would bring an average, and the debt, down to nothing.
  Honest blocks and shares are not starved by this (C-867 item 3). Three things see to it.
  *A part for block headers.* Of each connection's own part, 2 ms of each second (never
  more than half the part) and at most 200 ms at once is for the header of a block in
  short form and for nothing else. It is taken out of the connection's part, not added to
  it, so the totals above stand. A peer whose shares took all its time for checks still
  has its next block's header read at once: one hash, and a block comes every 90 seconds.
  A new connection owes the dearest check of late from this part too (at most the 200 ms),
  so coming again and again buys no header check. Only the header's check is timed: the
  block behind a header that shows its work cost its sender that work, and is not charged
  (as a sync's blocks that hold are not).
  *A look before the hash.* What a share in the open shows without its hash is looked at
  before any time is asked for (`QNode.shareBefore`): a share the node holds, one that is
  stale, one whose marks are taken, and one whose fields are wrong need no time, are told
  apart at once (the last is its sender's fault, as it is when found after the gate), and
  take no place among what waits.
  *What finds no time waits.* A transaction or share in the open from a connection with
  no time left, and none to spare, is kept for that connection (64 of them and 256 KiB at
  most), in the order it came, and read when the connection has time again (the node
  looks by itself, on a timer); one that has come into the open from another peer
  meanwhile is passed over at no cost. Before, it was dropped, and since a peer that sent
  it is sent it by no one, it came again only in its block. Past those bounds it is not
  read (no fault, nothing held against the peer, `stats.unread` and the event `unread`),
  and its sender is not taken to know it, so a peer that takes it later tells it back.
  A block in short form whose header finds no time in either part is not read either; its
  tip is kept as its sender's, and the node asks
  that peer for its chain as soon as the peer has time again (it looks again by itself, on a
  timer), so the block is not lost. Headers the node asked for are read whatever time the
  peer has left, and the check is taken from the peer's part; no peer and no side ever owes
  more than what may be spent at once (2 seconds), so one long answer does not shut a peer
  out for long. A node does not start a sync with a peer that has no time left: it
  follows another, or waits until that one has. A fresh honest peer is read at once when the node dialled it (that side's
  time is kept apart) or when its side has time to spare; under a junk loop that uses up
  the spare, it is read as soon as its own part has made up one check. The bound is the same for a stem the node holds and one it never saw,
  and it is asked before the node looks whether it holds the stem, so it tells nothing of
  what is held. What a share shows without its hash (its id and its commitments) is looked
  up in the DAG and in the open pool before the hash is made: a share copied from a block
  or from the open costs a node no hash and none of this time.
  **The stem pool under load (C-853 item 8).** A peer may hand a node 20 stems a second and
  200 at once; a stem above that is not read (whoever holds it opens it after its embargo),
  and its sender stays. A stem that spends a coin the mempool holds a spend of is refused
  from its public half, before any proof is checked: the mempool is what every node shows.
  The same holds for a copy of a stem the node holds, when a spend of its coin has come to
  the mempool since (C-867 item 10): it is refused as a new stem of it is by a node that
  does not hold it, and no proof is checked for it. (Before, a held one was checked in
  full first, a proof for every copy, which only a node that held it did.)
  A stem that spends a coin a held stem spends is held beside it, a stem of its own (the mempool section says which of them stands). Each takes a place of the
  pool and a check from its giver's time, as payments of different coins do, and there is
  no count for a coin. A stem a node refused for a
  fault of its sender's (a proof that does not hold, a malformed item: the same at every
  node) is remembered with its reason for 30 seconds (at most 4,096 of them) and answered
  from that without being read again, for the address group that gave it; the memory counts only while the tip
  is the one it was made at, and only for stems. Any other refusal is the node's own state: it is
  not remembered, and every copy is checked, as at a node that holds the stem. After each block a node takes, a held payment whose coin
  or mark the chain has as spent, and a held share the chain has or that is stale, are held
  no more: sent to no edge, and not opened. The pool holds 2,048 stems. When it is full, room
  is made by opening the oldest stem that was passed on; where all are the node's own, a
  stem passed on is opened at once, and only one of its own displaces the oldest of its own.
  Of the peer that gave a node a stem, the node keeps only its address group with the
  stem, not the connection (C-867 item 11): enough to send the stem to no edge of that
  group, and used for nothing else. That is one rule, for when a stem first
  goes on and for when it goes on again (C-884 item 6: at first only the giver itself
  was left out, so a stem could go to another connection of the one who gave it, and
  to the whole group only later). That holds for every peer, one on the node's own
  machine too (owner ruling, C-892: "own-machine-as-own-group becomes a regtest-only
  setting, off by default; testnet and mainnet apply the full group rule to every peer
  including proxied/Tor peers"): peers that reach a node through a proxy or an onion
  service on its machine all have that machine's address, and are one group, so the
  stem of one of them goes to none of the others. A node of the developer network may
  be set to take each peer on its own machine for a group of its own, for the way a
  stem goes (`ownMachineGroups`, off unless set; a node of any other book does not
  start with it set): the nodes of a developer network on one machine are told apart
  by the ports they listen on and are all of one address group, and by address alone a
  stem from one of them would have no edge among the others and be opened at once by
  each.
  Where a node was chosen for this one (a peer the operator named; where none was named, a
  seed that is not the node itself, shipped or the operator's), the edge of a payment of the
  node's own is such a chosen peer of its own dialling, one of them for the epoch, and not a
  peer it only found by peer exchange, nor a seed where a peer was named. A seed dialled by
  its name (tried when its address does not answer) is such a chosen peer only where its
  socket is joined to the seed's shipped address: at any other address the name service
  names, and through a proxy, it is a found peer, and the seed's address is dialled on.
  While none is up the payment is not opened by the node itself either: it waits for one, the
  status line says so, for 60 s from the hand-in (`ownHopWaitMs`). With none by then the rule
  is over for that payment: it goes on as the node's own does where no node was chosen, by
  the node's own slot to a found peer, with the embargo of one newly sent on, and with no
  peer dialled at all it is opened. Once a chosen peer was sent
  it, it is opened at the end of its embargo as any stem is; where that peer's link has gone
  by then and no other chosen peer is up, it waits 60 s from then in the same way. Those
  60 s are counted once for a payment: a chosen peer that is sent it and closes its link,
  and is there again when it is next dialled, is sent it again, but 60 s after the payment
  first came to its embargo's end with no edge the wait is over, whoever is up: at the next
  look at the payment after that, which is the end of an embargo or of a wait, so at most one
  of those later (an embargo is 39 s in the mean and ten minutes at the most). A payment no chosen peer was sent, its link having no room, keeps the start
  of the first wait it began with no edge in the same way, whatever chosen peer comes and goes. From the
  end of that wait the payment is no more under the rule. Handed in again, or given again by
  the node's own pool, it is sent to no other peer while a node is chosen: it stays on the way
  it has. Here a hand-in does not go where a first one goes: only the chosen peer could tell
  by it that the payment was handed in here before, and that is what the operator chose it to
  see; sent to a found peer, two found peers could tell. As it goes to
  the found peer it takes its place among the held
  anew, as one given then. Among the held it keeps its place when a peer then
  gives a copy of it, as one passed on does; one that no found peer was sent takes its place
  anew at that copy, as one given then.
  A copy a peer gives of it goes that peer's way, as a copy of any held stem does, and from then
  on the payment is held as one passed on. A found peer is an edge for what
  others gave along the stem, and for the node's own where no node was chosen or none came up
  in that time. A payment a found peer was sent before a node was chosen is held as one
  passed on: it is opened at the end of its embargo, and handed in again it goes to a chosen
  peer beside. Where the node has no chosen node any more while a payment waits, its wait
  ends at the next look at it; a hand-in that finds no peer for it leaves the wait as it is,
  and the payment has its place and its slot from the first such hand-in. The node's own shares are not under this rule and, once sent
  to a peer, keep their place among the held as a share passed on does.
  A node keeps 24 places for peers that come, and its operator may set up to 120 (`--places`,
  for a seed): the 8 places for its own dials stay, and what the node may hold for its peers
  of answers it serves and of what it puts together grows with the places, so that a link's
  part of each is what it is by default.
  When a stem edge is gone, the stems sent to it go to another edge after the wait a newly
  dialled peer has, the node's own and those passed on by one rule: each goes on by the
  slot it was first sent by, which is kept with it, so to the edge that takes the place
  there (C-883 item 7: a slot was drawn anew for a stem passed on, so a held stem could
  leave the path its giver's other stems take). The slot is kept from the first time
  only: a copy of a held stem goes the way of the peer that gave the copy, by that
  peer's slot, as a new stem would, and the stem's own slot and group stay those of
  its first giver (C-884 item 6: the copy's slot became the stem's, so it later went
  on by one giver's slot with the other's group left out). With no edge left both
  wait for their embargo or for an edge. (Were those passed on opened when their edge goes,
  a peer that is the edge could close its link and see which stems stay back.)
- **Places (C-853 item 10).** A node has 32 places. 8 are kept for the peers it dials
  itself, so peers that come take at most 24, and no crowd of them can cut a node off from
  the peers it chose. One address group (an IPv4 /24, an IPv6 /64) takes at most 8 of the
  24, greeted or not. (The two groupings of IPv6 addresses differ, as they stand: for
  places a group is a /64, `peerNetGroup`, and for the way a stem goes it is a /48,
  `peerCopyGroup`, section 34. A /64 is one network; a /48 is what one site is commonly
  given, so one site of many networks has 8 places for each of its networks, and a stem that
  one of them gave goes back to none of them. For IPv4 both are a /24.) A socket costs its holder nothing until it has greeted, so one address
  holds at most 4 that have not, and when all 24 are taken the oldest socket that has not
  greeted is closed to make room for a newcomer; where all have greeted the newcomer is
  turned away. (All of a machine's own addresses are one group: a node that is reached
  through a relay on its own machine sees every peer in that group, and is given more
  places for it in its limits.)
- **Counters.** `QPeers.stats` counts frames and bytes in and out, for operators and tests.

Not built here: finding peers (addresses are given to a node), node identity (section 33),
choosing peers across address ranges against an eclipse of all a node's links, a headers-only
check of work before a long chain's blocks are fetched from genesis, resuming a cut sync from
another peer without asking the headers again, telling a peer which transactions a node holds
when they meet, and timing and padding defences beyond the waits above.

## 35. A regtest network of node processes on one machine (slice 5d part 3; C-849, C-851)

Code: `crypto/qr_dev/regtest_net.js` (`RegtestNet`) and `crypto/qr_dev/regtest_node_proc.js`
(one node). `crypto/qr_dev/` holds what is for the developer network and tests alone and loads
the test kit; no module under `crypto/qr/` may load from it (`qr_dev_kit.test.js`).
Test: `crypto/qr_regtest_net.test.js`. Developer network only: the nodes use the
reference proofs and the developer hash of `dev_kit.js`. The real proof of work and the real
verifier are proved in the run of section 28; what this proves is the peer layer end to end.

- **Each node is its own process** with its own `DiskStore` folder (`<work>/node-<name>`), a
  wallet and a miner. It listens on a loopback port the system picks. Nodes reach each other
  only over the peer link of section 33 and the messages of section 34: no folder is shared
  and nothing is copied between stores.
- **One clock.** The nodes run on the wall clock. Genesis is set 20 days in the past (the same
  for every node of a network), so some 19,000 blocks 90 seconds apart fit behind it.
- **Driving a node.** The parent talks to a node over the process channel only: start, status
  (tip, height, work, a hash of the whole node state, peers, mempool, share pool), connect,
  disconnect, mine, fund the wallet by mining and claiming, send (to the peer layer, so on
  the stem), make a share (on the stem), Spendable, drop old proofs, stop. A node takes no
  commands from the network, starts no process, and ends when its parent goes.
- **Spendable** is counted by a node from its own ledger and nothing else: the sum, in integer
  units, of a wallet's notes that are on that node's chain, under its newest anchor, and not
  spent. Nodes that are the same node give the same figure for every wallet.
- **Processes.** Every process is recorded by its PID (in memory and as a file under
  `<work>/pids/`), stopped by that PID alone (asked first; killed if it does not end), and
  checked to be gone. `kill` ends one at once, as a crash does. `strays` reads the process
  table for any node process this run started or is the parent of.

What the test proves, with five nodes and seven processes:

1. Three nodes in a line. Blocks mined on one reach all. A send goes down the stem (a to b to
   c), is opened by c, is mined by b, and the others take that block in short form asking for
   nothing. A share of a's own miner goes down the stem into every share pool and into the
   next block. After each step all three are one node: tip, height, work, state hash, and
   Spendable of both wallets (the spent note counts for nothing anywhere).
2. The line is cut. Each side mines its own fork (3 blocks against 5). When the link is back
   the lighter side goes over to the heavier chain by itself, with no new block, as a branch
   (section 31); the heavier side does not move. Then the node that went over is killed with
   SIGKILL. Started again on its own folder (its lock left by a dead process, section 30) it
   is the same node before it has any peer, and goes on with the others.
3. The chain is grown past the pruning window. A new node is killed part of the way through
   its sync, starts again from what its store holds, and finishes. A peer drops its old
   proofs, and another new node with only that peer to ask catches up, keeps the same pruned
   blocks, counts the same Spendable, and mines a block all the others take.
4. Teardown: every PID is ended and checked, the PID folder is empty, no node process is left.

Not built here: a regtest network with the real verifier and ShearHash in every node (a node
process takes its verifier and hash from the developer kit), a fixed-seed wallet file (a
node's wallet seed is held by the parent for the life of the network), and nodes on more
than one machine.

## 36. The pre-mainnet gate list (owner rulings C-887, C-888)

Owner ruling C-887: "mainnet launches on the QUILL book, v12 testnet only, no turnstile; the
lane conditions (empty genesis forever, hybrid note cipher, hash-only seed keys, hash-based
signatures, QUILL supply audit + full verifier read, remove unused curve crates) become a
fixed pre-mainnet gate list; any v12 import reopens it". Mainnet does not launch until every
row holds at the head that launches.

| Gate | From |
|---|---|
| Empty genesis forever | C-887 |
| Hybrid note cipher | C-887 |
| Hash-only seed keys | C-887 |
| Hash-based signatures | C-887 |
| QUILL supply audit and a full read of the verifier | C-887 |
| Unused curve crates removed | C-887 |
| The proof's transcript and trees are SHA-384, made and checked; a SHA-256 one is refused (section 6; built in C-899, to be read with the verifier) | C-888 |
| No aggregate (recursive) block proof until the recursion circuit's transcript and trees are SHA-384: the block-proof slot of the body root and the header's reserved bytes stay zero, no item names an aggregate kind, and a node takes no verifier for one (`crypto/qr_aggregate_gate_node.test.js`) | R176 gate 1 |

Any import from v12 reopens the list.

## 37. The canonical body (R163 on QUILL; Owner rulings SY-12 A to SY-14 A, C-947 to C-949; SY-27 A, C-1003)

Rules: `crypto/qr/block.js` (`itemDigest`, `nextBodyRoot`), `crypto/qr/payout.js`
(`applyBlock`), `crypto/qr/node.js` (`candidate`, `acceptBlock`, `syncChain`, `serve`),
`crypto/qr/mempool.js` (`select`, `named`, `childHolds`), `crypto/qr/peer.js` (the block and short-form
messages). Test: `crypto/qr_next_body_node.test.js`.

Before this, a block's maker chose which transactions its block held. Now each block names the
transactions the next block may hold, so the maker of a block chooses nothing of its own body
but what to leave out: its parent chose the rest, before the block was mined, in the open.

- Each block's template carries a next-body root (48 bytes; the one new field of SY-13 A, beside
  the seat root SY-15 A adds, section 38): one
  SHA-384 hash (domain `nextBody`) over a count and the digests of the transactions the next
  block may hold, in order. A transaction's digest is the one its proof is bound to (its
  public half, its ciphertexts and the book), a batch's the batch digest, so another copy of a
  named transaction under another proof or other ciphertexts is not the one named. The body
  root covers the next-body root, so every share of a block carries it under its header, and
  the share format is otherwise unchanged.
- The block carries the list itself (`next`). A node takes a block only when the list is the one
  the root is of, with no digest twice and no more digests than a fresh block can hold
  transactions (`MAX_NEXT_ITEMS`, 48 MiB over one delivery ciphertext: 10,328) (`next_list`).
  The list's digests count toward its block's bytes, 48 for each (C-1003, PROT F2): toward
  the size limit, the size penalty and the median, so a list is held to them as the rest of the
  block is, and a list longer than its block can carry costs that block its penalty. A peer's
  bound on how long a block may be as it is sent counts the list (`QNode.sizes`, which gives
  the transactions' bytes less the list's, and `peerBlockMost`), and so does the longest
  message. The list goes with the block between
  peers, whole or in short form, and is kept with the block in the store and served with it for
  a sync, so a node that took the block from a peer, opened again on its store, or synced the
  chain, builds the same child.
- A child holds a part of the transactions its parent named, in the order named (`next_body`: a
  transaction not named, or one before another it follows in the list), and in the canonical
  order: most levy per byte first (bytes with the proof), equal rates by digest (`body_order`).
  The maker of the parent so chose which transactions and nothing of their order, and the maker
  of the child chooses only what to leave out. The order needs each transaction's
  bytes with its proof: a body without its proofs, taken in a sync 1,000 blocks down, is held to
  its parent's list alone; its header's work stands for the rest, as for the proofs. The body is
  first held to its own header's template (`block_template`): a body that is not the one its
  header commits to is not that block, whatever its parent named. A body root is worked out with
  the next-body root the block named, never a default (`bodyRoot` refuses a state with none).
- Any part is valid (Owner ruling SY-27 A, C-1003), the empty one included (owner ruling C-859,
  D8 choice B: an empty block at any time, no wait). A list no one can meet in full, because a
  named transaction was never served or no longer holds, or the list is out of the canonical
  order or longer than the child's room, so costs the child only what cannot be held: the rest
  is held, and what is left waits one block more. Before SY-27 A a child held the whole list or
  nothing, so one such transaction emptied the block (round-6 finding PrA SY12-1, PROT F1, ME
  ME-SY6-1). A maker who leaves a named transaction out gives up its levy, and gains no block by
  it.
- An honest node builds the child from its mempool (`QMempool.childHolds`). It splits its room
  (`limit`, the median unless asked for more, and never past the ledger's limit) list first
  (ME P3-1, builder policy, not consensus): it sets aside 48 bytes for each transaction the
  block after could take beside what the child would hold within the whole room, so a full
  block never leaves its list empty while the block after could take a transaction. Within
  what is left it walks the list in the order named and takes each transaction it holds that
  comes after the one taken before it in the canonical order and fits (`QMempool.named`), then
  what the ledger takes of them as one block. It names for
  the block after from its mempool, in the canonical order, leaving out what the child holds,
  and cuts that list to the room the child's transactions leave for its digests (C-1003, PROT
  F3: an honest block never goes over its room for its list, so it pays no penalty for it).
  It names only transactions whose anchors the
  block after next may still use (`QLedger.anchorsHoldAhead`; the list is held one block
  further on than the mempool checks, C-1003, PROT F1). Every held transaction spends what no
  other does, so none of them conflicts with the child's.
- A node takes no Reserve transaction its tip did not name whose rules move before the block
  after next, the first block that can hold it (`QLedger.reserveMoves`: a vote at the first
  block of a cutoff, a vote or a withdrawal at the first block after an epoch ends; a claim
  never). The mempool and a stem refuse it as `reserve_clock`, not a fault, so it is never
  shown, and the wallet builds it again after the next block. One the tip named is held by the
  next block, so it is judged by the next block's rules (`QMempool.checkOffered`, which the
  stem and the relay use too): fetched for the list, relayed late or given back by a reorg, it
  is taken (round 14). Any shown transaction that no block holds while it is still good
  dies, and its inputs stay unspent (a block may hold any part of its parent's list, SY-27 A):
  whatever spends them next shows the same nullifiers, so it is linked to the dead one, as the
  next spend of any shown transaction's input is linked to it. For a lock, that links a dead
  vote's ballot tag, or a dead claim's or withdrawal's unit, to the lock's next action. A
  Reserve transaction dies so when its rules move first (a window vote at its window's end, a
  withdrawal at its epoch's end: `reserve_epoch`), and any transaction when an anchor leaves
  the window first (`anchor_unknown`; `lock_anchor_unknown` for a Reserve transaction's lock
  anchor). A vote cast in the cutoff and left out at its epoch's end is the one that can come
  back: it is dropped and refused while the next epoch waits for its first deposit
  (`reserve_waiting`); offered again once that epoch starts, the same transaction is taken
  while its anchors hold, its note in is unspent (`double_spend`) and its lock leaf is unspent
  (a claim, a withdrawal or another vote of the lock in the meantime spends it: `lock_spent`;
  ledger.js, the Reserve check and the spent sets). Until it is held it is linked as a dead
  one: a Reserve transaction of the lock, in the wait or after it, shows the lock nullifier
  the dropped vote showed, so it is linked to that vote's ballot tag and choice, and a spend
  of its note in is linked to it by that note's nullifier. Measured in qr_next_body_node, with
  L the last block that can hold it and every node holding it from the tip it is offered at:
  a window vote or a withdrawal offered at tip L-4 is still held by L when any one block
  leaves it out of its body and its list; a window vote offered at L-4 is also held when
  blocks L-3 and L-2 both leave it out, or L-3 and L, or L-1 and L, and dies when L-1 and one
  of L-3 and L-2 do, or L-2 and L; one offered at L-3 dies if block L-1 leaves it out. Block
  makers who leave a shown transaction out of enough blocks can always kill it, and one that
  reaches them late has less room, so a wallet offers its vote or withdrawal at least four
  blocks before the window closes, earlier where it can (owner ruling C-1072; rounds 15 to
  21). One taken before is not named while its rules move (round 13; a vote shown and then
  built again on the same lock would show the lock's nullifier with two ballot tags).
- A node pins the transactions its tip named until the child is built (C-1003, PrA SY12-1 and
  PROT F1; QMempool `named`, the payout's list): a replacement of a named transaction is
  refused (`replace_named`; it may replace the copy once the child is built, if the copy is
  still waiting), and no richer transaction puts a named one out of a full mempool. A
  fee-bump of a named copy so cannot take from the next block what its parent named. What is
  pinned is exactly what the honest child holds: what `QMempool.childHolds` gives within the
  median room (never past the ledger's limit), the room for the child's own list set aside, the
  one function the builder builds the child with (ME round 8 P3-1, CA P2-1: no more and no
  other; a walk within the whole room pinned a transaction the reserve leaves out, and left
  unpinned a smaller one after it that the child then holds). A named transaction the child
  does not hold is held as any other, so a richer one may put it out and a replacement may take
  its place (ME P2-1: else a miner who names a whole full mempool shuts out every richer
  transaction and every bump for a block).
- A node fetches what its tip names and it lacks from the peer that sent it the block (C-1003,
  PROT F2; QPeers `getNamed` 17 and `named` 18): after a block in short form or whole, and
  after the last block of a sync run, it asks that peer for the places in the list it does not
  hold in its mempool. The peer answers with those it holds in the open, in place order, never
  from its stem, and with no more than a fresh block may count; each comes in as a transaction
  told in the open. Asking and answer keep to the waits of section 34 (when what is in the open
  is shown): a transaction not yet shown to the peer is asked for as one not held, and is left
  out of an answer. A transaction a node holds only on its stem is asked for as by a node that
  never saw it, so the asking shows nothing of the stem. One ask at a time with each peer, only
  with room for the answer; not asking is no one's fault. An answer out of place order, or with
  a transaction not asked for, is a fault (`named`); an answer to no asking is `unasked_named`.
- A transaction that reaches a node after its block's parent was mined waits one block longer:
  sent now, it is named by the next block and held by the one after it. The mempool is not
  consensus; two nodes that hold different transactions name different lists, and the block
  that lands is the one its child reads.
- The rule covers the body's transactions only (SY-14 A): each share's coinbase stays its maker's
  choice (its commitment, its tier, a pool fee of 0 or one of the four listed rates). Which
  shares a block commits follows its own rule, section 38.

This changes consensus bytes (the template, the body root and so every block id, genesis
included). It is built on the local branch only; the pin needs the Owner's GO on the exact head
(C-604).

## 38. Share seats (R163 on QUILL; Owner ruling SY-15 A, C-950, with SY-12 A)

Rules: `crypto/qr/share_dag.js` (`checkSeats`, `seatsOwed`, `checkBlock`), `crypto/qr/block.js`
(`seatRoot`), `crypto/qr/payout.js` (`candidate`), `crypto/qr/share_pool.js` (`selectSeats`),
`crypto/qr/node.js` (`candidate`, `seatList`, `acceptBlock`, `syncChain`, `serve`, `sizes`),
`crypto/qr/peer.js` (the block and short-form messages). Tests: `crypto/qr_share_seats_node.test.js`, `crypto/qr_share_seats_peer.test.js`.

Before this, which known shares a block committed was its maker's choice, and a share left out
waited for the next block: a maker could hold back others' credit. Now each block names the
shares the next block must commit, its seats, and the next block commits them.

- Each block's template carries a seat root (48 bytes): one SHA-384 hash (domain `seats`) over a
  count and the ids of the seats, in ascending order. The body root covers it, so every share of
  the block carries it under its header. The root of no seats is genesis's: block 1 commits no
  share.
- The block carries the seat shares themselves (`seats`), whole, so every node that holds the
  block holds its seats and can always build the child (the card's "a node that cannot check a
  seat declines to mine" so never arises for a node that holds the block). Seats travel with the
  block between peers, whole and in short form, are stored with it and served for a sync, and a
  peer's bound on a block's length and the longest message count them.
- A seat is checked with the block that names it, against the share DAG as it will stand after
  that block: every rule of a share (its coinbase under its header, its bits, tier, work and
  commitment), no seat the block commits or that was committed before, no two seats alike
  (`seat:` and the share rule's reason), at most 1,024 seats (`seat_count`), ascending ids
  (`seat_order`), and the template's root of their ids (`seat_root`). A seat must build on a
  block that is still recent for the next block: not on the oldest of the eight a share may
  build on now, which the next block moves out (`seat_stale`), and never on the block that names
  it, which did not exist when the seat was made. So the next block can commit every seat.
- A block commits exactly the longest run of its parent's seats, in their order, whose work is
  less than its own window (8 times its target work, the bound every block keeps), and no other
  share (`share_seats`). A seat past that run is not committed by it; its maker may seat it again.
  There is no empty-block exemption for shares: a seat can always be met.
- An honest node commits the tip's seats its window holds and seats the shares of its pool that
  it does not commit, on blocks still recent for the next block, at most 1,024 and with less
  work than the smaller of two windows: its own, and the next block's, whose target follows
  from this block's height and time alone (`bitsAfter`; PSA round 7 P3-1). So a block made long
  after its parent seats no more than its child commits. They are passed by the DAG and named
  in id order. It takes first the shares
  nearest the end of their life: those on the oldest parent, then by id (C-1005, SY-28 A item 4),
  so a share left out now is one a later block may still seat. A seated share stays in the pool
  until a block commits it, and the tip's seats a block cuts (its window holds fewer) go back to
  the pool when that block is taken, to be seated again: taken on the tip, in a sync
  (`syncChain`, for the blocks a share may still build on) and in a reorg (`#reorg`, the fork
  block's seats and the branch's blocks) alike (C-1005, SY-28 A item 4; PSA round 6 P3-1,
  round 7 P3-2); a share that can no longer be seated (its parent is the oldest of the eight) is never
  seated and leaves the pool a block later (`share_stale`). When a reorg leaves a block, its
  committed shares and its seats go back to the pool. A share's hash is made once: the DAG keeps each seat's hash with its id, and the block
  that commits it uses that hash.
- A share sent now is seated by the next block and committed by the one after it, within the
  seven blocks that may commit it: the second to the eighth after the one it builds on (section
  26; one seats it, the next commits it).
- A block's own coinbase claims its commitments once, as every share does: a block that commits
  or seats a share claiming one of them is refused (`seat:share_commitment_seen` and the like).
  A miner that keeps its coinbase across templates gives it to the node (`candidate`, option
  `coinbase`; C-1005, SY-28 A item 5): the pool then seats no share that claims one of its
  commitments, and a template whose owed or named shares claim one is refused
  (`seat_conflict`, at the share's place), so the miner changes its commitment before it mines.
- What stays the maker's choice: which shares of its pool it seats (a share it does not seat
  waits for the next maker), and each share's coinbase (SY-14 A).

This changes consensus bytes (the template, the body root and so every block id, genesis
included). It is built on the local branch only; the pin needs the Owner's GO on the exact head
(C-604).
