#!/usr/bin/env bash
# Runs the money-flow GUI leg (money_flow_gui_test.dart) on the Linux desktop
# shell under Xvfb, in PROFILE (flutter drive --profile with the standard
# integration_test driver: the frame gate judges profile and release only),
# against the net node/tests/real_path/fixtures/money_flow_serve.mjs serves
# (same host, or a loopback tunnel to it).
#
# Usage (from wallet/):
#   run_money_flow_linux.sh --rpc http://127.0.0.1:<proxy port> \
#     --probe http://127.0.0.1:<node rpc port> --seed-file <run dir>/alice.seed \
#     --bob <ssa1 dest> [--alice-spendable <units>] [--mode own-node|bare] \
#     [--send-she 0.1] [--checkpoint-b64 <b64>] [--debug] [--display xvfb|current]
#
# --display xvfb (the default) runs the app under xvfb-run, a software X
# server: its raster figures time software rendering. --display current runs
# it on the session's own display (a desktop, or WSLg, which draws through
# the GPU when Mesa's d3d12 driver is chosen: GALLIUM_DRIVER=d3d12), on X11
# (the run's XDG runtime dir is private, so a Wayland socket is not in it).
# The report names the display and the OpenGL renderer.
#
# --checkpoint-b64 is the fixture's checkpointB64, required with --mode bare
# (the wallet installs that pin, as a release build carries its own).
#
# --debug runs `flutter test` in debug instead (the frame gate then prints
# "FRAME GATE: debug build, not measured" and fails; money checks still run).
#
# The seed file is passed by path only (its content never reaches argv or a
# log). XDG data, config, cache, runtime and temp directories live under a
# run dir of their own, removed at exit. Peak memory of the app process
# (VmHWM, polled every 2 s from /proc by the app binary's path) is printed as
# MONEY_FLOW_MEM. Prints MONEY_FLOW_LINUX_RC <rc> at the end.
set -uo pipefail

# r46d (FUX46d P3-3): every line this runner prints that carries a value (an
# argument, a tool's answer, the whole flutter output) goes through
# hide_host_address, so the report names no host address and no machine
# folder. A line of fixed words needs no filter.
#
# r46e (PA46e-2, PSA46e-H1): and nothing reaches stderr unfiltered either. A
# filter file that does not load says so in fixed words (bash's own error
# would name this script's folder). Once the filter is known to run, stderr as
# a whole goes through it (hide_stderr): mktemp's, mkdir's and chmod's errors,
# and bash's own "<script path>: line N: ..." lines (an option with no value).
. "$(dirname "${BASH_SOURCE[0]}")/run_host_filter.sh" 2>/dev/null || { echo "run_host_filter.sh not found next to this script" >&2; exit 2; }
command -v perl >/dev/null || { echo "perl missing (the report filter needs it)" >&2; exit 2; }
echo ok | hide_host_address >/dev/null 2>&1 || { echo "the report filter does not run (run_host_filter.ps1 must be next to this script)" >&2; exit 2; }
hide_stderr
trap flush_hidden_stderr EXIT

RPC='' PROBE='' SEED_FILE='' BOB='' ALICE='' MODE=own-node SEND_SHE=0.1 DEBUG=no PIN='' DISPLAY_MODE=xvfb
while [ $# -gt 0 ]; do
  case "$1" in
    --rpc) RPC=${2:?}; shift 2 ;;
    --probe) PROBE=${2:?}; shift 2 ;;
    --seed-file) SEED_FILE=${2:?}; shift 2 ;;
    --bob) BOB=${2:?}; shift 2 ;;
    --alice-spendable) ALICE=${2:?}; shift 2 ;;
    --mode) MODE=${2:?}; shift 2 ;;
    --send-she) SEND_SHE=${2:?}; shift 2 ;;
    --checkpoint-b64) PIN=${2:?}; shift 2 ;;
    --debug) DEBUG=yes; shift ;;
    --display) DISPLAY_MODE=${2:?}; shift 2 ;;
    *) echo "unknown argument $1" | hide_host_address >&2; exit 2 ;;
  esac
