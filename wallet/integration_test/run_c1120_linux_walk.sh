#!/usr/bin/env bash
# Runs the combined-1120 platform walk (c1120_platform_walk_test.dart) on the
# Linux desktop shell under Xvfb, in one of four variants:
#
#   stub       the walk's NoBiometrics stub, no D-Bus session
#   keyring    production DeviceBiometrics; a D-Bus session with gnome-keyring
#              started and unlocked for this run only (stopped by PID at exit)
#   locked     production DeviceBiometrics; a standard D-Bus session and no
#              keyring started (the bus may auto-start a locked keyring)
#   nokeyring  production DeviceBiometrics; a D-Bus session whose only service
#              directory is empty, so no Secret Service exists at all
#
# Usage: run_c1120_linux_walk.sh <variant> <screenshot dir>
# Run from wallet/. Needs xvfb-run; dbus-run-session for every variant but
# stub; gnome-keyring-daemon for keyring. XDG data, config, cache and runtime
# directories live under $TMPDIR for the run, so no user keyring or app data
# is read or written. Prints C1120_VARIANT_RC <variant> <rc> at the end.
set -uo pipefail

# r46d (FUX46d P3-3): every line this runner prints that carries a value (an
# argument, the whole flutter output) goes through hide_host_address, so the
# report names no host address and no machine folder. The filter file exports
# the function, so the D-Bus session shells below have it too.
#
# r46e (PA46e-2, PSA46e-H1): and nothing reaches stderr unfiltered either. A
# filter file that does not load says so in fixed words (bash's own error
# would name this script's folder). Once the filter is known to run, stderr as
# a whole goes through it (hide_stderr): mkdir's and chmod's errors, the D-Bus
# tools' words, and bash's own "<script path>: line N: ..." lines.
. "$(dirname "${BASH_SOURCE[0]}")/run_host_filter.sh" 2>/dev/null || { echo "run_host_filter.sh not found next to this script" >&2; exit 2; }
command -v perl >/dev/null || { echo "perl missing (the report filter needs it)" >&2; exit 2; }
echo ok | hide_host_address >/dev/null 2>&1 || { echo "the report filter does not run (run_host_filter.ps1 must be next to this script)" >&2; exit 2; }
hide_stderr
trap flush_hidden_stderr EXIT

VARIANT=${1:?variant: stub, keyring, locked or nokeyring}
SHOTS=${2:?screenshot dir}
TEST=integration_test/c1120_platform_walk_test.dart
[ -f "$TEST" ] || { echo "run from wallet/ ($TEST not found)" | hide_host_address >&2; exit 2; }
command -v xvfb-run >/dev/null || { echo "xvfb-run missing" >&2; exit 2; }

BASE=${TMPDIR:-/tmp}/c1120-$VARIANT-$$
# mkdir's own words go through the filtered stderr. A folder that cannot be
# made is a refusal, not a walk with no screenshots.
mkdir -p "$BASE" "$SHOTS" || { echo "the run folder or the screenshot dir cannot be made" >&2; rm -rf "$BASE"; exit 2; }
export XDG_DATA_HOME=$BASE/data XDG_CONFIG_HOME=$BASE/config XDG_CACHE_HOME=$BASE/cache XDG_RUNTIME_DIR=$BASE/run
mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" || { echo "the run folders cannot be made" >&2; rm -rf "$BASE"; exit 2; }
chmod 700 "$XDG_RUNTIME_DIR"

# flutter's words (stdout and stderr) reach the report only through the
# filter. The walk's exit code is flutter's (first in the pipe). A filter that
# failed may have dropped lines, so that is never a green walk: it is said,
# and a 0 from flutter becomes 6. r46e (FUX N-1): flutter's own non-zero code
# stays as it is (a failed filter used to turn every code into 6), the same
# rule as run_money_flow_linux.sh.
walk() { # bio keyring
  xvfb-run -a -s "-screen 0 1280x800x24" flutter test "$TEST" -d linux -r expanded \
    --dart-define=C1120_SHOT_DIR="$SHOTS" --dart-define=C1120_BIO="$1" --dart-define=C1120_KEYRING="$2" 2>&1 | hide_host_address
  local piped=("${PIPESTATUS[@]}")
  local rc=${piped[0]}
  if [ "${piped[1]}" != 0 ]; then
    echo "C1120_WALK the report filter failed: lines of the test output may be missing"
    [ "$rc" = 0 ] && rc=6
  fi
  return "$rc"
}

