#!/bin/bash
# Print the blank inventory template. This script does not probe a machine.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"

hr_require_workspace_tmpdir

if [[ $# -ne 0 ]]; then
  hr_die "refusing live probe"
fi

template="$(CDPATH= cd -- "$(dirname "$0")" && pwd)/inventory.template.json"
cat "$template"
