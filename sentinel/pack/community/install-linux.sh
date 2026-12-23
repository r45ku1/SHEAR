#!/usr/bin/env bash
# Shear Sentinel: install a node as a Linux service from the release tarball, in one command.
#
#   sudo bash install-linux.sh shear-sentinel-<version>-linux-x64.tar.gz [--start]
#
# What it does, in order, and nothing else:
#   1. checks the tarball's SHA-256 against the sums file beside it (SHA256SUMS.txt, SHA256SUMS
#      or <tarball>.sha256); with no sums file, or a sum that differs, it stops;
#   2. unpacks the pack to /opt/shear-sentinel (a pack already there is moved aside, not deleted);
#      on a system whose glibc is older than the pack needs (its runtime/GLIBC) it stops first,
#      with the node that was there left as it is;
#   3. makes the user "shear" and installs the unit shear-sentinel.service the pack carries
#      (a unit you changed yourself is kept, and the pack's is put beside it as .new);
#   4. with --start: stops a node that is running, enables the unit and starts it. Without
#      it the unit is installed, not enabled, as the packages leave it, and a node that is
#      running is not upgraded: stop it first or give --start.
# The node keeps its chain in /var/lib/shear. It listens for other nodes on port 30303; open
# that port for incoming connections if you want other nodes to reach yours. Nothing else
# needs to be open: wallets and miners are served on this machine only.
#
# It is for packs of 11.3.1 or newer. It needs systemd, running, and says so before it changes anything on a machine without it.
# A unit you masked is left masked: the script stops. If the new pack cannot be put in place,
# the one that was there is put back.
# A node that a package installed (deb, rpm, Arch) is upgraded with the package: the script
# stops when a package owns /opt/shear-sentinel. It also stops while a program from that
# folder runs outside shear-sentinel.service (a node started by hand, or by a unit of another
# name): stop that one yourself first.
#
# --root <folder> installs under that folder and touches no service manager (a dry run): it
# prints what a real run would run. The folder is not "/".
# --prefix <folder> is a real run with its files under that folder, for trying the script
# out: the user is still made on this machine and this machine's service manager is used,
# as in any real run. So with --start a node that runs on this machine as
# shear-sentinel.service IS STOPPED and started again, and without --start the run stops
# while that node runs. Use --root for a run that touches no service.

set -euo pipefail
umask 022

say() { printf '%s\n' "$*"; }
stop() { printf 'install-linux: %s\n' "$*" >&2; exit 2; }
run() { if [ "$DRY" = 1 ]; then say "would run: $*"; else "$@"; fi; }

TARBALL=""; START=0; ROOT=""; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --start) START=1 ;;
    --root) shift; { [ $# -gt 0 ] && [ -n "$1" ]; } || stop "--root needs a folder"; ROOT="$1"; DRY=1 ;;
    --prefix) shift; { [ $# -gt 0 ] && [ -n "$1" ]; } || stop "--prefix needs a folder"; ROOT="$1" ;;
    --help|-h) sed -n '2,/^$/p' "$0" | sed -n 's/^# \{0,1\}//p'; exit 0 ;;
    -*) stop "unknown option \"$1\"" ;;
    *) [ -z "$TARBALL" ] || stop "one tarball only"; TARBALL="$1" ;;
  esac
  shift
done
[ -n "$TARBALL" ] || stop "name the release tarball (shear-sentinel-<version>-linux-x64.tar.gz)"
[ -f "$TARBALL" ] || stop "no such file: $TARBALL"
case "$(basename "$TARBALL")" in
  shear-sentinel-*-linux-x64.tar.gz) ;;
  *) stop "not a Shear Sentinel Linux tarball: $(basename "$TARBALL")" ;;
esac
if [ "$DRY" = 0 ] && [ "$(id -u)" != 0 ]; then stop "run as root (sudo), or give --root <folder> for a dry run"; fi
# (A dry run under "/" would be no dry run: it would write this machine's own folders.)
if [ "$DRY" = 1 ]; then
  case "$ROOT" in *[!/]*) ;; *) stop "--root $ROOT is this machine itself: give another folder" ;; esac
  if [ -d "$ROOT" ] && [ "$(cd "$ROOT" && pwd -P)" = / ]; then stop "--root $ROOT is this machine itself: give another folder"; fi
fi
# What a real run needs of this machine, asked before anything is changed.
DEST="$ROOT/etc/systemd/system/shear-sentinel.service"
if [ "$DRY" = 0 ]; then
  command -v systemctl >/dev/null 2>&1 || stop "this machine has no systemctl: this script installs a systemd service. Nothing was changed. Without systemd, unpack the tarball and run ./shear-sentinel yourself."
  systemctl show --property=Version >/dev/null 2>&1 || stop "systemd is not running on this machine (systemctl cannot speak to it): this script installs a systemd service. Nothing was changed. Without systemd, unpack the tarball and run ./shear-sentinel yourself."
  if ! id shear >/dev/null 2>&1; then
    command -v useradd >/dev/null 2>&1 || stop "this machine has no useradd, to make the user \"shear\". Nothing was changed. Make the user and its group yourself, then run this again."
  fi
