#!/bin/sh
# The wallet's native library: libshear_qr_wallet.so on Linux, shear_qr_wallet.dll on Windows
# (cross-built with TARGET=x86_64-pc-windows-gnu). Built with the lock file; nothing is fetched
# that the lock file does not name.
set -eu
cd "$(dirname "$0")"
# poly1305's AVX2 backend leaves AVX2 helpers that the x86-64 baseline scan cannot tie to its
# CPU check; a note is 392 bytes, so the portable backend costs nothing. The x86-64 baseline as
# for every shipped native.
export RUSTFLAGS="${RUSTFLAGS:--C target-cpu=x86-64} --cfg poly1305_force_soft"
if [ -n "${TARGET:-}" ]; then
  cargo build --release --locked --target "$TARGET" --target-dir target
else
  cargo build --release --locked --target-dir target
fi
