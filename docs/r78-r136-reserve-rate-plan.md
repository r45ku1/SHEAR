# R78 and R136: remove the vault rate ballot, and set the Reserve rate in every node

Plan only, read against `feat/shear-testnet-v12` at `be5c4713216df81c3fa7f2b626c6e408a891fa44`. No product code, no pin, no consensus change, and no implementation is in this document. R78 and R136 stay TO DO. Nothing here is a GO. Agent text is not approval.

Live titles, band 2, type Y:

- R78: Remove the vault rate ballot.
- R136: Reserve rate set automatically by the protocol in every node just before each epoch and fixed for the epoch, with no operator entry; locked return accrued per full period held.

An older title was a Sentinel node committing the median central-bank base rate of the IMF advanced economies. The live roadmap title is the automatic rate, with no operator entry. C-566 rules the source: an automated signed Sentinel oracle commits that median as one integer bps. D1 and D2 record that ruling. This tree has no `docs-1120/roadmap.md`. The rows stay TO DO.

The R144 plan recommends one height clock, `epochIndex = floor((height - 1) / (epochDays * 960))`, with height 1 as the start of epoch 0. The R145 plan recommends rho integers, toward-zero division, an unminted remainder, and a refusal of a minted amount above `2^53 - 1`. Neither plan is in this tree. Section D uses the height clock and the integer rule, with the epoch width and the period count C-566 ruled. It does not describe them as code at this tip. The R144 plan on disk is unchanged, and section F says what C-566 changes in it.

The chain is paused. No old chain has to keep working. A later job replays from genesis.

## A. Today at this tip

`epochBps` is basis points for one whole epoch. `GENESIS_BPS` is 281 (`crypto/reserve_oracle.js:19`). One SHE is `10^11` rho. One π leaf is `PI_SHE_NANOS` = 314159265358 rho (`crypto/asert.js:723`). A read-only call of `emptyVault` (`crypto/reserve_vault.js:1851`) returned `epochBps` 281. The assignment is `epochBps: GENESIS_BPS` at `crypto/reserve_vault.js:1867`.

### Where the rate is set

| What | File | Function | Line |
| --- | --- | --- | --- |
| Genesis constant, 281 bps | `crypto/reserve_oracle.js` | `GENESIS_BPS` | 19 |
| Same constant on the contract | `contracts/Reserve.sol` | `GENESIS_BPS` | 106 |
| Constructor copies it into `annualBps` and `epochBps` | `contracts/Reserve.sol` | constructor assignment | 217 and 218 |
| Fresh vault | `crypto/reserve_vault.js` | `emptyVault` | 1851, assignment 1867 |
| Epoch open copies a queued or running rate into `epochBps` and `freezes` | `crypto/reserve_vault.js` | `applyEpochOpen` | 2504 |
| Append-only rate table; a second write does not replace a key | `crypto/reserve_vault.js` | `appendEpochRate` | 2608 |
| Roll carries gaps, opens the epoch, then applies the ballot | `crypto/reserve_vault.js` | `syncVaultEpoch` | 2654, ballot call 2688 |
| Passed `rr` step overwrites `epochBps`, `pendingRates`, `freezes`, and `rateTable` | `crypto/leaf_vote.js` | `activateBallot` | 401, write at 415 |
| Contract step writes `epochBps`, `annualBps`, `epochRateOf`, and `epochRateKnown` | `contracts/Reserve.sol` | `_activateOne` | 1282, writes at 1291 and 1292 |
| Contract roll calls that step | `contracts/Reserve.sol` | `_syncEpoch` | 564, call at 597 |
| Carried rate copied when the opening epoch has no stored rate | `contracts/Reserve.sol` | `_syncEpoch` | 588 |
| First open takes the fourteen-literal bundle; a later open keeps the running rate; both write `epochBps` and `annualBps` | `contracts/Reserve.sol` | `_applyEpochRate` | 540, writes at 547 and 548 |
| That bundle, fourteen literals reduced to 281 | `contracts/Reserve.sol` | `_bundledEpochBps` | 531 |
| Median-3b boundary queues `pendingRates` | `crypto/reserve_vault.js` | `applyReserveBlock` | 4656, write at 4725 |
| Contract stores a caller rate for one epoch index | `contracts/Reserve.sol` | `commitRate` | 342 |
| Bundle average, used when no report window is active | `crypto/reserve_oracle.js` | `trimmedMeanBps` | 102 |
| Report-window average, used only after an activation height | `crypto/reserve_oracle.js` | `epochBpsFromReports` | 352 |
| Fixed rule versus median-3b | `crypto/reserve_oracle.js` | `oracleRuleAt` | 197 |

`oracleRuleAt` returns `fixed` while `ORACLE_ACTIVATION_HEIGHT` is null (`crypto/reserve_oracle.js:32`). A read-only call of `oracleRuleAt(1)` returned `fixed`. In fixed mode, `applyReserveBlock` does not write `pendingRates`. The JS open path keeps 281 until the `rr` ballot. The contract also writes `epochBps` on the roll, in `_applyEpochRate`, before that ballot step. The wallet has a separate copy, written by `observeRate` and by `applyRemotePortal`, in the table below.

### Where a vote is cast, tallied, and activated

Parameters are the set `hb` and `rr` (`crypto/leaf_vote.js:42`). `voteParam` (`crypto/leaf_vote.js:75`) returns null for any other name. `proposalId` (`crypto/leaf_vote.js:81`) is sha256 of `shear-vote-proposal-v1`, the epoch, and that name. A null parameter has no proposal id.

End to end for `rr`:

1. Cast. `applyLeafVote` (`crypto/reserve_vault.js:4598`) reads `voteParam` at line 4605. An unknown parameter returns `bad_amount` at line 4610. A known parameter, including `rr`, is accepted inside the height window from `voteWindowOpen` (`crypto/leaf_vote.js:171`). The window ends at `voteCloseHeight` (`crypto/leaf_vote.js:162`), which is the open height plus `voteCloseDay` (`crypto/leaf_vote.js:150`) times 960. `recordVote` (`crypto/leaf_vote.js:326`) keeps the highest seq, at most `VOTE_SEQ_CAP` 8 (`crypto/leaf_vote.js:27`). The wallet's posted vote sets `voteParam` to `hb` at `wallet/lib/shear_reserve.dart:2645`. `voteProposalId` (`wallet/lib/shear_vault_reward.dart:811`) still returns an id for `rr` at line 812. A hand-built transaction can therefore carry `rr`. The stock wallet path does not.
2. Map into the contract. `executeReserveTx` (`crypto/reserve_evm.js:1088`) sets paramId 1 when `voteParam` is `rr`, and 0 otherwise, at line 1171. `castVote` (`contracts/Reserve.sol:1144`) reverts when paramId is greater than 1, at line 1153. `_proposalId` (`contracts/Reserve.sol:1218`) uses the name `hb` for 0 and `rr` for every other id, at line 1219.
3. Tally. `maybeTallyBallots` (`crypto/reserve_vault.js:4469`) calls `tallyBallot` for `hb` and for `rr` at line 4473. `tallyBallot` (`crypto/leaf_vote.js:369`) waits until `voteTallyReady` (`crypto/leaf_vote.js:180`), which is 100 blocks after the close (`VOTE_FINALITY_BLOCKS`, `crypto/leaf_vote.js:28`). `ballotDirection` (`crypto/leaf_vote.js:236`) returns 0 unless turnout is at least one fifth of the census (`VOTE_QUORUM_NUM` 1 and `VOTE_QUORUM_DEN` 5 at lines 30 and 31) and at least two thirds of the non-hold votes point the same way. A read-only call returned 0 for 1 vote out of 10 leaves, 1 for 2 votes out of 10, 0 for 3 up and 2 down, and 1 for 4 up and 2 down. The contract `tallyBallot` (`contracts/Reserve.sol:1186`) accepts paramId 0 or 1.
4. Activate at the roll. `applyReserveBlock` (`crypto/reserve_vault.js:4656`) calls `maybeTallyBallots`, then `syncVaultEpoch` when the bonus is already enacted. `syncVaultEpoch` (`crypto/reserve_vault.js:2654`) calls `applyEpochOpen` and then `activateBallot` at line 2688. `activateBallot` (`crypto/leaf_vote.js:401`) reads the left epoch's `rr` step and, when that step was tallied, calls `stepRate` and writes the result onto the epoch that is already current. The contract does the same from `_syncEpoch` (`contracts/Reserve.sol:564`) at line 597 through `_activateBallot` (`contracts/Reserve.sol:1277`), which calls `_activateOne` for paramId 0 and paramId 1.

