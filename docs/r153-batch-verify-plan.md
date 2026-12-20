# R153 batch spend-proof verification

Research and design plan for the public row "Verifier hot path: batch spend-proof verify in mempool and blocks". Band 3. Type N. Live status TO DO. Base is `feat/shear-testnet-v12` at `defc0108`. This document does not change product code, pins, consensus bytes, or the accept set. Implementation waits until combined-1120 has landed. Any consensus part rides the single R14 pin and needs the owner's GO. This plan does not perform that pin.

Related plans, read and not merged. R154 is the recursive block-proof plan on `grok/r154-plan` at `78732892`. R163 is the canonical share-template plan on `grok/r163-plan` at `2c47b97f`. R71 is `docs/R71-DANDELION.md` in this tree. R147 is a light-sync checkpoint and is not a document in this tree. This plan does not design R147.

## A. Today's per-spend verify path

Two callers decide whether a spend is accepted. Mempool admission is `admitMempool` in `crypto/mempool.js` (line 189). Block connect is `verifyBlock` in `node/src/chain.js` (line 4333), which calls `verifyBlockConsensus` (line 2677), which calls `verifyBlockBody` (line 2699) unless an earlier final-row verdict returns. Store callers of `verifyBlock` inside `createStore` in `node/src/store.js` are `verifyAgainstTip` (line 2931, call at 2941), `verifyOneForkBlock` (line 4585, call at 4622), and `verifySuffixBody` (line 5355, call at 5511). `applyBlockToFluxset` writes state after those checks. It is not the proof.

No wall-clock sample was taken. A single honest FS-1 verify needs a proof, and the in-tree bench proves before it verifies. This job does not start a proving loop. Every cost below is a structural count from the source, or a weight unit the budget already uses. Milliseconds are unknown. Weight units are not milliseconds.

### Mempool admit

`admitMempool` walks one transaction and returns `{ ok: false, reason }` on the first failure. There is no ban list in `crypto/mempool.js`. Callers drop a failed admit. The calls are `bounceMempool` (`node/src/store.js` line 2769, admit at 2837), `queueTx` (line 4203, admits at 4469 and 4473), and `template` (line 6668, admit at 6824). `queueTx` calls `verifySpendSig` (line 4414) for an address-debit flow send before admit.

Order of the proof-relevant checks inside `admitMempool` in `crypto/mempool.js`:

1. `rewardClaimRejected` (line 245). Vault claim predicate. Not a curve check.
2. `verifyFlowAdmitV3` (line 291). ADMITv3, and inside it the FS-1 membership proof when the flow presents one.
3. `verifyRange` on each output commit (line 335). Reason `range_proof`.
4. `verifyTypedAdmitFunding` (line 379). Typed and vault funding.
5. `boundReserveWithdraw` (line 400). Reserve withdraw bound.
6. Levy. `levyNanos(0, { tx })` (line 440), compared with the posted fee. The pool is capped by `MEMPOOL_MAX` (line 22, value 4096). A full pool returns `full` (line 447) after the checks above. On a spend that takes those paths, `verifyFlowAdmitV3` (line 291) and `verifyRange` (line 335) have already run. `full` is not a pre-proof reject, and it does not save that work. Structural rejects before line 291 still return without the native verify.

`retargetMempool` (line 465) recomputes `levyNanos` for a kept row (line 472). It is not a second membership check.

`txBodyKey` (line 89) is the body digest later plans use to name a transaction. It is not a proof.

### Block connect

`verifyBlockBody` checks the share batch before the user-spend loop. When `block.shareBatch` is non-empty, `verifyBlockBody` in `node/src/chain.js` calls `verifyShareBatch` (line 2908) with the parent header. That check is one ShearHash-class check per share, plus slot, dest, and `note_commit` binding. It is not an FS-1 proof. An own-install load may set `trustShareWork` and skip only that hash. This plan does not batch share hashes. Share credit stays on R152 and R156.

The user-spend loop in `verifyBlockBody` starts at line 3223. It walks `body`, which is `txs.slice(1)` at line 3220. The function treats `txs[0]` as the coinbase (line 3216) and does not put that transaction in the loop. For each transaction the proof-relevant order is:

1. An early range gate for a refused kind that still needs a range (lines 3232–3238): `verifyRange` (line 3237), then the kind reject.
2. Anchor window, `checkAdmitAnchor` (line 3259).
3. `verifyFlowAdmitV3` (line 3265) when the flow needs a dummy and presents a proof. Tags from an accepted proof join `spentTags`.
4. The main range gate (lines 3349–3355): `verifyRange` again (line 3354) for a money output.
5. `verifyFlowConservation` (line 3362). Reason `commit_sum`. A flow that did not finish `verifyFlowAdmitV3` returns `admit_membership` (line 3368) and does not call a v2 verifier.
6. `verifyTypedAdmitFunding` (line 3375).
7. `typedCommitSum` (line 3386).
8. `boundReserveWithdraw` (line 3393).
9. `reserveAuth` (line 3395).
10. `rewardClaimRejected` (line 3397), `withdrawRewardRejected` (line 3399), `rollRewardRejected` (line 3401).
11. Levy. `levyNeed(tx, body.slice(0, i))` (line 3405) against `postedFeeNanos` (line 3406). A short payment is `levy`. A taxed payment above `LEVY_CAP_NANOS` is `levy`.

