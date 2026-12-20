# QUILL + DINS: Stop Point 1 report (11 Dec 2026)

Branch `claude/quill-dins`, cut from `claude/qr-shear` at `c8a86278`. Local only: nothing pushed,
merged or pinned. The design is NOT locked and no consensus wiring has started. This report is the
measured comparison the goal file asks for, then a decision card.

## 1. What was measured, and how

Every row below is a real prover and a real verifier run on the pool server, inside the C-796
slice: threads 4-5 only (two threads unless a row says one), 10 GB cap, own lock, own folders.
Release builds. Zero-knowledge ON in every hash-based row. Each proof was written to a file and
checked by a separate fresh verifier process. Witnesses come from the shared builder kit
(`honestQTx`) through `crypto/qr/spend_export.js`; attack runs start from an honest transaction
and break one named field.

The statement is the full 2-in 2-out spend of QR-DESIGN section 5, the same relation as
`statementHolds`: per input a key hash, an owner-tag hash, a note commitment, a 40-step tree path
and a nullifier; per output a note commitment; 64-bit values; in = out + fee; the proof bound to
the transaction digest. With SHA-384 that is 94 SHA-512 compressions.

| # | System (pin) | Hash inside the statement | Zero-knowledge | Security setting | Proof bytes | Prove | Verify (fresh process, in-verifier time) | Peak memory prove / verify |
| - | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | Binius64 `487127b4`, rate 1/8 | SHA-384 (ruled) | on | 96 bits, unique decoding (crate constant) | 278,576 | 0.58 s (0.65 s on one thread) | 0.32 s (same on one thread) | 715 MB / 340 MB |
| 2 | Binius64, rate 1/4 | SHA-384 | on | 96 bits | 296,944 | 0.44 s | 0.32 s | 637 MB / 340 MB |
| 3 | Binius64, rate 1/2 | SHA-384 | on | 96 bits | 393,360 | 0.38 s | 0.33 s | 610 MB / 340 MB |
| 4 | Binius64, one constant changed to a 128-bit target, rate 1/8 | SHA-384 | on | 128 bits, unique decoding | 351,152 | 0.57 s | 0.32 s | 715 MB / 339 MB |
| 5 | same, rate 1/4 | SHA-384 | on | 128 bits | 373,648 | 0.44 s | 0.32 s | 637 MB / 339 MB |
| 6 | same, rate 1/2 | SHA-384 | on | 128 bits | 490,064 | 0.38 s | 0.32 s | 610 MB / 339 MB |
| 7 | ProveKit `5ecf4c79` (World Foundation), SHA-256 commitment | SHA-384 | on (default hiding mode) | 128 bits, Johnson bound | 537,189 | 19.3 s (22.4 s on one thread) | 4.5 s whole process (5.6 s on one thread) | 3.1 GB / 1.6 GB |
| 8 | ProveKit, BLAKE3 commitment | SHA-384 | on | 128 bits, Johnson bound | 540,103 | 19.1 s | 4.6 s | 3.1 GB / 1.6 GB |
| 9 | ProveKit, SHA-256 commitment. COMPARABLE, algebraic hash | Poseidon2 over the BN254 scalar field | on | 128 bits, Johnson bound | 311,633 | 0.31 s | 0.12 s (0.14 s on one thread) | 83 MB / 57 MB |
| 10 | ADMITv3 as built (FCMP++ curve tree), 2 inputs | n/a (curves) | yes | discrete log; broken by a quantum attacker | 7,781 | 1.73 s | 42.8 ms | 17.5 MB |
| 10b | ADMITv3 output range proof, each of 2 | n/a | yes | discrete log | 14,433 each | 13.7 ms each | 10.2 ms each | 2.5 MB |

ADMITv3 total for 2-in 2-out: 36,647 bytes of proof material, about 1.75 s to prove, about 63 ms
to verify. Its 1-input and 8-input rows in the same run: 6,564 B / 0.76 s / 25.9 ms and
14,571 B / 6.87 s / 177.6 ms.

Other measured facts:

- Binius64 circuit: 85,546 AND constraints. ProveKit R1CS for the SHA-384 spend: 1,891,479
  constraints after its own reduction; its one-time `prepare` step took 322 s and 7.9 GB (keys
  20 MB and 28 MB). The Poseidon2 comparable prepares in 8 s.
- A one-real-input spend (the other a dummy) costs the same as two real inputs, as designed
  (Binius64 rate 1/2: same 393,360 bytes).
- Attack runs, Binius64: witnesses with a broken balance, tree path, nullifier or output
  commitment were each refused by the prover; a proof checked against another transaction was
  refused by the verifier, at every rate.