### Where the rate is stepped

`stepRate` (`crypto/leaf_vote.js:207`) adds or subtracts `floor(current / 10)` (`VOTE_STEP_DEN` is 10 at line 34). A hold returns the current rate. A result below `RATE_FLOOR_BPS` 100 (line 32) becomes 100. A result above `RATE_CEIL_BPS` 2000 (line 33) becomes 2000. A current below 10 does not move. A read-only call returned 309 up from 281, 253 down from 281, 281 on hold, 100 when stepping 100 down, and 9 when stepping 9 up. The contract uses the same tenths clamp with the literals 100 and 2000 inside `_activateOne` at `contracts/Reserve.sol:1290`, through `_clampStep` (`contracts/Reserve.sol:1267`).

`stepHashBonus` (`crypto/leaf_vote.js:193`) is the other ballot. It moves one rho and is not the Reserve rate. This plan does not change it.

### Where a commit or an outside number can enter

`derivedCommitIndex` (`crypto/reserve_vault.js:3071`) is the vortex index of a header time against genesis. `chainEpochIndex` (`crypto/reserve_vault.js:3084`) uses it. `applyReserveBlock` refuses a median-3b commit whose epoch index is not that vortex index, at line 4702. On a boundary it then requires `commit.epochBps` to equal `epochBpsFromReports` and stores that number at line 4725. `verifyBlockBody` (`node/src/chain.js:2699`) requires a commit on a median-3b boundary at line 2841, and checks the commit at line 2855. `oracleRuleAt` is `fixed` today, so those branches do not run.

`commitRate` (`contracts/Reserve.sol:342`) does not recompute a rate. It stores the caller's bps when the caller is the node driver, the bps is at most 10000, and the epoch index matches `_chainEpoch` (`contracts/Reserve.sol:357`), which is a millisecond index. `executeBlockEvm` (`crypto/reserve_evm.js:1298`) forwards a coinbase `rateCommit` into that call.

The header comment at `crypto/reserve_oracle.js:7` says a live page fetch is not consensus. `crypto/reserve_oracle.js:8` names Disk JSON and a coinbase field, and `crypto/reserve_oracle.js:9` names an admin and a miner observation, as not inputs. The code matches that only while activation stays null. `BUNDLED_POLICY_TENTHS` (`crypto/reserve_oracle.js:62`) is fourteen hardcoded tenths. A read-only call summed them to 39400 and `trimmedMeanBps` returned 281, the same as `GENESIS_BPS`. `quorumEpochBps` (`crypto/reserve_oracle.js:123`) accepts that list only when every tenth matches the constant. `reserve/methodology.md:81` says the same: the node does not read a URL, `latest.json`, a snapshot file, a coinbase field, or an environment rate to choose the number. After an activation height, `epochBpsFromReports` does take coinbase reports. That height is null, so the branch is off, and it is still in the tree.

### Where the rate is read or paid

| What | File | Function | Line |
| --- | --- | --- | --- |
| Rate remembered for an epoch, else the latest earlier rate, else `epochBps` | `crypto/reserve_vault.js` | `rateForEpoch` | 3162 |
| One period of one π leaf: `floor(amount * bps * period / (epochBlocks * 10000))` | `crypto/vault_accrual.js` | `vaultAccrualNanos` | 62 |
| Epoch and period widths | `crypto/vault_accrual.js` | `vaultEpochBlocks`, `vaultPeriodBlocks` | 47 and 51 |
| Leaf claim returns when the looked-up value is 64 hex and the reward equals the period constant | `crypto/reserve_vault.js` | `consensusClaim` | 1546, lookup at 1556, constant at 1560 |
| Period index divided by the periods in one epoch | `crypto/vault_accrual.js` | `epochOfPeriod` | 115, divide at 118 |
| Epoch open stores the lock root under the epoch index | `crypto/reserve_vault.js` | `applyEpochOpen` | 2507 and 2509 |
| Period snapshot stores a 64-hex root under the period index | `crypto/reserve_vault.js` | `snapshotPeriodRoot` | 2615, key at 2620, write at 2629 |
| Production call of that snapshot | `crypto/reserve_vault.js` | `applyReserveBlock` | 5024 |
| Proof header reads `_rateFor` of the epoch index `epoch / 16` | `contracts/Reserve.sol` | `_vaultHead` | 1365, read at 1367 |
| Known epoch rate, else the newest earlier known rate, else `epochBps` | `contracts/Reserve.sol` | `_rateFor` | 365 |
| Arrival epoch pays a millisecond fraction | `crypto/reserve_vault.js` | `partialInterest` | 2761 |
| Later epoch pays `floor(amount * bps / 10000)` | `crypto/reserve_vault.js` | `epochInterestBig` | 204 |
| Those two sums are what a portal is owed | `crypto/reserve_vault.js` | `trancheDue` | 3228 |
| Same two sums listed for mint | `crypto/reserve_vault.js` | `stakeRewardsDue` | 385 |
| Full-epoch floor, `days` ignored, returned as a Number | `crypto/reserve_oracle.js` | `reserveRewardNanos` | 581 |
| Millisecond accrual, capped at one epoch | `crypto/reserve_oracle.js` | `accruedNanos` | 596 |
| Wallet full-epoch floor, `days` ignored | `wallet/lib/shear_reserve.dart` | `reserveInterestNanos` | 1434 |
| Wallet millisecond accrual | `wallet/lib/shear_reserve.dart` | `accruedNanos` | 1441 |
| Caller `annualBps` from 0 through 10000 stored as `oracleBps` | `wallet/lib/shear_reserve.dart` | `observeRate` | 2030 |
| Fresh observation, else the previous `epochBps` | `wallet/lib/shear_reserve.dart` | `_freezeEpochBps` | 1777 |
| That freeze copied into `epochBps` | `wallet/lib/shear_reserve.dart` | `_beginEpoch` | 1787 |
| π join after enact calls that copy | `wallet/lib/shear_reserve.dart` | `deposit` | 2037, call at 2071 |
| Portal JSON `epochBps`, when non-negative, replaces the wallet rate | `wallet/lib/shear_reserve.dart` | `applyRemotePortal` | 1901, write at 1963 |
| First learn with no JSON rate copies the freeze | `wallet/lib/shear_reserve.dart` | `applyRemotePortal` | 2008 |
| Node observe refuses and does not write `epochBps` | `crypto/reserve_oracle.js` | `observeRate` | 521, return at 525 |
| Node wrapper of that refusal | `crypto/reserve_vault.js` | `observeRate` | 3020 |
| Contract observe reverts and does not write `epochBps` | `contracts/Reserve.sol` | `observeRate` | 305, revert at 308 |
| Contract stub from the next stub-day to the period end | `contracts/Reserve.sol` | `arrivalStubOf` | 1253 |
| Obligation ceiling used by the vault identity | `crypto/reserve_vault.js` | `schedulePermittedNanos` | 1955 |
| Public vault identity | `crypto/reserve_vault.js` | `supplyIdentity` | 1986 |
| Node supply difference | `node/src/supply.js` | the difference at line 1038 | 1029 to 1038 |
| RPC reads `epochBps` | `node/src/rpc.js` | reads at 169, 198, 726, 752 | those lines |
| Store passes `committedBps` from `epochBps` | `node/src/store.js` | reads at 2959, 4637, 5530 | those lines |
| Help text | `node/src/help.js` | the oracle line | 67 |
| Oracle view, display | `node/src/oracle_feed.js` | `oracleView` | 58 |
| Audit accepts a non-negative integer `epochBps` | `node/src/public_supply_audit.js` | `epochReady` | 274 |
| Seal commits the live `epochBps` | `crypto/vault_seal.js` | `vaultCommitment` | 41 |
| Coinbase commit bytes | `crypto/chronoflux.js` | `compactTx` | 826 |
| CLI print | `wallet/lib/shear_cli.dart` | the rewards print | 1308 |
| Wallet screen calls the full-epoch floor | `wallet/lib/main.dart` | the reserve roll | 4871 |