After the loop, `verifyFundedBody` (line 3438) runs when a `spendableOf` function is present, then `coinbaseLevyPays` (line 3450). `supplyStep` (line 3497) runs on the coinbase amounts and fees. Batching spends does not replace `supplyStep`.

The first failing check returns. A bad proof placed first costs one verify. A bad proof placed last costs every earlier verify. That early return is the cost a batch must not make worse on the invalid path. Section C states the bound.

### FS-1 membership

Wire and cache live in `crypto/fs1_spend.js`. `FS1_WIRE` is `0xf1`. `FS1_HEAD_BYTES` is 35. `FS1_RECORD_BYTES` is 321. `FS1_DEPTH` is 7. `FS1_INPUT_MAX` is 8. One spend covers the inputs of one send. `tx.fs1` is the aggregate blob. Each `admit_proofs[i].blob` is one input record.

`fs1VerifySpend` (line 291) hashes a length-prefixed key of the blob, the records, the root, the digest, and the anchor. A cache hit returns true and does not call native code. A false result is not stored. The cache cap is `VERIFY_CACHE_MAX` (line 263, value 4096). `fs1VerifyCount` counts native calls only. The caller still checks the anchor and the spent tags on every admit, including a cache hit. A reorg that changes the anchor root misses the cache because the key includes the root and the anchor.

Native verify is `shear-fs1` `membership::verify` (`crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/membership.rs` line 858). It builds a fresh `Generators::batch_verifier` for Selene and for Helios (lines 864–865), queues the one proof, then calls `params.c1.verify` and `params.c2.verify` (line 877). Each of those is one variable-time multiexponentiation: `Generators::verify` (`crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/src/lib.rs` line 201) calls `multiexp_vartime` on the summed generator scalars plus the additional points, and accepts when the result is the identity. The fixed generators are the consensus set in `docs/fs1-generators.md` and `specs/100c.md`: `Fcmp::ipa_rows(8, 7)` is 2048 Selene rows and 1024 Helios rows, enough for 8 inputs at depth 7. A proof with fewer inputs uses `ipa_rows(n, 7)`, which is at least the crate targets `C1_TARGET_ROWS` 256 and `C2_TARGET_ROWS` 128 (`crypto/native/vendor/monero-oxide-77788c3/fcmps/src/lib.rs` lines 70–71 and 217–236). One proof does not necessarily multiply every stored generator. Its check is one multiexponentiation over the coefficients that proof queued.

`Fcmp::proof_size` (`crypto/native/vendor/monero-oxide-77788c3/fcmps/src/lib.rs` line 251) returns `(32 * proof_elements) + 64` (line 305). `proof_elements` depends on the input count and the layer count. This plan does not execute the function and does not state a byte count.

`Fcmp::verify` (`crypto/native/vendor/monero-oxide-77788c3/fcmps/src/lib.rs` line 766) only queues. Its comment says that if the function returns an error the batch verifiers are corrupted and must be discarded. The same discard rule is on the inner-product verifier (`crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/src/inner_product.rs` line 315) and the arithmetic-circuit verifier (`crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/src/arithmetic_circuit_proof.rs` line 724). The queue already multiplies a random `batch_verifier_weight` into the additional points (`crypto/native/vendor/monero-oxide-77788c3/fcmps/src/lib.rs` lines 919–935). That is a random linear combination inside one proof. It is not a combination across spends. Each `membership::verify` builds fresh verifiers and checks them before it returns.

Per input, `sal_verify` (`crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/spend.rs` line 274) checks five canonical scalars and three linear equations. Each equation is three scalar multiplications, so nine scalar multiplications per input, then one challenge compare. That cost is real and it is small next to the curve-tree multiexponentiation. It stays per input. It is not the batch target.

The crate licence is MIT, declared in `crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/Cargo.toml` and `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/Cargo.toml`. The vendored tree is monero-oxide. `crypto/native/vendor/monero-oxide-77788c3/THIRD_PARTY_NOTICES.md` is the notice file. The in-tree admit crate is also MIT (`crypto/native/admit/Cargo.toml`).

