#!/bin/sh
# ShearK-Miner: start mining on the Shear public testnet pool.
#
#   1. Open your wallet's Flux tab. It shows your claim tag and your worker tag.
#   2. Put the claim tag between the quotes after CLAIM_KEY. It starts with shc1 and is
#      87 characters long. What you mine is claimed by that wallet, and by nobody else.
#   3. Put the worker tag between the quotes after WORKER (in Flux: Generate worker tag).
#      Your wallet finds your miner at the pool by it. It is a random name and holds no key;
#      the pool is told that name and nothing else of you.
#   4. Save this file and run it:   ./example.sh
#
# PICKUP_KEY is optional. It is your wallet's pickup key (it starts with shp1). With it, each
# share's secret is also left at the pool, sealed so that only your wallet opens it, and your
# wallet fetches it by itself. Without it, your wallet reads the shares file on this machine.
#
# The miner says what the pool takes of each share as it starts. It never mines on a pool
# that takes more than 2 percent. For a lower limit, add  --max-fee 0  (or 0.5, 1, 1.5) to
# the two shear-k lines at the end.
#
# The miner keeps the secret of every share it finds in a file in your data folder before it
# sends the share. Your wallet needs it to claim. Keep it, and keep it private.

CLAIM_KEY="shc1-paste-your-claim-tag-here"
WORKER="paste-your-worker-tag-here"
PICKUP_KEY=""
POOL="pool.shear.digital:443"

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
case "$CLAIM_KEY" in
  shc1-paste*)
    echo "Open example.sh in a text editor and put your wallet's claim tag (shc1...) in CLAIM_KEY." >&2
    exit 2
    ;;
esac
case "$WORKER" in
  paste-your*)
    echo "Open example.sh in a text editor and put your wallet's worker tag in WORKER." >&2
    exit 2
    ;;
esac
if [ -n "$PICKUP_KEY" ]; then
  exec "$here/shear-k" --network testnet --pool "$POOL" --claim-key "$CLAIM_KEY" --worker "$WORKER" --pickup-key "$PICKUP_KEY"
fi
exec "$here/shear-k" --network testnet --pool "$POOL" --claim-key "$CLAIM_KEY" --worker "$WORKER"
