# Shear Whitepaper

Version 3.3.7 · 18 December 2026 · shear.digital

## Abstract

**SHE is private.** That is the goal of Shear, and every part of it serves that goal while keeping the supply public.

Shear is a private, CPU-mined proof-of-work cryptocurrency whose unit is SHE. New SHE comes into being only when a block is found, or as the locked return created by The Reserve; there is no developer sale, and the only premine is a meagre 144 SHE in the mainnet genesis block, to the developer coding lead.

Every note on Shear must pass ADMITv3 before it can be spent, so each spend proves it belongs to the chain's full set of admitted notes without revealing which one. Mining rounds are settled by DINS (Deterministic In-Node Shares), which every node computes for itself, so no pool decides who is paid. Circulating supply is public and can be recomputed by anyone from the chain, even though amounts and recipients stay private.

This paper describes each part of Shear, from the block format and proof of work to the wallet, The Reserve and community governance. It is the reference that all Shear code is built and reviewed against.

## 1. Principles

Shear rests on six commitments that are not meant to drift.

- **Work decides the chain.** The tip is the chain with the most proof of work behind it. No pool, website or operator can overrule that; nodes own the tip.
- **Coin comes from mining.** New SHE is created when a block is found, in the genesis block (a meagre 144 SHE on mainnet), and as the locked return created by The Reserve. Nothing else may print coin.
- **Ordinary hardware.** The proof of work is tuned for general-purpose CPUs, not specialised chips.
- **Privacy is the default, and it is not optional.** Every note passes ADMITv3, so every spend hides which note it spends, how much moves and who receives it. Miners log in with a worker name, and blocks never name who mined them.
- **Supply is public.** Anyone can recompute how much SHE exists from the chain alone, and check that no block created more than the rules allow.
- **The balance never lies.** The wallet never shows coin you cannot spend, and it never guesses.

### How the parts fit together

| Part | What it does | Section |
| --- | --- | --- |
| Blockchain and ShearHash | Orders blocks by proof of work, every 90 seconds | 2 |
| Notes and Flow | Moves SHE as hidden-amount notes | 3 |
| ADMITv3 | Proves each spent note is a member of the chain's note set, without saying which | 4 |
| DINS and BluNotes | Settles each mining round privately and deterministically on every node | 5, 8 |
| Public supply | Lets anyone recompute and audit circulating SHE | 6 |
| Nodes and the pool | Verify, store and relay the chain; the pool is a convenience, never an authority | 7, 8 |
| Wallet | Holds keys and shows only verified, spendable coin | 9 |
| The Reserve and governance | Accrues a locked return on locked SHE and gives each lock an anonymous vote, worth 1 or 2 votes by its size | 10 |

## 2. The blockchain

Shear is a single chain of blocks ordered by proof of work, targeting one block every 90 seconds. When two chains compete, the one with more accumulated work wins.

### Blocks

Each block begins with a 128-byte header. The header carries the previous block's hash, a root that commits to the block's transactions, a timestamp, a difficulty target and a nonce. The transaction root also covers the coinbase and the block's share DAG root (section 5), so neither the transactions nor the credited shares can be rewritten without redoing the work. A block's size limit is twice the median size of recent blocks, where the median is counted as at least 6 MiB, and it is capped at 48 MiB, so the limit is never below 12 MiB and never above 48 MiB. A block may grow above the recent median only by paying a size penalty. The penalty is never burned: it is taken from the oversized block's own total and released into later blocks' totals in equal whole-rho parts over a fixed number of blocks, with any remainder in the last of them, so miners still receive the full emission.

### Difficulty

Difficulty adjusts smoothly, block by block, towards the 90-second target using an ASERT schedule. There are no retargeting windows to game: each block's target follows from its parent's target and how far the parent's timestamp sits from the ideal schedule.

### Confirmations and finality

A payment has nine confirmations once the block that includes it, counted as the first, and the eight blocks after it are in the chain. It is Spendable only when a send can also use it, which needs one more step: the coin must sit in an anchor a spend can name (section 4). That can take up to 7 more blocks after the ninth confirmation. A merchant may ask for more confirmations, never fewer.

### ShearHash: the proof of work

ShearHash-v3 is built on RandomX, a proof of work designed for general-purpose CPUs.

- **Per-block key.** The RandomX key is rebuilt for every block from that block's own contents, so work cannot be reused, and the key carries no miner identity.
- **Fixed constants.** From the v12 genesis onward, ShearHash includes a correction to one internal SHA-512 constant (change R40). Its known-answer test vectors are checked on every build.
- **Simple verification.** Wallets verify proof of work with the RandomX light-mode interpreter (a 128 MiB cache, no large dataset) on every platform. On phones and tablets they never use code generated at run time. That keeps a wallet small, predictable and safe on any device.
- **Fast mining.** Mining software may use faster methods, such as the full dataset and JIT compilation, as long as its output is identical byte for byte.

## 3. Notes and Flow

SHE is held as private notes, and payments, called Flow, spend notes and create new ones. The chain sees that each payment balances, never how much moved or to whom.

### Notes

A note is a hidden amount locked to its owner. Its value, its asset tag and its owner are sealed inside a SHA-384 hash commitment under Shear's Quantum-Immune Ledger Locks, together with a public value unique to that note and a random blind, and the note is delivered in a fixed-size sealed ciphertext that only the recipient's wallet can open. The commitment is binding and hiding on the strength of SHA-384 alone. Amounts are counted in rho, the smallest unit: 1 SHE is 10^11 rho.

### A Flow payment

A send:

