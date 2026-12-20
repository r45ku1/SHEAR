#!/bin/bash
# Shear Sentinel: the self-contained Windows x64 pack, cross-built on Linux with MinGW-w64.
#
# The same layout as the Linux pack, with Windows names: runtime\node.exe from the pinned
# node-v<pin>-win-x64.zip (sentinel/pack/NODE-RUNTIME.json), runtime\PIN, the .js files
# collect.mjs lists, the two native modules built for Windows against the pinned headers,
# sentinel\bin\shear-qr-binius-spend.exe, the seeds, shear-sentinel.cmd, shear-k.cmd and the notices.
# Writes dist/sentinel-pack/shear-sentinel-<version>-win-x64.zip with its .sha256 and
# SHA256SUMS, then checks it with pack_check.py --contents-only. The pack can only be run on
# Windows; nothing here runs it.
#
# The builder needs: MinGW-w64 gcc and g++ (the posix thread model, with libstdc++.a and
# libwinpthread.a), its dlltool, cmake, git, python3, and the Rust target
# x86_64-pc-windows-gnu (rustup target add x86_64-pc-windows-gnu) with the Rust source
# component (rustup component add rust-src).
#
# Settings (all optional): SENTINEL_PACK_OUT, SENTINEL_RUNTIME_CACHE, SENTINEL_OFFLINE,
# SENTINEL_JOBS, BINIUS64_SRC, SOURCE_DATE_EPOCH as build_linux.sh, and
#   SENTINEL_MINGW   the MinGW-w64 tool prefix (default x86_64-w64-mingw32)
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "${ROOT}"
JOBS="${SENTINEL_JOBS:-2}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1700000000}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$JOBS}"
TARGET=x86_64-pc-windows-gnu
MINGW="${SENTINEL_MINGW:-x86_64-w64-mingw32}"
# The posix thread model where both are installed: RandomX and the Rust standard library use
# threads, and the static winpthreads archive comes with it.
pick() { if command -v "$1-posix" >/dev/null 2>&1; then echo "$1-posix"; else echo "$1"; fi; }
CC_WIN="$(pick "${MINGW}-gcc")"
CXX_WIN="$(pick "${MINGW}-g++")"
DLLTOOL="${MINGW}-dlltool"
for tool in "${CC_WIN}" "${CXX_WIN}" "${DLLTOOL}" cmake git python3 cargo rustup; do
  command -v "${tool}" >/dev/null 2>&1 || { echo "build_windows.sh needs ${tool}" >&2; exit 1; }
done
if ! rustup target list --installed | grep -x "${TARGET}" >/dev/null; then
  echo "the Rust target ${TARGET} is not installed: rustup target add ${TARGET}" >&2
  exit 1
fi
# The Rust flags for this target are in .cargo/config.toml alone (the x86-64 baseline, with the
# SSE3 and CMPXCHG16B the Windows targets turn on by default turned off); a RUSTFLAGS in the
# environment would replace them. The prebuilt standard library was compiled with both on, so
# it is built from source under the same flags, as the wallet's Windows builds do.
unset RUSTFLAGS CARGO_ENCODED_RUSTFLAGS
export RUSTC_BOOTSTRAP=1
export CARGO_UNSTABLE_BUILD_STD=std,core,alloc,compiler_builtins,panic_unwind
# With CMPXCHG16B off, core's Debug of its 128-bit atomics calls libatomic (__atomic_load_16).
# Nothing here uses a 128-bit atomic, so whole-program optimisation drops that code and the
# link needs no libatomic; a build that came to use one would fail at the link, by name.
export CARGO_PROFILE_RELEASE_LTO=fat
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1
if ! rustup component list --installed | grep -x rust-src >/dev/null; then
  echo "the Rust source component is not installed: rustup component add rust-src" >&2
  exit 1
fi
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER="${CC_WIN}"
export CC_x86_64_pc_windows_gnu="${CC_WIN}"
export CXX_x86_64_pc_windows_gnu="${CXX_WIN}"
export AR_x86_64_pc_windows_gnu="${MINGW}-ar"
OUT="${SENTINEL_PACK_OUT:-${ROOT}/dist/sentinel-pack}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"

VERSION="$(python3 -c 'import json; print(json.load(open("sentinel/package.json"))["version"])')"
NAME="shear-sentinel-${VERSION}-win-x64"
STAGE="${OUT}/${NAME}"
WORK="$(mktemp -d "${OUT}/.win-build.XXXXXX")"
KEEP="${WORK}/clone-addons"
mkdir -p "${KEEP}"
# crypto/native's Makefile writes shearhash.node (and its import library) beside the clone's
# own, so those are set aside and come back on any exit.
CLONE_FILES=(crypto/native/shearhash.node crypto/native/win_node_import.a)
cleanup() {
  local f
  for f in "${CLONE_FILES[@]}"; do
    rm -f "${f}"
    if [ -f "${KEEP}/$(basename "${f}")" ]; then mv -f "${KEEP}/$(basename "${f}")" "${f}"; fi
  done
  rm -rf "${WORK}"
}
trap cleanup EXIT
for f in "${CLONE_FILES[@]}"; do
  if [ -f "${f}" ]; then mv -f "${f}" "${KEEP}/$(basename "${f}")"; fi
