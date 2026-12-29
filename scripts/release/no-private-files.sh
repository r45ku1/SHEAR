#!/usr/bin/env bash
# Refuse a tag (or any commit) that holds a private test, or whose history ever held one.
# A private test is a file whose name ends in .private.test.js or _private_test.dart (in
# letters of either case): it runs in every private run and is never published. A push
# publishes the history too, so a file that a later commit took out again is still refused.
# Run it from the repository, before any push:
#
#   no-private-files.sh <tag or commit>
#
# It goes by the names of files alone: what a file holds is not read. It reads the repository
# and changes nothing. Exit 0 and one "ok" line, or exit 2 with the files named or with what
# is wrong.
set -euo pipefail
cannot() { printf 'no-private-files: %s\n' "$*" >&2; exit 2; }
[ $# -eq 1 ] || cannot "name one tag or commit"
REF="$1"
case "$REF" in -*|*[!A-Za-z0-9._/-]*) cannot "a tag or commit is letters, digits, dots, dashes, underscores and slashes" ;; esac
# No replace ref is read, in any git call below: the tag and its commits are taken as they are.
export GIT_NO_REPLACE_OBJECTS=1
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || cannot "run it from the repository"
COMMIT="$(git rev-parse -q --verify "$REF^{commit}" 2>/dev/null)" || cannot "no such tag or commit here: $REF"
# A clone without its whole history cannot answer for the history.
[ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = false ] || cannot "this clone does not hold the whole history (use a full clone), or this git is older than 2.15"
# Every file that ever came into the history of the commit, those of its own tree among them,
# under its name as it is (not in quotes) and from the top of the repository. A file that came by
# a rename counts as one that came, and so does one that a merge itself brought in. The reader's
# own git settings and replace refs change nothing, and a git or a search that fails is no "ok".
EVER="$(git -c core.quotepath=false -c log.showRoot=true -c diff.relative=false -c log.diffMerges=separate \
  log --format= --name-only --no-renames --diff-filter=A -m "$COMMIT")" || cannot "git could not read the history of $REF"
PRIVATE='(\.private\.test\.js|_private_test\.dart)"?$'
FOUND="$(printf '%s\n' "$EVER" | LC_ALL=C grep -aiE "$PRIVATE")" || [ $? -eq 1 ] || cannot "the names could not be searched"
if [ -n "$FOUND" ]; then
  printf 'no-private-files: %s holds a private test, or its history did. Not to be pushed:\n' "$REF" >&2
  printf '%s\n' "$FOUND" | LC_ALL=C sort -u | LC_ALL=C sed 's/^/  /' >&2
  exit 2
fi
printf 'ok: no private test in %s or in its history\n' "$REF"