Budget price, not time: `fs1VerifyWeight(n)` in `crypto/block_budget.js` (line 69) is `W_FS1_BASE + W_FS1_PER_INPUT * n` with both constants 25 (lines 28–29), for `n` in 1..8. `R_WEIGHT` is 2,704 and prices 16 two-input sends of the C-708 shape (4 outputs; it was 2,336 with 3 outputs). `MAX_BLOCK_VERIFY_WEIGHT` is 36000 (line 20). These units do not convert to milliseconds.

### ADMITv3

`verifyFlowAdmitV3` (`crypto/admit_v3.js` line 394) accepts the FS-1 path only when the flow needs a dummy and presents a proof. Only `txPresentsFs1` proceeds to `verifyFlowAdmitFs1` (line 409). Any other presented proof is `admit_version` with no native verify.

`verifyFlowAdmitFs1` checks, in order: the anchor, that every listed proof is FS-1, that the flow inputs are bound, that the records parse, that the blob fits, that tags are unique and absent from `spentTags`, that `fs1RootAt` matches the root bytes in the blob, and that the body digest matches. It then calls `fs1VerifySpend`. Failure reasons are `admit_membership`, `admit_version`, `admit_link_tag`, and `admit_anchor_root`. The structural checks are byte compares and set lookups. The native call is the cost. A cache hit skips the native call and does not skip the tag and anchor checks, because those run in the caller before `fs1VerifySpend`.

### Range proofs

The wire is not Bulletproofs and it is not Bulletproofs+. `crypto/note.js` line 3 states the rule: packed 64-bit OR proofs, label `RANGE=packed-bit`. Native code is `crypto/native/admit/src/bpplus.rs`. The domain string is `shear-bpplus-v2` (line 42). The marker is `0x02`. The value is in `[0, 2^64)`. `RANGE_BITS` is 64 (line 41).

`verify_range` (line 240) rejects a proof whose length is not `1 + 32 + 64*32 + 64*192 + 64`, which is 14433 bytes. For each of the 64 bits it checks `h*z0 == r0 + p0*e0` and `h*z1 == r1 + p1*e1` (lines 333–337). That is four scalar multiplications per bit. It then accumulates `b_pts[i] * two` for 64 bits (lines 342–344) and checks `h*z == r_pt + p*e` (line 361), two more scalar multiplications. The total is 322 scalar multiplications per output, plus point decompression, each equation tested on its own. There is no multiexponentiation.

`verifyRange` (`crypto/note.js` line 534) caches an accept under SHA-256 of the commitment and the proof. The cap is `RANGE_OPEN_MAX` 4096 (line 532). False is not cached. Native `verify_range` runs when the admit library is loaded. `verifyPackedRange` (line 406) runs only when the library is absent and `SHEAR_RANGE_JS=1`. A missing library without that opt-in returns false. The JavaScript path is the same equations. It is not the production verifier.

### Balance

`verifyFlowConservation` (`crypto/note.js` line 1392) sums input commitments and output commitments and checks them against the fee, the lock, and the excess. The failure reason is `commit_sum`. `typedCommitSum` (`crypto/spend.js` line 853) is the typed-body sum. `verifyFundedBody` (`crypto/spend.js` line 1256) checks the body against the spendable set after the per-transaction loop. These are Pedersen additions and integer bounds. They are not inner-product arguments. Their wall-clock cost is unknown and is not the hot path next to FS-1.

### Levy

`levyFromWeight` (`crypto/levy.js` line 100) is `max(LEVY_FLOOR_UNITS, ceil(weight * LEVY_WEIGHT_RATE_NUM / LEVY_WEIGHT_RATE_DEN))`. The numerator is 1 (line 34). The denominator is 2048 (line 36). The floor is 100 (line 32). `LEVY_CAP_NANOS` is 0.001 SHE (line 38). `flowWeight` is the byte length of the sealed JSON body (line 92). Mempool admission uses `levyNanos(0, { tx })`, which calls `levyFromWeight(flowWeight(tx))`. Block connect uses `levyNeed` (line 203) on the transaction and the prior body transactions, then `postedFeeNanos` (`crypto/spend.js` line 61). `splitLevy` (`crypto/levy.js` line 153) pays `FEE_SPLIT_FINDER_BPS` to the finder and the rest to the reserve. Those constants are 10000 and 0 (`crypto/asert.js` lines 421–422), so the whole levy is the finder's today. The check is an integer compare after a JSON length. It is not a proof.

### Vault and Reserve authorisation

`reserveAuth` (`crypto/spend.js` line 993) returns `{ ok: true }` immediately when `reserveNeedsPortalOpen` is false (line 994). An ordinary flow spend does not verify a portal signature. Locks and withdraws do, through `reserveAuth` and `boundReserveWithdraw` (line 1073). The block loop also runs `rewardClaimRejected`, `withdrawRewardRejected`, and `rollRewardRejected`. `verifyTypedAdmitFunding` is the typed funding gate and is called for every body transaction after the flow checks. These are predicates and signatures. They stay per transaction. They are not candidates for the inner-product batch.

