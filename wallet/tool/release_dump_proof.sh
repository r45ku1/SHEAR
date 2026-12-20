#!/usr/bin/env bash
# R107 release proof: the send-body dump (SHEAR_DUMP_SEND) is compiled out of
# AOT builds. test/r107_dump_send_release.dart is a program, not a flutter
# test: flutter test runs with asserts on, so the proof only means something
# compiled. This builds it with `dart compile exe` (product mode, asserts
# dropped), posts a send body to a loopback receiver with SHEAR_DUMP_SEND set,
# and fails when the receiver missed the body or the dump file was written.
# Run from wallet/. Env: OUT (log folder, default build/wallet-suite).
set -uo pipefail
OUT="${OUT:-build/wallet-suite}"
mkdir -p "$OUT"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
log="$OUT/r107_dump_send_release.log"
if ! dart compile exe test/r107_dump_send_release.dart -o "$work/r107_release" > "$log" 2>&1; then
  echo "::error::r107_dump_send_release.dart did not compile; see $log" >&2
  tail -20 "$log" >&2
  exit 1
fi
dump="$work/send-dump.bin"
SHEAR_DUMP_SEND="$dump" "$work/r107_release" >> "$log" 2>&1
rc=$?
if [ "$rc" != 0 ] || [ -e "$dump" ] || ! grep -q '^PASS body delivered dump path absent$' "$log"; then
  echo "::error::release build dumped the send body or missed it (rc=$rc); see $log" >&2
  grep -E '^(RECEIVER_OK|FAIL|PASS)' "$log" >&2
  exit 1
fi
grep -E '^(RECEIVER_OK|PASS)' "$log"
echo "r107 release proof: passed"
