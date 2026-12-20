# Shear book law

Frozen numbers. `consensusFingerprint()` pins every line. A later flip is a new book.

Network: `shear-testnet-v12` (privacy-class). Previous book `shear-testnet-v11`. Frozen `shear-testnet-v9`, `shear-testnet-v8`, `shear-testnet-v6`, `shear-testnet-v5`, `shear-testnet-v4`, and `shear-testnet-v2` are different books. v8 and v9 do not soft-merge. Mainnet `shear-v1` genesis is `2026-12-21T14:00:00+00:00` (GMT; `2026-12-21T14:00:00Z`). It moves only with Raskul's sign-off on the mainnet pins. Do not emit before that instant. invent-must-not-return is unchanged by the v10 cut.

## Numbers

| Pin | Value |
|-----|--------|
| `T` | `90_000` ms |
| `BLOCK_SUBSIDY_NANOS` | `100_000_000_000` (1 SHE, 11 decimals). The pot of epoch 0 only; a later block's pot is its epoch's scheduled pot (next rows). |
| `POT_START_NANOS` | `100_000_000_000` (1 SHE). The pot of every block in epoch 0. |
| `POT_STEP_NANOS` | `1_000_000_000` (0.01 SHE). Each epoch's pot is this much smaller than the one before. |
| `POT_FLOOR_NANOS` | `20_000_000_000` (0.2 SHE). The pot never goes below it. |
| Pot schedule | `pot(epoch) = max(POT_FLOOR_NANOS, POT_START_NANOS - epoch * POT_STEP_NANOS)`: 1 SHE in epoch 0, 0.99 SHE in epoch 1, and 0.2 SHE from epoch 80 on. `epoch = floor(block height / (epoch days * 960))` from genesis. The boundary is the first block of the next epoch. That block seals the tally, and its own block reward uses the new hash bonus. The hash bonus is the only vote. The epoch length is per book: 4 days on this testnet book (`EPOCH_DAYS=4`), 150 days on mainnet (`EPOCH_DAYS=150`). A coinbase whose pot is not its epoch's is refused (`pot_sched`). Tokens `POT_SCHED` and `EPOCH_DAYS`. |
| `HASH_BONUS_NANOS` | `1` (10⁻¹¹ SHE). Kill every 10⁻¹⁰ line. |
| `HASH_BONUS_VOTE_DELTA_NANOS` | `1` |
| `HASH_BONUS_NANOS_FLOOR` | `1` — FLOOR 1. A vote that would set the unit below 1 is invalid. The unit moves only by passed votes, 1 rho per vote, no ceiling. |
| `SHE_PUBLIC_DIGITS` | `8` (sealed book still holds 11) |
| `SPENDABLE_CONFIRMATIONS` | `9` |
| `SAMPLE_PRUNE_CONFIRMATIONS` | `1000` |
| Reorg checkpoints | First frozen hash at height **1000** (prune floor), then every **400** blocks (bootstrap cadence). A heavier fork that replaces that hash is `reorg_checkpoint`. |
| Vault seal | Same freeze: first at height **1000**, then every **400**. `vaultSeal` = Reserve commitment + checkpoint hash (optional vault-genesis hash). Forks that diverged before that freeze get no vault (`no_vault`) and cannot unlock the sealed pot. Adopt of a history that lacks seal ancestry is `reorg_vault_seal` (or `reorg_checkpoint` if the hash itself moved). The vault stays on the master chain from genesis; replay never wipes it. Tip **below 1000** has no seal yet. |
| `GENESIS_BITS` | `17` day-0 seed only (match asert.js). v10's closed soak seeded `15`. Not a hashrate equilibrium and not `log2(H×90)`. Packed Q16.16 on the wire. Floor 4, ceiling 256. Ongoing step is genesis-anchored `aserti3-2d` (`ASERT_STEP=aserti3-2d`) with `τ=2h` (`ASERT_TAU_MS=7200000`). The median-11 step and its ±1 lid were v11's and are a closed book. This testnet has no lid (`ASERT_HARDEN=0`, `ASERT_EASE=0`); mainnet harden stays 6 and mainnet ease stays 1. A candidate whose own timestamp is more than `8·T` after its parent may be up to 2 bits easier (`ASERT_EMERGENCY=2`), and the next child returns to the full quote. Unpacked work stays inside the floor and the ceiling (`ASERT_FLOOR=clamp-live-min-max`). Child bits come from the genesis anchor and the block's own timestamp, never from the parent's bits. Hashrate fluctuates. 288 blocks is not a Ready bar. |
| `LIVE_MIN_BITS` | `4` |
| `MAX_BITS` | `256` |
| `SHARE_FLOOR_BITS` | `8` |
| `MAX_SHARES_PER_BLOCK` | `65536` (v11). Direct from the closed v10 cap of `8192`. The 32768 rung is cancelled. Do not soft-merge 65536 onto v10. |
| `MAX_HASH_UNITS_PER_BLOCK` | `2^28` (`268435456`). Not `65536 * 2^SHARE_FLOOR_BITS`. `HASH_BONUS_NANOS` stays `1`. |
| Locked return | Per π leaf: a lock is whole π leaves of `PI_SHE_NANOS` (`314_159_265_358`) each. An epoch is 16 periods (`VAULT_PERIODS_PER_EPOCH`). A stake claim names one leaf and one period and mints `floor(PI_SHE_NANOS * bps * periodBlocks / (epochBlocks * 10000))` on its own transaction. Each claim is floored on its own, so the 16 claims of an epoch are not `floor(PI_SHE_NANOS * bps / 10000)`. The period a lock arrives in is paid pro rata, once, inside the withdraw: the same floor with `heldBlocks` in place of `periodBlocks`. The bps figure is for the whole epoch and is not scaled by a day count. The epoch is 4 days on this testnet book: `epochBlocks` is 3840 and `periodBlocks` is 240 (`RESERVE_REWARD=4d-bps-floor`). |
| Oracle | Fixed at genesis **281** bps until `ORACLE_ACTIVATION`. After that height, the 3b miner median: one week by duration (mainnet 6720 blocks at 90 s; testnet the same week-of-epoch fraction, 179 blocks), selected by height, per-bank 2/3 of the window, 10 of 14, plain average, bounds −1% to +100%, floor 0. |
| Late lock | A lock made before the cutoff is paid that epoch's stake reward pro rata from when it was made. A lock made after the cutoff has no stake reward that epoch. It is a lock of the next epoch: it joins the lock set at that epoch's first block with no new lock from the holder, has that epoch's sixteen stake claims, votes in that epoch, and its principal unlocks when that epoch ends. Its unlock period is the first period after that epoch, at every door (node, contract and wallet). A lock opened before the cutoff keeps its locked return through period 16. A lock opened in the cutoff has no locked return that epoch and the whole locked return of the next. The cutoff is per book: the last quarter of the epoch on this testnet book (the last day of 4). |
| Late lock, mainnet | The cutoff on mainnet is the last 28 days of its 150-day epoch. |
| Dest HRP | `ssa` on chain only |
| Extra mint | `shear-reserve-v1` withdraw only, amount-bound |
| Pool fee | This public pool: 100 bps of the block's scheduled pot (its epoch's subsidy); rest PROP to hasher dests |
| MTP | last 11 timestamps + 2 hours future |
| Levy cap | 0.001 SHE, 100% to that block's miners (work split when the round has shares; one public finder-fee note when it does not). No vault fee share. |
| Levy quote | The wallet sets each fee from the transaction weight and the mempool fullness. There are no tiers. The chain enforces only the weight-based floor and the 0.001 SHE cap. |
| Premine | none |
| `setTip` | forbidden |
| `HASH_TX_LIVE` | `1` (forbidden to flip to 0) |

