# R163 canonical share templates

Research and design only. First read at `defc0108`. Re-read at `191b1b15` after combined-1120 landed. This document does not change consensus, pins, share bytes, or block validity. A later implementation that changes consensus rides the single R14 pin and needs the owner's GO. It lands before public testnet. Combined-1120 has landed, so the code change no longer waits on that merge. It still needs the owner's GO.

Public row: band 2, P1, Type Y, live status TO DO. The row asks for a deterministic rule that turns the share DAG and mempool state into one block template. Honest miners then agree on block contents. A share carries its own commitment and nonce.

Related rows were read as context. This plan does not do them.

- R152, DINS share DAG, P0, Type Y. Membership is the blue set. `crypto/share_dag.js` seals that set. Credit-by-work in production is `crypto/share_batch.js`, not the in-memory map in `crypto/share_dag.js`.
- R156, fold many shares into one claim. Section F.
- R154, recursive block proof. An open planning job. This plan does not depend on that unmerged branch. Section F.
- R160, stem-phase solo-share relay. A solo share still on the stem is not an input to the template. Section E.
- R137, dynamic levy. `crypto/levy.js` `nextBaseFee` and `splitLevy`.
- R97, block size. Caps in `crypto/block_budget.js`. The live Flow send is the C-708 shape, three hidden outputs plus one decoy, not the retired two-output count. Section B.
- R72, pool login unlinked from payout. The share binds `note_commit`, not the login.
- R28, BluNotes DAG. Finished on `grok/r28-blunotes-dag` at `cd0cdca`, not merged. The published page shows the DAG. It is not the template builder.
- R71, Dandelion++ timing. `node/src/p2p.js` and the stem pool in `node/src/store.js`. Section E.

## A. Today at defc0108

Symbol lines in this section were re-read at `191b1b15`, after combined-1120 landed. A figure that moved is the figure in that tree. The heading stays the first read.

Three builders run. The pool chooses the coinbase inputs and can strip user transactions. The node turns those inputs plus its public mempool into a header. The bundled miner searches a nonce on the header it was given. Two honest miners do not build the same block.

### Pool

`pool/src/pool.js` `issueJob` (line 4767) is the pool path. Solo never reaches it.

`issueJob` refuses a job when the reserve pin fails, when the sidecar is ahead, or when the lag-1 share proofs are still cold. It keeps the live `jobId` when the parent is unchanged and `mempoolDrifted()` is false. A share-bits change rewrites bits on that same job. The previous job stays inside the share grace window.

When it does build, it chooses the body:

- Payees are filtered by `certifiedTemplateInputs`. Lag-1, spill, and pot rows that fail the mine-base check are counted and dropped (`template_uncertified`). Their work is not paid in this block.
- Pot split is `potRoundShares`: 99% proportional to this round's hashers, 1% to the fee wallet. `POOL_FEE_BPS` is 100 (`crypto/asert.js`, line 161). `POOL_FEE_MAX_BPS` is 200 (line 163). Parent carry is not charged a fee a second time. The fee identity must match or no job is issued.
- `finderDest` passed to the node is empty. `aimFinderJob` (line 5196) later rebuilds the coinbase for the dest of the connection that will hash the header (`templateForFinder` in `node/src/chain.js`, line 1342). `deliverAimedJob` (line 5149) writes that aimed job to those sockets. Two connections can hash two merkle roots.
- User transactions can be removed. `buildOnce(true)` stashes every non-coinbase mempool row, calls `store.template`, then puts them back. `finderHoldReason` does this when finder rows pay one dest with no live session, and `finderHoldStep` can do it on a fair-hold count. The issued job then has no user transactions (`finder_payee_absent_hold`).
- The hasher dest is `templateHasherDest` (line 516), else an unclaimed finder dest. A fee dest is never that name.
- The share batch passed into the node is `lag1Paid` (`pool/src/pool.js`, line 4970). `hashSpill` is `certifiedIn.spill` (line 4971). `lag1Paid` is `certifiedIn.lag1Shares` (line 4884). `rollOpenRound` (line 4507) runs after a new tip exists. It calls `splitDeferWindow` on `ctx.parentHeader` and the prior header (line 4513) and sets `lag1Shares = split.seal` (line 4519). `splitDeferWindow` (`crypto/share_batch.js`, line 788) puts prior-header rows in the seal first and parent-header rows in what remains. Fresh overflow is `carry`, still eligible later. Expiring overflow is `owe`, and the witness helper says rows past that batch are not a second unpaid file. Those lists are chosen after the parent header exists. They are not a field inside the parent. `noteSealSuccess` reads `store.tip()?.hashSpill` (line 4466) only to release spill works. That read is not the next template's spill argument.

`wireJob` (line 1622) sends the job to the miner with `shareBind: 'dest'` and the sealed header bits. It does not send the transaction list. `sealFoundShare` (line 4574) accepts `jobId`, `nonce`, and the claimed hash, and seals the header the pool still holds for that job.

What the pool chooses freely: the payee set, the pot split, the fee dest, whether user transactions are in the block, which finder dest a given connection's header pays, and which proven shares go into `lag1Paid` after the parent header exists. What it does not choose: the miner's nonce.

### Node

`node/src/store.js` `template` (line 7140) is the entry both the pool and solo call.

It sets height from the tip, then `templateStampMs` (`crypto/asert.js`, line 977) through `nextStampMs` (`node/src/store.js`, line 1559). That function is marked pool policy, not consensus. The stamp is wall time, never before the parent, never past the median-time-past future cap. Two nodes with different clocks write different timestamps. `retarget` then sets header bits from that stamp. Caller bits are ignored, so a private easier target cannot undercut the header.

Public mempool selection is `selectBodyIndexes` (`crypto/block_budget.js`, line 398), then an admit walk in that index order. `template` calls it at line 7170.

- Order is higher fee per verify-weight first. The cross-multiply is `fee * otherWeight` (`crypto/block_budget.js`, lines 421-425). Equal rates break on mempool index, which is arrival order on that node.
- Caps: `MAX_BLOCK_VERIFY_WEIGHT` 36000, `B_MAX` 9659016 bytes, `MAX_BLOCK_RESERVE_TXS` 32, plus vault-claim and leaf-vote caps. `MEMPOOL_MAX` is 4096 (`crypto/mempool.js`, line 23).
- Reserve rows are also skipped when the walk passes `TEMPLATE_BUDGET_MS` (1000 ms, `crypto/block_budget.js`, line 54) measured with `performance.now()`. The admit walk skips at lines 7278-7281. `selectBodyIndexes` also skips at line 437. A slow node can omit a reserve transaction a fast node includes. That skip is not a function of the mempool.
- The walk admits through `admitMempool`. Rows that fail a permanent check are dropped. Immature or over-cap rows stay in the pool.
- The stem pool is not an input. `node/src/store.js` (lines 6821-6824) keeps Dandelion++ stem rows out of `mempool`. No template, listing, or RPC reads a stem row before fluff.

`buildTemplate` (`node/src/chain.js`, line 1651) is deterministic given its arguments.

- It drops coinbase and rejected note or fee transactions from the caller list.
- Share seats come from `sharesForTemplate` (line 1622). That function calls `splitDeferWindow` (`crypto/share_batch.js`, line 788) and returns that `seal` when the window has a row. It calls `selectBlockShares` (`crypto/share_batch.js`, line 401) at `MAX_SHARES_PER_BLOCK` (65536) when the window is empty, and again for claimed stale slots that still fit. The seat cap calls `payeeCapLive` (`crypto/block_budget.js`, line 153) from `shareSelectionNoteCap` (`crypto/share_batch.js`, line 254). `PAYEE_CAP_NORMAL` is 470. `payeeCapNormal` returns `min(470, floor(C_MAX / rowBytes))`. `payeeCapLive` returns that normal ceiling only when the frame is at least `FRAME_MIN` (20254957). Below that it returns `min(normal, payeeCapFallback(frame))`. The comment on `coinbaseOutputCap` (lines 136-139) states the 8 MiB frame as 158 live payees, plus 3 extra notes, plus 8 vault rows (169). The default frame is the 8 MiB IPC frame, and the comment at lines 147-151 says both that frame and the 16 MiB P2P frame fall under 470, so `payeeCapLive()` stays on the fallback. 470 is the normal ceiling. 158 is the live count that comment gives for the 8 MiB frame. They are not the same cap. Two seats per note when the hash bonus is on, one when it is off. Over the live cap or the count cap, the next share goes to the `noteCommit` with the highest work per kept share. Equal averages break on `noteCommit` order.
- Spill rows are a separate batch, capped the same way, and are not payees (`payeeCap: false` on that path).
- `coinbaseTx` pays the seated shares, the pot, and the levy. `splitLevy` (`crypto/levy.js`, line 171) gives the finder `FEE_SPLIT_FINDER_BPS` (10000) and the reserve the rest (`FEE_SPLIT_RESERVE_BPS` is 0, `crypto/asert.js`, lines 428-429), so the whole levy is the finder side today. A broken payee can evict and rebuild once (`coinbase_share_evict`).
- The header is `encodeHeader`: version, parent, merkle of `[coinbase, ...txs]`, continuity root of the dual tree, the stamp, bits, nonce `0`, and `nextBaseFee` from the parent base fee and parent weight.
- The return carries the header, the body, the seated `shareBatch`, spill, and `levyBind` (finder nanos, reserve nanos, pool dest, fee dest).

