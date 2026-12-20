#!/usr/bin/env bash
# Build the pinned libsodium.dll the Windows wallet ships beside
# shear_wallet.exe, from the tarball in wallet/android/libsodium.lock.json
# (the same 1.0.22 source as the Android libsodium.so). The tarball must match
# the pinned sha256; with minisign installed (or SHEAR_REQUIRE_MINISIGN=1) its
# signature must also verify against libsodium's published key.
#
# Runs in a POSIX shell on Windows (MSYS2, or Git Bash with a MinGW gcc) with
# a MinGW-w64 gcc: SHEAR_MINGW_GCC, else gcc on PATH. make is SHEAR_MAKE, else
# make, else mingw32-make. Built at the x86-64 baseline (lock "windows".cflags);
# libsodium's AVX2/AES-NI kernels are chosen at run time by its own cpuid
# checks. libgcc is linked statically, the PE timestamp is left out, and the
# DLL must import only Windows system DLLs. Built with the pinned gcc
# (lock "windows".gcc) the DLL must match dll_sha256_with_pinned_gcc; with
# another gcc that is a warning, as the Android build treats another NDK.
#
# Writes wallet/native/libsodium.dll and its record libsodium.dll.sha256
# (both gitignored); the Windows CMake installs it beside the executable. A
# matching existing build is reused.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
LOCK="$ROOT/wallet/android/libsodium.lock.json"
OUT="$ROOT/wallet/native/libsodium.dll"
CACHE="${SHEAR_LIBSODIUM_CACHE:-$ROOT/wallet/build/libsodium-windows}"
# The first Python that runs: on Windows python3 can be the Store stub.
PY=
for c in python3 python; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c 'pass' >/dev/null 2>&1; then PY="$(command -v "$c")"; break; fi
done
[[ -n "$PY" ]] || { echo "no working python3 or python" >&2; exit 1; }

lock() { "$PY" -c 'import json,sys; d=json.load(open(sys.argv[1])); v=eval("d"+sys.argv[2]); print("\n".join(v) if isinstance(v,list) else v)' "$LOCK" "$1"; }
VERSION="$(lock '["version"]')"
SHA256="$(lock '["sha256"]')"
PUBKEY="$(lock '["minisign_public_key"]')"
HOST="$(lock '["windows"]["host"]')"
WIN_CFLAGS="$(lock '["windows"]["cflags"]')"
WIN_LDFLAGS="$(lock '["windows"]["ldflags"]')"
GCC_PIN="$(lock '["windows"]["gcc"]')"
DLL_PIN="$(lock '["windows"]["dll_sha256_with_pinned_gcc"]')"
TARBALL="libsodium-$VERSION.tar.gz"

CC="${SHEAR_MINGW_GCC:-$(command -v gcc || true)}"
[[ -n "$CC" && -x "$CC" ]] || { echo "no MinGW gcc: set SHEAR_MINGW_GCC or put gcc on PATH" >&2; exit 1; }
"$CC" -dumpmachine | grep -q -- '-w64-mingw32$' || { echo "$CC is not a MinGW-w64 gcc ($("$CC" -dumpmachine))" >&2; exit 1; }
MAKE="${SHEAR_MAKE:-$(command -v make || command -v mingw32-make || true)}"
[[ -n "$MAKE" ]] || { echo "no make: set SHEAR_MAKE or install make" >&2; exit 1; }
# MSYS2's mingw64 (msvcrt) and ucrt64 gcc print the same --version line but
# link different C runtimes, so the identity names the runtime too.
CRT=msvcrt
if echo | "$CC" -dM -E - | grep -q '_UCRT'; then CRT=ucrt; fi
GCC_ID="$("$CC" --version | head -1 | tr -d '\r') $("$CC" -dumpmachine | tr -d '\r') $CRT"

record() {
  printf 'sha256 %s\nlibsodium %s\nsource_sha256 %s\ngcc %s\nhost %s\ncflags %s\nldflags %s\n' \
    "$(sha256sum "$1" | cut -d' ' -f1)" "$VERSION" "$SHA256" "$GCC_ID" "$HOST" "$WIN_CFLAGS" "$WIN_LDFLAGS"
}

if [[ -f "$OUT" && -f "$OUT.sha256" ]] && [[ "$(record "$OUT")" == "$(cat "$OUT.sha256")" ]]; then
  echo "libsodium $VERSION for Windows is current: $OUT"
  exit 0
fi

