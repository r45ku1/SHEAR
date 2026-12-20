# R154: one recursive proof per block

Research and design plan. A later job can implement it after combined-1120. This document does not change product code, pins, consensus bytes, Spendable, or wallet display. It does not perform R14. It does not implement R153, R156, R158, R147, or R70.

Public row: "Research: one recursive proof per block so blocks store spends without their proofs". Band 2. P1. Type Y. Live status on the row: TO DO.

Tip the inventory was read from: `defc0108e2537fd1755e92f7028df09b010fee18`. Remote name `forgejo` only. Branch of this plan: `grok/r154-plan`.

Goal. A block carries one succinct, setup-free proof that every spend in it is valid: FS-1 membership, the ADMITv3 rules, range proofs, and balance. Stored blocks and syncing nodes then need not keep or re-check each spend's own proof. The construction has no trusted setup and stays consistent with ADMITv3. Any consensus byte or pin change rides the single R14 pin and needs the owner's GO.

Related rows, read and not done. R153 is batch verification, type N, and is not in this tree. R156 folds many shares into one claim, waits on R153, and is not in this tree. R158 is a scan-only restore body without proofs under a v3 digest, and is not in this tree. R147 is a light-sync checkpoint, and is not in this tree. R70 is the plan on `grok/r70-plan` at `a3871e0d`, read only. R152 (share DAG) and R163 (canonical templates) are not design documents in this tree. One comment names R152 as settlement that is not code yet. The in-tree share check is `verifyShareBatch`.

## A. What a block proof must attest

The block body is accepted in `verifyBlockBody` (`node/src/chain.js`). The outer entry is `verifyBlock` in the same file. `verifyBlockConsensus` is the header and consensus wrapper. The per-spend cryptographic checks below are what the proof's statement covers. The state transitions in the last table stay outside the proof.

Today a flow spend is FS-1 or it is rejected. `verifyFlowAdmitV3` (`crypto/admit_v3.js`) accepts only when `flowNeedsDummy` (`crypto/dummy.js`) and `flowPresentsProof` (`crypto/admit_v3.js`) are both true, and only when `txPresentsFs1` (`crypto/fs1_spend.js`) is true. Any other proof byte is `admit_version`.

### Rules the statement covers

| Rule | File | Function | What the node checks |
| --- | --- | --- | --- |
| FS-1 membership over the curve tree | `crypto/admit_v3.js`, then `crypto/fs1_spend.js`, then `crypto/native_admit.js` | `verifyFlowAdmitFs1` calls `fs1VerifySpend`, which calls `fs1Verify` | The FS-1 blob opens the records under the anchor root and the body digest. The native verifier is the Selene/Helios spend. Failure reason `admit_membership`. |
| Which proof version is presented | `crypto/admit_v3.js`, `crypto/fs1_spend.js` | `verifyFlowAdmitV3`, `txAllFs1`, `proofIsFs1` | Every input record is FS-1. A mix, or a non-FS-1 blob, is `admit_version`. |
| Anchor | `crypto/admit_v3.js` | `checkAdmitAnchor`, and the root compare inside `verifyFlowAdmitFs1` | The anchor height is legal. The root in the blob matches the note set at that anchor (`fs1RootAt` in `crypto/fs1_spend.js` when the caller supplies `noteAtAnchor`). Failure reasons include `admit_anchor_root`. |
| Input binding | `crypto/note.js` | `flowInputsBound` | Each input is bound to the transaction. `verifyFlowAdmitFs1` refuses an unbound input before the native verify. |
| Link and spend tags, the check | `crypto/admit_v3.js`, `crypto/note.js`, `crypto/chronoflux.js` | `verifyFlowAdmitFs1`; parsers `canonicalSpendTag` and `txSpendTags`; `sealedVinLinkField` and `bSpendVinRejected` | Tags are unique inside the transaction. Each tag is absent from the parent view. A sealed link field is `vin_link`. Failure reason for a repeated or already-seen tag is `admit_link_tag`. |
| Parent tag view used by that check | `node/src/chain.js` | `parentSpendView` | `has` reads the parent spent-tag set. `add` records a tag for this block only and does not write the parent set. |
| Range proofs | `crypto/note.js` | `verifyRange` | Every money output's commitment has a range proof. The native admit crate is Bulletproofs+ on ristretto. Failure reason `range_proof`. |
| Balance, flow | `crypto/note.js` | `verifyFlowConservation` | Input commitments, output commitments, and the fee balance. Failure reason `commit_sum`. |
| Balance, typed | `crypto/spend.js` | `typedCommitSum` | Typed outputs sum to the typed inputs under the same commitment rules. |
| Balance, funded body | `crypto/spend.js` | `verifyFundedBody` | The body is funded against the parent tag set and the spendable callback. This is the last balance gate in `verifyBlockBody`. |
| Levy, per spend | `crypto/levy.js`, `crypto/spend.js` | `levyTaxed`, `levyNeed`, `postedFeeNanos` | `verifyBlockBody` compares the posted fee with `levyNeed`. Reasons `fee`, `levy`, and `max_levy`. |
| Levy, coinbase pays it | `node/src/chain.js` | `coinbaseLevyPays` | The coinbase accounts for the fees the body collected. |
| Vault funding | `crypto/admit_v3.js` | `verifyTypedAdmitFunding`, `vaultFs1Active` | Vault kinds use the FS-1 funding path once `vaultFs1Active` is true. Before that height a vault kind is refused. On success the body adds `noteFund.tags`. |
| Reserve and vault authorisation | `crypto/spend.js`, `crypto/reserve_vault.js`, `crypto/admit.js`, `crypto/clearing.js` | `reserveAuth`, `boundReserveWithdraw`, `verifySpendSig`, `rewardClaimRejected`, `withdrawRewardRejected`, `rollRewardRejected`, `stakeRewardRejected`, `lockNoteSpendRejected`, `receiptAdmitRejected`, `bindBSpend` | Owner signatures, withdraw bounds, reward claim and roll, lock-note spends, receipt admits, and the b-spend bind. |
| Admit-set root carried in the coinbase | `crypto/admit.js` | `rootWithNotes`, compared in `verifyBlockBody` with the coinbase `jroot` | After the spends, the FS-1 root of the parent set plus this block's new notes equals `jroot`. Failure reason `admit_membership`. |