Fingerprint also pins:

```
NETWORK=shear-testnet-v12
FORK=work-then-lowhash
HASH_FN=ShearHash-v3
HASH_TX_LIVE=1
HASH_UNIT_FLOOR=1
POT_PROP=shareBatch
POT_SCHED=lin-epoch:start=100000000000:step=1000000000:floor=20000000000:epochDays=4
EPOCH_DAYS=4
POOL_FEE_MAX_BPS=200
DEST_HRP_SSA_ONLY=1
SPEND_SIG_ONLY=1
MEMO_NOT_DEST_KEYED=1
AMOUNT=confidential
DUMMY_OUTS=1
SEND_SHAPE=3+1
BLOCK_BUDGET=rbytes1088544,rweight2704,bmax9659016,payee158,coinbase169,vaultproof-v2,reservekind-v1,rfields88e00d56
SHARE_BATCH_FORM=packed-canonical,json-refused,spill-hspw1
ENC_SHARE=v5+work7
SHARE_UNITS=2^bits
HASH_OWED_SPILL=witness-v2
DANDELIONPP=1
VIEW_TAG=1
KDF=argon2id-shewall
RESERVE=shear-reserve-v1
RESERVE_EVM=1
RESERVE_REWARD=epoch-bps-floor
RESERVE_REWARD=4d-bps-floor
ORACLE=basket-mean-14
RESERVE_RATE=epoch-fixed:quorum=10:genesis=281:floor=0:trim=0:root=<bundle-root>
VORTEX=vort1-pin
VORTICE_NO_MINT=1
LEVY_CAP=0.001-SHE
LEVY_SPLIT=100-finder-work,empty=public-finder-note
ADMIT=ADMITv3
ADMIT_KEY=secret-delta-v2+base-per-index
BITS=q16.16
ASERT_TAU_MS=7200000
ASERT_STEP=aserti3-2d
ASERT_HARDEN=0
ASERT_EASE=0
ASERT_EMERGENCY=2
ASERT_FLOOR=clamp-live-min-max
SHARE_FLOOR_BITS=8
MAX_SHARES_PER_BLOCK=65536
SPEND_SIG=ed25519-shear-spend-v2
LOCK_AUTH=ed25519-shear-lock-owner-v2
COINBASE_KEY=mine-base-v1
POOL_WITHDRAW=refused
```