`vaultEpochBlocks` is `epochDays * 960`. A read-only call returned 3840 and period 240 on testnet, and 384000 and period 24000 on mainnet. For one π leaf at 281 bps, `vaultAccrualNanos` returned 551742209 rho for one testnet period, remainder 30143520. `fullEpochByPeriods` (`crypto/vault_accrual.js:227`) returned whole 8827875356, sixteen-period sum 8827875344, gap 12. The gap is not minted by that function.

`consensusClaim` (`crypto/reserve_vault.js:1546`) requires `earnEpoch` to equal `rootEpoch`. It passes that same `earnEpoch` to `epochOfPeriod` at `crypto/reserve_vault.js:1554`. `epochOfPeriod` (`crypto/vault_accrual.js:115`) divides that period index by the periods in one epoch at `crypto/vault_accrual.js:118`. `VAULT_PERIODS_PER_EPOCH` (`crypto/vault_accrual.js:43`) is 16. The lookup at `crypto/reserve_vault.js:1556` reads `epochStartRoots` under `String(earnEpoch)`. That key is the period index. `applyEpochOpen` stores `epochStartRoots[String(idx)]` at `crypto/reserve_vault.js:2507` and writes the value at `crypto/reserve_vault.js:2509`. There `idx` is the epoch index. The median-3b freeze records that same `idx` as `epochIndex` at `crypto/reserve_vault.js:2528`. The fixed-rule freeze records it at `crypto/reserve_vault.js:2556`. Every open assigns `state.epochIndex` at `crypto/reserve_vault.js:2587`. The store key is the epoch index. The lookup key is the period index. A later period is paid from that store only when the period index numerically equals an opened epoch index and the stored value is 64 hex. `snapshotPeriodRoot` (`crypto/reserve_vault.js:2615`) stores a root under `floor(height / period)` at `crypto/reserve_vault.js:2620` and writes it at `crypto/reserve_vault.js:2629`. `applyReserveBlock` calls that function at `crypto/reserve_vault.js:5024`. That key is the period index. The written value is the live lock root when the live root is 64 hex, and otherwise `EMPTY_VAULT_ROOT` (`crypto/reserve_vault.js:108`), a sha256 hex digest, so the write is 64 hex. The first write of a key wins, at `crypto/reserve_vault.js:2508` and at `crypto/reserve_vault.js:2623`. The function returns a claim when the looked-up value matches 64 hex and `vaultPublicReward` equals the period constant at `crypto/reserve_vault.js:1560`. It returns null when the key is missing or is not 64 hex, or when the reward is not that period constant. It does not return null for every later period. A later period is also paid when `snapshotPeriodRoot` has stored a 64-hex root under that period index.

`trancheDue` does pay. The arrival epoch pays `partialInterest` of `remainMs` over the millisecond epoch. Each later epoch pays `epochInterestBig`, a full-epoch floor, not one period. `stakeRewardsDue` lists the same numbers for mint. That is a second payment stream beside the leaf claim.

### Specs

`specs/methodology.md` is not in this tree. The rate methodology is `reserve/methodology.md`.

- `reserve/methodology.md:81` says a vote moves the hash-bonus unit and does not move this rate, that `epochBps` does not change mid-epoch, and that there is no per-epoch step. It also describes the fourteen-bank average and, after activation, the miner median.
- `specs/law.md:131` says `epochBps` stays at 281 until the oracle activation height, that a vote does not set it, and that a boundary then commits the 3b average. The same line gives the pay formula `floor(active * epochBps / 10000)`.
- `specs/emissions.md:48` says staked principal accrues at the frozen `epochBps`. `specs/emissions.md:50` describes a hash-bonus vote and says the pot schedule does not change. `specs/emissions.md:52` repeats the full-epoch floor and says mid-epoch observations are display-only. It does not name an `rr` ballot.
- `specs/consensus.md:38` says the Reserve mints interest at the frozen `epochBps` and that any other mint is invalid.
- `specs/reserve.md:9` says interest is `floor(stakedNanos * epochBps / 10000)` on staked principal, and that `annualBps` never mints.
- `specs/reserve-note.md:7` and `specs/reserve-note.md:8` describe the same full-epoch floor and the genesis average until activation.

### The 12 Nov 2026 note, checked here

That note was read against an older tip. These claims were re-read at this tip.

| Claim in the note | At this tip |
| --- | --- |
| `PARAMS` contains `hb` and `rr`, and any other name has no proposal id | Holds. The set is at line 42, not 39. |
| Both ballots are tallied every block and `rr` is stepped at the roll by `stepRate` | Holds. Tally is `maybeTallyBallots` at line 4469, not 4373. `activateBallot` is at line 401, not 394. |
| The step is a tenth, clamped to 100 and 2000, and 281 becomes 309 | Holds. The call returned 309 and 253. |
| The contract activates paramId 1 onto `epochBps` | Holds. `_activateOne` is at line 1282. The roll call is at line 597, inside `_syncEpoch` at line 564. |
| The wallet posts `hb` only, and a helper still accepts `rr` | Holds. The post is at `wallet/lib/shear_reserve.dart:2645`. The helper is `voteProposalId` at line 811, and the `rr` check is line 812. |
| Specs say a vote cannot change the rate | Holds for `reserve/methodology.md:81` and `specs/law.md:131`. `specs/emissions.md` does not name `rr`. `specs/methodology.md` is absent. |
| After removal, the rate would move only on the carried commit path, with the oracle off and the rule fixed | The rule is fixed, and the oracle activation is null. The note's "only the commit path" is the state after R78, not the state today. Today the ballot still writes `epochBps`. |
| `stepRate` has no other production caller | Holds in this tree's production JS: the writer is `activateBallot`. |

The note's fingerprint proposal was a new field beside `VOTE_BALLOT=leaf-v2`. Section F names the fields that already exist. Section H does not treat the note's D1 to D7 as decided.

### Whitepaper section 10, quoted, not edited

`site/whitepaper/whitepaper.md:346` says each lock accrues a locked return at the Reserve rate set for the epoch for every full period it is held, starting with the first full period after the lock is made, and that only full periods count. The locked return is new SHE, created when it is claimed. A lock made in the cutoff, the last day on testnet or the last 99 days on mainnet, accrues nothing that epoch.

`site/whitepaper/whitepaper.md:350` says the Reserve rate is set automatically by the protocol, inside every node, just before each epoch begins. Every node arrives at the same figure. No operator, developer, or vote can enter, set, or change it. It then holds for the whole epoch. No person decides it.

`site/whitepaper/whitepaper.md:354` says the community votes on one parameter, the hash bonus, up or down by 1 rho, and that it never falls below 0. `site/whitepaper/whitepaper.md:360` states quorum of one fifth, counting holds. `site/whitepaper/whitepaper.md:361` states two thirds of the non-hold votes, and that a tie holds. `site/whitepaper/whitepaper.md:367` says the ballot cannot change the Reserve rate.

`site/whitepaper/whitepaper.md:230` states `circulating = pot minted + hash bonus minted + locked return minted − burned`. `site/whitepaper/whitepaper.md:233` says locked coin stays inside circulating, and the locked return is added when it is claimed. `site/whitepaper/whitepaper.md:245` says locked return minted never exceeds what the full periods held and the epoch's rate permit.

The epoch table at `site/whitepaper/whitepaper.md:340` says epochs are 4 days on testnet and 400 days on mainnet, measured in blocks (960 a day) and counted from genesis, and that each epoch has 16 periods. That clock is not what `derivedCommitIndex` implements. The R144 plan's height index is the clock section D uses.

## B. Gaps, and what each one allows

1. A vote can move the rate. `activateBallot` and `_activateOne` apply a tallied `rr` step at the roll. From 281, one passing up step sets 309 and one passing down step sets 253, clamped to 100..2000. Who: any live lock that gets a valid leaf vote into a block during the height window, with quorum one fifth and two thirds of the non-hold votes. The stock wallet posts `hb` only. A hand-built `voteParam` of `rr` is enough, because `applyLeafVote` accepts it. When: once, at the roll of the epoch being left, written onto the epoch that has just opened. `site/whitepaper/whitepaper.md:350`, `site/whitepaper/whitepaper.md:367`, `reserve/methodology.md:81`, and `specs/law.md:131` say a vote does not do this.

2. The rate is not computed by every node just before the epoch. Nothing in `applyEpochOpen` evaluates a protocol formula. Fixed mode keeps the previous number. The paper's "just before each epoch" does not happen. A later epoch can sit on a rate a vote wrote, for the whole epoch, with no second check.