`fs1VerifySpend` may return success from a cache keyed by the proof inputs and skip the native call. The statement is the relation `fs1Verify` checks, not the cache. A block proof that treated a cache hit as a witness would not be a proof.

The same cryptographic checks are also run on unconfirmed transactions in `crypto/mempool.js` (`verifyFlowAdmitV3`, `verifyRange`, `typedCommitSum`, `verifyTypedAdmitFunding`, `boundReserveWithdraw`, `postedFeeNanos`, `txSpendTags`). A block proof does not admit mempool transactions. Until a transaction is in a block, it still carries its own proofs.

### Rules that stay outside the proof

| Rule | File | Function | Why it stays outside |
| --- | --- | --- | --- |
| Spent-tag set update | `node/src/chain.js`, `crypto/admit.js`, `node/src/store.js` | `parentSpendView` (`add`), `absorbFluxBlock`, `applyBlockToFluxset`, `spentNoteKeys` | The proof can attest that each tag was absent from a parent root supplied as a public input. The node still inserts the tags. A reorg rebuilds the set from the tags stored in the blocks. Writing the set is a state transition, not a relation the proof can apply. |
| Header proof of work, link, and time | `node/src/chain.js` | `verifyBlockConsensus`, `headerPowReason`, `headerLinkReason`, `rootHeaderReason` | These bind the block to its parent and to the work. They are not spend relations. |
| Share batch and pot settlement | `crypto/share_batch.js`, and the pot gates inside `verifyBlockBody` | `verifyShareBatch` | Share validity is a cleartext check of the share DAG. R156 is a different row and waits on R153. This proof does not fold shares. |
| Public supply transition | `node/src/supply.js`, `node/src/chain.js`, `crypto/reserve_vault.js` | `supplyStep`, `parentSupplyState`, `trialReserveApply` | Subsidy, burial, and the Reserve trial are public ledger steps. They stay in the clear so a node can compute the next state. See section D. |
| Binding the proof to this block | `node/src/chain.js` | `verifyBlockBody`, once the later job adds the check | The node checks that the proof's public inputs equal this block's body digest, the coinbase `jroot`, and the fee sum. That equality is a byte compare. It is how a stolen proof fails on a different block. |

The absence check (`spentTags.has` inside `verifyFlowAdmitFs1`) is cheap next to `fs1Verify`. It can stay a node check forever, because every tag remains in the block body (section D). Putting absence inside the proof as well is optional and needs a parent tag-set commitment the header does not carry today. Adding that commitment is a consensus change and rides R14. The recommendation in section I is to leave absence as a node check.

Parsing stays a node check too. A wrong version byte, a truncated blob, or an over-size proof is rejected before any recursive verifier runs. The cryptographic relation is what the proof attests. The size cap is a denial-of-service control (section C).

## B. Candidate constructions

Setup-free only. No powers-of-tau, no structured reference string, no HyperKZG, no Mercury. The Microsoft Nova repository documents those two commitment schemes as universal-setup paths. They are out of this row.

The cycle already in ADMITv3 is Selene/Helios. The spend-generator digest and the IPA row counts are in `specs/100c.md` and `docs/fs1-generators.md`: 2,048 Selene rows and 1,024 Helios rows, from `Fcmp::ipa_rows(8, 7)`, enough for 8 inputs at tree depth 7. Range proofs are a different group: Bulletproofs+ on ristretto, in the native admit crate. A fold over Selene/Helios does not, by itself, verify a ristretto inner-product transcript. That gap is named on each curve candidate below.

No candidate below has been run on a Shear spend. Figures are from the cited paper or the cited repository. They are not measurements of this tree. Where a paper gives no per-spend time, this plan does not invent one. Prover time per spend and per block for this chain is unknown until the spend verifier is arithmetized and measured on a light host.