The list is this testnet book's (`shear-testnet-v12`, 4-day epochs). `<bundle-root>` stands for the observation root of the oracle bundle the build carries. Mainnet differs where its book does: `NETWORK=shear-v1`, `POT_SCHED=lin-epoch:start=100000000000:step=1000000000:floor=20000000000:epochDays=150`, `EPOCH_DAYS=150`, `RESERVE_REWARD=150d-bps-floor`, `ASERT_HARDEN=6`, `ASERT_EASE=1`, and its own `GENESIS=2026-12-21T14:00:00+00:00`; every other token is the same on both books. The oracle activation (`fixed`) is a field of the `RESERVE_ORACLE` token. Lag-1 share batches are a block rule of this document, and this public pool's own 100 bps construction rate is not required of other pools; neither is a fingerprint token.

v12 consensus caps a pool fee at `POOL_FEE_MAX_BPS` (200) of that block's subsidy. Carried pot is not part of the fee base. This public pool still constructs at 100 bps.

The `vaultproof-v2` term of `BLOCK_BUDGET` is two rules. Vault proof kinds: a `vaultProof` field is read only by a reward-claim and by a withdraw that claims in the same transaction; on every other kind, and on a coinbase, the field is refused as `vault_proof_kind`, at any value, at the mempool and in a block. Vault proof weight: a transaction that carries a vault proof is weighed by its real FS-1 input count, `2 + (25 + 25n) + 23 per output + 4`, plus `19 + 4 per retire proof` on a withdraw that claims, where `n` is its number of inputs (one admit proof and one spend tag each) and a claim with no input counts as `n = 1`. The 4 is the claim's own leaf: a withdraw that claims weighs 4 more than the same withdraw with no claim, never less. Every spend tag in a block therefore costs at least 25 weight units, so one block carries at most `36,000 / 25 = 1,440` spend tags.

