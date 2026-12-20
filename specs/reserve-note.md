# Reserve notes (shear-testnet-v3)

The Reserve stays a complete product surface. Privacy-class may wrap the vault as a confidential note. It does not delete the vault.

- Program: `shear-reserve-v1`. Exactly one stable vault note per identity (`shear-reserve-v1` root, height 0).
- Kinds: `lock`, `vote`, `withdraw` (amount-bound mint only). `wrapMintForbidden`. Third-party vortice cannot mint SHE.
- Locked return: per π leaf and per period, a stake claim (kind `reward-claim`) mints `floor(PI_SHE_NANOS * epochBps * periodBlocks / (epochBlocks * 10000))` on its own transaction; an epoch (4 days testnet / 150 days mainnet) is 16 periods, and the period a lock arrives in is paid pro rata inside the withdraw. Idle (a lock made in the last 1 testnet day / 28 mainnet days of the epoch) has none and can still vote.
- `epochBps` is fixed at the genesis plain average until the oracle activation height. After that, it is the plain average of the 3b per-bank medians over the report window. There is no per-epoch step and no aggregate cap. The rate is floored at 0% so a lock never reduces principal. A vote does not set it. A single-miner `observe` is rejected. verifyBlock does not read `reserve/latest.json` or a local snapshot. Templates do not pre-fill reports.
- Banks, in order: FED, BOE, ECB, BOJ, BOC, RBA, RBNZ, SNB, RIKSBANK, NORGES, DNBANK, BOK, BOI, CNB. Each rate is the official base rate in tenths of a basis point (Fed: target-range median; ECB: median of deposit facility and main refinancing rate). The freeze is a plain average of every in-range tenth: negatives keep their sign, half-up the sum by the count, then half-up to whole bps, then floor at 0. This bundle is 281 bps. At least 10 of the 14 sources must be in range (−1%..+100%, −1000..+100000 tenths) or the previous epoch bps is kept. A substituted tenth is not this release's bundle.
- Live fetches of central-bank websites are not consensus. Nodes cannot be required to observe the same page. A new official rate enters only when a consensus release replaces the attested integers and the fingerprint root.
- Wrong amount = `mint_amount`. Vote cannot set `liveHashBonusNanos < 1`. The pot and its schedule (1 SHE in epoch 0, 0.01 SHE less each epoch, floor 0.2 SHE) are not on the ballot.
- Portal check at admit. Openings local-only; stripped before chain.bin / P2P / public RPC.
- EVM `Reserve.sol` + gate remain. Levy cap 0.001 SHE. All of a block's transaction fees go to that block's miners. None is a vault fee share.
- Wallet Vortex hosts The Reserve. APIs `/api/vault/reserve` stay.