### Nova, with CycleFold for the cycle

Nova (Kothapalli, Setty, Tzialla, ePrint 2021/370, CRYPTO 2022) is an incrementally verifiable computation from a folding scheme for relaxed R1CS. It needs no trusted setup and no FFTs. It instantiates on any cycle of elliptic curves where the discrete log is hard. At each step the prover's work is dominated by two multiexponentiations of size about `|F|`. The paper measures about 1 µs per constraint for an IVC step when `|F|` is about 2^20, and about 24 µs per constraint when that step is compressed. The recursion overhead in that paper is a verifier circuit of about 10,000 R1CS constraints. Compressed proofs in that paper are about 8–9 KB. An uncompressed IVC proof is `O(|F|)` group elements, which is not a storage win. Logarithmic verification in that paper uses a pairing-friendly curve under SXDH. This plan does not take that pairing path.

The MIT implementation at `microsoft/Nova` reports a verifier circuit of about 10,000 multiplication gates. The cycles it ships are Pallas/Vesta, BN254/Grumpkin, and secp/secq. Selene/Helios is not one of them. Memory residency for a Shear-sized step is not stated in the paper or that README.

CycleFold (Setty, ePrint 2023/1192) is how a folding verifier sits on a cycle. The second curve represents one scalar multiplication, about 1,000–1,500 multiplication gates, instead of a full Nova verifier of about 10,000 gates on both curves. The paper does not give an end-to-end proof size or a per-spend time. It is a circuit-size technique, not a second proof system.

Per spend: one fold of the spend-verifier circuit, plus the CycleFold overhead, plus two MSMs of that size. Per block: that cost times the number of spends, then one compression if the block is to carry a short proof. Verifier time: linear in `|F|` for the uncompressed running instance; the paper's short verifier is the pairing instantiation this plan excludes, so a setup-free short verifier on Selene/Helios is not a published number. Who produces the proof: any node that holds the public spend proofs and the public inputs. The fold checks the verifier. It does not need note openings.

Licence of the cited implementation: MIT. The paper is ePrint 2021/370. Maturity: a real Rust codebase on three other cycles, research-grade, not a Selene/Helios port, and not wired to Bulletproofs+ on ristretto.

### HyperNova, with the same CycleFold

HyperNova (Kothapalli, Setty, ePrint 2023/573, CRYPTO 2024) folds customizable constraint systems, which cover R1CS, Plonkish, and AIR. The prover's cryptographic cost for a fold is one multi-scalar multiplication of size equal to the number of variables. The scheme folds many instances at once. The multi-folding verifier, in that paper, does a logarithmic number of field operations and one group scalar multiplication. Zero knowledge is obtained by blinding the folded instance, without a separate zero-knowledge SNARK. CycleFold is the cycle technique in the same paper. The paper does not publish a proof length in bytes, a per-spend millisecond, or a memory figure for a circuit the size of `fs1Verify`. This plan does not invent those numbers.

Per spend, if each spend is one instance in a multi-fold: one share of a single block fold, not a full Nova step of two MSMs. Per block: one multi-fold of every spend instance, then whatever compression is still required to make the running instance short. The multi-folding verifier in the paper is cheap relative to the MSM. A compressed proof that is both short and setup-free on Selene/Helios is the same open measurement as for Nova. Who produces it: any node that holds the public proofs. Licence: the paper is the source used here. No Selene/Helios implementation was identified. Maturity: a published construction, not a shipped prover for this cycle.

This is the best match for a block, because a block is many spends of one shape and HyperNova folds many instances. It is still a curve proof. Section F says what happens when the curve breaks.

### Halo-style accumulation of the inner-product arguments

Halo (Bowe, Grigg, Hopwood, ePrint 2019/1021, CC BY) is recursive proof composition with no trusted setup, on a cycle of ordinary curves. The paper's fully recursive proofs are 3.5 KiB. Proof size and verification time do not grow with recursion depth. The verifier's work is linear in the circuit size. The paper contrasts that with Fractal proofs of over 120 KiB at the 128-bit level. The technique amortizes the inner-product argument: the linear multiexponentiation is deferred, and each proof attests that the previous amortization was checked.

Halo 2 is the later system. The Halo 2 book describes the same accumulation for an IPA polynomial commitment, with no trusted setup. The `zcash/halo2` code is MIT. It is not a Selene/Helios port, and it is a different arithmetization from the vendored FS-1 prover.

FS-1 is already an IPA on Selene/Helios. A Halo-style accumulator can fold FS-1 verification transcripts on that cycle. Range proofs are IPAs on ristretto, a third group. They accumulate on ristretto, or they stay as native `verifyRange` checks. They do not fall out of a Selene/Helios accumulator for free.

