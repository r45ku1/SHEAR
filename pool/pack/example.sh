#!/bin/sh
# An example start of the Shear mainnet pool from this pack. Copy it, change what you need, and
# run it: it sets the usual settings and starts ./shear-pool, the pack's launcher, which also
# names the proof verifier this pack carries. README.txt names every setting.
#
# Start the Sentinel node on this machine first, from the same release, with --own-peer
# 127.0.0.1. The pool dials it on its mainnet peer port, 30303.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

# The pool's own folders, which it refuses unless they are yours alone: in your home folder.
state="${HOME}/.shear-pool"
umask 077
mkdir -p "${state}/verify" "${state}/stats"
chmod 0700 "${state}" "${state}/verify" "${state}/stats"

export SHEAR_SENTINEL=127.0.0.1:30303
export SHEAR_STRATUM=3333
export SHEAR_STATS=127.0.0.1:8088
export SHEAR_VERIFY_DIR="${state}/verify"
export SHEAR_STATS_DIR="${state}/stats"

# Behind the TLS front (deploy/nginx-stratum-tls.conf), which tells the pool each miner's address:
# export SHEAR_STRATUM_PROXY=v1
# The host name the public reaches this pool at:
# export SHEAR_POOL_HOST=<your pool host name>
# A pool with a fee: 50, 100, 150 or 200 (hundredths of a percent), your claim-key tag (96 hex,
# from your wallet), and a folder kept as a wallet is kept:
# export SHEAR_FEE_BPS=100
# export SHEAR_FEE_TAG=<your claim-key tag>
# export SHEAR_FEE_DIR="${state}/fee"

exec "${here}/shear-pool" "$@"