- Run logs, by name, under the scratch `runs/` folder: `bn-sha256`, `bn-s128`, `pk-sha384-sha256`,
  `pk-sha384-blake3`, `pk-poseidon2cmp-sha256`, `admit-bench`, `admit-range`, `one-thread`.

## 2. What was NOT measured as a full spend, stated plainly

- Plonky3 at the pin `0d803737`, binary-field path (owner ruling Q3 of 10 Dec). Its only
  zero-knowledge mode is a reference protocol limited to traces of at most 2^8 rows and 16
  columns (its own README). The SHA-512 circuit needs 8,192 rows and 3,403 columns. So the ruled
  path cannot produce a zero-knowledge spend today. The 10 Dec figure (341,938 bytes, 4.7 s) was
  NOT zero-knowledge and stays labelled so.
- Plonky3 prime-field path with the hiding FRI commitment: exists, but a spend needs a new
  hand-written circuit. Not built, not measured.
- Stwo: zero-knowledge blinding now lives in the `starkware-libs/proving` leaf prover (2026); the
  older pin measured in the 5 Dec research had none. A spend there is a new circuit. Not built,
  not measured. Its default setting is a 96-bit conjectured one; the conjecture family was
  disproved in late 2025, so only proven-regime settings should count.
- FAEST and the other VOLE-in-the-head schemes: they are signatures. A general-circuit proof in
  that family grows linearly with the circuit, and the spend has 94 SHA-512 compressions. No
  spend was built or measured; the 5 Dec research measured FAEST signatures only (9,340 B and
  17,984 B).
- No phone run and no p2p-host run yet. All figures are pool-server threads 4-5.

## 3. Reading the numbers

- Size is the cost of going hash-based: 279 to 540 kB per spend against 37 kB today, 7.6 to 14.7
  times larger.
- Binius64 is the only measured system that proves the ruled SHA-384 statement fast (under a
  second) and verifies it in a time a two-core node can carry (0.32 s).
- ProveKit works and is the most mature of the two (audited May 2026, 128-bit proven-regime
  setting, phone bindings), but with a standard hash inside the statement its verifier needs
  4.5 s and 1.6 GB per transaction. That fails modest hardware. With an algebraic hash it is
  small and fast (row 9), at the price of resting all money on Poseidon2 for ever.
- Neither system's own Merkle trees use the ruled 48-byte SHA-384: both commit with SHA-256 or
  BLAKE3 (32 bytes). Meeting ruling Q2 inside the proof itself needs a hash-suite addition and
  will add bytes; it is not in these figures.
- Risk on Binius64: its zero-knowledge mode is new (added May 2026, a padding fix on
  18 Nov 2026), it has no audit that I could confirm, and its built-in target is 96 bits (row 4
  shows the price of 128: about 26% more bytes, same times).

Modest-hardware budget, arithmetic from the measured rows (not a measurement): at 0.32 s per
proof on one thread, a two-core node checks about 6 proofs a second, about 180 spends in 30 s.
Bytes bind first: at 279 kB a proof (row 1) plus about 9 kB of note delivery, an 8 MiB block
holds 29 spends, 16 MiB holds 58, 32 MiB holds 116, each well inside the 30 s check.

## 4. Keeping ADMITv3 against replacing it

The owner's own definition (quoted in the 5 Dec research): ADMITv3 means the rules and the
privacy (full membership, one tag bound to secret and position, value balance, binding to
transaction, root and anchor), not the curve arithmetic.

- Keeping the ADMITv3 curve proof itself cannot be quantum-resistant: a quantum attacker forges
  membership, links and forges spend tags, and breaks commitment binding (inflation). Carrying
  it beside a hash proof would add 37 kB and 1.75 s per spend and buy nothing the hash proof
  does not already give; C-791 also rules out switch commitments.
- Keeping ADMITv3 as rules, with the proof swapped, is what rows 1 to 8 measure: the statement
  is ADMITv3's (full-set membership, one nullifier per note, balance, range, binding) in hashes.
  This is the preferred baseline.
- Replacing the privacy model (smaller anonymity sets, rings, buckets) would shrink the 40-step
  path that is 85% of the statement, but it breaks the full-membership rule. Not proposed.

## 5. C-793 check against Whitepaper 3.3 and specs (done first)

Whitepaper confirmed as Version 3.3, 11 December 2026. The `claude/qr-shear` code differs from it
in these places; each must be settled before the design is locked. None changes the hash count
by more than a few compressions.

1. No hidden asset tag in the note (whitepaper line 91 wants it from genesis).
2. Dummy inputs use fresh random secrets (`tx_build.js:31`); the whitepaper wants them derived
   from the wallet key so a replacement shows the same spend tags.
3. Anchor rule: the code takes any root of the last 64 blocks (`ledger.js:7`); the whitepaper
   says multiples of 8, 9 to 73 blocks back.
