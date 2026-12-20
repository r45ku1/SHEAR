# Shear consensus

Network magic (testnet, ADMITv3 book): `shear-testnet-v12`  
Frozen previous books: `shear-testnet-v11`, `shear-testnet-v9`, `shear-testnet-v8`, `shear-testnet-v6`, `shear-testnet-v5`, `shear-testnet-v4`, `shear-testnet-v3` (ADMITv1 LSAG), `shear-testnet-v2`. A v11, v9, or v8 payload does not load on this book (no soft-merge). Quarantine v8/v9-wrong packs and git head `6054186`.  
Mainnet is `shear-mainnet-q1`, a network of Shear's Quantum-Immune Ledger Locks, not a book of this document: its genesis block holds nothing (0 SHE, no premine), its starting difficulty is 17 bits, a claim has 26 slots, and a vote hides its lock size (a 5.17 SHE lock has 2 anonymous ballot tags, a π SHE lock has 1). Do not merge v3 into frozen v2.

Difficulty is network-wide. Every node sets the next header's bits from the canonical genesis header with genesis-anchored aserti3-2d. A pool, a solo miner, shareBits vardiff, or `SHEAR_BITS` cannot publish a private target. Hashrate fluctuates. It is not a constant and it is not linear. `T=90000` and `τ=2h` (`ASERT_TAU_MS=7200000`). `GENESIS_BITS=17` is the anchor (v10 seeded 15, v11 used a median-11 step). It is not a lasting equilibrium and not `log2(H×90)`. 288 blocks is not a Ready bar. This cut does not relax invent-must-not-return.

PoW for this book is **ShearHash-v3** (RandomX light). See [shearhash-v3.md](shearhash-v3.md). Header size is still **128 bytes**.

Hash-tx law is consensus, not env: `HASH_TX_LIVE=1`, `HASH_TX_COLLATE=1`, confirm on block-found. 1 hash = 1 bonus unit. Collate is O(miners), never one JSON object per hash. The v12 `consensusFingerprint()` includes `HASH_TX_LIVE=1`; flipping it is a different book.

## Header (128 bytes, little-endian)

The field list is authoritative. Packed size is **128 bytes** (4+32+32+32+8+4+8+8).

| Offset | Size | Field |
|--------|------|--------|
| 0 | 4 | `version` u32, starts at 1 |
| 4 | 32 | `prev_block_hash` |
| 36 | 32 | `merkle_root` of packed txs (coinbase first) |
| 68 | 32 | `continuity_root` = `H(rootA ∥ rootB)` |
| 100 | 8 | `timestamp` u64 Unix milliseconds |
| 108 | 4 | `bits` u32 Resistance compact target |
| 112 | 8 | `nonce` u64 |
| 120 | 8 | `base_fee` u64 Flow levy base |

PoW: `ShearHash-v3(header) ≤ target(bits)` (RandomX light, 128 MiB cache). Algorithm name on the wire: `ShearHash`. Personalisation: `ShearHash-v3`. v1/v2 pretender hashes mint nothing.

## Mint

Coinbase is the only source of new SHE.

- Base subsidy: `subsidy(epoch) = max(20e9, 100e9 - epoch * 1e9)` nanos. Epoch 0 is **1.00 SHE**; after 80 epochs a permanent **0.20 SHE** tail. Epoch length is fingerprinted: **4 days testnet**, **150 days mainnet**. Solo: the finder. Pool: split by proven work in that round (1% of this pot may go to a published development address). Votes and the Reserve oracle cannot move this schedule.
- Per-hash bonus: **1 unit = 0.00000000001 SHE** per proven share-unit, paid **to each miner who produced that share on the parent job header**. A floor-meeting share is worth `2^SHARE_FLOOR_BITS` units (`SHARE_FLOOR_BITS=8`). A block includes at most `MAX_SHARES_PER_BLOCK=65536` of those shares. Credited units are capped at `MAX_HASH_UNITS_PER_BLOCK=268435456` (`2^28`). Over that cap each noteCommit keeps its pro-rata share. The closed v10 book capped shares at 8192. The 32768 rung is cancelled. `HASH_BONUS_NANOS` stays 1. Votes move that bonus by **1 unit** (±10⁻¹¹ SHE). Public amounts show eight fractional digits; sealed coinbase still includes the 10⁻¹¹ dust. The block's scheduled pot (the base subsidy of its epoch, above) is not reduced by that bonus. Hash notes are extra. Every dest in the share batch is paid its own hash bonus in the sealing block, including when a different pool or solo miner found it. The block finder does **not** scoop other miners’ hash bonuses.
- Samples under `continuity_root` are the audit trail for those hashes (`nonce`, recipient tag, units from `shareBatch`). They are collated **per hasher** (one leaf per miner per round, never one JSON object per hash). After 1000 confirmations the sample **bodies** may be pruned from storage. The header `continuity_root`, `merkle_root`, coinbase `vout`, and every user tx stay sealed. Explorer reconstructs history from those sealed txs forever. On-disk `chain.jsonl` stores compact rows only (header hex, collated samples until prune, sealed txs). Nodes do not keep template objects or per-hash JSON. Full nodes validate `shareBatch` until prune-1000; money vouts forever.
- Official miner uses a single login.
- Extra emission: **The Reserve only** (`shear-reserve-v1`) may mint the locked return of a stake claim, at the **frozen `epochBps`** for that epoch. Any other dapp mint is invalid. Oracle observations are display-only until freeze.