`shareBatch` and `hashSpill` enter `buildTemplate` as arguments. Lines 1708-1789 seat the caller batch, bind the caller spill, and pass both into `coinbaseTx`. The header hash covers that coinbase. The function does not fill either array from shares found while the nonce is searched.

At the `template` call site (`node/src/store.js`, lines 7351-7352) an omitted `shareBatch` becomes `t.nextShareBatch` when that array exists, and otherwise `[]`. An omitted `hashSpill` becomes `[]`. The call does not read `t.hashSpill`. The same function reads `t.nextShareBatch` length at line 7168, for the coinbase weight handed to `selectBodyIndexes`. A search of this tree finds `nextShareBatch` only as those reads. Nothing assigns it, so the solo fallback is empty.

`submitHeader` (line 7409) copies `rec.tpl.txs`, `rec.tpl.shareBatch`, and `rec.tpl.hashSpill` (lines 7423-7426) and writes the nonce. It does not call `selectBlockShares`. Shares found while hashing stay out of those arrays.

`publicJob` (`node/src/chain.js`, line 4668) is what miners see: `jobId`, height, version, parent, merkle root, continuity root, timestamp, bits, share bits, block bits, the header hex, nonce `"0"`, base fee, and the coinbase leaf id. `jobId` is `shear-<height>-<boot>-<seq>` with a 4-byte random boot (`node/src/store.js`, line 6818 for the boot, line 7401 for the id). The same body in two processes gets two job ids. The job id is not a template commitment.

Solo uses the same `template`. `node/src/solo_stratum.js` `issueJob` (line 520) ignores its `shareBits` argument. `issueFor` (line 507) calls `store.template` with the payee, that stream's share bits, and `now`. No pot rows, no share batch, no fee dest, no spill. The omitted batch and the omitted spill take the empty fallbacks at lines 7351-7352. `soloWireJob` (line 71) sets `shareBind: 'dest'`. `evaluateSoloSubmit` (line 106) sets the nonce on the stored header, recomputes ShearHash, checks block bits on that hash, and checks share bits on `destBoundShareHash(hash, noteCommit)` (`crypto/share_batch.js`, line 34). A share-bits hit does not append. A block-bits hit uses `submitHeader`. The miner does not supply a transaction list.

### Bundled miner

`miner/src/shear_miner.c` `send_submit` (line 340) sends `jobId`, `nonce`, `hashes`, and `hashrate`. It does not send a header hash, a transaction list, or a coinbase.

`sheark-miner/src/sheark_miner.c` `send_submit` (line 992) sends `jobId`, `nonce`, the header hash, and the header it hashed. `sheark-miner/src/job_bits.h` `shear_job_widths` refuses a job with no positive share bits or no positive block bits. The miner stamps a nonce into the header from the job. A new `jobId` is a new search. A restamp of the same `jobId` is a new header on that id.

This plan does not edit those miner sources. They already treat the body as given.

### What each miner chooses today

The miner chooses the nonce. The low 56 bits are the search (`SHARE_NONCE_TARGET_SHIFT` 56). The high byte is the credited share width (`specs/share-v5.md`: `SHARE_CREDIT=nonce-hi-le`). The miner also chooses which offered job to work. On the pool, that job may already be an aimed finder header, so the choice of connection selects a merkle root the pool built.

The miner does not choose the transaction list, the share batch, the levy split, or the timestamp. The pool does, on the pool path, including `lag1Paid` chosen after the parent header exists. On the solo path the node does, from its public mempool and from the empty share fallback. A pool and a solo node therefore build different coinbases from the same parent. Arrival order and the 1000 ms reserve skip mean the same public set can still produce two user-transaction lists. `submitHeader` copies the stored batch and does not rewrite it.

`specs/share-v5.md` states the wire share as `note_commit || nonce_u64le || lz_u8 || view_tag?`. The same note says the miner still submits header, digest, and nonce. That sentence is the spec text. It is not what `miner/src/shear_miner.c` `send_submit` sends. The bundled miner sends `jobId`, `nonce`, `hashes`, and `hashrate`, and it does not send a header hash. An implementer follows the code, not that spec sentence. The job header is the frozen 128-byte ShearHash-v3 template. Lag-1 means block N mints for proven floor shares of the parent open-round job.

## B. The canonical rule

Code lines in this section were re-read at `191b1b15`. The rule is unchanged.

One pure function builds the body. Every honest node that has the same inputs gets the same bytes.

The body has two parts. The canonical part is the ordered user transactions and the share seats. The template id names it. The finder's part is what only the miner hashing this header can supply: the finder dest of this block's coinbase, a pool-fee dest when that miner's pool takes a fee, the stamp, the bits that follow from the stamp, and the nonce. The template id does not name the finder's part. Two honest miners agree on the canonical part. Their headers differ only in the finder's part.

### Inputs

1. Parent block. Header, coinbase (owed hash rows, carry, mine registry), and the book named by the parent. No book, no template, which is already the rule in `buildTemplate`.
2. One frozen share field: the parent's `nextShareSeats`. The child builder and the child checker read that field. It is committed inside `buildTemplate` before `encodeHeader`, and `submitHeader` copies the stored value. `shareBatch` is this block's coinbase pay input, already passed into `coinbaseTx` at lines 1708-1789, so it is inside the header hash before any share of this template exists. `submitHeader` copies it at lines 7423-7426 and does not replace it. `hashSpill`, when the caller omits it, is `[]` at line 7352. `nextShareBatch` is only read at lines 7168 and 7351 and is never assigned in this tree. The in-memory `addShare` keys by `noteCommit` and drops a second nonce for the same commit. It is not the seat source.
3. Public mempool only. Stem rows stay out. The function never reads stem length.
4. Fees and levy. User-transaction levy stays `max(FLOOR, ceil(weight × RATE))` with the existing 0.001 SHE ceiling (`crypto/levy.js`). Header `baseFee` stays `nextBaseFee(parentBase, parentWeight)`. `splitLevy` stays the finder/reserve split already in the book. The finder-fee note pays an explicit finder dest: the dest of the miner that hashes this header, which is what `resolveFinderPay` (`node/src/chain.js`, line 1102) already means by an explicit dest. It is this block's field. It is never read from the parent, because a dest frozen in the parent is the previous finder's and `LEVY_SPLIT=100-finder-work` (`specs/law.md`) pays the miner who found this block. With no finder named, the note is held at the unclaimed dest, as today. Pool fee, if the owner keeps one, is a single output at `POOL_FEE_BPS` and at or under `POOL_FEE_MAX_BPS`. Its dest is the operator's configured dest. That dest is not a consensus constant and is not committed in the parent. The check bounds the fee. It does not name who is paid it.
5. Size limits. The same caps `selectBodyIndexes` and `blockBudget` already enforce: verify weight, `B_MAX`, reserve count, claim count, leaf-vote count, payee cap, coinbase bytes `C_MAX`. The live Flow send shape stays the C-708 rule in `crypto/block_budget.js` (lines 28-29): three hidden outputs plus one decoy. The retired two-output count is not what this tree enforces. This plan does not change that shape.
6. Time. The stamp is wall time inside the window the block check already enforces: later than the parent's timestamp, and not past the median-time-past of the last `MTP_WINDOW` (11) headers plus `MTP_FUTURE_MS` (2 hours). `templateStampMs` (`crypto/asert.js`, line 977) already returns a stamp inside that window. The stamp is not a function of the parent. It belongs to the finder's part and is not in the template id. Header bits come from `retarget` at that stamp, as today. A stamp of parent plus 1 ms is not used. `specs/consensus.md` sets the child's bits from the genesis anchor and this block's own timestamp, toward 90 s. A stamp that moves 1 ms a block reads every block as found about 90 s early, and the bits climb without limit. Two clocks give two stamps, and two bit values a hair apart. Both are valid today and stay valid. Neither changes a transaction or a seat.

### Selection and ordering

User transactions, after the filters `buildTemplate` already applies (no coinbase, no rejected note or fee field):

1. Rank by fee per verify-weight, the same cross-multiply as `selectBodyIndexes`.
2. Tie-break by `txBodyKey`, bytewise, lower first. Mempool index is not a tie-break. Arrival order is not a tie-break. The sender-chosen `tx.id` is not a tie-break. `txIdOf` (`node/src/store.js`, line 282) returns that label. `txBodyKey` (`crypto/mempool.js`, line 90) is the digest the mempool already computes over the sealed compact form. Outside a withdraw the label is removed before that digest, and two bodies can carry one label.
3. Walk that order. Take a transaction when it fits the weight, byte, reserve, claim, and leaf-vote caps. Do not stop because a timer fired. `TEMPLATE_BUDGET_MS` may still bound how long a node spends building, and a node that stops early must not publish that partial body as canonical. It keeps the previous canonical id until it finishes the full walk.
4. For a child template the walk has already happened. The checker uses `nextTxids` and does not walk the live mempool. The walk above is what the sealer runs, once, over the public mempool, when it commits the ordered `txBodyKey` list as `nextTxids`. The input of that walk is the public rows. `store.template` must hand those rows to the pure function. It must not hand the shorter list left by `selectBodyIndexes` and the reserve timer.

Share seats. One field, committed before the header hash, used by the sealer and by the checker.