Per spend: one accumulation step, linear in that spend's IPA. Per block: one accumulator. The final decision is one linear multiexponentiation for the batch, not one per spend. Verifier time for the deferred check is linear in the circuit, so it is not automatically cheaper than calling `fs1Verify` on each spend. Proof size in the Halo paper is 3.5 KiB for the fully recursive proof, independent of depth. Memory is not given as a resident-set figure in that paper. Who produces it: any node that holds the public transcripts. Maturity: Halo is a published, implemented construction; Halo 2 is production code on other curves. Neither is this cycle. Licence: CC BY for the 2019 paper, MIT for the Halo 2 code.

### Bulletproofs and Bulletproofs+ aggregation

Bulletproofs (Bünz, Bootle, Boneh, Poelstra, Wuille, Maxwell, ePrint 2017/1066) are logarithmic range and circuit proofs with no trusted setup. One range proof is `2 log2(n) + 9` group and field elements. Aggregating `m` range proofs adds `O(log m)` elements. Proving and verifying are linear in `n`. The paper's concrete batch note is that the marginal time to verify an aggregation of 16 range proofs is about the time to verify 16 ECDSA signatures. An MPC lets several parties build one aggregate without showing each other their openings. That MPC is interactive and happens before the block.

Bulletproofs+ (Chung, Han, Ju, Kim, Seo, ePrint 2020/735) is the shorter trustless range proof. A 64-bit range proof in that paper is 576 bytes at a 128-bit security parameter, 85.7% of the Bulletproofs length. The weighted inner-product argument communicates `2 log2(n) + 5` elements. Proving and verifying stay linear and are comparable to Bulletproofs. This is the family the native admit crate already uses for `verifyRange`.

Per spend: linear in the bit width, on ristretto. Per block: one aggregate whose size grows by a logarithm of the output count. Verifier time: linear in the bits, with the paper's batch saving. Memory: not separately reported. Who produces it: a party who holds the openings, or the spenders jointly through the MPC. An arbitrary node that sees only the finished per-output proofs cannot re-aggregate them. That is the wrong producer for this row. The aggregate also does not prove FS-1 membership, link tags, levy, or Reserve authorisation.

Maturity: the range-proof half is already in the tree. The aggregate-across-spenders half is not, and would not let a block drop FS-1 blobs. Licence: the papers are the sources. This candidate is recorded so the later job does not mistake a range aggregate for a block proof. It is not the recommendation.

### Hash-based STARK

ethSTARK (Ben-Sasson, ePrint 2021/582, CC BY) is a transparent STARK. Soundness is hash-based, not a discrete log. The document states that the released code meets the grant targets: a proof of 100,000 Rescue-hash invocations (3.2 MB of data) at most 200 kB at 80-bit security; a prover at 100 hashes per second on a quad-core CPU with 16 GB of RAM; a verifier at 10 ms on one core with 4 GB of RAM. Section 4 of that document: prover time scales with the number of hashes; verification time and proof size scale poly-logarithmically. At about 98,304 hashes and 80-bit security, doubling the blowup factor raises proving time by about 50% and lowers proof size and verification time by about 25%. Those figures are that document's hash benchmark. They are not a Shear spend. The `starkware-libs/ethSTARK` code is Apache-2.0.

A block proof in this family is a STARK that the spend verifier accepted: FS-1, range, balance, levy, and the authorisation checks, on the public inputs. Per spend: a share of the trace of that verifier. Per block: one STARK of the whole body. Verifier time: poly-logarithmic in the trace, in the ethSTARK model, with the 10 ms figure applying to the hash benchmark and not to this circuit. Proof size: poly-logarithmic, with the 200 kB figure applying to 100,000 Rescue hashes and not to `fs1Verify`. Memory: the grant machine is 16 GB for the prover and 4 GB for the verifier of that benchmark. Who produces it: any node that holds the public proofs. Maturity: production STARK code exists for other statements. No arithmetization of this spend verifier exists. Licence: CC BY for the document, Apache-2.0 for that repository.

This is the candidate that bears on R70. A STARK does not depend on Selene, Helios, or ristretto for its own soundness. It does not repair a broken curve statement. If the statement is "the curve verifier accepted" and the curve is broken, a forged curve proof still makes the STARK true. Section F states the statement that would survive.

### What is not known, on purpose

| Quantity | Status |
| --- | --- |
| Constraints to arithmetize `fs1Verify` plus `verifyRange` plus the authorisation checks | Not measured. The 10,000-constraint Nova overhead is only the folding verifier, not the spend circuit. |
| Prover time per Shear spend, and per block | Not measured. Paper microseconds-per-constraint do not transfer until the constraint count exists. |
| Resident memory of that prover | Not measured. The ethSTARK 16 GB figure is the hash-benchmark grant machine. |
| Byte size of today's FS-1 blob times spends per block, against an 8 KB or 200 KB block proof | Not measured. The storage win is the point of the row and is not a number yet. |

## C. Who proves, and when

The producer is the node that already holds every spend proof in the template. It does not need openings, so it does not need the spender to reveal a note. The recommended moment is before header hashing: the pool, or a solo node's template builder, attaches the proof, then hashers search. Section I records the owner choice.

