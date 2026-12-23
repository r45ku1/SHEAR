#!/bin/sh
# Shear Sentinel: start a node of mainnet (shear-mainnet-q1) with the settings below.
#
#   1. Put the folder the node keeps its chain in between the quotes after DATADIR.
#   2. Save this file and run it:   ./example.sh
#
# Other nodes reach this one on port 30303 (mainnet), on every address of this machine; with
# --proxy, on this machine only (--listen names another address or port). WALLET_LISTEN is where
# wallets on this machine read the chain (mainnet port 44044); 0.0.0.0:44044 serves wallets
# on other machines too. ./shear-sentinel --help lists every option. Stop the node with Ctrl+C.

DATADIR="paste-your-data-folder-here"
WALLET_LISTEN="127.0.0.1:44044"

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
me=$(basename -- "$0")
case "$DATADIR" in
  paste-your*)
    echo "Open $me in a text editor and put the folder the node keeps its chain in, in DATADIR." >&2
    exit 2
    ;;
esac
exec "$here/shear-sentinel" --datadir "$DATADIR" --wallet-listen "$WALLET_LISTEN"
