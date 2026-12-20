#!/bin/bash
# In-image smoke: the Shear Sentinel pack's clean-machine check, ShearK self-test, wallet CLI.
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

echo "SMOKE miner self-test"
SELF=$(ShearK-Miner --selftest 2>&1) || fail "ShearK-Miner --selftest exited $?"
printf '%s\n' "$SELF"
printf '%s\n' "$SELF" | grep -q 'e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4' \
  || fail "ShearHash-v3 digest missing"
if printf '%s\n' "$SELF" | grep -q '5d00a24233609829e59d6e83d9fcd2f262c4014e772a23024fd3db4e66ee2066'; then
  fail "v1 digest must not pass"
fi

echo "SMOKE wallet CLI"
WALLET=$(shear version 2>&1) || fail "shear version exited $?"
printf '%s\n' "$WALLET"
printf '%s\n' "$WALLET" | grep -q 'Shear wallet 0.72' || fail "wallet pin is not 0.72"
printf '%s\n' "$WALLET" | grep -q 'shear-testnet-v12' || fail "wallet magic is not shear-testnet-v12"

if [ "${SHEAR_PACK_DESKTOP:-1}" = "1" ]; then
  test -x /opt/shear-v12/wallet-desktop/shear_wallet || fail "desktop shear_wallet missing"
  if ldd /opt/shear-v12/wallet-desktop/shear_wallet | grep -q 'not found'; then
    ldd /opt/shear-v12/wallet-desktop/shear_wallet >&2 || true
    fail "desktop shear_wallet has missing libraries"
  fi
  echo "SMOKE desktop binary ok"
fi

echo "SMOKE OK ${SHEAR_DISTRO:-unknown}"
