#!/bin/bash
# Shear pool: the self-contained Linux x64 pack.
#
# Builds the two native modules against the pinned Node.js runtime's headers and the proof
# verifier with --locked, checks every native at the x86-64 baseline, stages exactly the files
# the pool loads (pool/pack/collect.mjs) with the runtime, the launcher, the unit, the deploy
# templates and the notices, and writes the reproducible .tar.gz and its .sha256, a .deb when
# dpkg-deb is on the builder and an Arch PKGBUILD into a staging folder in its work folder.
# pack_check.py checks the tarball there; only a pack that passes is moved into the pack folder
# and added to SHA256SUMS, so a refused pack leaves nothing there. It does not start the pool,
# tag, deploy or enable anything.
#
# Settings (all optional):
#   POOL_PACK_OUT        where the packs go (default release-out)
#   POOL_RUNTIME_CACHE   where the runtime tarball is kept (default dist/node-runtime)
#   POOL_OFFLINE=1       download nothing: the runtime tarball and the Binius64 tree must
#                        already be there (the tree at its pin, with its four patches)
#   POOL_JOBS            parallel build jobs (default 2)
#   BINIUS64_SRC         a mirror of the Binius64 repository (fetch-binius64.sh)
#   SOURCE_DATE_EPOCH    the time every archive member carries (default 1700000000)
#
# The paths a compiler writes into a binary are the builder's own: build from a neutral folder
# (the release builds use a private mount namespace) so the binaries name no home or box folder.
# pack_check.py refuses a pack that does.
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "${ROOT}"
JOBS="${POOL_JOBS:-2}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1700000000}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$JOBS}"
# cc on a builder can be clang, which does not find libstdc++. gcc, as scripts/randomx_build.sh.
export CC=gcc
export CXX=g++
# The x86-64 baseline for the Rust code too, whatever the builder's own settings say.
unset CARGO_ENCODED_RUSTFLAGS
export RUSTFLAGS="-C target-cpu=x86-64"
OUT="${POOL_PACK_OUT:-${ROOT}/release-out}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"

VERSION="$(python3 -c 'import json; print(json.load(open("package.json"))["version"])')"
NAME="shear-pool-${VERSION}-linux-x64"

# --- the pinned runtime (pool/pack/NODE-RUNTIME.json), unpacked afresh from the checked file ----
. pool/pack/runtime_pin.sh
pinned_runtime linux-x64
VER="${RUNTIME_VERSION}"
# A step whose output names the builder's folders (make echoes each command with its whole
# paths, cmake names its build folder, cargo the folder of each path crate) writes it to a log
# in the work folder, never to the screen. A step that fails stops the build: its log is kept in
# the checkout as release-logs/<build>/<step>.log, never in the pack folder, which holds the
# packs alone, and the build names it by that alone. Each build starts its own logs afresh, and
# takes away the .build-logs that older builds left in the pack folder.
LOGS_SHOWN=release-logs/linux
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
WORK="$(mktemp -d "${OUT}/.linux-build.XXXXXX")"
# The staged pack and its archives are made in the work folder, which goes on any exit.
STAGE="${WORK}/${NAME}"
SHIP="${WORK}/ship"
KEEP="${WORK}/clone-addons"
mkdir -p "${KEEP}" "${WORK}/runtime"
# The clone's own modules (built for this checkout, loaded by its tests) are set aside, so the
# pack builds its pair against the pinned runtime's headers; the clone's pair comes back on any exit.
ADDONS=(crypto/native/shearhash.node crypto/native/qr/hqc/shearhqc.node)
cleanup() {
  local a
  for a in "${ADDONS[@]}"; do
    rm -f "${a}"
    if [ -f "${KEEP}/$(basename "${a}")" ]; then mv -f "${KEEP}/$(basename "${a}")" "${a}"; fi
  done
  rm -rf "${WORK}"
}
trap cleanup EXIT
for a in "${ADDONS[@]}"; do
  if [ -f "${a}" ]; then mv -f "${a}" "${KEEP}/$(basename "${a}")"; fi
done
tar -xJf "${RUNTIME_FILE}" -C "${WORK}/runtime"
node_root="${WORK}/runtime/node-v${VER}-linux-x64"
test -f "${node_root}/include/node/node_api.h"
NODE="${node_root}/bin/node"
got="$("${NODE}" -v)"
if [ "${got}" != "v${VER}" ]; then
  echo "runtime node is ${got}, the pin is v${VER}" >&2
  exit 1
fi
# The pinned node is the one every step below runs (make's NODE_INC probe included).
export PATH="${node_root}/bin:${PATH}"
hash -r

# --- the pool's files -----------------------------------------------------------------------
# Before anything is built: a walk that reaches the test kit or an npm module stops here.
LIST="${WORK}/collect.txt"
"${NODE}" pool/pack/collect.mjs "${ROOT}" > "${LIST}"
want_addons=$'crypto/native/qr/hqc/shearhqc.node\ncrypto/native/shearhash.node'
if [ "$(awk -F'\t' '$1 == "addon" { print $2 }' "${LIST}" | LC_ALL=C sort)" != "${want_addons}" ]; then
  echo "collect.mjs names other native modules than the two this script builds:" >&2
  awk -F'\t' '$1 == "addon"' "${LIST}" >&2
  exit 1
