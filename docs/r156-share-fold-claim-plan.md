# R156 fold many shares into one claim

Research plan for the public row "Research: fold many shares into one claim". Band 2. Type Y. Live status TO DO. The build waits on R153. Base is `feat/shear-testnet-v12` at `defc0108`. This document does not change product code, pins, or consensus bytes. The fold itself is consensus. It rides the single R14 pin and needs the owner's GO, and it has to land before public testnet under the band rule. Implementation waits until combined-1120 has landed, and until R153's batch verifier has landed after that.

Related plans, read and not merged. R153 is the batch-verify plan committed on this branch before this document. R154 is the recursive block-proof plan on `grok/r154-plan` at `78732892`. Its D1 ruling, confirmed as C-511, is the construction this row uses. R163 is the canonical share-template plan on `grok/r163-plan` at `2c47b97f`. R152 is the share DAG. R135 is the private-claim rule. R71 is `docs/R71-DANDELION.md`.

## A. Today's share and claim path

There is no separate claim transaction at `defc0108`. A miner's shares are recorded in a share batch, credited by `crypto/share_batch.js`, and paid by the coinbase of a later block. The whitepaper describes a private claim that cannot be linked to the shares, to the block, to other claims, or to the miner. The bytes do not do that. `site/tests/test_dins_model.js` line 38 says no DINS settlement code exists yet for rows R135 and R152. That sentence is stale. `crypto/share_dag.js` and `crypto/share_batch.js` exist. What does not exist is a claim that folds the shares and hides them.

### Record

`crypto/share_dag.js` is DINS variant B with `DINS_ENABLED` true (line 7). `addShare` (line 44) stores one row per `noteCommit` and drops a second nonce for the same commit. It is the relay membership set, not the credit ledger. `sealShareDag` (line 14) seals the blue set. `soleMint` (line 71) keeps hash nanos on the seal leaves only. The pull-book hash leg must be zero when the leaves are paid, or the same work is paid twice.

Share-DAG relay timers are not payment relay. `SHARE_STEM_MAX_HOPS` is 3 (line 10). `SHARE_FLUFF_MIN_MS` is 1000 and `SHARE_FLUFF_MAX_MS` is 3000 (lines 11–12). R71's payment stem is a different clock, in `docs/R71-DANDELION.md`.

The wire record in `specs/share-v5.md` is `note_commit`, a little-endian nonce, a credited-bits byte, and an optional view tag. `note_commit` is SHA-256 of the domain `shear-note-commit-v1` and the hasher's 20-byte dest. It binds that one-time receive note. It is not a pool login.

### Credit

`unitsForShare` (`crypto/share_batch.js` line 48) is `2^bits`, with `SHARE_FLOOR_BITS` 8 (`crypto/asert.js` line 166). Bits at or above 53 are capped in that function so the unit stays an exact integer. `MAX_SHARES_PER_BLOCK` is 65536 (`crypto/asert.js` line 173). `MAX_HASH_UNITS_PER_BLOCK` is `2^28` (`crypto/asert.js` line 180).

`selectBlockShares` (`crypto/share_batch.js` line 401) seats shares under the count cap. `retainedUnitsByCommit` (line 425) is the credited units per `noteCommit`. `collateShareUnits` (line 471) sums those units by dest. `aLeavesFromShares` (line 488) emits one leaf per `noteCommit`, sorted by the commit hex. `splitDeferWindow` (line 774) puts prior-header rows in the seal first and parent-header rows in what remains. Fresh overflow stays carry. Expiring overflow is not a second unpaid file.

`verifyShareBatch` (`crypto/share_batch.js` line 1239) is the accept check. It sorts, rejects a batch over the share cap, and for each share recomputes ShearHash-v3 and `destBoundShareHash` (lines 1213–1215) and compares the target. A miss is `share_pow`. The check is one hash and one compare per share, plus dest, slot, and nonce binding. It is not an FS-1 proof and it is not a range proof.

`verifyBlockBody` calls it at `node/src/chain.js` line 2908 when the block carries a batch, with the parent header. An own-install load may set `trustShareWork` and skip only that hash. Solo templates omit the batch. The R163 plan records the empty fallback in `node/src/store.js` `template` (the omitted batch becomes an empty list). A solo block has no share rows to fold.

### Claim, coinbase, and pool fee

