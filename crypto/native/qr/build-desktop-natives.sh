#!/usr/bin/env bash
# The two natives a desktop wallet bundle carries from this folder: the wallet library
# (libshear_qr_wallet.so, shear_qr_wallet.dll) and the prover (shear-qr-binius-spend). The Linux
# and Windows CMake files install both into the bundle and stop the configure when either is
# missing, so every desktop build runs this first, before `flutter build linux` or `windows`.
#
# Linux, or Windows with the GNU toolchain (a MSYS2 or Git bash, gcc and binutils on PATH; set
# CARGO_BUILD_TARGET as the Windows workflows do and the files land where the CMake file looks).
#
# Each file is built with its symbols, scanned for code above the x86-64 baseline function by
# function (scripts/isa_scan.py needs the names), then stripped: a wallet ships no symbols. No
# file may load a GCC runtime that the user's machine might not have.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
PY="${PYTHON:-python3}"
command -v "$PY" >/dev/null 2>&1 || PY=python
STRIP_BIN="${STRIP:-strip}"
CC_BIN="${CC:-cc}"

TRIPLE="${CARGO_BUILD_TARGET:-$(rustc -vV | sed -n 's/^host: //p')}"
OUT="target${CARGO_BUILD_TARGET:+/$CARGO_BUILD_TARGET}/release"
case "$TRIPLE" in
  x86_64-*-windows-gnu) OS=windows; LIB="shear_qr_wallet.dll"; EXE="shear-qr-binius-spend.exe" ;;
  x86_64-*-linux-gnu) OS=linux; LIB="libshear_qr_wallet.so"; EXE="shear-qr-binius-spend" ;;
  *) echo "build-desktop-natives: no desktop wallet bundle for $TRIPLE" >&2; exit 1 ;;
esac

# Binius64 at the ruled pin, patched (128 bits, 48-byte digests, the x86-64 baseline).
sh "$HERE/binius-spend/fetch-binius64.sh"

unset CARGO_ENCODED_RUSTFLAGS CARGO_PROFILE_RELEASE_STRIP

if [ "$OS" = linux ]; then
  # rustc asks for -lgcc_s by name. A linker script of that name, first on the search path,
  # answers with the static unwinder, as crypto/native/build-linux-admit-so.sh does: no Linux
  # pack needs or ships libgcc_s.so.1 (docs/licensing-audit.md decision 4).
  EH="$("$CC_BIN" -print-file-name=libgcc_eh.a)"
  GCC_A="$("$CC_BIN" -print-libgcc-file-name)"
  for f in "$EH" "$GCC_A"; do
    case "$f" in
      /*) test -f "$f" || { echo "missing $f for $CC_BIN" >&2; exit 1; } ;;
      *) echo "$CC_BIN has no static libgcc ($f)" >&2; exit 1 ;;
    esac
  done
  SHIM="$HERE/wallet/target/static-libgcc"
  mkdir -p "$SHIM"
  printf 'INPUT(%s %s)\n' "$EH" "$GCC_A" > "$SHIM/libgcc_s.so"
  FLAGS="-C target-cpu=x86-64 -L native=$SHIM"
else
  # The environment's flags replace .cargo/config.toml's, so the Windows baseline is repeated
  # here: rustc's Windows targets turn SSE3 and CMPXCHG16B on by default.
  FLAGS="-C target-cpu=x86-64 -C target-feature=-sse3,-cmpxchg16b"
fi

BUILT_LIB="$HERE/wallet/$OUT/$LIB"
BUILT_EXE="$HERE/binius-spend/$OUT/$EXE"
# What an earlier run left here is stripped. Both go, so that cargo puts its own copies here
# again, with their names for the scan.
rm -f "$BUILT_LIB" "$BUILT_EXE"

(cd "$HERE/binius-spend" && RUSTFLAGS="$FLAGS" cargo build --release --locked)
RUSTFLAGS="$FLAGS" sh "$HERE/wallet/build.sh"

test -f "$BUILT_LIB"
test -f "$BUILT_EXE"

"$PY" "$REPO/scripts/isa_scan.py" "$BUILT_LIB" "$BUILT_EXE"
if [ "$OS" = linux ]; then
  "$PY" "$REPO/scripts/licenses/release_notices.py" no-gcc-runtime "$BUILT_LIB" "$BUILT_EXE"
else
  "$PY" "$REPO/scripts/licenses/release_notices.py" no-mingw-runtime "$BUILT_LIB" "$BUILT_EXE"
fi
# Stripped into a new file that takes the old one's place, never in place: the file cargo puts
# here is the same file as its own copy under deps/ (a hard link), and that copy must keep its
# names, or the next run would scan a stripped file and refuse it.
for f in "$BUILT_LIB" "$BUILT_EXE"; do
  "$STRIP_BIN" --strip-all -o "$f.stripped" "$f"
  mv -f "$f.stripped" "$f"
done
echo "desktop natives built, scanned and stripped: $LIB $EXE"
