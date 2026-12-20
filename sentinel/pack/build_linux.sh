#!/bin/bash
# Shear Sentinel: the self-contained Linux x64 pack.
#
# Builds the two native modules against the pinned Node.js runtime's headers, the proof verifier
# with --locked, checks every native at the x86-64 baseline, stages exactly the files the
# program loads (sentinel/pack/collect.mjs) with the runtime, the launcher, the unit and the
# notices, and writes dist/sentinel-pack/: the reproducible .tar.gz and its .sha256, a .deb and
# an .rpm when dpkg-deb and rpmbuild are on the builder, an Arch PKGBUILD, and SHA256SUMS.
# Then pack_check.py --contents-only checks the tarball. It does not start the node, tag,
# deploy or enable anything.
#
# Settings (all optional):
#   SENTINEL_PACK_OUT        where the packs go (default dist/sentinel-pack)
#   SENTINEL_RUNTIME_CACHE   where the runtime tarball is kept (default dist/node-runtime)
#   SENTINEL_OFFLINE=1       download nothing: the runtime tarball and the Binius64 tree must
#                            already be there (the tree at its pin, patched)
#   SENTINEL_JOBS            parallel build jobs (default 2)
#   BINIUS64_SRC             a mirror of the Binius64 repository (fetch-binius64.sh)
#   SOURCE_DATE_EPOCH        the time every archive member carries (default 1700000000)
set -euo pipefail

ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
cd "${ROOT}"
JOBS="${SENTINEL_JOBS:-2}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1700000000}"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$JOBS}"
# cc on a builder can be clang, which does not find libstdc++. gcc, as scripts/randomx_build.sh.
export CC=gcc
export CXX=g++
# The x86-64 baseline for the Rust code too, whatever the builder's own settings say.
unset CARGO_ENCODED_RUSTFLAGS
export RUSTFLAGS="-C target-cpu=x86-64"
OUT="${SENTINEL_PACK_OUT:-${ROOT}/dist/sentinel-pack}"
mkdir -p "${OUT}"
OUT="$(cd "${OUT}" && pwd)"

VERSION="$(python3 -c 'import json; print(json.load(open("sentinel/package.json"))["version"])')"
NAME="shear-sentinel-${VERSION}-linux-x64"
STAGE="${OUT}/${NAME}"

# --- the pinned runtime (sentinel/pack/NODE-RUNTIME.json), unpacked afresh from the checked file --
. sentinel/pack/runtime_pin.sh
pinned_runtime linux-x64
VER="${RUNTIME_VERSION}"
rm -rf "${OUT}/.runtime"
mkdir -p "${OUT}/.runtime"
tar -xJf "${RUNTIME_FILE}" -C "${OUT}/.runtime"
node_root="${OUT}/.runtime/node-v${VER}-linux-x64"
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

# --- the program's files --------------------------------------------------------------------
# Before anything is built: a walk that reaches the developer kit or an npm module stops here.
LIST="$(mktemp "${OUT}/.collect.XXXXXX")"
NOTICES="$(mktemp "${OUT}/.notices.XXXXXX")"
trap 'rm -f "${LIST}" "${NOTICES}"; rm -rf "${OUT}/.runtime"' EXIT
"${NODE}" sentinel/pack/collect.mjs "${ROOT}" > "${LIST}"
want_addons=$'crypto/native/qr/hqc/shearhqc.node\ncrypto/native/shearhash.node'
if [ "$(awk -F'\t' '$1 == "addon" { print $2 }' "${LIST}" | LC_ALL=C sort)" != "${want_addons}" ]; then
  echo "collect.mjs names other native modules than the two this script builds:" >&2
  awk -F'\t' '$1 == "addon"' "${LIST}" >&2
  exit 1
fi

# --- the native modules, against the pinned headers -----------------------------------------
# The clone's own modules (built for this checkout, loaded by its tests) are set aside, so the
# pack builds its pair against the pinned runtime's headers and removes only that pair; the
# clone's pair comes back on any exit.
ADDONS=(crypto/native/shearhash.node crypto/native/qr/hqc/shearhqc.node)
KEEP="$(mktemp -d "${OUT}/.clone-addons.XXXXXX")"
restore_addons() {
  local a
  for a in "${ADDONS[@]}"; do
    rm -f "${a}"
    if [ -f "${KEEP}/$(basename "${a}")" ]; then
      mv -f "${KEEP}/$(basename "${a}")" "${a}"
    fi
  done
  rmdir "${KEEP}" 2>/dev/null || true
  rm -f "${LIST}" "${NOTICES}"
  rm -rf "${OUT}/.runtime"
}
trap restore_addons EXIT
for a in "${ADDONS[@]}"; do
  if [ -f "${a}" ]; then mv -f "${a}" "${KEEP}/$(basename "${a}")"; fi