`coinbaseTx` (`node/src/chain.js` line 945) builds the paying outputs from the share batch. Those outputs are the claim. There is no second transaction.

`potRoundShares` (`pool/src/pool.js` line 582) turns lag-1 shares into pot rows. `splitPot` (line 368) takes the pool fee as `floor(pot * POOL_FEE_BPS / 10000)` (line 371) and splits the remainder, plus carry, across hasher dests. `POOL_FEE_BPS` is 100 and `POOL_FEE_MAX_BPS` is 200 (`crypto/asert.js` lines 162–164). The fee is one percent of the pot, and the code refuses a fee above the max. Parent carry is not charged a second time. The same fee expression is the one R163 D6 keeps: one coinbase output, dest committed in the parent, at `POOL_FEE_BPS` and at or under `POOL_FEE_MAX_BPS`.

The levy is a different number. `splitLevy` pays the finder `FEE_SPLIT_FINDER_BPS` of the transaction levy, which is 10000, and the reserve 0 (`crypto/asert.js` lines 421–422). The whole levy is the finder's today. It is not the pool fee.

`SPENDABLE_CONFIRMATIONS` is 9 (`crypto/asert.js` line 429). Coinbase notes are not spendable before that depth. The whitepaper's nine confirmations and this constant are the same wait. A folded claim does not get to shorten it.

### What one claim costs on chain

One claim is one coinbase, plus the share batch the block carries. The batch holds at most 65536 shares. Each share costs one ShearHash-v3, one binding hash, and a target compare inside `verifyShareBatch`. The coinbase adds one leaf per credited `noteCommit`. There is no claim fee and no second proof. Byte length of the proof a fold would add is unknown. Byte length of today's batch grows with the share count. This plan does not state a per-share byte measurement, because it did not serialise a batch.

The hot path of R153 is not this cost. R153 batches FS-1 multiexponentiations and packed range equations. A share check is a hash. Folding shares does not make spend-proof verify faster. The reason to fold is the published list: every nonce and every `note_commit` sits in the block, and the whitepaper's private claim does not.

## B. Constructions

Setup-free only. The construction has to match ADMITv3's curves and the R154 D1 ruling. That ruling is HyperNova plus CycleFold on Selene and Helios, with Halo-style inner-product accumulation as the fallback if the foreign-field circuit dominates. No powers of tau and no pairing setup. Two constructions follow. A third, aggregated Bulletproofs, does not check a share hash and is not a candidate.

### HyperNova plus CycleFold

HyperNova (Kothapalli and Setty, ePrint 2023/573, CC BY, CRYPTO 2024) folds steps written in a customisable constraint system. The abstract's prover cost for a fold is one multi-scalar multiplication of size equal to the number of variables in that step. The scheme folds many instances at once. Zero knowledge is NovaBlindFold, a blinding of the folded instance, without a separate zero-knowledge SNARK. CycleFold is the cycle technique in the same paper. The abstract does not give a proof length in bytes, a millisecond, or a memory figure.

CycleFold (Kothapalli and Setty, ePrint 2023/1192, CC BY) uses the second curve to represent one scalar multiplication, about 1,000 to 1,500 multiplication gates. The abstract contrasts that with about 10,000 Nova verifier gates on both curves of the older approach. It names one scalar multiplication in the HyperNova verifier as the work the second curve has to carry. That is a gate count for the cycle circuit, not a Shear timing.

On this row the step is one share: ShearHash-v3 of the header named by the template, `destBoundShareHash` with the `note_commit`, the target compare at the credited bits, the unit `2^bits`, and the block caps. N shares are N steps, or one multi-fold of N instances. The abstract allows both. Prover cryptographic work therefore grows with N, one multi-scalar multiplication per step or per multi-fold, of size equal to the share-step circuit. The circuit size of a ShearHash-v3 step is unknown. It is not the FS-1 circuit, and it is not small merely because today's verifier is a hash: the prover pays for the circuit, the verifier of the fold pays for the proof. Verifier time versus N is unknown. CycleFold's claim is that the second-curve circuit stays the tiny scalar-multiplication circuit as N grows, rather than a circuit that contains the share check. Proof size versus N is unknown. Memory is unknown.

Who proves. The pool template builder, or the solo template builder, before the header job is served. Hashers never prove. That is R154 D2, and it is the right split here for the same reason: a hasher does not hold every share, and a proof in the hash loop would change mining. The witness is the share list the builder already accepted. It is not a note opening. Openings stay with the spender. A share fold must not ask for them.

