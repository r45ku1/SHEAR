# The Reserve

First Vortex dapp. Not the general contract surface (that is Vortex).

| Rule | Value |
|------|--------|
| Lock | Full current Vortex epoch (`EPOCH_DAYS`: 4 testnet / 150 mainnet) |
| Vote unlock | Portal holds ≥ π SHE (staked + idle). A first deposit after the late-lock cutoff (row "Late deposits") still unlocks a vote. |
| Locked return | The locked return is per π leaf and per period (16 periods an epoch), on **staked** principal only: a stake claim mints `floor(PI_SHE_NANOS * epochBps * periodBlocks / (epochBlocks * 10000))` on its own transaction, each claim floored on its own. The period a lock arrives in is paid pro rata, once, inside the withdraw (`specs/law.md`, Reserve). Idle has none. `annualBps` is the collector proposal and never mints. |
| Release | After epoch end (and bonus enact): the withdraw pays the principal (staked + idle) and the arrival part to Continuum. Stake claims pay every other period, each on its own transaction. |
| Vote | raise / lower / leave hash bonus (±1 unit). Pot schedule unchanged. One vote for each one-π lock. A later ballot of that lock counts only at a higher sequence, through eight. |
| Epoch-end enact | Unique plurality of the three piles moves **live** hash bonus ±1 (ties: no change). |
| Epoch start | First qualifying π deposit — not genesis, not an operator clock |
| Late deposits | Accepted any time. A lock made before the cutoff is paid that epoch's stake reward pro rata from when it was made. A lock made after the cutoff has no stake reward that epoch. It is a lock of the next epoch: it joins the lock set at that epoch's first block with no new lock from the holder, has that epoch's sixteen stake claims, votes in that epoch, and its principal unlocks when that epoch ends. Its unlock period is the first period after that epoch, at every door (node, contract and wallet). The cutoff is per book: the last quarter of the epoch on testnet (the last day of 4); the last 28 days of the 150-day epoch on mainnet. |
| Portals | One per user dest (`ssa1`). Public rows do not list portals, rest-frame, or view keys |
| Language | Example Solidity at `contracts/Reserve.sol`. Nodes honour the same rules. Shear only. |

Oracle: The Reserve oracle (`shear-reserve-oracle-v1`) is coded into every node. It **may** propose observed bps (`annualBps`) into an epoch freeze. It **must not** move the pot schedule, mint mid-epoch at a live knob, or accept unbounded/stale/equivocating rates. Freeze is consensus-checked (0 to 10000 bps, no per-epoch step, max age 14d, no second freeze for the same epoch). A bad feed cannot reorg blocks or steal the pot. Mainnet has no operator override switch.

Hardcoded program id: `shear-reserve-v1`. This is the **only** Vortex dapp whose `mint` is consensus-legal. Third-party staking products must pre-fund (top up) staker rewards from SHE already in circulation.

## Checkpoint-bound vault

The Reserve is bound to the same reorg freeze as bootstrap (height **1000**, then every **400**). `vaultSeal` is a minimal commitment of locked portals plus that checkpoint hash (and the genesis hash). `verifyReservePayout` / withdraw / mint on a fork that does not include the seal fail (`no_vault`). Fork verify replays a trial from the LCA only when that fork still has the seal, and never writes the tip `reserveVault`. A fork that broke seal ancestry is not given a vault.

Adopt of a heavier history that lacks seal ancestry is refused (`reorg_vault_seal` / `reorg_checkpoint`) and does **not** replay or wipe the tip vault. A shallow reorg *above* the seal keeps the portals. Continuum shows a banner when the tip lacks seal ancestry and does not paint a pot on that fork. The vault stays on the master chain, rebuilt from genesis. Tip height below 1000: no seal yet, no banner.
