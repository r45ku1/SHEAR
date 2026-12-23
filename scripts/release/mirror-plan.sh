#!/usr/bin/env bash
# Print the plan for putting one release on several hosts that do not depend on each other.
# It prints commands for a person to read and run. It runs none of them: this script never
# pushes, uploads or publishes anything.
#
#   mirror-plan.sh --tag <tag> --dir <folder with the release files and their sums file>
set -euo pipefail
cannot() { printf 'mirror-plan: %s\n' "$*" >&2; exit 2; }
TAG=""; DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) shift; [ $# -gt 0 ] || cannot "--tag needs a tag"; TAG="$1" ;;
    --dir) shift; [ $# -gt 0 ] || cannot "--dir needs a folder"; DIR="$1" ;;
    --help|-h) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --run|--push|--publish) cannot "this script prints the plan and runs nothing" ;;
    *) cannot "unknown option \"$1\"" ;;
  esac
  shift
done
[ -n "$TAG" ] || cannot "name the release tag with --tag"
case "$TAG" in *[!A-Za-z0-9._-]*) cannot "a tag is letters, digits, dots, dashes and underscores" ;; esac
[ -n "$DIR" ] && [ -d "$DIR" ] || cannot "name the folder of release files with --dir"
HERE="$(cd "$(dirname "$0")" && pwd)"
# (The folders as a shell reads them back, whatever is in their names: the lines below are
# for a person to paste.)
Q_DIR="$(printf '%q' "$DIR")"
Q_VERIFY="$(printf '%q' "$HERE/verify-release.sh")"
cat <<PLAN
# DRY RUN: nothing below was run. Read it, then run each step yourself.
#
# 0. Check the files once more, and keep the sums file: it is what every mirror must match.
bash $Q_VERIFY --dir $Q_DIR --all

# 1. The source, with its tag, to every git host. One remote for each; none is the master copy.
git push <github-remote> $TAG
git push <codeberg-remote> $TAG
git push <forgejo-remote> $TAG
#    A host that is gone later costs nothing: any clone holds the whole history and the tag.
#    For a copy that needs no host at all: git bundle create shear-$TAG.bundle $TAG

# 2. The release files and the sums file to each host's release page for $TAG, the same bytes
#    on each (upload by that host's own page or tool).

# 3. The same folder on IPFS: the address it prints is the folder's own hash, so the same files
#    give the same address on any machine, and anyone can pin it.
ipfs add -r --cid-version 1 $Q_DIR

# 4. From another machine, download from each mirror and check each against the sums file you
#    kept. A mirror whose files differ is not a mirror.
bash $Q_VERIFY --dir <folder you downloaded into> --all --also <the sums file you kept>

# 5. If the release is signed: put the signature of the sums file beside it on every mirror, and
#    publish the public key in more than one place that does not share a host.
PLAN