The `reservekind-v1` term of `BLOCK_BUDGET` is three rules. Own kind: a transaction's kind is its own `kind` field and nothing else; an output label never sets it, and an output that carries a Reserve kind label (lock, vote, withdraw, roll, leaf-vote, reward-claim) other than the transaction's own kind is refused as `kind_label`, except the claim note on a withdraw that claims in the same transaction. Reserve field kinds: each Reserve-only body field rides only on the kinds whose rules read it, and on every other kind, and on a coinbase, it is refused as `reserve_field_kind`, at any value, at the mempool and in a block. The table is: `nullifier` on reward-claim and withdraw; `rootEpoch` on reward-claim, withdraw and leaf-vote; `earnEpoch` on reward-claim, withdraw, roll and leaf-vote; `rewardSig` on withdraw and roll; `ownerPub` on lock, withdraw and roll; `retireProof`, `retireProofs`, `principalProof` and `principalProofs` on withdraw; `piProof`, `vaultLockNote` and `lockAuth` on lock; `voteProof`, `voteSeq`, `voteParam` and `voteOutput` on leaf-vote; `choice` on vote and leaf-vote; `withdrawNonce` on withdraw; `capProof` and `voteProofs` on no kind. A field a kind reads only beside another field rides only with it: `nullifier`, `rootEpoch` and `earnEpoch` ride on a withdraw only beside a `vaultProof` (the withdraw that claims), and on a withdraw with none they are refused as `reserve_field_kind`. Reserve action weight: an FS-1 lock, vote, withdraw or leaf-vote is weighed `2 + (25 + 25n) + 23 per output + 19 + 4 per leaf`, where a lock's leaves are its lock outputs and a withdraw's are its retire proofs, and one more for its claim when it carries a vault proof (the same weight the `vaultproof-v2` paragraph gives); a send keeps `2 + (25 + 25n) + 23 per output`. The `rfields` term beside `reservekind-v1` is the first 8 hex digits of the SHA-256 of the field table, the beside-rule and the output-label table written as one sorted line (`crypto/spend.js` `reserveFieldTableText`), so a row cannot change with the token left as it was.