done
case "$DISPLAY_MODE" in
  xvfb)
    command -v xvfb-run >/dev/null || { echo "xvfb-run missing" >&2; exit 2; }
    LAUNCH=(xvfb-run -a -s "-screen 0 1280x800x24")
    RENDERER='Xvfb, software'
    ;;
  current)
    [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || { echo "--display current needs DISPLAY or WAYLAND_DISPLAY (a desktop session, or WSLg)" >&2; exit 2; }
    [ -n "${DISPLAY:-}" ] || { echo "--display current needs DISPLAY (X11): the run's private XDG runtime dir holds no Wayland socket" >&2; exit 2; }
    export GDK_BACKEND=x11
    LAUNCH=()
    RENDERER=$(glxinfo -B 2>/dev/null | sed -n 's/^OpenGL renderer string: //p' | head -n 1)
    RENDERER=${RENDERER:-unknown (glxinfo missing)}
    ;;
  *) echo "--display must be xvfb or current" >&2; exit 2 ;;
esac
TEST=integration_test/money_flow_gui_test.dart
DRIVER=test_driver/integration_test.dart
[ -f "$TEST" ] && [ -f "$DRIVER" ] || { echo "run from wallet/ ($TEST or $DRIVER not found)" | hide_host_address >&2; exit 2; }
case "$RPC" in http://127.0.0.1:[0-9]*) ;; *) echo "--rpc must be http://127.0.0.1:<port>" >&2; exit 2 ;; esac
[ -z "$PROBE" ] && PROBE=$RPC
case "$PROBE" in http://127.0.0.1:[0-9]*) ;; *) echo "--probe must be http://127.0.0.1:<port>" >&2; exit 2 ;; esac
[ -r "$SEED_FILE" ] || { echo "--seed-file is not a readable file" >&2; exit 2; }
case "$BOB" in ssa1*) ;; *) echo "--bob must be an ssa1 dest" >&2; exit 2 ;; esac
case "$ALICE" in ''|[0-9]*) ;; *) echo "--alice-spendable is integer units" >&2; exit 2 ;; esac
case "$MODE" in own-node|bare) ;; *) echo "--mode is own-node or bare" >&2; exit 2 ;; esac
case "$PIN" in *[!A-Za-z0-9+/=]*) echo "--checkpoint-b64 is base64" >&2; exit 2 ;; esac
if [ "$MODE" = bare ] && [ -z "$PIN" ]; then echo "--mode bare needs --checkpoint-b64 (the fixture's checkpointB64)" >&2; exit 2; fi

# mktemp's and mkdir's own words go through the filtered stderr. A run folder
# that cannot be made is a refusal.
BASE=$(mktemp -d "${TMPDIR:-/tmp}/money-flow-linux-XXXXXX") || { echo "the run temp folder cannot be made" >&2; exit 2; }
POLLER=''
# Last of all, the filter's last stderr lines are waited for.
cleanup() {
  [ -n "$POLLER" ] && kill "$POLLER" 2>/dev/null
  rm -rf "$BASE"
  flush_hidden_stderr
}
trap cleanup EXIT
export XDG_DATA_HOME=$BASE/data XDG_CONFIG_HOME=$BASE/config XDG_CACHE_HOME=$BASE/cache XDG_RUNTIME_DIR=$BASE/run
mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$BASE/tmp" || { echo "the run temp folders cannot be made" >&2; exit 2; }
chmod 700 "$XDG_RUNTIME_DIR"
# The session file goes under the run's temp dir, never the user's.
export TMPDIR=$BASE/tmp

# Peak memory: VmHWM of any process whose binary lives under this wallet's
# Linux build output (the app the drive launches). Read from /proc by path,
# so no pattern match can hit this script or the poller itself.
APP_PREFIX="$(pwd)/build/linux/"
echo 0 > "$BASE/peak_kb"
(
  while :; do
    for d in /proc/[0-9]*; do
      exe=$(readlink "$d/exe" 2>/dev/null) || continue
      case "$exe" in
        "$APP_PREFIX"*)
          hwm=$(awk '/^VmHWM:/ {print $2}' "$d/status" 2>/dev/null)
          if [ -n "$hwm" ] && [ "$hwm" -gt "$(cat "$BASE/peak_kb")" ]; then echo "$hwm" > "$BASE/peak_kb"; fi
          ;;
      esac
    done
    sleep 2
  done
) 2>/dev/null &
POLLER=$!

