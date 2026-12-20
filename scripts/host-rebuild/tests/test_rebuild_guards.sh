#!/bin/bash
# Quick guards for the host-rebuild scripts.
# Refuses a literal address, a tip.json copy, and a datadir copy, and checks
# the firewall fixture. Uses a workspace TMPDIR and does not touch /tmp.
set -euo pipefail

unset SHEAR_REBUILD_CONTAINER || true

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
REPO="$(CDPATH= cd -- "$ROOT/../.." && pwd)"
export TMPDIR="$REPO/.shear/r18a-test-$$"
mkdir -p "$TMPDIR"
trap 'rm -rf "$TMPDIR"' EXIT

pass=0
fail=0

ok() {
  printf 'PASS %s\n' "$1"
  pass=$((pass + 1))
}

bad() {
  printf 'FAIL %s\n' "$1"
  fail=$((fail + 1))
}

expect_refuse() {
  local label="$1"
  local pattern="$2"
  shift 2
  set +e
  "$@" >"$TMPDIR/cmd.out" 2>"$TMPDIR/cmd.err"
  local rc=$?
  set -e
  if [[ "$rc" -eq 0 ]]; then
    bad "$label (accepted)"
    return 0
  fi
  if ! grep -F -q "$pattern" "$TMPDIR/cmd.err"; then
    bad "$label (stderr lacked: $pattern)"
    cat "$TMPDIR/cmd.err" >&2 || true
    return 0
  fi
  ok "$label"
}

expect_ok() {
  local label="$1"
  shift
  set +e
  "$@" >"$TMPDIR/cmd.out" 2>"$TMPDIR/cmd.err"
  local rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    bad "$label (exit $rc)"
    cat "$TMPDIR/cmd.err" >&2 || true
    return 0
  fi
  ok "$label"
}

hidden_address() {
  local label="$1"
  local addr="$2"
  if grep -F -q "$addr" "$TMPDIR/cmd.out" "$TMPDIR/cmd.err"; then
    bad "$label was printed"
  else
    ok "$label not printed"
  fi
}

expect_refuse_hidden() {
  local label="$1"
  local pattern="$2"
  local secret="$3"
  shift 3
  set +e
  "$@" >"$TMPDIR/cmd.out" 2>"$TMPDIR/cmd.err"
  local rc=$?
  set -e
  if [[ "$rc" -eq 0 ]]; then
    bad "$label (accepted)"
    return 0
  fi
  if ! grep -F -q "$pattern" "$TMPDIR/cmd.err"; then
    bad "$label (stderr lacked: $pattern)"
    cat "$TMPDIR/cmd.err" >&2 || true
    return 0
  fi
  if grep -F -q "$secret" "$TMPDIR/cmd.out" "$TMPDIR/cmd.err"; then
    bad "$label (address printed)"
    return 0
  fi
  ok "$label"
}

addr4=$(printf '%s.%s.%s.%s' 203 0 113 10)
printf 'bind=%s\n' "$addr4" > "$TMPDIR/bad-ip.env"
expect_refuse "public address" "host-rebuild: refusing literal address" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/bad-ip.env"
hidden_address "public address" "$addr4"

printf 'bind=%s.%s.%s.%s\n' 10 1 2 3 > "$TMPDIR/priv.env"
expect_refuse "private literal" "host-rebuild: refusing literal address" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/priv.env"

printf 'bind=%s.%s.%s.%s\n' 0 0 0 0 > "$TMPDIR/unspec.env"
expect_refuse "unspecified literal" "host-rebuild: refusing literal address" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/unspec.env"

addr6=$(printf '%s:%s::%s' 2001 db8 1)
printf 'bind=%s\n' "$addr6" > "$TMPDIR/bad6.env"
expect_refuse "public ipv6" "host-rebuild: refusing literal address" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/bad6.env"
hidden_address "public ipv6" "$addr6"

