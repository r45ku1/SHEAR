#!/usr/bin/env bash
# Reload fleet pool units so live /api/stats matches in-repo stratum BIND+AUTH.
# Required: SHEAR_NETWORK=shear-testnet-v13 (the pool serves that book only and exits 2 on any
# other), SHEAR_STRATUM_BIND=127.0.0.1 and SHEAR_STRATUM_AUTH=1 (deploy/shear-pool.service).
# A unit without them is refused here, before anything restarts.
# Optional TLS terminator in front of 127.0.0.1:1111 — this tree does not ship certs.
# Ops only. Does not weaken ADMIT. Does not wipe datadir.
set -euo pipefail
UNIT="${SHEAR_POOL_UNIT:-shear-pool.service}"
HOST="${SHEAR_STATS_URL:-http://127.0.0.1:8088/api/stats}"

echo "reload $UNIT"
echo "require SHEAR_NETWORK=shear-testnet-v13 SHEAR_STRATUM_BIND=127.0.0.1 SHEAR_STRATUM_AUTH=1 (or TLS in front of loopback)"

if command -v systemctl >/dev/null 2>&1; then
  if systemctl cat "$UNIT" >/dev/null 2>&1; then
    # Decide on systemd's own answers, not on a reading of the unit text: reload the unit files, then
    # ask systemd for its Environment list (an empty Environment= resets it, the last assignment of a
    # name wins, quotes are resolved) and for its separate UnsetEnvironment list. systemd applies the
    # unset list only when the process starts, so `show -p Environment` still holds an unset
    # variable: this tool applies that list itself before it checks. Nothing restarts first. A
    # refusal leaves the refused drop-in loaded (daemon-reload has run): fix or remove it, then run
    # daemon-reload again.
    systemctl daemon-reload
    env_files="$(systemctl show -p EnvironmentFiles --value "$UNIT" || true)"
    if [ -n "${env_files//[[:space:]]/}" ]; then
      echo "FAIL: unit $UNIT reads EnvironmentFile= ($env_files); this tool cannot see SHEAR_NETWORK, SHEAR_STRATUM_BIND or SHEAR_STRATUM_AUTH there — set them with Environment= as deploy/shear-pool.service does"
      exit 1
    fi
    # xargs undoes systemd's quoting, one item per line; a list it cannot split is refused.
    items() { printf '%s' "$1" | xargs -n1 printf '%s\n'; }
    for prop in Environment UnsetEnvironment; do
      if ! raw="$(systemctl show -p "$prop" --value "$UNIT")" || ! list="$(items "$raw")"; then
        echo "FAIL: cannot read the $prop list systemd gives $UNIT; SHEAR_NETWORK, SHEAR_STRATUM_BIND and SHEAR_STRATUM_AUTH are unknown, nothing restarted"
        exit 1
      fi
      if [ "$prop" = Environment ]; then unit_env="$list"; else unit_unset="$list"; fi
    done
    # One variable as the process will get it: the whole name only (PREV_SHEAR_NETWORK is another
    # variable), the last assignment wins, then the unset list applies: NAME removes the variable,
    # NAME=VALUE removes that exact assignment only (systemd.exec(5)). Sets VALUE and UNSET_BY.
    resolve() {
      local w found=0
      VALUE=""; UNSET_BY=""
      while IFS= read -r w; do
        case "$w" in "$1="*) VALUE="${w#"$1="}"; found=1 ;; esac
      done <<< "$unit_env"
      while IFS= read -r w; do
        if [ "$found" = 1 ] && { [ "$w" = "$1" ] || [ "$w" = "$1=$VALUE" ]; }; then
          VALUE=""; found=0; UNSET_BY="$w"
        fi
      done <<< "$unit_unset"
    }
    refuse() {
      echo "FAIL: unit $UNIT runs with $1=${VALUE:-<none>}${UNSET_BY:+ (UnsetEnvironment=$UNSET_BY removes it)}; $2 — set it with Environment= in the unit or a drop-in, as deploy/shear-pool.service does"
      exit 1
    }
    resolve SHEAR_NETWORK
    [ "$VALUE" = "shear-testnet-v13" ] || refuse SHEAR_NETWORK "the pool serves shear-testnet-v13 only and would exit 2"
    resolve SHEAR_STRATUM_BIND
    [ "$VALUE" = "127.0.0.1" ] || refuse SHEAR_STRATUM_BIND "it must be 127.0.0.1"
    resolve SHEAR_STRATUM_AUTH
    [ "$VALUE" = "1" ] || refuse SHEAR_STRATUM_AUTH "it must be 1 (ed25519 login)"
  else
    systemctl daemon-reload
  fi
  systemctl restart "$UNIT"
  sleep 2
  systemctl is-active --quiet "$UNIT"
  echo "active $UNIT"
else
  echo "WARN: no systemctl — skipping unit restart; still checking $HOST"
fi

python3 - <<'PY' "$HOST"
import json, sys, urllib.request
url = sys.argv[1]
with urllib.request.urlopen(url, timeout=8) as r:
    j = json.load(r)
want_bind = "127.0.0.1"
bind = str(j.get("stratumBind") or j.get("stratum_bind") or "")
auth = str(j.get("loginAuth") or j.get("stratumAuth") or "")
clear = j.get("stratumCleartext")
print("stratumBind", bind)
print("loginAuth", auth)
print("stratumCleartext", clear)
ok = True
if want_bind not in bind and bind not in ("127.0.0.1", "::1"):
    print("FAIL: stratumBind is not loopback — copy deploy/shear-pool.service Environment=SHEAR_STRATUM_BIND=127.0.0.1")
    ok = False
if auth != "ed25519":
    print("FAIL: loginAuth must be ed25519 (SHEAR_STRATUM_AUTH=1); got %r" % (auth,))
    ok = False
if clear is True:
    print("WARN: stratumCleartext=true — terminate TLS in front of 127.0.0.1:1111 (do not invent a cert in this tree)")
if not ok:
    sys.exit(1)
print("ok: live stats match tip BIND+AUTH units")
PY