DEFINES=(
  --dart-define=MONEY_FLOW_RPC="$RPC"
  --dart-define=MONEY_FLOW_PROBE="$PROBE"
  --dart-define=MONEY_FLOW_SEED_FILE="$SEED_FILE"
  --dart-define=MONEY_FLOW_BOB="$BOB"
  --dart-define=MONEY_FLOW_MODE="$MODE"
  --dart-define=MONEY_FLOW_SEND_SHE="$SEND_SHE"
)
[ -n "$ALICE" ] && DEFINES+=(--dart-define=MONEY_FLOW_ALICE_SPENDABLE="$ALICE")
[ -n "$PIN" ] && DEFINES+=(--dart-define=MONEY_FLOW_CHECKPOINT_B64="$PIN")
# A profile or release wallet loads the bundled libshear_admit.so only when
# its SHA-256 is compiled in (SHEAR_ADMIT_SHA256), as wallet-linux.yml passes
# it; without it every range check is refused and the wallet never reaches
# the tip (the Windows leg, 6 Dec). Build it first exactly as the wallet's
# CMake step does (same script, same flag, same path), and pin it: the CMake
# step then finds it fresh and ships these bytes. A plain cargo build used
# other RUSTFLAGS, so the bundled lib failed its pin (pool leg, 7 Dec).
ADMIT_SO=../crypto/native/admit/target/release/libshear_admit.so
if ! bash ../crypto/native/build-linux-admit-so.sh --locked >"$BASE/cargo.log" 2>&1 || [ ! -f "$ADMIT_SO" ]; then
  echo "build of libshear_admit.so failed (log in the run temp folder)" >&2
  echo "MONEY_FLOW_LINUX_RC 2"
  exit 2
fi
ADMIT_PIN=$(sha256sum "$ADMIT_SO" | cut -d' ' -f1)
DEFINES+=(--dart-define=SHEAR_ADMIT_SHA256="$ADMIT_PIN")
echo "MONEY_FLOW_LINUX libshear_admit.so built and pinned (SHEAR_ADMIT_SHA256 ${ADMIT_PIN:0:12}...)" | hide_host_address

echo "MONEY_FLOW_LINUX mode=$MODE build=$([ "$DEBUG" = yes ] && echo debug || echo profile)" | hide_host_address
# pubspec.lock as it is: --enforce-lockfile fails rather than rewrite it (an
# SDK other than the one the lock was made with); the run below uses --no-pub.
if ! flutter pub get --enforce-lockfile >/dev/null 2>&1; then
  echo "flutter pub get --enforce-lockfile failed: pubspec.lock does not fit $(flutter --version 2>/dev/null | head -n 1) (CI pins 3.44.6)" | hide_host_address >&2
  echo "MONEY_FLOW_LINUX_RC 2"
  exit 2
fi
echo "MONEY_FLOW_LINUX display $DISPLAY_MODE (renderer $RENDERER)" | hide_host_address
start=$(date +%s)
# flutter's words (stdout and stderr) reach the report only through the
# filter. The run's exit code is flutter's (first in the pipe), read at once.
if [ "$DEBUG" = yes ]; then
  "${LAUNCH[@]}" flutter test --no-pub "$TEST" -d linux -r expanded "${DEFINES[@]}" 2>&1 | hide_host_address
  piped=("${PIPESTATUS[@]}")
else
  "${LAUNCH[@]}" flutter drive --no-pub --profile -d linux \
    --driver="$DRIVER" --target="$TEST" "${DEFINES[@]}" 2>&1 | hide_host_address
  piped=("${PIPESTATUS[@]}")
fi
rc=${piped[0]}
# A filter that failed may have dropped lines: such a run is never green.
if [ "${piped[1]}" != 0 ]; then
  echo "MONEY_FLOW_LINUX the report filter failed: lines of the test output may be missing"
  [ "$rc" = 0 ] && rc=6
fi
kill "$POLLER" 2>/dev/null
POLLER=''
peak_kb=$(cat "$BASE/peak_kb")
echo "MONEY_FLOW_LINUX run time $(( $(date +%s) - start )) s" | hide_host_address
echo "MONEY_FLOW_MEM {\"platform\":\"linux\",\"peakMB\":$(( peak_kb / 1024 )),\"source\":\"VmHWM of the app process (polled every 2 s)\"}" | hide_host_address
echo "MONEY_FLOW_LINUX_RC $rc" | hide_host_address
exit "$rc"
