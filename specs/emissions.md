# Shear emissions and rewards

Three separate paths. They do not substitute for each other.

## 1. Block pot — epoch-indexed schedule

Every valid block mints the **scheduled pot** in the coinbase (`kind: pot`).
Solo: the finder. Pool: split by proven work in that round. Public pool may take 1% of this pot only.

```
subsidy(epoch) = max(POT_FLOOR_NANOS, POT_START_NANOS - epoch * POT_STEP_NANOS)
```

| Constant | Value |
|----------|--------|
| `POT_START_NANOS` | `100_000_000_000` (1.00 SHE) |
| `POT_STEP_NANOS` | `1_000_000_000` (0.01 SHE) |
| `POT_FLOOR_NANOS` | `20_000_000_000` (0.20 SHE) |
| `EPOCH_DAYS` | **4 testnet** / **150 mainnet** (fingerprinted) |

Epoch index = `floor((block_time - genesis_time) / EPOCH_DAYS)`. **Not** every N blocks.
The first reduction is after epoch **0** completes (no genesis pot cut). Epochs 80+ stay at 0.20 SHE forever.

**Mainnet (150d):** ~150 days at 1.00, then ~32.9 years of taper, then a permanent 0.20 security tail (~33.3 years from genesis to floor).
**Testnet (4d):** same table, faster clock — floor after ~324 days so the curve is observable in <1 year.

The pot is **not votable**. The Reserve oracle cannot move it. Validation is `vout_pot == subsidy(epoch)` (`pot` / `pot_sched` on mismatch).
dt is not a mint input. The Continuum tab observes Q(t) and E from sealed pots. It does not mint.

Boundary: the first millisecond of epoch N+1 uses `subsidy(N+1)`. The last millisecond of epoch N uses `subsidy(N)`.

This is **not** a hard-capped total supply: the Reserve's locked return remains a third mint path.

## 2. Per-hash bonus — 10⁻¹¹ SHE × proven units, per miner

Each valid ShearHash-v3 share on the **parent job header** mints **0.00000000001 SHE** (1 protocol unit of 10⁻¹¹ SHE) times `2^SHARE_FLOOR_BITS`. The per-hash unit is never 0 (`HASH_UNIT_FLOOR=1`). Every hasher is paid its hash bonus in the coinbase of the block that seals its shares, as a `kind: hash` note to its own dest, on the public pool as on any other. The pool holds no hash bonus and no pot share, and builds no payout. The 1% pool fee is taken from the **block pot only**; hash bonus is fee-free. Wallet “Pull from pool” is retired (the old withdraw routes answer 410).

Alice 4 000 units + Bob 1 000 units in the same round → Alice 4 000 units, Bob 1 000 units, in the same coinbase as `kind: hash`. The finder does not take anyone else’s hash bonus.

Votes may raise, lower, or leave that unit at epoch end. **Votes cannot move the pot.**
**The unit is never 0.** `HASH_BONUS_NANOS_FLOOR = 1` is consensus (`HASH_UNIT_FLOOR=1`). A decrease vote at the floor is invalid (`unit_floor`). Enact cannot write 0; load and verify clamp any corrupted 0 back to 1.

## 3. The Reserve — stake, not a block mint

The Reserve is a Vortex dapp, not a third coinbase line.

- Deposit **π SHE** as **staked** SHE to unlock a vote for the current Vortex epoch (`EPOCH_DAYS`).
- Staked principal has a locked return at the **frozen `epochBps`** for that epoch only, paid by stake claims: one claim per π leaf per period (16 periods an epoch), each on its own transaction.
- After the epoch ends, withdraw the principal into Continuum. The withdraw pays the principal and the arrival part only (the period the lock arrived in, pro rata). Every other period is paid by its own stake claim, not by the withdraw.
- Vote: raise hash bonus +1 unit, lower −1 unit, or leave it. The pot schedule does not change.

Locked return: per π leaf and per period, `floor(PI_SHE_NANOS * epochBps * periodBlocks / (epochBlocks * 10000))`, each stake claim floored on its own, using the freeze for that epoch (`specs/law.md`, Reserve, has the arrival part and a vector). Mid-epoch `annualBps` observations are display-only.

## Who may draw on emissions

| Path | Mints SHE? |
|------|------------|
| Block pot (schedule) | yes, coinbase |
| Per-hash bonus (10⁻¹¹ SHE × proven units) | yes, coinbase, to each hasher |
| **The Reserve** (locked return on staked SHE, at the oracle's frozen rate) | **yes — the only dapp allowed to** |
| Any other Vortex dapp | **no.** |

## Oracle trust boundary

| Oracle MAY | Oracle MUST NOT |
|------------|-----------------|
| Propose observed bps (`annualBps`) within policy | Move block pot or pot schedule |
| Supply inputs to **epoch freeze** of `epochBps` | Mint mid-epoch at an unfrozen live knob |
| Fail closed to previous freeze / default on stale data | Silently invent rates with no attestation |
| Be replaced only via fingerprint/program rules | Accept unbounded jump, negative, or > max bps |

Freeze is consensus-checked: bounds `[0, 10000]` bps, no per-epoch step, max observation age 14d, no equivocating freeze for the same epoch index. The rate is floored at 0% so a lock never reduces principal. A bad feed cannot reorg blocks or steal the pot.

## What wallets show (Continuum)

```
Epoch N · pot P SHE (next P−0.01, floor 0.20)
Round: 0.00000000001 SHE × your hashes
Reserve: lock π SHE → a vote and a stake claim each period at the frozen epoch rate
```