1. picks one or two of the sender's notes and proves them with ADMITv3 (section 4); every send has the same shape, two inputs and two outputs, and when only one note pays it the second input is a zero-value dummy;
2. creates two hidden notes, one for the recipient and one for the sender's change, so every send has the same two outputs; each output's amount is checked inside the spend proof, so there is no separate range proof;
3. proves that inputs equal outputs plus the levy, without revealing any of them;
4. always carries a fixed-size encrypted memo, empty when unused, so only the two wallets involved can read it and no one else can tell whether it holds anything.

### The levy

Every transactional action pays a levy to conclude: sends, Reserve locks, top-ups, withdrawals, stake claims, mining claims and votes alike. The wallet sets that levy from the transaction's weight and how full the mempool is, and the wallet shows the levy before the transaction is sent. There are no fee tiers. The chain does not set the levy from how full recent blocks were. It enforces only two outer rails: the weight-based floor, and a cap of 0.001 SHE for each spend: a plain send or a lock is one spend, and a batch of n spends may pay at most n × 0.001 SHE (C-999). A transaction under the weight floor or over the cap is not accepted.

A send that is still waiting can be sped up by resending it with a higher levy. The replacement must carry exactly the same spend tags and the same number of outputs, and pay the same destinations the same amounts; only the levy rises, by at least the current minimum levy, and the sender's hidden change falls by the same amount. Every output of the replacement is built again with fresh blinds and a fresh proof, so no output of the replacement can be matched to an output of the copy it replaces, and the change cannot be picked out. A send can be replaced at most three times, and each replacement travels the same stem route as the original. A replacement therefore links no new data and cannot be used to flood the network. Nodes cannot see destinations or amounts, so they enforce the parts they can check (section 4); paying the same destinations the same amounts is the wallet's rule, and a merchant counts a payment only after nine confirmations in any case. It replaces the waiting copy in the mempool, and on chain each spend tag is still spent once. Because the higher levy comes out of the change, a send whose change is zero or smaller than the levy increase, or one already paying the cap, cannot be sped up; the wallet says so before the send goes out.

The levy is paid to the miners of the block that includes the transaction, split by work among everyone who held shares in finding that block (section 5). It is not burned and creates no new coin.

### Confidential tokens

Tokens issued on Shear live in the same note tree as SHE and move the same way. A note's asset type is hidden like its amount, so a payment does not reveal which asset moved. Each token's total issuance is public, so anyone can check its supply. Every transaction balances for each asset separately, proved without revealing which assets it moves, and new units of a token can only be issued by that token's own public issuance, never by a payment. Tokens are separate assets: they never create SHE and do not count towards its supply. Confidential token issuance: not yet specified; not part of the launch rules. Every note carries a hidden asset tag from genesis, with SHE as the first asset, so tokens need no change to the note format.

## 4. ADMITv3: full membership privacy

Every note on Shear must pass ADMITv3, and every spend proves that the note it spends is one of all the notes ever admitted to the chain, without revealing which one. There are no rings, buckets or decoy groups: the anonymity set of each spend is the whole chain's note set.

### The admit set

The admit set is every note the chain has ever created that can later be spent: notes created by mining claims, Flow payments and change, and Reserve money notes. A note joins the set when the block that creates it is accepted. Spent notes stay in the set, so a spend never shrinks the crowd that later spends hide in.

The admit set is kept as one append-only binary hash tree of every note commitment, built with SHA-384 under Shear's Quantum-Immune Ledger Locks. Each node of the tree is the SHA-384 hash of its two children, and an empty leaf is a fixed constant. Notes join the tree in the order of their block, transaction and output. The tree is 40 levels deep, so it holds about 1.1 trillion notes. It is arranged in Generations: the lowest 34 levels form one Generation of 2^34 notes (about 17.2 billion), and the 6 levels above join 64 Generations under one root. A Generation fills before the next one opens, with no reset and no migration, and a spend proves the same 40-step path whichever Generation its note is in, so every Generation stays spendable and a spend does not show its Generation.

Each block commits to the root of the admit set after that block. A block whose root does not match is rejected, so every node agrees on exactly which notes the set holds at every height.

Alongside the admit set, the chain keeps the spent set: the nullifiers (spend tags) of every note spent so far. A nullifier that appears again is a double spend.

### What a spend proves

A spend carries one ADMITv3 proof covering both of its inputs. Every spend has the same shape, two inputs and two outputs, so the shape of a spend never reveals anything about the wallet that made it. When only one note pays the spend, the second input is a zero-value dummy. A dummy input has a value of zero and skips the membership check, but it still shows a nullifier, and that nullifier must be fresh like any other, so no one can tell a dummy input from a real one, and a dummy can neither create value nor stand in for a real spend. The dummy's secrets are derived from the wallet's spend secret and the real input's nullifier, never drawn afresh, so every rebuilt or replacement copy of a spend shows the same two nullifiers. Every transaction has at least one real input. A wallet can also prove 2 to 8 of its own spends together in one batch with one proof; each spend in a batch keeps its own rules. For each input it proves:

1. **Membership.** The note's commitment is a leaf of the admit set's SHA-384 hash tree at a recent anchor: the proof shows a 40-step path from the commitment up to the anchor root. The leaf's position is never revealed.
2. **Ownership.** The spender knows the note's spend secret, shown inside the zero-knowledge proof by knowledge of its SHA-384 hashes (the nullifier key and the owner tag). There is no signature anywhere in the consensus rules.
3. **Amount.** Each input and each output is known to the chain only by its SHA-384 commitment, which hides its value, its asset tag and its owner. The proof checks that every value is below 2^64, that every note is SHE, and that inputs equal outputs plus levy, without revealing any amount.
4. **One spend only.** The spend reveals a nullifier (the spend tag): the SHA-384 hash of the note's nullifier key and the note's public unique value. Each note has exactly one possible nullifier. The sender does not know the nullifier key, so the sender cannot see when the note is later spent.