Body keys by kind (R46E-VP-3, 9 Dec 2026; the same `rfields` term covers it). A kind is a string: a transaction whose `kind` is present and is not a string (an array, a number, an object, a boolean) is refused as `kind_form` before any other rule reads it. A transaction with no `kind` is not a v12 kind and is refused as `kind`. Each kind has a list of the top-level body keys it may carry, one table in `crypto/spend.js` (`KIND_BODY_KEYS`), and any other known key on that kind is refused as `body_key_kind`, at any value, at the mempool and in a block. A key no kind knows is `unsigned`, and a Reserve-only key on the wrong kind keeps `reserve_field_kind` or `vault_proof_kind`. The common keys are `id`, `kind`, `fee`, `vin`, `vout`, `from`, `to`, `nanos`, and the keys of a signed form: `sig`, `signature`, `spendPub`, `open` and `portalOpen`. An FS-1 spend adds `anchor`, `excess`, `fs1`, `admit_proof`, `admit_proofs` and `spendTag`. The lists: send and transfer: `id`, `kind`, `fee`, `maxLevy`, `vin`, `vout`, the FS-1 keys, `memoCt`, `memo`, `payer`, `bFlag`, `bExtra`, `unit`, `nonce`, `tag`, `memoH`. A send names no address and no amount: `from`, `to`, `nanos`, `changeNanos` and `amount` on a send are refused as `body_key_kind`, and its `memo` is only the flag the sealed row carries (a boolean; a memo in the clear is `body_key_form`). lock: the common keys, the FS-1 keys, `programId`, `portalId`, `payoutPortalId`, `dest20`, and its Reserve fields. vote: the common keys, the FS-1 keys, `programId`, `portalId`, `payoutPortalId`, `payer`, `choice`. withdraw: the common keys, the FS-1 keys, `programId`, `portalId`, `payoutPortalId`, `dest20`, `mint`, and its Reserve fields. roll: the common keys, `programId`, `portalId`, `payoutPortalId`, and its Reserve fields. leaf-vote: `id`, `kind`, `fee`, `vin`, `vout`, `from`, `payer`, the FS-1 keys, `programId`, `height`, and its Reserve fields. reward-claim: the common keys less `from` and `to`, `programId`, `portalId`, `payoutPortalId`, `mint`, `proof`, and its Reserve fields. b-spend: the common keys, the FS-1 keys, `bFlag`, `bExtra`, `unit`, `nonce`, `tag`, `memoH`, `dest20`, `leaf`, `proof`, `index`, `commitHeight`, `commitHeader`, `commitRootA`, `commitRootB`. claim: the common keys. A coinbase has its own list (its rows, roots and ledgers) and carries no key of a spend. On the kinds that may carry them, `from`, `to` and `nanos` are draft keys: the sealed row does not keep them (a reward-claim keeps `nanos`). Short fields: `id`, `from`, `to`, `nanos`, `fee`, `maxLevy`, `anchor`, `sig`, `signature`, `memo`, `payer`, `changeNanos`, `amount`, `bFlag`, `unit`, `nonce`, `tag`, `memoH`, `programId`, `portalId`, `payoutPortalId`, `dest20`, `mint`, `height`, `index`, `commitHeight`, `choice`, `voteSeq`, `voteParam`, `earnEpoch`, `rootEpoch`, `nullifier`, `ownerPub`, `rewardSig` and `withdrawNonce` are each a boolean, a number, or a string or bytes of at most 256, and any other form is refused as `body_key_form`. That is a bound on size and form only. Bound fields (R46E-VP-4, 9 Dec 2026; the same `rfields` term, table text `v3`). The id is the label: outside a withdraw, a transaction's `id` is exactly its label (`crypto/tx_label.js`: `tx-` and 13 hex digits of a hash of the sealed body less the id), always present, or the transaction is refused as `id_label`; the block row stores the id, so a row with it and a row without it would be two rows for one transaction. A withdraw signs its own id (`reserveDigestSuffix`). The levy ceiling is the fee: a send or a transfer states `maxLevy`, and it is its `fee`, the same number in the same form, or it is refused as `max_levy_bind`; no other kind carries `maxLevy`. The FS-1 proof signs the fee, so the ceiling the levy rule reads is signed with it. No signature beside an FS-1 proof: a send, a transfer and a leaf-vote carry no `sig` or `signature` (`body_key_kind`), and a lock or a withdraw that carries `fs1` and a `sig` or `signature` is refused as `sig_fs1`. A vote, a roll, a reward-claim and a b-spend are signed forms and keep theirs. The names of openings and local secrets go through the lists like any key: `spendPub`, `open` and `portalOpen` ride only on the kinds with the signed-form keys, and every other such name on a posted transaction or a block row is `body_key_kind`. Order of the body rules: a key that has its own named refusal keeps that refusal. At each door (the node's queue, the mempool, the block check, the append) the rules that name a field or a fault of their own answer first (`kind_form`, `remainder_lock`, `reserve_field_kind`, `vault_proof_kind`, `kind_label`, `unsigned`, and every later rule of the door: the proof, levy, receipt, mint and Reserve rules), and a transaction or block that all of them pass is then judged last by three rules in this order: the kind's key list and short forms (`body_key_kind`, `body_key_form`, `sig_fs1`), the levy ceiling (`max_levy_bind`), the label (`id_label`). So no door takes a body the lists refuse, and no named rule is hidden behind them; a wrong label says nothing about what is wrong, so it is the last verdict of all. The older `max_levy` refusal (the levy due is above the stated ceiling) runs before these: on a send whose ceiling is its fee it cannot answer, because a fee below the levy due is already `levy`; it answers only for a copy whose `maxLevy` was lowered below the levy due, or a `maxLevy` on another levied kind, and both are bodies the last rules refuse as well.

