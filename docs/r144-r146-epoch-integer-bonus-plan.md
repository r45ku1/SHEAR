# R144, R145, and R146: one epoch clock, integer consensus arithmetic, hash-bonus floor 0

Research and design plan only. A later job can implement it after combined-1120 has landed. This document does not change product code, pins, consensus behaviour, genesis bytes, or the whitepaper. It is not approval to build, pin, push, or merge.

Public rows, band 2, type Y, live status TO DO. They stay TO DO.

- R144. One epoch clock for pot and Reserve. The epoch is measured in blocks from genesis.
- R145. Consensus arithmetic in integers only, and no local-clock fallback for a header with no timestamp.
- R146. Hash-bonus floor 0.

Tip this plan was read at: `be5c4713216df81c3fa7f2b626c6e408a891fa44` on `feat/shear-testnet-v12`. Remote name `forgejo` only. Branch of this plan: `grok/r144-r146-plan`.

The whitepaper sentences below were re-read at that tip (`site/whitepaper/whitepaper.md`). The channel gap inventory's rows G9, G12, and G36, and its paper-ahead lines for these three rows, name the same gaps. Those inventory lines were written against an older tip. This plan does not copy them where the code has moved. `ROADMAP.md` is not in this tree. Status in this document is the job's status: TO DO.

## A. Clocks today

There is not one epoch clock. Pot, Reserve rate commit, Reserve enact, and the vault's millisecond view use header timestamps against genesis time. Vault accrual, the vote window, and the arrival stub use block height. The wallet claim window uses whichever of those two it has. Emission is not a third schedule: the pot schedule is the pot, the hash bonus is extra emission per credited share unit, and locked return is vault accrual. ASERT's half-life and `HASH_OWED_SCALE_WINDOW` (`crypto/asert.js:192`, set to `ASERT_TAU_BLOCKS`) are a difficulty window, not an epoch.

Day length in the height clocks is 960 blocks, because `VAULT_DAY_BLOCKS` is `86_400_000 / 90_000` (`crypto/vault_accrual.js:31`). A testnet arrival-stub day is 24 blocks (`VAULT_TESTNET_DAY_BLOCKS`, `crypto/vault_accrual.js:37`). Epoch width in blocks always uses the 960-block day (`vaultEpochBlocks`, `crypto/vault_accrual.js:47`), so a testnet epoch is `4 * 960 = 3840` blocks and a mainnet epoch is `400 * 960 = 384000` blocks. The timestamp epoch is `epochDays * 86_400_000` ms (`epochMs`, `crypto/pot_sched.js:25`): 4 days on testnet, 400 days on mainnet (`EPOCH_DAYS_TESTNET` 4 and `EPOCH_DAYS_MAINNET` 400, `crypto/pot_sched.js:7-8`). Those two lengths are the same only when every block interval is exactly 90 seconds. Header time only has to be strictly later than the parent (`assessHeader`, `node/src/chain.js:2432`).

### Pot

| What | File | Function | Line | Clock |
| --- | --- | --- | --- | --- |
| Epoch length in days and in milliseconds | `crypto/pot_sched.js` | `epochDays`, `epochMs` | 20, 25 | Wall days, not blocks |
| Index | `crypto/pot_sched.js` | `vortexEpochIndex` | 47 | `floor((nowMs - genesisMs) / (days * 86_400_000))`. A non-finite input or `now < genesis` returns 0 |
| Subsidy | `crypto/pot_sched.js` | `potSubsidyNanos` | 56 | `max(20_000_000_000, 100_000_000_000 - epoch * 1_000_000_000)` rho. Floor after 80 epochs |
| Subsidy at a time | `crypto/pot_sched.js` | `potSubsidyAt` | 66 | Calls the index above |
| Pin spelling of that schedule | `crypto/pot_sched.js` | `potSchedPin` | 71 | `lin-epoch:start=100000000000:step=1000000000:floor=20000000000:epochDays=<days>` |
| View (index, pot, remain) | `crypto/pot_sched.js` | `epochView` | 76 | Same millisecond index. `into` is `elapsed % span` |
| Genesis time from the first header | `crypto/pot_sched.js` | `chainGenesisMs` | 97 | Header timestamp, or 0. It does not read a local clock |
| Pot the template or a caller asks for | `node/src/chain.js` | `wantPotNanos` | 526 | `blockTimeMs(block)` (`chain.js:504`) or else `opts.nowMs` or else 0 (`chain.js:529`) |
| Pot an accepted body must pay | `node/src/chain.js` | `verifyBlockBody` | 2699 | `potSubsidyAt` at `chain.js:2790` with `nowMs: Number(decoded.timestamp) \|\| Number(nowMs) \|\| 0` |
| Public audit of that pot | `node/src/supply.js` | `accountBlock` | 696 | Header timestamp only. Height 1's timestamp is the anchor (`supply.js:703`). `ts <= 0` is reason `header` (`supply.js:699`). No local clock |

`specs/consensus.md:34` states the same subsidy: `max(20e9, 100e9 - epoch * 1e9)` rho, epoch 0 at 1.00 SHE, tail 0.20 SHE after 80 epochs, epoch length fingerprinted as 4 days testnet and 400 days mainnet.

### Reserve rate, enact, and the vault's time clock

| What | File | Function | Line | Clock |
| --- | --- | --- | --- | --- |
| Epoch index of a header time | `crypto/reserve_oracle.js` | `epochIndexAt` | 242 | `vortexEpochIndex` |
| First header whose epoch is later than its parent | `crypto/reserve_oracle.js` | `isReportBoundary` | 251 | Both header times must be `> 0`, or the boundary is false. A missing timestamp never opens an epoch on this path |
| Ongoing stake accrual inside the epoch | `crypto/reserve_oracle.js` | `accruedNanos` | 596 | Elapsed milliseconds, capped at `epochMs` |
| Full-epoch reserve reward | `crypto/reserve_oracle.js` | `reserveRewardNanos` | 581 | Ignores `days`. `floor(active * bps / 10000)` then `Number(...)` |
| Open the vault epoch from the vortex index | `crypto/reserve_vault.js` | `applyEpochOpen` | 2504 | Sets `epochIndex`, `currentEpoch`, and `epochStartMs = genesis + idx * epochMs` at line 2589 |
| Roll the open epoch | `crypto/reserve_vault.js` | `syncVaultEpoch` | 2654 | `chainEpochIndex` |
| Vortex index used as the rate key | `crypto/reserve_vault.js` | `derivedCommitIndex`, `chainEpochIndex` | 3071, 3084 | Header time versus genesis time. No genesis yet yields 0 |
| Period inside that time epoch | `crypto/reserve_vault.js` | `chainPeriodIndex` | 3092 | Milliseconds into the epoch, split into 16. Not height |
| Apply one Reserve block | `crypto/reserve_vault.js` | `applyReserveBlock` | 4656 | Boundary from `isReportBoundary` (`reserve_vault.js:4691`). Rate commit must equal `derivedCommitIndex` (`reserve_vault.js:4702`). Enact when `nowMs >= epochStartMs + epochMs` (`reserve_vault.js:4734`) |
| Enact the hash-bonus ballot | `crypto/reserve_vault.js` | `enact` | 5188 | Refuses while `nowMs` is still inside the timestamp epoch (`reserve_vault.js:5189`) |
| Public view | `crypto/reserve_vault.js` | `publicVaultView` | 2135 | `vortexEpochIndex(nowMs)` at line 2159 |
| Elapsed time shown for a lock | `crypto/reserve_vault.js` | `elapsedMs` | 3032 | `min(now - epochStart, epochMs)` |

The contract already has both clocks, and it does not read a local clock. It uses the `nowTs` the caller passes.

| What | File | Function | Line | Clock |
| --- | --- | --- | --- | --- |
| Millisecond epoch | `contracts/Reserve.sol` | `_chainEpoch` | 357 | `(nowTs - clockGenesis) / epochLengthMs()`. Unpinned genesis yields 0 |
| Rate commit must name that index | `contracts/Reserve.sol` | `commitRate` | 342 | `epochIdx` has to match `_chainEpoch` |
| Block epoch width | `contracts/Reserve.sol` | `_stubDayBlocks` and `arrivalStubOf` | 1249, 1253 | Epoch width stays 960-block days. Stub day is 24 blocks on testnet and 960 on mainnet. Period is `epochBlocks / 16` |
| Launch bonus, separate from any floor | `contracts/Reserve.sol` | constructor assignment | 220 | `liveHashBonusNanos = GENESIS_BONUS`, and `GENESIS_BONUS = 1` at line 104 |

### Height clocks