The proof is bound through its transcript to the transaction digest, which covers the transaction's core (anchor, both nullifiers, both output commitments and levy), both delivery ciphertexts and the book (the network name and genesis hash), so it cannot be lifted onto a different transaction or used on another network.

### Cryptography

| Part | Choice |
| --- | --- |
| Membership proof | ADMITv3 full-membership proof: a 40-step path in the admit set's SHA-384 hash tree, proven inside the spend's zero-knowledge proof |
| Proof system | Binius64 binary-field zero-knowledge proofs, 128-bit target, zero-knowledge on, under Shear's Quantum-Immune Ledger Locks |
| Hash | SHA-384 everywhere: 48-byte digests on the chain, and inside the proof's own Merkle trees and transcript. A proof whose trees, transcript or both use SHA-256 is rejected |
| Tree | One append-only binary SHA-384 hash tree, depth 40 (about 1.1 trillion notes); the lowest 34 levels are one Generation of 2 to the 34th power notes (about 17.2 billion), and 64 Generations sit under one anchor. Earlier Generations stay spendable |
| Leaf | The note's SHA-384 commitment to its value, hidden asset tag, owner tag, public unique value and blind |
| Notes | SHA-384 hash commitments |
| Spend tag | A SHA-384 nullifier, one per note |
| Note delivery | X25519 plus HQC-1, sealed with ChaCha20-Poly1305, in a ciphertext of one fixed length |
| Block proofs | No recursive block-proof aggregation at launch: one proof per spend, and the reserved block-proof slot stays zero until the recursion circuit's trees and transcript use SHA-384 |

### Anchors and timing

A spend proves membership against one anchor: the admit-set root at an earlier block. Anchors fall on heights that are multiples of 8, and must be at least 9 and at most 73 blocks behind the block that includes the spend. A wallet picks the newest anchor at least 9 blocks back.

A spend can name a note's anchor only from the block at height R, where R is the next multiple of 8 at or above h (the height the note was created at), plus 9. R falls between h + 9 and h + 16. Nine confirmations arrive with the block at height h + 8, so this equals the nine-confirmation rule only when h is a multiple of 8. Otherwise a note that already has nine confirmations waits up to 7 more blocks (about 10 minutes at 90 seconds a block) before any send can use it. The wallet counts a coin as Spendable only from that point (section 9), never earlier.

### Double spends

Nodes reject any spend tag already on the chain or repeated inside the same transaction. In the mempool, a transaction whose spend tags are already waiting is refused unless it is a valid replacement (section 3): the same spend tags, the same number of outputs, every output built afresh, a levy higher by at least the current minimum levy, and no more than three replacements of the original. Nodes cannot see destinations or amounts; keeping them the same is the wallet's rule. Because each note has one nullifier, a second spend of the same note is always caught, even though no one can tell which note either spend used.

### Which transactions use it

| Transaction | ADMITv3 |
| --- | --- |
| Flow send | Required. A send without an ADMITv3 proof, or with any older proof form, is rejected. |
| Reserve lock, top-up, withdraw | Required. The coin entering or leaving The Reserve moves as admitted notes. |
| Reserve stake claim | A variant over the Reserve's own lock tree, with a one-time tag and a per-period nullifier, so stake claims cannot be linked. |
| Coinbase | Carries no proof itself. It carries the finder's commitment to its claim key (the winning share's own), commits the share DAG root and pays the block's total as credit (section 5). |
| Mining claim | A zero-knowledge proof over the miner's own shares, hidden which, with a nullifier per share, so claims cannot be linked. The claimed note joins the admit set. |

Older proof forms (ADMITv1, ADMITv2 and the bucketed v3 draft) are not accepted at any height.

### Proving and verifying

Wallets build proofs on the device with the native Binius64 prover, so secrets never leave the wallet. Nodes check every proof with the native Binius64 verifier, run afresh for each proof, and a proof the verifier cannot check is refused.

Measured on the pool server with SHA-384 throughout: a spend proof is 462,736 bytes, proving takes 0.68 s to 1.28 s on one thread and 0.42 s to 0.68 s on four threads, and checking takes 0.33 s to 0.34 s on one thread. A claim proof is 508,384 bytes, for one share and for eight alike.

## 5. DINS: Deterministic In-Node Shares

DINS credits every valid share in full and pays each miner, on average, exactly what its work would earn mining alone, while the total each block pays is public and exact. Every node works out the credit for itself, so no pool or block builder can pay itself more, pay a miner less, or mint a single rho beyond the rules, and no valid share is ever lost.

### Shares and the share DAG

A share is a proof of work that meets at least the share floor, and a share whose hash also meets the block target is a block. Each share carries a hiding commitment to its miner's current claim key, made afresh for every share, so no two shares can be linked on the chain by their commitments; only the miner, and the pool that received the shares, knows which are its own, except that a solo block's announcing node may be seen as the maker of the shares built on that block's template, though never linked to its claims or wallet. A share is a candidate block header: its commitment sits in the coinbase with its tier and any pool fee rate and fee-key commitment, the header's transaction root covers the coinbase, and so all of them are inside the share's ShearHash input. The share hash is that one hash, the ShearHash of the share's header with its commitment inside, so a new commitment needs new work: one RandomX result cannot be reused or ground under fresh commitments, and a share cannot be copied and credited to someone else. Because its tier and fee rate are inside the same hash, a share cannot be presented again at another tier, and no fee can be added to it after it is found. Every share and every block search starts from a fresh random nonce, so the nonces a miner uses form no pattern that groups its shares or names the finder of a block. After each share it finds, the miner draws a fresh commitment for the next search, as it does a fresh nonce; a pool miner puts each fresh commitment into the pool's template itself, so no two of its shares carry the same commitment, even on one template, and none is linked by its commitment or refused. A share's header holds the previous block's hash, the timestamp, the difficulty target, the transaction root and the nonce. The transaction root covers the block's transactions and its coinbase, and the coinbase holds the share DAG root and the share's commitment, tier and any fee rate and fee-key commitment. Everything the header covers other than the share's commitment, tier, fee rate, fee-key commitment and nonce can be the same for every share built on one template, so any node can group the shares of one template with each other; such a group is never linked to its miner's claims or wallet, since claims stay zero-knowledge, and mining software refreshes its template often. A share meets its tier target on its share hash, and a block is simply a share whose same hash also meets the block target; no tier is above the block target, so the hash that finds a block is always a share at its finder's committed tier, counted once, as the block's header, never also as a separate share. A share with no commitment is refused, a commitment seen before is refused, and a share hash already in the DAG is refused under any new id, so no work is counted twice.