4. No levy rules; a test accepts a zero fee (`qr_rules.test.js:178`).
5. Coinbase pays hidden notes directly (QR-DESIGN section 9); the whitepaper's DINS pays credit
   over the share DAG and miners collect by claims.
6. Miner login by address and signature (QR-DESIGN:272); the whitepaper says a worker name only.
7. Block total omits the size penalty terms.
8. Fixed 8 MiB cap (QR-DESIGN:229) against C-808 (sized from measured verification).
9. Transaction digest does not bind the network name and genesis hash (`tx.js:42`).
10. Delivery ciphertext length is not fixed (`suite.js:25`); the whitepaper wants a fixed-size memo.
11. The note nonce is called `rho`, which is also the name of the smallest unit of SHE.
12. Shape: 2-in 2-out (ruling Q5) against the whitepaper's 2 or 8 inputs, 3 hidden outputs and a
    decoy; 16-lock Reserve transactions do not fit 2x2. Owner decision.
13. Proof pruning after 1,000 blocks and a 320-byte header are not in the whitepaper. Owner decision.
14. Reserve and Vault have no quantum-resistant design yet; the code hardcodes no epoch length.
15. Genesis date in QR-DESIGN (Q2 2027) conflicts with the mainnet date pinned in `specs/`.

Whitepaper and specs faults outside this job, for the record: testnet epoch 8 days (ruling: 4);
hash-bonus floor 0 and a 2/3 vote; several specs still say 400-day epochs; `specs/consensus.md:34`
mentions a 1% development address, against the no-dev-fee rule.

## 6. Generations (C-810)

Built on this branch, red test first (`crypto/qr_generations.test.js`, red `91a94a8d`, green
`a08a3501`). The 40-level note tree is read as a tree of generations: the lowest 34 levels are
one generation (2^34 = 17.2 billion notes, above the 12 billion of the ruling) and the 6 levels
above join 64 generations under one anchor. A new generation opens by plain appending: no reset,
no migration. A note of any generation is spent by the same 40-step path, so old generations
stay spendable for ever, a spend does not reveal its generation, and the measured proof already
includes it: zero extra bytes. Open point for the card: 2^34 or 2^33 per generation.

## 7. DINS on this foundation

DINS stage 1 (share DAG, roll-forward, PPLNS, vardiff) is hashes and proof of work already and
needs no change. Stage 2 (private claims) becomes one more statement in the same proof system:
a claim proves that its share commitments are under the DAG root, shows one nullifier per share
and mints one hidden note; range and balance are inside the proof, so the per-block curve range
aggregate goes away. A claim costs about what a spend costs (the path dominates), so claim
capacity per block follows the block size chosen at the card, not the 14.6 kB of today. Claims
and spends are built by the same shared builder kit, and Spendable stays what the chain proves.
Nothing of DINS is built on this branch yet.

## 8. Recommended parameters (draft, for the card; nothing locked)

- Proof system: Binius64 with the SHA-384 statement, rate 1/8, zero-knowledge signature of
  knowledge over the transaction digest; target raised to 128 bits if the owner accepts 351 kB.
- Statement: ADMITv3's rules in hashes, with the section 5 gaps closed before the lock.
- Tree: depth 40 as 64 generations of 2^34 notes.
- Block: 90 s kept; fresh block size from the card (8, 16 or 32 MiB); proofs prunable after
  burial as in QR-DESIGN section 8, if the owner accepts that trust change.
- Before any lock: an independent review lane on the Binius64 zero-knowledge layer, a phone run
  and a two-core p2p-host verify run, and the 48-byte commitment hash inside the proof.

## 9. Owner rulings of 11 Dec 2026 and the Reserve multi-lock check

Ruled after this report: option A (Binius64, SHA-384 statement); 128-bit target by default
(351,152 bytes); 16 MiB fresh block; 2^34 notes per Generation; 2-in 2-out kept, with a check
that Reserve multi-locks fit cleanly.

The check. The whitepaper allows up to 16 locks of exactly pi SHE in one transaction. A strict
2-in 2-out spend has two outputs, so it carries one lock and the change. Three ways to fit a
multi-lock, with the measured cost of the first (run `lockprobe`, 128-bit target, rate 1/8,
threads 4-5, zero-knowledge on; a size and time probe, not a transaction format):

| Shape | Proof bytes | Prove | Verify | Peak memory |
| --- | --- | --- | --- | --- |
| 2 in, 2 out (the ruled spend) | 351,152 | 0.57 s | 0.32 s | 715 MB |
| 2 in, 17 commitments out (16 lock slots and the change) | 356,144 | 0.66 s | 0.33 s | 822 MB |

