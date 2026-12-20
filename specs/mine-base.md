# Coinbase payout key binding (COINBASE_KEY=mine-base-v1)

Roadmap row R01a, with R29 folded in. Code: `crypto/mine_base.js`.

## Why

A coinbase row carries `dest20`, a label (`noteCommit`), an amount
commitment (`commit`) and `admitPub`, the key that spends the note.
`dest20` is the hash of an ed25519 key. The key's admit base `B` comes
from the spend seed under another tag, so nothing public links `dest20`
to `B`. Without this rule a block author could keep a payee's `dest20`
and label and put a key of their own on the row.

## The registry

`mineBase[dest20] = B` is consensus state. An entry is written once and
never changed. From height 1 every coinbase payee is in it.

## The certificate

A coinbase may carry `mineReg`, a list of 128-byte entries:

```
ownerPub (32)   ed25519, canonical, not of small order
B        (32)   ristretto255, canonical, not the identity
sig      (64)   ed25519 by ownerPub

dest20  = SHA256("shear-silent-v1" || ownerPub)[0:20]
message = "shear-mine-base-v1"
          || u32le(len(name)) || name     the book name, UTF-8
          || dest20 || B
```

There is no default name. The genesis is not in the message: a
certificate inside block 1 cannot name the hash of block 1, and a
certificate replayed on another book registers only the owner's own
base for the owner's own `dest20`.

The list is valid when every entry verifies for this book, the entries
are in strictly rising `dest20` order, and each `dest20`:

- is not yet in the registry,
- is not a fixed dest (below),
- is paid or credited in this block: it is the `dest20` of a coinbase
  row, or of an owed or fresh-credit row the block states.

## The row rule

For every coinbase row: `dest20` is 20 bytes and `admitPub` is 32 bytes.

- Fixed dest (the reserve-fee dest, the unclaimed finder dest, the
  pool-fee sink): `admitPub` is
  `hashToCurve(dest20 || noteCommit || commit)` on ristretto255 with the
  tag `shear-coinbase-sink-v1`. Nobody knows its scalar. A registry
  entry does not change this.
- Any other dest: `mineBase[dest20]` exists once this block's entries
  are applied, and `admitPub = mineBase[dest20] + delta*G`, where
  `delta` is the note delta of `specs/admit.md` over the row's
  `noteCommit`, `commit` and `kind`.

## Owed and credit rows

For every hash-bonus owed row and fresh-credit row the block states:
`dest20` is registered and the row's `admitBase` equals
`mineBase[dest20]`. A row for a fixed dest states no base.

## Verdict, digest and state

Any miss refuses the block with `coinbase_key`. The rule reads the
coinbase and the registry only, never a share batch, so a pruned block
is judged as it was live. It is judged before the coinbase root.

The coinbase digest takes the suffix `"minereg1" || u32le(count) ||
entries` when the list is not empty. `mineReg` is part of the compact
block and is never pruned.

Replay from block 1 rebuilds the registry from the `mineReg` entries.
A reorg removes the entries of the disconnected blocks. A node that
opens its book from a snapshot rebuilds the registry from the stored
blocks, which carry every `mineReg` list (it is never pruned); the
snapshot holds no registry of its own. There is no per-block registry
root.

## Not consensus

A pool checks a certificate at login and hands it to the template for a
dest that is not yet registered. A wallet mines to a dedicated one-time
dest, so the key a certificate publishes is never the identity spend
key, and counts a coinbase row as its own only when `admitPub` is the
key its own seed derives. That dest is a silent pay to the wallet's own
payment code with ephemeral key SHA256("shear-mine-dest-v1" || viewKey)
(the 32 view-key bytes), so the view key alone rebuilds it and a
watch-only wallet sees what it is paid; spending it and signing its
certificate need the spend seed. The miner-side template check is R37.