1. The block being built pays `parent.nextShareSeats`. That array was written when the parent template was built, before the parent header was hashed. The checker reads `parent.nextShareSeats` only. It does not read `parent.shareBatch`, `parent.hashSpill`, `parent.nextShareBatch`, the live blue set, or a fresh `lag1Paid`.
2. In that same `buildTemplate`, before its own `encodeHeader`, the block commits its own `nextShareSeats`. The candidate rows are the ones `rollOpenRound` already knows once the parent exists: `splitDeferWindow` against the parent header and the prior header (`crypto/share_batch.js`, line 788), and the committed array is that function's `seal`. Expiring rows (prior header) fill the count cap first. Fresh rows (parent header) fill what remains. `sortShares` orders the committed array by `(noteCommit, nonce)`. `submitHeader` copies the stored field. It does not call `selectBlockShares` or `splitDeferWindow`.
3. The child `hashSpill` is `[]`. The child does not read `parent.hashSpill`. Today's pool passes `certifiedIn.spill` at line 4971. The canonical coinbase does not. Fresh overflow stays `carry` under `splitDeferWindow` and can enter a later block's `nextShareSeats` when that later template is built, before that later header is hashed. Expiring overflow stays out of `seal`, as it does today. It is not a second committed array. Rows past the witness batch stay lost under the comment on `partitionSpillRows` (lines 825-828). This plan does not open a new pay path for them.
4. `lag1MissingProof` (`pool/src/pool.js`, line 4481) still returns no job while a committed row has no proof. That is a local wait. The node must not publish a body that drops the cold rows. When the proofs are warm, the body is the body the parent committed.
5. A missing mine certificate does not delete a row from `nextShareSeats`. A node that cannot certify a payee refuses to mine. It does not emit a different template id. Dropping the row is how `issueJob` builds a non-canonical body today.
6. A share found while hashing block N proves against block N. It is absent from block N. Block N's `shareBatch` and block N's `nextShareSeats` are both fixed before that search starts. When block N+1 is built, the share is a parent-header row of `splitDeferWindow` if the builder holds it, and it can be written into block N+1's `nextShareSeats` before block N+1's header is hashed. Block N+2 pays that field. Today block N+1 would have paid it, because `issueJob` passes `lag1Paid` as the pay batch after block N exists. The rule moves that pay one block later. `soleMint` still rejects paying one hash twice, so `nextShareSeats` is not a copy of this block's `shareBatch`. The move is consensus. It rides the single R14 pin and needs the owner's GO. There is no second DAG. Credit stays `selectBlockShares`, `retainedUnitsByCommit`, and `unitsForShare`, through the existing `splitDeferWindow` seat. `addShare` is not the ledger. Share fluff of 1000 to 3000 ms (`crypto/share_dag.js`, lines 10-12) updates the DAG. It does not update a field already hashed.

Coinbase:

1. One pay set for every miner. Pot and hash-bonus notes come from the frozen share set and the existing owed-hash drain (`HASH_OWED_DRAIN_NUM` / `HASH_OWED_DRAIN_DEN`, dust fold, overflow total). `soleMint` still rejects paying the same hash nanos on the pull book and on the leaves.
2. Finder nanos and reserve nanos come from `splitLevy` of the levy the selected user transactions actually pay. The amounts are the same for every miner. The dest of the finder-fee note is the explicit finder dest of the miner hashing this header. That dest, and the dest of a pool-fee output where there is one, are the only coinbase fields that differ between two honest miners on one template id. They change the merkle root. They do not change the transactions, their order, or the seats. A pool-fee output takes `POOL_FEE_BPS` of the pot before the split, as today, so pot amounts under a pool that takes a fee differ from a solo block by that fee. D6 keeps that open.
3. Merkle, continuity root, and FS-1 `jroot` are computed exactly as `buildTemplate` computes them once the body and the coinbase are fixed.

Output of the function: the ordered body, the coinbase with the finder's part left open, and a template id. Given a finder's part, it also returns the 128-byte header with nonce 0. The parent coinbase carries the preimage a peer needs, not the header.

- `nextTxids` is the ordered list of `txBodyKey` digests for the user transactions. A peer fetches the body whose recomputed `txBodyKey` equals that digest. The sender-chosen `tx.id` does not name the body. The list is what names the transactions. The template root does not.
- The frozen share field is the parent's `nextShareSeats`. The child coinbase pays that array. The child share record does not carry the array.
- `nextTemplateRoot` is SHA-256 under domain separation `shear-template-id-v1`. It is not a hash of the nonce-0 header, and hashing the header does not produce it. The preimage is, in order: the UTF-8 domain string, one version byte (`0x01`), the 32-byte parent block hash, the canonical bytes of `nextTxids`, and the canonical bytes of `nextShareSeats`. Canonical `nextTxids` bytes are a little-endian 32-bit count, then each `txBodyKey` as 32 raw bytes in the committed order. The preimage does not store the hex text and does not store `tx.id`. Canonical seat bytes are a little-endian 32-bit count of `nextShareSeats`, then each share in `sortShares` order as `note_commit` (32) || `nonce` u64le (8) || `lz` u8, where `lz` is the credited-bits byte v5 already stores (the high byte of the nonce). One array. The view tag is not in the preimage. `shareBatch` bytes and `hashSpill` bytes are not in the preimage. The version byte is in the preimage so a later hash change is a version bump on the R14 pin. The root names this preimage. It does not replace `nextTxids`, and a peer who has only the root cannot name a transaction or rebuild the header. The finder dest, a pool-fee dest, the stamp, and the bits are not in the preimage.

Deriving the 128-byte nonce-0 header uses the parent, the named bodies, and a finder's part: a finder dest, a pool-fee dest if there is one, and a stamp. It does not use the root as a preimage, and it does not use the live blue set:

1. Fetch each body whose `txBodyKey` equals the named digest. Recompute `txBodyKey` on the fetched bytes. A mismatch is a failed fetch. The same digest is the same sealed compact form.
2. Build one coinbase whose pay seats are the parent's `nextShareSeats`, whose `hashSpill` is empty, and whose levy is the levy those fetched bodies pay. Do not call `selectBlockShares` or `splitDeferWindow` on a later set. Do not read the parent's `shareBatch` or the parent's `hashSpill`. The finder-fee note pays the finder dest given. A pool-fee output, when one is given, pays that dest at `POOL_FEE_BPS`. Neither dest is read from the parent.
3. The stamp is the one given. It is later than the parent's timestamp and not past the median-time-past future cap, or the derivation fails. Bits are `retarget` at that stamp. `baseFee` is `nextBaseFee` of the parent base fee and the parent weight.
4. Merkle, continuity root, and FS-1 `jroot` are `buildTemplate`'s functions of that coinbase and those bodies.
5. `encodeHeader` as `buildTemplate` calls it: version, parent hash, merkle root, continuity root, that stamp, those bits, nonce 0, that base fee.

A peer with the parent, `nextTxids`, and the bodies those digests name can run these five steps. Two such peers, given the same finder's part, get the same 128-byte header. Changing the nonce, the stamp, the finder dest, or a pool-fee dest changes the header and does not change `nextTemplateRoot`.

### How a node checks a block or a share

Block. Read `nextTxids` and the frozen share set from the parent. Fetch any named body that is not already held. Run the five derivation steps above. Do not read the live blue set. Do not re-rank the transactions. Do not hash the header and call that hash the template root. The finder's part is read from the block itself: the finder dest and any pool-fee dest from its coinbase, the stamp from its header. The stamp passes the existing time check. The block header matches the header derived with that part in every field except the nonce, so its bits are `retarget` at its own stamp. The finder dest passes the checks `resolveFinderPay` applies today. Each user transaction, in order, recomputes to the `txBodyKey` in `nextTxids`. A sender-chosen `tx.id` match is not that check. `nextTemplateRoot` matches SHA-256 of the preimage above. The nonce meets the block target. A mismatch is a consensus failure, same class as a bad merkle. The check does not trust the job id.

Share. The share names a template id, a `note_commit`, a nonce, and the finder's part of the header it hashed: the stamp, the finder dest, and a pool-fee dest when there is one. The finder dest is the dest `note_commit` commits to. The node resolves the id to the parent's `nextTemplateRoot`, or to the parent's fallback id once its wait has passed, and derives the header with that part. The header used for the hash is that derived header with the share's nonce written in. ShearHash of that header, then `destBoundShareHash` with the `note_commit`, must meet the share target the share's credited bits claim. The high nonce byte must equal those bits, which is the v5 rule. An id the node does not recognise is rejected before the hash. A stamp outside the time window is rejected before the hash. A header whose transactions or seats differ is a different id and fails the lookup.

The node caches the canonical part once per parent, and one derived header for each finder's part it has seen on that id. The first share of a miner at a stamp costs one finder-fee note, one coinbase id, the merkle path of the coinbase leaf, and one `retarget`. A further share on that header is a nonce write, one ShearHash, one SHA-256 binding, and a target compare. A node may bound the headers it keeps per `note_commit`. The cache is filled by the five derivation steps. It is not filled from the template id, and it is not filled by hashing the header.

### Disagreement and convergence

The public mempool is not consensus. Two nodes can hold different public sets for as long as a transaction is still spreading.

Recommended handling: the parent commits the child body before its own header is hashed. The parent coinbase carries `nextTxids`, `nextTemplateRoot`, and `nextShareSeats`. The child pays `parent.nextShareSeats`. Two nodes that have the parent derive the same seats from that field and do not gather `lag1Paid`. The child block is valid when it rebuilds to that preimage. A node that lacks a named transaction fetches the body whose recomputed `txBodyKey` equals the digest in `nextTxids`. It does not rebuild a rival template from its own mempool or from a share that arrived later.

