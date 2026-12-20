# R163 D8 research: a committed list that cannot be met

Research only. This file supports decision D8 in `r163-canonical-share-templates-plan.md`. It changes no consensus rule, no pin, no code and no test. Every recommendation here is a recommendation for the owner. None is an approval.

The question. The parent block names the child's transactions by digest (`nextTxids`). What is a valid child when that list cannot be met: because the sealer never serves a named body, or because a named body no longer admits?

The options, as D8 lists them:

- 1. No fallback. Only the full list is valid.
- 2. One fallback: the empty body, valid once the child's stamp is `FALLBACK_AFTER_MS` past the parent's.
- 3. Any prefix of the list is valid at any time.
- 2a. Option 2 plus a tighter future-stamp rule for fallback headers, in consensus.
- 2b. Option 2 plus local relay policy against future stamps, not consensus.
- 2c. Option 2 with the gate dropped: the empty body is valid at any time.

## 1. What the tree fixes today

Every figure in this file comes from these constants and rules. File and line are as read at this branch's base.

| Fact | Value | Where |
|---|---|---|
| Target block interval | 90 s | `TARGET_BLOCK_INTERVAL_MS`, `crypto/asert.js` |
| Difficulty half-life | 2 h | `ASERT_TAU_MS`, `crypto/asert.js` |
| A block's bits come from | the genesis anchor and the block's own stamp | `asertNextBits`, `crypto/asert.js`; `specs/consensus.md`, Resistance |
| Emergency ease | a stamp more than 720 s after the parent may take up to 2 bits less; 1 bit at 1,440 s, 2 bits at 2,880 s | `ASERT_EMERGENCY_GAP_FACTOR` 8, `ASERT_EMERGENCY_EASE_MAX` 2 |
| Stamp floor | later than the parent's stamp | `node/src/chain.js`, the block check and `headerLinkReason` |
| Stamp cap, in consensus | median of the last 11 stamps plus 2 h | `MTP_WINDOW` 11, `MTP_FUTURE_MS` |
| Stamp cap, on arrival only | the node's own clock plus 15 s | `HEADER_AHEAD_MS`; applied only when the caller passes a clock |
| Levy split | all of it to the finder-work side, none to the reserve | `FEE_SPLIT_FINDER_BPS` 10000; `LEVY_SPLIT=100-finder-work` |
| Paid on an empty block | the subsidy and the hash bonus, in full | `specs/consensus.md`, Emission |
| `FALLBACK_AFTER_MS` | not in the tree; a value this design proposes | section B of the plan |

Four consequences follow. They drive everything below.

1. A stamp is not a clock. Consensus compares numbers inside headers. It cannot tell whether 180 seconds have passed. Only a node's own clock can, and only on arrival.
2. The median trails the tip. The median of 11 stamps is the sixth, so it sits 5 intervals behind the parent: 450 s on schedule, more or less by chance.
3. A later stamp eases the finder's own block. The bits come from the block's own stamp, so a finder who stamps ahead lowers its own work. Whitepaper 3.2, section 2, describes the target as following the parent's timestamp. The spec and the code use the block's own. This file uses the spec and the code, and names the difference for the owner.
4. An empty block costs only the levy. The subsidy and the hash bonus are still paid. Where the block total is paid across recent credited work (whitepaper 3.2, section 6), the finder bears only its own part of the lost levy and the other paid miners bear the rest. On a young chain with few transactions the levy is small, so the cost is small.

## 2. The option set

Three attackers are used throughout.

- The withholding sealer finds a block and names a body it never serves.
- The empty-block finder holds the full list and mines the empty body anyway.
- The timestamp gamer stamps a header ahead of real time to take easier bits.

"Pin" means the single R14 consensus pin. Every option needs the pin for the committed list itself. The last column says what the option adds beyond that.