| What | File | Function | Line | Clock |
| --- | --- | --- | --- | --- |
| Epoch width and period width | `crypto/vault_accrual.js` | `vaultEpochBlocks`, `vaultPeriodBlocks` | 47, 51 | `epochDays * 960`. Period is that width / 16. Testnet period 240. Mainnet period 24000 |
| Accrual | `crypto/vault_accrual.js` | `vaultAccrualNanos` | 62 | Integer floor of `amount * bps * heldBlocks / (epochBlocks * 10000)`. The hold is a block count |
| Period of a height | `crypto/vault_accrual.js` | `periodIndexAt` | 106 | `height / periodBlocks`, integer. Height 0 would be the start of period 0. The chain's genesis block is height 1 (`accountBlock`, `supply.js:701`) |
| Epoch of a period index | `crypto/vault_accrual.js` | `epochOfPeriod` | 115 | `floor(periodIndex / 16)` in a JS `Number` |
| Sixteen period floors against one epoch floor | `crypto/vault_accrual.js` | `fullEpochByPeriods` | 227 | `gap = whole - sum` of the sixteen period floors |
| Vote close | `crypto/leaf_vote.js` | `voteCloseHeight` | 162 | `openHeight + voteCloseDay * 960`. The comment at line 159 says this 960 is every book, including testnet, and is not the 24-block stub day |
| Vote window | `crypto/leaf_vote.js` | `voteWindowOpen` | 171 | Inclusive on that height range |
| Tally | `crypto/leaf_vote.js` | `voteTallyReady` | 180 | `height >= closeHeight + 100` (`VOTE_FINALITY_BLOCKS`, `leaf_vote.js:28`) |
| Bonus step | `crypto/leaf_vote.js` | `stepHashBonus` | 193 | No clock. Floor at 0: down at 0 stays 0, down at 1 turns the bonus off, up at 0 returns 1 |

`voteCloseDay` (`leaf_vote.js:150`) is epoch days minus the stake cutoff. Testnet cutoff is the last quarter (`joinCutoffMs`, `pot_sched.js:38`), so the testnet ballot closes on day 3. Mainnet cutoff is 99 days (`STAKE_CUTOFF_DAYS_MAINNET`, `pot_sched.js:30`), so the mainnet ballot closes on day 301. That matches the paper's epoch length. The close is still a height, while enact is a timestamp.

### Wallet clocks

`vaultClaimWindowOpen` (`wallet/lib/shear_reserve.dart:349`) uses vortex time when both `tipMs` and `genesisMs` are positive: `(tipMs - genesisMs) ~/ kReserveEpochMs`. Otherwise it uses sealed height: `(sealedHeight ~/ kVaultPeriodBlocks) ~/ 16`. The comment on that function says the chain epoch is vortex time and the height path is the fallback when times are unknown. `kVaultPeriodsPerEpoch` is 16 (line 344).

The same wallet file keeps its own `currentEpoch` and advances it locally (`shear_reserve.dart:2067` and `:2178`). That counter can move ahead of either chain clock. `lockClockAt` is called with `DateTime.now()` at line 2302, and another `DateTime.now()` is passed as `nowMs` at line 2338. Those are the wallet's reserve model, not a header check.

### Miner

The miner has no epoch and no pot. `sheark-miner/src/shear_hash.c:407` and `sheark-miner/src/sheark_miner.c:452` call `clock_gettime(CLOCK_MONOTONIC)` for elapsed time. The job comment at `sheark_miner.c:189` says the timestamp and bits come from the pool job. The miner does not invent a header timestamp. That is the miner's whole clock story for these rows.

### Where the clocks drift, and what that allows

Take testnet. Timestamp epoch length is `4 * 86_400_000 = 345_600_000` ms. Height epoch length is 3840 blocks. Vote close from an open at height 1 is height `1 + 3 * 960 = 2881`, and the tally waits 100 blocks after that.

A measured call of the real index: genesis `G = 1_700_000_000_000`, `vortexEpochIndex` at `G + 345_600_000 - 1` is epoch 0 and `potSubsidyNanos` is `100_000_000_000` rho (1.00 SHE). One millisecond later the index is epoch 1 and the pot is `99_000_000_000` rho (0.99 SHE).

If headers advance by 120 seconds, header time crosses 4 days at about height 2880. The pot steps down to 0.99 SHE while a 3840-block epoch would still be epoch 0. Enact's gate (`nowMs >= epochStartMs + epochMs`) can open on that earlier block. The height epoch still has about 960 blocks to run, which is 9.60 SHE of pot paid at the next step instead of the first step. The vote close height can fall on that same region, so enact and the height window are not the same block.

Headers may also advance by 1 ms. `ts > parentTs` allows that. Every block whose stamp is still inside the 4-day window stays on the epoch-0 pot of 1.00 SHE. Median-time-past caps a stamp at 2 hours past the median of recent header times (`MTP_FUTURE_MS`, `crypto/asert.js:223`). A verifier that is given `nowMs` rejects a stamp more than 15 seconds ahead of that clock (`HEADER_AHEAD_MS`, `crypto/asert.js:136`, checked in `assessHeader` at `chain.js:2438`). The next compare, `ts > nowMs + MTP_FUTURE_MS` at `chain.js:2441`, is unreachable while that 15-second check uses the same `nowMs`: any stamp more than 2 hours ahead has already failed line 2438. The median-of-headers ceiling at `chain.js:2437` does not use the verifier's clock. None of these bounds imposes a 90-second gap. A chain can therefore mint the epoch-0 pot for more than 3840 blocks before header time crosses 4 days. A chain that steps header time by the MTP cap can cross that same 4 days in a few dozen blocks, while the height epoch is still 3840 blocks long.

What the drift changes:

- The pot of a height, by 0.01 SHE per epoch boundary, until the 0.20 SHE tail.
- Whether a rate commit's epoch index matches (`applyReserveBlock` refuses a mismatch).
- Whether hash-bonus enact runs in this block.
- Whether the wallet's claim window, reading time, agrees with a window read from height. The two branches of `vaultClaimWindowOpen` can disagree for the same sealed height.
- A reorg that keeps the heights and replaces timestamps can change the epoch of a height, the pot, the rate key, and whether enact already fired. A reorg that only changes height changes the vote window and the accrual periods, and does not by itself change the timestamp epoch.

`periodIndexAt` divides the raw height. With genesis at height 1, the first period of 240 testnet blocks contains heights 1 through 239 if height 0 is never mined: one block short of the period width. That off-by-one is separate from the timestamp drift and is an anchor choice in section H.

## B. Non-integer consensus arithmetic, and the local-clock fallback

The coin unit is already an integer. `PI_SHE_NANOS` is `314159265358` (`crypto/asert.js:723`). Amounts in the pot schedule are integers of rho, and 1 SHE is `10^11` rho. The failures below are conversions and clocks around those integers, not a missing unit.

### Local clock when a header has no timestamp

A header timestamp of 0 does not get a pot on the full accept path. `assessHeader` (`node/src/chain.js:2295`) requires the resolved genesis time to be finite and `> 0` (`chain.js:2404` and `:2454`) and, once a parent exists, requires `ts > parentTs` (`chain.js:2432`). Timestamp 0 fails both. When `nowMs` is passed, `assessHeader` rejects a stamp more than `HEADER_AHEAD_MS` ahead of that clock at `chain.js:2438`. The next compare, `ts > nowMs + MTP_FUTURE_MS` at `chain.js:2441`, is unreachable while the 15-second check uses the same `nowMs`. A clock at `T - MTP_FUTURE_MS - 1` and a clock at `T - MTP_FUTURE_MS` both fail line 2438, so neither rejects at line 2441 and they do not disagree there. The median-of-headers check at `chain.js:2437` does not use the local clock. `headerLinkReason` (`chain.js:2521`) writes both compares in one condition at line 2560. The second disjunct, `ts > nowMs + MTP_FUTURE_MS`, is unreachable while the 15-second disjunct uses the same `nowMs`. `stepLoaded` (`chain.js:4023`) rejects a non-finite or non-positive timestamp at line 4037, then rejects `ts > state.clock + MTP_FUTURE_MS` at line 4039. That load path has no 15-second check, so the 2-hour compare is live there and only there. `state.clock` is the clock from `beginLoaded` (`chain.js:3913`), which is `Date.now()` when the caller does not pass a positive finite `nowMs`. The comment at `chain.js:3854`, directly above `applyLoadedVault` (`chain.js:3866`), says the vault apply inside that replay does not itself call `Date.now`, and that the future ceiling is one clock, `nowMs` or the load time. That load time is the local clock. `accountBlock` rejects a non-positive timestamp as `header` and does not read `Date.now`. Two nodes that only compare header fields agree on the rejection of timestamp 0. They can still disagree on a header that has a timestamp. On the append path the live split is `chain.js:2438`, clocks one millisecond either side of `T - HEADER_AHEAD_MS`. On the load path the live split is `chain.js:4039`, clocks one millisecond either side of `T - MTP_FUTURE_MS`.

The substitution is still in the functions that do not go through that rejection. A later job has to remove those, or a caller that skips `assessHeader` still mints from the verifier's clock.