Consequences:

- Honest miners who have the parent and the bodies named by `nextTxids` derive the same body and the same template id. Their headers differ only in the finder's part. That is parent propagation plus fetch of those `txBodyKey` digests. It is not mempool equality, and it is not equality of the live blue set.
- A transaction that becomes public after the parent is sealed is absent from `nextTxids`. It waits for the following template. Inclusion delay is one block.
- A share that proves only after a header is hashed is absent from that block's `nextShareSeats`. It is never written into a sealed block. If the builder of a later template holds it, and `splitDeferWindow` still seats it against that later parent and prior header, it enters that later block's `nextShareSeats` before that later header is hashed. Fresh overflow already works this way as `carry`. The following block pays the field.
- A finder cannot swap the child body after the parent is sealed. The body-key list and `nextShareSeats` are on the parent. The child has one other valid body, the fallback below, and no third.
- During construction of block N, the sealer's public mempool becomes `nextTxids`. The seal list of shares already proven against block N-1 and block N-2 becomes block N's `nextShareSeats`. Both are written before block N's header is hashed. Other nodes do not need to have held that mempool, or that share list, in advance. They need block N and the named bodies. Two builders that hold different public sets commit different roots. The block that lands is the one later children read. The share DAG does not store a second mempool.

Until that preimage is in the parent, shares of the next block are not canonical yet. Miners keep hashing the previous canonical id. A share on an id that was never the parent's `nextTemplateRoot`, or its fallback id after the wait, is not blue.

Alternate rules are in D2. They are not the recommendation.

### When the committed list cannot be met

The parent names bodies by digest. Consensus cannot check that anyone can fetch them. A sealer can commit the digest of a body it never serves. A committed body can also stop admitting at the child height. Without a rule, one such parent stalls every child.

Recommended fallback. There is one, and it is bounded:

1. A child has exactly two valid bodies. The full body is every transaction in `nextTxids`, in that order. The fallback body has no user transaction. No prefix, no subset, and no substitute is valid.
2. Both bodies pay `parent.nextShareSeats`. The seats are in the parent in full, so they can always be met. They are never dropped by the fallback.
3. The fallback template id is the same preimage with an empty `nextTxids` (count 0). It needs no new field and no second hash layout. A node holds both ids for a parent.
4. The gate, if the owner keeps one. As first drafted, the fallback is valid only when the child's header stamp is at least `FALLBACK_AFTER_MS` later than the parent's stamp, and before that a share or a block on the fallback id is invalid. The research for D8 (`r163-d8-fallback-research.md`) recommends no gate: the fallback is valid at any stamp the full body would be. If a gate is kept it recommends 90 seconds, not the 180 seconds first drafted. D8 holds the choice. Where this document says "after the wait", read it for a design that keeps a gate. The stamp is the header's own, so the gate is checked from the header and the parent alone. The gate compares two stamps. It does not measure time that has passed: see what bounds the fallback, below.
5. A fallback block commits its own `nextTxids` like any block. A transaction the parent named and nobody could include is ranked again by that walk if it is public. It loses one block of inclusion and nothing else.
6. A named body that fails admit against the child's state makes the full body invalid. The fallback is then the only valid child, after the same wait where a gate is kept. There is no faster path for that case, because a node that lacks the body cannot tell the two cases apart.

What bounds it, and what does not. Consensus bounds the fallback in count. A parent has at most two template ids. A withheld list costs at most one empty block, and the withholder has to find a block for each list it commits.

Consensus does not bound the fallback in time. The time check a replaying node applies allows a stamp up to the median-time-past plus `MTP_FUTURE_MS` (2 hours). With a 180 second gate, a finder can write parent plus 180 seconds into the header the moment the parent arrives, without waiting, and the gate passes. `FALLBACK_AFTER_MS` is therefore not a delay under consensus. It only fixes the smallest stamp a fallback header may carry.

A later stamp also eases the work. The child's bits come from `retarget` at the child's own stamp, with a 2 hour half-life (`ASERT_TAU_MS`). A stamp 90 seconds past the schedule lowers the target work by about 0.9 percent. A stamp at the 2 hour cap halves it. That easing exists today for any block, and the next block's stamp must still be later, so the chain's clock pays it back. The fallback gives a finder a reason to use it.

What does slow it today is local policy, not consensus. A node that checks a header as it arrives refuses a stamp more than `HEADER_AHEAD_MS` (15 seconds, `crypto/asert.js`, line 136) ahead of its own clock (`node/src/chain.js`, line 2647). Among nodes that keep that rule, a fallback stamped parent plus 180 seconds is not accepted until about 165 seconds of wall time after the parent's stamp. A replay does not apply that rule, and a miner with enough of the hash to build on its own blocks does not need it.

The one cost that always applies: a miner who takes the fallback gives up the levy of the full body, and the whole levy is the finder side today. D8 asks for the decision, with these limits stated. The figures behind it are in `r163-d8-fallback-research.md`.

Share-DAG disagreement is separate. Blue membership is a sorted set. Two nodes that have the same shares compute the same blue set. Share-DAG stem timing is its own timer (`SHARE_STEM_MAX_HOPS` 3, fluff 1000 to 3000 ms) and is not the payment stem. A share still inside that stem is absent from other nodes' blue sets. Those nodes agree on membership once the share has fluffed. Membership after the parent does not rewrite the template the parent already named. R160's relay must not feed a stem-phase solo share into the frozen set of a template that is already issued.

Payment mempool timing is the R71 embargo: epoch 10 minutes plus up to 30 seconds, two stem edges, fluff probability 0.20, embargo mean 39 seconds (`node/src/p2p.js`). That delay affects which transactions exist to be committed into the next parent. It does not fork a template that is already committed.

## C. Share format

Code lines in this section were re-read at `191b1b15`. The record in this section is unchanged.

### What the share carries

A canonical share record is:

- template id, 32 bytes, version byte included in the preimage
- `note_commit`, 32 bytes, the existing `SHA256("shear-note-commit-v1" || dest20)` or the explicit 32-byte field
- nonce, 8 bytes, little-endian, high byte still the credited width
- the finder's part of the header it hashed: the stamp, 8 bytes, little-endian milliseconds, and the finder dest behind `note_commit`, 20 bytes (`dest20`). A pool-fee dest, 20 bytes, is added only when the miner's pool takes a fee

Optional `view_tag` stays optional and is not part of the template id. No transaction list, no merkle branch, no coinbase, no login, no job id.

The first three fields name the work in 72 bytes. The whole record is 100 bytes, 120 with a pool-fee dest, and one more with a view tag. A node other than the issuing pool needs the finder's part to rebuild the header. A pool that checks its own shares already holds it for the `jobId` and does not need it on its own wire. `miner/src/shear_miner.c` `send_submit` (line 340) sends `jobId`, `nonce`, `hashes`, and `hashrate`. It does not send a 32-byte header hash. That submit stays as it is. The pool binds that `jobId` and nonce to the template it issued. `sheark-miner/src/sheark_miner.c` `send_submit` (line 992) also sends a header hash and the header it hashed. This plan does not edit that source, and the consensus record does not require that hash. Solo recomputes ShearHash in `evaluateSoloSubmit` and checks a claimed digest only when the caller sent one. The bundled miner is not that caller. The job id remains a session handle (`publicJob`) and is not the commitment.

The 128-byte header is not stored in the share and cannot be derived from the template id alone. A node derives it by the five steps in section B: the parent block (including its committed `nextShareSeats`), the bodies whose `txBodyKey` digests are `nextTxids`, the share's finder part (stamp, finder dest, pool-fee dest), `retarget` at that stamp, and `nextBaseFee`. It then writes the share nonce. A share that still carries a raw header is a transport choice. It is not part of the consensus record, and the header must match the derived header.

### Verification

1. Resolve the template id against the parent's `nextTemplateRoot`, or against the parent's fallback id when the share's stamp is past the wait. Any other id fails closed.
2. Check the stamp against the time window, and that `note_commit` commits to the finder dest. Derive or look up the header for that finder's part and write the nonce in. Reject a bad nonce encoding before hashing.
3. ShearHash the header. The claimed digest, when present, must equal it (the solo check already does this).
4. `destBoundShareHash` with the share's `note_commit` must meet the target for the credited bits. The high nonce byte must equal those bits.
5. Duplicate `(note_commit, nonce)` on the same template id is `dup_share`, as v5 states.

Cost to reject a share with an unknown or non-canonical id: a map lookup, no ShearHash. Cost to reject a wrong nonce: one ShearHash and one SHA-256. Cost to build the template: one run of the pure function per parent, the same class of work `store.template` already does, without the 1000 ms reserve skip, plus one coinbase leaf and its merkle path for each finder's part. A bad share is cheaper to reject than to build.

### R152 credit-by-work and the caps

Credit stays by proven units per `noteCommit`. `unitsForShare` is `2^bits` for bits at or above `SHARE_FLOOR_BITS` (8), and the unit cap is `MAX_HASH_UNITS_PER_BLOCK` (`2^28`). `retainedUnitsByCommit` and `selectBlockShares` stay the credit law. `sealShareDag` still pays each blue id once: spine pot plus hash nanos, once. `soleMint` still rejects a double pay.

The caps do not move:

- `MAX_SHARES_PER_BLOCK` 65536
- `MAX_HASH_UNITS_PER_BLOCK` 2^28
- `payeeCapLive()` is the seat cap the selection calls. On the default 8 MiB frame it stays on the fallback. The `coinbaseOutputCap` comment (`crypto/block_budget.js`, lines 136-139) states that frame as 158 live payees. `PAYEE_CAP_NORMAL` 470 is the ceiling returned only when the frame is at least `FRAME_MIN` (20254957, line 75). The live cap and the normal ceiling are separate. Two rows per seated note when the hash bonus is on
- `HASH_OWED_MAX_ENTRIES` equal to the share count cap
- hash-credit width at most `shareCreditMaxBits` (28 at the current unit cap)

Canonical bodies do not create room for more payees. A candidate list larger than the caps is seated by `splitDeferWindow`, which already calls the work rule. Rows that lose the fresh seat stay `carry` and can be seated on a later template before that later header is hashed. Expiring overflow stays out of `seal`. The child `hashSpill` is `[]`, so the pool's spill witness leaves the canonical coinbase. `specs/share-v5.md` still records a full credit this block saw and did not pay as an owed `noteCommit` (`HASH_OWED`), paid once by a later producer. A share the builder never held is not that owed row. Nothing is paid by rewriting a sealed template.

`addShare` in `crypto/share_dag.js` must not become the credit ledger. It collapses two nonces that share a `noteCommit`. The implementer keeps credit on the share batch, keyed by `(note_commit, nonce)` for identity and by `noteCommit` for the payee seat.

## D. Censorship and fairness

Re-read at `191b1b15`. `selectBodyIndexes` still ties equal fees on mempool index (`crypto/block_budget.js`, line 425). `aimFinderJob` is `pool/src/pool.js` line 5196. It changes the merkle through `templateForFinder` (`node/src/chain.js`, line 1342). `MEMPOOL_MAX` is 4096 (`crypto/mempool.js`, line 23). `FEE_SPLIT_RESERVE_BPS` is 0 (`crypto/asert.js`, line 429). `wireJob` (`pool/src/pool.js`, line 1622) still sends no transaction list.

### What canonical contents take away

Today a pool can exclude or reorder user transactions without the miner's consent: `holdBody` mines an empty user set, `selectBodyIndexes` order depends on local arrival, and `aimFinderJob` gives each connection its own coinbase. A miner cannot put a transaction in, and cannot see the list in `wireJob`. Solo is fairer only because there is no operator. The solo node still uses local arrival order and local wall time.

A canonical body removes that discretion after the commit, and only after it. For the transactions the parent committed, every miner hashes the same list in the same order, or the empty fallback once its wait has passed. Nobody can take one committed transaction out and keep the rest. The pool cannot drop a committed seat and still emit the canonical id. A per-socket finder dest stays, as the finder's part: it changes who is paid the finder-fee note and nothing else in the body. The miner's remaining choices are the nonce, the stamp inside the time window, and which of their own dests the share and the finder-fee note pay.

What consensus cannot enforce. The public mempool is not consensus, so no check can say which transactions a sealer saw. The finder of block N decides what goes into block N's `nextTxids`, and can leave a transaction out before committing. `specs/law.md` already says this of work: inclusion of a hasher in `shareBatch` is the finder's, like transactions. The child check can enforce the order of the committed list (fee per weight, then `txBodyKey`), the caps, that each named body admits, and that the child is that list or the fallback. It cannot enforce that the list is complete. The same holds for `nextShareSeats`: the check enforces the seat rule over the rows the sealer committed, not that the sealer committed every share it held. A transaction left out is delayed for as long as finders who leave it out keep finding blocks. The next finder who does not leave it out commits it. This design narrows the choice to the commit step and leaves the committed list public. It does not end censorship, and this document does not claim that it does.

A finder decides the *next* template, because what the parent commits is the sealer's own view at seal. They can leave a transaction out. They can commit a transaction of their own that never fluffed, as long as its body is served, since no check knows what was public. They cannot commit a list out of order: an equal-fee pair off the `txBodyKey` order, or a lower fee per weight ahead of a higher one, fails the child check. They cannot change the list after their own header is hashed.

### Games the rule opens

Mempool flooding. `MEMPOOL_MAX` is 4096. A flood that pays a higher fee per weight takes the front of the rank and can fill `MAX_BLOCK_VERIFY_WEIGHT` or `B_MAX` before an honest transaction. The levy is the cost: the whole levy is paid to miners (`splitLevy` with reserve bps 0), capped at 0.001 SHE per transaction. Flooding pays the hashers it crowds. Under the committed root, a flood that arrives after the parent is sealed misses that template.

Fee games. Raising a fee changes rank, which is the point of the fee. Replacing a sealed body to grind a `txBodyKey` tie-break changes that body and still loses to any strictly higher fee per weight. Changing only the sender-chosen `tx.id` does not change `txBodyKey` and does not change rank. A fee bump after the parent is sealed waits one block.

Timing. A transaction fluffed just before the parent seals enters the committed root. One held until after the seal waits one block. That race is one block interval wide. It is not a per-share race, so a miner cannot snipe contents by timing a nonce.

Withholding. A miner who finds a block and delays it delays the next template root as well. That is the ordinary block race. The share DAG still credits shares on the previous canonical id. Canonical contents do not make withholding cheaper. A share on a private body is not blue, so withholding a non-canonical share pays nothing.

Fallback games. A finder who prefers an empty block does not have to wait. Consensus lets them stamp the header `FALLBACK_AFTER_MS` past the parent at once and mine the fallback, and that later stamp eases their bits a little as well. Only the local arrival rule (`HEADER_AHEAD_MS`, 15 seconds) holds such a block back, on the nodes that apply it. So under consensus every finder has a standing choice between the committed list and an empty block. They give up the levy of the full body. They cannot pick a subset. A sealer can force one fallback for each block it finds by naming a body it never serves.

Certificate games. Refusing to certify a payee can no longer shrink the canonical body. It can only make the refusing node decline to mine. If the owner instead keeps today's drop-uncertified behaviour, the pool retains a censorship lever. D7 asks for that decision.

### Cost to make a bad share versus reject one

Making a share the network will credit requires ShearHash work on a header of the canonical id. A body the attacker prefers has a different template id. Nodes reject it at the id check. There is no partial credit for a near-miss body.

Rejecting it is a lookup. Rejecting a share that names the right id and a useless nonce is one header hash plus the dest binding. Building the template is once per parent, shared by every share on that id.

### Precedents

These are public sources. They are not Shear rules.

Stratum v1, as Bitcoin Optech describes pooled mining, sends a header template and a coinbase template, often under 200 bytes, and the member returns a share of the same shape. The share must be a block that would have been valid at the primary target, and the coinbase must follow the pool template. Members are not given the transaction set and the pool can reject a change to it. Source: <https://bitcoinops.org/en/topics/pooled-mining/>.

Stratum v2 job declaration is the opposite of one canonical body. The pool accounts shares and pays rewards. The miner side declares custom work. Full-template mode sends every transaction id in block order and the server may ask for missing transactions. Coinbase-only mode does not reveal the set. The server can still reject a declaration, and the client is told to leave for another pool or for solo. Source: <https://stratumprotocol.org/specification/06-job-declaration-protocol/>.

Original P2Pool puts a share on a sharechain. `get_share` builds a generation transaction and a merkle link from the desired transaction hashes. The share record carries a header without the merkle root, share data (`coinbase`, `nonce`, `pubkey_hash`, `subsidy`, and related fields), and a merkle link so the generation transaction commits to the share. Peers that lack a transaction cannot reconstruct the block. Agreement comes from the sharechain plus those hashes, not from a pool operator's private template. Sources: <https://github.com/forrestv/p2pool/blob/master/p2pool/data.py> and <https://en.bitcoin.it/wiki/P2Pool_code_documentation>.

Monero P2Pool builds one local template. `select_mempool_transactions` reads the mempool, `create_miner_tx` pays the share list, and `get_hashing_blob` returns the bytes the miner hashes, with an extra-nonce and a nonce offset. The editable part is that nonce space. Two nodes with different mempools build different blobs until the mempools match. Source: <https://github.com/SChernykh/p2pool/blob/master/src/block_template.h>.

Braidpool's published design requires each member to choose their own transactions, and pays any valid share, so the pool cannot impose a set. A bead is a header, a coinbase, and metadata. The specification also says each miner may choose different transactions, so the fee amount is not known until a block exists, and it describes a later step that mines transactions into beads and then applies a deterministic selection so every node can precompute the next block. Shear's recommendation is that later step, not the free choice. Sources: <https://bitcoinops.org/en/topics/pooled-mining/>, <https://github.com/braidpool/braidpool/blob/main/docs/overview.md>, <https://github.com/braidpool/braidpool/blob/main/docs/braidpool_spec.md>.

The lag-1 root is closer to P2Pool's sharechain commitment and to Braidpool's deterministic selection than to Stratum v2 custom jobs. Stratum v2 is the precedent for letting the miner diverge. R163's row asks for the miners to converge.

## E. Privacy

Re-read at `191b1b15`. Payment stem numbers are `node/src/p2p.js` lines 707-730: `STEM_MAX_HOPS` 3, fluff 1000 to 3000 ms, probability 0.20, embargo mean 39 seconds, per-connection fluff mean 2500 ms and cap 15 s. Share-DAG stem constants stay `crypto/share_dag.js` lines 10-12. Stem rows stay out of `mempool` (`node/src/store.js`, lines 6821-6824).