### Cited cost per spend

For one flow spend with `n` inputs and `m` ranged outputs, the proof work is:

- One FS-1 verify: two curve multiexponentiations (Selene and Helios) over that proof's queued coefficients, plus `9n` scalar multiplications in `sal_verify`, unless the FS-1 cache hits.
- `m` range verifies: `322m` ristretto scalar multiplications, unless the range cache hits.
- One commitment-sum check, one weight-levy compare, and the Reserve predicates, which are not inner-product work.

The budget charges `25 + 25n` weight units for the FS-1 part. It does not charge a millisecond. Wall-clock is unknown.

## B. Batch options

Setup-free only. No powers of tau, no structured reference string, no pairing setup. Each option states the speed-up against the count, the memory, how a bad spend is found, the denial-of-service cost, the maturity, and the licence. A figure that no opened source gives is marked unknown. None of these figures are a measurement of this code.

### Multi-scalar-multiplication batching of the IPA checks

The vendored verifier already sums coefficients and finishes with one variable-time multiexponentiation per curve (`Generators::verify` in `crypto/native/vendor/monero-oxide-77788c3/generalized-bulletproofs/src/lib.rs`, line 201). Today that object lives for one proof. The same object can take the proofs of one walk, up to the cap in section C: keep one `BatchVerifier` per curve, queue each proof in that group, then call `verify` once per curve. A block with more proofs than the cap is several such groups, not one unbounded queue.

What the code makes true, without a new timing. Scalars on the fixed generators add. Those generator points are multiplied once per curve per batch, not once per proof. Each extra proof appends its additional points (the IPA `L` and `R` points and the weighted checks) and adds scalar arithmetic. The additional-point list grows with the number of proofs. The wall-clock ratio of one batch of `k` proofs to `k` separate verifies is unknown until a later measurement. It is not linear and it is not free: the additional points still grow.

Memory is the scalar vectors, sized to the widest proof in the batch (at most the consensus generator width, 2048 Selene and 1024 Helios for an 8-input proof), plus the additional-point list. A resident-set figure is unknown.

Failure isolation. One failed identity check does not name the proof. The crate requires the verifier to be discarded when a queue returns an error, so a later proof must not be queued onto a poisoned verifier. Isolation is a fresh batch on a subset, or today's single `membership::verify`, which builds its own verifiers. Section C recommends binary search with the single verifier.

Denial of service. One bad proof fails the batch. The node then pays the failed multiexponentiation plus the isolation verifies. An invalid block already fails today. The extra cost is that failed multiexponentiation. A cap on `k`, and a structural reject before the queue, keeps the waste bounded. Section C states the cap.

The same shape applies to the packed range equations. The 322 scalar multiplications of one output, and the same equations across outputs, are independent ristretto multiplications. One variable-time multiexponentiation can evaluate them. A failed multiexponentiation falls back to today's `verify_range`, one output at a time. That fallback does not change the packed-bit wire.

Maturity. The FS-1 path is the verifier this tree already runs, used across proofs instead of one proof. The range multiexponentiation is a regrouping of equations `verify_range` already checks. Neither is a new proof system.

Licence. MIT, the vendored crate and the in-tree admit crate, as cited in section A. No new dependency.

Speed-up versus count: unknown as a wall-clock ratio. The structural saving is one fixed-generator multiexponentiation per curve per batch instead of one per proof, for FS-1, and one ristretto multiexponentiation for a set of range equations instead of 322 per output.

### Random-linear-combination batching across spends

Bellare, Garay, and Rabin (ePrint 1998/007, CC BY) give probabilistic batch tests for modular exponentiation. A random linear combination verifies many equations with one combined exponentiation. They also define screening, a weaker test that can accept objects a full verify would reject. The abstract gives no speed-up ratio for a ristretto inner-product argument.

This tree already uses that idea inside one FS-1 proof. `Fcmp::verify` samples `batch_verifier_weight` and queues a weighted check. Extending the same weight across proofs is the multiexponentiation in the previous option, not a second algorithm. The combination is sound when each proof's weight is fresh and a queue error discards the verifier. Screening is the wrong test here: a spend must fail when today's single verify fails.

Speed-up versus count: the abstract does not state one. Memory: the same coefficient vectors as the multiexponentiation. Failure isolation: the combination says only that some equation failed. Finding the spend is the single-verify search. Denial of service: one bad equation fails the combination and forces that search. Maturity: the 1998 test is published, and this crate already implements the weighted queue. Licence: the paper is CC BY. The code that would run is the MIT crate already vendored. No new licence.

### Aggregated range proofs