| Site | File | Function | Line | What two callers can disagree on |
| --- | --- | --- | --- | --- |
| Header time or the caller's clock | `node/src/chain.js` | `blockTimeMs`, `wantPotNanos` | 504, 526 | `blockTimeMs` is the header timestamp or 0 (`chain.js:506`). `wantPotNanos` then uses `opts.nowMs` when that is 0 (`chain.js:529`). Same header, timestamp 0, genesis `G`. Caller A passes `nowMs = G + 345_600_000 - 1` and the real `potSubsidyNanos` is `100_000_000_000`. Caller B passes `nowMs = G + 345_600_000` and the pot is `99_000_000_000`. Difference 0.01 SHE. Measured through `vortexEpochIndex` and `potSubsidyNanos` |
| Body pot expression | `node/src/chain.js` | `verifyBlockBody` | 2791 | `Number(decoded.timestamp) \|\| Number(nowMs) \|\| 0`. Reached only after `assessHeader` returns ok (`chain.js:2759`). A header `assessHeader` accepts has a positive timestamp, so this `nowMs` is not the pot of an accepted block. The expression is still the fallback, and it is live if a later change calls the body without the header check |
| Genesis anchor while building height 1 | `node/src/chain.js` | `buildTemplate` | 1628 | Default `now = Date.now()` at line 1638. If the parent is the genesis previous hash, `genesisMs` is the parent timestamp or 0 (`chain.js:1711`). If that is still not `> 0` and the height is 1, `genesisMs` becomes `now` (`chain.js:1714`). The template then stamps `timestamp: BigInt(now)` (`chain.js:1877`). Two builders with different clocks seal different genesis anchors, and every later timestamp epoch hangs off that anchor |
| Child stamp | `crypto/asert.js` | `templateStampMs` | 944 | The comment says this is the stamp a template chooses. If `now` is not finite, the function returns `Date.now()` (line 948). If the parent timestamp is not finite, it returns the wall clock (line 949). Two pools given a parent with no timestamp stamp different children. Once a child is sealed, verifiers use the sealed bytes |
| Next stamp from the store | `node/src/store.js` | `headerStamp` | 1366 | Uses the given clock, or `Date.now()` when that clock is not a positive finite number (line 1369). If the tip header is missing or does not decode, it returns that wall time (lines 1370 and 1376) |
| Verify `nowMs` when the caller did not pass one | `node/src/store.js` | `proveBurial`, `verifyOneForkBlock`, `gateOneHeader`, `verifySuffixBody` | 3437, 4646, 5006, 5527 | Each sets `nowMs` to `verifyOpts.nowMs` or else `Date.now()`. On the accept path that value is the 15-second bound in `assessHeader` at line 2438, not the pot, because a missing timestamp is already rejected. Line 2441 is the next statement and is unreachable while line 2438 uses the same `nowMs`. The value is still a local clock on a consensus decision. `store.js` is on the combined-1120 do-not-edit list. Section G waits for that work to land |
| Append, before the book walk | `node/src/store.js` | `unprovenAppendReason` | 3666 | Passes `nowMs: Date.now()` into `assessHeader` with no `stopAfterPow`. Take a header timestamp `T` that already satisfies `ts > parentTs` and `ts <= mtp + MTP_FUTURE_MS`. Node A has `Date.now()` at `T - HEADER_AHEAD_MS - 1` and rejects at `chain.js:2438`. Node B has `Date.now()` at `T - HEADER_AHEAD_MS + 1`. Line 2438 passes for B, and line 2441 also passes, because `T` leads B's clock by `HEADER_AHEAD_MS - 1` milliseconds, which is less than `MTP_FUTURE_MS`. The nodes disagree at line 2438. Line 2441 rejects neither clock. `store.js` stays untouched until combined-1120 |
| Tip header-target options | `node/src/store.js` | `tipExtendPowOpts` | 3704 | Default argument `nowMs = Date.now()`, copied onto the options at line 3709 |
| Tip header-target gate | `node/src/store.js` | `tipExtendPowReason` | 3742 | This line is `function tipExtendPowReason`, and its default is `nowMs = Date.now()`. At line 3744 it calls `headerPowReason` (`chain.js:2465`) with the object from `tipExtendPowOpts` (`store.js:3704`). Inside `headerPowReason`, `chain.js:2474` is the object spread passed into that call, and `chain.js:2477` sets `stopAfterPow`. `assessHeader` returns at `chain.js:2373`, before the timestamp bounds, so this default is sampled on the accept path and is not today's reject reason. The later job still removes the default. A later edit that drops `stopAfterPow` would otherwise inherit the split in the append row |
| Load clock | `node/src/chain.js` | `beginLoaded` | 3913 | If `nowMs` is missing or not a positive finite number, `clock = Date.now()` |
| Load stamp check | `node/src/chain.js` | `stepLoaded` | 4039 | Rejects `ts > state.clock + MTP_FUTURE_MS` after the non-positive check at line 4037. This path has no 15-second check. Take the same header timestamp `T`. Loader A has `state.clock` at `T - MTP_FUTURE_MS - 1` and rejects at line 4039. Loader B has `state.clock` at `T - MTP_FUTURE_MS` and the check passes. The median of header times would allow the header. Those two clocks do not split `assessHeader`: both fail line 2438 and never reach line 2441 |
| Boot clock capture | `node/src/chain.js` | `bootVerifyNowMs` | 4243 | Returns `Date.now()` when `opts.nowMs` is not a positive finite number. `bootVerifyPayload` (`chain.js:4277`) stores that value so a worker does not sample `Date.now()` again. The stored value is still the local clock `stepLoaded` compares |
| Pool genesis for a displayed epoch | `pool/src/pool.js` | `publicStats` | 5953 | `genesisMs` starts as `Date.now()` (line 5965) and becomes the genesis header timestamp or that same clock (line 5968) |
| Pool pot | `pool/src/pool.js` | `wantLivePot` | 6281 | Genesis timestamp, or `Date.now()` when the timestamp is missing or 0 (line 6285). If there is no genesis header, genesis is `Date.now()` (line 6286). The view then uses `nowMs: Date.now()` (line 6287). Pool A decodes genesis `G` and its clock is `G + 4` days: pot 0.99 SHE. Pool B fails the decode and sets genesis and now to the same clock: pot 1.00 SHE. The pool is not the accept path. A template built from that pot can still pay the wrong subsidy |
| Template stamp in the pool | `pool/src/pool.js` | `parentIntervalBits` | 2741 | `templateStampMs(parent.timestamp, Date.now(), ...)` at line 2754 |

The wallet does not substitute a clock for a missing timestamp. `_headerCandidate` (`wallet/lib/shear_ledger.dart:7557`) returns false when `headerTimestampMs` is null or `<= 0` (line 7563), before it reads `_headerNowMs ?? DateTime.now()` (line 7577). `_headerLinkCheap` (`shear_ledger.dart:7924`) rejects the same way at line 7938, and only then reads the local clock at line 7943. That later read is one condition with two compares, at `shear_ledger.dart:7578` and again at `:7945`: `ts > now + _kHeaderAheadMs` or `ts > now + _kMtpFutureMs`. `_kHeaderAheadMs` is 15000 and `_kMtpFutureMs` is 2 hours (`shear_ledger.dart:7413` and `:7414`). The second compare is unreachable while the 15-second compare uses the same `now`. Two wallets disagree on a sealed header when their clocks sit one millisecond either side of `T - _kHeaderAheadMs`: the earlier clock fails the first compare, the later clock passes, and neither fails the 2-hour compare. D5 removes both compares. Neither is the missing-timestamp fallback. `bindHeaderClock` can pin the test clock; production uses `DateTime.now`.

`mainnetMayEmit` (`crypto/asert.js:667`) defaults `nowMs` to `Date.now()` and compares it with `GENESIS_MAINNET_MS`. It also requires an environment flag and `mainnetEmitConfirmed()`. It is a launch gate, not the epoch of a header. A later job leaves it alone.

These are not the fallback this row removes, and a later job should not sweep them up: peer liveness, mempool embargo times, user-interface identifiers, miner `CLOCK_MONOTONIC`, and test loops. They do not interpret a header that has no timestamp.

### Floating point, `Number` above 2^53, and platform math