fi
# (A unit that is a link is the operator's doing: masked, a link to nothing, or kept elsewhere.)
if [ -L "$DEST" ]; then stop "shear-sentinel.service is masked, or is a link of your own making: it is left as it is and nothing was changed. If it is masked and you want the node installed, unmask it first (systemctl unmask shear-sentinel); a link of your own, replace with the file it points to."; fi

# 1. The sum, of a copy of the tarball that is this run's own (so the file that is checked is
#    the file that is unpacked, whoever else can write where the tarball lies).
DIR="$(cd "$(dirname "$TARBALL")" && pwd)"
NAME="$(basename "$TARBALL")"
WORK="$(mktemp -d)"
TMP=""
STOPPED=0
OPT="$ROOT/opt/shear-sentinel"
OLD=""
# However the run ends. (Between the two moves of the swap below there is no pack in its place:
# a run that is broken off or fails there puts the pack that was there back first.)
leave() {
  trap '' INT TERM HUP
  if [ -n "$OLD" ] && [ -e "$OLD" ] && [ ! -e "$OPT" ]; then
    if mv "$OLD" "$OPT"; then printf 'install-linux: the new pack is not in place: the pack that was there was put back, and nothing else was changed\n' >&2
    else printf 'install-linux: the new pack is not in place, and the pack that was there is at %s: move it back to %s\n' "$OLD" "$OPT" >&2; fi
  fi
  rm -rf "$WORK" ${TMP:+"$TMP"}
  if [ "$STOPPED" = 1 ]; then printf 'install-linux: the node was stopped and is NOT running. When what failed is put right: systemctl start shear-sentinel\n' >&2; fi
}
trap leave EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
cp "$DIR/$NAME" "$WORK/$NAME"
HAVE="$(sha256sum "$WORK/$NAME" | cut -d' ' -f1)"
WANT=""
# (A line of one word is a sum only in the file of this one tarball, <tarball>.sha256.)
for sums in "$DIR/SHA256SUMS.txt" "$DIR/SHA256SUMS" "$DIR/$NAME.sha256"; do
  [ -f "$sums" ] || continue
  ONE=0; [ "$sums" = "$DIR/$NAME.sha256" ] && ONE=1
  WANT="$(awk -v n="$NAME" -v one="$ONE" '{ sub(/\r$/, ""); f=$2; sub(/^\*/, "", f); if (f == n || (one == 1 && NF == 1)) { print $1; exit } }' "$sums")"
  [ -n "$WANT" ] && break
done
[ -n "$WANT" ] || stop "no SHA-256 for $NAME: put SHA256SUMS.txt from the release page beside the tarball"
WANT="$(printf '%s' "$WANT" | tr 'A-F' 'a-f')"
[ "$HAVE" = "$WANT" ] || stop "SHA-256 differs for $NAME: have $HAVE, the sums file says $WANT. Do not install this file."
say "sum ok: $NAME"

# 2. The pack. (A node that is running is stopped first, with --start; without it a running
#    node is not upgraded under its feet: the run stops here and says so.)
if [ "$DRY" = 0 ] && [ "$START" = 0 ] && systemctl is-active --quiet shear-sentinel.service 2>/dev/null; then
  stop "the node is running. Give --start to have it stopped, upgraded and started again, or stop it first: systemctl stop shear-sentinel"
fi
if [ "$DRY" = 1 ] && [ "$START" = 0 ]; then say "a real run stops here when the node is running: it is not upgraded without --start"; fi
mkdir -p "$ROOT/opt"
TMP="$(mktemp -d "$ROOT/opt/.shear-sentinel.XXXXXX")"
tar -xzf "$WORK/$NAME" -C "$TMP" --no-same-owner
TOP="$TMP/${NAME%.tar.gz}"
[ -x "$TOP/shear-sentinel" ] || stop "the tarball does not hold a Shear Sentinel pack"
UNIT="$(find "$TOP" -maxdepth 3 -name shear-sentinel.service -type f | head -n 1)"
[ -n "$UNIT" ] || stop "the pack carries no shear-sentinel.service"
# (The pack's launcher asks the same at every start; here it is asked before a node is stopped.)
NEED="$(sed -n '1s/^\([0-9][0-9]*\.[0-9][0-9]*\)[.0-9]*$/\1/p' "$TOP/runtime/GLIBC" 2>/dev/null || true)"
[ -n "$NEED" ] || stop "this installer is for 11.3.1 or newer packs: $NAME does not say which glibc it needs (runtime/GLIBC). Nothing was changed."
GLIBC="$(getconf GNU_LIBC_VERSION 2>/dev/null | sed -n '1s/^glibc \([0-9][0-9]*\.[0-9][0-9]*\).*$/\1/p' || true)"
[ -n "$GLIBC" ] || GLIBC="$(ldd --version 2>/dev/null | sed -n '1s/^ldd (.*) \([0-9][0-9]*\.[0-9][0-9]*\).*$/\1/p' || true)"
if [ -z "$GLIBC" ] || [ "${GLIBC%.*}" -lt "${NEED%.*}" ] || { [ "${GLIBC%.*}" -eq "${NEED%.*}" ] && [ "${GLIBC#*.}" -lt "${NEED#*.}" ]; }; then
  stop "Shear Sentinel needs glibc $NEED or newer; this system has ${GLIBC:-no glibc}. Debian 12 and Ubuntu 22.04 are not supported in this release. Nothing was changed."
