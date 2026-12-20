# Mainnet

Mainnet is `shear-mainnet-q1`, a network of Shear's Quantum-Immune Ledger Locks, on a pinned genesis. A send uses a live ADMITv3 proof.

- Mainnet network: `shear-mainnet-q1`. The public testnet `shear-testnet-q1` stays beside it, and `shear-regtest-q1` is the developer network.
- The Sentinel node, the pool, the Continuum wallet and ShearK-Miner join mainnet when no network is named.
- The genesis is pinned in `crypto/qr/params.js`. It moves only with Raskul's sign-off on the mainnet pins.
- Premine: 0 SHE. The mainnet genesis block holds nothing, and the ledger opens empty. The testnet genesis holds 144,000 SHE for its faucet.
- Starting difficulty: 17 bits. A claim has 26 slots.
- A vote hides its lock size: a 5.17 SHE lock has 2 anonymous ballot tags, a π SHE lock has 1.
- Ports: a mainnet node listens for other nodes on 30303 and serves wallets on 44044. A testnet node uses 2690 and 2974.

## User funds (Continuum 0.72)

The v12 books use the coinbase rule their pool builds:

- Pot after the 1% fee is sealed to the hasher dests that proved the share batch.
- Hash bonus is sealed to those same hasher dests. It is not custodial.
- The pool dest receives only the 1% fee.
- A spend of a miner note verifies only when the spend key commits to that dest. The pool operator key does not.
- Historical testnet blocks that sealed the pot to the pool still verify. New jobs do not build that shape.

`node/tests/test_pot_prop.js` is the check (`miner pot and hash notes are spendable only by the miner key`).

A Sentinel node keeps each network in its own folder, so a mainnet chain never mixes with a testnet one. This repository, https://git.shear.digital/russell/SHEAR, is the source of the mainnet programs; the testnet runs the same programs on `shear-testnet-q1`.