Block time. The proof is not inside the hash loop. The interval grows only by the time the template builder waits before it serves the job. If that wait is longer than the pool is willing to hold a template, the pool would ship a template without a proof and the block would fall back to per-spend checks. That fallback has to stay valid until the prover is known to finish inside the template budget. No budget is claimed here, because no Shear prover time exists.

Miners and the bundled miner. Hashers receive a header job. They do not run the prover. The bundled miner is a hasher of that kind when it is pointed at a pool template. A solo bundled miner is the template builder and would prove before it hashes. The miner sources are not edited by the later job as a display or hash-loop change. The proof is attached by the node that builds the block.

Share DAG (R152) and canonical templates (R163). Neither row is a document in this tree. `verifyShareBatch` stays a cleartext check and stays outside this proof. Shares commit to the transaction body whose digest is the proof's public input. The proof bytes themselves are not part of the share preimage, or every share would break when the proof was attached, and every hasher would depend on the prover. R163, when it exists, is the template layout that carries the proof beside the header job. This plan does not define those bytes. Defining them is a consensus change and rides R14.

Propagation. After the proof verifies and the burial rule in section D allows it, a stored block can omit per-spend FS-1 blobs and range proofs, so a later fetch is smaller. The first announcement still carries the block proof. A succinct proof is the object that has to be smaller than the blobs it replaces. An uncompressed Nova running instance is `O(|F|)` and can be larger than the blobs. The size cap in the next paragraph rejects that object.

Denial of service. The cost to build a proof that verifies is a full prove. The cost to reject must be smaller than today's per-spend `fs1Verify`, or the block proof is a new way to make verifiers do the same work. A succinct verifier (the STARK poly-log verifier, once the statement is the real one) has that shape. A linear verifier (uncompressed Nova, or the Halo final multiexponentiation) does not, until a measurement shows it is cheaper than the native checks. A block over the size cap is rejected on length, before the verifier runs. A proof whose public inputs do not match the body digest is rejected on a compare. Only then does the node run the succinct check. Native per-spend checks remain the accept path until that succinct check is measured cheaper than they are. An attacker who can make a cheap invalid proof that forces a linear check has not been given a new surface if the linear check is never the first step.

## D. Storage and sync

What a node can drop, once a block proof verifies and the burial depth in section I has passed:

- The FS-1 blobs and the FS-1 input records, after the statement includes `fs1Verify`.
- The range proofs, after the statement includes `verifyRange`. Dropping them while they are still checked only by `verifyRange` would make the block un-verifiable.

What a node keeps:

- Link tags and spend tags, so `parentSpendView` and `spentNoteKeys` can be rebuilt by replaying bodies.
- Output commitments, encrypted note payloads, and the coinbase outputs, so a wallet can scan and so `rootWithNotes` still matches `jroot`.
- Fees, the levy split, and the public coinbase amounts, so `supplyStep` and `coinbaseLevyPays` still run on cleartext.
- The Reserve and vault public authorisation bytes that `reserveAuth` and the reward gates read, until those checks are inside the statement. After they are inside, the signatures can be dropped only if the public inputs still bind the message that was signed. The owner decision is section I.
- The block proof, and the public inputs that bind it to the body digest and to `jroot`.

How a new node syncs. It fetches headers, bodies, and block proofs. It checks proof of work and header link in `verifyBlockConsensus`. It checks each block proof against that block's public inputs. It applies tags, runs `supplyStep`, and applies `trialReserveApply`. It does not call `fs1Verify` or `verifyRange` on spends whose proofs were pruned, and only for blocks whose block proof verified. Blocks that still carry per-spend proofs and no block proof verify exactly as they do today. A node that joins mid-history uses an R147 checkpoint once that row exists: the checkpoint carries the header, the spent-tag set (or a commitment the node will check against later tags), the admit root, the supply state, and a proof that the buried prefix satisfied the block proofs. R147 is not in this tree and is not designed here. Without that checkpoint, a new node replays every block proof from genesis. That replay is the sync. It is not a skip of proof of work.

R158. A scan-only restore body is the outputs, the tags, and the v3 digest, without per-spend proofs. R154 is what makes that body a historical block a node will accept, under the block proof. The v3 digest has to cover the note bodies, the tags, and the block proof. If it covers the pruned proof bytes, a pruned node and a full node will disagree. R158 is not in this tree. This plan does not write that digest.

What a wallet still scans. Output commitments and the encrypted payloads, with its view keys. It does not need the spend proof of someone else's input to find its own notes. Spendable and display are unchanged. Wallet key handling is unchanged.

Public supply audit (R69). R69 is not a document in this tree. The public transition is `supplyStep`, called from `verifyBlockBody`, on the coinbase amounts, fees, and levy. Those amounts stay in the body in the clear. The block proof attests the confidential conservation (`verifyFlowConservation`, `typedCommitSum`). It does not replace `supplyStep`, and it does not hide the subsidy. Anyone who has the bodies can re-run `supplyStep` and `coinbaseLevyPays` without the spend proofs. A design that dropped the public amounts and left only a proof would make supply unverifiable. That design is rejected. Supply stays publicly verifiable.