3. Two clocks. `derivedCommitIndex`, `_chainEpoch`, enact, and the rate-commit index use header time. `voteCloseHeight`, `vaultEpochBlocks`, and `periodIndexAt` (`crypto/vault_accrual.js:106`) use blocks. A chain whose headers are not 90 seconds apart opens the vault epoch on a different block from the height epoch. A timestamp reorg changes the rate key and whether the roll has run. A height reorg changes the vote window and the period index. The paper's epoch is the block count. The R144 plan names one height clock so those disagreeing indexes become one index. That clock is not in this tree.

4. An outside number is still specified. `ORACLE_LAW` is `basket-mean-14` (`crypto/asert.js:331`). The fingerprint field at `crypto/asert.js:521` publishes it. `RESERVE_ORACLE` at `crypto/asert.js:565` publishes median-3b, 14 banks, quorum 10, and the activation pin. `RESERVE_RATE` at `crypto/asert.js:566` publishes genesis 281, floor 0, and the bundle root. While activation is null, reports do not move `epochBps`. Setting the activation height, which is a consensus constant, turns on `epochBpsFromReports`. Miners' coinbase reports would then move the next rate, subject to the 10-bank and two-thirds median. That is an operator entry. It is off, and it is one constant away. `site/whitepaper/whitepaper.md:350` allows no such entry. The fourteen hardcoded tenths are a person-chosen genesis number that happens to average to 281. They are not a per-epoch entry today. Refreshing them is a software change, which the paper allows only as new node software, not as a feed.

5. `commitRate` trusts the driver. The contract checks the epoch index and a ceiling of 10000. It does not recompute the bundle or the report average. `verifyBlockBody` checks the JS commit. A driver that called `commitRate` with another bps would store a rate the JS verifier would have rejected. The two copies are not the same rule.

6. Locked return is not "per full period" on the path that pays. `trancheDue` pays a millisecond fraction for the arrival epoch and a full-epoch floor for every later epoch. A partial period therefore mints, and a full epoch mints sixteen times a period only by accident of the arithmetic, not by sixteen claims. `site/whitepaper/whitepaper.md:346` counts full periods only, starting with the first full period after the lock, and makes every claim for a period the same amount. `consensusClaim` looks up `String(earnEpoch)` at `crypto/reserve_vault.js:1556` and passes that same `earnEpoch` to `epochOfPeriod` at `crypto/reserve_vault.js:1554`. `epochOfPeriod` divides by the periods in an epoch at `crypto/vault_accrual.js:118`. `applyEpochOpen` stores `epochStartRoots[String(idx)]` at `crypto/reserve_vault.js:2507` and `crypto/reserve_vault.js:2509`. There `idx` is the epoch index, also recorded as `epochIndex` at `crypto/reserve_vault.js:2528`. A later period is paid from that store only when the period index numerically equals an opened epoch index and the stored value is 64 hex, and the proof reward equals the period constant at `crypto/reserve_vault.js:1560`. A missing or non-hex key returns null. `snapshotPeriodRoot` (`crypto/reserve_vault.js:2615`) stores under the period index at `crypto/reserve_vault.js:2629`, and `applyReserveBlock` calls it at `crypto/reserve_vault.js:5024`, so a snapshotted period also holds a 64-hex root under its own index. That is one payment for each lookup that hits a 64-hex root, not a refusal of every later period, and not sixteen payments of one epoch. The portal path can pay more than the paper's full periods.

7. A second stream can sit beside the first. `schedulePermittedNanos` adds `epochInterestBig` of portal stake at the live `epochBps` on top of `accruedReward`. `supplyIdentity` treats minted reward as bounded by that ceiling. The leaf claim mints the period constant through a different check. Nothing here forces those two sums to be one obligation. A lock that is paid both ways is paid twice. The paper's bound at `site/whitepaper/whitepaper.md:245` is one stream: full periods held, at that epoch's rate.

8. Rounding and width. `vaultAccrualNanos` is an integer floor and refuses a result above `2^53 - 1`. `reserveRewardNanos` and the wallet `reserveInterestNanos` return a Number from a product that the R145 plan says must be refused above that bound. `partialInterest` uses millisecond `remainMs`, so two nodes that disagree on header time disagree on the owed rho. `accruedNanos` in the wallet and in `reserve_oracle.js` is the same time fraction, used for display and, on the portal path, for pay.

9. Specs describe a rate the code does not keep. Law and the methodology say there is no per-epoch step and that a vote does not set `epochBps`. The ballot is a step of a tenth at every passed roll. Emissions describes a frozen rate and does not mention `rr`, so a reader of emissions alone would not know the ballot exists.

10. The contract roll writes the rate before the ballot. `_applyEpochRate` (`contracts/Reserve.sol:540`) sets `epochBps` at `contracts/Reserve.sol:547` and `annualBps` at `contracts/Reserve.sol:548`. `_syncEpoch` calls it at `contracts/Reserve.sol:571` on the first open, with `_bundledEpochBps` (`contracts/Reserve.sol:531`), and at `contracts/Reserve.sol:596` on a later roll, with the running rate. `contracts/Reserve.sol:588` copies the carried rate into `epochBps` when the opening epoch has no stored rate. The fourteen literals in `_bundledEpochBps` sum to 39400 tenths, and the two divisions in that function reduce the sum to 281. Who: the node driver, through `syncEpoch`, which is `onlyShear`. By how much: 281 on the first open, or the rate already stored on a later roll, and then the ballot may step it. When: at the roll, before `_activateBallot`.

11. The wallet copy has its own writer. `observeRate` (`wallet/lib/shear_reserve.dart:2030`) accepts a caller `annualBps` from 0 through 10000 at `wallet/lib/shear_reserve.dart:2031` and stores it as `oracleBps`. `_freezeEpochBps` (`wallet/lib/shear_reserve.dart:1777`) returns that observation while it is younger than 14 days (`kStaleObserveMs` at `wallet/lib/shear_reserve.dart:39`), and otherwise returns the previous `epochBps`. `_beginEpoch` (`wallet/lib/shear_reserve.dart:1787`) writes the freeze into `epochBps`. `deposit` reaches `_beginEpoch` at `wallet/lib/shear_reserve.dart:2071` when a portal first reaches one π and the bonus is already enacted. Who: the caller of `observeRate`. In this tree the production wallet screens do not call it. The method is public, and the wallet tests do. By how much: any integer from 0 through 10000. When: at that join. `applyRemotePortal` (`wallet/lib/shear_reserve.dart:1901`) also writes `epochBps` from the portal JSON at `wallet/lib/shear_reserve.dart:1963` when that field is a non-negative integer, with no ceiling of 10000, and at `wallet/lib/shear_reserve.dart:2008` from the freeze when the wallet is learning the epoch and the JSON has no rate. A portal read can therefore set the wallet rate to whatever the response names. The node `observeRate` (`crypto/reserve_oracle.js:521`) returns `rate_bundled` at `crypto/reserve_oracle.js:525` and does not write `epochBps`. The contract `observeRate` (`contracts/Reserve.sol:305`) reverts at `contracts/Reserve.sol:308` and does not write it.

What the gaps allow, in one sentence: a quorum of lock votes can change the staking rate by about a tenth at each roll, inside 100..2000, the contract roll writes the bundle or the carried rate before that step, a caller of the wallet `observeRate` can set that wallet's `epochBps` to any integer from 0 through 10000 at the next enacted join, the portal accounting can mint a time fraction plus a full epoch beside a leaf period claim, and an activation height that is still null would hand the next consensus rate to coinbase reports.

## C. Design for R78

Remove the `rr` ballot so no vote can write `epochBps`. The hash-bonus ballot stays. `site/whitepaper/whitepaper.md:354` still has that one vote.

Owner-ruled shape (C-566), recorded as D4:

- `PARAMS` becomes the set containing only `hb`. `voteParam` then returns null for `rr`, `proposalId` returns null, and `applyLeafVote` already refuses a null parameter with `bad_amount`. Outside tests, the only call is inside `applyReserveBlock` at `crypto/reserve_vault.js:4807`. `crypto/mempool.js` does not call it. Tests call it, and those tests change with the refusal. `tallyBallot` does not see an `rr` proposal once `proposalId` returns null for that name.
- `maybeTallyBallots` tallies `hb` only. `activateBallot` drops the `rr` read and the writes to `epochBps`, `pendingRates`, `freezes`, and `rateTable`. It still applies `stepHashBonus` and still deletes the `hb` slots.
- `stepRate`, `RATE_FLOOR_BPS`, `RATE_CEIL_BPS`, and `VOTE_STEP_DEN` have no caller once that branch is gone. Delete them with the branch. Do not keep the 100..2000 clamp as a hidden vote limit. If a bound remains, it is the R136 bound in section D, under another name.
- Contract: `castVote` and `tallyBallot` revert when paramId is not 0. `_activateBallot` activates paramId 0 only. `_proposalId` no longer has an `rr` name. `_clampStep` goes if nothing else calls it. `executeReserveTx` no longer maps `rr` to paramId 1. A vote that is not `hb` never reaches the contract.
- Wallet: `voteProposalId` accepts `hb` only. The posted `voteParam` stays `hb`.
- `hb` proposal bytes do not change, because the name and the domain string stay. JS, Dart, and Solidity keep one vector for that id.

What stays, because R79 still has one ballot to match: the paramId argument on `castVote` and `tallyBallot`, the census, the height window, quorum, the two-thirds test, seq cap 8, finality of 100 blocks, and `VOTE_BALLOT`'s machinery for `hb`. R79's note says it should meet one ballot, not two, and that keeping the paramId argument avoids changing the call shape twice. That still fits. R79 is not done in this change. See section F for order.

State at genesis: the chain is paused, so there is no old vote store to migrate. `emptyVault` starts at `GENESIS_BPS` and has no `rr` slots. A replay that somehow carried `rr` counts does not read them. No compatibility branch, no cleanup pass on load.

Parity: the JS refusal and the contract revert are the same rule, paramId not 0 and parameter not `hb`. A block that contains `rr` is invalid on both. A block that contains only `hb` tallies and steps the bonus on both, and leaves `epochBps` unchanged on both. Reserve bytecode and the fingerprint change together, in the later job, under the owner's GO. This plan does not edit them.

R78 alone does not install the ruled rate. It only stops the vote. The rate would then stay at whatever the open path already holds, which today is 281 until a commit path runs. R136 is the signed commit that replaces that write. D5 is owner-ruled (C-566): R78, R136, R144, R145, and R146 are one later job. Shipping R78 without R136 leaves the vote gone and the epoch rate still unset by the oracle.

## D. Design for R136

C-566 rules this section. It is not an open recommendation. The fixed-281 function is not the ruled rate. Building it still needs the owner's GO. This plan does not implement it.

`site/whitepaper/whitepaper.md:346` is the accrual sentence this design follows: a lock accrues at the epoch's rate for every full period held, starting with the first full period after the lock, and a partial period adds nothing. `site/whitepaper/whitepaper.md:350` is the rate sentence. The later wording change for that sentence is listed below and is not edited here.

### The epoch boundary

Use the R144 height index, not `derivedCommitIndex`. For height `h >= 1`,

`epochIndex = floor((h - 1) / (epochDays * 960))`

Epoch `e` begins at height `1 + e * epochBlocks`. C-566 sets the widths. Mainnet stays 400 days: `512 * 750 = 384000`, and `400 * 960 = 384000`. Testnet moves from 4 days to 8 days: `8 * 960 = 7680`, and `512 * 15 = 7680`. A mainnet period of 750 blocks is 18.75 hours at the paper's 90-second block. The consensus width is the block count.

The first height of epoch `e` is the boundary block. For `e = 0` that height is 1. For `e >= 1` it is `1 + e * epochBlocks`. That block is the window "just before" the epoch: it is the first block whose Reserve rule runs at `R(e)`. Blocks of epoch `e` run from that height through the last height before epoch `e + 1`.

This index is not implemented at this tip. `vaultEpochBlocks` still returns 3840 and 384000, and `VAULT_PERIODS_PER_EPOCH` (`crypto/vault_accrual.js:43`) is still 16. The later job installs the height clock with these widths, or consumes it if R144 lands in the same change. Section D does not treat `derivedCommitIndex` as the boundary.

### The rate each node accepts

Owner-ruled (C-566), D1 and D2. An automated Sentinel oracle, off chain, observes the median central-bank base rate of the advanced-economy set. It signs one integer bps. It commits that integer once each epoch, in the boundary block. No human and no manual path enters the number. No node fetches anything: no page, no disk file, no admin field, no miner observation, and no phone-home.

What a node does, on its own, from the canonical block:

- The commit carries one integer `bps` and a signature.
- The signer public key is a field of the consensus fingerprint. The later job names the field text. This plan does not choose the key bytes, and it does not edit the pin.
- A commit with no signature, or a signature under any other key, is refused.
- A commit whose epoch is not `e`, or whose block is not the boundary height of `e`, is out of window and is refused.
- A commit with `bps` outside `0` through `10000` is refused. `commitRate` (`contracts/Reserve.sol:342`) already reverts above `100_000 / 10` at `contracts/Reserve.sol:343`.
- If the boundary block contains one accepted commit, `R(e)` is that integer, and it is fixed for every later block of epoch `e`.
- If the boundary block contains no accepted commit, `R(e)` is the previous epoch's rate. Epoch 0 with no commit carries `GENESIS_BPS`, which is 281 (`crypto/reserve_oracle.js:19`). That carry is the genesis value. It is not a rule that every epoch stays at 281.

The median is computed off chain by the oracle. Nodes do not recompute it, and they do not round a feed. The signed integer is the consensus input. Two nodes with the same canonical chain accept the same `R(e)`.

Fixed for the epoch: the boundary block writes `R(e)` into `epochBps`, `epochRateOf[e]`, `epochRateKnown[e]`, and `rateTable[e]` when that key is empty. No later block of epoch `e` writes those fields. `activateBallot` does not write them. `commitRate` accepts the signed `bps` only for that epoch at that height, and reverts otherwise. The contract checks the signature against the same pin key. It does not trust an unsigned driver-supplied bps.

`pendingRates` is not a place a vote or a miner report can park a different number. A gap with no commit carries `R` of the previous epoch.

### Whitepaper wording, listed and not edited

`site/whitepaper/**` is not edited. A later wording pass, not this job, changes these sentences so they describe the ruled oracle:

- `site/whitepaper/whitepaper.md:350` says the rate is set by the protocol inside every node, and that no operator, developer, or vote can enter, set, or change it. The replacement describes the automated signed oracle: nodes verify one signed integer, they do not fetch, and an operator, a developer, or a vote still cannot enter the number.
- `site/whitepaper/whitepaper.md:340` says epochs are 4 days on testnet and that each epoch has 16 periods. The replacement says 8 days on testnet and 512 periods. Mainnet stays 400 days.
- `site/whitepaper/whitepaper.md:356` says votes are open until day 3 on testnet or day 301 on mainnet. The cutoff rule stays the last day on testnet and the last 99 days on mainnet (`site/whitepaper/whitepaper.md:346`). On an 8-day testnet epoch that last day is still 960 blocks, so the close day becomes day 7. Mainnet stays day 301, because the mainnet epoch stays 400 days and the cutoff stays 99 days. The day-3 sentence is the wording that follows.

### What leaves the rate path

- The `rr` step, per section C. D4 is owner-ruled.
- The median-3b report branch in `applyReserveBlock`, `verifyBlockBody`, and `epochBpsFromReports`. Miner reports are not the Sentinel signature. Leaving them behind an activation height would let a coinbase report move the rate. `ORACLE_ACTIVATION_HEIGHT` (`crypto/reserve_oracle.js:32`) is null today. The branch is still removed.
- `BUNDLED_POLICY_TENTHS` as a live input. The fourteen-bank tenths are not read at the boundary. They may remain as a comment on why the genesis carry is 281.
- A caller-supplied wallet rate. `observeRate` in `shear_reserve.dart` no longer stores a caller `annualBps`. `applyRemotePortal` may show the `R(e)` the node already published. It does not accept a second number.

The fingerprint stops advertising `basket-mean-14` and median-3b as the live rule. Section F names the fields. The signer key replaces that oracle advertisement.

### Reorg at the boundary

`R(e)` is the accepted signed integer in the canonical boundary block, or the carried previous rate when that block has none. A reorg that removes that block removes the commit. The rate is not fixed until the boundary height is canonical. A reorg that keeps the height and changes only the header timestamp does not change `e` or the window, because the timestamp is not an input. That is the opposite of today's `derivedCommitIndex`. A node that replays the new canonical chain checks the same signature and gets the same `R(e)`. A commit from a losing fork is not an input.

