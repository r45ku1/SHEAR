#!/bin/bash
# Render an nftables template that accepts only the named ports in the config,
# plus the ICMP needed for path MTU and neighbour discovery.
# RPC (18332) and any port marked loopback stay closed.
# A line named ssh or admin is required unless --no-admin is passed.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"
HR_ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"

hr_require_workspace_tmpdir

no_admin=0
ports_file=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-admin)
      no_admin=1
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      hr_die "usage: render-firewall.sh [--no-admin] PORTS_FILE"
      ;;
    *)
      if [[ -n "$ports_file" ]]; then
        hr_die "usage: render-firewall.sh [--no-admin] PORTS_FILE"
      fi
      ports_file="$1"
      shift
      ;;
  esac
done
if [[ $# -gt 0 ]]; then
  hr_die "usage: render-firewall.sh [--no-admin] PORTS_FILE"
fi
if [[ -z "$ports_file" || ! -f "$ports_file" ]]; then
  hr_die "usage: render-firewall.sh [--no-admin] PORTS_FILE"
fi

bash "$HR_ROOT/ip/check-config-ips.sh" "$ports_file" >/dev/null

ports_text=$(hr_each_port "$ports_file")

if [[ "$no_admin" -eq 0 ]]; then
  has_admin=0
  while IFS=' ' read -r name port; do
    [[ -n "${name:-}" ]] || continue
    if [[ "$name" == "ssh" || "$name" == "admin" ]]; then
      has_admin=1
    fi
  done <<< "$ports_text"
  if [[ "$has_admin" -eq 0 ]]; then
    hr_die "refusing firewall without an admin port"
  fi
fi

{
  printf '%s\n' '# shear host-rebuild firewall template'
  printf '%s\n' '# named service ports only; every other port stays closed'
  printf '%s\n' 'table inet shear_rebuild {'
  printf '\t%s\n' 'chain input {'
  printf '\t\t%s\n' 'type filter hook input priority 0; policy drop;'
  printf '\t\t%s\n' 'ct state established,related accept'
  printf '\t\t%s\n' 'iif "lo" accept'
  printf '\t\t%s\n' 'meta l4proto icmp icmp type echo-request accept'
  printf '\t\t%s\n' 'meta l4proto icmp icmp type destination-unreachable icmp code frag-needed accept'
  printf '\t\t%s\n' 'meta l4proto ipv6-icmp icmpv6 type nd-neighbor-solicit accept'
  printf '\t\t%s\n' 'meta l4proto ipv6-icmp icmpv6 type nd-neighbor-advert accept'
  printf '\t\t%s\n' 'meta l4proto ipv6-icmp icmpv6 type nd-router-advert accept'
  while IFS=' ' read -r name port; do
    [[ -n "${name:-}" ]] || continue
    printf '\t\ttcp dport %s accept comment "%s"\n' "$port" "$name"
  done <<< "$ports_text"
  printf '\t%s\n' '}'
  printf '%s\n' '}'
}