done

# The Makefile's Windows steps call `python`; a Linux builder may have only python3.
mkdir -p "${WORK}/shim"
ln -s "$(command -v python3)" "${WORK}/shim/python"
export PATH="${WORK}/shim:${PATH}"

# --- the pinned runtimes: Windows for the pack, Linux for the headers and for collect.mjs ---
. sentinel/pack/runtime_pin.sh
pinned_runtime linux-x64
VER="${RUNTIME_VERSION}"
mkdir -p "${WORK}/linux"
tar -xJf "${RUNTIME_FILE}" -C "${WORK}/linux"
node_root="${WORK}/linux/node-v${VER}-linux-x64"
NODE="${node_root}/bin/node"
NODE_INC="${node_root}/include/node"
test -f "${NODE_INC}/node_api.h"
[ "$("${NODE}" -v)" = "v${VER}" ] || { echo "the Linux runtime is not v${VER}" >&2; exit 1; }
pinned_runtime win-x64
WIN_ZIP="${RUNTIME_FILE}"
[ "${RUNTIME_VERSION}" = "${VER}" ] || { echo "the two runtime pins differ" >&2; exit 1; }

LIST="${WORK}/collect.txt"
"${NODE}" sentinel/pack/collect.mjs "${ROOT}" --exe > "${LIST}"
want_addons=$'crypto/native/qr/hqc/shearhqc.node\ncrypto/native/shearhash.node'
if [ "$(awk -F'\t' '$1 == "addon" { print $2 }' "${LIST}" | LC_ALL=C sort)" != "${want_addons}" ]; then
  echo "collect.mjs names other native modules than the two this script builds:" >&2
  awk -F'\t' '$1 == "addon"' "${LIST}" >&2
  exit 1
fi

# --- N-API from node.exe: the import library the Windows link lines take ------------------
"${DLLTOOL}" -d crypto/native/win_node_import.def -l crypto/native/win_node_import.a -D node.exe

# --- shearhash.node: crypto/native/Makefile's Windows branch, with the MinGW tools ---------
# RandomX for Windows in its own build folder, so the clone's Linux archive is untouched.
RX_WIN="${OUT}/.randomx-win"
export RANDOMX_BUILD_DIR="${RX_WIN}"
CMAKE_CROSS="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_C_COMPILER=${CC_WIN} -DCMAKE_CXX_COMPILER=${CXX_WIN}"
make -C crypto/native shearhash.node OS=Windows_NT CC="${CC_WIN}" NODE_INC="${NODE_INC}" \
  RXLIB="${RX_WIN}/librandomx.a" CMAKE_GEN="${CMAKE_CROSS}" -j"${JOBS}"
cp crypto/native/shearhash.node "${WORK}/shearhash.node"

# --- shearhqc.node: the hqc Makefile has no Windows link line, so it is linked here ---------
HQC_TARGET="crypto/native/qr/hqc/target"
cargo clean --release --target "${TARGET}" --target-dir "${HQC_TARGET}" \
  --manifest-path crypto/native/qr/hqc/Cargo.toml -p shear-qr-hqc
# The system libraries the Rust standard library needs on this target, as rustc names them.
# As a static library alone: with the rlib also listed the whole-program pass does not run.
HQC_LIBS="$(cargo rustc --release --locked --lib --crate-type staticlib --target "${TARGET}" --target-dir "${HQC_TARGET}" \
  --manifest-path crypto/native/qr/hqc/Cargo.toml -- --print native-static-libs 2>&1 \
  | sed -n 's/^note: native-static-libs: //p' | tail -n 1)"
[ -n "${HQC_LIBS}" ] || { echo "rustc did not name the native libraries of the HQC library" >&2; exit 1; }
"${CC_WIN}" -march=x86-64 -mtune=generic -O2 -Wall -shared -I"${NODE_INC}" \
  -o "${WORK}/shearhqc.node" crypto/native/qr/hqc/hqc_napi.c \
  "${HQC_TARGET}/${TARGET}/release/libshear_qr_hqc.a" crypto/native/win_node_import.a \
  ${HQC_LIBS} -static-libgcc -Wl,-Bstatic,--whole-archive -lwinpthread -Wl,--no-whole-archive,-Bdynamic