keyring_pids() { pgrep -x gnome-keyring-d || true; }

echo "C1120_VARIANT $VARIANT" | hide_host_address
rc=0
case "$VARIANT" in
  stub)
    walk stub no; rc=$?
    ;;
  keyring)
    command -v dbus-run-session >/dev/null || { echo "dbus-run-session missing" >&2; exit 2; }
    command -v gnome-keyring-daemon >/dev/null || { echo "gnome-keyring-daemon missing" >&2; exit 2; }
    [ -z "$(keyring_pids)" ] || { echo "a gnome-keyring daemon is already running; not starting another" >&2; exit 3; }
    export -f walk
    export TEST SHOTS
    dbus-run-session -- bash -c '
      set -uo pipefail
      pw=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d " \n")
      eval "$(printf %s "$pw" | gnome-keyring-daemon --unlock --components=secrets)"
      unset pw
      export GNOME_KEYRING_CONTROL
      kpid=""
      for _ in 1 2 3 4 5 6 7 8 9 10; do kpid=$(pgrep -n -x gnome-keyring-d) && break; sleep 0.5; done
      echo "keyring daemon started: ${kpid:+yes}" | hide_host_address
      walk device yes; r=$?
      if [ -n "$kpid" ]; then
        kill "$kpid" 2>/dev/null; sleep 1
        kill -0 "$kpid" 2>/dev/null && kill -9 "$kpid"
      fi
      exit $r'
    rc=$?
    ;;
  locked)
    command -v dbus-run-session >/dev/null || { echo "dbus-run-session missing" >&2; exit 2; }
    export -f walk
    export TEST SHOTS
    dbus-run-session -- bash -c 'walk device no'
    rc=$?
    ;;
  nokeyring)
    command -v dbus-run-session >/dev/null || { echo "dbus-run-session missing" >&2; exit 2; }
    # A session bus whose only service directory is empty: nothing can be
    # auto-started on it, so org.freedesktop.secrets does not exist.
    # The bus listens on an abstract socket: a path under a long run dir
    # exceeds the socket name limit.
    mkdir -p "$BASE/no-services" || { echo "the run folders cannot be made" >&2; rm -rf "$BASE"; exit 2; }
    cat > "$BASE/session-no-services.conf" <<EOF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <keep_umask/>
  <listen>unix:abstract=c1120-walk-bus-$$</listen>
  <auth>EXTERNAL</auth>
  <servicedir>$BASE/no-services</servicedir>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
EOF
    export -f walk
    export TEST SHOTS
    dbus-run-session --config-file="$BASE/session-no-services.conf" -- bash -c '
      if dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus \
           org.freedesktop.DBus.ListActivatableNames 2>/dev/null | grep -q -E "secrets|keyring"; then
        echo "the private bus can still activate a Secret Service" >&2; exit 5
      fi
      echo "private bus: no activatable Secret Service"
      walk device no'
    rc=$?
    ;;
  *)
    echo "unknown variant $VARIANT" | hide_host_address >&2; exit 2
    ;;
esac

left=$(keyring_pids)
if [ -n "$left" ] && [ "$VARIANT" != stub ]; then
  echo "C1120_KEYRING_LEFT yes"
  [ "$rc" = 0 ] && rc=7
else
  echo "C1120_KEYRING_LEFT no"
fi
rm -rf "$BASE"
echo "C1120_VARIANT_RC $VARIANT $rc" | hide_host_address
exit "$rc"