Maturity. HyperNova is a CRYPTO 2024 result. CycleFold is a 2023 preprint whose technique the HyperNova paper incorporates. Neither is implemented on Selene and Helios in this tree. Porting is the long pole. The share step is a hash circuit, which this repository does not have.

Licence. Both papers are CC BY. This plan adopts no new code. A later port's licence is whatever code the owner accepts on the R14 card. It is not chosen here.

### Halo-style accumulation, as fallback

Halo (Bowe, Grigg, and Hopwood, ePrint 2019/1021, CC BY) is recursive proof composition with no trusted setup, on a cycle of ordinary curves. The abstract does not give a proof length or a verification time. The R154 plan reports a figure from the paper body. This plan does not repeat that figure, because this reading stopped at the abstract. Proof size versus N is therefore unknown here. The construction amortises an inner-product argument so that one deferred check covers many steps. Verifier cost versus N is unknown. If the deferred check is a linear multiexponentiation, it is not automatically cheaper than N hashes, and N hashes are already the cheap check.

Halo 2 is the later IPA accumulation code. The `zcash/halo2` repository ships an MIT licence (copyright notices of 2020–2022). It is not a Selene/Helios port, and it is a different arithmetisation from a ShearHash circuit. It is a fallback implementation source, not a drop-in.

Who proves. The party that holds the share transcripts, which is again the template builder. Hashers do not. Maturity: Halo is published and Halo 2 is production code on other curves. Neither verifies a Shear share today. Licence: the paper is CC BY, the Halo 2 code is MIT.

Why it is the fallback and not the target. R154 D1 already picks HyperNova plus CycleFold for a block of many instances of one shape. A share batch is the same shape of problem, many instances of one step. Using the same stack avoids two recursion machines on one node. Halo is the fallback if the foreign-field encoding of the share step dominates the HyperNova step, which is the same condition R154 D1 uses for the range circuit. This plan does not know whether a ShearHash step hits that condition. That is a measurement for a later job, and it needs an owner card. It is not a reason to start a second stack now.

### What is not claimed

No speed-up number is inferred. A succinct verifier can be slower than hashing 65536 shares. The fold is justified by one claim in place of a published share list, and by the consensus statement that the public coinbase matches those shares. It is not justified as a verifier optimisation. If a later measurement shows the proof is both larger and slower than `verifyShareBatch`, the owner can keep the batch and drop the proof. Section H says that.

## C. Fairness and economics

The credit law stays `unitsForShare`, the floor of 8 bits, the 65536 share cap, the `2^28` unit cap, and `splitDeferWindow` seating. A fold that pays any other unit is a mint. The public coinbase is the payment. The proof shows those outputs are the seated units, not a replacement for the amounts.

Pool fee. R163 D6 stands. One coinbase. Finder and reserve come from `splitLevy` as they do now. The pool fee is one output at `POOL_FEE_BPS` (100) and at or under `POOL_FEE_MAX_BPS` (200), dest committed in the parent. `splitPot` already takes that fee from the pot before the hasher split. The fold's public inputs include that output. A prover who computes the fee on a private pot, or who takes it twice, fails the public sum.

Solo miners. A solo block has an empty share batch and one coinbase dest. Requiring a recursive proof for that block makes the solo path pay a prover the pool would have paid, for no batch. The solo block keeps today's coinbase and does not carry a fold. A mutant that rejects an empty batch for lack of a proof is a failed test.

Small miners. Their units are `2^bits` from the floor upward, seated by the same cap rule as a large miner. The fold must not round them away. A one-share miner is the N=1 case of the same statement, or the solo exception when they are the only dest and there is no batch. Their withdrawal wait stays 9 confirmations. A claim cadence slower than the block that R163 already delays (the child pays the parent's seats, one block later than today's lag-1 pay) would hold a small miner's output for longer. This plan does not add that wait.

Cheater gains, and the check that stops each one:

- Pay more units than `unitsForShare` and the caps allow. The public outputs would exceed the subsidy rule, or the proof would have to open a false hash. Both fail: `supplyStep` sees the outputs, and the step circuit checks the hash.
- Double-claim one share under two template ids, or twice under one id. The statement binds `(template id, note_commit, nonce)` once. A second proof of the same triple fails. `soleMint` already rejects paying one hash twice. The fold keeps that.
- Drop another miner's share and keep the units. The pool fee does not grow, because `splitPot` takes the fee from the pot first. The dropped units would move to whoever the prover names. The statement binds each dest's units to the shares whose `note_commit` is that dest. A prover cannot retarget a share without breaking `destBoundShareHash`.
- Hide N so the fee is computed on a smaller pot. The fee output is public and is `floor(pot * 100 / 10000)` of the public pot. The pot is the coinbase sum the header already determines. Hiding N does not change the fee.
- Publish a passing proof and a coinbase that does not match it. The verifier checks the proof against the coinbase outputs. A mismatch fails the block.

A miner who was underpaid can compare their output with the shares they submitted. If the parent still lists the seats, as R163 does, they can also compare the seat list. Section D says what happens if the owner later hides that list.

## D. Privacy

Today the block publishes the share batch. Each row's `note_commit` and nonce are public. The commit identifies the hasher's one-time receive note, not the pool login. R72, as the R163 plan records it, is that split: the share binds `note_commit`, and the login stays off the share. Observers learn who was paid, at the granularity of those notes, and they learn how many shares each note had, because the rows are listed. They do not learn the login.

R71 is payment relay. The epoch is 10 minutes plus a uniform 0 to 30 seconds, the diffuser probability is 0.20, the embargo mean is 39 seconds, and the fluff wait is mean 2.5 seconds with a cap of 15 seconds. Stem rows are not in the public mempool. A share fold must not read the payment stem and must not take a different amount of time because a stem row exists. Share-DAG fluff, 1 to 3 seconds, is a separate timer and stays separate.

A folded claim inside the paying block reveals the coinbase outputs, the pool-fee output, the block time, and the template id. It hides the share nonces and the share count only when those bytes are absent from both the child and the parent. R163 commits `nextShareSeats` in the parent, each seat as `note_commit`, nonce, and credited bits, and the child pays that list. Under that ruling the seats are already public one block before the paying block. A fold in the child does not hide them. Identity, share count, and timing of who was seated stay as R163 leaves them. The fold adds a proof. It does not add a new identifier, and it does not remove the one R163 publishes.

Hiding the seats would mean replacing R163's clear preimage with a hiding commitment. That is a further consensus change. It would hide share counts and nonces. It would also hide the `note_commit` list, which is more than R72 hides today: R72 hides the login, and the commit stays public. Login privacy survives either way, as long as the login is not a public input. Block-level unlinkability, which is the whitepaper's private claim, does not follow from a proof that sits in a known coinbase. The claim is still in that block. A later spend of the coinbase note is the same spend as today. This row does not design a claim transaction that is unlinkable to the block. That would be a different statement, and it is not required to fold the shares.

Recommendation, and the reason it is an owner decision, is D5. The default that does not reopen R163 leaves privacy unchanged from that plan and uses the fold as the child's check. The hiding option is real research and is not the first pin.

## E. Supply

R69 is public supply. `supplyStep` (`node/src/chain.js` line 3497) reads the block. It does not read share openings. Subsidy, transaction fees, the levy, and the coinbase amounts stay in the clear. The fold's public inputs are those amounts, the pool-fee output, and the template id (and the seat list, while R163 publishes it). A verifier recomputes the subsidy from the header, adds the public fees, and checks the coinbase outputs. The proof shows the hidden or listed shares justify the split. It is not an input to the supply sum. A fold that put the subsidy only inside the witness would fail this section. The amounts stay on the coinbase, where `supplyStep` already looks.

## F. How this meets the other rows

R153. The build of this row waits on R153 because the public row says so. The circuits are different, and the plan should not pretend otherwise. R153 batches FS-1 and packed range checks on spends. Share checks are hashes. The fold does not call the R153 batch, and the R153 batch does not verify shares. What R153 settles, before this row adds another proof to the block, is the native spend verifier and the rule that a new proof does not replace a native check until a measurement says it is cheaper. R154 D5 is that rule for block proofs. This row uses the same discipline: `verifyShareBatch` stays the accept path until the fold is measured and the owner pins it. Ordering: combined-1120, then the R153 implementation, then this implementation. The research documents are already in that order on this branch.