done

NODE_INC="${node_root}/include/node"
make -C crypto/native shearhash.node NODE_INC="${NODE_INC}" -j"${JOBS}"
make -C crypto/native/qr/hqc shearhqc.node NODE_INC="${NODE_INC}"
python3 scripts/licenses/release_notices.py no-gcc-runtime crypto/native/qr/hqc/shearhqc.node

# --- the proof verifier ---------------------------------------------------------------------
BINIUS_PIN="$(sed -n 's/^PIN=//p' crypto/native/qr/binius-spend/fetch-binius64.sh)"
BINIUS_TREE="crypto/native/qr/binius64-s128"
if [ "${SENTINEL_OFFLINE:-}" = "1" ]; then
  if [ "$(git -C "${BINIUS_TREE}" rev-parse HEAD 2>/dev/null)" != "${BINIUS_PIN}" ]; then
    echo "SENTINEL_OFFLINE=1 and ${BINIUS_TREE} is not at the pin ${BINIUS_PIN}" >&2
    exit 1
  fi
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
cargo build --release --locked \
  --manifest-path crypto/native/qr/binius-spend/Cargo.toml \
  --target-dir "${VERIFIER_TARGET}"
VERIFIER="${VERIFIER_TARGET}/release/shear-qr-binius-spend"
test -x "${VERIFIER}"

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
python3 scripts/licenses/notices.py sentinel-pack "${NOTICES}" --target x86_64-unknown-linux-gnu

# --- stage exactly the pack's files ---------------------------------------------------------
rm -rf "${STAGE}"
mkdir -p "${STAGE}/runtime"
install -m 0755 "${NODE}" "${STAGE}/runtime/node"
printf 'v%s\n' "${VER}" > "${STAGE}/runtime/PIN"
while IFS=$'\t' read -r kind path; do
  case "${kind}" in
    js|data) install -D -m 0644 "${path}" "${STAGE}/${path}" ;;
    addon) install -D -m 0755 "${path}" "${STAGE}/${path}" ;;
    bin) install -D -m 0755 "${VERIFIER}" "${STAGE}/${path}" ;;
    *) echo "collect.mjs: unknown kind ${kind}" >&2; exit 1 ;;
  esac
done < "${LIST}"
install -m 0755 sentinel/pack/shear-sentinel "${STAGE}/shear-sentinel"
install -m 0755 sentinel/pack/shear-k "${STAGE}/shear-k"
install -m 0755 sentinel/pack/example.sh "${STAGE}/example.sh"
install -m 0755 sheark-miner/pack/quill/example.sh "${STAGE}/example-miner.sh"
install -m 0644 sentinel/pack/shear-sentinel.service "${STAGE}/shear-sentinel.service"
install -D -m 0644 sentinel/pack/sysusers.d/shear-sentinel.conf "${STAGE}/sysusers.d/shear-sentinel.conf"
install -m 0644 LICENSE "${STAGE}/LICENSE"
install -m 0644 "${NOTICES}" "${STAGE}/THIRD_PARTY_NOTICES.txt"
install -m 0644 sentinel/pack/DEPENDENCIES.md "${STAGE}/DEPENDENCIES.md"
install -m 0644 sentinel/pack/README.txt "${STAGE}/README.txt"
# The pack's own copy, never a Windows binary.
if [ "$(head -c 2 "${STAGE}/runtime/node")" = "MZ" ]; then
  echo "refusing a Windows runtime in the Linux pack" >&2
  exit 1
fi
python3 scripts/licenses/release_notices.py no-gcc-runtime \
  "${STAGE}/crypto/native/shearhash.node" "${STAGE}/crypto/native/qr/hqc/shearhqc.node"

# --- the archives, then the contents check of the tarball -----------------------------------
rm -f "${OUT}/${NAME}.tar.gz" "${OUT}/${NAME}.tar.gz.sha256" "${OUT}"/shear-sentinel_*.deb \
  "${OUT}"/shear-sentinel-*.rpm "${OUT}/PKGBUILD" "${OUT}/SHA256SUMS"
python3 sentinel/pack/finish_pack.py linux "${STAGE}" "${OUT}"
python3 sentinel/pack/pack_check.py "${OUT}/${NAME}.tar.gz" --work "${OUT}" --contents-only
echo "wrote ${OUT}"
