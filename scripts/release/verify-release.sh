#!/usr/bin/env bash
# Check release files you downloaded, from any host or mirror, before you run them.
#
#   verify-release.sh [--dir <folder>] [--all] [--sums <file>] [--also <file> ...]
#                     [--sig <file> --key <file>]
#
#   --dir   the folder that holds the files you downloaded (default: this folder)
#   --all   the folder must hold every file the sums file names. Without it a file that is not
#           here is named and passed over, so that one pack can be checked by itself.
#   --sums  the sums file of the release (default: SHA256SUMS.txt, then SHA256SUMS, in --dir)
#   --also  the same sums file got from another place (a second mirror, a friend, a pinned
#           post): it must name the same files with the same sums. Give it as often as you
#           have copies. Sums that agree across places that do not share a host are the check
#           that works when a release is not signed.
#   --sig   a signature of the sums file, with --key, the public key it must be made with:
#           *.sig for signify, *.minisig for minisign, *.asc or *.gpg for GnuPG. The key is yours to get
#           and to trust; this script only checks that this key signed this sums file.
#
# It reads files and prints what it found. It downloads nothing, installs nothing and
# publishes nothing. Exit 0: every file here is named by the sums file and has that sum, every
# copy of the sums file agrees, and the signature (when one was given) is good. Exit 1: a sum
# or a signature differs, a named file is not here (with --all), or a file here is not named by the sums file (it says NOT CHECKED
# for each: nothing vouches for such a file; a signature of the sums file that lies beside it
# is passed over, and is checked only when given with --sig). Exit 2: it could not check (a file or a tool is
# missing).
set -uo pipefail

say() { printf '%s\n' "$*"; }
cannot() { printf 'verify-release: %s\n' "$*" >&2; exit 2; }

DIR="."; ALL=0; SUMS=""; SIG=""; KEY=""; ALSO=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) shift; [ $# -gt 0 ] || cannot "--dir needs a folder"; DIR="$1" ;;
    --all) ALL=1 ;;
    --sums) shift; [ $# -gt 0 ] || cannot "--sums needs a file"; SUMS="$1" ;;
    --also) shift; [ $# -gt 0 ] || cannot "--also needs a file"; ALSO+=("$1") ;;
    --sig) shift; [ $# -gt 0 ] || cannot "--sig needs a file"; SIG="$1" ;;
    --key) shift; [ $# -gt 0 ] || cannot "--key needs a file"; KEY="$1" ;;
    --help|-h) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) cannot "unknown option \"$1\"" ;;
  esac
  shift
done
[ -d "$DIR" ] || cannot "no such folder: $DIR"
if [ -z "$SUMS" ]; then
  for name in SHA256SUMS.txt SHA256SUMS; do [ -f "$DIR/$name" ] && SUMS="$DIR/$name" && break; done
fi
[ -n "$SUMS" ] && [ -f "$SUMS" ] || cannot "no sums file: put SHA256SUMS.txt from the release beside the files, or name it with --sums"
command -v sha256sum >/dev/null 2>&1 || cannot "sha256sum is not on this machine"
if { [ -n "$SIG" ] && [ -z "$KEY" ]; } || { [ -z "$SIG" ] && [ -n "$KEY" ]; }; then cannot "--sig and --key go together"; fi

# The sums file as "sum  name" lines, checked: 64 hex digits, a plain file name, none twice.
rows() {
  awk '
    { sub(/\r$/, "") }
    /^[[:space:]]*$/ { next }
    { sum = $1; name = $2; sub(/^\*/, "", name) }
    NF != 2 || length(sum) != 64 || sum ~ /[^0-9a-fA-F]/ || name ~ /\// || name == "" || name == "." || name == ".." { bad = 1; exit }
    seen[name]++ { bad = 1; exit }
    { print tolower(sum) "  " name }
    END { if (bad) exit 3 }
  ' "$1" | LC_ALL=C sort -k2
  return "${PIPESTATUS[0]}"
}
WANT="$(rows "$SUMS")" || cannot "not a sums file: $SUMS"
[ -n "$WANT" ] || cannot "the sums file names no file: $SUMS"

BAD=0
# 1. Every copy of the sums file agrees.
for other in ${ALSO[@]+"${ALSO[@]}"}; do
  [ -f "$other" ] || cannot "no such file: $other"
  THEIRS="$(rows "$other")" || cannot "not a sums file: $other"
  if [ "$THEIRS" = "$WANT" ]; then say "same sums: $other"; else say "DIFFERS: $other does not name the same files with the same sums"; BAD=1; fi
done