## Resistance

ASERT toward 90 s, per block, on **Q16.16 packed** header `bits` (`BITS=q16.16`, `ASERT_STEP=aserti3-2d`, `ASERT_TAU_MS` = 7200000). Floor 4 bits (`LIVE_MIN_BITS`), ceiling **256 bits**. The anchor is the canonical genesis header: height, timestamp, and `GENESIS_BITS=17` packed as `17 << 16`. v10 seeded 15. v11 used median-11 plus a ±1 lid. Both are closed books. Hashrate fluctuates, so the anchor is not `log2(H×90)` and it is not recomputed from a forecast. The child header's bits are `asertNextBits` from that anchor and this block's own timestamp. Parent bits are not the anchor, so an emergency ease does not stick. Template voids caller `bitsIn` and quotes the full packed target for the stamp it will seal. A block on the `T=90000` schedule adds zero. `τ=2h`, fingerprint-pinned. Move to 4h only if a soak shows bits chatter. That change is a new book. The ±1 lid is gone (`ASERT_HARDEN=0`, `ASERT_EASE=0` on this testnet). A candidate whose own timestamp is more than `8·T` after its parent may be up to 2 bits easier (`ASERT_EMERGENCY=2`). The next child returns to the full quote. Skew inside `HEADER_AHEAD_MS` does not unlock that ease. `ASERT_FLOOR=clamp-live-min-max`. MTP-11, the 2h MTP-future limit, and monotonic timestamps stay. Same-tick intervals are 1 ms. Integer LZ rungs cannot represent the 1.09× work that 90 s needs when hashrate sits between powers of two. Share vardiff stays integer LZ and is not a retarget. Do **not** keep a 32-bit (~4.29e9) lid — that froze GNFP under large CPU farms. A pool job's block target is this same next-work value. A share that misses it is not a block. The single-gap `bitsForBlock` helper is not the verify or template path.

Work of a block: `blockWorkBig(bits) => 2^{bits_fp}` as bigint. The chain with more work wins, whoever mined it. Equal work follows the lower tip hash (`FORK=work-then-lowhash`), not the block that arrived first and not which pool found it. A competing branch stays staged so a later heavier child can still win. A second genesis, or any chain that shares no block with the local tip, is downloaded when that peer is ahead.

Scale (90 s, opt-in B + prune): see [scale.md](scale.md). Tree A is O(miners) per block, not O(hashes). After 1000 confirmations, sample/B bodies drop; sealed vouts and pot remain. At ~10 MH/s that is still GB-class disk for headers + collated A-leaves + sealed txs, not one JSON object per hash.

Consensus spendable is **9 confirmations** (the minimum; ~9 min at 90 s). That depth is in `consensusFingerprint()`. `min_confirms` default **12** is third-party/merchant policy only (~18 min), not a consensus floor. B-spends wait for the same 9-conf consensus depth. 0-conf is merchant policy.

## Block budget

Counts and byte sizes are the public transaction. Applying these caps does not open a proof.

The normal per-block payee cap is **470** (T21 hidden payout). `floor(8,388,608 / 17,400)` is 482 and is not the cap. A larger row can only lower 470. Below `FRAME_MIN` (20,254,957, `ceil(B_MAX × 2.097)`) the live cap is the smaller of 470 and the hex-frame fallback. Today's IPC frame is 8 MiB, so `payeeCapLive()` stays **158**. The 16 MiB P2P fallback is also under 470, so that frame's live cap is unchanged. On the 8 MiB frame a coinbase output bound of live payees + 3 notes + 8 vault-withdraw rows is 169.