fi

# --- the native modules, against the pinned headers -----------------------------------------
NODE_INC="${node_root}/include/node"
logged shearhash make --no-print-directory -C crypto/native shearhash.node NODE_INC="${NODE_INC}" -j"${JOBS}"
logged shearhqc make --no-print-directory -C crypto/native/qr/hqc shearhqc.node NODE_INC="${NODE_INC}"
python3 scripts/licenses/release_notices.py no-gcc-runtime crypto/native/shearhash.node crypto/native/qr/hqc/shearhqc.node

# --- the proof verifier ---------------------------------------------------------------------
. pool/pack/binius_tree.sh
binius_tree
VERIFIER_TARGET="crypto/native/qr/binius-spend/target"
# libgcc statically, as the native modules (pool/pack/static_libgcc.sh): for the verifier's own
# link alone, its proc-macros and build scripts being shared objects.
. pool/pack/static_libgcc.sh
STATIC_LIBGCC="$(static_libgcc "$(pwd)/${VERIFIER_TARGET}/static-libgcc")"
logged verifier cargo rustc --release --locked --bin shear-qr-binius-spend \
  --manifest-path crypto/native/qr/binius-spend/Cargo.toml \
  --target-dir "${VERIFIER_TARGET}" -- -L "native=${STATIC_LIBGCC}"
VERIFIER="${VERIFIER_TARGET}/release/shear-qr-binius-spend"
test -x "${VERIFIER}"
python3 scripts/licenses/release_notices.py no-gcc-runtime "${VERIFIER}"

# --- the x86-64 baseline, and the modules load in the pinned runtime ------------------------
python3 scripts/isa_scan.py crypto/randomx/build/librandomx.a \
  crypto/native/shearhash.node crypto/native/qr/hqc/shearhqc.node "${VERIFIER}"
"${NODE}" -e '
const r = require("module").createRequire(process.cwd() + "/package.json");
const h = r("./crypto/native/shearhash.node");
const q = r("./crypto/native/qr/hqc/shearhqc.node");
if (typeof h.hash !== "function" || typeof h.hashBatch !== "function" || typeof q.keygen !== "function") process.exit(1);
console.log("modules load:", h.backend());'

# --- the notices: the Rust crates of both lock files, Binius64 at its pin, and the rest -----
python3 scripts/licenses/notices.py pool-pack "${WORK}/THIRD_PARTY_NOTICES.txt" --target x86_64-unknown-linux-gnu

# --- stage exactly the pack's files ---------------------------------------------------------
rm -rf "${STAGE}"
mkdir -p "${STAGE}/runtime"
install -m 0755 "${NODE}" "${STAGE}/runtime/node"
printf 'v%s\n' "${VER}" > "${STAGE}/runtime/PIN"
. pool/pack/stage_common.sh
stage_listed "${LIST}" "${STAGE}" "${VERIFIER}" ""
stage_common "${STAGE}" "${WORK}/THIRD_PARTY_NOTICES.txt"
install -m 0755 pool/pack/shear-pool "${STAGE}/shear-pool"
install -m 0755 pool/pack/example.sh "${STAGE}/example.sh"
install -m 0644 deploy/shear-pool.service "${STAGE}/shear-pool.service"
install -D -m 0644 pool/pack/sysusers.d/shear-pool.conf "${STAGE}/sysusers.d/shear-pool.conf"
# The pack's own copy, never a Windows binary.
if [ "$(head -c 2 "${STAGE}/runtime/node")" = "MZ" ]; then
  echo "refusing a Windows runtime in the Linux pack" >&2
  exit 1
fi
# The staged tree walks to the same list: nothing the pool loads is left out.
"${NODE}" pool/pack/collect.mjs "${STAGE}" | grep -v '^bin	' > "${WORK}/staged.txt"
# cmp is quiet (it would print the work folder's path): the line said is a fixed one.
grep -v '^bin	' "${LIST}" | cmp -s - "${WORK}/staged.txt" || { echo "the staged tree does not walk to the pool's list of files" >&2; exit 1; }

# --- the archives in the staging folder, their check, then out ------------------------------
# An old pack of this name is removed first, so a refused pack leaves none behind.
rm -f "${OUT}/${NAME}.tar.gz" "${OUT}/${NAME}.tar.gz.sha256" "${OUT}"/shear-pool_*.deb "${OUT}/PKGBUILD"
python3 pool/pack/finish_pack.py linux "${STAGE}" "${SHIP}"
python3 pool/pack/pack_check.py check "${SHIP}/${NAME}.tar.gz" --work "${WORK}" --require-deny
python3 pool/pack/finish_pack.py put "${SHIP}" "${OUT}"
rm -rf "${STAGE}"
echo "wrote ${NAME}.tar.gz"