Checked against R71 and the Dandelion++ stem rules in `node/src/p2p.js`.

Who mined. The share's `note_commit` binds the payee. `specs/share-v5.md` defines it as the hasher's one-time receive note, not a login and not a dashboard tag. R72 stays intact if the login never enters the share record or the template id. The canonical part is the same for every miner, so it does not identify who hashed it. The nonce, the `note_commit`, and the finder dest do. The finder dest is the dest that commitment already binds, so it names the same one-time receive note and adds no login. A share relayed to other nodes shows that dest with the share, not only its commitment. D3 carries that choice. `nextShareSeats` on the parent lists the `note_commit` values the next coinbase will pay. Observers who see the parent see that payee list one block before the paying block. The list is note commitments, not logins. A share still on the share-DAG stem is not in the field.

Timing. The template id changes when a new parent commits a new root. A share shows which committed template the miner worked. It does not show when a stem transaction was created. Stem rows are absent from `mempool`, and the function must not read `stemPool` or its length. A builder that returns early, or allocates differently, when a stem row is present would leak the fact R71 protects. The R71 ingest path stays synchronous on the main thread for that reason. The template function runs on that same thread, after fluff, on the public set only.

Transaction origin. Dandelion++ is the payment rule: own sends start on the stem, a relayed stem is fluffed immediately only in a diffuser epoch (probability 0.20) or when no edge exists, the embargo mean is 39 seconds, and a fluff then waits per connection (mean 2500 ms, cap 15 s). The public template lists a transaction only after that fluff. Canonical selection adds no origin bit beyond the public mempool. A node must not special-case its own sends into the template before fluff. Doing so would put the originator's transaction in a body every miner advertises.

Share-DAG stem. `SHARE_STEM_MAX_HOPS`, `SHARE_FLUFF_MIN_MS`, and `SHARE_FLUFF_MAX_MS` are separate from the payment constants and stay untouched. R160 may relay a solo share during the stem phase. That share is not a blue seat and not a template input until it is public. Using it earlier would publish a solo miner's payee commitment before the share-DAG fluff.

What the template does reveal. The committed root lists the public transactions of the next block one seal earlier than today. Anyone who sees the parent learns the next body as soon as they see the parent, including observers who are not miners. Today a pool can hide the body from its miners (`wireJob` has no transaction list) while still mining it. The canonical root removes that hiding. That is a privacy loss for a pool that wanted a private template, and it is the property the row asks for. Coinbase-only Stratum v2 exists specifically to avoid revealing the set. R163 should not copy that mode.

## F. Interactions with R154, R156, and R70

Re-read at `191b1b15`. `submitHeader` copies the stored batch at `node/src/store.js` lines 7423-7426 and does not call `selectBlockShares`. `splitDeferWindow` is `crypto/share_batch.js` line 788. `buildTemplate` seats that batch before `encodeHeader` (`node/src/chain.js`, lines 1708-1918).

R154, recursive block proof. One agreed body makes the statement smaller. The prover and the verifier name the same template id and the same ordered transactions. The proof should commit to the template id. The fee order and the cap walk stay in the ordinary block check, so the proof does not re-prove selection. That is easier than proving an arbitrary miner-chosen set. It is harder if the proof is required to re-execute `selectBodyIndexes`, including the timer skip, because that skip is not a pure function. Removing the timer is what makes the proof stable. This plan does not take the open R154 planning branch as an input.

R156, folded claims. Shares that differ only by `note_commit` and nonce on one template id fold as a sum of proven units. A fold that mixes template ids is a different claim and must not compress into one. One canonical id per parent makes the common case one fold. The payee cap and the unit cap still bound the coinbase. Folding does not raise them. Easier than folding shares whose bodies differ.

R70, post-quantum hooks. The template id is a hash. An unversioned SHA-256 id would make a later hash swap a second consensus change with a new preimage layout. A version byte in the domain (`shear-template-id-v1`) lets the hook replace the hash under a new version on the same R14 pin. Selection, ordering, and the share fields stay put. Versioning now makes R70 easier. Shipping an unversioned id makes R70 harder. No PQ primitive is chosen here.

None of the three rows becomes implementable by this document. Each becomes a smaller job if the canonical id exists first. The template check reads `parent.nextShareSeats` only. `splitDeferWindow` runs once, inside `buildTemplate`, before `encodeHeader`, to seat shares already proven against the parent header and the prior header into this block's `nextShareSeats`. `submitHeader` copies that field. It does not call `selectBlockShares`. Shares found while hashing are not written into `shareBatch` or `hashSpill`. The following template pays `parent.nextShareSeats`. R163 does not invent a second membership list. The implementer reads R152's batch, and does not fork it.

## G. Feasibility verdict

Build before public testnet. Keep the row in band 2. Do not move it to a later band, and do not drop it.

The check is consensus: a block whose body is not the recomputed body is invalid, and a share on any other template id is not blue. The owner's rule is that every consensus change lands before public testnet. A "later band" verdict would put that check after public testnet. That is the wrong band.

Combined-1120 has landed on this tree. The band does not move because of that landing. The builder and the stem split live in files an implementation must not have collided with that merge (`node/src/store.js`, `crypto/mempool.js`, `node/src/p2p.js`, and the rest of that list in section H). The code change still waits for the owner's GO. Waiting for that GO is sequencing inside band 2. It is not a slip to another band. The band must be before public testnet.

The pin, if the owner accepts the rule, is the single R14 pin. It needs the owner's GO. This document is not that GO.

Reasons it is feasible. The selection, the caps, the levy, the dest binding, and the header layout already exist. The missing pieces are a pure function, a `txBodyKey` tie-break, a template id that leaves out the stamp and the finder dest, a parent-committed `nextTxids` list, one `nextShareSeats` field written before the header hash, one bounded fallback, and a refusal to rewrite the transactions or the seats per socket. A share is paid one block later than today's lag-1. The subsidy amount, the payee cap, and the bundled-miner submit size do not move. There is no second mint.

Reasons it would fail if done carelessly. Wiring the check before the builder uses it would reject every block the current `issueJob` produces, because held bodies and dropped seats are not canonical. The builder and the check land together. Using `addShare`'s note-commit map as membership would drop honest second nonces. Putting the wall-clock stamp into the template id would split honest miners by clock skew, and taking it out of the header would break the difficulty step. Reading the finder dest from the parent would pay the previous finder. Shipping the check without the fallback would let one sealer stall the chain.

The band must be before public testnet. Combined-1120 has landed. The code change still needs the owner's GO. This verdict is not an approval.


## H. Work breakdown

For the implementer. Combined-1120 has landed on this tree. The edits below still wait for the owner's GO. No product test is added by the research job. Spendable and display stay out. No wallet key work. Code lines in this section were re-read at `191b1b15`.

### Files

New, not on the combined-1120 list:

- `crypto/canonical_template.js`, the pure function. Inputs in, header and template id out. No clock, no stem, no socket.
- A light-host test file under `crypto/` or `node/tests/` whose name does not match the forbidden C-462 patterns (`follow_*`, `tip_*`, `note_open_*`, and the other named C-462 files).

Edit in the same change as the check, after combined-1120, with the owner's GO for the R14 pin:

- `node/src/store.js` `template` (line 7140) and `submitHeader` (line 7409). This edit is required. It is not optional, and it is not done by editing `buildTemplate` alone. Today `template` calls `selectBodyIndexes` (line 7170) and skips a reserve row when the walk passes `TEMPLATE_BUDGET_MS` (lines 7278-7281) before `buildTemplate` sees `pendingTxs`. The pure function takes the public-set walk as an input. `template` must pass the public mempool rows, with stem rows excluded, and must not pre-select them or apply that timer. The same edit pays `parent.nextShareSeats`, passes `hashSpill` as `[]`, and stops using the empty `nextShareBatch` fallback as the pay batch. `submitHeader` copies the stored `nextShareSeats` with the stored transactions. It does not call `selectBlockShares`. The call site lands in the same change as the check. It waits until combined-1120 has landed because `store.js` is on that list, and it needs the owner's GO.
- `node/src/chain.js`, `buildTemplate` calls the pure function for the consensus body and passes that public set through. `publicJob` adds the template id as a field miners may ignore. `templateForFinder` stays the path that writes the finder dest into the finder-fee note. It changes the merkle root and must change nothing else: not the transactions, not the seats, not the template id. The stamp stays `templateStampMs`.
- `crypto/share_batch.js`, only if the share record gains the template id beside the existing v5 fields. Credit functions stay.
- `crypto/block_budget.js`, `selectBodyIndexes` gains a `txBodyKey` tie-break and a mode that does not consult `performance.now()`. The timer mode can remain for a local probe. `crypto/mempool.js` stays unedited. The walk calls `txBodyKey` as it exists.
- `pool/src/pool.js`, `issueJob` stops calling `buildOnce(true)` to strip user transactions. It keeps aiming the finder-fee note per connection, and stops publishing a header whose transactions or seats differ from the canonical body. The fee dest it passes is its own configured dest. It stops passing `lag1Paid` as the pay batch of the block being built. That list is the candidate input for `nextShareSeats`. It stops passing `certifiedIn.spill` as `hashSpill`. Share-bits updates on one job id can stay.
- `node/src/solo_stratum.js`, `issueJob` keeps passing the dest and share bits. The body comes from the pure function. Submit checks the template id.