v12 share credit is `ENC_SHARE=v5+work7`, `SHARE_UNITS=2^bits`, and `SHARE_CREDIT=nonce-hi-le`. The little-endian high byte of the share nonce (header offset 119) is the credited width `b`. A validator credits `2^b` only when that byte is `b`, the packed claim is `b`, and the dest-bound digest meets `b`. Legal `b` is `[SHARE_FLOOR_BITS, SHARE_BMAX]` with `SHARE_BMAX = min(52, floor(log2(MAX_HASH_UNITS)))`. A live cache hit binds that nonce to its noteCommit and that same width. `skipPow` does not credit a row that has no such proof. A sealed shortfall that this block's hash budget does not pay is an owed row on the coinbase (`HASH_OWED=noteCommit-carry`). Any later producer pays parent rows from `HASH_OWED_DRAIN` (1/2) of the same budget, oldest first. Fresh credits take the rest, pro-rata. An unused side spills to the other side. A balance below one floor share (`HASH_OWED_DUST`) stays on that noteCommit. After every row at or above the floor is handled, spare budget pays those rows oldest first, even below the floor (`HASH_OWED_SUBDUST=spare-fifo-v1`). `HASH_OWED_CARRY=v1` keeps every unpaid nano on its note. `HASH_OWED_INLINE` packs payable rows first, then sub-dust rows, in node memory. The coinbase wire carries only `hashOwedRoot` (`HASH_OWED_WIRE=root-v1`). A full node replays the map from each block's sealed fresh-credit record (`HASH_OWED_RECOVER=sealed-credits-v1`), at the hash-bonus unit live before that block (`HASH_OWED_UNIT_HISTORY=per-height`), and checks the sealed accepted-unit total (`HASH_ACCEPTED_UNITS=validated`). Hash mint capacity is `max(MAX_HASH_UNITS, HASH_OWED_SCALE_K * lowerMedian)` of sealed accepted units over `HASH_OWED_SCALE_WINDOW` (`HASH_OWED_BUDGET_SCALE=v1`) and never drops below `MAX_HASH_UNITS`. A public dust pot and a public overflow scalar are rejected. The fee does not apply to this bonus. Slot-1 expiring shares that do not get a seat, up to one batch of `MAX_SHARES_PER_BLOCK`, are `hashSpill` (`HASH_OWED_SPILL=witness-v2`). Their full credit is an owed row at that height and is not taken from this block's hash budget. The next block pays that row once. Seal-once: a unit of work is one (header, nonce) pair, and a block may seal a unit once, in its `shareBatch` or in its `hashSpill`, and never a unit its parent's `shareBatch` sealed. A block that seals a unit again is refused (`share_pow`). Owe past that one batch is `lostWork`. A row that cannot bind as slot 1 stays off the template and is not minted. The pool file `window-owed.json` is the queue until that block seals. It is not a mint.

Mainnet `shear-v1` uses the same privacy-class law with `NETWORK=shear-v1` and `GENESIS=2026-12-21T14:00:00+00:00` (GMT; `2026-12-21T14:00:00Z`). `HASH_TX_LIVE=1`. `HASH_BONUS_NANOS=1`. The hash bonus moves 1 rho per passed vote with no ceiling and floor 1. A down vote at 1 stays at 1. The bonus does not turn off. Governance only: votes cannot move the pot schedule. Clients refuse to emit before that instant.

## Hash unit (proven)

A **hash** is one ShearHash-v3 digest of the frozen 128-byte job header with a unique nonce.

A **unit** is `HASH_BONUS_NANOS = 1`.

Share difficulty binds hasher identity. The floor target is
`meetsTarget(sha256("shear-share-dest-v1" || ShearHash(header) || noteCommit), SHARE_FLOOR_BITS)`.
`noteCommit = sha256("shear-note-commit-v1" || dest20)`. Changing dest or noteCommit
invalidates the share. A third-party pool cannot restamp hasher dest on a stolen nonce.
Block POW stays ShearHash-v3 of the 128-byte header.

A digest that meets `SHARE_FLOOR_BITS` on that dest-bound hash is worth `units(share) = 2^SHARE_FLOOR_BITS`.
Inclusion of a hasher in `shareBatch` is the finder's (like txs). Omitted work is not minted
to the operator; operator `kind:hash` notes still require dest-bound POW on the operator dest.

Forbidden: count from `clientHashes`, banners, thread counts, or a number the template author typed. `applyMinerSelfRate` is not a credit path. `roundActualHashes` has no client-hash branch. After one valid share the bonus may not jump to a reported counter.

Lag-1: ShearHash-v3 key K includes `continuity_root` and `merkle_root`. This-round shares must not write this-round `continuity_root`.

Block N pays the shares proven on the frozen job header of the previous open round (parent sealed header; nonce replaced per share; no restamp).

