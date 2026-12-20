# ShearK-Miner

ShearK-Miner builds shares for the Shear pool. The locks are Shear's Quantum-Immune Ledger Locks.

The entry is `sheark-miner/shear_mine.mjs`. It is given a job, the claim key's public tag, a tier, and a fee rate. It is not given the claim-key secret. Each share gets a new commitment and a new nonce. Before the share is sent, the miner writes that share's 32-byte secret into its own file, mode 0600, and flushes the file.

The fee is 0, 0.5, 1, 1.5, or 2 percent, which is 0, 50, 100, 150, or 200 basis points. A fee of zero uses a pool commitment of 48 zero bytes. Any other rate is the pool's to refuse.

On the developer book the job's hash mode is `dev`. Start the pool first, as `pool/README.md` describes, on `shear-regtest-q1`. Log in with one line:

```
{"worker":"rig1"}
```

The pool answers with one job. Public testnet pages carry this corner label: Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks).

The books are `shear-testnet-q1`, `shear-mainnet-q1`, and `shear-regtest-q1`. All three start, and `shear-mainnet-q1` is the default when no network is named.