zone=$(printf '%s::%s%%%s' fe80 1 eth0)
printf 'bind=%s\n' "$zone" > "$TMPDIR/zone.env"
expect_refuse_hidden "zone-id ipv6" "host-rebuild: refusing literal address" "$zone" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/zone.env"

short2=$(printf '%s.%s' 127 1)
printf 'bind=%s\n' "$short2" > "$TMPDIR/short2.env"
expect_refuse_hidden "short ipv4 two octets" "host-rebuild: refusing literal address" "$short2" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/short2.env"

short3=$(printf '%s.%s.%s' 127 0 1)
printf 'bind=%s\n' "$short3" > "$TMPDIR/short3.env"
expect_refuse_hidden "short ipv4 three octets" "host-rebuild: refusing literal address" "$short3" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/short3.env"

printf 'bind=%s\n' '::1' > "$TMPDIR/ok6.env"
expect_ok "loopback ipv6" bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/ok6.env"

printf 'bind=%s:18332\n' '127.0.0.1' > "$TMPDIR/ok4.env"
expect_ok "loopback ipv4 with port" bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/ok4.env"
expect_ok "example config" bash "$ROOT/ip/check-config-ips.sh" "$ROOT/config/example"

expect_refuse "tip.json copy" "host-rebuild: refusing tip.json copy" \
  bash "$ROOT/backup/check-backup-plan.sh" "$ROOT/tests/fixtures/bad-tip.txt"
expect_refuse "datadir copy" "host-rebuild: refusing datadir copy" \
  bash "$ROOT/backup/check-backup-plan.sh" "$ROOT/tests/fixtures/bad-datadir.txt"

printf '%s\n' 'cp /var/lib/chain/tip.json /backup/tip.json' > "$TMPDIR/cfg-tip.env"
expect_refuse "config tip.json copy" "host-rebuild: refusing tip.json copy" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/cfg-tip.env"
printf '%s\n' 'rsync -a /var/lib/chain/datadir /backup/datadir' > "$TMPDIR/cfg-data.env"
expect_refuse "config datadir copy" "host-rebuild: refusing datadir copy" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/cfg-data.env"

printf '%s\n' '# cp /backup/tip.json /x' 'inventory/record.json' > "$TMPDIR/comment-tip.txt"
expect_refuse "commented tip.json" "host-rebuild: refusing tip.json copy" \
  bash "$ROOT/backup/check-backup-plan.sh" "$TMPDIR/comment-tip.txt"

expect_refuse "wallet backup" "host-rebuild: refusing key or wallet backup" \
  bash "$ROOT/backup/check-backup-plan.sh" "$ROOT/tests/fixtures/bad-wallet-key.txt"
printf '%s\n' 'tls/host.key' > "$TMPDIR/key-plan.txt"
expect_refuse "key backup" "host-rebuild: refusing key or wallet backup" \
  bash "$ROOT/backup/check-backup-plan.sh" "$TMPDIR/key-plan.txt"
printf '%s\n' 'secrets/notes.txt' > "$TMPDIR/off-plan.txt"
expect_refuse "off allowlist" "host-rebuild: refusing backup path" \
  bash "$ROOT/backup/check-backup-plan.sh" "$TMPDIR/off-plan.txt"
expect_ok "backup allowlist" \
  bash "$ROOT/backup/check-backup-plan.sh" "$ROOT/backup/backup-plan.example.txt"

if bash "$ROOT/firewall/render-firewall.sh" "$ROOT/firewall/ports.example.conf" > "$TMPDIR/got.nft"; then
  if diff -u "$ROOT/firewall/fixtures/expected.nft" "$TMPDIR/got.nft" > "$TMPDIR/nft.diff"; then
    ok "firewall fixture"
  else
    bad "firewall fixture"
    cat "$TMPDIR/nft.diff" >&2
  fi
else
  bad "firewall fixture (renderer failed)"
fi

