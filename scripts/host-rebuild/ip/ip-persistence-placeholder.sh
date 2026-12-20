#!/bin/bash
# Provider address persistence is checked out of band, after shear-dev, with a GO.
# This placeholder does not call a provider and does not look up an address.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"

hr_require_workspace_tmpdir

if [[ $# -ne 0 ]]; then
  hr_die "usage: ip-persistence-placeholder.sh"
fi

echo "ip-persistence: deferred"
echo "provider API: placeholder"