## E. Privacy

Compared with today, the spend graph of link tags stays public, because the tags stay in the body. R71's own document says the relay does not hide amounts, notes, or the transaction graph. Amounts stay hidden by the Pedersen commitments and the range proofs, and the block proof is a proof that those checks passed. A zero-knowledge fold (HyperNova's blinding, or a zero-knowledge STARK) does not open the commitments. A fold that put openings in the public inputs would. The public inputs are the body digest, `jroot`, the fee sum, and, when R70's hook is live, the coinbase accumulator root. They are not note values and not a prover identity.

Which node proved. The proof carries no prover name, no network endpoint, and no prove-duration field. The pool already publishes the template. A proof any node can rebuild does not add a new signature of who built it. A field that named the producer would be a new leak and is rejected.

Timing, against R71. R71 is non-consensus (type N). A transaction is stemmed, then fluffed. The design hides which peer first handed the transaction to a node, from an adversary who does not watch every link. It does not change block validity. Building a block proof is template work before the header job is served. It does not change the stem, the fluff, or the public hold, and it does not put a new timer on the wire. R71's own limit is that timing finer than one admit check is not hidden. This proof does not try to tighten that. Variable prove time is visible to the operator of the proving machine. It is not a relay message.

A block proof that was not zero-knowledge would risk revealing the witness the native proofs already hide (openings, intermediate IPA messages if those were passed in the clear). The recommendation is a zero-knowledge statement. Halo's recursive composition and Nova's compressed zero-knowledge layer are the published ways. The uncompressed running instance of a folding scheme is not, by itself, the zero-knowledge object the paper compresses. The object in the block is the zero-knowledge one.

## F. Post-quantum interaction with R70

The R70 plan at `a3871e0d` was read and is not redone. Its threat model is a discrete-log break on Selene, Helios, ristretto, and Ed25519, quantum or classical. SHA-256 is assumed to hold. The three hooks it recommends, none of them live on this tip, are: a SHA-256 Merkle mountain range over the ordered FS-1 leaves, peaks and count in the coinbase, header unchanged; a versioned hash-derived blind beside Pedersen; a dormant SLH-DSA-SHA2-128s commitment to the 32-byte public key beside the live Ed25519 lock owner, signature not carried and not verified. The tip's `crypto/pq_hooks.js` is a hash sidecar. That plan says the sidecar is not R70 done. This plan agrees and does not edit that file.

Nova, CycleFold, HyperNova, Halo, and Bulletproofs+ assume the discrete log on the curve they use. They fall in the same break as ADMITv3. They do not survive it. They would be migrated in the same R14 move that migrates the spend statement, not patched afterwards.