# --- the proof verifier ---------------------------------------------------------------------
BINIUS_PIN="$(sed -n 's/^PIN=//p' crypto/native/qr/binius-spend/fetch-binius64.sh)"
BINIUS_TREE="crypto/native/qr/binius64-s128"
if [ "${SENTINEL_OFFLINE:-}" = "1" ]; then
  [ "$(git -C "${BINIUS_TREE}" rev-parse HEAD 2>/dev/null)" = "${BINIUS_PIN}" ] \
    || { echo "SENTINEL_OFFLINE=1 and ${BINIUS_TREE} is not at the pin ${BINIUS_PIN}" >&2; exit 1; }
  grep -q '^pub const SECURITY_BITS: usize = 128;$' "${BINIUS_TREE}/crates/verifier/src/verify.rs" \
    || { echo "${BINIUS_TREE}: the 128-bit patch is not applied" >&2; exit 1; }
  [ "$(grep -c 'if !mem::size_of::<T>().is_power_of_two() || ' "${BINIUS_TREE}/crates/alloc/src/buffer_pool.rs")" = 2 ] \
    || { echo "${BINIUS_TREE}: the digest patch is not applied" >&2; exit 1; }
  sh crypto/native/qr/binius-spend/check-binius64-queries.sh "${BINIUS_TREE}"
  sh crypto/native/qr/binius-spend/check-binius64-baseline.sh "${BINIUS_TREE}"
else
  sh crypto/native/qr/binius-spend/fetch-binius64.sh
fi
VERIFIER_TARGET="crypto/native/qr/binius-spend/target"
cargo build --release --locked --target "${TARGET}" \
  --manifest-path crypto/native/qr/binius-spend/Cargo.toml --target-dir "${VERIFIER_TARGET}"
VERIFIER="${VERIFIER_TARGET}/${TARGET}/release/shear-qr-binius-spend.exe"
test -f "${VERIFIER}"

# --- no MinGW runtime DLL is needed, and the code holds the x86-64 baseline -----------------
python3 scripts/licenses/release_notices.py no-mingw-runtime \
  "${WORK}/shearhash.node" "${WORK}/shearhqc.node" "${VERIFIER}"
python3 scripts/isa_scan.py "${RX_WIN}/librandomx.a" \
  "${WORK}/shearhash.node" "${WORK}/shearhqc.node" "${VERIFIER}"

# --- the notices for this target ------------------------------------------------------------
python3 scripts/licenses/notices.py sentinel-pack "${WORK}/THIRD_PARTY_NOTICES.txt" --target "${TARGET}"

# --- stage ----------------------------------------------------------------------------------
rm -rf "${STAGE}"
mkdir -p "${STAGE}/runtime"
python3 - "${WIN_ZIP}" "node-v${VER}-win-x64/node.exe" "${STAGE}/runtime/node.exe" << 'PY'
import shutil, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z, z.open(sys.argv[2]) as src, open(sys.argv[3], "wb") as dst:
    shutil.copyfileobj(src, dst)
PY
chmod 0755 "${STAGE}/runtime/node.exe"
[ "$(head -c 2 "${STAGE}/runtime/node.exe")" = "MZ" ] || { echo "runtime/node.exe is not a Windows program" >&2; exit 1; }
printf 'v%s\r\n' "${VER}" > "${STAGE}/runtime/PIN"
while IFS=$'\t' read -r kind path; do
  case "${kind}" in
    js|data) install -D -m 0644 "${path}" "${STAGE}/${path}" ;;
    addon) install -D -m 0755 "${WORK}/$(basename "${path}")" "${STAGE}/${path}" ;;
    bin) install -D -m 0755 "${VERIFIER}" "${STAGE}/${path}" ;;
    *) echo "collect.mjs: unknown kind ${kind}" >&2; exit 1 ;;
  esac
done < "${LIST}"
install -m 0644 sentinel/pack/shear-sentinel.cmd "${STAGE}/shear-sentinel.cmd"
install -m 0644 sentinel/pack/shear-k.cmd "${STAGE}/shear-k.cmd"
install -m 0644 sentinel/pack/example.bat "${STAGE}/example.bat"
install -m 0644 sheark-miner/pack/quill/example.bat "${STAGE}/example-miner.bat"
install -m 0644 LICENSE "${STAGE}/LICENSE"
install -m 0644 "${WORK}/THIRD_PARTY_NOTICES.txt" "${STAGE}/THIRD_PARTY_NOTICES.txt"
install -m 0644 sentinel/pack/DEPENDENCIES.md "${STAGE}/DEPENDENCIES.md"
install -m 0644 sentinel/pack/README.txt "${STAGE}/README.txt"

# --- the zip, then its contents check -------------------------------------------------------
WIN_OUT="${OUT}/windows"
rm -rf "${WIN_OUT}"
python3 sentinel/pack/finish_pack.py windows "${STAGE}" "${WIN_OUT}"
python3 sentinel/pack/pack_check.py "${WIN_OUT}/${NAME}.zip" --work "${OUT}" --contents-only
echo "wrote ${WIN_OUT}"