fetch() {
  mkdir -p "$CACHE"
  local dst="$CACHE/$TARBALL"
  if [[ ! -f "$dst" ]] || ! echo "$SHA256  $dst" | sha256sum -c --status; then
    rm -f "$dst"
    local ok=
    while read -r url; do
      if curl -fsSL --retry 3 -o "$dst.part" "$url"; then
        if echo "$SHA256  $dst.part" | sha256sum -c --status; then
          mv "$dst.part" "$dst"
          ok=1
          if command -v minisign >/dev/null 2>&1 || [[ "${SHEAR_REQUIRE_MINISIGN:-0}" == "1" ]]; then
            curl -fsSL --retry 3 -o "$dst.minisig" "$url.minisig"
          fi
          break
        fi
        echo "sha256 mismatch from $url; refusing it" >&2
      fi
      rm -f "$dst.part"
    done < <(lock '["urls"]' | tr -d '\r')
    [[ -n "$ok" ]] || { echo "could not fetch $TARBALL with sha256 $SHA256" >&2; exit 1; }
  fi
  echo "$SHA256  $dst" | sha256sum -c --status || { echo "cached $dst does not match the pin" >&2; exit 1; }
  if command -v minisign >/dev/null 2>&1; then
    [[ -f "$dst.minisig" ]] || curl -fsSL --retry 3 -o "$dst.minisig" "$(lock '["urls"][0]' | tr -d '\r').minisig"
    minisign -Vm "$dst" -x "$dst.minisig" -P "$PUBKEY" >/dev/null
    echo "minisign ok $TARBALL" >&2
  elif [[ "${SHEAR_REQUIRE_MINISIGN:-0}" == "1" ]]; then
    echo "SHEAR_REQUIRE_MINISIGN=1 but minisign is not installed" >&2
    exit 1
  fi
  echo "$dst"
}

SRC_TGZ="$(fetch | tail -1)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
tar -xzf "$SRC_TGZ" -C "$WORK"
SRC="$(find "$WORK" -mindepth 1 -maxdepth 1 -type d | head -1)"
(
  cd "$SRC"
  export CC
  # No build path in the DLL, so the same gcc gives the same bytes anywhere.
  export CFLAGS="$WIN_CFLAGS -ffile-prefix-map=$SRC=libsodium-$VERSION"
  export LDFLAGS="$WIN_LDFLAGS"
  export MAKE
  ./configure --build="$HOST" --host="$HOST" --disable-static --enable-shared \
    --disable-dependency-tracking >/dev/null
  # Native mingw32-make expands $(SHELL) to the full Windows path of the sh it
  # finds, unquoted, inside $(LIBTOOL): under a path with a space (Git
  # Bash's) every libtool call fails. sh by name is found on PATH instead.
  tool_arg=()
  case "$(basename "$MAKE")" in mingw32-make*) tool_arg=('LIBTOOL=sh $(top_builddir)/libtool') ;; esac
  "$MAKE" "${tool_arg[@]}" -j"$(nproc 2>/dev/null || echo 2)" -C src/libsodium >/dev/null
)
BUILT="$(find "$SRC/src/libsodium/.libs" -maxdepth 1 -name 'libsodium*.dll' | head -1)"
[[ -n "$BUILT" && -f "$BUILT" ]] || { echo "the build left no libsodium DLL" >&2; exit 1; }
grep -aq "$VERSION" "$BUILT" || { echo "built $(basename "$BUILT") does not report $VERSION" >&2; exit 1; }
# Every object the DLL is linked from, judged as a whole: baseline, except the
# kernels scripts/isa_scan.py names, each only what its cpuid pick covers.
# Object by object, because static names repeat across files (stream_ref is
# the reference code's and each SIMD kernel's).
export OBJDUMP="${OBJDUMP:-$(dirname "$CC")/objdump}"
mapfile -t OBJS < <(find "$SRC/src/libsodium" -path '*/.libs/*.o' | sort)
[[ ${#OBJS[@]} -gt 100 ]] || { echo "found only ${#OBJS[@]} libsodium objects to scan" >&2; exit 1; }
if ! scan_out="$("$PY" "$ROOT/scripts/isa_scan.py" "${OBJS[@]}" 2>&1)"; then
  grep -v ': ok$' <<<"$scan_out" >&2
  exit 1
fi
echo "isa_scan ok: ${#OBJS[@]} libsodium objects" >&2
# Only Windows system DLLs: no libgcc_s, libwinpthread or other MinGW runtime.
"$PY" "$ROOT/scripts/licenses/release_notices.py" no-mingw-runtime "$BUILT" >/dev/null
GOT="$(sha256sum "$BUILT" | cut -d' ' -f1)"
if [[ "$GCC_ID" == "$GCC_PIN" ]]; then
  if [[ "$GOT" != "$DLL_PIN" ]]; then
    echo "libsodium.dll is $GOT; gcc '$GCC_PIN' must reproduce $DLL_PIN" >&2
    exit 1
  fi
else
  echo "warning: libsodium.lock.json pins gcc '$GCC_PIN', building with '$GCC_ID' (sha256 $GOT)" >&2
fi
mkdir -p "$(dirname "$OUT")"
cp "$BUILT" "$OUT"
record "$OUT" > "$OUT.sha256"
echo "staged libsodium $VERSION (Windows, $GCC_ID) at $OUT"