The share body (the `v5` of `ENC_SHARE=v5+work7`) is `note_commit || nonce_u64le || lz_u8` (optional view tag). The work frame (`ENC_SHARE_WORK`, frame type 7: the `work7`) adds credited bits, and those bits are `2^bits` units when the dest-bound hash meets them. Wire and disk store packed frames, not one JSON object per share. `shareBatch` max `MAX_SHARES_PER_BLOCK`. Canonical order is `(noteCommit, nonce)`. Over-cap inclusion keeps higher hash-share weight; equal weight breaks on sha256(noteCommit || nonce), not on a low dest20. Duplicate nonce = `dup_share`. Tree A stays `note_commit+u64count`; count must equal summed units for that dest; mismatch = `hash_bonus`.

`skipFlow` when buried && samplesPruned may skip `shareBatch` bodies. It may not skip hash vouts / `ssa1` checks. IBD of a pruned height is assume-valid after 1000. Full nodes validate `shareBatch` until prune-1000; money vouts forever.

Work of a block: `blockWorkBig(bits) => 2^{bits_fp}` (Q16.16 packed header bits). More work wins, whoever mined it. Equal work follows the lower tip hash (`FORK=work-then-lowhash`).

## Spend

`verifyDestOpening` is not authority. Spend is Ed25519 on the existing spend seed over `SHA256("shear-spend-v2" || u32le(len(network)) || network || genesisHash || packDigest(tx without sig/open))`. `network` is the book name in UTF-8 and `genesisHash` is the 32-byte hash of that chain's height-1 block, so a signature for one book or one genesis is not a signature for another. A signer or verifier that is not given both refuses; there is no default network. Missing/bad sig = `unsigned`. `claim` stays unfunded-off. Backup name is `shewall.bin`.

A vault lock is owned by `lockAuth`: `ownerPub(32) || sig(64)`, Ed25519 by the per-lock owner key over the raw bytes `"shear-lock-owner-v2" || u32le(len(network)) || network || genesisHash || portalId || vaultLockNote || u64le(lockEpoch) || u64le(2701)`. `network` and `genesisHash` are the same pair the spend signature names. `portalId` is `SHA256("shear-portal-id-v1" || dest20)` and `dest20` is the hash of the signing key, so the signer cannot be swapped. `vaultLockNote` is the whole 64-byte lock note: the leaf key point, then the leaf commitment; the vault tree stores exactly these bytes, so a relay or a block author cannot replace the key point. `lockEpoch` is the chain epoch of the block the lock is mined in, derived from the vault clock and the block time, never a field the locker writes; a lock signed for one epoch is `unsigned` in the next. The node (`reserveAuth`, in the mempool and in block verify), the Reserve contract (`_lockAuthOk`) and the wallet build the same bytes; `crypto/vectors/lock_owner_msg.txt` is the shared vector. A signer or verifier that is not given the network, the genesis hash, the 64-byte note and the epoch refuses; there is no default. Fingerprint token `LOCK_AUTH=ed25519-shear-lock-owner-v2`.

Miner login is `ssa1.worker`. `she1` login is RAM-only and must resolve to an owned rotating `ssa1`. Payout dest is never `encodeDest(she1.hash20)`. Spend authority is Ed25519 over `shear-spend-v2 || u32le(len(network)) || network || genesisHash || packDigest`; openings are local-only and stripped before chain.bin / P2P / public RPC. Memo is not dest-keyed. Amounts are confidential (Pedersen C + range proof). Dest HRP on chain is `ssa` only (`she` → `silent_id_on_chain`, `shear` → `rest_frame_on_chain`).

## Reserve

Withdraw: `vout.nanos = PI_SHE_NANOS * leaves + arrival part`, where `leaves` is the count of π leaves the withdraw retires and the arrival part is defined below. Idle adds 0 reward. Epoch ended. Bonus enacted first. `epochBps` stays at the genesis 281 bps until the oracle activation height. After that, the boundary commits the plain average of the 3b per-bank medians. A vote does not set it. A coinbase observe is `observe_unattested`. `dataDir/oracle-snapshot.json` does not set it. `verifyBlock` does not read `reserve/latest.json`. There is no per-epoch step and no aggregate cap. A source outside −1%..+100% is `bad_rate`. Fewer than 10 banks with a 2/3 supermajority keeps the previous rate. The rate is floored at 0% so a lock never reduces principal. Wrong nanos = `mint_amount`. `wrapMintForbidden` stays. Third-party vortice cannot mint. `gateVorticeRegister` `ok: false` fails the block. The locked return is not coinbase-minted: a stake claim mints on its own transaction (kind `reward-claim`), and the arrival part mints inside the withdraw. A stake claim whose amount is not the period figure below is `stake_reward`. Transaction fees are not a vault balance and are not a reward source. Principal stays in the user's time-locked note.

