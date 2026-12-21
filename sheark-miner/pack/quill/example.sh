#!/bin/sh
# ShearK-Miner: start mining on a Shear pool, on mainnet (shear-mainnet-q1).
#
#   1. Open your wallet's Flux tab. It shows your claim tag and your worker tag.
#   2. Put the claim tag between the quotes after CLAIM_KEY. It starts with shc1 and is
#      87 characters long. What you mine is claimed by that wallet, and by nobody else.
#   3. Put the worker tag between the quotes after WORKER (in Flux: Generate worker tag).
#      Your wallet finds your miner at the pool by it. It is a random name and holds no key;
#      the pool is told that name and nothing else of you.
#   4. Put the pool's host between the quotes after POOL, in place of paste-the-pool-host-here.
#      Keep :3334, the pool's port for miners. The miner connects with TLS (--tls, below), the
#      pool's certificate checked, on whatever port is put here: never in the clear.
#   5. Save this file and run it.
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
POOL="paste-the-pool-host-here:3334"

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
me=$(basename -- "$0")
case "$CLAIM_KEY" in
  shc1-paste*)
    echo "Open $me in a text editor and put your wallet's claim tag (shc1...) in CLAIM_KEY." >&2
    exit 2
    ;;
esac
case "$WORKER" in
  paste-your*)
    echo "Open $me in a text editor and put your wallet's worker tag in WORKER." >&2
    exit 2
    ;;
esac
case "$POOL" in
  paste-the-pool*)
    echo "Open $me in a text editor and put the pool's host in POOL (host:3334)." >&2
    exit 2
    ;;
esac
if [ -n "$PICKUP_KEY" ]; then
  exec "$here/shear-k" --pool "$POOL" --tls --claim-key "$CLAIM_KEY" --worker "$WORKER" --pickup-key "$PICKUP_KEY"
fi
exec "$here/shear-k" --pool "$POOL" --tls --claim-key "$CLAIM_KEY" --worker "$WORKER"
