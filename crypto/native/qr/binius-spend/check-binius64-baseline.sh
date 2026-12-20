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
no() { echo "$1: the baseline patch is not applied ($2)" >&2; exit 1; }
[ -f "$FILE" ] || no "$1" "no crates/field/src/arch/x86_64/m128.rs"
! grep -q '_mm_shuffle_epi8\|_mm_test_all_zeros' "$FILE" || no "$1" "an instruction above the x86-64 baseline is left"
[ "$(grep -c '^+[^+]' "$PATCH")" -gt 0 ] || no "$1" "the patch puts no line in"
grep '^+[^+]' "$PATCH" | sed 's/^+//' | while IFS= read -r line; do
  grep -qxF -- "$line" "$FILE" || { echo "$1: the baseline patch is not applied (missing: $line)" >&2; exit 1; }
done
