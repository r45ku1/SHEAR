#!/usr/bin/env bash
# Cross-compile the wallet's prover, the Binius64 program of this folder, for Android arm64-v8a
# and stage it where the Flutter Gradle build packages jniLibs, as libshear_qr_prover.so (the file
# is gitignored). It is a program, not a library: Android lets an app run a program only from its
# native library folder, so it is carried there under a library's name and the wallet starts it
# as a separate process (wallet/lib/qr/qr_prover.dart). Built with the lock file and NDK r27d,
# API 29, like the wallet library. Needs the patched Binius64 tree: sh fetch-binius64.sh first.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../../.." && pwd)"
OUT="$ROOT/wallet/android/app/src/main/jniLibs/arm64-v8a"
API="${SHEAR_ANDROID_API:-29}"

if [[ -z "${ANDROID_NDK_HOME:-}" && -n "${ANDROID_NDK_ROOT:-}" ]]; then
  ANDROID_NDK_HOME="$ANDROID_NDK_ROOT"
fi
if [[ -z "${ANDROID_SDK_ROOT:-}" && -n "${ANDROID_HOME:-}" ]]; then
  ANDROID_SDK_ROOT="$ANDROID_HOME"
fi
if [[ -z "${ANDROID_SDK_ROOT:-}" && -f "$ROOT/wallet/android/local.properties" ]]; then
  ANDROID_SDK_ROOT="$(grep '^sdk.dir=' "$ROOT/wallet/android/local.properties" | head -1 | cut -d= -f2- | tr -d '\r' || true)"
fi
if [[ -z "${ANDROID_NDK_HOME:-}" && -n "${ANDROID_SDK_ROOT:-}" && -d "$ANDROID_SDK_ROOT/ndk" ]]; then
  ANDROID_NDK_HOME="$(find "$ANDROID_SDK_ROOT/ndk" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)"
fi
# The NDK is the pinned one unless another is named.
SHEAR_NDK_PIN="${SHEAR_NDK_PIN:-r27d}"
if [[ -n "${SHEAR_NDK_PIN:-}" ]]; then
  NDK_REL="$(awk '/^Pkg.ReleaseName/{print $3}' "${ANDROID_NDK_HOME:-}/source.properties" 2>/dev/null || true)"
  if [[ "$NDK_REL" != "$SHEAR_NDK_PIN" ]]; then
    echo "NDK pin is ${SHEAR_NDK_PIN}, found ${NDK_REL:-nothing} at ${ANDROID_NDK_HOME:-unset}" >&2
    exit 1
  fi
fi
if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "$ANDROID_NDK_HOME" ]]; then
  echo "ANDROID_NDK_HOME is not set and no NDK was found under ANDROID_HOME." >&2
  exit 1
fi

PREBUILT="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -mindepth 1 -maxdepth 1 -type d | head -1)"
LINKER="$PREBUILT/bin/aarch64-linux-android${API}-clang"
if [[ ! -x "$LINKER" ]]; then
  echo "NDK llvm prebuilt is missing aarch64-linux-android${API}-clang under $ANDROID_NDK_HOME" >&2
  exit 1
fi
export PATH="$PREBUILT/bin:$PATH"
export CC_aarch64_linux_android="$LINKER"
export AR_aarch64_linux_android="$PREBUILT/bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$LINKER"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_AR="$PREBUILT/bin/llvm-ar"
# 16 KiB ELF alignment so the file loads on Android 15 and later.
export RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384"

if [[ ! -d "$HERE/../binius64-s128" ]]; then
  echo "the patched Binius64 tree is missing: run sh fetch-binius64.sh in $HERE first" >&2
  exit 1
fi
# What a wallet ships carries no symbols. Set here, not in the release profile: the Sentinel
# pack's scan of the same prover reads function names.
export CARGO_PROFILE_RELEASE_STRIP=symbols
cd "$HERE"
cargo build --release --locked --target aarch64-linux-android
mkdir -p "$OUT"
cp target/aarch64-linux-android/release/shear-qr-binius-spend "$OUT/libshear_qr_prover.so"
echo "staged $OUT/libshear_qr_prover.so"