| Calculation | File | Function | What it does | Disagreement the code can produce |
| --- | --- | --- | --- | --- |
| Bonus unit | `crypto/asert.js` | `hashBonusUnitNanos` | Line 157: a bigint becomes `Number(n)`, anything else `Math.floor(Number(n))`. Exact 0 stays 0 (line 156). Non-finite or below the floor constant returns the floor (line 158) | Measured. `hashBonusUnitNanos((1n << 53n) + 3n)` returns `9007199254740996`. The integer is `9007199254740995`. `Reserve.sol` `_stepBonus` (`contracts/Reserve.sol:1236`) and a Dart `int` of the same integer keep `9007199254740995`. Node versus contract, and node versus the wallet's integer step, disagree. A vote that only steps by 1 from 1 never reaches 2^53. The function still converts any bigint before the floor compare. `4096 * PI_SHE_NANOS` is `1286796350906368`, which is under 2^53, so a vault of that many π leaves does not reach this case. A single amount at or above 2^53 rho (about 90,072 SHE) does |
| Stake accrual returned as a Number | `crypto/reserve_oracle.js` | `accruedNanos`, `reserveRewardNanos` | Bigint division, then `Number(...)` at lines 603 and 586 | For a quotient that fits in a safe integer, `Number` is exact. The same 2^53+3 quotient is the first value `Number` moves. The contract's uint256 division keeps the integer. `vaultAccrualNanos` refuses a result above `MAX_NANOS` (`9007199254740991n`, `vault_accrual.js:45` and `:80`) instead of rounding it |
| Pot index and subsidy | `crypto/pot_sched.js` | `vortexEpochIndex`, `potSubsidyNanos`, `epochView` | Inputs are `Number` milliseconds. Amounts are `Math.floor` of small integers | The subsidies from 10^11 down to 2*10^10 rho are safe integers. 2^53 milliseconds is not a timestamp this book will see. No node-versus-node split is claimed on the subsidy amount itself. The split is the clock in section A |
| Pot split across leaves | `node/src/chain.js` | `potPaysFromLeaves` | Line 555: `Math.floor(rest * count / total)` for every payee except the last, who receives `rest - paid` | `rest * count` can exceed 2^53 (`10^11 * 2^28` does). A scan of counts 1 through 200000 at total 2^28 and rest 10^11 matched bigint floor, so this plan does not claim a fork from that scan. The formula is still a float multiply. The design replaces it with bigint floor. The last-payee remainder already conserves the integer total inside one process |
| Share units | `crypto/share_batch.js` | `unitsForShare` | Line 48. `2 ** b` for `b <= 52`. `b >= 53` returns `2 ** 52` (line 52) | `2 ** b` is exact for `b <= 52`. `shareWorkBits` (`share_batch.js:57`) caps at 52 (line 64). An integer shift of 53 would be 2^53, and `unitsForShare(53)` returns 2^52, but the credit cap does not ask for 53. No live credit fork is claimed at bits 53 |
| Share-width cap | `crypto/asert.js` | `shareCreditMaxBits` | Line 213. `Math.floor(Math.log2(cap))`, then clamp to 52 | At `MAX_HASH_UNITS_PER_BLOCK` of 2^28 the log is 28, which is an exact power of two. The float is the implementation of a cap that is already an integer |
| Emergency ease | `crypto/asert.js` | `asertNextBits` | Line 821. The main step is Q16.16 bigint via `divRoundNearest` (`asert.js:806`), half away from zero. The ease term is `Math.log2(gap / trigger)` (line 853), clamped to `[0, 2]`, then `Math.round(easeBits * 65536)` | The wallet's `asertQuoteForHeight` (`wallet/lib/shear_ledger.dart:1112`) uses `math.log(gap / trigger) / math.ln2` (line 1141) and the same clamp. A comparison for this plan of gaps 1264428, 1522599, and 2528856, and of the clamped region, matched between the node runtime and Dart. That match is not a consensus rule. Two libm implementations are allowed to disagree on a later gap. `nextBits` (`asert.js:896`) also uses `Math.log2` and is retired: v12 consensus does not call it |
| Block work | `crypto/asert.js` | `blockWorkBig` | Line 966. `Math.round((2 ** f) * 2 ** 48)` then a bigint shift. `blockWork` (line 960) is `2 ** fp` as a float and is not the consensus total | The wallet's `blockWork` (`shear_ledger.dart:1086`) uses `math.pow(2, frac) * math.pow(2, 48)` then `round`. A comparison of all 65536 Q16 fractions matched. Same conclusion as the ease term: pin an integer rule, do not treat today's match as the rule |
| Pack and unpack of bits | `crypto/asert.js` | `packBits`, `unpackBits` | Lines 777 and 784. `Math.round` into Q16.16 and a `Number` divide by `BITS_FP_SCALE` (65536, line 115) | Exact on the integer grid the wire uses. Still a float at the boundary of the conversion |
| Epoch of a period | `crypto/vault_accrual.js` | `epochOfPeriod` | Line 115. `Math.floor(Number(periodIndex) / 16)` | A period index above 2^53 would not be exact. Block heights of this book do not reach that. The design still uses an integer divide |
| Wallet display average | `wallet/lib/shear_ledger.dart` | `sealedAvgBlockRewardShe` | 3745, division at 3752. `(potEmittedNanos + hashBonusEmittedNanos) / height / kUnitsPerShe` in a Dart `double` | Display. It is not an accept path |
| Wallet flow figure | `wallet/lib/shear_ledger.dart` | `vortexFlowNanos` | Line 4135. A spendable `double` inside the safe range is rounded to rho for the Vortex line. Above that range the function sums the exact note integers and does not round them back | Display. Named so a later job does not treat it as consensus |
| Wallet bonus step | `wallet/lib/shear_reserve.dart` | the enact path that updates `liveHashBonusNanos` | Lines 2108-2109. Dart `int` plus or minus 1. A negative JSON bonus is ignored (line 1970: apply only when `bonus >= 0`) | `hashBonusUnitNanos(-1)` returns 1 (measured). A wallet that is already at 0 and then ignores a negative payload stays at 0. Node and wallet disagree on a malformed negative unit |
| Contract | `contracts/Reserve.sol` | `_chainEpoch`, `_stepBonus`, `arrivalStubOf`, `commitRate` | Integer division only | No floating point. No local clock. If the node passes a substituted `nowTs`, the contract epoch follows that substitution |
| Miner consensus money | `sheark-miner` sources | none | The miner hashes the job it is given | No consensus float and no missing-timestamp substitution |

`divRoundNearest` in the wallet (`shear_ledger.dart:1103`) matches the node's half-away-from-zero bigint divide. The main ASERT step is already the integer rule R145 should keep.

## C. Hash bonus today

Launch unit is `HASH_BONUS_NANOS = 1` (`crypto/asert.js:145`). A credited share pays `units * hashBonusUnitNanos(unit)` in `hashBonusByMiner` (`node/src/chain.js:480`, product at line 486). Units come from the share batch (`unitsForShare`). The pot is not reduced by the bonus. `specs/consensus.md:35` says the same: 1 unit is 10^-11 SHE per proven share-unit, and votes move it by 1 unit.

The vote rule never goes below 0.

- `stepHashBonus` (`crypto/leaf_vote.js:193`): down at 0 returns 0, down at 1 returns 0, up at 0 returns 1, any other up returns `cur + 1`. A negative current returns null.
- `enact` (`crypto/reserve_vault.js:5188`): one plurality of increase, decrease, or hold. Down at `live <= 0` is a no-op (line 5206). Down at 1 sets live to 0. The result passes through `hashBonusUnitNanos` again (line 5212).
- `Reserve.sol` `enact` (the branch at line 748) and `_stepBonus` (line 1236) match that vote floor. Down at 0 stays 0. Down at 1 reaches 0.

The pin field does not say 0. `HASH_BONUS_NANOS_FLOOR` is 1 (`crypto/asert.js:152`). The comment above it says the unit moves by votes, floor 0. `hashBonusUnitNanos` returns 0 for exact 0, and returns the floor constant for a missing, non-finite, or negative unit. Measured: `hashBonusUnitNanos(-1)` is 1, and `hashBonusUnitNanos(0)` is 0. The fingerprint publishes `HASH_UNIT_FLOOR=${HASH_BONUS_NANOS_FLOOR}` (`crypto/asert.js:523`), so the pin says 1. `specs/law.md:15` records the same split: the constant 1 clamps a malformed unit, and a governance-set 0 stays 0. The gap inventory calls this G9. The paper says the bonus never falls below 0 (section 10, quoted in section D).

A voted 0 is below the pin field and pays nothing. A negative or junk unit does not pay a negative. It pays 1 rho per credited unit, which mints coins a floor of 0 would not mint. `emptyVault` (`crypto/reserve_vault.js:1851`) sets `liveHashBonusNanos` to `BigInt(HASH_BONUS_NANOS_FLOOR)` at line 1857, so today a fresh JS vault launches at 1 because the floor constant is 1. The contract launches from `GENESIS_BONUS`, which is a different constant, also 1.

`hashBonusFloor` (`leaf_vote.js:227`) returns the floor constant. `hashBonusCeiling` (line 223) is unused and returns the launch unit. The fingerprint says `HASH_BONUS_CEIL=none` (`asert.js:543`).

### Effect of a floor of 0

A floor of 0 makes the clamp, the vote step, and the paper agree. Exact 0 stays 0. A negative, missing, or non-finite unit pays 0, not 1. Honest units of 1 or more are unchanged, and a passed vote still moves them by 1 rho. No coin already minted is burned. The supply effect is only on the malformed path: those units mint nothing, instead of 1 rho times the credited units. The launch amount stays 1 rho, from `HASH_BONUS_NANOS` and from `GENESIS_BONUS`, not from the floor constant. If `emptyVault` keeps copying the floor, a floor of 0 silently launches the JS vault at 0 while the contract and the paper launch at 1. Section D splits those two constants.