Every Flow send (kind send or transfer) has exactly 3 hidden outputs and the one public-zero decoy (C-708, 7 Dec 2026); any other shape is refused as `send_shape`. The third hidden output lets a wallet cut a coin in the same send (Jacob's Ladder) and makes every send look alike on chain. The 16-send byte reserve `R_BYTES` is 1,088,544: `16 × (53,412 + 14,622)`, where one hidden output is 14,622 bytes on chain.

The 16-send FS-1 reserve is **2,704** weight units. Verify weight is `25 + 25n` weight units for `n` inputs. The reserve prices the 2-input send with its 4 outputs: `16 × (75 + 4×23 + 2) = 2,704`. The headroom under the 36,000 weight-unit block cap, after that reserve and the 528 vault-withdraw reserve, is 32,768. `2 × W_IN` (40 wu) is not this reserve.

A `vaultProof` field is a rule of the kind (R46E-VP-1, 9 Dec 2026). Only a reward-claim and a withdraw that claims in the same transaction read it. On every other kind (send, transfer, lock, vote, leaf-vote, roll, b-spend) and on a coinbase the field is refused as `vault_proof_kind`, whatever its value, at the mempool, on the queue and in a block: nothing there binds or checks it. A transaction that carries a vault proof is weighed by its real FS-1 input count: `W_TX + (25 + 25n) + 23 × outputs + 4`, plus the 19 wu seal and 4 wu per retire proof on a withdraw that claims, where `n` is its number of inputs. The 4 is the claim's own leaf, so a withdraw that claims weighs 4 wu more than the same withdraw with no claim, never less (16 retire proofs, 1 input, 2 outputs: 181 wu without the claim, 185 wu with it). A claim on its own has no input and is weighed as `n = 1` (79 wu with its one output); a withdraw that claims with 1 input is unchanged, and one with 8 inputs weighs 175 wu more than it did when every vault-proof transaction was weighed as one input. Every spend tag is one FS-1 input and every kind pays at least 25 wu per input, so a block carries at most `36,000 / 25 = 1,440` spend tags. The fingerprint names both rules as the `vaultproof-v2` term of `BLOCK_BUDGET`.

The same rule covers every Reserve-only body field (R46E-VP-2, 9 Dec 2026), from one table in `crypto/spend.js` (`RESERVE_FIELD_KINDS`): a field rides only on the kinds whose rules read it and is refused as `reserve_field_kind` on every other kind and on a coinbase, whatever its value, on every path. `nullifier`: reward-claim, withdraw. `rootEpoch`: reward-claim, withdraw, leaf-vote. `earnEpoch`: reward-claim, withdraw, roll, leaf-vote. `rewardSig`: withdraw, roll. `ownerPub`: lock, withdraw, roll. `retireProof(s)`, `principalProof(s)`: withdraw. `piProof`, `vaultLockNote`, `lockAuth`: lock. `voteProof`, `voteSeq`, `voteParam`, `voteOutput`: leaf-vote. `choice`: vote, leaf-vote. `withdrawNonce`: withdraw. `capProof`, `voteProofs`: no kind (nothing reads either). A field a kind reads only beside another rides only with it (`RESERVE_FIELD_NEEDS`): `nullifier`, `rootEpoch` and `earnEpoch` ride on a withdraw only beside a `vaultProof`. A transaction's kind is its own `kind` field only: no rule reads the first output's label in its place, and an output with a Reserve kind label (lock, vote, withdraw, roll, leaf-vote, reward-claim) that is not the transaction's own kind is refused as `kind_label` (a withdraw that claims may carry the one reward-claim note). An FS-1 Reserve action (lock, vote, withdraw, leaf-vote) pays the 19 wu seal and 4 wu per leaf (lock outputs, or retire proofs on a withdraw) on top of `W_TX + (25 + 25n) + 23 × outputs`; a send's weight is unchanged. The reserve caps do not move: 32 Reserve transactions at the largest shape stay far below the 36,000 wu block cap, and `R_WEIGHT` and the 528 wu reserve are not derived from these terms. The fingerprint names these rules as the `reservekind-v1` term of `BLOCK_BUDGET`, and carries a digest of the tables beside it (the `rfields` term), so a table row cannot change without the token.

Body keys by kind (R46E-VP-3, 9 Dec 2026). A kind is a string: a `kind` that is present and is not a string is refused as `kind_form` before any rule reads it; a transaction with no `kind` is refused as `kind`. Each kind has a list of the top-level body keys it may carry (`crypto/spend.js` `KIND_BODY_KEYS`; `specs/law.md` states the lists), and any other known key on that kind is refused as `body_key_kind` on every path. A key no kind knows stays `unsigned`; a Reserve-only key on the wrong kind stays `reserve_field_kind` or `vault_proof_kind`. A short field (a label, an address, a count, a flag, a signature, a hash) is a boolean, a number, or a string or bytes of at most 256, or it is refused as `body_key_form`. The `rfields` digest covers the lists, the short-field list and its bound. Bound fields (R46E-VP-4, 9 Dec 2026), on every path (queue, relay, mempool, block, load): outside a withdraw a transaction's `id` is exactly its label (`crypto/tx_label.js`), always present, or it is `id_label`; a send or transfer states `maxLevy` equal to its `fee` in the same form, or it is `max_levy_bind`, and no other kind carries the key; a lock or withdraw with `fs1` and a `sig` or `signature` is `sig_fs1`; the secret names go through the kind lists. A body posted straight to the queue carries its label; the wallet routes set it.

## ADMITv3 membership

A send uses a live ADMITv3 proof. The rules below are the wire checks that stay in place.

A flow spend on this book presents FS-1 records (wire byte `0xF1`), the FS-1 blob and one anchor. Proof bytes that are not an FS-1 record are `admit_version`, for every byte alike: in a block, on load and on a fork before the other body rules, and on the mempool and the queue after them. There is no other spend proof and no verifier for one. The fingerprint leaf is FS-1: `O || I || C` (96 bytes) on Ed25519, with `I = E(Hp(admitPub))` under `shear-admit-Hp`, on the Selene/Helios cycle (`ADMIT_CYCLE=fs1-selene-helios`, Selene width 38, Helios width 18, depth 7). There is no `RING_SIZE` in the fingerprint.

Verifier: the native FS-1 verify, against the FS-1 root of the admit set at the anchor. A sampled subset fails (`admit_membership`). A flow that presents no proof stays `admit_membership`. Reused `spendTag` fails (`admit_link_tag`). Sealed vin must not name the spent note (`prev`/`index`/`noteCommit`/`dest20`/`address`/original C).

Notes that enter `J`: coinbase hash / pot / levy, Flow pays, dummy value-0 notes, and Reserve money notes that carry `admitPub`. Spent notes stay in `J`; double-spend is a repeated spend-tag.

Coinbase root. Every coinbase carries `jroot`, the FS-1 root (Selene/Helios, the tree of the fingerprint leaf above) of `J` after the block's notes join, in block, transaction and output order. While `J` is empty the root is 32 zero bytes. A coinbase with no `jroot`, or one that is not this root, is `coinbase_root`. An FS-1 spend at an anchor is verified against the `jroot` of that anchor's block. The fingerprint token is `JROOT=fs1`. There is no second root.

Thin set: while sealed note count is below **10,000**, public copy must say the membership set is thin. Mining (hash bonus) is how the set grows.

Reject reasons on `verifyBlock` / mempool: `silent_id_on_chain`, `admit_membership`, `admit_link_tag`, `range_proof`, `commit_sum`.

## Addresses

Rest-frame HRP `shear` (`shear1`) — never a login, never a vout. Silent ID `she1` is a versioned payment code (scan+spend pubs); the short 20-byte fingerprint is display-only and is not sufficient to pay. On-chain dest **`ssa1` only**. `verifyBlock` / `admitMempool` check typed HRP on every address field (vin/vout/from/to/miner/sample). HRP `she` → `silent_id_on_chain`. HRP `shear` → `rest_frame_on_chain`. `containsShe1` on JSON is not the consensus check. Spend sig is Ed25519 over the compact body; openings are not persisted. Memo is keyed by the stealth shared secret, not dest20. Fingerprint pins: `DEST_HRP_SSA_ONLY=1`, `SPEND_SIG_ONLY=1`, `MEMO_NOT_DEST_KEYED=1`, `HASH_TX_LIVE=1`.
