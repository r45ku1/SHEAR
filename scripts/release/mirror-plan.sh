#!/usr/bin/env bash
# Print the plan for putting one release on several hosts that do not depend on each other.
# It prints commands for a person to read and run. It runs none of them: this script never
# pushes, uploads or publishes anything.
#
#   mirror-plan.sh --tag <tag> --dir <folder with the release files and their sums file>
#                  [--names <list of the file names>]
#
# --names is for the one who makes the release: the plan then checks the names of the files
# against that list first (full-version-names.sh). A copy of a release already out needs none.
set -euo pipefail
cannot() { printf 'mirror-plan: %s\n' "$*" >&2; exit 2; }
TAG=""; DIR=""; NAMES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) shift; [ $# -gt 0 ] || cannot "--tag needs a tag"; TAG="$1" ;;
    --dir) shift; [ $# -gt 0 ] || cannot "--dir needs a folder"; DIR="$1" ;;
    --names) shift; [ -n "${1-}" ] || cannot "--names needs a file"; NAMES="$1" ;;
    --help|-h) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
Q_PRIVATE="$(printf '%q' "$HERE/no-private-files.sh")"
Q_NAMES="$(printf '%q' "$HERE/full-version-names.sh")"
# (With a list of the file names, the check of the names is joined to step 0 and to step 3.
# With none, the plan is for a copy of a release already out, and only says how the one who
# makes a release checks the names.)
if [ -n "$NAMES" ]; then
  CHECK="bash $Q_NAMES --dir $Q_DIR --names $(printf '%q' "$NAMES")"
  JOINED="$CHECK && "
  WORDS="#    First their names: the folder holds the files of the written list and no other, each but
#    PKGBUILD with its full three-part version (the check says ok, or it says why not and
#    nothing is uploaded)."
  IPFS_WORDS="
#    The names are checked again first: a folder within this one would be published with it."
else
  JOINED=""
  WORDS="#    If you MAKE this release, first check the names of its files against the list you wrote:
#    bash $Q_NAMES --dir $Q_DIR --names <list of the file names>
#    A copy of a release already out needs only this:"
  IPFS_WORDS="
#    All that is in the folder is published, a folder within it too: it should hold the release
#    files and the sums file alone."
fi
cat <<PLAN
# DRY RUN: nothing below was run. Read it, then run each step yourself.
#
# 0. Check the files once more, and keep the sums file: it is what every mirror must match.
$WORDS
${JOINED}bash $Q_VERIFY --dir $Q_DIR --all

# 1. The source, with its tag, to every git host. One remote for each; none is the master copy.
#    Run from the repository. Each push goes only if the tag and its history hold no private
#    test (the check says ok, or it says why not and the push is not made).
bash $Q_PRIVATE $TAG && git push <github-remote> $TAG
bash $Q_PRIVATE $TAG && git push <codeberg-remote> $TAG
bash $Q_PRIVATE $TAG && git push <forgejo-remote> $TAG
#    A host that is gone later costs nothing: any clone holds the whole history and the tag.
#    For a copy that needs no host at all (it holds the same history, so the same check first):
#    bash $Q_PRIVATE $TAG && git bundle create shear-$TAG.bundle $TAG

# 2. The release files and the sums file to each host's release page for $TAG, the same bytes
#    on each (upload by that host's own page or tool).

# 3. The same folder on IPFS: the address it prints is the folder's own hash, so the same files
#    give the same address on any machine, and anyone can pin it.$IPFS_WORDS
${JOINED}ipfs add -r --cid-version 1 $Q_DIR

# 4. From another machine, download from each mirror and check each against the sums file you
#    kept. A mirror whose files differ is not a mirror.
bash $Q_VERIFY --dir <folder you downloaded into> --all --also <the sums file you kept>

# 5. If the release is signed: put the signature of the sums file beside it on every mirror, and
#    publish the public key in more than one place that does not share a host.
PLAN