The pin field `HASH_UNIT_FLOOR` changes from 1 to 0. That is a new fingerprint. Section F.

## D. Design

The whitepaper is the intent. It is not edited here, and citing it is not the owner's GO.

Epochs, section 10, `whitepaper.md:340`: "4 days on testnet, 400 days on mainnet, measured in blocks (960 a day) and counted from genesis. Each epoch has 16 periods."

Difficulty, section 2, `whitepaper.md:49`: "each block's target follows from its parent's target and how far the parent's timestamp sits from the ideal schedule." The parent's timestamp is a header field. The verifier's clock is not an input to that sentence.

Pot, section 6, `whitepaper.md:217`: "Starts at 1 SHE per block and falls by 0.01 SHE each epoch, to a permanent floor of 0.20 SHE per block after 80 epochs."

Hash bonus, section 6, `whitepaper.md:218`: "A fixed amount per unit of share work, paid once, in the block that first commits the share (1 rho at launch), adjustable only by Reserve vote, one step per epoch."

Ballot, section 10, `whitepaper.md:354`: "A passing ballot moves it up or down by 1 rho, and it never falls below 0."

Supply identity, section 6, `whitepaper.md:230`: "circulating = pot minted + hash bonus minted + locked return minted − burned". The audit sentence at `whitepaper.md:235`: "If the replayed total differs from the published figure by even one rho, the audit reports a mismatch at that block." `whitepaper.md:70`: "Amounts are counted in rho, the smallest unit: 1 SHE is 10^11 rho." `whitepaper.md:356` says votes are open from the start of the epoch until day 3 on testnet or day 301 on mainnet, which is the day count `voteCloseDay` returns.

The reserve-rate step (`stepRate`, `leaf_vote.js:207`, plus or minus a tenth, floor and ceiling in that function) is a different rule. The paper's ballot sentence is about the hash bonus. G11 and rows R78 and R136 own the rate ballot. This plan does not redesign it. The single epoch clock still has to be the index `commitRate` and `derivedCommitIndex` use, for as long as that rate rule stays.

### One epoch clock

Definition. For height `h >= 1`,

```
epochBlocks = epochDays(magic) * 960
epochIndex  = floor((h - 1) / epochBlocks)
```

