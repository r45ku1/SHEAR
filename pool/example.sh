#!/bin/sh
# The Shear pool on mainnet (shear-mainnet-q1), started from this source tree with Node.js.
#
#   1. Start the pool's Shear Sentinel node of mainnet with --own-peer naming the address the
#      pool comes from (127.0.0.1 when both run on this machine).
#   2. Put that node's peer address between the quotes after SENTINEL, as host:port (mainnet
#      port 30303; 127.0.0.1:30303 when the node runs on this machine).
#   3. Put a private folder for the proof verifier's work files after VERIFY_DIR.
#   4. Save this file and run it:   ./example.sh
#
# VERIFIER names the proof verifier program (shear-qr-binius-spend) when it is not in this
# source tree. STRATUM is the port miners reach the pool on. src/main.js lists the other
# settings (a fee, the stats service, the seeds); pool/README.md tells how each is used.

SENTINEL="paste-your-sentinel-host-here:30303"
VERIFY_DIR="paste-your-verify-folder-here"
VERIFIER=""
STRATUM="3333"

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
me=$(basename -- "$0")
if [ ! -f "$here/src/main.js" ]; then
  echo "$me: src/main.js is not beside it; run the copy in the pool folder of the source tree." >&2
  exit 1
fi
case "$SENTINEL" in
  paste-your*)
    echo "Open $me in a text editor and put the peer address of the pool's Sentinel node in SENTINEL (host:port)." >&2
    exit 2
    ;;
esac
case "$VERIFY_DIR" in
  paste-your*)
    echo "Open $me in a text editor and put a private folder for the verifier's work files in VERIFY_DIR." >&2
    exit 2
    ;;
esac
cd "$here/.." || exit 1
SHEAR_NETWORK=shear-mainnet-q1
SHEAR_SENTINEL="$SENTINEL"
SHEAR_VERIFY_DIR="$VERIFY_DIR"
SHEAR_STRATUM="$STRATUM"
export SHEAR_NETWORK SHEAR_SENTINEL SHEAR_VERIFY_DIR SHEAR_STRATUM
if [ -n "$VERIFIER" ]; then
  SHEAR_QR_VERIFIER="$VERIFIER"
  export SHEAR_QR_VERIFIER
fi
exec node pool/src/main.js