R154. Same construction, HyperNova plus CycleFold on Selene and Helios, Halo as fallback. R154 folds spend proofs into a block proof. It does not fold shares. The two statements can share a prover stack and must not share a witness. Spend openings never enter the share statement. R154 does not have to merge before this research. It has to be the construction the implementer ports, so the node does not gain a second recursion machine. R154's prune rule (drop FS-1 blobs after burial, keep coinbase amounts) does not drop share seats. Share seats follow R163, not R154's prune list.

R163. One template id. The parent commits `nextTxids`, `nextTemplateRoot`, and `nextShareSeats`. The child pays `parent.nextShareSeats`. Share pay moves one block later than today's lag-1 batch. The pool fee is one output. The fold's public template id is `nextTemplateRoot`, not the pool's `jobId` string. The statement checks the shares that were committed, not a batch gathered at submit time. Until R163's bytes exist, an implementation has nothing to bind. The research binds that plan's fields. The code waits for those bytes as well as for R153.

R152. The DAG records and relays. `addShare` is not the ledger. Credit stays `selectBlockShares`, `retainedUnitsByCommit`, and `unitsForShare`, through `splitDeferWindow`. The fold proves that credit. It does not replace the DAG, and it does not pay a second time for a blue-set id.

What must land first. combined-1120, before any edit to the files that row freezes. R153's implementation, before this row's build. The owner's GO on the single R14 pin, before the fold is required for a valid block. R163's committed seats, before the statement can name them. R154's construction choice is already made and is an input, not a blocker.

## G. Feasibility and work breakdown

Verdict. The research is feasible and the result is consensus. Band 2 stays. Under the owner's band rule the fold has to land before public testnet. It cannot ship as a silent verifier optimisation, because a required proof changes which blocks are valid. Optional proofs that do not change validity are not this row. The pin is the single R14 pin. It needs the owner's GO. This plan does not perform it.

The honest difficulty is the prover, not the hash check. Today's `verifyShareBatch` is already cheap. A recursive proof of the same check is a new circuit on Selene and Helios, a prover in the template builder, and a verifier in `verifyBlockBody`. No part of that exists. HyperNova's proof size and the cost of a ShearHash step are unknown. A measurement may show the proof is the wrong tool for a hash. The row is still the right research, because the published share list and the missing private claim are real, and because the owner has already picked the proof stack for the neighbouring row.

Files, for the later job, after the blockers in section F:

- A new circuit and verifier crate for the share step. Not a change to hasher sources.
- `crypto/share_batch.js`, so the seated units and the caps are the statement's inputs.
- `node/src/chain.js`, at the `verifyShareBatch` call, so a required proof is checked against the coinbase and a missing proof on a non-solo block fails.
- `pool/src/pool.js`, so the template builder proves before the header job. The solo template builder in `node/src/store.js` proves only when a batch exists.
- Light-host tests in a new file.

This job does not create those files.

Steps:

1. Write the statement: public coinbase amounts, public fee output, template id, and either the clear seats or a commitment to them. Private witness: the share rows, only if a later decision hides them. Until D5 says otherwise, the seats stay the R163 bytes and the witness is those bytes plus the header they hash.
2. Red tests that do not prove in the default suite. A coinbase whose dest units exceed `unitsForShare` under the caps fails. A second claim of the same `(template id, note_commit, nonce)` fails. An empty solo batch with no proof verifies. A non-empty batch with no proof fails once the pin requires the proof. A proof that retargets a share to a different dest fails. A mutant that accepts a block `verifyShareBatch` rejects fails. A mutant that hides the subsidy from `supplyStep` fails.
3. Prototype the verifier beside `verifyShareBatch`, not instead of it. Native share checks remain mandatory until a light-host measurement shows the proof is what the owner wants. That is the R154 D5 discipline applied to hashes.
4. Move the prover to the template builder. Hashers stay hash-only.
5. Only with the owner's GO on the R14 card, require the proof for a non-solo block and stop repeating work the proof has replaced. Not before.

Host needs. Light hosts for the red tests of the statement, which can run on the credit law without a proving system. Any job that proves, even one fixture, needs an owner card. It is not the default suite and it is not a heavy slot unless the card says so. One core. No prover in the miner.

Effort. The statement and the red tests of the credit law are about one person-week after the blockers. A Selene/Helios port of the folding scheme, plus a ShearHash step, is not in that week. An honest estimate for a measured prototype is several weeks to a few months of specialised proving work, dominated by the port and by the unknown cost of the hash circuit. Treating it as a one-week patch would be false. The estimate does not include combined-1120, R153, or the wait for the owner's GO.