A lock is whole π leaves, `PI_SHE_NANOS` each, and the principal stays the locker's. The locked return is paid per leaf, in two parts.

- Stake claim. An epoch is 16 periods (`VAULT_PERIODS_PER_EPOCH`), so `periodBlocks = epochBlocks / 16`: 240 of 3840 blocks on this testnet book, 9000 of 144000 blocks on mainnet. A stake claim names one period and proves one leaf in the lock set frozen at the start of that period. It mints `floor(PI_SHE_NANOS * epochBps * periodBlocks / (epochBlocks * 10000))`, one floor over the whole product, with the `epochBps` of the epoch that period is in. Each claim is floored on its own. A leaf has 16 claims an epoch, one per period, and never one claim of `floor(PI_SHE_NANOS * epochBps / 10000)`.
- Arrival part. The period a lock is mined in is paid once, inside the withdraw that retires the leaf. A lock in the first 1920 blocks of period 1 on mainnet, or the first 80 blocks of period 1 on this testnet book, is paid that period's full locked return: `floor(PI_SHE_NANOS * epochBps * periodBlocks / (epochBlocks * 10000))`. A later lock in the period is pro rata: `floor(PI_SHE_NANOS * epochBps * heldBlocks / (epochBlocks * 10000))`. `heldBlocks` runs from the next day boundary at or after the lock height to the end of that period. That day is 24 blocks on this testnet book and 960 blocks on mainnet. Periods 2-16 stay on that pro-rata stub. The arrival part is 0 when the lock is mined on a period boundary, or when that day boundary is at or after the period end. A grace-window lock is not in the period-start snapshot, so it does not vote.

Vector, this testnet book (`epochBlocks` 3840, `periodBlocks` 240): one π leaf = `314_159_265_358`, bps = 281. One stake claim = `551_742_209`. The 16 claims of one epoch = `8_827_875_344`; the single whole-epoch floor would be `8_827_875_356`, and the chain does not pay it. A lock mined at height 250 has its arrival part from height 264 to height 480, 216 blocks = `496_567_988`.

`liveHashBonusNanos` floor = 1. A down vote at 1 stays at 1. A unique larger count among up, down and stay wins, even by one. Any tie for first, or no votes, leaves the unit unchanged. There is no quorum and no two-thirds bar. Each one-π lock casts one vote. Votes still ±1 per epoch. Votes never touch the pot or its schedule.

## Pool money

Coinbase `kind:pot` is PROP across dest20 in `shareBatch`. Hasher dests receive the pot minus pool-fee. The pot is the scheduled pot of the block's epoch (Numbers: pot schedule), plus any carried pot. Pool dest receives only pool-fee bps (this pool: 100 bps of that block's scheduled subsidy; carried pot is not in the fee base). A block that pays the whole pot to the pool dest is invalid. “Pull from pool” is not a mint and not the pot.

## Copy (keep)

- One proven share-hash mints units; user txs are signed Flow.
- Full nodes validate shareBatch until prune-1000; money vouts forever.
- Revolving dests. Flow sends are live: a send is funded only by an ADMITv3 full-set (FS-1) spend.
- PoW elects the tip. The pot is the epoch's scheduled subsidy, PROP. Hash units are proven PoW. The Reserve's locked return on a stake claim is the only other mint, amount-bound.
- GPU/ASIC refuse is pool share-gate only, not consensus.
- Admin is TOTP + password. Host header is not authorization.

## Forbid

`setTip`, wrapping SHE, third-party mint, `HASH_TX_LIVE` set to 0, `shear1` in a vout, recutting Shear-Miner 1.0/1.1, merging v2 into v1, `liveHashBonusNanos < 1`, paying the whole pot to the pool dest.