| Option | Withholding sealer | Empty-block finder | Timestamp gamer | Honest miner sees | Honest user sees | Replay can check | Adds to the pin |
|---|---|---|---|---|---|---|---|
| 1. No fallback | Makes its own block impossible to build on. If miners then build a rival to that block, the sealer loses the whole block reward. If miners sit on the tip, the chain stops. Miner policy for that does not exist in the tree. | Cannot mine an empty block unless the list is empty. | No new reason to stamp ahead. Today's easing is unchanged. | One body, or no work to do until the body arrives or a rival parent lands. | A stall after a withheld list, until a rival parent lands. | Yes. One body. | Nothing more. |
| 2. Fallback behind a stamp gate, alone | Forces one empty block after each block it finds. Costs it nothing. | Stamps the gate value at once and mines empty with no wait. Costs the levy. | Gets a reason to stamp 180 s ahead: about 1.7 percent less work. | Two ids per parent. A choice at every block. | Named transactions wait one block when a fallback lands. | Yes, but the check is on stamps, not on time. | The fallback id and the gate. |
| 2a. Gate plus a consensus cap on fallback stamps | As 2. With a cap near the median the fallback is never valid, so it becomes option 1 (section 3.4). | As 2. The cap bounds a number, not a wait. | Bounded for fallback headers only. A gamer uses a full header and keeps the 2 h cap. | As 2, plus a second time rule to get right. | As 2. As option 1 if the cap is near the median. | Yes. | The fallback id, the gate and a second time rule. |
| 2b. Gate plus the 15 s arrival rule | Forces one empty block after each block it finds, and each one arrives late by the wait. Gets the wait as a head start on the next block: its share of blocks rises (section 3.3). | Must really wait. Free empty blocks fall to about a sixth of its hash share. More than that costs it blocks. | Held to 15 s ahead: about 0.14 percent. | Two ids. Hashes the fallback and holds a find until the wait is over. | A real wait after a withheld list (165 s at a 180 s gate), then an empty block. | The gate, yes. The wait, no. | The fallback id and the gate. The wait is not in the pin. |
| 2c. Empty body valid at any time | Forces one empty block after each block it finds. No delay. No head start. Costs it nothing. | Mines empty whenever it likes. Costs the levy. | No new reason to stamp ahead. | Two ids. Mines the full list if it holds it, the empty body if not. Never idle. | Named transactions wait one block when an empty block lands. No stall. | Yes, fully. No time rule involved. | The fallback id only. |
| 3. Any prefix | Has no hold over the next block. Can cut the list short by naming a withheld body early in it. | Mines empty, or any prefix: a veto on every transaction after a point it picks. Costs the levy on what it drops. | No new reason to stamp ahead. | One id per prefix. Shares split across many ids. | A transaction can be dropped again and again by a finder that cuts the list before it. | Yes. | One id per prefix: the largest change to the share rule. |

What the table shows.

- No option stops a sealer from causing an empty or missing block. Option 1 is the only one where it costs the sealer something, and only if miners build a rival.
- The wait is real only under 2b. There it helps against the empty-block finder and helps the withholding sealer.
- 2a does not make the wait real. Section 3.4 shows the candidate margins either switch the fallback off or bound very little.
- 2c is the only fallback with no time rule in it at all. Its promise is the plainest: the committed list or nothing, and nothing costs the levy.
- Option 3 is the only one that hands back the per-transaction choice the row exists to remove.

## 3. Numbers

These are arithmetic from the constants in section 1. Nothing here was measured on a chain. The model is simple on purpose:

- Blocks arrive at random at the 90 s target (an exponential wait). An actor with a share `p` of the hash finds a given block with chance `p`.
- Difficulty is held fixed. In a real run, slower blocks ease the bits a little and fast ones harden them.
- Blocks spread at once. The parent's stamp is the real time it was found.
- Every honest node keeps the 15 s arrival rule. An actor below half the hash cannot outrun them with a private chain for long.
- An honest miner without the body hashes the fallback from the start and holds a find until nodes will take it.

`G` is `FALLBACK_AFTER_MS`. `W` is the real wait under 2b: `G` less the 15 s a stamp may run ahead. For a 180 s gate, `W` is 165 s.

### 3.1 The easing a stamp buys

A stamp `d` seconds ahead of real time lowers the work by a factor of 2 to the power `d / 7200`.

| Stamp ahead of real time | Less work | Who can do it |
|---|---|---|
| 15 s | 0.14 percent | anyone, even under the arrival rule |
| 90 s | 0.86 percent | consensus only |
| 180 s (a fallback at a 180 s gate, found at once) | 1.72 percent | consensus only |
| 360 s | 3.41 percent | consensus only |
| 6,750 s (the 2 h cap, with the median 450 s behind the parent) | 47.8 percent | consensus only |

Past 720 s after the parent the emergency ease adds to this: 1 bit at 1,440 s and the full 2 bits at 2,880 s. At the 2 h cap the two together are about 7.7 times less work.

Two limits on what that is worth:

- The schedule is anchored to genesis, and every later stamp must be later still. A stamp ahead pulls the chain's clock ahead, and the next blocks pay it back. The gamer gains on that one block.
- All of the consensus-only rows exist today, with or without a fallback. Only the 15 s arrival rule stands in their way. D8 does not create them. A stamp gate gives a finder one more reason to use the 180 s row.

### 3.2 The empty-block finder

The finder holds the full list and prefers the empty body.

Under 2c, and under 2 or 2a without the arrival rule, there is no wait. Every block the finder finds can be empty. The rate is its hash share: 10, 25 or 45 percent of blocks. It gives up the levy on each one and nothing else.

Under 2b the finder has two plays.

- Free play. Mine the full list as usual. Switch to the empty body only if no block has landed by `W`. It loses no blocks. The rate is `p` times the chance that a round runs past `W`.
- All-in play. Mine only the empty body from the start and hold a find until `W`. Any honest block in that time beats it. It gives up most of its own blocks to do this.

Empty blocks as a share of all blocks, under 2b:

| Gate `G` | Wait `W` | Free play, 10 / 25 / 45 percent of hash | All-in play, 10 / 25 / 45 percent |
|---|---|---|---|
| 90 s | 75 s | 4.3 / 10.9 / 19.6 | 8.1 / 20.9 / 39.3 |
| 180 s | 165 s | 1.6 / 4.0 / 7.2 | 4.8 / 13.3 / 27.7 |
| 360 s | 345 s | 0.2 / 0.5 / 1.0 | 1.2 / 4.0 / 11.0 |

In the all-in play those figures are also the finder's whole share of blocks. At a 180 s gate a finder with 25 percent of the hash keeps 13.3 percent of blocks. It has paid 11.7 percent of all block rewards to make its remaining blocks empty.

So the wait works against this attacker, and only under 2b. A 180 s gate cuts free empty blocks to about a sixth of the finder's hash share.

### 3.3 The withholding sealer

The sealer finds a block and names a body it never serves. Nobody else can build the full child.

Forced empty blocks. Under 2c, 2 and 2a the block after each of the sealer's blocks is empty, unless the sealer finds that child itself and fills it. The worst case is the sealer's hash share: 10, 25 or 45 percent of blocks. It costs the sealer nothing. Under 2b the rate is the same. The wait does not lower it. Each forced empty block also lands late by `W`.

The head start, under 2b only. For `W` seconds nobody else has a child that nodes will take. The sealer holds the body, so its full child is valid at once. It mines the next block alone for the length of the wait.

| Gate `G` | Wait `W` | Sealer's chance of the next block, 10 / 25 / 45 percent of hash | Sealer's share of all blocks, 10 / 25 / 45 percent |
|---|---|---|---|
| none (2c) | 0 | 10 / 25 / 45 | 10 / 25 / 45 |
| 90 s | 75 s | 12.3 / 29.7 / 50.8 | 10.2 / 26.2 / 47.8 |
| 180 s | 165 s | 18.3 / 40.8 / 63.4 | 10.9 / 29.7 / 55.1 |
| 360 s | 345 s | 32.1 / 62.2 / 83.2 | 12.8 / 39.8 / 72.8 |

At a 180 s gate a sealer with 45 percent of the hash takes 55 percent of the blocks. A wait that nodes enforce turns withholding from a nuisance into a way to win more blocks. The longer the wait, the more it pays. This is the same family as selfish mining, and the gate hands it over without any network advantage.

Under 2c there is no wait, so there is no head start. The sealer's share stays at its hash share.

### 3.4 Candidate margins for 2a

2a caps the stamp of a fallback header in consensus. There are two things the cap can be measured from.

Measured from the median, as the card's examples are. A fallback stamp must be at least `G` past the parent. The parent is about 450 s past the median (5 intervals), give or take about 200 s. So a cap of "median plus margin" leaves room for a fallback only when the margin is larger than `G` plus that gap.

| Margin past the median | A fallback is valid at a 180 s gate | Effect |
|---|---|---|
| 30 s | never | Same as option 1: no fallback. |
| 60 s | never | Same as option 1. |
| 180 s | never | Same as option 1. |
| 630 s | 56 percent of the time | Near half of withheld lists stall. |
| 1,000 s | 94.9 percent | About 1 withheld list in 20 stalls. Typical room to stamp ahead: 550 s, 5.2 percent less work. |
| 1,800 s | 99.99 percent | About 1 in 12,000 stalls. Typical room: 1,350 s, 12.2 percent less work. |