## H. Open owner decisions

### D1. Construction

Options:

1. HyperNova plus CycleFold on Selene and Helios. One multi-fold, or N single-share steps, of the share-credit relation. Setup-free.
2. Halo-style accumulation of the share transcripts, on the same cycle.
3. A different setup-free system, chosen later.

Recommendation: option 1, which is R154 D1 and C-511. Option 2 is the fallback if a measurement shows the foreign-field share step dominates. Option 3 would be a second stack. This plan does not recommend it.

### D2. Who proves

Options:

1. The pool template builder, or the solo template builder, before the header job is served. Hashers never prove. Solo blocks with an empty batch do not prove.
2. Each hasher proves their own shares, and the block aggregates the proofs.
3. Every verifying node re-proves.

Recommendation: option 1. It matches R154 D2. Option 2 puts proving on the hash path and still needs an aggregator who sees every share. Option 3 repeats the expensive side on every node. Verifying nodes verify. They do not prove.

### D3. Claim cadence

Options:

1. The paying block claims, on the R163 lag: the child pays the parent's seats. No extra wait. Spendable after the existing 9 confirmations.
2. A miner-chosen cadence, claims batched across many blocks.
3. A fixed longer epoch.

Recommendation: option 1. Option 2 and option 3 hold a small miner's output past a delay the owner has already set. They also complicate the one-time binding, because a share would wait in a private queue. A longer cadence is a new economic parameter and is not required to fold one block's seats.

### D4. Band

Options:

1. Stay band 2. Pin before public testnet, on the single R14 card, with the owner's GO.
2. Demote to band 3 and treat the fold as an optional local check.

Recommendation: option 1. A required fold changes which blocks are valid. That is consensus, and the row is already band 2. Option 2 is a different row. An optional proof that nodes may ignore does not fold the claim.

### D5. What the claim hides

Options:

1. Hide nothing that R163 publishes. The parent still commits clear seats. The child carries one proof that those seats match the public coinbase, and it need not repeat the share rows once the owner pins the proof. Identity and share count stay as R163 leaves them.
2. Replace the clear seats with a hiding commitment. The child publishes per-dest amounts and the fee. Nonces and the share count stay in the witness. `note_commit` values stay in the witness too.
3. A claim transaction unlinkable to the block, the shares, other claims, and the miner. That is the whitepaper's private claim.

Recommendation: option 1 for the first pin. It does not reopen R163, it keeps supply and the fee public, and a miner can audit their seat. Option 2 is the privacy gain and is a second consensus change on top of R163. It should be a separate GO, not a silent part of the fold. Option 3 is not this row. A proof inside a known coinbase does not provide it.

### D6. Solo and one-share blocks

Options:

1. An empty share batch carries no fold and no proof. The coinbase is today's solo coinbase.
2. Every block, including solo, carries a fold.

Recommendation: option 1. A solo miner should not run the prover to pay themselves. A one-share pool block is a normal N=1 instance of option D1, because a batch exists.

## Sources

1. Kothapalli and Setty. "HyperNova: Recursive arguments for customizable constraint systems." ePrint 2023/573, CC BY. https://eprint.iacr.org/2023/573
2. Kothapalli and Setty. "CycleFold: Folding-scheme-based recursive arguments over a cycle of elliptic curves." ePrint 2023/1192, CC BY. https://eprint.iacr.org/2023/1192
3. Bowe, Grigg, and Hopwood. "Recursive Proof Composition without a Trusted Setup." ePrint 2019/1021, CC BY. https://eprint.iacr.org/2019/1021
4. Halo 2 MIT licence, `zcash/halo2` `LICENSE-MIT`. https://github.com/zcash/halo2/blob/main/LICENSE-MIT
5. Share credit and the v5 record, as named in section A. Relay clocks: `docs/R71-DANDELION.md`. R154 D1 and D2, and R163 D6, as confirmed for those plans.

## Review note

Chosen lanes, named from the collated set: CA, Supply, PA, VS, PROT, PSA, ME, AC. INBOX C-505 through C-516 do not replace that set.

Skipped. WH, because this plan does not change wallet key handling. Openings stay with the spender, and no spend key moves. HOST, because this plan does not change a host. WEB, because this plan does not change the site or the whitepaper. FUX, because this plan does not change a user-visible flow. Payouts remain coinbase notes. The nine-confirmation wait stays.