Bulletproofs (Bünz, Bootle, Boneh, Poelstra, Wuille, and Maxwell, ePrint 2017/1066, CC BY, IEEE S&P 2018) prove a committed value lies in a range of bit length `n` in `2 log2(n) + 9` group and field elements, with no trusted setup. Proving and verifying are linear in `n`. One party can prove `m` commitments lie in range with an additive `O(log m)` group elements over one proof. The abstract says the marginal time to verify an aggregation of 16 range proofs is about the time to verify 16 ECDSA signatures. That figure is theirs, on their implementation, not a timing of `verify_range`. Aggregating proofs from several parties is an interactive multi-party computation before the proof exists. The abstract also says verification of multiple Bulletproofs can be batched, and it does not give a numeric batch factor.

The dalek `bulletproofs` 4.0.0 crate (docs.rs, MIT) implements `prove_multiple` and `verify_multiple`. `n` and `m` must be powers of two. `to_bytes` is `2 lg n + 9` elements of 32 bytes. That crate is not the wire in this tree. `crypto/note.js` says the wire label is not Bulletproofs+.

Bulletproofs+ (Chung, Han, Ju, Kim, and Seo, ePrint 2020/735, CC BY) reports a 64-bit range proof of 576 bytes at the 128-bit level, 85.7 percent of the Bulletproofs size, with prover and verifier cost comparable to Bulletproofs. The abstract says the weighted inner-product argument supports aggregating range proofs and batch verification. It gives no millisecond figure.

A node that holds a finished 14433-byte packed-bit proof does not hold the openings. It cannot re-encode that proof as one Bulletproof. Aggregation has to happen when the spender proves, and the bytes on the wire change. That is a new statement. It is consensus. It is not the type N batch. Section E says so. The type N range batch is the multiexponentiation of the existing 322 scalar multiplications, which does not shorten the proof and does not need the openings.

Speed-up versus count, if a later consensus change adopted the paper's aggregate: size grows by `O(log m)` rather than by `m`, and the abstract's 16-proof marginal verify is about 16 ECDSA verifies. Memory and a Shear millisecond figure are unknown. Failure isolation: one aggregate either verifies or it does not. Finding the bad output needs the openings or a fresh per-output proof. Denial of service: the verifier of an aggregate still runs before the spender is identified, and a bad aggregate from one party fails the set. Maturity: both papers are published. Bulletproofs has widely used implementations. Neither implementation is this wire. Licence: both papers CC BY. The dalek crate is MIT. Adopting it would be a new dependency and a consensus change, so this row does not adopt it.

### Curve-tree batch membership

Curve trees (Campanelli, Hall-Andersen, and Kamp, ePrint 2022/756, CC BY, USENIX 2023) are a transparent set-membership accumulator under the discrete log and the random oracle. The abstract's instantiation at 128-bit security: a set commitment is 256 bits, and for a set of size `2^40` a membership proof is 2.9 KB, proving takes about 2 seconds, and verification takes about 40 ms on a laptop. Their Vcash transaction verifies in about 80 ms, or about 5 ms when batch-verifying more than 100 transactions, at about 4 KB per transaction. Those numbers are that paper's machine and that paper's transaction. They are not an FS-1 spend.

FS-1 is already a curve-tree inner-product argument on Selene and Helios, from the vendored FCMP++ prover. Batching it is the multiexponentiation option above. Replacing it with the 2022 construction would change the membership bytes, the generators, and which proofs verify. That is consensus. This row does not do it.

Speed-up versus count: the abstract's batch figure is about 80 ms down to about 5 ms past 100 transactions, for Vcash, not for this verifier. Memory is not given as a resident set. Failure isolation: a batch verify of those transactions does not name the bad transaction. The paper does not give an isolation procedure in the abstract. Denial of service: a batch that fails still costs the batch verify. Maturity: published and implemented for that construction. It is not ported to this statement. Licence: the paper is CC BY. No code from that paper is vendored here.

### Parallel verify across cores

The per-spend checks do not share a verifier today. `membership::verify` builds its own verifiers. `verify_range` reads only the commitment and the proof. Two spends can run on two cores without a new equation.

Speed-up versus count: at most the number of cores, and only while the proofs are independent and the machine is not already saturated. The ratio on a light host is unknown. Cache hits and the single-threaded admit walk are not in that ceiling. Memory is one proof's working set per core. A figure in bytes is unknown. Failure isolation is immediate: the core that verified the spend has the transaction, and today's reason string still applies. Denial of service: an attacker who fills every core stalls honest admits. The light-host default is one core. A run that pins cores is a heavy measurement and needs an owner card. Maturity: ordinary parallelism, no new cryptography. Licence: no new licence.

Parallel verify does not change bytes and does not change the accept set. It is type N. It is not the recommended first step, because the light hosts are one-core budgets and the multiexponentiation saves work on one core.

## C. Mempool policy

Batch only transactions the walk already holds. Do not sleep to fill a batch. `queueTx` admits one transaction. A batch of one is today's check. The walks that hold many transactions are `bounceMempool` and the `template` walk.