A stall here is a real one. The median moves only when a block lands, so a fallback that is not valid now does not become valid by waiting. Any margin small enough to bite makes the chain depend on the full list after all. Any margin large enough to be safe leaves several minutes of room, which is more than the 180 s the gate asks for. A cap from the median cannot make the wait real.

Measured from the parent. A fallback stamp must sit between `G` and `G` plus a margin past the parent. This never stalls: a miner can always write a stamp in that range, even late. It bounds the easing on a fallback header:

| Margin past the gate | Most a fallback stamp can run ahead | Less work, at most |
|---|---|---|
| 30 s | 210 s | 2.00 percent |
| 60 s | 240 s | 2.28 percent |
| 180 s | 360 s | 3.41 percent |

It still does not make the wait real, because the stamp is not a clock. And it binds only fallback headers. A gamer who wants easy bits uses a full header and keeps the whole 2 h. So 2a from the parent buys a small bound on one of two kinds of header, at the price of a second time rule in the pin.

Empty-block rates under 2a are the rates of 2c wherever the fallback is valid: the cap bounds a number, not a wait. With 2b on top they are the rates of 2b.

### 3.5 One actor playing both parts

The worst case for empty blocks is one actor that empties its own blocks and also withholds every list it commits.

| Rule | Empty blocks, 10 / 25 / 45 percent of hash | What it costs the actor |
|---|---|---|
| 2c, or 2 and 2a without the arrival rule | 19.0 / 43.8 / 69.8 percent | the levy on its own blocks; no blocks |
| 2b, 90 s gate | 15.7 / 38.2 / 64.6 | its share of blocks falls to 8.3 / 21.8 / 41.7 |
| 2b, 180 s gate | 9.7 / 26.3 / 51.9 | its share falls to 5.1 / 15.1 / 33.5 |
| 2b, 360 s gate | 2.6 / 8.9 / 25.7 | its share falls to 1.3 / 5.1 / 16.6 |

Under 2b every forced empty block also arrives `W` late, so the chain's blocks slow down while the attack runs.

Read with care. These are rates of empty blocks, not of censored transactions. A sealer can already leave a transaction out when it commits the list (section D of the plan), under every option. The fallback adds one more block of delay for the transactions an honest sealer named. It does not let anyone pick which ones.

### 3.6 A value for `FALLBACK_AFTER_MS`

The wait pulls two ways. Against the empty-block finder, longer is better (3.2). Against the withholding sealer, longer is worse (3.3). For users, longer is worse: every withheld list costs them the wait.

| Gate | Finder's free empty blocks at 25 percent | Sealer's share at 25 / 45 percent | User's wait per withheld list |
|---|---|---|---|
| none (2c) | 25 percent | 25 / 45 | none |
| 90 s | 10.9 percent | 26.2 / 47.8 | 75 s |
| 180 s | 4.0 percent | 29.7 / 55.1 | 165 s |
| 360 s | 0.5 percent | 39.8 / 72.8 | 345 s |

Recommendation, for the owner to decide:

- First choice: no gate. `FALLBACK_AFTER_MS` is 0, which is 2c. The gate does nothing in consensus. Where nodes make it real, it gives a withholding sealer a head start that grows with the wait, and it makes users wait. What it buys is fewer empty blocks from a finder who is willing to give up the levy, and an empty block delays a transaction by one block.
- If the owner wants a gate: 90 s, one target interval, with 2b named as the rule that makes it real. At 90 s a sealer with 45 percent of the hash stays under half the blocks (47.8 percent). At 180 s it does not (55.1 percent). 90 s still cuts a finder's free empty blocks by more than half.
- Not above 180 s in any case. Keep the gate far below 720 s, where a stamp begins to earn the emergency ease.

The earlier text of D8 recommended 2b with a 180 s gate. These figures do not support that, and D8 is changed to say so.

## 4. Prior art

Sources are public and named. Nothing was fetched from a test host. Where a detail is from memory of the named source and was not read again for this file, the line says "recalled". Check a recalled figure against its source before quoting it outside this file.

### Bitcoin