### Locked return per full period

Owner-ruled (C-566), D3. One stream. Pay for each full period held after the lock. Partial periods pay 0.

`512` periods tile one epoch.

- Mainnet: `P = 750`, `W = 384000`.
- Testnet: `P = 15`, `W = 7680`.

`vaultPeriodBlocks` today returns 240 and 24000, which is `W / 16`. The later job returns `W / 512`.

A lock held for a whole period that lies strictly after the lock height accrues one period. The first period that starts at or after the next period boundary after the lock is the first one that counts. A lock in the middle of a period does not accrue that period. A hold that ends before the period ends accrues nothing for it. The cutoff stays the paper's last day on testnet and last 99 days on mainnet, counted as blocks of 960: the last 960 blocks on testnet and the last `99 * 960` blocks on mainnet. A lock whose height is inside that tail starts at the next epoch's first period. That is the height form of the rule `earnsStakeReward` currently expresses in milliseconds. `STAKE_CUTOFF_DAYS_MAINNET` is 99 (`crypto/pot_sched.js:30`). The code's testnet cutoff is the last quarter, `STAKE_CUTOFF_QUARTER_DEN` at `crypto/pot_sched.js:32`, applied by `joinCutoffMs` (`crypto/pot_sched.js:38`). On a 4-day epoch that quarter is one day. The ruling keeps the paper's last day, so the later job does not take a quarter of the 8-day epoch.

Integer rule, from the R145 plan, applied to this product. `W = 512 * P`, so the period width cancels in the quotient:

- Amounts are rho. `A` is the lock amount. `R` is `R(e)` for the epoch that contains the period.
- `whole = floor(A * R / 10000)`
- `mint = floor(A * R / (512 * 10000))`
- `gap = whole - 512 * mint`
- `gap = floor((A * R mod (512 * 10000)) / 10000)`, and `0 <= gap <= 511`
- `512 * mint + gap = whole`
- `gap` is not a coin and is not paid later
- For one period, `product = A * R * P`, `denom = W * 10000`, `mint = product / denom` toward zero, `rem = product % denom`, and `mint * denom + rem = product` with `0 <= rem < denom`
- The minted quotient is refused above `2^53 - 1`. The product is a bigint. `vaultAccrualNanos` (`crypto/vault_accrual.js:62`) already multiplies in bigint and refuses the quotient at `crypto/vault_accrual.js:80`. It does not refuse the product. A mainnet product at the genesis constant exceeds `2^53 - 1` and the quotient does not. The later job keeps that split.

Worked check at 281 bps for one π leaf (`PI_SHE_NANOS` at `crypto/asert.js:723`). This constant is the carry before any commit. It is not the ruled formula.

- `floor(314159265358 * 281 / 10000) = 8827875356`
- `floor(314159265358 * 281 / (512 * 10000)) = 17241944`
- `512 * 17241944 + 28 = 8827875356`
- Testnet, `P = 15`, `W = 7680`: remainder `4283970`. `17241944 * (7680 * 10000) + 4283970 = 314159265358 * 281 * 15`
- Mainnet, `P = 750`, `W = 384000`: remainder `214198500`. The same mint. `17241944 * (384000 * 10000) + 214198500 = 314159265358 * 281 * 750`

The earlier 16-period measurement, mint `551742209` and gap `12` on `W = 3840`, is not this result. `fullEpochByPeriods` (`crypto/vault_accrual.js:227`) still sums 16 periods at this tip. The later job sums 512.

Partial periods pay 0. The arrival stub in `arrivalStubOf` and `arrivalStubNanos` pays a partial first period today. Under this ruling it pays 0. `partialInterest` is not a mint. Display code may show 0 for a partial period. It may not show a millisecond fraction as claimable.

One payment path. The amount of a stake claim for one period of one π lock is `mint` above, with `A = PI_SHE_NANOS`. Every such claim in one epoch is the same amount, which is the paper's reason an amount does not identify the lock. The later job keeps that constant in `consensusClaim`, and looks up the epoch root of `epochOfPeriod(periodIndex)` rather than using the period index as the root key. `epochOfPeriod` (`crypto/vault_accrual.js:115`) today divides by 16 at `crypto/vault_accrual.js:118`. The later job divides by 512. `trancheDue`, `stakeRewardsDue`, and `epochInterestBig` do not add a second interest on the same lock.

`rateForEpoch` returns `R(e)` for the epoch that contains the period. It does not fall through to a vote-written `epochBps`.

## E. Supply

R69 stays TO DO. This plan does not implement the audit. It keeps the audit possible.

Public check, replayable from the chain and the pin key. The auditor checks the signature. The auditor does not fetch a bank page. The off-chain median is not a second input.

- For each epoch `e`, `R(e)` is the accepted signed integer, or the carried previous rate when the boundary block has none. It is not the constant 281, except as the carry before the first accepted commit.
- For each paid claim, `paid = floor(PI_SHE_NANOS * R(e) / (512 * 10000))` for the epoch of that period, or the claim is invalid.
- A partial period adds no claim.
- `lockedReturnMinted` equals the sum of those paid claims.
- `lockedReturnAccrued` equals the sum, over locks, of `fullPeriodsHeld * paid`, including claims not yet made. Accrued is an obligation. It is not circulating until the claim is mined. That matches `site/whitepaper/whitepaper.md:233`.
- `sum of claims for one lock in one epoch <= 512 * paid`.
- `512 * paid + gap = floor(PI_SHE_NANOS * R(e) / 10000)`, with `gap >= 0`, and `gap` is not minted.
- The 281 worked check is `512 * 17241944 + 28 = 8827875356`. The 16-period equality `16 * 551742209 + 12 = 8827875356` used another width. It is not the 512-period result.

Conservation of one period, for every mint:

`paid * (W * 10000) + rem = PI_SHE_NANOS * R(e) * P`

with `rem = (PI_SHE_NANOS * R(e) * P) % (W * 10000)`. Toward-zero division does not create a rho that is not in the product, and it does not destroy principal. Principal is returned by withdraw, not by this quotient. The remainder was never issued. Existing coins are unchanged.

Bound on the Reserve's obligation. For one lock of amount `A` in one epoch, the obligation is at most `floor(A * R(e) / 10000)`. With `0 <= R(e) <= 10000`, that is at most `A`. Over `E` epochs the obligation is at most `E * A`, which a full node can sum from the accepted rate table and the lock set. At the worked 281, one π leaf owes at most `8827875356` rho per epoch, and the 512 claims together owe 28 rho less than that. `schedulePermittedNanos` as it stands adds a full-epoch floor on portal stake at the live rate and is not this bound. The later job stops using it as the ceiling for a second stream.

The node difference at `node/src/supply.js:1038` is a different identity: pot, hash, extra mint, burned, vault principal, and accrued. R69's paper identity is pot plus hash bonus plus locked return minted, minus burned, with locked principal still inside circulating (`site/whitepaper/whitepaper.md:230`). This plan does not replace that function. The period equality above is the check a later R69 job can publish from the signed integer and the block widths. Anyone with the chain and the pin key can recompute `paid`. No path in this design mints because a remainder was rounded up, because a vote stepped the rate, or because two clocks disagreed on `remainMs`.

## F. Consensus pin and band-2 order

R78 and R136 are consensus. They change which blocks are valid: an `rr` vote becomes invalid, the rate at an epoch boundary becomes the signed integer or the carry, and a claim amount that is not the 512-period constant becomes invalid. They ride the single R14 pin, in the same bump as R144, R145, and R146. The pin is the consensus fingerprint string from `consensusFingerprint` (`crypto/asert.js:469`), hashed by `fingerprintHelloHash` (`node/src/p2p.js:1460`). The sha256 update is inside that function at line 1465. `mainnetFingerprint` (`crypto/asert.js:656`) appends `:GENESIS=` and `GENESIS_MAINNET` (`crypto/asert.js:362`), the genesis constant of the retired v12 mainnet book (mainnet is now `shear-mainnet-q1`).

Fields this change moves, named as they are at this tip:

- `VOTE_BALLOT=leaf-v2` at `crypto/asert.js:634`. A node that still accepts `rr` must not share this string.
- `ORACLE=basket-mean-14` at `crypto/asert.js:521`, from `ORACLE_LAW` at `crypto/asert.js:331`. The live rule becomes the signed Sentinel commit.
- `RESERVE_ORACLE=median3b:...:activation=fixed` at `crypto/asert.js:565`. `activation=fixed` is what `oracleActivationPin` (`crypto/reserve_oracle.js:192`) returns while the height is null. The replacement names the signer key and drops the miner median.
- `RESERVE_RATE=epoch-fixed:...:genesis=281:...` at `crypto/asert.js:566`. Genesis 281 remains the carry before the first commit. The field must not say that every epoch is fixed at 281.
- `EPOCH_DAYS=` at `crypto/asert.js:564`. Testnet moves from 4 to 8. Mainnet stays 400.
- `VAULT_PERIODS=` at `crypto/asert.js:631`, which is `VAULT_PERIODS_PER_EPOCH` and is 16 today. It becomes 512.
- `VAULT_ACCRUAL=epoch-total-bps` at `crypto/asert.js:626`, from `VAULT_ACCRUAL_LAW` at `crypto/asert.js:267`, because the paid amount is the period constant under 512 periods.

Fields this change does not retune on its own: the hash-bonus floor and step, the pot schedule, `HEADER_AHEAD_MS`, and `MTP_FUTURE_MS`. R146 rides the same bump and owns the bonus floor, as the R144 plan already specifies. This plan does not redesign the bonus. `RESERVE_RATE`'s `floor=0` is the rate floor and is not the hash-bonus floor. The exact new field text, including the signer key, is part of the later job's pin diff, and it needs the owner's GO. This document is not that GO.

Genesis effect. The fingerprint is sealed with the book's genesis. Shipping the new string on a chain that already published the current one is a new book, not a silent patch. The place for it is the genesis of the public-testnet book. No hard fork is implied after a genesis that has sealed a fingerprint. The chain is paused, so the new book starts empty: there are no `rr` slots, epoch 0 carries 281 until a valid commit, and the first boundary that contains a valid commit writes that integer.

Hello: a peer whose hash is not `fingerprintHelloHash` of the new string is a different book. `node/src/p2p.js` only hashes the string. The later job changes the string in `consensusFingerprint`. It does not need a second hash function. Pin tests that freeze the old hash move in that same job.

### What C-566 changes in the R144 plan

The R144 plan at `d33daad3` is not edited. It is wrong for this slot until a later job edits it. Read against that text, the changes are:

- Epoch width. That plan keeps `epochDays` at 4 on testnet and 400 on mainnet, so the widths are 3840 and 384000. C-566 keeps mainnet at 384000 and moves testnet to 7680. The clock formula `floor((height - 1) / epochBlocks)` stays. The testnet input does not.
- Period count. That plan divides each epoch into 16 periods, 240 blocks on testnet and 24000 on mainnet, and `epochOfPeriod` divides by 16. C-566 uses 512 periods, 15 blocks on testnet and 750 on mainnet, and the division is by 512.
- Wallet period display. The code this plan reads still has `kVaultPeriodsPerEpoch` at 16 (`wallet/lib/shear_reserve.dart:344`). `vaultClaimWindowOpen` (`wallet/lib/shear_reserve.dart:349`) divides the height path by that constant at `wallet/lib/shear_reserve.dart:354`. The R144 plan tells that display to follow the height clock and still describes 16. C-566 says the display moves with the 512-period clock. The wallet file is not edited here.
- Band-2 slot. That plan's own order puts R144, R145, and R146 first after combined-1120, then R163, then R154. C-566 puts the one shared bump, which now includes R78 and R136, after the two PA P0 items and before R25 and R79. C-566 does not name those two PA P0 items. This plan does not invent row ids for them. C-566 does not move R163, R154, R156, or R99. R156 still waits on R153. R99 stays off this pin.

Band 2 order under the ruling. Live status of these rows stays TO DO. One later job and one fingerprint bump cover R78, R136, R144, R145, and R146. The slot is after the two PA P0 items and before R25 and R79. R25's epoch-rate row then publishes the accepted `R(e)` and refuses a row that differs. It is not an input. R25's roll-before-tally discard stays about the hash-bonus ballot. R79 then matches that one ballot. R14 still needs its own GO. Combining rows onto one card does not grant that GO.

## G. Feasibility and the later job

Feasible as one later job. It waits until combined-1120 has landed, until the two PA P0 items are done, and until the owner's GO on the R14 card. Not this job.

Effort, once that GO exists and the do-not-edit files are free if a cite shows they must change: about three weeks for one implementer who already knows this tree. The shared job writes the height boundary, the integer product, the signed commit, the 512-period claim, the `rr` refusal, the contract parity, and the fingerprint test once. The old two-week figure assumed a constant 281 and no signature. That figure is not the estimate for the ruled design. The estimate does not include waiting on the owner, a heavy soak, or a study of central-bank pages. Nodes do not fetch those pages.

Files the later job edits, and this job does not:

- `crypto/leaf_vote.js`, `crypto/reserve_vault.js`, `crypto/reserve_oracle.js`, `crypto/reserve_evm.js`, `crypto/vault_accrual.js`, `crypto/asert.js`, `crypto/pot_sched.js` only if the testnet day count is read from there.
- `contracts/Reserve.sol` and the generated Reserve JSON that the recompile test pins.
- `node/src/chain.js` (`verifyBlockBody`'s commit check).
- `wallet/lib/shear_vault_reward.dart` and `wallet/lib/shear_reserve.dart` (proposal helper, period count, and the pay figure).
- `reserve/methodology.md`, `specs/law.md`, `specs/emissions.md`, `specs/consensus.md`, `specs/reserve.md`, `specs/reserve-note.md`, so they stop describing a vote-set rate and a miner median.
- Tests that construct an `rr` vote or expect 281 to become 309. Those tests are changed to the new refusal, not loosened.

Do-not-edit until combined-1120 has landed, named because the rate is read there, not because this plan edits them:

- `node/src/rpc.js` and `node/src/store.js` read `epochBps`. They keep reading the accepted rate. No formula change is required there for the display of a stored integer.
- `node/src/p2p.js` hashes the fingerprint string. The string change is in `crypto/asert.js`.
- `wallet/lib/main.dart` calls `reserveInterestNanos`. Keeping that function's arguments, and changing the body in `shear_reserve.dart`, avoids an edit of `main.dart`.
- `site/whitepaper/**` is not edited. The wording list in section D is the later pass.

Ordered steps for that later job:

1. Write the red vectors below and watch them fail on the current tip for the reasons in section B. Do not loosen them.
2. Remove `rr` as section C describes. Confirm an `hb` vote still tallies and still steps the bonus, and that `epochBps` does not move.
3. Install the boundary on the R144 index with testnet width 7680 and mainnet width 384000. Accept one signed bps in that block. Refuse an unsigned or out-of-window commit. Carry the previous rate when the block has none.
4. Pay only the 512-period constant. Point `consensusClaim` at the epoch root of the period. Stop the portal path from minting a second interest. Drop the arrival stub's partial pay.
5. Put the new fields, including the signer key, into `consensusFingerprint`. Confirm the hello hash moves.
6. Run the light-host vectors. Fix the cause of any red that is still red. Re-run the 512-period equality on the π leaf.

### Red-first tests, light hosts

New tests belong to the later job. This job writes none.

Shared vectors, evaluated by node, by the wallet's Dart, and by the contract:

- `voteParam('rr')` is null. `proposalId` of `rr` is null. `applyLeafVote` of an `rr` vote returns `bad_amount`. `castVote` and `tallyBallot` with any paramId but 0 revert. The same vectors for `hb` and paramId 0 still return an id and still record a vote.
- A state that already holds a tallied `rr` step of +1, rolled across an epoch, leaves `epochBps` unchanged. Today the call of `stepRate(281, 1, 100, 2000)` is 309, so this vector is red on this tip.
- The `hb` proposal id is the same bytes in JS, Dart, and Solidity before and after.
- At heights 1, 7680, 7681, and 7682, the testnet epoch index is 0, 0, 1, and 1. At heights 1, 384000, and 384001 the mainnet index is 0, 0, and 1. `512 * 750 = 384000` and `512 * 15 = 7680`.
- A signed in-window commit sets `R(e)` to that integer on every copy. An unsigned commit is refused. A commit outside the boundary block is refused. A boundary with no commit carries the previous rate. Epoch 0 with no commit carries 281.
- A block that is not the boundary does not change `epochBps` or `rateTable`.
- A reorg fixture that replaces timestamps and keeps heights does not change `e` or `R(e)`. A reorg that replaces the boundary block recomputes from the new canonical commit, or from the carry.
- One π leaf at 281 bps, as the carry check: mint `17241944`, testnet remainder `4283970`, mainnet remainder `214198500`, and `512 * 17241944 + 28 = 8827875356`. The gap 28 is not minted. A one-block hold mints 0. The old 16-period mint `551742209` is not this vector.
- A minted quotient above `2^53 - 1` is refused by node, Dart, and the contract. A bigint product above that bound is not refused when the quotient fits.
- A coinbase miner report does not change `R(e)`. A wallet caller cannot store a second `annualBps`.
- The fingerprint string names the signer key and 512 periods, it no longer accepts an `rr` ballot or a median-3b rate input, and it differs from the parent book's string.

Host needs. One light host, the light lock, one run, then release. Node and Dart on that host, plus a contract call that does not need a multi-hour chain. No multi-host run. No heavy slot for the default job.

Heavy measurement. Not justified for the default job. The red vectors call the refusal, the signature check, the period floor, and the carry directly. A full epoch roll that builds real leaf proofs and waits out a 7680-block epoch is a different card. It needs the owner's card before anyone takes a heavy slot. It is not required to know whether an unsigned commit is refused.

## H. Owner decisions

D1 through D5 are owner-ruled (C-566). The options below are the choices the card settled. They are not open recommendations. Building, pinning, pushing, and merging are not ruled. D6 says so. Agent text is not approval. The 12 Nov note's D1 to D7 are not repeated as if they had been signed.

### D1. The rate formula and its inputs

Owner-ruled (C-566). The automated Sentinel oracle signs one integer bps, the median central-bank base rate of the advanced-economy set, and commits it in the boundary block. Nodes verify the signature against the pin key. They do not fetch. They do not recompute the median.

The earlier options, kept so the ruling is readable against them:

1. `R(e) = 281` for every epoch. This was the previous recommendation. C-566 replaces it.
2. A published table of integers, one per epoch, fixed in the source. Not the ruling.
3. Stay at 281 until an activation height, then take miner reports. Not the ruling.

The ruled inputs are the canonical boundary block, the signed integer, and the previous rate when no commit arrives. Epoch 0 with no commit carries the genesis constant 281.

### D2. Whether any outside input is allowed

Owner-ruled (C-566). One outside input is allowed, and only in this form: the oracle's signed integer, committed on chain, verified under the key in the pin. No node fetches it. An unsigned commit, an out-of-window commit, a vote, a miner report, a disk file, an admin field, and a developer edit after genesis are refused.

The earlier options, kept so the ruling is readable against them:

1. No outside input at all, including no Sentinel. Not the ruling.
2. Miner median-3b reports after an activation height. Not the ruling.
3. A Sentinel commit of an external median, without the signature, window, carry, and no-fetch rules. The ruling is this option plus those rules.

`site/whitepaper/whitepaper.md:350` still says no operator, developer, or vote can enter the rate. That sentence is a wording change, listed in section D, and this plan does not edit it. The fourteen-bank tenths are not an input.

### D3. The accrual period

Owner-ruled (C-566). Pay per full period held after the lock. One stream. Partial periods pay 0. The join cutoff stays the paper's last day on testnet and last 99 days on mainnet. 512 periods per epoch: mainnet period 750 blocks, testnet epoch 8 days so each period is 15 blocks.

The earlier options, kept so the ruling is readable against them:

1. Sixteen periods, one stream, partials pay 0. The one-stream and partial-pay parts are the ruling. The count 16 is not.
2. Keep the portal millisecond fraction and the full-epoch floor. Not the ruling.
3. Pay both streams. Not the ruling.

The 512-period check is `512 * 17241944 + 28 = 8827875356` at the genesis constant. The gap of 12 rho was the 16-period measurement. It is not this result.

### D4. How much of the ballot machinery to keep

Owner-ruled (C-566). Delete the `rr` rate vote only. Keep paramId, the `hb` ballot, quorum, the window, and the seq cap. `castVote` and `tallyBallot` reject every paramId but 0.

The earlier options, kept so the ruling is readable against them:

1. Delete `rr` only, and reject every paramId but 0. This is the ruling.
2. Remove the paramId argument now. Not the ruling.
3. Accept an `rr` vote and ignore it. Not the ruling.

### D5. One change, and whether it includes R144 to R146

Owner-ruled (C-566). One later job and one fingerprint bump for R78, R136, R144, R145, and R146. The slot is after the two PA P0 items and before R25 and R79. C-566 does not name the two PA P0 items. This plan does not invent their row ids.

The earlier options, kept so the ruling is readable against them:

1. One bump for those five rows, then R25, then R79. This is the ruling, with the slot moved to after the two PA P0 items. The previous text put the bump immediately after combined-1120. That timing is not the ruling.
2. R78 and R136 as their own bump after R144 to R146. Not the ruling.
3. R78 first, as its own bump, and R136 later. Not the ruling.

### D6. Nothing further is pre-approved

C-566 rules the plan text only. Building, pinning, pushing, and merging each still need the owner's GO on its own card. The rows stay TO DO. This revision does not ask for that GO and does not record it.

## Review note

Chosen lanes, applied by this plan to the document only, read-only: VS, Supply, ME, CA, PROT, AC. Each verdict is PASS with 0 open findings. No lane outside the collated set was added.

Skipped, with the reason each skip still holds after the C-566 text was read:

- PA: the signed commit is one public integer, in the same class as the published epoch rate. It does not change note shape, vote linkability, or the claim amount as an identifier. No node fetches. The signer key is a public pin field.
- WH: no wallet key handling. The later job may refuse the string `rr` in a proposal helper. It does not move keys, sessions, or Spendable.
- PSA: no pool share. The hash-bonus ballot is left in place and is not retuned.
- HOST: no host, service, or deploy change. The later job's tests are one light host. The heavy roll is an owner card, not a host change in this plan.
- WEB: no site change. The whitepaper sentences are listed in section D and are not edited.
- FUX: no user-facing flow is specified beyond the rate and the claim amount. There is no screen to walk in a plan.

VS. The `rr` path is named from cast through tally to the roll, in JS and in the contract, with the lines in section A. D4 deletes that rate vote only and keeps paramId, the `hb` ballot, quorum, the window, and the seq cap. `castVote` and `tallyBallot` reject every other paramId. The contract and the JS copy accept the same signed `R(e)` and refuse the other. PASS, 0 open.

Supply. The 512-period equality is `512 * mint + gap = floor(A * R / 10000)`, with `gap` unminted and `0 <= gap <= 511`. At the genesis constant the worked check is `512 * 17241944 + 28 = 8827875356`. The 16-period gap of 12 is not that result. One stream is owner-ruled. The auditor checks the signature and does not fetch. PASS, 0 open.

ME. Miner pay is the pot and the hash bonus. This plan does not step the bonus and does not change the pot. R146 rides the same bump and owns the bonus floor. A rate vote is not a miner veto. Miner reports are not the signed oracle, and they are removed. PASS, 0 open.

CA. Cites in the revised sections were checked against this tip, including the period constant, the wallet period count, the fingerprint fields, and the `commitRate` ceiling. The R144 clock is a plan input with the C-566 widths, not code at this tip. The R144 plan file is not edited. `consensusClaim` looks up the period index at `crypto/reserve_vault.js:1556`. `applyEpochOpen` stores the epoch index at `crypto/reserve_vault.js:2507`. Those indexes meet when the numbers are equal. The claim returns when the looked-up value is 64 hex and the reward equals the period constant. `snapshotPeriodRoot` writes the period index at `crypto/reserve_vault.js:2629`. A missing key returns null. That is not a refusal of every later period. PASS, 0 open.

PROT. A peer cannot introduce a rate by a vote, an unsigned commit, an out-of-window commit, or a miner report. The only new consensus input is one signature under the pin key, in the boundary block. A timestamp reorg does not move the window once the height clock is the input. No node fetches. PASS, 0 open.

AC. On this tip the consensus rate can still move by the quorum vote, the dormant report branch, a driver-supplied `commitRate`, and the contract roll write in `_applyEpochRate`. The ruled design closes those. The remaining write of `R(e)` is the signed in-window commit, or the carry when it is absent. The wallet `observeRate` moves only the wallet copy today, and the later job stops that caller path. No manual message is added for an operator to set the rate. PASS, 0 open.