Size. The block budget already caps a body at `MAX_BLOCK_VERIFY_WEIGHT` (36000). The mempool caps the pool at 4096 transactions. Neither number is a good batch. A batch of 4096 would make one bad proof waste a large multiexponentiation. The recommended cap is the spends of one template walk, and never more than the 16-send reserve the weight table already prices (`R_SENDS` is 16), until a measurement says a larger cap is cheaper. The owner can raise the cap. This plan does not put the cap in consensus.

Timing. There is no added timer. R163's accepted ordering rule is fee per weight, then `txBodyKey`, with no timer in the consensus walk. `TEMPLATE_BUDGET_MS` (1000) in `selectBodyIndexes` (`crypto/block_budget.js` line 335, skip at line 374) and in the template walk (`node/src/store.js` line 6814) skips reserve rows only. A batch must not add a wait inside that walk and must not change the reserve skip.

Finding a bad spend. Run the structural ADMITv3 checks per transaction first (anchor, tags, length, marker, digest). Those already return `admit_version`, `admit_anchor_root`, or `admit_link_tag` without native work. Queue only the transactions that would have reached `fs1VerifySpend` or `verifyRange`. If the batch identity check passes, accept those proofs. If it fails, discard the verifier and binary-search with today's single verify. The transaction whose single verify fails is dropped with that function's existing reason. The other transactions are admitted. Do not queue the bad transaction again in the same walk. One repeat of the batch on the remainder is enough. A loop that keeps rebatching while the attacker is still in the set is the attack.

There is no peer ban. A ban of a peer for one bad proof is a split tool, and this tree has no ban list. The drop is the transaction. A process-local reject of that `txBodyKey` stops the same bytes from being batched again in this process. It is not gossiped. It dies with the process. An honest transaction that shares nothing but a batch with the bad one is not rejected.

Honest spends stay on the single-verify cost they pay today, plus at most one failed batch multiexponentiation when a walk contained a bad proof. They are not held for a later transaction. A cache hit stays a cache hit and is not put into the batch. A batch result is not written into `verifyCache` or `rangeOpenCache`. Those caches store a single proof under the key they use today. A failed batch must not be stored as a reject of every member, because false is not cached today and a poisoned cache would refuse an honest proof.

Relay under R71. `docs/R71-DANDELION.md` sets the epoch at 10 minutes plus a uniform 0 to 30 seconds, the diffuser coin at probability 0.20, the embargo exponential with mean 39 seconds, and the fluff wait at mean 2.5 seconds with a cap of 15 seconds. Stem rows are not in the public mempool. The R163 plan records that `node/src/store.js` keeps them out of `mempool` (around line 6349). A batch must not read the stem pool and must not take a different amount of time because a stem row exists. Adding a batching delay on the order of the embargo would change which transactions are public when a template is sealed. The no-sleep rule keeps R71's clocks as they are. The public reject reason stays the reason today's admit returns, so a peer does not learn a new batch-shaped error.

Block templates under R163. The parent commits `nextTxids` from the public mempool, ordered by fee per weight then `txBodyKey`, with caps unchanged. A batch that delays admission changes that list. A batch that only verifies, inside the walk, with no sleep, does not. Reserve rows keep the existing 1000 ms skip. The share batch is not part of this verify. `nextShareSeats` is untouched.

## D. Block connect

Batch the whole block, in groups of at most the section C cap (16 until a measurement). After the per-transaction structural checks, queue that group's FS-1 proofs, the ones the block would have sent to `fs1VerifySpend`, and that group's range equations, the ones the block would have sent to `verifyRange`. Each group is one Selene multiexponentiation, one Helios multiexponentiation, and one ristretto multiexponentiation. A block larger than the cap is several groups. Every spend in the block is in some group. No group waits for a later block. `sal_verify`, the commitment sum, the levy, `reserveAuth`, and the other predicates stay in the per-transaction loop. They are cheap next to the multiexponentiation and they name a reason on their own.

A passing batch accepts those proofs. A failing batch discards the verifier and binary-searches with today's single checks. The block fails with the same reason the single check returns today (`admit_membership`, `range_proof`, or whichever check failed). One bad spend still fails the block. That is the rule now. The binary search runs only when the batch fails, and only to keep today's reason string. It does not run when the batch passes, so a summing bug that makes a bad batch pass is not caught by the fallback. The red test in section F is what fails a mutant that accepts a block today's single checks reject.

Sync. `verifyAgainstTip`, `verifyOneForkBlock`, and `verifySuffixBody` all call `verifyBlock`. A cheaper `verifyBlock` shortens the first sync and a reorg replay by the same factor, on every block that still carries per-spend proofs. The factor is unknown until measured. A reorg that changes an anchor root misses the FS-1 cache, so the replay really does the verifies. The batch does not skip proof of work, the share batch, `supplyStep`, or the coinbase levy check.