- Past bound, in consensus: a block's stamp must be later than the median of the previous 11 blocks (BIP 113 uses the same median for lock times).
- Future bound, not in consensus: a node refuses a block stamped more than 2 hours ahead of its own clock (`MAX_FUTURE_BLOCK_TIME` in Bitcoin Core). The block is not invalid for ever. A node takes it once its clock catches up. A node replaying the chain later cannot see that the rule was ever applied.
- Known weakness: the "time warp" attack uses the gap between those two rules to drag difficulty down over many retarget periods. A fix is in the rules of testnet4 (BIP 94) and is proposed for the main chain (BIP 54). Sources: the Bitcoin Optech topic page "Time warp"; the BitMEX Research posts "Bitcoin's Block Timestamp Protection Rules" and "The Timewarp Attack".
- Empty blocks: legal. No rule limits them. Miners have long mined an empty block in the seconds after a new block arrives, before they have checked it and its transactions ("SPV mining"). In July 2015 about half the hash was doing so and built on an invalid block after BIP 66 took effect. Sources: the bitcoin.org alert of 4 July 2015; the bitcoin-dev thread "Fork of invalid blocks due to BIP66 violations". The only cost of an empty block is the fees it leaves behind.

### Bitcoin Cash

- Difficulty: `aserti3-2d`, the scheme this tree's step is named after. Target interval 600 s, half-life 2 days. Source: the upgrade specification "2020-11-15 ASERT Difficulty Adjustment Algorithm".
- The target for a block is worked out from its parent's stamp and height, not its own (recalled from that specification). A miner who stamps ahead eases the next block, which anyone may find, not its own.
- Time bounds are Bitcoin's: the median of 11 below, the node's clock plus 2 hours above.
- The ratio matters. The most a stamp can run ahead is 2 hours, and the half-life is 48 hours, so the most a false stamp can ease the work is about 2.9 percent. In this tree both figures are 2 hours, so the same lie is worth a halving, and the block's own stamp sets its own bits.
- Empty blocks: legal, as in Bitcoin.

### Kaspa

- A block DAG with many blocks a second, so its time rules are counted in blocks.
- Past bound, in consensus: later than the median stamp of a long window of earlier blocks (recalled: a window of 263 blocks when the rate was one block a second; source: the `kaspad` and `rusty-kaspa` consensus parameters, "timestamp deviation tolerance").
- Future bound, by the node's clock: a block stamped too far ahead (recalled: 132 seconds at one block a second) is not thrown away. The node holds it and takes it once its clock allows.
- Empty blocks: legal. Blocks are so frequent that many carry little or nothing.

### Monero

- Past bound, in consensus: later than the median of the last 60 blocks (recalled constant: `BLOCKCHAIN_TIMESTAMP_CHECK_WINDOW`). At a 120 s target that median sits about an hour behind the tip.
- Future bound, by the node's clock: not more than 2 hours ahead (recalled constant: `CRYPTONOTE_BLOCK_FUTURE_TIME_LIMIT`).
- Difficulty: worked out over a window of several hundred blocks, with the stamps sorted and the outliers at both ends cut off (recalled: 720 blocks, 60 cut from each end). One false stamp moves it very little.
- Empty blocks: legal. The tail emission pays a miner whether or not the block carries transactions.

### One more: Ethereum before proof of stake

- Its main clients refused a block stamped more than 15 seconds ahead of the node's clock. Source: EIP-1482, which describes that practice. It is the same figure as this tree's `HEADER_AHEAD_MS`, and it was also client policy, not consensus.

### Lessons for D8

1. No chain here makes a consensus rule wait on real time. Every future bound is a node's own clock, applied on arrival, invisible to a replay. A wait written into a header check is a rule about a number. This is the same finding as section 3.4.
2. A median of past stamps is a floor, not a clock. It trails the tip by half its window: 5 blocks here, 5 in Bitcoin, about 30 in Monero. It cannot be the measure for a short wait.
3. Empty blocks are legal everywhere, and the fees left behind are the only cost. Where fees are small beside the block reward, the cost is small. That is this chain's position while it is young.
4. Miners mine something. When the data they need is missing they do not idle. They mine an empty block if the rules allow it and take risks if the rules do not. A rule that leaves an honest miner with nothing valid to hash (option 1, or the wait under 2b) pushes against that. 2c always gives the miner a valid block to work on.
5. A future block is better held than refused. Bitcoin and Kaspa take the block once the clock allows. If the owner keeps a gate, the arrival rule has to work that way for fallback headers, or an honest fallback found early is lost.
6. Outside D8, for the owner's eye: this tree lets a stamp run 2 hours ahead in consensus with a 2 hour half-life, and the block's own stamp sets its own bits. Bitcoin Cash allows the same 2 hours against a 48 hour half-life, and uses the parent's stamp. Here the 15 s arrival rule carries all of that weight. It is not a D8 question and this file proposes no change to it.
