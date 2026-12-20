#!/bin/sh
# Example launch for Shear-Miner 1.1.
# Free to use: no miner fee (1.0 was the last build that took a cut).
# Sends this miner's own hashes/hashrate on each share. Does not wait for ACK per share.
# 1 hash = 1 tx. No pool is named here: put the pool's host:port in POOL.
# Replace YOUR_SHE1 in LOGIN and set THREADS to this box's CPUs.

POOL="paste-the-pool-host-here:port"
LOGIN="YOUR_SHE1.worker"
THREADS="8"

cd "$(dirname "$0")"
if [ ! -x ./Shear-Miner ]; then
  echo "Shear-Miner missing or not executable. Unpack Shear-Miner-1.1-linux.zip first."
  exit 1
fi
case "$POOL" in
  paste-the-pool*)
    echo "Open example.sh in a text editor and put the pool's host:port in POOL." >&2
    exit 2
    ;;
esac
case "$LOGIN" in
  YOUR_SHE1*)
    echo "Open example.sh in a text editor and replace YOUR_SHE1 in LOGIN." >&2
    exit 2
    ;;
esac
exec ./Shear-Miner --pool "$POOL" --user "$LOGIN" --threads "$THREADS"