Shares are gossiped between nodes and checked by every node, and together they form the share DAG; no share takes space in a block. Each block commits the root of every share seen since its parent's root. A share that misses one block is committed by the next, and a share stays valid across the last eight blocks, so no valid share is ever dropped by a cap, a template or a change of block.

Share difficulty is drawn from a public ladder of tiers. The share-floor controller adjusts the smallest share tier so that a block holds about 128 floor-tier shares (see the table below; folding many shares into one claim, to reach thousands, is the main research item), and mining software picks the tier that gives it a steady share interval, choosing among tiers in common use among shares with its own fee rate. A share's tier sets its work; it never reduces its credit.

Shares claimable a round, computed from measured proof sizes (an eight-slot claim proof is 508,384 bytes with SHA-384). The rows are illustrative capacity examples at sample block sizes, not fixed limits:

| Block size | Quiet block (no payments) | Typical block (18 payments) | Full payment block |
| --- | --- | --- | --- |
| 1 MB (sample block size) | at least 530 | at least 430 | none; every claim waits |
| 1.5 MB (sample block size) | about 810 | about 700 | none; every claim waits |
| 2 MB (sample block size) | about 1,080 | about 980 | none; every claim waits |

These figures are examples of how many claims fit, not the block size limits. The block size limit is twice the median size of recent blocks, where the median is counted as at least 6 MiB, and it is capped at 48 MiB, so the limit is never below 12 MiB and never above 48 MiB. These rows were counted from earlier, smaller proof sizes, before the move to SHA-384 proofs, and have not been recounted; an optimisation such as batching, circuit tuning or folding changes them only once its gain is measured, and only upward. Whatever a block's room for claims, roll-forward is mandatory: every share is credited by the blocks whose windows cover it, and when blocks have no room for claims, its claim waits for a later block, and its credit is unchanged, so no share is ever dropped.

### Credit by work

Every node orders the shares in the DAG and gives each one a position in credited work. Each block pays its whole total (pot, hash bonus and levy, less its own size penalty, plus its share of earlier penalties being released) across the most recent credited work, a fixed multiple of the block's target work, at one rate per unit of work. A block's header is itself a share of its finder, at the tier the finder committed to, and every share the block's DAG root commits ends before the block. The block pays the average of the windows that end after each unit of work in its finder's own share, each window the most recent credited work up to that unit; the units of that share not yet covered are never lost: later blocks' windows credit them. The finder's own share is thus the one share that straddles a block's end; a share that straddles the window's start is credited per unit of work at its own position, for its units inside the window. The rule is fully deterministic and takes no hash as input, so every node finds the same windows and the same credit. The average matters because the hash that finds a block is more likely to fall in a large share than in a small one, so a window that always ended at the edge of a share would pay a miner more or less than its work, depending on its tier. The hash bonus is paid once for each unit of share work, in the block whose DAG root first commits that share. The finder's own share earns the hash bonus like any other share: the next block's DAG root commits the block's header, which keeps its one position in credited work, so its hash bonus is paid once, in that next block, and every node finds the same total for every block. Every block's coinbase carries a hiding commitment to its finder's claim key: the winning share's own commitment, inside the block's share hash, with no separate commitment for the block, so no one else can take the finder's credit; a block without it is invalid. The finder claims its own share through that commitment like any share's credit, and while the window is not yet full, the block's own proof of work counts as the missing work and is credited to that share. A winning share mined through a pool pays that pool's fee like any share: the fee comes out of the finder's share's credit and the pool claims it under its own claim key. So each block pays out exactly its total, and each share's expected credit equals what the same work would earn mining alone: for every miner, at every tier and every hashrate, no one is paid less than the standard emission. A miner's credit grows with every share and shows in its wallet at once, before it is collected.

A pool's fee is per share and opt-in: a share mined through a pool commits to that pool's fee rate, which the pool chooses from 0.5%, 1%, 1.5% or 2%, and only that share pays it. The fee is taken out of that share's credit, never added on top: the miner claims the share's credit less the fee, and the pool claims the fee under its own claim key, so together they collect exactly the share's credit. A fee-paying share also carries a hiding commitment to the pool's claim key, made afresh for every share by the miner, as it makes its own commitment, and opened to the pool with the share; a fee-paying share without one, or with one seen before, is refused. Fee rates come from a short public list, so a share's fee rate names at most a class of pools, never a miner. Solo shares and other pools' shares pay no fee.

### Claiming privately

