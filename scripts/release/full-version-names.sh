#!/usr/bin/env bash
# Hold a release folder to the written list of its file names, and refuse a file whose name
# does not carry a full three-part version (11.3.2, not 11.3). Each product goes out under its
# own full version, so that a file says by its name which release of that product it is. Run it
# on the folder of release files before anything is uploaded:
#
#   full-version-names.sh --dir <folder with the release files> --names <list>
#
# <list>: a text file with the file names of this release, one a line, written out for this
# release by the one who makes it (lines that are empty or begin with # are passed over). The
# folder must hold those files and no other, and no folder or link within it: a full version that is
# not the one written down is refused as a file that is not on the list. The sums file and a
# signature of it (SHA256SUMS*) are not listed and not asked for a version; PKGBUILD is
# listed, and is not asked for a version (its name is set by the system that reads it).
# A name passes when it holds one three-part version. A second number elsewhere in the name
# is not judged: the written list is what holds the right version.
# It goes by the names alone: what a file holds it does not read. It reads the folder and the
# list and changes nothing. Exit 0 and one "ok" line, or exit 2 with the files named or with
# what is wrong.
set -euo pipefail
cannot() { printf 'full-version-names: %s\n' "$*" >&2; exit 2; }
DIR=""; NAMES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) shift; [ $# -gt 0 ] || cannot "--dir needs a folder"; DIR="$1" ;;
    --names) shift; [ $# -gt 0 ] || cannot "--names needs a file"; NAMES="$1" ;;
    --help|-h) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) cannot "unknown option \"$1\"" ;;
  esac
  shift
done
[ -n "$DIR" ] && [ -d "$DIR" ] || cannot "name the folder of release files with --dir"
[ -n "$NAMES" ] || cannot "name the list of this release's file names with --names"
[ -f "$NAMES" ] || cannot "no such list: $NAMES"
# The list: one name a line. The byte mark some editors put at the start of a file, blanks at
# the end of a line and a line's end of either kind are no part of a name. A list saved with
# two bytes a letter (as Windows PowerShell's > does) cannot be read so, and is refused.
case "$(LC_ALL=C od -An -tx1 -N2 "$NAMES" | tr -d '[:space:]')" in
  fffe|feff) cannot "the list is not plain text: save it as UTF-8" ;;
esac
MARK=$'\xef\xbb\xbf'
LIST="$(LC_ALL=C sed -e "1s/^$MARK//" -e 's/[[:space:]]*$//' -e '/^$/d' -e '/^#/d' "$NAMES")" || cannot "the list could not be read"
[ -n "$LIST" ] || cannot "the list names no file"
case "$LIST" in */*) cannot "the list holds file names, not paths" ;; esac
case $'\n'"$LIST" in *$'\n'SHA256SUMS*) cannot "the sums file is not listed: take SHA256SUMS out of the list" ;; esac
listed() { printf '%s\n' "$LIST" | LC_ALL=C grep -qxF -- "$1"; }
COUNT=0; BAD=""; OFF=""; HERE=""; BUT=""
for path in "$DIR"/* "$DIR"/.[!.]* "$DIR"/..?*; do
  # (A pattern that fits nothing stands for itself: there is no such entry.)
  [ -e "$path" ] || [ -L "$path" ] || continue
  name="${path##*/}"
  # (A link is no file of a release, though it leads to one: what would be published is the link.)
  if [ -L "$path" ] || [ ! -f "$path" ]; then
    OFF="$OFF  not a file: $name"$'\n'
    HERE="$HERE$name"$'\n'
    continue
  fi
  case "$name" in SHA256SUMS*) continue ;; esac
  COUNT=$((COUNT + 1))
  HERE="$HERE$name"$'\n'
  listed "$name" || OFF="$OFF  not on the list: $name"$'\n'
  if [ "$name" = PKGBUILD ]; then BUT=1; continue; fi
  # Three runs of digits joined by dots, and no part of a longer number: no digit or dot before
  # them, and after them no digit and no dot with a digit (a dot with letters is the file's kind).
  if ! printf '%s\n' "$name" | LC_ALL=C grep -qE '(^|[^0-9.])[0-9]+\.[0-9]+\.[0-9]+([^0-9.]|\.[^0-9]|$)'; then
    BAD="$BAD  $name"$'\n'
  fi
done
while IFS= read -r want; do
  printf '%s' "$HERE" | LC_ALL=C grep -qxF -- "$want" || OFF="$OFF  listed and not here: $want"$'\n'
done <<LISTED
$LIST
LISTED
if [ -n "$BAD" ]; then
  printf 'full-version-names: a release file must carry its full version (three parts, as 11.3.2) in its name. Not to be uploaded:\n' >&2
  printf '%s' "$BAD" >&2
fi
if [ -n "$OFF" ]; then
  printf 'full-version-names: the folder does not hold the files of the list, and those alone. Not to be uploaded:\n' >&2
  printf '%s' "$OFF" >&2
fi
[ -z "$BAD$OFF" ] || exit 2
if [ -n "$BUT" ]; then
  printf 'ok: %s release files, as listed; each but PKGBUILD has a full version in its name\n' "$COUNT"
else
  printf 'ok: %s release files, as listed, each with a full version in its name\n' "$COUNT"
fi
