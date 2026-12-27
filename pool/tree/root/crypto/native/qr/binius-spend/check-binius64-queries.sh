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
# A refusal names the tree by its base name: its path is the builder's own, and goes nowhere
# a build prints. The file is read with its errors kept quiet for the same reason.
TREE=$(basename -- "$1")
no() { echo "$TREE: the query count patch is not applied ($1)" >&2; exit 1; }
[ -f "$PATCH" ] || no "no patch file beside this script"
[ -f "$FILE" ] || no "no crates/iop/src/fri/common.rs"
! grep -q '\.log2()' "$FILE" 2>/dev/null || no "a floating-point log2 is left"
[ "$(grep -c '^+[^+]' "$PATCH")" -gt 0 ] || no "the patch puts no line in"
grep '^+[^+]' "$PATCH" | sed 's/^+//' | while IFS= read -r line; do
  grep -qxF -- "$line" "$FILE" 2>/dev/null || no "missing: $line"
done
