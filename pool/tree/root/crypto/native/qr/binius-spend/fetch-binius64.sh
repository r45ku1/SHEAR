#!/bin/sh
# Fetch Binius64 at the ruled pin into ../binius64-s128 and apply the four patches: the one-line
# patch that raises its query target from 96 to 128 bits (binius64-128bit.patch; the pin has no
# 128-bit revision), and the patch that lets its prover hold 48-byte digests
# (binius64-digest48.patch: the pin's buffer pool takes only elements whose size is a power of
# two, and the proof's trees are SHA-384, owner ruling C-888; such elements are not pooled),
# and the patch that keeps its 128-bit field word to SSE2 (binius64-baseline.patch: the pin
# compares and interleaves with SSE4.1 and SSSE3 instructions and asks the CPU nothing first;
# every shipped x86-64 native holds to the x86-64 baseline), and the patch that fixes the number
# of FRI test queries in a table (binius64-queries.patch, Owner ruling C-1184: the pin works it
# out in floating point with the platform's log2, so a rule every verifier must agree on rested
# on a maths library, and the Windows one's log2 is above the x86-64 baseline).
# Cargo.toml routes every Binius64 crate to that tree, so the prover cannot be built at 96 bits.
# Run once before `cargo build --release`. BINIUS64_SRC may name a mirror of the same repository.
set -eu
PIN=487127b4af96f5d0c0bf2c960fcd0c706ef13b11
HERE=$(cd "$(dirname "$0")" && pwd)
DIR="$HERE/../binius64-s128"
SRC=${BINIUS64_SRC:-https://github.com/binius-zk/binius64}
rm -rf "$DIR"
# git names a tree or a source it cannot use by its path (BINIUS64_SRC may name a mirror on this
# machine): its own words go, and the line said names no path.
git init -q "$DIR" >/dev/null 2>&1 || { echo "binius64: the tree could not be made" >&2; exit 1; }
git -C "$DIR" fetch -q --depth 1 "$SRC" "$PIN" 2>/dev/null || { echo "binius64: the pin could not be fetched" >&2; exit 1; }
git -C "$DIR" checkout -q FETCH_HEAD 2>/dev/null || { echo "binius64: the pin could not be checked out" >&2; exit 1; }
[ "$(git -C "$DIR" rev-parse HEAD)" = "$PIN" ] || { echo "binius64: not the pin" >&2; exit 1; }
# A patch is applied from its text, so that git names one that does not apply as <stdin>, and
# this script names it by its file name: no path of this machine is printed.
apply() {
  git -C "$DIR" apply < "$HERE/$1" 2>/dev/null || { echo "binius64: $1 does not apply" >&2; exit 1; }
}
apply binius64-128bit.patch
grep -q '^pub const SECURITY_BITS: usize = 128;$' "$DIR/crates/verifier/src/verify.rs" 2>/dev/null || { echo "binius64: patch not applied" >&2; exit 1; }
apply binius64-digest48.patch
[ "$(grep -c 'if !mem::size_of::<T>().is_power_of_two() || ' "$DIR/crates/alloc/src/buffer_pool.rs" 2>/dev/null)" = 2 ] || { echo "binius64: digest patch not applied" >&2; exit 1; }
apply binius64-baseline.patch
sh "$HERE/check-binius64-baseline.sh" "$DIR"
apply binius64-queries.patch
sh "$HERE/check-binius64-queries.sh" "$DIR"
echo "binius64 $PIN patched to 128 bits, 48-byte digests, the x86-64 baseline and the fixed query counts"