if grep -F -q 'meta l4proto ipv6-icmp icmpv6 type nd-neighbor-solicit accept' "$TMPDIR/got.nft" \
  && grep -F -q 'meta l4proto ipv6-icmp icmpv6 type nd-neighbor-advert accept' "$TMPDIR/got.nft" \
  && grep -F -q 'meta l4proto ipv6-icmp icmpv6 type nd-router-advert accept' "$TMPDIR/got.nft" \
  && grep -F -q 'icmp type echo-request accept' "$TMPDIR/got.nft" \
  && grep -F -q 'icmp code frag-needed accept' "$TMPDIR/got.nft" \
  && ! grep -F -q '18332' "$TMPDIR/got.nft"; then
  ok "firewall icmp and no rpc"
else
  bad "firewall icmp and no rpc"
fi

printf 'p2p %s\n' "$addr4" > "$TMPDIR/bad-ports.conf"
expect_refuse "firewall public address" "host-rebuild: refusing literal address" \
  bash "$ROOT/firewall/render-firewall.sh" "$TMPDIR/bad-ports.conf"

printf '%s\n' 'ssh 22' 'rpc 18332' > "$TMPDIR/rpc-ports.conf"
expect_refuse "rpc port 18332" "host-rebuild: refusing loopback port" \
  bash "$ROOT/firewall/render-firewall.sh" "$TMPDIR/rpc-ports.conf"

printf '%s\n' 'ssh 22' 'metrics 9100 loopback' > "$TMPDIR/loop-ports.conf"
expect_refuse "loopback-marked port" "host-rebuild: refusing loopback port" \
  bash "$ROOT/firewall/render-firewall.sh" "$TMPDIR/loop-ports.conf"

printf '%s\n' 'p2p 30303' > "$TMPDIR/no-admin.conf"
expect_refuse "firewall without admin port" "host-rebuild: refusing firewall without an admin port" \
  bash "$ROOT/firewall/render-firewall.sh" "$TMPDIR/no-admin.conf"

if bash "$ROOT/firewall/render-firewall.sh" --no-admin "$TMPDIR/no-admin.conf" > "$TMPDIR/no-admin.nft" \
  && grep -F -q 'icmp code frag-needed accept' "$TMPDIR/no-admin.nft" \
  && grep -F -q 'meta l4proto ipv6-icmp icmpv6 type nd-router-advert accept' "$TMPDIR/no-admin.nft" \
  && grep -F -q 'tcp dport 30303 accept comment "p2p"' "$TMPDIR/no-admin.nft" \
  && ! grep -F -q '18332' "$TMPDIR/no-admin.nft"; then
  ok "firewall --no-admin"
else
  bad "firewall --no-admin"
fi

mkdir -p "$TMPDIR/mixed"
printf '%s\n' 'SHEAR_SEED=seed.example.invalid' > "$TMPDIR/mixed/node.env"
ln -s node.env "$TMPDIR/mixed/alias.env"
expect_refuse "config symlink" "host-rebuild: refusing symlink in config" \
  bash "$ROOT/ip/check-config-ips.sh" "$TMPDIR/mixed"

dry_common=(
  --config "$ROOT/config/example"
  --backup-plan "$ROOT/backup/backup-plan.example.txt"
  --ports "$ROOT/firewall/ports.example.conf"
)