A miner collects its credit when it passes the wallet's threshold, with a claim: a zero-knowledge proof that it opens the commitments of some shares under committed DAG roots, without showing which shares or rounds, that the amount claimed equals their summed credit less any pool fee each share committed to, and, for each share it claims, a nullifier fixed by the claim key and that share's own commitment secret, which cannot be linked to the share, so that no share can ever be claimed twice. A claim always covers eight share slots, filling unused ones with dummy slots of credit zero, exactly as a spend does, so a claim does not reveal how many real shares it holds, and creates one new hidden-amount note in the admit set and pays the levy like any other transaction; it is never replaced, and the wallet spaces its claims over time. If blocks have no room for every claim, a claim waits for a later block and the credit it collects is unchanged, so no valid share is ever dropped or lost, whatever the overflow. A miner can make as many claims under one claim key as it needs, so no share is ever stranded; the wallet still starts a fresh claim key from time to time, and claims cannot be linked to each other, to shares, to rounds or to the miner. A share can be claimed only once its credit is final, after the last block whose window covers it; only the claim waits for that, never the credit, which shows in the wallet as it grows. A claim proves against one anchor, the share DAG as committed up to an anchor block, chosen by the same rule as a spend's anchor (section 4): the newest allowed anchor at least nine blocks back. It travels the stem phase like any transaction, and is never sent through a node the pool runs. Credit never expires.

### What is public and what is private

| Public | Private |
| --- | --- |
| Each block's total: pot, hash bonus and levy, less its own size penalty, plus its share of earlier penalties being released | Which shares belong to which miner, outside the pool that received them, except that a solo block's announcing node may be seen as the maker of the shares built on that block's template |
| The share DAG root, each share's tier and its credit | Which claim collects which shares, and the amount of each claim |
| That each block pays out exactly its total | Outside the pool that received the shares, who made any share (except that a solo block's announcing node may be seen as the maker of the shares built on that block's template) or holds any claim |
| Each claim's eight tags | Any link between one miner's shares, rounds or claims, except that shares built on one template can be grouped with each other |

### What every node checks

- The pot matches the schedule, and the hash bonus matches the work of the shares this block's DAG root commits for the first time, the previous block's header share among them.
- Every share carries its own commitment and meets its tier and the share floor on its share hash, the ShearHash of its header with that commitment, its tier and any fee rate inside; a share with no commitment, a commitment seen before or a share hash already in the DAG is refused, so each share enters the DAG once.
- The block's share hash, the same ShearHash of its header, meets the block target, at a committed tier no higher than the block target, and its coinbase carries the winning share's own commitment, never seen before.
- The block's DAG root and credit rates are exactly what the rule gives, averaged over the units of the finder's own share at its committed tier, and the block pays out exactly its total.
- Each claim's proof is valid, none of its tags has been seen before, and its note equals the amount claimed (the summed credit less any pool fee) less its levy.
- The block's total enters the Public Supply Audit (section 6).

Because the inputs are in the chain and the rule is fixed, any two honest nodes reach the same verdict, and the circulating supply stays exactly checkable even though no one can tell from the chain which miner earned what.

A pool sees which shares arrive over each miner's connection, as any pool must, so it knows which shares one of its miners made; it never holds miners' credit and cannot follow it into claims. A miner who wants no pool to see their shares can mine solo (section 8); a solo node relays its own shares through a stem phase, as it does transactions, so first arrival does not point to it. The node that first announces a block may still be seen as its finder, and then the other shares built on that block's template can be grouped with the block, so they are seen as that node's too, though never linked to its claims or wallet.

## 6. Monetary policy and public circulating supply

Anyone can recompute exactly how much SHE exists from the chain alone. Amounts inside transactions are hidden, but every block's newly minted coin is fixed by public rules and proved by the block's commitments, so the total is public even when individual payments are not.

### Where SHE comes from

SHE is created in only four ways, and nothing else may print coin:

| Source | Rule |
| --- | --- |
| Genesis | The mainnet genesis block pays a meagre 144 SHE to the developer coding lead. |
| Block pot | Starts at 1 SHE per block and falls by 0.01 SHE every epoch length in blocks from genesis (independent of Reserve deposits), to a permanent floor of 0.20 SHE per block after 80 steps. There is no halving. |
| Hash bonus | A fixed amount per unit of share work, paid once, in the block that first commits the share (1 rho at launch), adjustable only by Reserve vote, one step per epoch. One unit of share work is one expected hash; a share at tier t is worth 2^t units, and the smallest share tier is set by the share-floor controller (section 5). The hash bonus is 1 rho per unit, and never less than 1 rho. |
| Reserve locked return | New SHE created as the locked return on locks in The Reserve, at the Reserve rate set for the epoch (section 10). |

The mainnet genesis block pays a meagre 144 SHE to the developer coding lead; there is no developer sale and no fixed maximum supply. On testnet, the genesis block holds 144,000 SHE to the developer coding lead so people can use and test the network; testnet is reset for mainnet. The 0.20 SHE floor is a deliberate tail emission: it keeps paying miners to secure the chain after the pot stops falling. With 90-second blocks that is 960 blocks a day, or about 192 SHE a day of block pot once the floor is reached. That figure counts the block pot only: the hash bonus, which depends on the work the shares carry, and the Reserve's locked return, which depends on how many locks there are and the Reserve rate, are paid on top of it.

Only new coin adds to circulating supply: the genesis allocation, the block pot and the hash bonus, counted from the block that pays them as credit, and the Reserve's locked return, counted when it is claimed. A size penalty withheld from a block is not counted until a later block releases it. A block's total paid as credit also carries the transaction levies. They are not new coin: they are existing SHE passing from senders to the miners of the block, so they move coin without changing the supply. Claims move credit into notes and create nothing. No coin is burned.

### The supply identity

Circulating supply is everything minted so far, less anything burned:

```formula
circulating = genesis allocation + pot minted + hash bonus minted − size penalty still carried + locked return minted − burned
```

Coin locked in The Reserve stays in circulating supply. It was mined, so it was counted when it was created; locking it moves it, but does not create or remove it. The locked return a lock accrues is different: it is new SHE, created when it is claimed, and it is added to circulating supply at that moment.

Each term is checked block by block against its rule. If the replayed total differs from the published figure by even one rho, the audit reports a mismatch at that block.

### The Public Supply Audit

The audit replays the chain from genesis and checks every block:

- the genesis block holds only the genesis allocation: a meagre 144 SHE on mainnet;
- the pot equals the schedule;
- the hash bonus paid matches the work of the shares each block commits for the first time;
- each block pays out exactly pot plus hash bonus plus levy, less its own size penalty, plus its share of earlier penalties being released, as credit, and claims never take more than the credit they prove;
- every size penalty is carried into later blocks' totals and never burned;
- Reserve locked return minted never exceeds what the full periods held and the epoch's Reserve rate permit;
- the SHE put into locks, not counting any locked return, is backed by lock notes that were already counted as circulating, so locking never counts coin twice.

The audit is bound to the network's name, so a replay against the wrong network reports "unverifiable" instead of a false result. Its status is one of verified, mismatch, pending or unverifiable, never a guess.

### Where to see it

The explorer shows circulating supply with the audit's status and the height it was checked at. The same figures are published as plain fields (circulating, pot emitted, hash bonus emitted, SHE put into locks, locked return accrued, locked return minted, burned, difference and status) so anyone can compare them against their own full node's replay.

## 7. Network and nodes

A node is the ledger itself. It verifies every block and transaction against the rules in this paper, keeps the chain, relays to its peers and serves light wallets. No other component can override what a node accepts.

### What a node checks

- **Work.** Each block's share hash, the ShearHash of its header with the finder's commitment inside, meets its ASERT target, so the header alone proves the work, and the tip is the chain with the most work. Full nodes check every share with the full RandomX dataset, so a round's shares are checked quickly.
- **Admission.** Each block's admit-set root is correct, every spend carries a valid ADMITv3 proof against an allowed anchor, no spend tag repeats, and every transaction balances for each asset it moves.
- **Settlement.** Each block follows DINS: pot from the schedule, hash bonus by the work of the shares it commits for the first time, the whole total credited by work across the share DAG, per-share pool fees of at most 2%, and nothing more; each mining claim takes no more than the credit it proves, less its levy.
- **The Reserve.** Locks, claims, votes and withdrawals follow the Reserve rules, and the locked return never exceeds what the epoch's Reserve rate permits.
- **Supply.** The node can replay the Public Supply Audit from genesis at any time.

### Relay and caching

A full node keeps a cache of the spends it has already verified in its mempool, so a block whose spends it has seen is checked quickly, and blocks are relayed in short form, naming the transactions a peer already holds instead of sending them again. Neither the cache nor short-form relay ever includes a transaction that is still in its stem phase. A light wallet is unaffected by either.

### Peers and public services

Nodes find each other through a short list of public seeds and then gossip blocks and transactions directly. Public services sit in front of nodes and never above them: the pool assembles work, the explorer shows confirmed blocks, their validity and the audited supply, and public wallet endpoints serve compact block bodies. None of them can decide the tip, authorise a transaction or change a balance, and none shows amounts or private names.

### Light wallets

A light wallet does not need to trust the node it talks to. It verifies headers and proof of work itself, checks compact bodies against those headers, and fetches the admit set and the share DAG in fixed-size aligned ranges, every range from where its scan starts, so the ranges it fetches never depend on which notes or shares it holds. It never asks for its own note's path or its own shares' credit, and builds its own proofs and claims locally (section 9).

## 8. Mining and the pool

Miners are paid for real work without anyone learning who did it. The rules that pay them are DINS (section 5); this section covers how a miner takes part.

- **Logging in.** A miner connects to a pool using only a worker name. No wallet address is sent at login, and blocks never record a miner by name.
- **Getting paid.** A miner collects its credit with private claims (section 5). No reward sits on the chain under a miner's key, no public registry ties anything to a miner, and claims cannot be linked to shares, blocks, each other or the miner. Claimed notes become Spendable after nine confirmations, like any other note.
- **Solo mining.** A miner who runs their own node can mine alone with `--solo` and is credited for its shares and blocks like any other miner, and collects with the same private claims, so no one can tell who collected the credit, or when, or into which note.
- **BluNotes.** The public BluNotes page shows each round's share DAG and the credit each block pays, so anyone can watch DINS at work without seeing who was paid.

### The pool

The public pool is a convenience in front of a validating node. It assembles block templates and collects shares, but it is never a consensus authority: it cannot decide the tip, authorise a transaction, or change how a round is split. Its fee is per share and opt-in: a pool may choose 0.5%, 1%, 1.5% or 2% of the credit of the shares mined through it; it never touches solo or other pools' shares. A miner who distrusts the pool can mine solo or run their own.

### ShearK, the official miner

ShearK is written to get the most from the machine it runs on.

- It measures how many threads work best on each machine and remembers the result.
- It respects container and virtual-machine limits, and can leave cores free for other work.
- It counts every hash, so none go missing.
- It shows a detailed local view of the rig and its live performance. That data stays on the user's machine and is never broadcast.
- Hardware tweaks such as large memory pages are documented as optional; ShearK never applies them itself.

ShearK does not run on phones. Sustained mining can overheat a phone and damage its battery, so ShearK checks for this locally, makes no network call to do so, and exits with a clear message.

## 9. Wallets

A Shear wallet is a single encrypted file, shewall.bin, sealed by your password. There is no seed phrase: the file and its password together restore the wallet, and without the password the file cannot be opened. Keep both safe, and keep them apart.

### One wallet, three names

| Name | Prefix | What it is for |
| --- | --- | --- |
| Rest-frame identity | shear1 | Your private root. It never leaves the wallet and never appears on the chain or over the network. |
| Silent ID | she1 | What you give to someone who wants to pay you. It can be shared freely. |
| Chain destinations | ssa1 | A revolving family of one-time mailboxes the chain writes payments to. Outsiders cannot link one to another. |

