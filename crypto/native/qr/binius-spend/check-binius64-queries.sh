#!/bin/sh
# Checks that a Binius64 tree holds binius64-queries.patch (Owner ruling C-1184): the number of
# FRI test queries is the fixed table, not the floating-point formula. Two things are asked of
# crates/iop/src/fri/common.rs: no floating-point log2 is left, and every line the patch puts
# in is there, whole. fetch-binius64.sh runs it after it applies the patch; the Sentinel packs
# run it on a tree they are handed (SENTINEL_OFFLINE=1), where nothing else says the patch was
# applied.
#   sh check-binius64-queries.sh <binius64 tree>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
PATCH="$HERE/binius64-queries.patch"
FILE="$1/crates/iop/src/fri/common.rs"
no() { echo "$1: the query count patch is not applied ($2)" >&2; exit 1; }
[ -f "$FILE" ] || no "$1" "no crates/iop/src/fri/common.rs"
! grep -q '\.log2()' "$FILE" || no "$1" "a floating-point log2 is left"
[ "$(grep -c '^+[^+]' "$PATCH")" -gt 0 ] || no "$1" "the patch puts no line in"
grep '^+[^+]' "$PATCH" | sed 's/^+//' | while IFS= read -r line; do
  grep -qxF -- "$line" "$FILE" || { echo "$1: the query count patch is not applied (missing: $line)" >&2; exit 1; }
done