R154. The accepted construction is HyperNova plus CycleFold on Selene and Helios, with Halo-style accumulation as the fallback (R154 D1, as confirmed for that plan). R154 D5 keeps native `fs1Verify` and `verifyRange` mandatory until a light-host measurement shows the succinct verifier is cheaper. R153 is that native path, batched. It does not prune proofs, does not add a block proof, and does not let a node skip `fs1Verify` because a fold exists. When a block proof later replaces per-spend verifies, it does so under R154's measurement rule, not under this row. Until that measurement, sync pays the batched native checks.

R147. The checkpoint is not in this tree and is not specified here. A faster `verifyBlock` makes the replay before a checkpoint cheaper. It does not choose the checkpoint height, the checkpoint bytes, or which blocks a light node may skip. Validity bytes stay as they are, so a checkpoint defined against today's accept set stays defined against this batch.

## E. Consensus

Batching, done as section C and section D describe, does not change which blocks are valid. A block that passes today's single checks passes the batch. A block that fails a single check fails the batch or fails the fallback, and the stored reason is the single check's reason. The bytes of a valid block do not change. The pin files do not change.

The one subtlety is the soundness error the crate already has. Inside one proof, a random `batch_verifier_weight` makes a false proof pass the combined multiexponentiation only with the negligible probability of that linear combination. Queuing several proofs onto one verifier is the same kind of combination, with a fresh weight per proof. Accepting a passing batch, and running single checks only when the batch fails, differs from "always run every single check" by that negligible probability. That probability is the error `membership::verify` already accepts for one proof. It is not a new accept rule for an honestly formed proof, and it is not a new wire.

Treating that as a consensus change would mean the accept path still runs every single check, and the batch can only reject early. The valid-block path would then be no faster. This plan does not recommend that. The recommended rule is type N: a passing batch is the verdict for the proofs that were queued, a failing batch falls back to today's functions, and a test fails if a block the single checks reject is accepted.

What would be consensus, and is not in this row:

- Replacing the packed-bit range wire with an aggregated Bulletproof or Bulletproofs+ proof.
- Replacing FS-1 with the 2022 curve-tree membership proof.
- Accepting a batch while skipping the fallback, in a way that a single `fs1VerifySpend` or `verifyRange` would reject the same bytes for a reason other than the existing negligible combination error.
- Caching a batch accept under a key that is not the single-proof key, then using that cache as a verdict for a different root or a different body.

Any of those rides the single R14 pin and needs the owner's GO. Parallel verify of the existing functions does not.

## F. Feasibility and work breakdown

Verdict. Feasible as type N, and it stays band 3. The verifier objects already exist. The work is to queue many proofs into one of them, to regroup the range equations into one ristretto multiexponentiation, and to keep the fallback. It is not a new proof system and it does not have to land before public testnet under the band rule that binds band 2. Wall-clock speed-up is unknown. The row is still worth doing because the hot path is two multiexponentiations per spend plus 322 scalar multiplications per output, and both regroup without a wire change.

Implementation waits until combined-1120 has landed. The files below are on that row's do-not-edit list until then. This plan does not edit them.

Files, for the later job:

- `crypto/native/vendor/monero-oxide-77788c3/shear-fs1/src/membership.rs`, so a caller can pass in the two batch verifiers instead of always constructing and checking them inside `verify`.
- `crypto/fs1_spend.js` and `crypto/native_admit.js`, so a walk can verify a list and so a batch result is not stored in the single-proof cache.
- `crypto/native/admit/src/bpplus.rs`, so the 322 scalar multiplications of many outputs can be one multiexponentiation, with `verify_range` left intact as the fallback.
- `crypto/mempool.js`, the admit walk only.
- `node/src/chain.js`, the body loop in `verifyBlockBody` only.
- New light-host tests in a new file. Not this job.

Steps:

1. Red tests, on a light host, with fixtures that do not prove inside the default suite. A batch of valid proofs must accept. A batch with one bad FS-1 proof must reject. The fallback must return `admit_membership` for that transaction and accept the honest ones. A batch with one bad range proof must return `range_proof` for that output. A mutant that accepts the whole batch, or that accepts a block today's `verifyBlockBody` rejects, fails. A failed queue must discard the verifier: the next proof is not checked on the poisoned object. A cache hit is not written from a batch, and a failed batch does not poison the cache.
2. The FS-1 queue, behind the fallback.
3. The range multiexponentiation, behind `verify_range`.
4. The mempool walk and the block loop, with the structural checks still first and with no sleep.
5. Only then, and only under an owner card, a wall-clock measurement of `k` in `{1, 2, 4, 8, 16}` on a light host. That measurement is not the default suite. It must not pin every core. If the card is refused, the implementation still ships with the cap in section C and with the speed-up reported as unknown.