- L1 (recommended). A second fixed shape used only by Reserve lock transactions: 2 inputs, 16
  lock slots (unused slots are dummies) and one change note. One transaction locks up to 16 pi,
  as the whitepaper says, for 5 kB and 0.1 s more than a spend. Every lock transaction looks
  alike; ordinary sends stay 2-in 2-out. Cost: a second circuit to build, test and review.
- L2. Strict 2-in 2-out for everything: one lock per transaction, so 16 locks are 16 chained
  transactions (5.6 MB, about 9 s of proving). No second circuit.
- L3. One lock note that carries a public multiplier (k times pi). Fits 2-in 2-out in one
  transaction, but shows how much each holder locked and makes ballots of different weights
  distinguishable. Not recommended: it weakens the whitepaper's privacy goal.

A 16 MiB block holds about 46 spends at 351 kB plus about 9 kB of note delivery each.

C-819 (11 Dec, 17:21Z) raised the fresh block to 48 MiB: about 139 spends by bytes. Checking
139 proofs at 0.32 s each is about 45 s on one thread and 22 s on two, against a 30 s block.


## 10. Block-level proof aggregation (C-819): what was built and measured

All runs: Binius64 at the 128-bit target, pool threads 4-5 under the 10 GB cap, real prover, the
spend of section 1 as the statement. Probe modes of `crypto/native/qr/binius-spend` (`agg`,
`QUILL_SPENDS`). None of this is a block format.

### 10.1 True aggregation (a proof that verifies other proofs): not provable at this pin

Binius64 ships a recursion crate that turns its verifier into a circuit. The circuit that verifies
ONE spend proof was built and its witness filled from a real proof:

| Inner proof (zero-knowledge off) | Wiring claim | AND | BMUL | ZERO | Build | Peak memory | Outer proof |
| --- | --- | --- | --- | --- | --- | --- | --- |
| rate 1/8, 186,832 B | deferred | 1,895,132 | 691,286 | 512,600 | 10.0 s | 3.3 GB | refused: address needs 65 bits, 63 fit |
| rate 1/8, 186,832 B | in circuit | 1,895,132 | 3,340,690 | 850,786 | 20.5 s | 5.9 GB | refused: 68 bits |
| rate 1/2, 229,008 B | deferred | 2,303,572 | 2,592,992 | 623,086 | 15.4 s | 4.7 GB | refused: 65 bits |
| rate 1/2, 229,008 B | in circuit | 2,303,572 | 5,242,396 | 961,272 | 26.9 s | 7.4 GB | refused: 68 bits |

The spend itself is 85,546 AND constraints, so verifying one spend proof in a circuit costs 22
to 27 times the spend in AND constraints alone. The prover (with and without zero-knowledge)
refuses to set up a circuit of that size: its wiring address is limited to 63 bits. So no outer
proof exists and nothing can be said about its size or time. Two more facts stand against it at
this pin: the recursion crate verifies only proofs made WITHOUT zero-knowledge, and a block
builder must never see such a proof of a user's spend; and a block of 139 spends would need 139
of these circuits.

### 10.2 One proof over N spends by one prover: works up to 8

N copies of the spend statement in one circuit, one proof, zero-knowledge on, rate 1/8:

| Spends in one proof | AND constraints | Proof bytes | Bytes per spend | Prove | Verify (fresh process) | Peak memory prove / verify |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 85,546 | 351,152 | 351,152 | 0.57 s | 0.33 s | 716 MB / 341 MB |
| 2 | 171,082 | 356,224 | 178,112 | 0.71 s | 0.35 s | 913 MB / 402 MB |
| 4 | 342,154 | 386,160 | 96,540 | 0.99 s | 0.41 s | 1.32 GB / 554 MB |
| 8 | 684,298 | 421,024 | 52,628 | 1.58 s | 0.48 s (0.49 s on one thread) | 2.15 GB / 1.04 GB |
| 16 | 1,368,586 | none | | refused: address needs 64 bits | | |
| 32, 64 | | none | | refused: 66 and 68 bits | | |
| 128 | | none | | stopped by the 10 GB cap while building | | |

A proof made for 4 spends is refused when checked as a proof for 2 (`VERIFY_REFUSED`).

This needs every witness in one place. A wallet can do it for its own spends. A block builder
cannot: it would need every sender's secrets, which breaks the whitepaper's privacy goal. So this is wallet
batching, not block aggregation.

### 10.3 What it means for a 48 MiB block

Not measured, computed from the figures above: a full block of 139 separate spends costs about
45 s of proof checking on one thread and about 22 s on two, against a 30 s block. A node that
saw the transactions in its pool has checked them already; a node syncing from genesis has not,
and on one thread it cannot keep up with full blocks.
