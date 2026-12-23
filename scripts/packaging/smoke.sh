#!/bin/bash
# In-image smoke: the Shear Sentinel pack's clean-machine check and the desktop wallet.
set -euo pipefail
fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }

echo "SMOKE distro=${SHEAR_DISTRO:-unknown}"
if [ -f /etc/os-release ]; then
  cat /etc/os-release
fi

echo "SMOKE Shear Sentinel pack"
# The tarball build_linux.sh wrote in this image: its contents, its natives' libraries, and a
# run from a clean environment (--version, --help, the testnet refusal, a regtest start and stop).
set -- /out/sentinel/shear-sentinel-*-linux-x64.tar.gz
[ "$#" -eq 1 ] && [ -f "$1" ] || fail "expected one Shear Sentinel tarball in /out/sentinel"
mkdir -p /root/sentinel-smoke
python3 /src/sentinel/pack/pack_check.py "$1" --work /root/sentinel-smoke || fail "Shear Sentinel pack check"
(cd /out/sentinel && sha256sum -c "$(basename "$1").sha256") || fail "Shear Sentinel tarball checksum"

if [ "${SHEAR_PACK_DESKTOP:-1}" = "1" ]; then
  test -x /opt/shear-v12/wallet-desktop/shear_wallet || fail "desktop shear_wallet missing"
  if ldd /opt/shear-v12/wallet-desktop/shear_wallet | grep -q 'not found'; then
    ldd /opt/shear-v12/wallet-desktop/shear_wallet >&2 || true
    fail "desktop shear_wallet has missing libraries"
  fi
  echo "SMOKE desktop binary ok"
fi

echo "SMOKE OK ${SHEAR_DISTRO:-unknown}"