dry_run_os() {
  local os="$1"
  local image="$2"
  local update="$3"
  local absent="$4"
  if ! bash "$ROOT/rebuild.sh" --dry-run --os "$os" --image "$image" "${dry_common[@]}" \
    >"$TMPDIR/dry.out" 2>"$TMPDIR/dry.err"; then
    bad "dry-run $os $image"
    cat "$TMPDIR/dry.err" >&2 || true
    return 0
  fi
  local miss="" needle tree
  local -a needles=(
    "mode: dry-run"
    "os: $os"
    "image: $image"
    "ip-persistence: deferred"
    "provider API: placeholder"
    "firewall: rendered"
    "restart: no"
    "runtime: not observed"
    "reboot: manual"
    "update-template: $update"
    "procedure: fresh-image"
    "procedure: unit-restart-no"
    "procedure: post-rebuild-check"
  )
  for needle in "${needles[@]}"; do
    if ! grep -F -q "$needle" "$TMPDIR/dry.out"; then
      miss="$miss [$needle]"
    fi
  done
  tree=$(sed -n 's/^tree: //p' "$TMPDIR/dry.out" | tail -n 1)
  if [[ -z "$tree" || ! -d "$tree" ]]; then
    miss="$miss [tree]"
  else
    if ! diff -q "$ROOT/firewall/fixtures/expected.nft" "$tree/firewall/ports.nft" >/dev/null; then
      miss="$miss [firewall]"
    fi
    if ! diff -q "$ROOT/inventory/inventory.template.json" "$tree/inventory/record.json" >/dev/null; then
      miss="$miss [inventory]"
    fi
    if ! grep -qx 'Restart=no' "$tree/units/shear-placeholder.service"; then
      miss="$miss [unit]"
    fi
    if ! grep -F -q 'runtime_services: not observed' "$tree/launch-log/entry.txt"; then
      miss="$miss [launch-log]"
    fi
    if ! grep -F -q 'listening_ports: not observed' "$tree/launch-log/entry.txt"; then
      miss="$miss [listeners]"
    fi
    if [[ ! -f "$tree/updates/$update" ]]; then
      miss="$miss [update-template]"
    fi
    if [[ -n "$absent" && -f "$tree/updates/$absent" ]]; then
      miss="$miss [stale-update-template]"
    fi
  fi
  if [[ -n "$miss" ]]; then
    bad "dry-run $os $image missing$miss"
  else
    ok "dry-run $os $image"
  fi
}

dry_run_os debian debian:13 apt-unattended-security.conf dnf-automatic-security.conf
dry_run_os fedora fedora:44 dnf-automatic-security.conf apt-unattended-security.conf
dry_run_os ubuntu ubuntu:26.04 apt-unattended-security.conf dnf-automatic-security.conf
dry_run_os debian FRESH_IMAGE_PLACEHOLDER apt-unattended-security.conf dnf-automatic-security.conf

if bash "$ROOT/rebuild.sh" --os debian --image FRESH_IMAGE_PLACEHOLDER "${dry_common[@]}" \
  >"$TMPDIR/default.out" 2>"$TMPDIR/default.err" \
  && grep -F -q 'mode: dry-run' "$TMPDIR/default.out"; then
  ok "default mode is dry-run"
else
  bad "default mode is dry-run"
  cat "$TMPDIR/default.err" >&2 || true
fi

mkdir -p "$TMPDIR/bad-config"
printf 'bind=%s\n' "$addr4" > "$TMPDIR/bad-config/node.env"
expect_refuse "dry-run public address" "host-rebuild: refusing literal address" \
  bash "$ROOT/rebuild.sh" --dry-run --os debian --image debian:13 \
  --config "$TMPDIR/bad-config" \
  --backup-plan "$ROOT/backup/backup-plan.example.txt" \
  --ports "$ROOT/firewall/ports.example.conf"

expect_refuse "bad image" "host-rebuild: refusing os or image" \
  bash "$ROOT/rebuild.sh" --dry-run --os debian --image other-image \
  --config "$ROOT/config/example" \
  --backup-plan "$ROOT/backup/backup-plan.example.txt" \
  --ports "$ROOT/firewall/ports.example.conf"

expect_refuse "apply outside container" "host-rebuild: refusing --apply outside a container" \
  bash "$ROOT/rebuild.sh" --apply --os debian --image debian:13 \
  --config "$ROOT/config/example" \
  --backup-plan "$ROOT/backup/backup-plan.example.txt" \
  --ports "$ROOT/firewall/ports.example.conf" \
  --destdir "$TMPDIR/apply-out"
if [[ -d "$TMPDIR/apply-out" ]]; then
  bad "apply outside container wrote a tree"
else
  ok "apply outside container wrote nothing"
fi

