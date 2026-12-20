#!/bin/bash
# Refuse a config that contains a literal address other than 127.0.0.1 or ::1,
# or a tip.json / datadir copy step. DNS names and ${VARIABLES} stay allowed.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"

hr_require_workspace_tmpdir

if [[ $# -lt 1 ]]; then
  hr_die "usage: check-config-ips.sh FILE_OR_DIR ..."
fi

hr_scan_config_file() {
  local file="$1"
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    if hr_refuse_chain_copy_line "$line"; then
      exit 1
    fi
    hr_scan_line_addresses "$line" || exit 1
  done < "$file"
}

hr_scan_config_path() {
  local path="$1"
  local f count
  if [[ -L "$path" ]]; then
    hr_die "refusing symlink in config"
  fi
  if [[ -d "$path" ]]; then
    if [[ -n "$(find "$path" -type l -print -quit)" ]]; then
      hr_die "refusing symlink in config"
    fi
    count=$(find "$path" -type f | wc -l)
    if [[ "$count" -eq 0 ]]; then
      hr_die "refusing empty config"
    fi
    while IFS= read -r -d '' f; do
      hr_scan_config_file "$f"
    done < <(find "$path" -type f -print0)
  elif [[ -f "$path" ]]; then
    hr_scan_config_file "$path"
  else
    hr_die "config path not found"
  fi
}

for path in "$@"; do
  hr_scan_config_path "$path"
done

echo "host-rebuild: ip-check pass"