Do not edit in that change. They stay out of scope. A separate owner card is required before any of them moves, and this work does not schedule that card:

- `crypto/mempool.js`, `node/src/p2p.js`, `node/src/rpc.js`
- `crypto/admit_v3.js`, `crypto/fs1_spend.js`, `crypto/note.js`
- `node/tests/e2e/net.js`, `tip_gap.js`, and the v12 e2e tip-gap driver tests
- wallet `lib` files named in the combined-1120 list, `wallet/bin/e2e_wallet.dart`, and the C-462 wallet tests
- `sheark-miner` sources
- `site/whitepaper/**`

`store.template` is where the public set is chosen today. The pure function does that walk. `store.template` must call it with the public rows and must stop running `selectBodyIndexes` and the reserve timer first. That is the required `store.js` change above. The pure function and its unit tests do not wait on `store.js`. The consensus check does. Shipping the check while `template` still pre-selects would reject the bodies the node builds.

`miner/src/shear_miner.c` stays on `jobId`, `nonce`, `hashes`, and `hashrate`. No edit is required for the recommended format. It does not gain a header-hash field.

### Steps

1. Write the pure function and the failing tests in step H's test plan. The tests call the function. They do not start a node, a pool, or a miner.
2. Confirm the tests fail on today's mempool-index tie-break and the current timer skip, then make the function pass by ordering equal fees on `txBodyKey`. No retry, no loosened assertion. The sender-chosen `tx.id` is not that order.
3. After the owner's GO, and after combined-1120, change `store.template` so the public-set walk is an input of the pure function, and thread the function through `buildTemplate` and the block check. Land the pool and solo call-site changes in that same change. The builders this tree ships must emit the body the check accepts.
4. Add `nextTxids`, `nextShareSeats`, and `nextTemplateRoot` to the coinbase the function already builds, before `encodeHeader`. The preimage is the one in section B. Old blocks without the fields stay valid under the pre-pin rule. New blocks after the pin must carry them. That is the R14 pin. The pay lag moves with that pin.
5. Record shares as template id, `note_commit`, and nonce, with the finder's part on a share that leaves the pool that issued it. Keep the miner submit bytes as they are.
6. Add the fallback id, and the `FALLBACK_AFTER_MS` gate if D8 keeps one, to the block check and the share check, in the same change as the check.

### Red-first tests, light host only

No heavy slot. No mining-capable slot. No test on a coordination host. No test on a laptop. No live nonce search. Use fixture headers and the hash helper the tree already uses in unit tests. If a light host has no hash backend, keep the assertion on the template id and the body bytes, which do not need ShearHash. Do not move the suite to a larger slot.

1. Same parent `nextShareSeats`, child `hashSpill` empty, same public transactions, two calls. Same body, same order, same template id, and with the same finder's part the same header. The live blue set is not an argument. The parent's `shareBatch` and the parent's `hashSpill` are not arguments.
2. Swap arrival order of two equal-fee transactions. The `txBodyKey` order is unchanged. A mutant that sorts by mempool index, or by the sender-chosen `tx.id`, fails.
3. A reserve row that would be skipped by a 1000 ms timer is still selected when it fits the caps. A mutant that reads the clock fails.
4. A stem-marked row passed in a side list is absent from the body. The function has no stem parameter. The test shows a caller who appends stem rows to the public list is outside the rule, and the block check rejects a body that contains one the root does not name.
5. Two public mempools that differ by one transaction produce two `nextTxids` lists of `txBodyKey` digests when the parent template is built. The child check rebuilds from the committed list and from `parent.nextShareSeats`. A transaction added to a mempool after the parent header is hashed does not change the child.
6. A body set that differs by one `txBodyKey` fails the template-id compare and does not require a second template build. Two bodies that share a sender-chosen `tx.id` and differ in `txBodyKey` are two entries.
7. A share batch over `MAX_SHARES_PER_BLOCK`, or a payee set over `payeeCapLive`, is seated by the existing rule and the excess is not paid. Canonical selection does not raise the cap.
8. Two nonces for one `note_commit` both remain in the batch. A mutant that uses `addShare` as the seat source fails.
9. `aimFinderJob`'s dest swap changes the merkle and the dest of the finder-fee note. The template id, the transactions, the seats, and every amount stay as they were. A mutant that pays the finder-fee note to a dest read from the parent fails.
10. A share appended after the parent header is hashed does not change `nextShareSeats`. `submitHeader` does not call `selectBlockShares`. A mutant that reads `parent.shareBatch` or `parent.hashSpill` as the child seats fails. A mutant that publishes a smaller body because `lag1MissingProof` is cold fails. The child `hashSpill` is `[]`. Two nodes that have the parent derive the same seats from `nextShareSeats` and do not gather `lag1Paid`.
11. The pure function receives the public rows. A reserve row that `store.template` would skip at lines 7278-7281 is still selected. A mutant that runs `selectBodyIndexes` and the timer before the function, and then treats that shorter list as canonical, fails.
12. A share found while hashing block N is absent from block N's `shareBatch` and from block N's `nextShareSeats`. When block N+1 is built, and the builder holds that share, the share is seated into block N+1's `nextShareSeats` before block N+1's header is hashed. Block N+2 pays it. A mutant that writes the share into block N after the header hash fails.
13. Two stamps inside the time window on one parent give one template id, one body, and two headers, each with `retarget` bits at its own stamp. A stamp at or before the parent's, or past the future cap, fails the derivation. A mutant that stamps parent plus 1 ms fails. A mutant that puts the stamp into the template id fails.
14. A parent names a body the test never serves. The empty body is valid, pays `parent.nextShareSeats`, and carries the fallback id. Where D8 keeps a gate, no child is valid on the fallback id before `FALLBACK_AFTER_MS`, and the empty body is valid from that stamp on. A child with a subset of the list fails at any stamp. A mutant that accepts a prefix fails. A mutant that drops a seat in the fallback fails.
15. A pool-fee dest changed between two builds changes the merkle and not the template id. A mutant that reads the fee dest from the parent, or from a constant, fails.

### Host needs and effort

One light host. Read-only inspection of the current builders does not need a slot. The tests above are unit tests. No lock beyond the light lock the host already uses for a unit run. No deploy.

Honest effort for one implementer who already knows this tree: about three weeks after combined-1120. About one week for the pure function and the red tests. About one week to change the `store.template` call site, thread `buildTemplate`, and update the pool and solo paths. The `store.js` edit is inside that week and is required. About one week for the share record, the `nextTxids` preimage, the fallback id, the pin wiring, and the cap tests. Do not compress this by skipping the red tests or by leaving the timer walk in front of the pure function.

## I. Open owner decisions

Each item needs the owner's GO before the pin. The recommendation is the author's. It is not approval.

### D1. Selection and ordering

Options:

1. Keep today's rule. Fee per weight, then mempool index, and skip reserve rows after 1000 ms.
2. Fee per weight, then `txBodyKey`. Caps unchanged. No timer in the consensus walk.
3. Fee per weight, then arrival time claimed by the transaction.

Recommendation: option 2. Index order and the timer are why two honest nodes diverge. A claimed arrival time is another clock. The sender-chosen `tx.id` is not unique, and outside a withdraw it is not in the body digest, so sorting by it is a free reorder. `txBodyKey` is the digest the mempool already computes. A higher fee per weight still wins. This recommendation is not an approval.

### D2. Mempool disagreement

Options:

1. Strict local mempool. A share is valid only against the verifier's current template. Nodes diverge until both mempools match.
2. The parent coinbase commits `nextTxids`, `nextTemplateRoot`, and `nextShareSeats` before the header is hashed. The child pays `parent.nextShareSeats`. Candidates for the new field are the `splitDeferWindow` seal against the parent header and the prior header, the list `rollOpenRound` already builds once the parent exists. A transaction that arrives after the header hash waits for a later parent. A share found while hashing waits for the next template's `nextShareSeats`, and the block after that pays it. That is one block later than today's lag-1.
3. The share carries the `txBodyKey` list, and verifiers rebuild from that list.

Recommendation: option 2. Option 1 forks honest miners for one embargo (mean 39 seconds, longer when listings wait `MEMPOOL_ASK_MIN_MS` of 30 seconds) and also forks them when a share fluffs. Option 3 puts the body back into the share, which the row rules out. Option 2 puts the `txBodyKey` list and the seat field on the parent, where every node that has the parent can fetch the matching body, and it keeps the share at 72 bytes. The one-block pay delay is the cost of committing the seats before the header hash. It rides the R14 pin. This recommendation is not an approval.

### D3. Share format

Options:

1. Consensus record is template id (32) || `note_commit` (32) || nonce (8), with the finder's part (stamp, finder dest, pool-fee dest) on a share that leaves its pool. The bundled miner submit stays `jobId`, `nonce`, `hashes`, and `hashrate`. The header is derived from the parent preimage and that finder's part, as in section B.
2. Consensus record keeps the 128-byte header plus `note_commit`. Template id is implicit in the header with nonce zeroed.
3. Miner-declared bodies, in the style of Stratum v2 full-template job declaration.

Recommendation: option 1. It names the work in 72 bytes (100 or 120 for a relayed share), it keeps the bundled miner submit, and it keeps `sheark-miner` sources out of the change. A relayed share shows the finder dest beside its commitment. Option 2 works and is larger. Option 3 is a different row: miners would not agree. This recommendation is not an approval.

### D4. Band

