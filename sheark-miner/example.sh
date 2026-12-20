#!/bin/sh
# Start the Shear pool on the developer book. Login is a worker name.
# The locks are Shear's Quantum-Immune Ledger Locks.
# To mine on it, from another terminal:
#   shear-k --network regtest --claim-key <shc1...> --pool 127.0.0.1:3333 --worker rig1 --max-fee 1
# --max-fee is the most a pool may take of each share you find, in percent (0, 0.5, 1, 1.5
# or 2). Without it the limit is 2, which no pool may go above, and the miner says what the
# pool takes as it starts. This pool takes none unless it is started with a fee.
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd -P) || exit 1
dir=$here
found=
while :; do
  if [ -f "$dir/pool/src/main.js" ]; then
    found=$dir
    break
  fi
  parent=$(CDPATH= cd -- "$dir/.." && pwd -P) || exit 1
  if [ "$parent" = "$dir" ]; then
    break
  fi
  dir=$parent
done
if [ -z "$found" ]; then
  echo "pool/src/main.js not found from $here" >&2
  exit 1
fi
cd "$found" || exit 1
SHEAR_NETWORK=shear-regtest-q1 SHEAR_STRATUM=3333 node pool/src/main.js