A new wallet records its birth height: the last block it has verified, minus a small safety margin. When you restore a wallet, it asks for the birth height if you know it and starts from the beginning of the chain if you don't. It also asks whether the wallet has mined, so it knows to look for mining rewards. Birth is always a block height, never a date.

### An honest balance

Spendable is the first figure the wallet shows, and it equals exactly what a send can use.

- **Only checked coins count.** A coin is Spendable only when the wallet has found it in a block body checked against a verified header, the coin has nine confirmations, and a send can already prove it, meaning the wallet can name an anchor that holds its note (section 4). A coin with nine confirmations that no anchor holds yet is shown on its own Anchoring line for up to 7 blocks, not as Spendable. Everything else shows as Pending.
- **No zero in place of an error.** If the wallet cannot yet confirm the chain's depth, incoming payments show as Pending, and a blocked send says "waiting for header sync" rather than "insufficient". A failed read shows as "syncing" or as the error itself, never as zero.
- **Locked coin is not Spendable.** Coin locked in The Reserve never counts as Spendable, even after the lock matures. Withdrawing is the only way out.
- **No single shortcut decides.** Summary proofs of chain work (such as FlyClient) may help, but they never decide on their own whether a coin is safe.

### Light sync

A wallet can use its own node or a public one, and it trusts neither blindly. It verifies headers, then scans compact block bodies against them. To restore, it downloads a scan-only body for each block, without proofs, starting a random distance before its birth height and looking for its mined credit locally, so the node learns neither its birth height nor whether it has mined. Each scan-only body holds just what the wallet needs to find its own notes and is checked against the block's header, so a restore stays small. Each wallet build carries a checkpoint: a fixed, verified point in the chain, together with a SHA-256 fingerprint of every header beneath it. A restored wallet can check its whole history from its birth height up to the checkpoint in milliseconds instead of hours of proof-of-work hashing on a phone. Anyone with a full node can rebuild the fingerprint for themselves. All of this work runs away from the screen, so the app stays responsive.

## 10. The Reserve and community governance

The Reserve is Shear's built-in locking and governance programme: holders lock SHE, each lock accrues a locked return set automatically by the protocol, and each lock carries an anonymous vote, worth 1 or 2 votes by its size, on the hash bonus, the one parameter the community adjusts. Besides mining, it is the only programme allowed to create coin, and it does so only by automated rules that no one can override.

### Locks

| Feature | Rule |
| --- | --- |
| Lock size | One of two sizes: π SHE (3.14159265358 SHE) or 5.17 SHE. A holder may make as many separate locks as they like; one transaction adds at most 16. |
| Live locks | No chain-wide cap. Locks, stake claims, votes and withdrawals are batched and paced by per-block limits, so any number of holders can take part; locks sit in a lock tree built like the note tree: one generation holds 17,179,869,184 leaves (about 17.2 billion), a new generation opens as one fills, and 64 generations sit under one anchor (about 1.1 trillion in all). Capacity is never below 12 billion. |
| Epochs | 4 days on testnet, 150 days on mainnet, measured in blocks (960 a day). Epoch 0 starts at block 0 (genesis); each consecutive epoch starts with the block holding the first lock deposit after the prior epoch ends. Each epoch has 16 periods. |
| Funding | Locks are funded and withdrawn with ADMITv3 notes (section 4), so no one can see whose coin went in or came out. |
| Unlocking | A lock unlocks at the end of its epoch. Withdrawing returns the locked SHE; any locked return still unclaimed is collected with the lock's stake claims; withdrawing is the only way out of a lock. |

### Locked return

Each lock accrues a locked return at the Reserve rate set for the epoch for every full period it is held, starting with the first full period after the lock is made. To let holders who withdraw at epoch end re-lock without losing the opening period, Period 1 includes a rollover grace window of 1,920 blocks (about 2 days) on mainnet and 80 blocks (about 2 hours) on testnet: a lock made within that window still earns Period 1's full return. Periods 2 to 16 have no grace window and strictly require full periods. Because there are two lock sizes and only full periods count, each stake claim for a given period is one of two amounts, matching the lock size it comes from, so an amount shows at most which of the two lock sizes claimed; a holder's locked return depends on the sizes of the locks they hold and on how many periods they are held. The locked return is new SHE, created by the protocol when it is claimed and added to circulating supply (section 6). A lock made in the epoch's cutoff (the last 480 blocks, about 12 hours, on testnet; the last 28 days on mainnet) accrues nothing that epoch. Stake claims are private proofs, one per lock per period, sent in separate transactions and spaced over time like votes, using the unlinkable form of ADMITv3, so the chain learns that a valid lock claimed but not which one.

### The Reserve rate: automatic, never set by anyone

The Reserve rate is set automatically by the protocol, inside every node, just before each epoch begins. Every node arrives at the same figure, so all nodes agree on it, and no operator, developer or vote can enter, set or change it. It then holds for the whole epoch. Everything a holder receives from the Reserve comes from this automated rule; no person decides it.

### The ballot

The community votes each epoch on one parameter: the hash bonus paid per unit of share work (section 6). A passing ballot moves it up or down by 1 rho, and it never falls below 1 rho; a down vote is still valid when the hash bonus is at its 1 rho floor; if the down side wins, the bonus stays at 1 rho.

Each live lock votes up, hold or down. A π SHE lock counts as 1 vote, and a 5.17 SHE lock counts as 2 votes. A lock records the ballot it last voted in, and a lock that has voted cannot be withdrawn until that ballot closes, so a stake is counted at most once per ballot. Each lock may cast up to eight ballots in an epoch; the last one cast before the window closes counts. A lock's ballots in one epoch are linked to each other, but never to the lock or its holder. On mainnet the epoch is 150 days: voting is open for the first 122 days, and the cutoff is the last 28 days. On testnet the cutoff is the last 480 blocks (about 12 hours) of the epoch. A lock vote counts in the epoch it is cast, unless it is cast inside that epoch's cutoff, in which case it counts for the next epoch. A wallet spaces its votes across that window so that votes from different locks cannot be linked to each other. A vote or withdrawal left out at the very end of its window can link that lock's next action to it; wallets offer theirs at least four blocks before the window closes. If a wallet holds more locks than the window can fit, it says plainly how many could not vote.

