#!/bin/bash
# Append a kernel-reboot record the operator already performed by hand.
# This script does not reboot the machine.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"

hr_require_workspace_tmpdir

log=""
date=""
operator=""
from=""
to=""
reason=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --log|--date|--operator|--from|--to|--reason)
      [[ $# -ge 2 ]] || hr_die "missing arguments"
      ;;
  esac
  case "$1" in
    --log)
      log="$2"
      shift 2
      ;;
    --date)
      date="$2"
      shift 2
      ;;
    --operator)
      operator="$2"
      shift 2
      ;;
    --from)
      from="$2"
      shift 2
      ;;
    --to)
      to="$2"
      shift 2
      ;;
    --reason)
      reason="$2"
      shift 2
      ;;
    *)
      hr_die "unknown argument"
      ;;
  esac
done

if [[ -z "$log" || -z "$date" || -z "$operator" || -z "$from" || -z "$to" || -z "$reason" ]]; then
  hr_die "missing arguments"
fi

case "$log" in
  /tmp|/tmp/*)
    hr_die "refusing log path under /tmp"
    ;;
  /*)
    ;;
  *)
    hr_die "refusing log path"
    ;;
esac

if [[ -L "$log" ]]; then
  hr_die "refusing log path"
fi

for field in "$date" "$operator" "$from" "$to" "$reason"; do
  if [[ "$field" == *$'\n'* ]]; then
    hr_die "refusing multiline field"
  fi
done

mkdir -p "$(dirname "$log")"
{
  printf '%s\n' "kind: kernel-reboot-log"
  printf '%s\n' "date: $date"
  printf '%s\n' "operator: $operator"
  printf '%s\n' "from: $from"
  printf '%s\n' "to: $to"
  printf '%s\n' "reason: $reason"
  printf '%s\n' "performed-by: operator"
} >> "$log"