# 2. The signature of the sums file, when one was given.
if [ -n "$SIG" ]; then
  [ -f "$SIG" ] || cannot "no such file: $SIG"
  [ -f "$KEY" ] || cannot "no such file: $KEY"
  # A signature is "ok" only when the tool for its kind said so, and "bad" only when that
  # tool said no. With no such tool here it was not checked, and the run stops.
  good() { say "signature ok: $(basename "$SIG") was made with the key you gave"; }
  wrong() { say "BAD SIGNATURE: $(basename "$SIG") is not this key's signature of $(basename "$SUMS")"; BAD=1; }
  case "$SIG" in
    *.asc|*.gpg)
      command -v gpg >/dev/null 2>&1 || cannot "gpg (GnuPG) is not on this machine: the signature was not checked"
      RING="$(mktemp -d)"; trap 'rm -rf "$RING"' EXIT
      gpg --homedir "$RING" --batch --quiet --no-default-keyring --keyring "$RING/key.kbx" --import "$KEY" >/dev/null 2>&1 \
        || cannot "gpg could not read the key file $KEY: the signature was not checked"
      if gpg --homedir "$RING" --batch --quiet --no-default-keyring --keyring "$RING/key.kbx" --trust-model always --verify "$SIG" "$SUMS" >/dev/null 2>&1; then good; else wrong; fi ;;
    *.sig)
      # (signify-openbsd where the name signify belongs to another program; a plain signify
      # only when it is the signature tool: its usage names -V.)
      TOOL=""
      if command -v signify-openbsd >/dev/null 2>&1; then TOOL="signify-openbsd"
      elif command -v signify >/dev/null 2>&1 && { signify 2>&1 || true; } | grep -q -- '-V'; then TOOL="signify"; fi
      [ -n "$TOOL" ] || cannot "signify is not on this machine (a *.sig is a signify signature): the signature was not checked"
      if "$TOOL" -V -q -p "$KEY" -x "$SIG" -m "$SUMS" >/dev/null 2>&1; then good; else wrong; fi ;;
    *.minisig)
      command -v minisign >/dev/null 2>&1 || cannot "minisign is not on this machine (a *.minisig is a minisign signature): the signature was not checked"
      if minisign -V -q -p "$KEY" -x "$SIG" -m "$SUMS" >/dev/null 2>&1; then good; else wrong; fi ;;
    *) cannot "a signature is *.sig (signify), *.minisig (minisign), or *.asc or *.gpg (GnuPG): $SIG" ;;
  esac
else
  say "not signed: no signature was given. The sums are as good as the place you got them from;"
  say "            get the sums file from a second place and give it with --also."
fi

# 3. Every file here that the sums file names.
HERE=0; MISSING=0
while IFS= read -r row; do
  sum="${row%%  *}"; name="${row#*  }"
  if [ ! -f "$DIR/$name" ]; then
    MISSING=$((MISSING + 1))
    if [ "$ALL" = 1 ]; then say "MISSING: $name"; else say "not here, so not checked: $name"; fi
    continue
  fi
  HERE=$((HERE + 1))
  have="$(sha256sum "$DIR/$name" | cut -d' ' -f1)"
  if [ "$have" = "$sum" ]; then say "ok: $name"; else say "DIFFERS: $name (have $have, the sums file says $sum). Do not run this file."; BAD=1; fi
done <<EOF_ROWS
$WANT
EOF_ROWS
[ "$HERE" -gt 0 ] || cannot "none of the files the sums file names is in $DIR"

# 4. Every file here that the sums file does not name: nothing was checked for it. (Not the
#    sums file, its copies, the signature or the key; not a signature of the sums file that
#    lies beside it under its name, which is no file to run; not folders.)
UNNAMED=0
for f in "$DIR"/* "$DIR"/.[!.]* "$DIR"/..?*; do
  [ -f "$f" ] || continue
  mine=0
  for known in "$SUMS" ${ALSO[@]+"${ALSO[@]}"} ${SIG:+"$SIG"} ${KEY:+"$KEY"}; do
    if [ "$f" -ef "$known" ]; then mine=1; fi
  done
  [ "$mine" = 0 ] || continue
  base="${f##*/}"
  case "$base" in "${SUMS##*/}.sig"|"${SUMS##*/}.minisig"|"${SUMS##*/}.asc"|"${SUMS##*/}.gpg") continue ;; esac
  named=0
  while IFS= read -r row; do
    if [ "${row#*  }" = "$base" ]; then named=1; fi
  done <<EOF_NAMES
$WANT
EOF_NAMES
  if [ "$named" = 0 ]; then
    say "NOT CHECKED: $base (the sums file does not name it: nothing here says it is a file of the release. Do not run it, or move it out of this folder.)"
    UNNAMED=$((UNNAMED + 1))
  fi
done
say "$HERE checked, $MISSING named in the sums file and not here, $UNNAMED here and not named"
[ "$BAD" = 0 ] || { say "FAILED: see above"; exit 1; }
[ "$UNNAMED" = 0 ] || { say "FAILED: files that were not checked, see above"; exit 1; }
if [ "$ALL" = 1 ] && [ "$MISSING" -gt 0 ]; then
  if [ "$MISSING" = 1 ]; then say "FAILED: 1 file of the release is not here, see above"; else say "FAILED: $MISSING files of the release are not here, see above"; fi
  exit 1
fi
say "all good"