fi
# (A pack a package put there is the package's to upgrade: put over it, the package's own
# removal would later take this pack's files away by their paths.)
if [ "$DRY" = 0 ] && [ -e "$OPT" ]; then
  OWNER=""
  if command -v dpkg-query >/dev/null 2>&1; then OWNER="$(dpkg-query -S "$OPT" 2>/dev/null | sed -n '1s/[:,].*$//p' || true)"; fi
  if [ -z "$OWNER" ] && command -v rpm >/dev/null 2>&1; then OWNER="$(rpm -qf --qf '%{NAME}\n' "$OPT" 2>/dev/null | sed -n '1p' || true)"; case "$OWNER" in *" "*) OWNER="" ;; esac; fi
  if [ -z "$OWNER" ] && command -v pacman >/dev/null 2>&1; then OWNER="$(pacman -Qoq "$OPT" 2>/dev/null | sed -n '1p' || true)"; fi
  [ -z "$OWNER" ] || stop "$OPT was installed by the package $OWNER: upgrade it with the package, not with this script. Nothing was changed."
  # (A program of the pack that the service does not hold, such as a node started by hand or
  # by a unit of another name, would go on running while its folder is changed under it.)
  for P in /proc/[0-9]*; do
    EXE="$(readlink "$P/exe" 2>/dev/null || true)"
    case "$EXE" in "$OPT"/*) ;; *) continue ;; esac
    if grep -q '/shear-sentinel\.service$' "$P/cgroup" 2>/dev/null; then continue; fi
    stop "a program of $OPT is running outside shear-sentinel.service (process ${P#/proc/}): stop it first. Nothing was changed."
  done
fi
# (Whatever the umask of the one who runs this, the node's user can enter and read the pack.)
chmod -R u+rwX,go+rX,go-w "$TOP"
# (A node that is not running, or no unit yet on a first install: nothing to stop. One that
# is running and cannot be stopped: nothing is moved.)
if [ "$START" = 1 ] && [ "$DRY" = 1 ]; then run systemctl stop shear-sentinel.service; fi
if [ "$START" = 1 ] && [ "$DRY" = 0 ] && systemctl is-active --quiet shear-sentinel.service 2>/dev/null; then
  systemctl stop shear-sentinel.service || stop "the node could not be stopped: nothing was changed"
  STOPPED=1
fi
if [ -e "$OPT" ]; then
  OLD="$OPT.old.$(date -u +%Y%m%dT%H%M%SZ)"
  # (Two upgrades in one second: the name is taken.)
  while [ -e "$OLD" ]; do OLD="$OLD.1"; done
  mv "$OPT" "$OLD"
  say "the pack that was there is now $OLD"
fi
mv "$TOP" "$OPT" || stop "the new pack could not be put in place"
say "installed: $OPT"

# 3. The user and the unit. A unit that is there and is not the pack's own (the operator
#    changed it: a proxy, another folder) is kept as it is, and the pack's unit is put beside it.
mkdir -p "$ROOT/etc/systemd/system"
NEW="$OPT/${UNIT#"$TOP"/}"
WAS=""
[ -n "$OLD" ] && WAS="$(find "$OLD" -maxdepth 3 -name shear-sentinel.service -type f | head -n 1)"
if [ -f "$DEST" ] && ! cmp -s "$DEST" "$NEW" && ! { [ -n "$WAS" ] && cmp -s "$DEST" "$WAS"; }; then
  install -m 0644 "$NEW" "$DEST.new"
  say "your own shear-sentinel.service was kept: it is not the unit a pack installed. The unit of this pack is beside it: $DEST.new"
else
  install -m 0644 "$NEW" "$DEST"
  rm -f "$DEST.new"
fi
if [ "$DRY" = 1 ]; then
  say "dry run under $ROOT: no user made, no service touched"
  run useradd --system --user-group --home-dir /var/lib/shear --shell /usr/sbin/nologin shear
elif ! id shear >/dev/null 2>&1; then
  # (--user-group: the unit runs as the group "shear" too, which not every system makes of itself.)
  run useradd --system --user-group --home-dir /var/lib/shear --shell /usr/sbin/nologin shear
fi
run systemctl daemon-reload

# 4. Start, when asked.
if [ "$START" = 1 ]; then
  run systemctl enable shear-sentinel.service
  run systemctl start shear-sentinel.service
  STOPPED=0
  [ "$DRY" = 1 ] || say "started. Its log: journalctl -u shear-sentinel -f"
else
  say "installed, not started. Start it: systemctl enable --now shear-sentinel"
fi
if [ -n "$OLD" ]; then say "the pack that was there before is kept at $OLD: remove it when the new one runs well"; fi