`epochDays` stays 4 on testnet and 400 on mainnet. `epochBlocks` is 3840 and 384000. Epoch 0 is the genesis block and the next `epochBlocks - 1` blocks. The block at height `epochBlocks + 1` is the first block of epoch 1. Sixteen periods divide `epochBlocks` exactly (240 and 24000, which today's `vaultPeriodBlocks` already returns). Period `p` of that epoch is

```
periodBlocks = epochBlocks / 16
periodIndex  = floor((h - 1) / periodBlocks)
```

This is the anchor recommended in D1. `periodIndexAt` today divides the raw height, which treats a phantom height 0 as the start. The recommendation moves that function onto `(h - 1)` so each period holds `periodBlocks` real blocks starting at height 1. D1 records the alternative of keeping the raw division.

Boundaries. A boundary block is the first height of an epoch (`(h - 1)` divisible by `epochBlocks`, and `h > 1`). Rate commit, census, and hash-bonus enact key off that boundary, not off `isReportBoundary`'s timestamp compare. `voteCloseHeight` already counts 960-block days from the open height. Its open height becomes the first height of the epoch. Enact runs in the boundary block, after `voteTallyReady` has had its 100-block finality on the height clock. Today enact can run when header time crosses the epoch while the height window is still open, or the reverse (section A). One clock removes that.

Reorg. The epoch of a block is a function of its canonical height only. A reorg that replaces timestamps and keeps the height sequence does not change pot, rate key, period, or enact. A reorg that changes which block sits at a height recomputes the index from the new canonical height. No wall clock is consulted. Nodes that have the same canonical chain have the same epoch at every height.

Who reads it.

- Pot: `potSubsidyNanos(epochIndex(height))` inside `wantPotNanos`, `verifyBlockBody`, and `accountBlock`. `potSubsidyAt`'s millisecond arguments stop selecting the subsidy.
- Reserve: `derivedCommitIndex`, `chainEpochIndex`, `chainPeriodIndex`, `applyEpochOpen`, `syncVaultEpoch`, `applyReserveBlock`, and `enact` take the height index. `epochStartMs = genesis + idx * epochMs` stops being the enact gate. The contract's `_chainEpoch(nowTs)` stops being the commit index; `commitRate` takes the same height index the node derived. The contract still must not read a machine clock.
- Vault accrual already takes a block hold. It keeps `vaultAccrualNanos`. `periodIndexAt` and `epochOfPeriod` use the formulas above so they cannot drift from the pot's index.
- Hash bonus enact reads the same boundary. The step stays `stepHashBonus` and `_stepBonus`.
- Wallet `vaultClaimWindowOpen` reads the height index only. The millisecond branch goes away. The wallet's local `currentEpoch += 1` has to follow the chain index rather than advance on its own clock. That edit is in `shear_reserve.dart`, which this job does not touch (section G).
- The miner keeps taking the timestamp from the job. It gains no epoch math.

Timestamps stay in the header. ASERT still reads the parent timestamp against the ideal schedule, as the paper's difficulty sentence says. They are not the epoch.

### No local-clock fallback

A header whose timestamp is missing, non-finite, or `<= 0` is invalid. The verifier rejects it. It does not treat the timestamp as now, as the parent plus one millisecond, or as zero-meaning-now.

`wantPotNanos` uses the header only after that rejection, and otherwise fails. It does not take `opts.nowMs`. `verifyBlockBody` uses the header timestamp that `assessHeader` already accepted, and deletes the `|| Number(nowMs)` pot expression. `publicStats` and `wantLivePot` stop replacing a missing genesis timestamp with `Date.now()`. A pool that cannot read the genesis header reports no pot, rather than epoch 0 at 1.00 SHE.

Choosing a stamp for a new header may still use wall time. `templateStampMs` and `buildTemplate` may set the new header's timestamp from the wall clock, then the sealed bytes are what consensus checks. If the parent timestamp is not finite, the template is refused. A missing parent is not a reason to invent one. D4 is the reject-versus-substitute decision. The recommendation is reject.

The local future bounds are one decision (D5). At this tip, dropping only `HEADER_AHEAD_MS` is what would make the 2-hour local ceiling reachable. `assessHeader` does not reject at `ts > nowMs + MTP_FUTURE_MS` (`chain.js:2441`) for any clock that line 2438 has not already rejected, and `headerLinkReason`'s second disjunct at `chain.js:2560` is the same dead compare. `stepLoaded` is the exception: it has no 15-second check, and it already rejects `ts > state.clock + MTP_FUTURE_MS` at `chain.js:4039` against the `Date.now()` load clock from `beginLoaded` (`chain.js:3913`) and `bootVerifyNowMs` (`chain.js:4243`). The recommendation is to drop every compare of a header timestamp to the verifier's clock in the same change: the 15-second check and the 2-hour local ceiling, on the node and on the wallet, including the compares that are unreachable today. Leaving line 2441 after deleting line 2438 would create a split that line 2441 cannot produce now. What remains is `ts > parentTs` and median-time-past of header timestamps plus `MTP_FUTURE_MS` (`chain.js:2437`). Those use only header fields, which is what the paper's difficulty sentence uses. After that removal, two honest nodes with different clocks no longer split on a sealed header. `mainnetMayEmit` stays a launch gate.

### Integer arithmetic

Scale. The consensus integer is rho. 1 SHE = 10^11 rho. No second scale for coins. ASERT bits stay Q16.16 (`BITS_FP_SCALE = 65536`), and the main step stays `divRoundNearest`, half away from zero, which is already an integer rule in `crypto/asert.js` and in the wallet.

Rounding. Every consensus quotient of non-negative integers rounds toward zero (bigint floor). The remainder is not a coin and is not given to a later block to "catch up", except where a rule already pays a remainder inside the same total. The pot split's last payee already receives `rest - paid`, so the split conserves. Vault accrual does not: the remainder of `amount * bps * held / (epochBlocks * 10000)` stays unminted, and `fullEpochByPeriods` already publishes `gap = whole - sum`. R145 must not mint that gap to make the sixteen periods match the single floor, and must not drop the gap out of the audit.

Overflow. Recommended bound: refuse a consensus amount above `2^53 - 1` (`MAX_NANOS` / `Number.MAX_SAFE_INTEGER`), which is what `vaultAccrualNanos` and `safeNum` (`node/src/supply.js:56`) already do. A report that cannot be a safe integer fails closed. It does not publish a rounded `Number`. A uint256 end-to-end field is a later card. D2.

What becomes bigint, with no `Number` and no `Math.floor` of a product:

- `hashBonusUnitNanos`. Floor 0. Exact 0 stays 0. A value that does not fit the overflow bound is refused, not rounded to the next even `Number`.
- `accruedNanos` and `reserveRewardNanos` return the bigint quotient or null. They stop returning `Number`.
- `potPaysFromLeaves` divides with bigint. The last payee still takes the remainder.
- `unitsForShare` is an integer shift for `b <= 52`, and the existing cap stays.
- `epochOfPeriod`, `voteCloseHeight`, and the other `Math.floor(Number(...))` index math on heights become integer division of integers.
- `asertNextBits` emergency ease and `blockWorkBig`'s `2^f` term become one integer formula, the same in node, Dart, and any miner check that recomputes work. Today's libm match on the gaps and on the 65536 fractions is evidence that an integer rule can be pinned against known outputs. It is not a reason to keep `Math.log2`. The formula itself is D2. A numerical-continuity soak against every gap is an owner card, not part of the default later job (section G).

`packBits` / `unpackBits` stay the Q16.16 conversion, implemented with integer rounding so node and Dart do not each call `Math.round` on a float.

### Floor 0

`HASH_BONUS_NANOS_FLOOR` becomes 0. `hashBonusUnitNanos` then returns 0 for 0, for a negative, and for a non-finite input. `stepHashBonus` and `_stepBonus` already implement "never below 0" and stay. `HASH_BONUS_NANOS` stays 1. `GENESIS_BONUS` stays 1. `emptyVault` sets `liveHashBonusNanos` from `HASH_BONUS_NANOS`, not from the floor. The fingerprint field `HASH_UNIT_FLOOR` becomes 0. `HASH_BONUS_STEP=1rho`, `HASH_BONUS_OFF=0`, and `HASH_BONUS_CEIL=none` stay. The rate field `RESERVE_RATE` also contains `floor=0`. That is the rate floor. This row does not change it.

## E. Supply

R69 is the public audit: anyone recomputes circulating supply from the chain, and one rho of difference is a mismatch (paper section 6, `whitepaper.md:235`, and the public-supply row in the paper's contents). G12 records that the paper's identity and the node's identity are not the same formula. Both stay visible. This plan does not silently switch the published equation.

Paper, in rho:

```
circulating = potMinted + hashMinted + lockedReturnMinted - burned
```

Locked coin stays inside that total. Locked return is added when it is minted.

Node today, `supplyReport` (`node/src/supply.js:1029-1038`), in bigint rho:

```
circulating        = mintedPot + mintedHash + chainExtra - burned
scheduleEmission   = schedulePot - carry + permittedHashAll
mintedEver         = chainExtra + vaultAccrued
expected           = scheduleEmission + mintedEver - burned + noteBacked
lhs                = circulating + vaultPrincipal + vaultAccrued
difference         = lhs - expected
```

The report also requires `mintedHash + dust + overflow + owed rows == acceptedHash` (`supply.js:1016`). `safeNum` (`supply.js:56`) narrows each published field to a safe JS integer and returns null above `2^53 - 1`. The report then fails closed (`supply.js:1063`). It does not publish a rounded total. R145 keeps that fail-closed behaviour for any field that is still a `Number`, and the public fields a reader checks are the integers, so a rounding step cannot be the published figure.

### Conservation check

For every accepted block, in rho, all terms integers, this equality holds or the block is invalid. A later implementation can evaluate it directly.

```
potMinted + carryOut == potSubsidyNanos(epochIndex(height)) + carryIn
```

with `potMinted >= 0`. That is the check `verifyBlockBody` already writes as `payablePot = wantPot + carryIn` and `mintedPot = payablePot - carryOut` (`chain.js:2803-2804`), once `wantPot` is the height schedule.

```
mintedHash == acceptedUnits * bonusUnit
bonusUnit >= 0
```

`bonusUnit` is the integer `hashBonusUnitNanos` after the floor of 0. Units are the integer share units. The product is the integer product, not a `Number` product.

For each vault accrual that mints, with `denom = epochBlocks * 10000` and `product = amount * bps * held`:

```
minted * denom + (product % denom) == product
minted == product / denom
```

using toward-zero division of non-negative integers. `vaultAccrualNanos` already computes `nanos` and `rem` that way (`vault_accrual.js:76-81`). The object's `denom` field is `VAULT_BPS_DENOM` (10000), not `epochBlocks * 10000`. The check uses the divisor the code divides by. The remainder is not a coin.

Across sixteen period floors of one lock, `gap = wholeEpochFloor - sum(periodFloors)` is unminted. `fullEpochByPeriods` (`vault_accrual.js:227`) already returns that gap. The audit shows it. Rounding does not create it as a coin and does not destroy a coin that was minted. A later job that "fixes" the gap by paying it would mint rho the floor rule does not mint.

The report equality, unchanged in form and now fed by the integer schedule:

```
difference == 0
```

with `lhs` and `expected` as in `supplyReport`. A non-zero difference is a mismatch at that block. One rho is enough, as the paper says.

No step in this design rounds a coin into or out of existence. Pot conservation is an equality, so the split's remainder stays inside the pot total. Hash conservation is an equality at a non-negative unit. Vault conservation is an equality that names the unminted remainder. The public fields are those integers. `safeNum` may still refuse to narrow them; it may not replace them with a nearby `Number`.

The floor change does not break the equalities. A malformed unit that used to mint 1 rho per unit now mints 0, and both sides of `mintedHash == acceptedUnits * bonusUnit` use 0. Existing minted hash is not rewritten.

## F. Consensus pin and band-2 order

R144, R145, and R146 are consensus. They change the pot a height pays, the epoch a rate commit must name, the bonus a malformed unit pays, and the arithmetic two implementations must share. They ride the one R14 pin: `consensusFingerprint(magic)` in `crypto/asert.js:469`, the colon-joined string. A hello carries `sha256` of that string, `fingerprintHelloHash` (`node/src/p2p.js:1460`). `specs/law.md:3` says a later flip of a frozen number is a new book. This plan does not flip it.

Fields the later job moves, as they stand at this tip:

- `HASH_UNIT_FLOOR=` the floor constant (`asert.js:523`). Today that constant is 1. After R146 it is 0.
- `POT_SCHED=` `potSchedPin(days)` (`asert.js:563`, definition `pot_sched.js:71`). The string is `lin-epoch:start=100000000000:step=1000000000:floor=20000000000:epochDays=<days>`. A block clock that still prints only `epochDays` would let two implementations disagree under one fingerprint. The string gains an explicit block clock: 960 blocks a day, index from genesis height 1, the formula in section D. The start, step, and floor stay.
- `EPOCH_DAYS=` (`asert.js:564`) stays 4 or 400. It is the day count inside `epochBlocks = days * 960`, not a millisecond length.
- `VAULT_PERIODS=` 16 (`asert.js:631`) and `VAULT_ACCRUAL=` `epoch-total-bps` (`asert.js:626`) stay, and they now share the block index.
- `BITS=q16.16` (`asert.js:641`) stays. The integer ease rule, if D2 replaces `Math.log2`, is a new field in the same string so node and wallet cannot drift under one pin.
- `HEADER_AHEAD_MS=` (`asert.js:649`) changes when D5 drops that check. `MTP_FUTURE_MS=` stays the median-of-headers ceiling (`chain.js:2437`). The local uses at `chain.js:2441` and the second disjunct of `headerLinkReason` at `chain.js:2560` are unreachable while the 15-second check uses the same `nowMs`. `stepLoaded`'s `state.clock + MTP_FUTURE_MS` at `chain.js:4039` is already live, and it is not a separate fingerprint field. The same fingerprint bump records that accept no longer compares a header timestamp to the verifier's clock, including the compare at line 2441. Deleting only the 15-second check would make line 2441 reachable, and two implementations could then share one string and split on it.

Fields this row does not retune: `HASH_BONUS_STEP=1rho`, `HASH_BONUS_OFF=0`, `HASH_BONUS_MINE=0`, `HASH_BONUS_CEIL=none`, `RESERVE_RATE`'s `floor=0` (that is the rate floor), and `RESERVE_ORACLE`. `mainnetFingerprint` (`crypto/asert.js:657`) appends `:GENESIS=` and `GENESIS_MAINNET`, the genesis constant of the retired v12 mainnet book (mainnet is now `shear-mainnet-q1`). This row does not change it.

Genesis effect. The fingerprint is sealed with the book's genesis. Shipping this change on a chain that has already published the current string is a new book, not a silent patch. The place for it is the genesis of the public-testnet book, under a separate GO. This document is not that GO. No hard fork is implied after a genesis that has sealed a fingerprint. `specs/consensus.md:5` and `:34` are the mint and genesis sentences this plan read. The chain's cutover is the owner's.

Band 2, type Y, with the rows the job names. `ROADMAP.md` is absent here, so this is not a tracker status. Plans already in the tree, read as context and not edited:

- R154, one recursive proof per block, `docs/r154-recursive-block-proof-plan.md`. Research plan. It does not change this pin.
- R156, fold many shares into one claim, `docs/r156-share-fold-claim-plan.md`. That plan says the build waits on R153, which is type N.
- R163, canonical share templates, `docs/r163-canonical-share-templates-plan.md`. Research plan. It assumes a settlement amount. It should assume the amount this clock pays.
- R99, replacement of a waiting send, at most three times. The gap inventory's paper-ahead table puts it in paper section 3. It does not share the epoch or the bonus floor.

These three rows edit the same fingerprint fields and the same settlement amounts (pot epoch, bonus floor, integer division). Splitting them leaves a book whose epoch is still a timestamp while its arithmetic is integer, or a floor field that still says 1. They do not depend on R154's proof bytes, R163's template bytes, or R99's levy replacement. They should land before a proof or a template pins the old clock, because those later rows will check amounts. Recommended order, which is D3 and not a GO: this change first among these Y rows, after combined-1120 and after the owner's GO on the one R14 card; then R163; then R154. R156 after R153. R99 beside them, on its own card, not on this fingerprint.

## G. Feasibility and the later job

Feasible. One later job, after combined-1120 has landed, and only after the owner's GO on the R14 card. Not this job. Effort, once that GO exists and the do-not-edit files are free to change: about one to two weeks for one implementer who already knows this tree. That is the constant split, the call-site swap, the red vectors, and the fingerprint test. It does not include waiting on the owner, a heavy soak, or a numerical-continuity study of `Math.log2`.

The later job edits, and this job does not:

- `crypto/pot_sched.js`, `crypto/vault_accrual.js`, `crypto/asert.js`, `crypto/reserve_oracle.js`, `crypto/reserve_vault.js`, `crypto/leaf_vote.js` (the vote floor stays; tests that expect the clamp of 1 move).
- `node/src/chain.js`, `node/src/supply.js`.
- `contracts/Reserve.sol` (`_chainEpoch` and the launch-versus-floor split; `_stepBonus` already floors at 0).
- `pool/src/pool.js` (`wantLivePot`, `publicStats`, the template stamp's parent-missing path).
- After combined-1120, and not before: `node/src/store.js` (the four `Date.now()` verify clocks), `wallet/lib/shear_ledger.dart` (the future bound and `asertQuoteForHeight` / `blockWork`), `wallet/lib/shear_reserve.dart` (claim window and the local epoch counter). Those paths are on the do-not-edit list until combined-1120 lands. `node/src/p2p.js` only hashes the fingerprint string; it changes when the string changes, and it is also on that list, so the hello check moves in the same later job after the list is free.
- The miner sources stay as they are unless a vector shows the miner invents a timestamp. It does not, at this tip. No miner edit is in the default breakdown.
- `site/whitepaper/**` is not edited.

Ordered steps for that later job:

1. Write the red vectors in section G below, and watch them fail on the current tip for the reasons sections B and C name. Do not loosen them.
2. Split launch (`HASH_BONUS_NANOS`, `GENESIS_BONUS`) from the floor constant. Set the floor to 0. Point `emptyVault` at the launch constant. Confirm a fresh vault still starts at 1 rho.
3. Add the block index and switch pot, Reserve, enact, periods, and the claim window to it. Delete the millisecond epoch as a consensus input. Leave header timestamps for ASERT and for `ts > parent`.
4. Replace the `Number` and libm sites in section B with the integer rules. Refuse the overflow bound. Do not mint `fullEpochByPeriods`'s gap.
5. Reject a header with no usable timestamp on every path in section B's table. Stop passing `Date.now()` into pot, epoch, or ASERT interpretation. Apply D5 in one change. Delete the live 15-second checks (`assessHeader` at `chain.js:2438`, the first disjunct of `headerLinkReason` at `chain.js:2560`, and the wallet's `_kHeaderAheadMs` at `shear_ledger.dart:7578` and `:7945`) and the local 2-hour ceilings, including the ones that are unreachable while the 15-second check remains (`assessHeader` at `chain.js:2441`, the second disjunct at `chain.js:2560`, and the wallet's `_kMtpFutureMs` in those same conditions). Also delete the live load check at `stepLoaded` (`chain.js:4039`), and stop sampling `Date.now()` for it in `beginLoaded` (`chain.js:3913`) and `bootVerifyNowMs` (`chain.js:4243`). The store callers that pass `Date.now()` into those checks (`unprovenAppendReason` at `store.js:3666`, `tipExtendPowOpts` at `store.js:3704`, `tipExtendPowReason` at `store.js:3742` (that helper is called at `store.js:3744`), and the four verify sites) lose that default in the same step. Deleting only line 2438 would make line 2441 a live split. `store.js` and the wallet files wait until combined-1120 has landed.
6. Put the new clock field and `HASH_UNIT_FLOOR=0` into `consensusFingerprint`. Confirm the hello hash moves, and confirm an old string is a different book.
7. Run the light-host vectors. Fix the cause of any red that is still red. Re-run the conservation equality on a short fixture.

### Red-first tests, light hosts

New tests belong to the later job. This job writes none.

Shared vectors, evaluated by node, by the wallet's Dart, and by a small contract or integer fixture. The miner vector is that a job with no timestamp is not filled from `CLOCK_MONOTONIC`; the miner has no epoch function to port.

- Heights 1, 3839, 3840, 3841, and the first height of epoch 80, on the testnet day count. Expected epoch and expected pot from section D. The same heights scaled by 100 for the mainnet day count (epoch length 384000).
- A header timestamp of 0, and a missing timestamp. Node verify and the wallet reject. `wantPotNanos` does not take a caller clock. Two callers with different clocks and the same bad header get the same rejection, not pots of 1.00 SHE and 0.99 SHE.
- A sealed timestamp `T` that already passes `ts > parentTs` and the header-median MTP check. Clocks one millisecond either side of `T - HEADER_AHEAD_MS`: today `assessHeader` rejects the earlier clock at line 2438 and accepts the later clock, and line 2441 rejects neither. `headerLinkReason` rejects only on the first disjunct at line 2560. Clocks one millisecond either side of `T - MTP_FUTURE_MS` do not disagree on `assessHeader` today, because both fail line 2438. Those same 2-hour clocks do disagree on `stepLoaded` at line 4039, which has no 15-second check. After D5, all four clocks accept the header.
- Two accepted headers at the same height whose timestamps differ inside the MTP rule pay the same pot and the same epoch.
- A reorg fixture that replaces timestamps and keeps heights does not change enact or the pot. A reorg that moves a block to a new height does.
- `hashBonusUnitNanos` at 0, -1, 1, and `(1n << 53n) + 3n`. Node, Dart, and the contract return 0, 0, 1, and a refusal (or the exact integer, if D2's bound is wider). Today's node returns 1, 1, 1, and `9007199254740996`. That last case is the red test.
- Pot-split vectors whose `rest * count` exceeds 2^53, checked against the bigint remainder identity in section E.
- `emptyVault` launch bonus is 1 while the floor constant is 0.
- One short chain on which section E's three equalities and `difference == 0` hold, including a vault period gap that stays unminted.
- The fingerprint string contains the block-clock field and `HASH_UNIT_FLOOR=0`, and differs from the parent book's string.

Host needs. One light host, the light lock, one run, then release. Node and Dart on that host, plus a Solidity integer check that does not need a chain. No multi-host run. No heavy slot.

Heavy measurement. Not justified for the default job. The ease-term and block-work comparisons already run for this plan matched on the sampled gaps and on every Q16 fraction, and the red vectors pin the integer replacements. A sweep that asks the integer ease to match today's `Math.log2` on a large gap set is a separate owner card. It is the only measurement that would ask for more than a light host, and it does not start without that card.

## H. Owner decisions

Each item is open. The recommendation is not a GO. Agent text is not approval.

### D1. Epoch length and anchor

Options:

1. Paper lengths, genesis at height 1 as the start of epoch 0: `epochIndex = floor((height - 1) / (epochDays * 960))`, with `epochDays` 4 or 400. Each epoch and each of the 16 periods is a full block count of real blocks.
2. The same lengths, but `floor(height / epochBlocks)`, which is what `periodIndexAt` does today. Height 0 is the phantom start, and the first period is one block short on a chain whose first block is height 1.
3. A different length or a timestamp epoch. That keeps the drift in section A and contradicts the paper's "measured in blocks (960 a day) and counted from genesis."

Recommendation: option 1. Reorg recomputes from canonical height only.

### D2. Scale, rounding, overflow, and the ease term

Options:

1. Rho integers, toward-zero division of non-negative values, remainder unminted (except the pot split's in-total remainder). Refuse amounts above `2^53 - 1`. ASERT main step stays Q16.16 half-away-from-zero. Replace `Math.log2` and the Dart `log/ln2`, and the `2^f` in block work, with one integer formula pinned by vectors.
2. The same rounding, but widen the overflow bound to a full uint256 in this same change.
3. Keep the libm ease and the `Number` conversions, and pin a cross-language vector instead of an integer formula.

Recommendation: option 1. Option 2 is a real bound, and it is a larger card than these three rows. Option 3 leaves R145's "integers only" unmet, and the measured libm match can move when the runtime moves. The integer ease formula is chosen so that it is exact and shared. It does not have to reproduce `Math.log2` on every gap. If the owner wants bit-identical ease with today's libm, that is the heavy card in section G, and it is not the default.

### D3. One change or three

Options:

1. One later job and one fingerprint bump covering R144, R145, and R146.
2. Three jobs and three fingerprint bumps, in the order floor, then clock, then integers, or any other order.
3. One job that also pulls in R154, R156, R163, or R99.

Recommendation: option 1. The three rows edit the same fields and the same call sites. Option 2 publishes intermediate books. Option 3 mixes proof bytes and send replacement into the settlement pin. Order against the other Y rows: this change first after combined-1120, then R163, then R154, R156 after R153, R99 on its own card.

### D4. A header with no usable timestamp

Options:

1. Reject the header. Do not substitute the local clock, the parent plus one, or zero.
2. Treat a missing timestamp as the parent timestamp plus one millisecond.
3. Keep today's substitution in `wantPotNanos` and the pool.

Recommendation: option 1. Option 2 still invents a consensus field. Option 3 is the 0.01 SHE split in section B.

### D5. Local future bound

Options:

1. Drop every compare of a header timestamp to the verifier's clock, in one change. That is the live 15-second check (`assessHeader` at `chain.js:2438`, the first disjunct of `headerLinkReason` at `chain.js:2560`, and the wallet's `_kHeaderAheadMs`) and the local 2-hour ceiling. The 2-hour ceiling is already live at `stepLoaded` (`chain.js:4039`) against `beginLoaded`'s clock. It is written, and unreachable today, at `assessHeader` (`chain.js:2441`), the second disjunct at `chain.js:2560`, and the wallet's `_kMtpFutureMs`. Keep `ts > parentTs` and median-time-past of header timestamps plus `MTP_FUTURE_MS` (`chain.js:2437`).
2. Drop only the 15-second check and keep `ts > nowMs + MTP_FUTURE_MS`.
3. Keep both local bounds.

Recommendation: option 1. Option 2 is not enough, and it is not what the code does today. At this tip `assessHeader:2441` and the second disjunct at `headerLinkReason:2560` are unreachable while the 15-second check uses the same `nowMs`, so clocks one millisecond either side of `T - MTP_FUTURE_MS` do not disagree on the append path. Option 2 deletes the check that makes those lines dead, and then they reject a header that leads the verifier's clock by more than 2 hours. `stepLoaded:4039` already does that, because it has no 15-second check. The paper's difficulty rule uses the parent timestamp. `mainnetMayEmit` is not this decision. The fingerprint records the removal, as section F says.

### D6. Testnet arrival-stub day

Options:

1. Leave the stub at 24 blocks on testnet and 960 on mainnet. Say so in the pin, where `VAULT_TESTNET_DAY` already appears. Do not change it inside R144.
2. Make the stub day 960 on every book.

Recommendation: option 1. The paper's 960 is the epoch day. The stub was introduced because a 960-block day never starts inside a 240-block testnet period. Unifying it changes accrual, which is a separate supply question.

### D7. Nothing further is pre-approved

Building, pinning, pushing, and merging wait for the owner's GO on the R14 card. The rows stay TO DO until that work exists and the owner accepts it. This plan does not ask for that GO and does not record it.

## Review note

Chosen lanes, applied by this plan to the document only, read-only: CA, Supply, VS, PROT, PSA, ME, AC. Each verdict is PASS with 0 open findings. No lane outside the collated set was added.

Skipped, with the reason each skip still holds after the document was read:

- PA. No privacy surface change. The plan does not change note hiding, destinations, or what a share reveals.
- WH. No wallet key handling change. The wallet lines in sections A and B are header-clock and reserve-clock checks, not key storage or signing.
- HOST. No host change. The later job does not change a service or a machine. The read-only measurement for this plan used the light lock once and released it.
- WEB. No site change. The whitepaper is cited and not edited.
- FUX. No UX change. `sealedAvgBlockRewardShe` and `vortexFlowNanos` are named as display so they are not mistaken for consensus. No screen moves.

CA. PASS, 0 open. Sections A through C cite file, function, and line at `be5c4713`. The body pot fallback at `verifyBlockBody:2791` is distinguished from the functions that substitute a clock, and from `assessHeader`'s rejection of timestamp 0. The accept-path clocks are named: `unprovenAppendReason` at `store.js:3666`, `tipExtendPowOpts` at `store.js:3704`, `tipExtendPowReason` at `store.js:3742` (that helper is called at `store.js:3744`), `beginLoaded` at `chain.js:3913`, `stepLoaded` at `chain.js:4039`, and `bootVerifyNowMs` at `chain.js:4243`. D5 covers the live reject at `chain.js:2438`, states that `chain.js:2441` and the second disjunct at `chain.js:2560` are unreachable while the 15-second check uses the same `nowMs`, and keeps the 2-hour pair only on `stepLoaded:4039`. The miner is an explicit none. The do-not-edit files are named as later work, not edited here. The document's only tree change is itself.

Supply. PASS, 0 open. Section E gives one check: the pot equality, the hash equality at a non-negative unit, the vault remainder equality, and `difference == 0`. The period gap stays unminted. The floor of 0 does not burn minted coin. `safeNum` stays fail-closed and is not the published rounding. The paper identity and the node identity are both stated, which is G12, and neither is silently replaced.

VS. PASS, 0 open. Pot, Reserve commit, enact, periods, and the claim window read one height index. The rate ballot is left to R78 and R136. Launch bonus and floor are split so `emptyVault` cannot take a floor of 0 as the launch unit. The contract's `GENESIS_BONUS` stays 1. The 24-block stub is D6, not a silent change.

PROT. PASS, 0 open. Timestamp spacing can move today's pot, rate key, and enact inside the header MTP cap. That ends when the epoch is height. A missing timestamp is rejected on the full path, so it is not an accept-path split. The remaining split is the caller clocks in section B. `unprovenAppendReason` feeds `Date.now()` to `assessHeader`. Clocks one millisecond either side of `T - HEADER_AHEAD_MS` disagree at `chain.js:2438`. Line 2441 and `headerLinkReason`'s second disjunct at line 2560 are unreachable while that 15-second check uses the same `nowMs`, so a 2-hour pair does not split the append path. `beginLoaded` feeds `Date.now()` to `stepLoaded`, which has no 15-second check, and clocks one millisecond either side of `T - MTP_FUTURE_MS` disagree at `chain.js:4039`. Dropping only the 15-second check would make `assessHeader:2441` reachable. D5 removes both local ceilings in the same change. A negative bonus unit mints 1 rho today and 0 under the floor. Neither path pays a negative.

PSA. PASS, 0 open. Share units stay an integer shift under the existing 52-bit cap. No live fork at bits 53 is claimed. The pot split's float multiply is replaced by bigint floor, and the scan that matched is not offered as a proof. Pool `wantLivePot` is named as a non-accept path that can still feed a template. Hash bonus per unit is the integer product in section E.

ME. PASS, 0 open. The economic drift is 0.01 SHE per epoch boundary, paid early or late as header spacing moves against 3840 blocks, until the 0.20 SHE tail. A fast chain inside one timestamp epoch keeps the 1.00 SHE pot for more than 3840 blocks. The floor of 0 changes only the malformed unit. The launch unit stays 1 rho, so miner pay at genesis is unchanged.

AC. PASS, 0 open. An attacker who spaces timestamps inside `ts > parent` and the header MTP cap moves the epoch relative to height and therefore the pot, the rate commit, and enact. Two builders can seal different genesis anchors from `buildTemplate`'s height-1 fallback, and different child stamps from `templateStampMs` when the parent timestamp is not finite. The design refuses both. A missing timestamp cannot select a pot on the assess path. A header that already has a timestamp can still split two verifiers. `unprovenAppendReason` compares it with `Date.now()` at 15 seconds (`chain.js:2438`). The 2-hour compare at `chain.js:2441` does not reject either clock in that pair, and `headerLinkReason`'s second disjunct at line 2560 is unreachable for the same reason. The load clock compares the header at 2 hours (`stepLoaded:4039`) because that path has no 15-second check. Deleting only the 15-second check would make the 2-hour ceiling on `assessHeader` reachable. D5 deletes both in one change, and leaves the median of header times. Vote close is a height and enact is a time, so the bonus step can land on a different block than the height clock would choose. One boundary block closes that. No new signature, network, or privacy attack is introduced by the design. The fingerprint bump is the whole consensus effect, and it waits on the owner's GO.
