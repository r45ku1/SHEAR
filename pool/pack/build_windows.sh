#!/bin/bash
# Shear pool: the self-contained Windows x64 pack, cross-built on Linux with MinGW-w64.
#
# The same layout as the Linux pack, with Windows names: runtime\node.exe from the pinned
# node-v<pin>-win-x64.zip (pool/pack/NODE-RUNTIME.json), runtime\PIN, the files collect.mjs
# lists, the two native modules built for Windows against the pinned headers,
# bin\shear-qr-binius-spend.exe, shear-pool.cmd and the notices. Writes
# shear-pool-<version>-win-x64.zip with its .sha256 into a staging folder in its work folder,
# checks it there with pack_check.py, and only then moves it into the pack folder and adds it to
# SHA256SUMS, so a refused pack leaves nothing there. The pack runs only on Windows; nothing
# here runs it.
#
# The builder needs: MinGW-w64 gcc and g++ (the posix thread model, with libstdc++.a and
# libwinpthread.a), its dlltool, cmake, git, python3, and the Rust target
# x86_64-pc-windows-gnu (rustup target add x86_64-pc-windows-gnu) with the Rust source
# component (rustup component add rust-src).
#
# Settings (all optional): POOL_PACK_OUT, POOL_RUNTIME_CACHE, POOL_OFFLINE, POOL_JOBS,
# BINIUS64_SRC, SOURCE_DATE_EPOCH as build_linux.sh, and
#   POOL_MINGW   the MinGW-w64 tool prefix (default x86_64-w64-mingw32)
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "${ROOT}"
JOBS="${POOL_JOBS:-2}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1700000000}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$JOBS}"
TARGET=x86_64-pc-windows-gnu
MINGW="${POOL_MINGW:-x86_64-w64-mingw32}"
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
# it is built from source under the same flags.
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
OUT="${POOL_PACK_OUT:-${ROOT}/release-out}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"

VERSION="$(python3 -c 'import json; print(json.load(open("package.json"))["version"])')"
NAME="shear-pool-${VERSION}-win-x64"
# A step whose output names the builder's folders (make echoes each command with its whole
# paths, cmake names its build folder, cargo the folder of each path crate) writes it to a log
# in the work folder, never to the screen. A step that fails stops the build: its log is kept in
# the checkout as release-logs/<build>/<step>.log, never in the pack folder, which holds the
# packs alone, and the build names it by that alone. Each build starts its own logs afresh, and
# takes away the .build-logs that older builds left in the pack folder.
LOGS_SHOWN=release-logs/windows
LOGS="${ROOT}/${LOGS_SHOWN}"
case "${OUT}/" in "${LOGS%/*}/"*) echo "the pack folder is in release-logs: name another" >&2; exit 1 ;; esac
case "${LOGS%/*}/" in "${OUT}/"*) echo "the pack folder holds release-logs: name another" >&2; exit 1 ;; esac
rm -rf "${LOGS}" "${OUT}/.build-logs"
logged() {
  local step="$1"
  shift
  echo "building ${step}"
  if ! "$@" > "${WORK}/${step}.log" 2>&1; then
    mkdir -p "${LOGS}"
    cp -f "${WORK}/${step}.log" "${LOGS}/${step}.log"
    echo "${step} failed: its output is in ${LOGS_SHOWN}/${step}.log in the checkout" >&2
    exit 1
  fi
}
WORK="$(mktemp -d "${OUT}/.win-build.XXXXXX")"
# The staged pack and its archive are made in the work folder, which goes on any exit.
STAGE="${WORK}/${NAME}"
SHIP="${WORK}/ship"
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
. pool/pack/runtime_pin.sh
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
"${NODE}" pool/pack/collect.mjs "${ROOT}" --exe > "${LIST}"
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
RX_WIN="${WORK}/randomx-win"
export RANDOMX_BUILD_DIR="${RX_WIN}"
CMAKE_CROSS="-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_C_COMPILER=${CC_WIN} -DCMAKE_CXX_COMPILER=${CXX_WIN}"
logged shearhash make --no-print-directory -C crypto/native shearhash.node OS=Windows_NT CC="${CC_WIN}" NODE_INC="${NODE_INC}" \
  RXLIB="${RX_WIN}/librandomx.a" CMAKE_GEN="${CMAKE_CROSS}" -j"${JOBS}"
mkdir -p "${WORK}/addons"
cp crypto/native/shearhash.node "${WORK}/addons/shearhash.node"