expect_refuse "destdir outside allowlist" "host-rebuild: refusing destdir" \
  bash "$ROOT/rebuild.sh" --apply --os debian --image debian:13 \
  --config "$ROOT/config/example" \
  --backup-plan "$ROOT/backup/backup-plan.example.txt" \
  --ports "$ROOT/firewall/ports.example.conf" \
  --destdir /var/lib/not-shear-rebuild
if [[ -d /var/lib/not-shear-rebuild ]]; then
  bad "disallowed destdir was created"
else
  ok "disallowed destdir was not created"
fi

expect_refuse "destdir escapes tmpdir" "host-rebuild: refusing destdir" \
  bash "$ROOT/rebuild.sh" --apply --os debian --image debian:13 \
  --config "$ROOT/config/example" \
  --backup-plan "$ROOT/backup/backup-plan.example.txt" \
  --ports "$ROOT/firewall/ports.example.conf" \
  --destdir "$TMPDIR/nested/../../r18a-escape"
ln -s /var/tmp "$TMPDIR/linked-dest"
expect_refuse "destdir symlink" "host-rebuild: refusing destdir" \
  bash "$ROOT/rebuild.sh" --apply --os debian --image debian:13 \
  --config "$ROOT/config/example" \
  --backup-plan "$ROOT/backup/backup-plan.example.txt" \
  --ports "$ROOT/firewall/ports.example.conf" \
  --destdir "$TMPDIR/linked-dest"

expect_refuse "live probe" "host-rebuild: refusing live probe" \
  bash "$ROOT/inventory/render-inventory-template.sh" --probe

expect_refuse "unit restart policy" "host-rebuild: refusing unit restart policy" \
  bash "$ROOT/post/post-rebuild-check.sh" \
  --units "$ROOT/tests/fixtures/bad-unit" \
  --ports "$ROOT/firewall/ports.example.conf" \
  --tree "$ROOT/tests/fixtures/bad-unit" \
  --launch-log "$TMPDIR/bad-launch.txt"
if [[ -f "$TMPDIR/bad-launch.txt" ]]; then
  bad "bad unit wrote a launch log"
else
  ok "bad unit wrote no launch log"
fi

if bash "$ROOT/updates/log-kernel-reboot.sh" \
  --log "$TMPDIR/kernel.log" \
  --date 2026-11-12 \
  --operator operator-placeholder \
  --from previous \
  --to next \
  --reason security-kernel \
  && grep -F -q 'performed-by: operator' "$TMPDIR/kernel.log" \
  && grep -F -q 'reason: security-kernel' "$TMPDIR/kernel.log"; then
  ok "kernel reboot log"
else
  bad "kernel reboot log"
fi

cmd_hit=0
while IFS= read -r -d '' script; do
  if sed -E 's/[[:space:]]+#.*$//' "$script" \
    | grep -E '^[[:space:]]*(curl|wget|ssh|scp|dig|nslookup|nc|nmap|reboot|shutdown|poweroff|systemctl)([[:space:]]|$)' \
    >/dev/null; then
    bad "forbidden command in ${script#"$ROOT"/}"
    cmd_hit=1
  fi
done < <(find "$ROOT" -path "$ROOT/tests" -prune -o -type f -name '*.sh' -print0)
if [[ "$cmd_hit" -eq 0 ]]; then
  ok "no phone-home or reboot command"
fi

syntax_hit=0
while IFS= read -r -d '' script; do
  if ! bash -n "$script"; then
    bad "bash -n ${script#"$ROOT"/}"
    syntax_hit=1
  fi
done < <(find "$ROOT" -type f -name '*.sh' -print0)
if [[ "$syntax_hit" -eq 0 ]]; then
  ok "bash -n"
fi

if command -v python3 >/dev/null 2>&1; then
  if python3 -m json.tool "$ROOT/inventory/inventory.template.json" >/dev/null; then
    ok "inventory template json"
  else
    bad "inventory template json"
  fi
fi

printf 'summary pass=%s fail=%s\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
