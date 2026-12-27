#!/bin/bash
# Shear pool: the macOS pack (darwin-arm64 or darwin-x64, the builder's own CPU).
#
# NOT RUN in this repository's builds: it needs a macOS runner (Xcode command line tools, cmake,
# git, python3, Rust). Nothing here has been built or tried on macOS yet; the first run on a
# macOS runner is its test. It does what build_linux.sh does with the macOS runtime from
# pool/pack/NODE-RUNTIME.json and macOS link lines (crypto/native/Makefile and the hqc Makefile
# have a Darwin branch), and writes shear-pool-<version>-darwin-<arch>.tar.gz, its .sha256 and
# SHA256SUMS, once pack_check.py has passed it. The binaries are not signed or notarised.
#
# Settings: POOL_PACK_OUT, POOL_RUNTIME_CACHE, POOL_OFFLINE, POOL_JOBS, BINIUS64_SRC and
# SOURCE_DATE_EPOCH, as build_linux.sh.
set -euo pipefail

[ "$(uname -s)" = "Darwin" ] || { echo "build_macos.sh runs on macOS only" >&2; exit 1; }
ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "${ROOT}"
JOBS="${POOL_JOBS:-2}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1700000000}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$JOBS}"
case "$(uname -m)" in
  arm64) ARCH=arm64 ;;
  x86_64) ARCH=x64; export RUSTFLAGS="-C target-cpu=x86-64" ;;
  *) echo "build_macos.sh: no pack for $(uname -m)" >&2; exit 1 ;;
esac
unset CARGO_ENCODED_RUSTFLAGS
OUT="${POOL_PACK_OUT:-${ROOT}/release-out}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"
VERSION="$(python3 -c 'import json; print(json.load(open("package.json"))["version"])')"
NAME="shear-pool-${VERSION}-darwin-${ARCH}"

. pool/pack/runtime_pin.sh
pinned_runtime "darwin-${ARCH}"
VER="${RUNTIME_VERSION}"
# A step whose output names the builder's folders (make echoes each command with its whole
# paths, cmake names its build folder, cargo the folder of each path crate) writes it to a log
# in the work folder, never to the screen. A step that fails stops the build: its log is kept in
# the checkout as release-logs/<build>/<step>.log, never in the pack folder, which holds the
# packs alone, and the build names it by that alone. Each build starts its own logs afresh, and
# takes away the .build-logs that older builds left in the pack folder.
LOGS_SHOWN=release-logs/macos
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
WORK="$(mktemp -d "${OUT}/.macos-build.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
# The staged pack is made in the work folder, which goes on any exit: a refused pack leaves
# no tree in OUT either.
STAGE="${WORK}/${NAME}"
tar -xzf "${RUNTIME_FILE}" -C "${WORK}"
node_root="${WORK}/node-v${VER}-darwin-${ARCH}"
NODE="${node_root}/bin/node"
[ "$("${NODE}" -v)" = "v${VER}" ] || { echo "the runtime is not v${VER}" >&2; exit 1; }
export PATH="${node_root}/bin:${PATH}"
NODE_INC="${node_root}/include/node"

LIST="${WORK}/collect.txt"
"${NODE}" pool/pack/collect.mjs "${ROOT}" > "${LIST}"
logged shearhash make --no-print-directory -C crypto/native shearhash.node NODE_INC="${NODE_INC}" CC=cc -j"${JOBS}"
logged shearhqc make --no-print-directory -C crypto/native/qr/hqc shearhqc.node NODE_INC="${NODE_INC}" CC=cc
. pool/pack/binius_tree.sh
binius_tree
logged verifier cargo build --release --locked --manifest-path crypto/native/qr/binius-spend/Cargo.toml \
  --target-dir crypto/native/qr/binius-spend/target
VERIFIER=crypto/native/qr/binius-spend/target/release/shear-qr-binius-spend
if [ "${ARCH}" = x64 ]; then
  python3 scripts/isa_scan.py crypto/native/shearhash.node crypto/native/qr/hqc/shearhqc.node "${VERIFIER}"
fi
python3 scripts/licenses/notices.py pool-pack "${WORK}/THIRD_PARTY_NOTICES.txt" \
  --target "$([ "${ARCH}" = arm64 ] && echo aarch64 || echo x86_64)-apple-darwin"

rm -rf "${STAGE}"
mkdir -p "${STAGE}/runtime"
install -m 0755 "${NODE}" "${STAGE}/runtime/node"
printf 'v%s\n' "${VER}" > "${STAGE}/runtime/PIN"
. pool/pack/stage_common.sh
stage_listed "${LIST}" "${STAGE}" "${VERIFIER}" ""
stage_common "${STAGE}" "${WORK}/THIRD_PARTY_NOTICES.txt"
install -m 0755 pool/pack/shear-pool "${STAGE}/shear-pool"
install -m 0755 pool/pack/example.sh "${STAGE}/example.sh"

# --- the archive, checked before it is put out ----------------------------------------------
# The archive is made in the work folder and checked there by pack_check.py with the
# operator's words (SHEAR_PACK_DENY), as the Linux and Windows builds check theirs; only a pack
# that passes is put in OUT, with its .sha256 and SHA256SUMS. A refused pack leaves none.
rm -f "${OUT}/${NAME}.tar.gz" "${OUT}/${NAME}.tar.gz.sha256"
python3 - "${STAGE}" "${WORK}" << 'PY'
import os, sys
sys.path.insert(0, os.path.join(os.getcwd(), "pool", "pack"))
import finish_pack as fp
stage, work = sys.argv[1], sys.argv[2]
fp.write_tar(stage, os.path.join(work, os.path.basename(stage) + ".tar.gz"))
PY
python3 pool/pack/pack_check.py check "${WORK}/${NAME}.tar.gz" --work "${WORK}" --require-deny
mv -f "${WORK}/${NAME}.tar.gz" "${OUT}/${NAME}.tar.gz"
python3 - "${OUT}/${NAME}.tar.gz" "${OUT}" << 'PY'
import os, sys
sys.path.insert(0, os.path.join(os.getcwd(), "pool", "pack"))
import finish_pack as fp
archive, out = sys.argv[1], sys.argv[2]
fp.write_sha256(archive)
fp.write_sums(out, [archive])
print("wrote", os.path.basename(archive))
PY
rm -rf "${STAGE}"