Host needs. Light hosts for the red tests. No heavy slot. No proving loop in the default suite. Building a fixture once is a separate owner card, because the in-tree FS-1 bench proves. A range fixture is cheaper and still must not run inside the default suite if it proves. One core. The light lock is the right lock for a later measurement, and only around that measurement.

Effort. About one to two person-weeks after combined-1120, for the queue, the range regrouping, the two call sites, and the red tests. The vendor API change is the long pole, and it is still a small change to a function that already queues. A measurement campaign, a multi-core scheduler, or a wire change to Bulletproofs is extra and is not in that estimate. The estimate does not include waiting for combined-1120.

## G. Open owner decisions

### D1. What a batch result means

Options:

1. A passing batch is the verdict for the queued proofs. A failing batch is discarded and today's single verify names the bad spend. The accept set matches today, up to the negligible combination error `membership::verify` already has.
2. The batch may only reject. Every valid proof still runs the single verify. The valid path does not get faster.
3. A passing batch is accepted and a failing batch rejects the whole set, with no single-verify fallback.

Recommendation: option 1. Option 2 spends the hot-path work twice on every valid block. Option 3 lets one bad spend fail honest admits and hides the reason.

### D2. Batch size and timing

Options:

1. No sleep. Batch only the spends one walk already holds, capped at 16 until a measurement, which is the send reserve `R_SENDS` already prices. A single `queueTx` stays a single verify.
2. Hold transactions until the cap or a timer fires, then verify.

Recommendation: option 1. A timer would add delay on top of the R71 embargo and would change which transactions R163 commits into `nextTxids`. The cap is policy, not consensus. The owner can raise it after a measurement.

### D3. How a bad spend is isolated

Options:

1. Binary search with today's single verify. Drop only the transaction that fails. One fresh batch of the remainder. A process-local `txBodyKey` reject stops the same bytes from being queued again. No peer ban.
2. Linear scan of every single verify after any failed batch.
3. A gossiped ban of the peer that sent the proof.

Recommendation: option 1. The binary search costs a logarithm of single verifies plus one failed multiexponentiation. A linear scan repeats work the block loop already knows how to stop early. A peer ban is a split, and this tree has no ban list.

### D4. Whether the range wire changes

Options:

1. Keep the packed-bit wire. Regroup the existing 322 scalar multiplications into one ristretto multiexponentiation. `verify_range` remains the fallback.
2. Replace the wire with an aggregated Bulletproof or Bulletproofs+ proof.

Recommendation: option 1. Option 2 is consensus, needs the openings at prove time, and rides the single R14 pin. It is a different row.

### D5. Cores

Options:

1. One core. The multiexponentiation is the saving.
2. Parallel single verifies across cores, as the first implementation.
3. Both, with a core pool on every host.

Recommendation: option 1 for the first implementation. Option 2 is type N and can follow if a measurement on one core is not enough. Option 3 needs an owner card. It is not the light-host default.

### D6. Band

Options:

1. Stay band 3, type N. No pin. Implement after combined-1120 with no accept-set change.
2. Promote the row to a consensus pin.

Recommendation: option 1. Section E is the reason. A later wire change, if the owner wants one, is its own R14 card and is not this row.

## Sources

1. Bünz, Bootle, Boneh, Poelstra, Wuille, and Maxwell. "Bulletproofs: Short Proofs for Confidential Transactions and More." ePrint 2017/1066, CC BY. https://eprint.iacr.org/2017/1066
2. dalek `bulletproofs` 4.0.0 `RangeProof`, MIT. https://docs.rs/bulletproofs/4.0.0/bulletproofs/struct.RangeProof.html
3. Chung, Han, Ju, Kim, and Seo. "Bulletproofs+: Shorter Proofs for Privacy-Enhanced Distributed Ledger." ePrint 2020/735, CC BY. https://eprint.iacr.org/2020/735
4. Campanelli, Hall-Andersen, and Kamp. "Curve Trees: Practical and Transparent Zero-Knowledge Accumulators." ePrint 2022/756, CC BY. https://eprint.iacr.org/2022/756
5. Bellare, Garay, and Rabin. "Fast Batch Verification for Modular Exponentiation and Digital Signatures." ePrint 1998/007, CC BY. https://eprint.iacr.org/1998/007
6. The vendored verifier and its MIT notices, as named in section A. Generator widths: `docs/fs1-generators.md` and `specs/100c.md`. Relay clocks: `docs/R71-DANDELION.md`.

## Review note

Chosen lanes, named from the collated set: CA, Supply, PA, VS, PROT, PSA, ME, AC. INBOX C-505 through C-516 do not replace that set.

Skipped. WH, because this plan does not change wallet key handling. HOST, because this plan does not change a host. WEB, because this plan does not change the site. FUX, because this plan does not change a user-visible flow. The mempool and block checks are node verify paths. A dropped transaction is the existing admit failure, not a new screen.