A ballot passes when:

1. **Unique lead.** Up, down and stay are the three choices. The choice with a unique larger count wins, even by one vote.
2. **A tie stays.** Any tie for first, or no votes, leaves the hash bonus unchanged. There is no quorum and no two-thirds bar.

A passing ballot moves the hash bonus by one step from the first block after that epoch ends, even while the next epoch waits for its first deposit. Miners have no veto.

### What governance cannot change

The ballot cannot change the Reserve rate, the block pot schedule, the sources of new coin, ADMITv3, DINS or any other rule in this paper. Those change only through new node software that node operators choose to run, and the Public Supply Audit lets anyone see whether such software keeps to the published supply rules.

## 11. Privacy and security

Shear hides who pays whom and how much, while keeping everything needed to trust the chain public.

### Privacy at a glance

| Stays private | Visible to everyone |
| --- | --- |
| Amounts of payments, change and memos | That every block is valid, with its proof of work |
| Recipients and senders | That every transaction balances, with its levy |
| Which note any spend used (ADMITv3) | The admit-set root at every height |
| Your rest-frame identity | Circulating supply and the audit status |
| Outside the pool that received them, which miner made any share or found a block (except that the node which first announces a solo block may be seen as its finder, since a block is not stemmed: it must reach every node fast, and then the other shares built on that block's template can be grouped with the block, so they are seen as that node's too, though never linked to its claims or wallet), and which claims collect a miner's credit (DINS) | Each block's total reward: pot, hash bonus and levy, less its own size penalty, plus its share of earlier penalties being released |
| Which claims or wallet any share, or any group of shares, belongs to (DINS) | That shares built on the same template came from one template, so any node can group them with each other |
| Which Reserve lock voted or claimed | How many Reserve locks are live, and vote totals |
| Your rig details | The current Reserve rate and hash bonus |

### What the design relies on

- **Honest majority of work.** As in any proof-of-work chain, an attacker with more hash power than the honest network can reorder recent blocks. Nine confirmations is the minimum Shear treats as final.
- **Sound cryptography.** From genesis, ADMITv3 runs under Shear's Quantum-Immune Ledger Locks. It rests on one standard hash, SHA-384, modelled as a random oracle, and on the soundness of its Binius64 zero-knowledge proofs. The hiding of amounts, owners and asset tags rests on SHA-384 hash commitments, and double spends are caught by SHA-384 nullifiers. Note delivery is sealed with HQC-1, a code-based scheme, together with X25519; a break of that seal could open note contents, but cannot forge, inflate or double-spend coin.
- **A large enough crowd.** A spend hides among every note on the chain. While the chain is young and holds fewer than 10,000 notes, the wallet warns that the crowd is still thin.
- **Your own keys.** Anyone with your wallet file and password can spend your coin. There is no seed phrase and no recovery service.

### Quantum resistance

Shear does not wait to move to quantum-resistant cryptography later: it uses Shear's Quantum-Immune Ledger Locks from genesis. Every commitment, nullifier, tree node, block root and proof hash is SHA-384 with a 48-byte digest, so a collision costs a quantum attacker about 2^128. Every spend, claim and Reserve proof is a Binius64 zero-knowledge proof whose own trees and transcript also use SHA-384, and a proof built on SHA-256 is refused. There are no signature keys in the consensus rules for a quantum attacker to forge. No algebraic hash is used for anything the chain keeps forever.

### What no one can do

- Create coin outside the pot, hash bonus and the Reserve's locked return without the Public Supply Audit flagging the block.
- Spend a note twice: its single spend tag is caught.
- Spend a note they do not own, or prove membership of a note that is not in the admit set.
- Pay a miner less than DINS assigns, or keep a share's reward for themselves.
- Overrule the most-work chain from a pool, website or explorer.

## 12. Conclusion

Shear is a proof-of-work coin in which privacy and public trust come from the same rules. ADMITv3 hides which note every spend uses among all notes ever admitted. DINS credits every share in full and pays each miner, on average, exactly what its work would earn alone, through private claims, so no one can tell from the chain which miner earned what. The Public Supply Audit lets anyone confirm, block by block, that no more SHE exists than the rules allow. The wallet shows only coin it has verified, and The Reserve gives every lock a locked return at a rate the protocol sets automatically, and an anonymous voice in the hash bonus. Every part of Shear is built and reviewed against this paper.

## 13. The Shear Buidl (planned before public testnet)

The Shear Buidl (roadmap R170) is an open, full-stack layer where any developer or AI agent can build on Shear, in any programming language. Apps and services use Shear's open node and wallet interfaces.

On-chain programs can be written in any language and are compiled to WebAssembly (WASM), one common format that every node runs and checks in exactly the same way. Shear supplies WASM programs with its own quantum-safe signing, hashing and locking functions, Shear's Quantum-Immune Ledger Locks. Programs cannot bring in any other cryptography, so nothing built on the layer can be weaker than the chain itself.

Privacy is a design requirement: programs must keep Shear's privacy guarantees, so that no amounts, addresses or links between transactions are exposed. The Shear Buidl is planned to be built into the chain rules before public testnet, so no fork is needed later. The detailed design is still to be done.

## Sources

- The v13 design note for Shear's Quantum-Immune Ledger Locks (`docs/qr/QR-DESIGN.md` in the Shear repository), which sets out the SHA-384 note, tree, nullifier and Binius64 proof rules this paper describes.
