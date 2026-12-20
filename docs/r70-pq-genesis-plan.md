# R70 post-quantum genesis hooks

Design and implementation plan, and a Zenodo-ready preprint outline. Planning only. This document does not change product code, pins, consensus bytes, Spendable, or wallet display. It does not perform the R14 pin or the five-book move.

Public row: post-quantum genesis hooks. Type Y. The pin rides R14, which is still to do. The three hooks exist so a later move to post-quantum cryptography does not need a chain reset and does not, by itself, lose coin or the ability to re-prove a note.

Tip this plan was read from: `defc0108e2537fd1755e92f7028df09b010fee18`, branch `grok/r70-plan`, remote `forgejo` only. R07 and R02 are already on that tip. R07 is the spend-signature update whose v12 squash is `7fb8f0e7` (the spend signature names its book and genesis) and whose pin commit is `6bff3d64`. R02 is the lock-owner binding whose commit `4fc7e16b` puts the whole note, the chain, and the epoch under the owner signature, merged through the combined pin `53e12ca0` and `7beaf039`.

The hooks are not a live post-quantum spend, proof system, or replacement of Pedersen, range proofs, or the Ed25519 lock-owner signature.

## A. Threat model

### Assumption

No public, verified cryptanalysis is treated here as evidence that Curve25519, ristretto255, Selene, Helios, or Ed25519 is broken today. This plan is not a new cryptanalysis. It is a design for the day a discrete-logarithm break arrives, whether that break is quantum or classical.

The quantum case is Shor's algorithm: a cryptographically relevant quantum computer computes discrete logs on these curves in polynomial time. That computer is not assumed to exist. The classical case is any later algorithm that computes the same discrete logs. The hooks are the same in both cases. Unverified public claims of a break are not inputs to this design.

SHA-256 is assumed to keep preimage resistance and collision resistance at the level expected of a 256-bit hash. Grover's algorithm is the quantum search bound, not a practical break that this plan treats as present. Hash-based hooks fail if that assumption fails. Lattice schemes (ML-DSA, ML-KEM) are candidates for later steps. They are not assumed unbreakable, which is why the dormant lock-owner hook is hash-based.

### What a discrete-log break does

ADMITv3, as the whitepaper states, rests on the discrete logarithm on Selene, Helios, and Ed25519, on the soundness of its Bulletproof-based proofs, and on Pedersen commitments for the hiding of amounts. The shipped tree also uses ristretto255, which is a prime-order encoding of the Curve25519 / Ed25519 group, and X25519 for scan keys. A discrete-log break covers all of those. It does not, by itself, break SHA-256.

| Surface | After the curve falls | Stays private? |
| --- | --- | --- |
| Pedersen commitments (`crypto/note.js`) | Not binding: an opener can be moved to another value. Not hiding for an amount an attacker can test, and the commitment point itself yields the discrete-log relation the proofs used. | No. |
| Range proofs (Bulletproofs+ on ristretto in the native admit prover; the FS-1 inner-product stack on Selene/Helios) | Soundness fails. A proof can claim an amount the note does not have. | The amount does not stay hidden, and inflation becomes possible. |
| Spend tags and FS-1 leaves | Points and hash-to-curve images that were hiding a key become openable. A tag that was only a hash stays a hash. A tag that is a curve point does not. | Only the hash bytes, not the curve points. |
| Note keys | Ed25519 spend public keys and X25519 scan public keys yield the private scalars. Stealth one-time keys fall with them. | No. |
| Note encryption | `wrapBlind` / `unwrapBlind` in `crypto/note.js` are ristretto Diffie-Hellman of the Pedersen blind and the amount onto the destination admit base. The ephemeral point and the ciphertext are on the chain. Recorded wraps can be decrypted later. This is harvest-now-decrypt-later. | No, unless the note was re-protected under a key the break does not reach, before the break. |
| P2P handshake | The node sources do not call X25519, Noise, or Ed25519. The peer handshake in the node is not a curve key agreement. A discrete-log break does not, by itself, decrypt that handshake. | The handshake bytes are whatever the node already sent in the clear. There is no curve key in that path to fail. |
| Pool login | Login is an Ed25519 signature check. A break forges logins. It does not decrypt an old login, because the login is not a key agreement. | Authentication fails closed. Past login messages were not secret curve plaintexts. |
| Wallet | Spend signatures, stealth keys, scan keys, and vault owner signatures are the same keys as above. Whoever can sign can spend and can open notes the wallet could open. | No. |
| Vault / Reserve | The lock-owner signature is Ed25519 over the note, the chain, and the epoch (R02). The Reserve contract checks that signature through an Ed25519 precompile. A break forges the owner and can seize the lock. The secp256k1 EIP-712 path on the Reserve typed data falls to the same class of algorithm on a different curve. | No. |

What does stay private, under the hash assumption: a SHA-256 commitment whose preimage was never sent, the Merkle frontier once it commits to leaves, and a hash-derived blind whose input the owner still holds. Those objects do not hide amounts or recipients today. They are how an owner later shows "this note was mine" without asking the broken curve to agree.

Harvest-now-decrypt-later is about confidentiality of recorded key agreements, not about signature forgery. Signature forgery is a later active attack. Both are in scope. The hooks do not stop either one by themselves. They are the material a later protocol needs so the chain does not have to be thrown away.

The hooks do not re-encrypt historical notes. A curve break can still open every ristretto wrap already on the chain. Re-protection is a later owner decision (D5). Privacy of past amounts and past scan matches is not saved by publishing a hash.

## B. Inventory at this tip

### What `crypto/pq_hooks.js` is

The module is on the tip. Four commits on 18 Nov 2026, each with the required sign-off and no other trailer: `994044a4` (red tests), `75c99f9a` (the module), `aaee7037` (short-owner red test), `54eb6a60` (refuse a short owner). Nothing else imports it. The only importer is `crypto/pq_hooks.test.js`.

The file header states the limit, and the code matches it. The module is hash commitments only. It is not the live Pedersen note, the packed range proof, the spend signature, or the Ed25519 lock-owner signature.

What it actually computes:

- `noteSetHash` is a SHA-256 multiset of note-commitment bytes. Each note is hashed under `shear-pq-noteset-v1`, the digests are sorted, and the sorted list is hashed again. Order does not matter. A note record contributes its `commit` only, not its value. This is not a Merkle frontier, not an FS-1 leaf, and not carried in the coinbase or in the block.
- `hashDerivedBlind` derives a 32-byte blind and a 32-byte commitment from a hash input and a u64 value, under `shear-pq-blind-v1` and `shear-pq-blind-open-v1`. There is no wrap version token and no extra randomness.
- `lockOwnerCommit` is SHA-256 under `shear-pq-lock-owner-v1` of an owner string of at least 32 bytes. It is not an SLH-DSA public key and not an SLH-DSA signature.

`withPqSidecar` copies the transaction and sets `tx.pq` to `{ noteSet, blinds, lockOwner }`. The file comment also names `block.pq`. No function writes a block field. The tests place a `pq` property on a header object only to show that `encodeHeader` ignores it. `lockOwner` is filled only when `kind` is `lock` and `owner` is present. `pqTxSidecar` feeds each output's public `commit` bytes into `hashDerivedBlind`. That input is already on the transaction. It is not an owner-held secret. `compactTx` does not list `pq` among its keys, so the compact body ignores the sidecar. `digestTx` of the original equals `digestTx` of the copy. `encodeHeader` ignores a `pq` field on the header. `consensusFingerprint` does not contain `shear-pq-` or `pq.noteSet`. The tests assert those four facts, and they assert that the calls do not change a note value or a mint counter.

