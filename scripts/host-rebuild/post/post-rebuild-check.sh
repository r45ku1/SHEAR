#!/bin/bash
# List unit files, configured ports, and files. Runtime state stays "not observed".
# A unit whose Restart policy is anything other than no is a failure.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"
HR_ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"

hr_require_workspace_tmpdir

units=""
ports=""
tree=""
launch=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --units|--ports|--tree|--launch-log)
      [[ $# -ge 2 ]] || hr_die "missing arguments"
      ;;
  esac
  case "$1" in
    --units)
      units="$2"
      shift 2
      ;;
    --ports)
      ports="$2"
      shift 2
      ;;
    --tree)
      tree="$2"
      shift 2
      ;;
    --launch-log)
      launch="$2"
      shift 2
      ;;
    *)
      hr_die "unknown argument"
      ;;
  esac
done

if [[ -z "$units" || -z "$ports" || -z "$tree" || -z "$launch" ]]; then
  hr_die "usage: post-rebuild-check.sh --units DIR --ports FILE --tree DIR --launch-log FILE"
fi

if [[ ! -d "$units" || ! -f "$ports" || ! -d "$tree" ]]; then
  hr_die "post-rebuild check paths not found"
fi

case "$launch" in
  /tmp|/tmp/*)
    hr_die "refusing launch log under /tmp"
    ;;
esac

shopt -s nullglob
unit_files=("$units"/*.service)
shopt -u nullglob
if [[ ${#unit_files[@]} -eq 0 ]]; then
  hr_die "refusing empty unit list"
fi

for unit in "${unit_files[@]}"; do
  if ! grep -qx 'Restart=no' "$unit"; then
    echo "host-rebuild: refusing unit restart policy" >&2
    exit 1
  fi
  if grep -E '^Restart=' "$unit" | grep -qv '^Restart=no$'; then
    echo "host-rebuild: refusing unit restart policy" >&2
    exit 1
  fi
  if grep -qE '^[[:space:]]*systemctl[[:space:]]+(start|restart|try-restart|reload-or-restart)([[:space:]]|$)' "$unit"; then
    echo "host-rebuild: refusing unit restart policy" >&2
    exit 1
  fi
done

bash "$HR_ROOT/ip/check-config-ips.sh" "$ports" >/dev/null
ports_text=$(hr_each_port "$ports")

file_list=$(cd "$tree" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort)

mkdir -p "$(dirname "$launch")"
{
  printf '%s\n' 'kind: host-rebuild-launch-log'
  printf '%s\n' 'runtime_services: not observed'
  printf '%s\n' 'listening_ports: not observed'
  printf '%s\n' 'reboot: manual'
  printf '%s\n' 'units:'
  for unit in "${unit_files[@]}"; do
    printf -- '- %s Restart=no\n' "$(basename "$unit")"
  done
  printf '%s\n' 'ports:'
  while IFS=' ' read -r name port; do
    [[ -n "$name" ]] || continue
    printf -- '- %s %s\n' "$name" "$port"
  done <<< "$ports_text"
  printf '%s\n' 'files:'
  if [[ -n "$file_list" ]]; then
    while IFS= read -r rel; do
      [[ -n "$rel" ]] || continue
      printf -- '- %s\n' "$rel"
    done <<< "$file_list"
  fi
  printf '%s\n' 'note: lists files and config only; a service is not reported as running'
} > "$launch"

echo "host-rebuild: post-rebuild-check pass"