Options:

1. Stay in band 2. Build before public testnet. Start the code change after combined-1120. One R14 pin, owner's GO.
2. Move the row to a later band and ship the check after public testnet.
3. Close the row and keep pool-chosen bodies.

Recommendation: option 1. The check is consensus, so a later band misses the owner's roadmap rule. Option 3 leaves the pool able to strip user transactions and to change the body per socket. This recommendation is not an approval.

### D5. Timestamp

Options:

1. The stamp is wall time inside the existing consensus window: later than the parent, and not past the median-time-past future cap. It is the finder's field and is not in the template id. Bits come from `retarget` at that stamp.
2. Stamp is parent timestamp plus 1 ms. Bits come from `retarget` at that stamp.
3. Stamp is parent timestamp plus the 90 s target.

Recommendation: option 1. It is today's consensus rule, unchanged. Option 2 makes the header a function of the parent and breaks the difficulty step: `specs/consensus.md` reads this block's own timestamp against the 90 s schedule, so stamps 1 ms apart read as blocks found far too fast, and the bits climb without limit. Option 3 reads every block as exactly on time, so the bits never move and the step stops following hashrate. In both, the header no longer carries real time. Option 1 costs one field in a relayed share, and two bit values a hair apart between two clocks, which is today's behaviour. This recommendation is not an approval.

### D6. Pool fee and finder aim

Options:

1. Keep per-connection `aimFinderJob` with no other rule. Bodies can differ by more than the finder dest.
2. One body. Finder and reserve sides come from `splitLevy`. The finder-fee note pays an explicit finder dest, set by the miner hashing this header and never read from the parent. If a pool fee remains, it is one output at `POOL_FEE_BPS`, inside `POOL_FEE_MAX_BPS`, paid to the operator's configured dest. That dest is not a consensus constant and is not committed in the parent. Neither dest is in the template id.
3. No pool-fee output in the canonical coinbase. The levy split alone pays the finder side, to the explicit finder dest.

Recommendation: option 2 if the owner still wants the 1% operator fee. Option 3 if the fee wallet is retired. Both rule out a finder dest frozen in the parent: `LEVY_SPLIT=100-finder-work` pays the miner who found this block, and the parent only knows who found the last one. Option 1 cannot meet the row. This recommendation is not an approval.

### D7. Uncertified blue payees

Options:

1. Keep `template_uncertified`: drop uncertified lag-1, spill, and pot rows, and publish the smaller body.
2. When a block is built, `nextShareSeats` keeps every row the cap rule kept, including a row the sealer cannot certify. The field is written before `encodeHeader`. `submitHeader` copies it. The child reads `parent.nextShareSeats` and does not drop a cold or uncertified row. The child `hashSpill` is `[]`. A node that cannot certify a payee declines to mine.

Recommendation: option 2. Option 1 is a pool censorship lever, and it is also a way for `lag1MissingProof` to publish a smaller template than the parent committed. Declining to mine is local. Rewriting a field after the header hash is not. This recommendation is not an approval.

### D8. A committed list that cannot be met

Owner ruling, 13 December 2026 (C-859): "D8 ruling: Choice B (option 2c), an empty block is allowed at any time, no gate (FALLBACK_AFTER_MS = 0). Research ruling only; no consensus code or pin yet."

What the ruling settles. The fallback is the empty body, valid at any stamp the full body would be. There is no gate and no wait. It settles the design choice for this document only. It approves no consensus code and no pin. The options, the research and the recommendation below are kept as they were written before the ruling. Where sections B and H say "if D8 keeps a gate", D8 keeps none.

Options:

1. No fallback. A child is valid only with the full committed list.
2. One fallback. Once the child's header stamp is `FALLBACK_AFTER_MS` past the parent's (first drafted as 180 seconds, two target intervals; see the recommendation below), the empty body is also valid. It pays `parent.nextShareSeats`, and its id is the template preimage with an empty `nextTxids`.
3. Any prefix of the committed list is valid at any time.

Recommendation: option 2. Option 1 lets one sealer stop the chain by naming a body it never serves. Option 3 gives every finder a per-transaction veto after the commit, which is the discretion the row removes, and one template id per prefix. Option 2 has two ids per parent and costs at most one empty block per withheld list.

What option 2 does not do. It bounds the fallback in count, not in time. Consensus allows a stamp up to the median-time-past plus 2 hours, so a finder can stamp parent plus 180 seconds at once and mine the empty body without waiting, and the later stamp eases the ASERT bits (about 0.9 percent at 90 seconds past the schedule, half at the 2 hour cap). The stamp gate alone leaves every finder free to mine an empty block in place of the committed list. If the owner takes option 2, one of these goes with it:

- 2a. A tighter future-stamp rule for fallback headers, in consensus. A fallback header's stamp may be at most a small margin past the median-time-past, far inside the 2 hour cap. A replaying node can check it. It narrows the early fallback and the easing together. It does not remove them: the median trails real time, and miners move the median with their own stamps. It is a second time rule on the R14 pin.
- 2b. Local relay policy against future stamps, not consensus. Nodes already refuse an arriving header stamped more than `HEADER_AHEAD_MS` (15 seconds) ahead of their own clock. The design names that rule as the thing that makes the wait real, for fallback headers at least. It costs no pin. It holds only while most nodes and most hash keep it, and a replay cannot check it.
- 2c. Accept empty blocks openly. Drop the gate, or keep it only as the smallest stamp, and say that any finder may mine the empty body at any time at the cost of the levy. This is the simplest rule and the weakest promise: the canonical list then holds only as far as the levy pays for it.

What the research found. The option table, the figures and the prior art are in `r163-d8-fallback-research.md`. In short:

- No consensus rule makes the wait real. A stamp is a number in a header, not a clock. Only a node's own clock, on arrival, can hold a block back (2b).
- 2a does not help. A cap measured from the median at 30, 60 or 180 seconds never lets a fallback through, because the parent sits about 450 seconds past the median: that is option 1 under another name. A cap measured from the parent never stalls, and bounds the easing on a fallback header to 2.0 to 3.4 percent, but a gamer uses a full header and keeps the whole 2 hours.
- 2b makes the wait real, and the wait cuts both ways. At a 180 second gate a finder's free empty blocks fall to about a sixth of its hash share. But a sealer that withholds a body mines the next block alone for the length of the wait: with 45 percent of the hash it takes 55.1 percent of the blocks at a 180 second gate, and 47.8 percent at 90 seconds. Users wait out the gate after every withheld list.
- 2c has no wait, so no head start, no stall and no time rule. A finder can make its own blocks empty, and a sealer can make the block after each of its own blocks empty. One actor doing both with 10, 25 or 45 percent of the hash can empty 19, 44 or 70 percent of blocks. It gains no blocks by it, and it gives up the levy on its own.
- Under every option a sealer can already leave a transaction out when it commits the list. An empty block adds one block of delay for the transactions an honest sealer named. It does not let anyone pick which ones.
- Option 1 is the only one where withholding costs the sealer anything, and only if miners build a rival to its block. The tree has no such miner policy. Without it, one withheld body stops the chain.

Recommendation: option 2 in the form 2c. One fallback, the empty body, valid at any time, with no gate (`FALLBACK_AFTER_MS` of 0). It is the only fallback a replaying node checks in full, it adds only the fallback id to the pin, and it gives a withholding sealer nothing but an empty block.

Second choice, if the owner wants a wait: 2b with a 90 second gate. The arrival rule must then hold a fallback header until its time and not refuse it for good. Not 2a. Not option 3. Option 1 only with a rival-parent miner policy, which would need its own design.

This replaces the earlier recommendation of 2b with a 180 second gate. The figures do not support it. The choice among the options and the value of `FALLBACK_AFTER_MS` are the owner's. This recommendation is not an approval.

#### D8 in plain words

The problem. Each block says which payments go into the next block. Sometimes the next miner cannot get one of those payments. Someone may be hiding it. What may that miner do?

There are four choices.

Choice A. Nothing else is allowed. (Option 1.)

- Miners: they are stuck until the payment turns up.
- Users: payments can stop for a while.
- A cheat can stop the chain by hiding one payment.

Choice B. An empty block is allowed, at any time. (Option 2c.)

- Miners: there is always a block they can mine. A miner who picks the empty block loses the fees.
- Users: if an empty block lands, a payment goes in one block later. That is about 90 seconds.
- A cheat can cause empty blocks. The cheat gains nothing by it.
- There is no clock rule. Every node checks it the same way.

Choice C. An empty block is allowed, but only after a wait. (Options 2a and 2b.)

- The chain cannot time a wait. Only each node's own clock can.
- Miners: they must hold back until the wait is over. A cheat who hides a payment mines alone for that time. With a 3 minute wait, a cheat with 45 parts in 100 of the mining power wins 55 blocks in 100.
- Users: when a payment is hidden, they wait the extra time as well.
- The good side: fewer empty blocks from miners who choose them.

Choice D. Part of the list is allowed. (Option 3.)

- Miners can drop the payments they do not like. Stopping that is the point of this whole job.

The recommendation is choice B.

- It is the simplest rule.
- It needs no clock.
- A cheat gets nothing from it.
- The price: a miner who is willing to lose the fees can mine empty blocks.

If you want a wait all the same, take choice C with a 90 second wait, not 3 minutes.

What you decide:

1. A, B, C or D.
2. Only for C: how long the wait is.

This is a recommendation. It is not an approval.