An inventory run of that existing test, one light-lock run on this host, was 16 pass and 0 fail. That run confirms the sidecar behaviour above. It does not make the published hooks true. The sidecar is not R70 done.

The gap against the published claim:

| Published hook | On the tip today |
| --- | --- |
| SHA-256 accumulator over every admitted note, in each block. The refresh wording is a SHA-256 Merkle frontier over the FS-1 leaf set, carried in the coinbase. | Order-independent multiset of commitment bytes, on `tx.pq` only. Not in the coinbase. Not in the header. Not over FS-1 leaves. |
| Hash-derived output blinding, with a wrap version token, so an owner can prove the note again under new rules. | Hash-derived blind and commitment. No version token. Not attached to the live output. |
| Dormant SLH-DSA commitment in the Vault/Reserve lock owner slot. | SHA-256 of a 32-byte-or-longer owner string. No parameter set. No public key. No signature. The live owner slot remains the R02 Ed25519 signature. |

The in-tree public wording is the whitepaper section "Post-quantum readiness": a SHA-256 accumulator over every admitted note, carried in each block; output blinding derived from a hash; a dormant SLH-DSA key commitment in the owner slot of every Reserve lock. A search of the roadmap and the specs on this tip did not find a second paragraph that says "Merkle frontier" or names a wrap version token. Those two phrases are the refresh detail this plan reconciles with the whitepaper. The whitepaper files are not edited.

### Dependencies

R07 is on v12, as the ancestor commits above. The live spend algorithm id in `crypto/asert.js` is `ed25519-shear-spend-v2`. R02 is on v12. The live lock-owner algorithm id is `ed25519-shear-lock-owner-v2`. Both strings are already pin material. The hook domains are not.

### Elliptic-curve uses

Selene and Helios are the curve cycle in the vendored `helioselene` crate: a cycle towering Ed25519, on the Ed25519 field `2^255-19` and a second prime field. FS-1 leaves, membership, generators, and the spend proof use that cycle. FCMP vector commitments and the generalized bulletproof stack sit on the same vendor tree. Separately, the native admit prover implements Bulletproofs+ range proofs on ristretto255. Pedersen notes, ADMIT hash-to-curve, vault nullifiers, and the note wrap are ristretto255 in JavaScript and in the wallet. Ed25519 is the spend signature, the stealth key, the lock-owner signature, and the pool login. X25519 is the scan key and the payment-code shared secret. secp256k1 appears only on the Reserve EIP-712 path.

The node sources have no X25519, Noise, or Ed25519 call on the peer handshake. Pool login is the Ed25519 authentication surface. Note confidentiality is the ristretto wrap, not a transport KEM.

Files on the combined-1120 / LAG-6 list were read and are not edited. The ones that use a curve are named in the table: `wallet/lib/shear_ristretto.dart`, `wallet/lib/shear_sodium.dart`, `wallet/lib/shear_note.dart`, `wallet/lib/shear_admit.dart`, `wallet/lib/shear_ledger.dart`. The rest of that do-not-edit list did not match the curve search and is left untouched anyway.

Every file the curve search returned, with a role:

| File | Role |
| --- | --- |
| `THIRD_PARTY_NOTICES.txt` | prose or notice that names a curve; not a curve operation |
| `contracts/Reserve.sol` | Reserve contract checks the lock owner with an Ed25519 precompile |
| `crypto/address.js` | Ed25519 spend key and X25519 scan key; payment code and dest opening |
| `crypto/admit.js` | ADMIT membership on ristretto255 (hash-to-curve) |
| `crypto/admit_tree.js` | ADMIT tree over ristretto points |
| `crypto/asert.js` | pin names the live algorithms ed25519-shear-spend-v2 and ed25519-shear-lock-owner-v2; it does not name the hooks |
| `crypto/asert.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/claim_fee.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/dart_withdraw_verify.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/eip712.js` | secp256k1 EIP-712 signatures for Reserve typed data; not an ADMITv3 curve |
| `crypto/flow_sheet.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/fs1_fingerprint.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/fs1_leaf.js` | FS-1 leaf bytes: ristretto encodings of admit point, hash-to-curve, and commitment |
| `crypto/fs1_pin.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/fs1_pin_trees.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/lock_owner_vector.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/mine_base.js` | mine-base registration is an Ed25519 signature by the owner key |
| `crypto/mine_base.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/mine_base_vector.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/native/admit/Cargo.lock` | native admit prover: Bulletproofs+ range proof on ristretto, plus the FS-1 binding |
| `crypto/native/admit/Cargo.toml` | native admit prover: Bulletproofs+ range proof on ristretto, plus the FS-1 binding |
| `crypto/native/admit/src/bpplus.rs` | native admit prover: Bulletproofs+ range proof on ristretto, plus the FS-1 binding |
| `crypto/native/admit/src/fs1.rs` | native admit prover: Bulletproofs+ range proof on ristretto, plus the FS-1 binding |
| `crypto/native/admit/src/lib.rs` | native admit prover: Bulletproofs+ range proof on ristretto, plus the FS-1 binding |
| `crypto/native/vendor/monero-oxide-77788c3/ADMIT_PIN.json` | vendor manifest or notice for the Selene/Helios and FS-1 stack |
| `crypto/native/vendor/monero-oxide-77788c3/Cargo.lock` | vendor manifest or notice for the Selene/Helios and FS-1 stack |
| `crypto/native/vendor/monero-oxide-77788c3/Cargo.toml` | vendor manifest or notice for the Selene/Helios and FS-1 stack |
| `crypto/native/vendor/monero-oxide-77788c3/SHEAR_PATCHES.md` | vendor manifest or notice for the Selene/Helios and FS-1 stack |
| `crypto/native/vendor/monero-oxide-77788c3/THIRD_PARTY_NOTICES.md` | vendor manifest or notice for the Selene/Helios and FS-1 stack |
| `crypto/native/vendor/monero-oxide-77788c3/THIRD_PARTY_NOTICES.txt` | vendor manifest or notice for the Selene/Helios and FS-1 stack |
| `crypto/native/vendor/monero-oxide-77788c3/divisors/Cargo.toml` | elliptic divisors used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/divisors/src/ec.rs` | elliptic divisors used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/divisors/src/lib.rs` | elliptic divisors used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/divisors/src/tests/mod.rs` | elliptic divisors used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/fcmps/Cargo.toml` | FCMP vector-commitment spend proof (R07) on the same curve stack |
| `crypto/native/vendor/monero-oxide-77788c3/fcmps/src/lib.rs` | FCMP vector-commitment spend proof (R07) on the same curve stack |
| `crypto/native/vendor/monero-oxide-77788c3/fcmps/src/prover/mod.rs` | FCMP vector-commitment spend proof (R07) on the same curve stack |
| `crypto/native/vendor/monero-oxide-77788c3/fcmps/src/shear_r07.rs` | FCMP vector-commitment spend proof (R07) on the same curve stack |
| `crypto/native/vendor/monero-oxide-77788c3/fcmps/src/tests.rs` | FCMP vector-commitment spend proof (R07) on the same curve stack |
| `crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/Cargo.toml` | inner-product / bulletproof arithmetic used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/src/tests/inner_product.rs` | inner-product / bulletproof arithmetic used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/tests/arithmetic_circuit_proof.rs` | inner-product / bulletproof arithmetic used by the FS-1 proof stack |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/Cargo.toml` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/README.md` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/benches/helioselene.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/ciphersuite.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/field/mod.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/field/verified/invert.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/field/verified/mod.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/field/verified/pow.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/field/verified/red.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/field/verified/sqrt.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/lib.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/helioselene/src/point.rs` | Selene/Helios curve cycle (field and point code towering Ed25519); FS-1 uses it |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/Cargo.toml` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/scripts/recompute_generators.sh` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/bin/fs1_bench.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/bin/fs1_generators.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/bin/fs1_spend_bench.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/chain_tree.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/ct.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/generators.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/leaf.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/membership.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/rulings.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/spend.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/tree_cli.rs` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/vectors/generators.txt` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/vectors/n1_leaf.txt` | FS-1 leaf, membership, generators, and spend on the Selene/Helios cycle |
| `crypto/note.js` | live Pedersen note on ristretto255, and the ECDH wrap of the blind and the amount |
| `crypto/owned_portal.js` | portal owner bound to an Ed25519 spend public key |
| `crypto/pq_hooks.js` | hash-only sidecar; names Ed25519 only to say it is not the live lock-owner signature |
| `crypto/r05_book_magic.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/r05_round1.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/range_packed.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/reserve_evm.js` | Reserve EVM boot and the Ed25519 precompile used for lock-owner checks |
| `crypto/reserve_evm.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/reserve_vault.js` | Vault/Reserve lock owner: Ed25519 signature and ristretto lock equality |
| `crypto/reserve_vault.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/reserve_vault_trial_snap.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/spend.js` | Ed25519 spend signature over shear-spend-v2 (book and genesis; R07) |
| `crypto/spend.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/spend_book.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/stealth_ed25519.js` | one-time Ed25519 spend key for a stealth destination |
| `crypto/t21_split.js` | note split on ristretto255 |
| `crypto/vault_audit.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/vault_reward_fs1.js` | Vault reward leaf and nullifiers on ristretto255 |
| `crypto/vault_reward_fs1.test.js` | test, fixture, or vector that drives a curve operation above |
| `crypto/vectors/gen_job_witness_v1.mjs` | test, fixture, or vector that drives a curve operation above |
| `crypto/vectors/gen_mine_base_v1.mjs` | test, fixture, or vector that drives a curve operation above |
| `crypto/vectors/lock_owner_msg.txt` | prose or notice that names a curve; not a curve operation |
| `deploy/STRATUM_CHECKLIST.md` | prose or notice that names a curve; not a curve operation |
| `deploy/reload-stratum-units.sh` | pack, licence, or deploy script that names a curve; not a live operation |
| `docs/RANGE-H-AND-FS1-PIN.md` | prose or notice that names a curve; not a curve operation |
| `docs/fs1-generators.md` | prose or notice that names a curve; not a curve operation |
| `docs/licensing-audit.md` | prose or notice that names a curve; not a curve operation |
| `node/mine_loop.js` | miner loop builds an Ed25519 stealth spend key |
| `node/pack/zip_node.py` | node pack copies the noble Ed25519 module into the zip |
| `node/scripts/fs1_tree_vectors.js` | FS-1 test-vector generator, ristretto255 hash-to-curve |
| `node/soak_vps.js` | soak script signs with a stealth Ed25519 key; not consensus |
| `node/src/fs1_tree.js` | FS-1 leaf set: 96-byte O \|\| I \|\| C ristretto encodings of each admitted note |
| `node/tests/b_leaf_fund.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/e2e/net.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/fs1_lock_kit.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/support/mine_base_dest.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_admit_anchor_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_admit_consensus.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_admit_membership_bind_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_admit_v3_fund_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_bspend_leaf_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_coinbase_key_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_dart_withdraw_queue_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_finder_levy_accept_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_frontier_burial_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_fund_verdict_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_gate_evm.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_ibd_unsigned.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_interest_reorg_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_lock_does_not_stall.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_mempool_parse_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_mine_reg_wiring_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_n1_leaf_cost.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_node_pack.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_p2p.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_portal_per_lock_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_pot_prop.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_r01c_light_scan_e2e_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_r83_fs1_root_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_range_canonical_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_reorg.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_reserve.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_reserve_trial_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_spend_chain_reopen_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_spend_cross_book_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_spend_sig.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_spend_tags_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_typed_inflation_v12.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_vault_seal.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_vort1_register.js` | test, fixture, or vector that drives a curve operation above |
| `node/tests/test_withdraw_owner_auth_v12.js` | test, fixture, or vector that drives a curve operation above |
| `package-lock.json` | dependency manifest for a curve library |
| `package.json` | dependency manifest for a curve library |
| `pool/README.md` | prose or notice that names a curve; not a curve operation |
| `pool/src/main.js` | pool boot reports login auth as ed25519 or dest-only |
| `pool/src/mine_login.js` | mine login derives an admit base from the operator Ed25519 seed |
| `pool/src/pool.js` | pool login verifies an Ed25519 signature |
| `pool/src/pool_ident.js` | pool operator identity is an Ed25519 spend key |
| `pool/src/wallet_api.js` | wallet API accepts a 64-byte Ed25519 signature |
| `pool/tests/test_audit_hardening.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_job_witness_v12.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_login_dest_budget_v12.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_mine_base_offer_v12.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_mine_login_v12.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_pool_certified_payees_v12.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_pool_ident_boot.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_pool_own_mine_base_v12.js` | test, fixture, or vector that drives a curve operation above |
| `pool/tests/test_pool_withdraw.js` | test, fixture, or vector that drives a curve operation above |
| `scripts/host-rebuild/lib/common.sh` | pack, licence, or deploy script that names a curve; not a live operation |
| `scripts/isa_scan.py` | pack, licence, or deploy script that names a curve; not a live operation |
| `scripts/licenses/components.json` | pack, licence, or deploy script that names a curve; not a live operation |
| `scripts/packaging/stage_packs.py` | pack, licence, or deploy script that names a curve; not a live operation |
| `site/tests/dummy_model.mjs` | test, fixture, or vector that drives a curve operation above |
| `site/whitepaper/index.html` | public claim text for the three hooks; not a curve implementation; not edited |
| `site/whitepaper/whitepaper.md` | public claim text for the three hooks; not a curve implementation; not edited |
| `specs/100c.md` | prose or notice that names a curve; not a curve operation |
| `specs/admit.md` | prose or notice that names a curve; not a curve operation |
| `specs/confidential.md` | prose or notice that names a curve; not a curve operation |
| `specs/consensus.md` | prose or notice that names a curve; not a curve operation |
| `specs/flow.md` | prose or notice that names a curve; not a curve operation |
| `specs/law.md` | prose or notice that names a curve; not a curve operation |
| `specs/mine-base.md` | prose or notice that names a curve; not a curve operation |
| `tests/fixtures/isa_debian_curve25519.txt` | prose or notice that names a curve; not a curve operation |
| `tests/privacy.walk.js` | test, fixture, or vector that drives a curve operation above |
| `tests/spend_box.js` | test, fixture, or vector that drives a curve operation above |
| `tests/test_hardening_p0.js` | test, fixture, or vector that drives a curve operation above |
| `tests/test_isa_baseline.js` | test, fixture, or vector that drives a curve operation above |
| `wallet/assets/licenses/THIRD_PARTY_NOTICES.txt` | prose or notice that names a curve; not a curve operation |
| `wallet/bin/emit_proved_withdraw.dart` | wallet code or pack script that calls Ed25519, X25519, or ristretto255 |
| `wallet/lib/shear_admit.dart` | wallet ADMIT hash-to-ristretto; read-only, combined-1120 |
| `wallet/lib/shear_ctf.dart` | wallet helper that imports the Ed25519 module |
| `wallet/lib/shear_ed25519.dart` | wallet Ed25519 (RFC 8032) sign, verify, and stealth tweak |
| `wallet/lib/shear_fs1.dart` | wallet FS-1 leaf and proof binding |
| `wallet/lib/shear_identity.dart` | wallet identity: Ed25519 spend seed and X25519 scan |
| `wallet/lib/shear_leaf_vote.dart` | leaf vote uses the wallet curve helpers |
| `wallet/lib/shear_ledger.dart` | wallet spend signing with Ed25519 or stealth; read-only, combined-1120 |
| `wallet/lib/shear_mine_base.dart` | mine-base registration signed by Ed25519, scan via X25519 |
| `wallet/lib/shear_note.dart` | wallet note open and Pedersen fields; read-only, combined-1120 |
| `wallet/lib/shear_pack.dart` | wallet pack builds an Ed25519 owner signature |
| `wallet/lib/shear_reserve.dart` | wallet Reserve lock and change destinations from Ed25519 seeds |
| `wallet/lib/shear_ristretto.dart` | wallet ristretto255 points and hash-to-curve; read-only, combined-1120 |
| `wallet/lib/shear_sodium.dart` | wallet libsodium ristretto255 hot path; read-only, combined-1120 |
| `wallet/lib/shear_vault_reward.dart` | wallet vault-reward nullifiers on ristretto |
| `wallet/lib/shear_view_key.dart` | view key opens scan (X25519) and spend (Ed25519) material |
| `wallet/lib/shear_withdraw.dart` | wallet withdraw owner signature, Ed25519 |
| `wallet/lib/shear_x25519.dart` | wallet X25519 (RFC 7748) scan and payment-code shared secret |
| `wallet/pack/zip_windows.py` | wallet code or pack script that calls Ed25519, X25519, or ristretto255 |
| `wallet/pubspec.lock` | dependency manifest for a curve library |
| `wallet/pubspec.yaml` | dependency manifest for a curve library |
| `wallet/test/change_height_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/coinbase_label_paint_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/continuum_070_responsive_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/continuum_070_spendable_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/continuum_071_book_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/continuum_072_send_v12_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/emit_wallet_lock_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/fixtures/body_scan_node.mjs` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/fs1_prove_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/leaf_vote_wire_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/licenses_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/mine_base_cert_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/mine_dest_d2_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/note_h_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/payable_dest_088_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/privacy_walk_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/r131_coinbase_open_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/read_open_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/restore_derived_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/restore_lock_change_tag_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/restore_lock_note_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/shear_portal_id_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/shear_vote_plan_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/shear_wallet_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/spendable_hard_lock_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/support/r01c_node.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/t18_off_ui_check.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/vault_fix_v12_test.dart` | test, fixture, or vector that drives a curve operation above |
| `wallet/test/view_key_audit_test.dart` | test, fixture, or vector that drives a curve operation above |

## C. Genesis-time hooks

These hooks are not a live post-quantum spend. They do not verify an SLH-DSA signature, an ML-DSA signature, or an ML-KEM ciphertext on the hot path. They do not replace Pedersen, the range proof, or `ed25519-shear-spend-v2`.

### Version fields and algorithm agility

The pin already names the live algorithms: `SPEND_SIG` is `ed25519-shear-spend-v2` and `LOCK_AUTH` is `ed25519-shear-lock-owner-v2`. A new algorithm id is a pin change. That change is R14. Until that owner GO, new ids exist only as constants inside the hook module and must stay out of `consensusFingerprint`, which is what the current tests already require.

Recommended ids, not pinned by this plan:

- Frontier: `shear-pq-fs1-frontier-v1`. Version 1 is the Merkle mountain range below.
- Blind: `shear-pq-blind-v1`, with a numeric wrap version inside the hash. Version 1 is the hash-derived opening. A later version is a new domain, not a silent change of version 1.
- Lock owner: `shear-pq-lock-owner-slh-v1`. Version 1 means "SHA-256 commitment to an SLH-DSA-SHA2-128s public key". It does not mean "a signature was checked".

The live Ed25519 algorithms keep their current ids. The hook ids sit beside them. Promoting a hook id into the fingerprint is a consensus touchpoint (section D).

### One accumulator

Use one object, so both public sentences are true.

The object is a SHA-256 Merkle mountain range over the ordered FS-1 leaf set. Each leaf is the 96-byte encoding already defined for an admitted note: `O || I || C`, the ristretto encodings of the admit point, its hash-to-curve image, and the commitment (`node/src/fs1_tree.js`). The range is built in admission order. The leaf hash binds the index, so this is not the current sorted multiset. The peaks of the range are the frontier. The accumulator named by the whitepaper is the root derived from those peaks and the leaf count.

The coinbase of every block carries the frontier: the leaf count and the peaks. The genesis coinbase carries the empty frontier. Every later coinbase carries the frontier after that block's newly admitted leaves. The coinbase is inside the block, so the accumulator is in each block. One field, one place. The header does not grow a new root. `encodeHeader` stays as it is until a separate GO, which this recommendation does not ask for.

The current `noteSetHash` multiset is not this object. It hashes commitment bytes, ignores order, ignores the FS-1 leaf, and lives on `tx.pq`. It should stop being described as the hook. The pure function that replaces it, when the later job is allowed to edit the module, takes an ordered list of 96-byte leaves and returns the peaks, the count, and the root.

Appending a leaf is a consensus rule only when the coinbase field is enforced. That enforcement waits for the owner GO. The pure function can be tested without it.

### Hash-derived blinding

Keep a hash-derived opening beside the live Pedersen blind. Do not remove Pedersen.

Version 1: `blind = SHA-256(domain || u32le(1) || input)` and `commitment = SHA-256(open domain || u32le(1) || blind || u64le(value))`. The wrap version token is that `u32le(1)`. A later rule uses a new version number under the same function shape, so an owner who still holds the input can open the note under the rule that was current when it was made. The token is not a claim that version 1 is post-quantum hiding. It is a label so two rules cannot be confused.

The input has to be something the owner can recompute and an attacker cannot. The later job must not hash the public commitment alone and call that a blind. A recommended input, to be fixed in the red test before any wiring, is the owner's existing spend-seed domain separation already used for the note, which is not written into `tx.pq`. This plan does not choose a new secret and does not put that secret on the chain.

### Lock-owner commitment

The live R02 signature stays the owner check. The dormant commitment is an additional field, not a replacement of `ed25519-shear-lock-owner-v2`, until a later GO says otherwise. Overwriting the live signature would change lock authorization. That is out of this row.

The dormant field is a SHA-256 commitment to the 32-byte SLH-DSA-SHA2-128s public key, under the version id above. The signature (7856 bytes) is not in the lock. Nothing verifies a signature when the lock is created or spent. The owner can later open the commitment by revealing the public key. A still later protocol, under its own GO, can ask for a signature under that key. That protocol is not this hook.

### Commitment-scheme migration

1. Height 0 of the book that R14 seals carries the empty frontier in the genesis coinbase, and every lock on that book carries the dormant commitment field from the first lock. Pedersen is still the note. Ed25519 is still the spend and the lock owner.
2. Each admitted leaf extends the frontier. The coinbase of the admitting block carries the new peaks. The root is the accumulator.
3. Each output that the owner can re-prove also carries, off the consensus digest until the pin GO, a versioned hash-derived commitment. After the pin GO it is consensus. Before that GO it is a pure function and a sidecar test.
4. A later recovery protocol, in the spirit of ZIP 2005, checks the hash-derived opening and the frontier membership instead of asking the broken curve to accept a forged proof. ZIP 2005 is precedent: it binds note material so a later recovery protocol can run, it is not itself a post-quantum spend, and it does not repair privacy. This plan does not import its pool, its circuit, or its key schedule.
5. Replacing Pedersen, or verifying SLH-DSA on every lock, is not a step of this migration. See D5 and D3.

### Candidates, sizes, and verify cost

Sizes below are from the cited standard. FIPS 203, 204, and 205 do not state a cycle count. Where a hash count or a cycle count appears, it is an external measurement and is labelled as one. It is not a FIPS fact.

SLH-DSA / FIPS 205, Table 2. SHA-2 and SHAKE of the same set share lengths. Public key / signature bytes:

| Set | Public key | Signature | NIST category |
| --- | --- | --- | --- |
| 128s | 32 | 7856 | 1 |
| 128f | 32 | 17088 | 1 |
| 192s | 48 | 16224 | 3 |
| 192f | 48 | 35664 | 3 |
| 256s | 64 | 29792 | 5 |
| 256f | 64 | 49856 | 5 |

Verify cost, not from FIPS: the NIST CSRC slides "SPHINCS+ smaller parameter sets" give hash counts for the `s` sets of 2214 (128s), 3183 (192s), and 4692 (256s) on verification. Signing hash counts in the same slide are about 2.19e6, 3.77e6, and 3.28e6. ePrint 2024/367 measured SHAKE-128s verification at 179603 cycles on that paper's RISC-V root-of-trust prototype, and reported the SHA-2 sets at about half the speed of the SHAKE sets on the same prototype. Those figures are that paper's measurement.

ML-DSA / FIPS 204. Public key / signature bytes, as published and as repeated by ETSI TR 104 239-3 Table 1 and by the public-key sizes in RFC 9881:

| Set | Public key | Signature | NIST category |
| --- | --- | --- | --- |
| ML-DSA-44 | 1312 | 2420 | 2 |
| ML-DSA-65 | 1952 | 3309 | 3 |
| ML-DSA-87 | 2592 | 4627 | 5 |

Verify cost, not from FIPS: the CRYSTALS-Dilithium round-3 specification (8 February 2021), AVX2 on Skylake, median verify cycles 118412 (level 2), 179424 (level 3), and 279936 (level 5). Public-key sizes in that paper match FIPS 204. Signature sizes do not, for the level-3 and level-5 sets (3293 and 4595 in the paper, 3309 and 4627 in FIPS 204). The size table above is the FIPS table. The cycle counts are that paper's measurement of the round-3 code, not a FIPS fact.

ML-KEM / FIPS 203. Encapsulation key / decapsulation key / ciphertext / shared secret, also stated in draft-ietf-tls-mlkem-07:

| Set | Encapsulation key | Decapsulation key | Ciphertext | Shared secret | Category |
| --- | --- | --- | --- | --- | --- |
| ML-KEM-512 | 800 | 1632 | 768 | 32 | 1 |
| ML-KEM-768 | 1184 | 2400 | 1088 | 32 | 3 |
| ML-KEM-1024 | 1568 | 3168 | 1568 | 32 | 5 |

FIPS 203 states no verify or decapsulation cycle count. This plan does not invent one.

Hybrid the evidence supports: X25519MLKEM768 in draft-ietf-tls-ecdhe-mlkem-01. The client share is 1216 bytes (1184 ML-KEM-768 encapsulation key plus 32 X25519). The server share is 1120 bytes (1088 ciphertext plus 32 X25519). In that draft the shared secret is the concatenation of the ML-KEM secret and the X25519 secret, 32 bytes each. The draft's own security note is that the argument depends on the TLS 1.3 transcript, and that the same concatenation is not assumed secure in another protocol. A later re-protection of note wraps would need its own design. It is not a genesis hook and it is not wired here. Pure ML-KEM, from draft-ietf-tls-mlkem-07, is the alternative when the owner no longer wants the curve half.

For comparison only, the live Ed25519 public key is 32 bytes and the signature is 64 bytes (RFC 8032). The live X25519 share is 32 bytes (RFC 7748). The dormant SLH-DSA public key matches that 32-byte width. An ML-DSA public key does not.

## D. Migration without a chain reset

A privacy chain that already has history cannot splice a new genesis field into old blocks and still call those blocks the same chain. The public claim is that the hooks are present from genesis, so a later post-quantum spend does not need another reset. On this tip the hooks are not in the blocks. R14 is the planned public-testnet pin move, still to do, and it is the moment a fresh v12 book starts with the hooks in its height-0 coinbase. This job does not perform that pin and does not move the five books.

What has to be true at height 0 of that book, before it is sealed:

- The genesis coinbase carries the empty FS-1 frontier (count zero).
- Every later block's coinbase carries the frontier after the leaves that block admitted.
- Every Reserve lock carries the dormant SLH-DSA commitment beside the live Ed25519 owner signature.
- Hash-derived blinding has a wrap version token from the first output that uses it.
- Pedersen, the range proof, and the Ed25519 spend and lock signatures are unchanged.
- The fingerprint names the hook ids. That naming is the pin. It is not done before R14.

What waits for a later owner GO:

- The R14 pin itself, and the five-book move that follows a fingerprint change. The accumulator is in consensus once the coinbase carries it, so all five books move together. This plan does not choose book bytes.
- Any consensus byte listed below.
- A live post-quantum spend.
- Replacing Pedersen with the hash-derived blind.
- Re-encrypting historical notes.
- Publishing the preprint. The owner publishes on Zenodo after the hooks are real. This document is the outline only.

Coin already on the current books is not moved by this plan. How a book move carries balances is the R14 job, under the owner's GO. The hooks are what make that new book's later cryptography a rule change rather than a second genesis.

### Consensus touchpoints that need the owner's GO

Each of these changes bytes other nodes must agree on, or changes the pin those bytes are named by. None of them is authorized by this plan.

1. `consensusFingerprint` / the pin preimage. Naming `shear-pq-fs1-frontier-v1` or the lock-owner id changes the fingerprint. Every book that binds the fingerprint changes with it. That is why R14 is a fresh book and not a patch on the running books.
2. The coinbase transaction body. Carrying the count and the peaks changes the coinbase bytes, the transaction digest, and the block's transaction-merkle root.
3. `digestTx` and `compactTx`, if the sidecar is promoted into the signed body. Today they ignore `tx.pq`. Making them read it is a consensus change even if the field is "only a hash".
4. `encodeHeader`, if the frontier were placed in the header. This plan recommends the coinbase instead, so this touchpoint stays closed unless the owner rejects D2.
5. The FS-1 admission rule that says which 96-byte string is a leaf. The frontier commits to that set. Changing the leaf encoding changes the frontier.
6. The Reserve lock body. Adding the dormant field beside the R02 signature changes the lock bytes that are signed and hashed. Replacing the R02 signature is a further change and is not recommended.
7. The Pedersen note encoding, if hash-derived blinding ever becomes the live commitment.
8. The shear-spend-v2 message, if a post-quantum spend signature is added.
9. The range-proof statement, if a post-quantum range proof replaces Bulletproofs+.
10. The five book identifiers and their genesis hashes, which move because items 1 and 2 moved. The move is R14. It is not designed here.

P2P handshake bytes are not on this list: the node handshake is not a curve key agreement. Pool login is Ed25519, but the pool is not consensus. A later change to pool login is a separate row. Wallet display and Spendable are out of this row even if a later row touches keys.

## E. Work breakdown after combined-1120

This breakdown is for a later implementation job. It starts only after combined-1120 has landed. It does not start from this plan's branch as a code branch. It re-reads the do-not-edit list at that tip before any edit, because combined-1120 is still in flight and may have moved files.

Do not edit, and do not collide with: `wallet/lib/shear_ledger.dart`, `shear_note.dart`, `shear_admit.dart`, `shear_ristretto.dart`, `shear_sodium.dart`, `shear_tip_tick.dart`, `main.dart`, `shear_lock.dart`, `shear_session.dart`; `wallet/bin/e2e_wallet.dart`; `node/src/rpc.js`; `node/tests/e2e/net.js`, `tip_gap.js`, and the v12 e2e and tip-gap driver tests; the wallet tests named `follow_*`, `tip_*`, `note_open_*`, and the other combined-1120 test files; `site/whitepaper/**`. Spendable and wallet display stay out.

### Files

Pure step, the only code the later job should touch before a pin card:

- `crypto/pq_hooks.js`. Evolve in place (D1). Replace the multiset with the frontier function. Add the wrap version token. Define the SLH-DSA public-key commitment. Keep the sidecar off the digest.
- `crypto/pq_hooks.test.js`. Red tests first, in this same file. Do not add a second product test file unless the owner asks.

Wiring step, only after the owner GO for that byte. Named so the later job does not go looking in the wrong place. Not edited in the pure step:

- Coinbase body: `node/src/chain.js` (`coinbaseTx`) and `crypto/coinbase_notes.js`.
- Leaf bytes: `node/src/fs1_tree.js` and `crypto/fs1_leaf.js`, read-only unless the owner GOs a leaf change. The frontier should consume the existing 96-byte leaf, not invent a new one.
- Fingerprint: `crypto/asert.js`, only on the R14 card.
- Lock body: `crypto/reserve_vault.js` and the wallet Reserve files, only on a card, and never as a display change.
- Header: `crypto/header.js` only if D2 is rejected. Default is do not touch it.

### Steps

1. Branch from the then-current v12 tip after combined-1120. Do not branch from this plan commit.
2. Red tests against the current module. A reordered leaf list must change the frontier (the current multiset test expects the opposite, so that test goes red for real). A wrap version of 2 must not open a version-1 commitment. A 32-byte key must commit, and the commitment must not equal the key. The fingerprint assertion stays green: the new ids are still absent.
3. Change `crypto/pq_hooks.js` so those tests go green for the frontier, the version token, and the SLH-DSA commitment, and stay green for "sidecar ignored by compactTx, digestTx, encodeHeader, and the fingerprint".
4. Run that one file on a light host under the light lock, one run, no heavy slot. Show the red log and the green log.
5. Stop. Open a card before any coinbase byte, pin line, lock-body byte, or book move. Do not merge and do not push without the owner's GO.

### Test plan

Red first. The existing file is the test. Do not loosen an assertion to keep the multiset green. The reorder test is the red: today's code sorts, the frontier must not.

Light host only. One file at a time. No heavy slot. Do not schedule the run on a coordination host or on a laptop. Do not write a host temporary directory. Do not start a suite, an end-to-end run, a miner, or a prover loop. If the light lock is busy, wait for that host's lock or use another light host. Do not take a heavy slot instead.

The pure-step tests cover: empty frontier is stable; appending a leaf changes the root; a different order is a different root; the same leaves in the same order match; version 1 and version 2 blinds differ; a short owner key is refused; the commitment does not contain the raw key; `compactTx`, `digestTx`, `encodeHeader`, and `consensusFingerprint` still ignore the sidecar; a note value and a mint counter are unchanged.

They do not cover a live signature verify, a coinbase byte, or a book hash. Those tests are written only after the matching GO, and they are red against the parent before the wiring.

### Host needs

A light host with Node and the existing dependency tree already present. The light lock. No native rebuild, no RandomX, no prover. No pool heavy slot. The desktop named above is not a test host.

## F. Open owner decisions

### D1. Evolve `crypto/pq_hooks.js`, or replace it

Options:

- Evolve the module in place: keep the file, the sidecar tests, and the rule that the fingerprint does not name the hooks. Replace the three constructions.
- Replace the module with a new file and delete this one.

Recommendation: evolve it. The file already says what it is not, and the tests already lock the "not in the pin" rule. A new file would orphan that rule and invite a second, conflicting hook. The multiset, the version-less blind, and the bare SHA-256 owner commit are what get replaced inside the file. They are not kept as a second accumulator.

### D2. One accumulator formulation

Options:

- Keep today's sorted multiset of commitment bytes on `tx.pq`.
- Put a single SHA-256 root in the block header.
- SHA-256 Merkle mountain range over the ordered FS-1 leaf set, peaks and count carried in the coinbase, root derived from the peaks. The header is unchanged.

Recommendation: the third. It is one object. The whitepaper's "accumulator over every admitted note, in each block" is the root, and the block carries it because the coinbase is in the block. The refresh wording's "Merkle frontier over the FS-1 leaf set, in the coinbase" is the peaks. The current multiset is not left as the published hook.

### D3. SLH-DSA parameter set for the dormant lock-owner commitment

Options:

- SLH-DSA-SHA2-128s. Public key 32 bytes. Signature 7856 bytes, not carried. Verification, if a later protocol asks, is 2214 hash calls on the NIST slide cited in section C. Category 1.
- SLH-DSA-SHA2-128f. Same 32-byte public key. Signature 17088 bytes. Faster signing, larger future signature.
- A larger `s` set (192s or 256s). Public key 48 or 64 bytes. Heavier verify.
- ML-DSA-44 instead. Public key 1312 bytes. Not what the published row names, and it widens every lock.

Recommendation: SLH-DSA-SHA2-128s. The dormant slot holds a SHA-256 commitment to the 32-byte public key. The signature is not on the lock and is not verified when the lock is made. Category 1 matches the curve the hook is standing in for. The `s` set is the one whose future signature is smaller. Signing slowness does not matter, because signing is not on the consensus path. SHA-2 matches the hash the chain already uses. SHAKE-128s has the same lengths if the owner prefers it; the recommendation is SHA-2. This is not a live signature on every lock.

### D4. What may be wired and tested now, and what waits for R14

Options:

- Wire the coinbase, the pin, and the books in the same job as the pure functions.
- Pure functions and sidecar tests now. Coinbase bytes, fingerprint, lock-body bytes, and the five-book move wait for R14 and a separate GO.
- Do nothing until R14, including the pure functions.

Recommendation: the second. All of it is still GO-gated before it merges or pins. "Now" means after combined-1120, on a branch, light host, no push: evolve the module and run the red-then-green file in section E. "Later" means the ten touchpoints in section D, especially the R14 pin and the five-book move. This plan's own job wires nothing.

### D5. Dual-commit recoverability, or replacing Pedersen

Options:

- ZIP 2005 style: Pedersen stays the live commitment. The versioned hash-derived blind is a second opening the owner can use in a later recovery protocol. The frontier binds the leaf set. Privacy of old wraps is not fixed.
- Replace live Pedersen with the hash-derived blind at the R14 genesis.
- Replace Pedersen only when a post-quantum spend is specified, which may be never, and until then keep the dual commitment.

Recommendation: the third, which includes the first. Dual-commit from the new book's height 0. Hash-derived blinding does not replace Pedersen in R14 and does not replace it in this row. A replacement is a new spend scheme. It waits for its own design and its own GO, and it may never be the right replacement if a lattice commitment is chosen instead. ZIP 2005 is the precedent for "bind now, recover later", not a design to copy and not a privacy repair.

### D6. Licence of the Zenodo preprint

Options:

- CC-BY-4.0 for the preprint.
- A different Creative Commons licence.
- All rights reserved.

The software stays under the repository licence in every option. The preprint licence does not relicense the code.

Recommendation: CC-BY-4.0, matching the two existing Shear preprints cited in section G. The preprint's `[LICENSE]` field stays a placeholder until the owner deposits it. This recommendation is not a filled-in fact.

### D7. Preprint length and shape

Options:

- A short technical note in the style of "AdmitV1: Shear Admittance over the Fluxset": A4, about four pages, numbered sections, a "what this is not" section, plus an explicit Limitations section in the style of "One Hash Equals One Transaction: Continuity-Prunable Settlement on a Chronoflux Ledger".
- The longer sociophysics format.

Recommendation: the hybrid short note. About four pages. Numbered sections. "What this is not" and Limitations both present. Not the longer format. Version 1.0 when it is deposited. The outline is section G. The prose is not written in this job.

## G. Zenodo-ready preprint outline

This is the outline for the preprint that is R70's last step. It is not the paper, and it is not a deposit. The owner publishes it on Zenodo beside the existing Shear preprints after the design is fixed and the hooks are real. No upload and no draft filing is part of this job.

The paper reports the hooks and the migration plan from this design and from the shipped tree. It does not report a new cryptanalysis. It does not cite a rumour of a break as evidence.

### Metadata

| Field | Value |
| --- | --- |
| Title | `[TITLE]` |
| Recommended title | Post-quantum genesis hooks for a privacy chain |
| Author | `[AUTHOR]` |
| ORCID | `[ORCID]` |
| Affiliation | `[AFFILIATION]` |
| Recommended affiliation | Shear project · shear.digital |
| Date | `[DATE]` |
| Version | `[VERSION]` |
| Recommended version | 1.0 |
| Licence | `[LICENSE]` |
| Recommended licence | the D6 recommendation, CC-BY-4.0, not filled in as a fact |
| Keywords | `[KEYWORDS]` |
| Recommended keywords | privacy, cryptocurrency, post-quantum cryptography, hash-based signatures, key encapsulation, note commitments, harvest-now-decrypt-later |
| Abstract | `[ABSTRACT]` |
| Resource type | Publication / preprint |
| Access | open |
| Language | en |
| Page size | A4 |
| Header | PREPRINT · `[DATE]` · shear-testnet-v12 |
| Filename | `post-quantum-genesis-hooks.pdf` |
| Recommended communities | none |
| Related identifiers | 10.5281/zenodo.22738035; 10.5281/zenodo.22037205 |

The filename has no personal name. Author, ORCID, and affiliation stay placeholders. The recommended affiliation line has no personal name.

### Draft abstract

DRAFT. One paragraph, to be rewritten when the hooks are the code on the pinned book, not before.

DRAFT: A privacy chain whose notes are Pedersen commitments on ristretto255, whose range proofs and FS-1 spend proofs rest on Selene, Helios, and Ed25519, and whose spend and lock-owner signatures are Ed25519, can leave those schemes in place and still be able to move later. From the genesis coinbase of the book sealed with the hooks, every block carries a SHA-256 Merkle frontier over the ordered FS-1 leaf set of admitted notes; every output that must be re-proved carries a hash-derived blind labelled with a wrap version; and every Reserve lock carries a dormant commitment to an SLH-DSA-SHA2-128s public key beside the live owner signature. None of the three is a post-quantum spend. If a discrete-logarithm break arrives, a later recovery protocol can use the frontier and the versioned opening without resetting the chain. Historical note encryption, which is a ristretto Diffie-Hellman wrap of the blind and the amount, remains exposed to harvest-now-decrypt-later unless those notes are re-protected. The pin that names the hooks, and the book move that follows it, are a separate genesis step and are not a second reset after that book exists.

### 1. Introduction

What the chain already is: notes, range proofs, FS-1 leaves, Ed25519 spend (R07), Ed25519 lock owner (R02). What fails if the discrete log fails. Why the hooks have to be in the genesis coinbase rather than added later. One sentence that the paper is a design report, not a break.

### 2. Related work

Numbered citations, `[1]` style.

- ZIP 2005, Ironwood quantum recoverability: note-commitment binding so a later recovery protocol can run. Not a post-quantum spend. Not a privacy fix. Not copied.
- Post-quantum key registration and the same ZIP's pattern of committing to a key before it is used to spend.
- Hash-based signatures: FIPS 205 SLH-DSA, and the SPHINCS+ line it standardizes.
- KEMs: FIPS 203 ML-KEM, and the hybrid X25519MLKEM768 construction.
- Harvest-now-decrypt-later: recorded Diffie-Hellman traffic, distinct from later signature forgery.
- Pedersen commitments and ristretto255 (RFC 9496), plus Ed25519 (RFC 8032) and X25519 (RFC 7748).
- The AdmitV1 preprint, by title and DOI only: "AdmitV1: Shear Admittance over the Fluxset", https://doi.org/10.5281/zenodo.22738035.
- The continuity preprint, by title and DOI only, for the Limitations shape: "One Hash Equals One Transaction: Continuity-Prunable Settlement on a Chronoflux Ledger", https://doi.org/10.5281/zenodo.22037205.

### 3. Threat model

The section A table, in paper form. State the assumption that no verified break is claimed. Separate Shor's algorithm as a future capability from a classical break as a second, also unclaimed, possibility. Separate harvest-now-decrypt-later (note wrap, scan shared secret) from forgery (spend, lock owner, pool login). State that the node handshake is not a curve key agreement.

### 4. Method

The paper reads the design and the shipped tree. It does not run a new attack.

- 4.1 Inventory of elliptic-curve dependencies, grouped as in section B: keys, commitments, range proofs, note encryption, pool login, wallet, Vault/Reserve. The node handshake is listed as not a curve.
- 4.2 Hook design: the one frontier object, the version token, the dormant commitment.
- 4.3 Cost tables: the FIPS size tables from section C, with the external hash counts and cycle counts in a separate table that says they are not FIPS facts.

### 5. The three genesis hooks

- 5.1 FS-1 Merkle frontier in the coinbase, and why that is also the per-block accumulator.
- 5.2 Hash-derived blinding and the wrap version token. Pedersen stays live.
- 5.3 Dormant SLH-DSA-SHA2-128s commitment beside the Ed25519 lock owner. No signature on the lock.

### 6. Migration without a reset, and consensus placement

What height 0 of the new book must contain. Why the running books cannot grow the field backwards. What waits for R14: the pin, the fingerprint, the five-book move. The ten touchpoints, each with the reason it is gated. Explicit statement that this paper's implementation status does not include that pin.

### 7. What this is not

- Not a live post-quantum spend or range proof.
- Not a replacement of Pedersen.
- Not a repair of historical note encryption.
- Not evidence that a curve is broken.
- Not a copy of ZIP 2005's pool, circuit, or key schedule.
- Not a wallet display change and not a change to Spendable.
- Not a claim that the hash-only sidecar already on the tree is the hook.

### 8. Limitations and falsifiers

Required. State at least:

- The hooks are not a live post-quantum spend. A forged Ed25519 signature still spends, until a later protocol says otherwise.
- A curve break can still expose historical note encryption. The wraps already on the chain are harvest-now-decrypt-later plaintexts unless the notes are re-protected under a key the break does not reach.
- The pin and the five-book move wait on R14 and the owner's GO. Until that book exists, the hooks are a specification and a pure function, not a chain rule.
- The dormant commitment does not hide the lock. It binds a future public key. Losing the owner's preimage loses the ability to open it.
- The frontier binds the FS-1 leaf bytes. If those bytes are not the admitted note the whitepaper means, the accumulator is wrong. Falsifier: a leaf encoding that omits an admitted note, or a coinbase that does not carry the peaks.
- Hash-count and cycle figures are external measurements. A deployment that treats them as a FIPS requirement is wrong.
- SHA-256 is an assumption. A break of SHA-256 breaks the hooks.
- ML-KEM and ML-DSA are candidates, not commitments this hook makes. A lattice break does not, by itself, break the SLH-DSA commitment. A hash break does.
- The node handshake being free of a curve is a statement about the tree that was read. A later transport that adds a curve KEM is a new harvest-now-decrypt-later surface and is outside this outline.

Falsifier for the whole claim: a review that finds the coinbase does not carry the frontier, or that the lock does not carry the dormant commitment, on the book that was supposed to be sealed with the hooks.

### 9. Implementation status

Written only when the hooks are the real ones. Until then the honest status is: the tree has a hash-only sidecar that is not the three hooks; the fingerprint does not name them; R07 and R02 are on the tip; R14 is not done. After the pure functions land, say so, and still say the pin has not moved. After R14, cite the book and the field, and not before.

### 10. Conclusion

The chain can keep Pedersen and Ed25519 and still carry, from the genesis of the R14 book, the three objects a later recovery protocol needs. That is a migration without a second reset. It is not yet a post-quantum spend, and it does not save notes that were already wrapped to a curve key.

### References

`[1]` style. Real and retrievable. No social-media post, no rumour, no unverified claim of a break.

- [1] ZIP 2005: Ironwood Quantum Recoverability. Status Final. https://zips.z.cash/zip-2005
- [2] NIST FIPS 205. Stateless Hash-Based Digital Signature Standard. 13 August 2024. https://doi.org/10.6028/NIST.FIPS.205
- [3] NIST FIPS 204. Module-Lattice-Based Digital Signature Standard. 13 August 2024. https://doi.org/10.6028/NIST.FIPS.204
- [4] NIST FIPS 203. Module-Lattice-Based Key-Encapsulation Mechanism Standard. 13 August 2024. https://doi.org/10.6028/NIST.FIPS.203
- [5] Kwiatkowski, Kampanakis, Westerbaan, and Stebila. Post-quantum hybrid ECDHE-MLKEM Key Agreement for TLSv1.3. draft-ietf-tls-ecdhe-mlkem-01. https://datatracker.ietf.org/doc/html/draft-ietf-tls-ecdhe-mlkem-01
- [6] Connolly. ML-KEM Post-Quantum Key Agreement for TLS 1.3. draft-ietf-tls-mlkem-07. https://datatracker.ietf.org/doc/html/draft-ietf-tls-mlkem-07
- [7] NIST CSRC slides, SPHINCS+ smaller parameter sets (Dang). Hash counts for the SLH-DSA `s` sets. Not a FIPS cycle count. https://csrc.nist.gov/csrc/media/presentations/2025/sphincs-smaller-parameter-sets/sphincs-dang_2.2.pdf
- [8] Saarinen. Accelerating SLH-DSA by Two Orders of Magnitude with a Single Hash Unit. IACR ePrint 2024/367. https://eprint.iacr.org/2024/367
- [9] Ducas, Kiltz, Lepoint, Lyubashevsky, Schwabe, Seiler, and Stehlé. CRYSTALS-Dilithium, round-3 specification, 8 February 2021. AVX2 verify cycles only. Byte sizes in the body of this outline follow FIPS 204, not this paper where they differ. https://pq-crystals.org/dilithium/data/dilithium-specification-round3-20210208.pdf
- [10] ETSI TR 104 239-3 V1.1.1. ML-DSA interface sizes quoting FIPS 204. https://www.etsi.org/deliver/etsi_tr/104200_104299/10423903/01.01.01_60/tr_10423903v010101p.pdf
- [11] RFC 9881. Algorithm identifiers for ML-DSA. Public-key sizes. https://www.rfc-editor.org/rfc/rfc9881.html
- [12] Pedersen. Non-interactive and information-theoretic secure verifiable secret sharing. CRYPTO 1991. https://doi.org/10.1007/3-540-46766-1_9
- [13] RFC 9496. Ristretto255 and Decaf448. https://www.rfc-editor.org/rfc/rfc9496
- [14] RFC 8032. Edwards-Curve Digital Signature Algorithm (EdDSA). https://www.rfc-editor.org/rfc/rfc8032
- [15] RFC 7748. Elliptic Curves for Security (X25519). https://www.rfc-editor.org/rfc/rfc7748
- [16] Shor. Algorithms for quantum computation: discrete logarithms and factoring. FOCS 1994. https://doi.org/10.1109/SFCS.1994.365700
- [17] Mosca. Cybersecurity in an era with quantum computers: will we be ready? IEEE Security and Privacy, 2018. https://doi.org/10.1109/MSP.2018.3761723
- [18] Bünz, Bootle, Boneh, Poelstra, Wuille, and Maxwell. Bulletproofs: short proofs for confidential transactions and more. IEEE S&P 2018. https://doi.org/10.1109/SP.2018.00020
- [19] AdmitV1: Shear Admittance over the Fluxset. https://doi.org/10.5281/zenodo.22738035
- [20] One Hash Equals One Transaction: Continuity-Prunable Settlement on a Chronoflux Ledger. https://doi.org/10.5281/zenodo.22037205

Author-date was considered and not used. The AdmitV1 preprint uses numbered citations. This outline does the same.