# --- shearhqc.node: the hqc Makefile has no Windows link line, so it is linked here ---------
HQC_TARGET="crypto/native/qr/hqc/target"
logged hqc-clean cargo clean --release --target "${TARGET}" --target-dir "${HQC_TARGET}" \
  --manifest-path crypto/native/qr/hqc/Cargo.toml -p shear-qr-hqc
# The system libraries the Rust standard library needs on this target, as rustc names them.
# As a static library alone: with the rlib also listed the whole-program pass does not run.
logged hqc-lib cargo rustc --release --locked --lib --crate-type staticlib --target "${TARGET}" --target-dir "${HQC_TARGET}" \
  --manifest-path crypto/native/qr/hqc/Cargo.toml -- --print native-static-libs
HQC_LIBS="$(sed -n 's/^note: native-static-libs: //p' "${WORK}/hqc-lib.log" | tail -n 1)"
[ -n "${HQC_LIBS}" ] || { echo "rustc did not name the native libraries of the HQC library" >&2; exit 1; }
logged shearhqc "${CC_WIN}" -march=x86-64 -mtune=generic -O2 -Wall -shared -I"${NODE_INC}" \
  -o "${WORK}/addons/shearhqc.node" crypto/native/qr/hqc/hqc_napi.c \
  "${HQC_TARGET}/${TARGET}/release/libshear_qr_hqc.a" crypto/native/win_node_import.a \
  ${HQC_LIBS} -static-libgcc -Wl,-Bstatic,--whole-archive -lwinpthread -Wl,--no-whole-archive,-Bdynamic

# --- the proof verifier ---------------------------------------------------------------------
. pool/pack/binius_tree.sh
binius_tree
VERIFIER_TARGET="crypto/native/qr/binius-spend/target"
logged verifier cargo build --release --locked --target "${TARGET}" \
  --manifest-path crypto/native/qr/binius-spend/Cargo.toml --target-dir "${VERIFIER_TARGET}"
VERIFIER="${VERIFIER_TARGET}/${TARGET}/release/shear-qr-binius-spend.exe"
test -f "${VERIFIER}"

# --- no MinGW runtime DLL is needed, and the code holds the x86-64 baseline -----------------
# Each binary is named from the folder it is in (the work folder, the checkout), as the Linux
# build names its own, so a binary refused is named with no path of this machine.
(cd "${WORK}" && python3 "${ROOT}/scripts/licenses/release_notices.py" no-mingw-runtime \
  addons/shearhash.node addons/shearhqc.node)
python3 scripts/licenses/release_notices.py no-mingw-runtime "${VERIFIER}"
python3 scripts/isa_scan.py "${RX_WIN}/librandomx.a" \
  "${WORK}/addons/shearhash.node" "${WORK}/addons/shearhqc.node" "${VERIFIER}"

# --- the notices for this target ------------------------------------------------------------
python3 scripts/licenses/notices.py pool-pack "${WORK}/THIRD_PARTY_NOTICES.txt" --target "${TARGET}"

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
. pool/pack/stage_common.sh
stage_listed "${LIST}" "${STAGE}" "${VERIFIER}" "${WORK}/addons"
stage_common "${STAGE}" "${WORK}/THIRD_PARTY_NOTICES.txt"
install -m 0644 pool/pack/shear-pool.cmd "${STAGE}/shear-pool.cmd"
install -m 0644 pool/pack/example.bat "${STAGE}/example.bat"
"${NODE}" pool/pack/collect.mjs "${STAGE}" --exe | grep -v '^bin	' > "${WORK}/staged.txt"
# cmp is quiet (it would print the work folder's path): the line said is a fixed one.
grep -v '^bin	' "${LIST}" | cmp -s - "${WORK}/staged.txt" || { echo "the staged tree does not walk to the pool's list of files" >&2; exit 1; }

# --- the zip in the staging folder, its check, then out -------------------------------------
# An old pack of this name is removed first, so a refused pack leaves none behind.
rm -f "${OUT}/${NAME}.zip" "${OUT}/${NAME}.zip.sha256"
python3 pool/pack/finish_pack.py windows "${STAGE}" "${SHIP}"
python3 pool/pack/pack_check.py check "${SHIP}/${NAME}.zip" --work "${WORK}" --require-deny
python3 pool/pack/finish_pack.py put "${SHIP}" "${OUT}"
rm -rf "${STAGE}"
echo "wrote ${NAME}.zip"
