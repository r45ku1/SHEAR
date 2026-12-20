#!/bin/bash
# Accept a backup plan only when every path is on the allowlist.
# Refuse tip.json, a datadir, a wallet, a private key, and any copy command.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"

hr_require_workspace_tmpdir

if [[ $# -ne 1 || ! -f "$1" ]]; then
  hr_die "usage: check-backup-plan.sh PLAN"
fi

hr_refuse_copy_command() {
  local trimmed="$1"
  if [[ "$trimmed" =~ (^|[[:space:]/;])(cp|rsync|scp|tar)([[:space:]]|$) ]]; then
    echo "host-rebuild: refusing copy step" >&2
    return 0
  fi
  return 1
}

count=0
while IFS= read -r line || [[ -n "$line" ]]; do
  if hr_refuse_chain_copy_line "$line"; then
    exit 1
  fi
  trimmed=$(hr_trim "$line")
  [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
  if hr_refuse_copy_command "$trimmed"; then
    exit 1
  fi
  case "$trimmed" in
    *[[:space:]]*|/*|*..*|*'?'*|*'*'*)
      hr_die "refusing backup path"
      ;;
  esac
  if hr_key_or_wallet_path "$trimmed"; then
    echo "host-rebuild: refusing key or wallet backup" >&2
    exit 1
  fi
  if ! hr_backup_path_allowed "$trimmed"; then
    hr_die "refusing backup path"
  fi
  count=$((count + 1))
done < "$1"

if [[ "$count" -eq 0 ]]; then
  hr_die "refusing empty backup plan"
fi

echo "host-rebuild: backup-check pass"