A STARK survives as a proof system, because its soundness is the hash. It does not survive as a wrapper around a broken curve verifier. After the break, " `fs1Verify` accepted" is true of forgeries. The statement that still means membership is the R70 accumulator: the coinbase Merkle mountain range over the ordered leaves. A later block proof, under its own GO, proves the hash statement and the hash-derived opening, which is the recovery direction that R70 already separates from a live post-quantum spend. Pedersen stays until that separate decision (R70's D5). R154 does not verify an SLH-DSA signature and does not replace `reserveAuth`.

Fit with the hooks. The block proof's public inputs include the coinbase accumulator root once that root is in the coinbase. Until R14, the root is not consensus, and the block proof does not require it. One pin covers the R70 coinbase field and the R154 proof field. Two pins would split the books twice. This plan does not perform the pin.

## G. Feasibility verdict

Build later. The row stays in band 2. The work is before public testnet, and it is after combined-1120.

Reasons. The storage goal is real, the Selene/Helios cycle is already the admit cycle, and setup-free folding and a setup-free STARK both exist in public sources. That is why the row is not dropped. The prover does not exist on this cycle, the spend circuit has no constraint count, and the files that accept spends are inside combined-1120. Shipping a proof field before a light-host measurement would pin a statement the builder cannot yet prove inside a template budget. That is why it is not "build now".

The owner's roadmap rule is that every consensus change lands before public testnet. Dropping per-spend proofs, and adding a block-proof field, are consensus changes. They ride R14. They do not move to a band after public testnet. "Later" means after combined-1120, still band 2, still before that pin is sealed. R153 can measure batch verification of the proofs the chain already stores. It is type N and does not replace this row. If the light-host measurement shows the prover cannot finish, the owner hears that before any byte is pinned, and the row is still band 2 until the owner moves it.

## H. Work breakdown for the implementer

Start only after combined-1120 has landed. Re-read the do-not-edit list at that tip before any edit. This plan's branch is not the code branch.

Do not edit, and do not collide with, while that work is in flight: `wallet/lib/shear_ledger.dart`, `shear_note.dart`, `shear_admit.dart`, `shear_ristretto.dart`, `shear_sodium.dart`, `shear_tip_tick.dart`, `main.dart`, `shear_lock.dart`, `shear_session.dart`, `shear_follow_wire.dart`; `wallet/bin/e2e_wallet.dart`; `node/src/rpc.js`, `node/src/store.js`, `crypto/mempool.js`, `crypto/admit_v3.js`, `crypto/fs1_spend.js`, `crypto/note.js`, `node/src/p2p.js`; `node/tests/e2e/net.js`, `tip_gap.js`, and the v12 end-to-end and tip-gap driver tests; wallet tests named `follow_*`, `tip_*`, `note_open_*`, and the other combined-1120 test files; the bundled miner sources; `site/whitepaper/**`. Spendable and display stay out.

### Files

First code, a new module, after the do-not-edit list is clear:

- `crypto/block_proof.js`. Public inputs, the size cap, and the byte-compare that binds a proof to a body digest and a `jroot`. No prover yet.
- A new test file beside it, not one of the combined-1120 test names. Red first.

Integration, only when `node/src/chain.js` is free to edit:

- `verifyBlockBody` gains a call. If the block carries a proof, check the public inputs, then the proof. If it does not, keep today's per-spend checks. A block that omits per-spend proofs and omits the block proof fails.
- Do not edit `crypto/admit_v3.js`, `crypto/fs1_spend.js`, or `crypto/note.js` to "skip" a check. The new module calls the existing verify functions, or a later native verifier, from the outside.

Prover, only after the red tests of the binding are green, and only as new native code beside the vendored admit crate, not as an edit of the FS-1 verifier's consensus behaviour:

- A measurement program that counts constraints, resident memory, and wall time for one spend and for a small block. It is not a product test in the node suite.
- The fold itself, on Selene/Helios, statement equal to the checks in section A.

Pin, only on an owner card:

- The fingerprint and the block bytes. That card is R14. It is not this breakdown's first step.

### Steps

1. Branch from the then-current v12 tip after combined-1120. Do not branch from this plan commit.
2. Red test: a body that drops its FS-1 blob and its range proofs, and has no block proof, is rejected by `verifyBlockBody` with the same reasons as today (`admit_membership`, `range_proof`). This is red against a stub that accepts the stripped body.
3. Make the stub reject. Today's full-proof bodies still pass, because the new check is idle when the old proofs are present.
4. Red test: a proof whose public inputs do not match the body digest or `jroot` is rejected on the compare, and the native verifiers are not required for that reject.
5. Implement the compare and the size cap in `crypto/block_proof.js`.
6. On a light host, one light-lock run, measure one existing FS-1 verify if a later job wants a baseline. Then measure the new prover only when it exists. If the prover's memory does not fit a light host, stop. A heavy slot needs an owner card. Do not take one by default.
7. Stop before any consensus byte. Open the R14 card for the field, the cap, and the rule that pruned proofs are legal only after the proof verifies and the burial depth has passed.

### Test plan

Red first. The stripped body without a block proof must fail for the existing reason, not for a new skip. Do not loosen `verifyFlowAdmitFs1` or `verifyRange` to make a pruned block pass. Do not add a bypass flag.

Light hosts only. One run at a time under the light lock. No heavy slot unless step 6 has already shown the prover does not fit, and an owner card names the slot. Do not schedule any of these runs on a coordination host or on a laptop. Do not write a host temporary directory. Do not start the bundled miner, a pool, or an end-to-end net test. The end-to-end files in the do-not-edit list stay untouched.

The tests cover: old blocks still verify; a mismatched public input fails the compare; an over-size proof fails the cap; a tag already in the parent view still fails `admit_link_tag` even when a block proof is present; `supplyStep` still sees the coinbase amounts; a proof does not have a prover-identity field. They do not cover a live pin, a book hash, or a wallet screen.

### Host needs

A light host with the existing Node tree and, for the prover measurement only, a native toolchain. The light lock. No pool heavy slot in the default plan. The desktop named above is not a test host.

### Effort

Honest, and wide because the circuit size is unknown. One engineer who already knows the native admit crate: about a quarter to land the public-input binding, the size cap, and the red tests, with no prover. One to two further quarters to fold a single spend on Selene/Helios and measure it on a light host, if the ristretto range check stays a native check beside the fold. Putting `verifyRange` inside the Selene circuit is non-native arithmetic and is extra; it is not included in that quarter count. A full-block multi-fold, zero-knowledge compression, prune, and the R14 card are further work after the single-spend measurement, and this plan does not pretend they are the same quarter. If the single-spend fold does not fit a light host, the estimate stops and returns to the owner.

## I. Open owner decisions

Each item is open. The recommendation is not a pin and not a GO.

### D1. Construction

Options:

- Nova plus CycleFold, one fold per spend, setup-free compression only.
- HyperNova plus CycleFold, one multi-fold per block, setup-free compression only.
- Halo-style IPA accumulation of the FS-1 transcripts, range proofs accumulated on ristretto or left native.
- Bulletproofs+ aggregation of range proofs only.
- An ethSTARK-style hash proof of the verifier.

Recommendation: HyperNova plus CycleFold on Selene/Helios, as the target. A block is many instances of one spend relation, which is the multi-fold case, and the cycle is the one ADMITv3 already uses. No powers-of-tau and no pairing compression. Halo-style accumulation is the fallback if the foreign-field range circuit dominates the step, because it folds transcripts a node already has. The STARK is the successor statement in section F, specified now as a public input (the R70 coinbase root) and not built first. Bulletproofs+ aggregation does not prove FS-1 and is not the block proof. Nova alone is the same cryptography as HyperNova with a worse fit to a variable number of spends.

### D2. Who proves

Options:

- Each hasher, inside the hash loop.
- The pool, or the solo template builder, before the header job is served. Any node can re-prove from the public proofs.
- The spender, who would send openings to the builder.

Recommendation: the second. Hashers do not prove. Openings do not leave the spender. The bundled miner proves only when it is itself the solo template builder, and it does that before it hashes.

### D3. What may be pruned

Options:

- Prune nothing. The block proof is extra data.
- After the proof verifies and a burial depth has passed, drop FS-1 blobs and range proofs. Keep tags, outputs, fees, levy, coinbase amounts, and the block proof.
- Also drop tags and public amounts.

Recommendation: the second. The first does not meet the row. The third breaks the spent-tag replay and the public supply audit. Range proofs are pruned only after they are inside the statement. Until then they stay.

### D4. Band

Options:

- Stay in band 2, implement after combined-1120, pin before public testnet on the R14 card.
- Move the row to a band after public testnet.
- Drop the row and rely on R153.

Recommendation: stay in band 2. The consensus change has to land before public testnet, so it does not move to a later band. R153 is a verify-speed row and leaves the proofs in the block. It does not meet the storage goal.

### D5. When native checks may be skipped

Options:

- The block proof replaces `fs1Verify` and `verifyRange` as soon as the field exists.
- Native checks remain mandatory until a light-host measurement shows the succinct verifier is cheaper than they are. Only then may a buried block omit the per-spend proofs.
- Never skip. The proof is advisory.

Recommendation: the second. The first opens a denial-of-service window and a soundness window on an unmeasured circuit. The third does not meet the row.

### D6. Burial depth before a prune

Options:

- Prune as soon as the proof verifies.
- Prune after a depth the owner sets on the R14 card.
- Do not prune on this row. Prune only at an R147 checkpoint.

Recommendation: the second. Immediate prune makes a short reorg serve blocks whose proofs were already deleted. The integer is the owner's. This plan does not pick it. R147 can later skip the prefix. It is not required for the first prune rule.

### D7. Range proofs inside the fold, or beside it

Options:

- Arithmetize Bulletproofs+ inside the Selene/Helios circuit from the first prototype.
- Check `verifyRange` natively beside the fold until a measurement of the non-native cost exists. The block may not drop range proofs in that phase.
- Leave range proofs out of R154 permanently.

Recommendation: the second for the prototype, and the first as the end state if the measurement fits a light host. The third leaves a proof the row says the block may drop.

## Sources

1. Kothapalli, Setty, Tzialla. "Nova: Recursive Zero-Knowledge Arguments from Folding Schemes." ePrint 2021/370. https://eprint.iacr.org/2021/370
2. Setty. "CycleFold: Folding-scheme-based recursive arguments over a cycle of elliptic curves." ePrint 2023/1192. https://eprint.iacr.org/2023/1192
3. Kothapalli, Setty. "HyperNova: Recursive arguments for customizable constraint systems." ePrint 2023/573. https://eprint.iacr.org/2023/573
4. Bowe, Grigg, Hopwood. "Recursive Proof Composition without a Trusted Setup." ePrint 2019/1021. https://eprint.iacr.org/2019/1021
5. Bünz, Bootle, Boneh, Poelstra, Wuille, Maxwell. "Bulletproofs: Short Proofs for Confidential Transactions and More." ePrint 2017/1066. https://eprint.iacr.org/2017/1066
6. Chung, Han, Ju, Kim, Seo. "Bulletproofs+: Shorter Proofs for Privacy-Enhanced Distributed Ledger." ePrint 2020/735. https://eprint.iacr.org/2020/735
7. Ben-Sasson. "ethSTARK Documentation." ePrint 2021/582. https://eprint.iacr.org/2021/582
8. microsoft/Nova, MIT licence, README (cycles and the 10,000-gate verifier circuit; HyperKZG and Mercury marked as universal setup and excluded here). https://github.com/microsoft/Nova
9. zcash/halo2, MIT licence, and the Halo 2 book on IPA accumulation. https://github.com/zcash/halo2 and https://zcash.github.io/halo2/background/recursion.html
10. starkware-libs/ethSTARK, Apache-2.0. https://github.com/starkware-libs/ethSTARK
11. The R70 plan on `grok/r70-plan` at `a3871e0d`, read only. Not a product change.

Prepared as a research plan for a later implementation job. Personal credit, if any is required: the author.
