#!/bin/bash
# Operator entry for the host-rebuild dry-run. The procedure is reinstall-from-image.sh.
set -euo pipefail

exec "$(CDPATH= cd -- "$(dirname "$0")" && pwd)/reinstall/reinstall-from-image.sh" "$@"
