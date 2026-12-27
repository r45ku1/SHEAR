#!/bin/sh
# Checks that a Binius64 tree holds binius64-baseline.patch: its 128-bit field word compares and
# interleaves in SSE2 alone. Two things are asked of crates/field/src/arch/x86_64/m128.rs: none
# of the instructions the patch takes out is left, and every line the patch puts in is there,
# whole. fetch-binius64.sh runs it after it applies the patch; the Sentinel pack runs it on a
# tree it is handed (SENTINEL_OFFLINE=1), where nothing else says the patch was applied.
#   sh check-binius64-baseline.sh <binius64 tree>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
PATCH="$HERE/binius64-baseline.patch"
FILE="$1/crates/field/src/arch/x86_64/m128.rs"
# A refusal names the tree by its base name: its path is the builder's own, and goes nowhere
# a build prints. The file is read with its errors kept quiet for the same reason.
TREE=$(basename -- "$1")
no() { echo "$TREE: the baseline patch is not applied ($1)" >&2; exit 1; }
[ -f "$PATCH" ] || no "no patch file beside this script"
[ -f "$FILE" ] || no "no crates/field/src/arch/x86_64/m128.rs"
! grep -q '_mm_shuffle_epi8\|_mm_test_all_zeros' "$FILE" 2>/dev/null || no "an instruction above the x86-64 baseline is left"
[ "$(grep -c '^+[^+]' "$PATCH")" -gt 0 ] || no "the patch puts no line in"
grep '^+[^+]' "$PATCH" | sed 's/^+//' | while IFS= read -r line; do
  grep -qxF -- "$line" "$FILE" 2>/dev/null || no "missing: $line"
done
