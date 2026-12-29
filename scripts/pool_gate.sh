#!/bin/bash
# The pool's leg of the mainnet launch gate. Run it from the POOL tree, at the head under test:
#
#   scripts/pool_gate.sh <pool pack .tar.gz> <sentinel host:port> <work folder> [--keep]
#   scripts/pool_gate.sh stop <work folder>
#   scripts/pool_gate.sh restart <work folder>
#   scripts/pool_gate.sh held <work folder> <count> [seconds]
#
# In order, each stopping the leg at its first red:
#   1. the tree is clean, at its head;
#   2. the pool suite: the files `npm test` runs, one at a time, with its per-test timeout, with
#      none of the caller's pool settings (each Sentinel node the suite dials is its own
#      fixture's; only the hash backend's settings are kept), none of its NODE_ settings, and
#      every folder in the work folder;
#   3. the release check of the Linux pack (pool/pack/pack_check.py), with the operator's words
#      in SHEAR_PACK_DENY;
#   4. the pack unpacked and started with its own launcher and runtime, with nothing of the
#      caller's environment, on a verifier folder of its own that starts empty, behind the PROXY
#      v1 line the unit's TLS front sends, in front of the Sentinel node named, on free loopback
#      ports: its stats answer the mainnet book, and a login (after its PROXY line) is given a
#      job once the pool is linked to that node and caught up with it (it is told pool_syncing
#      until then).
#
# The last line is one JSON object:
#   {"pool_gate":"pass","head":..,"pack_sha256":..,"verifier_sha256":..,"stratum":..,"stats":..}
#   {"pool_gate":"fail","step":..,"reason":..}
# A reason is a fixed phrase, or a line of the pool's own with no path in it. verifier_sha256 is
# the hash of the pack's bin/shear-qr-binius-spend, for the gate to match against the Sentinel
# pack's own. With --keep the pool is left running, its ports in the pass line, for the gate's
# miner and wallet; `stop <work folder>` ends it. Without --keep it is stopped here and must exit
# 0. For the gate's live check that a pool started again holds what its Sentinel node holds in
# the open before any block names it: `restart <work folder>` stops the kept pool and starts it
# again from the same unpacked pack, on the same ports, Sentinel node and verifier folder, and
# waits as the boot does until a login is given a job ({"pool_gate":"restarted","stratum":..,
# "stats":..}); `held <work folder> <count> [seconds]` waits, up to 60 s or the seconds named,
# until the kept pool holds at least that many open transactions, and names them by count with
# the pool's tip ({"pool_gate":"held","pending":..,"tip":..,"nodesOnline":..}): the gate holds
# the tip its transactions were sent at, so it sees that no block came first. A leg that fails or is stopped (INT, TERM, HUP) stops the pool it started and waits for it
# to exit.
#
# The work folder is the leg's own: one that does not exist or is empty is taken and marked as
# the leg's (.pool-gate-work); any other is refused, as is one in the tree (or the tree itself,
# by real path), before anything is made, and nothing is removed but the folders the
# leg makes in its own. Everything the leg makes is in it: the suite's log, the check's, the
# unpacked pack, the pool's output and its verifier folder. pool.pid there names the pool by its
# PID and its start time; `stop` and a new leg signal that PID only while it is still that pool
# (the same start time, its command line in the work folder's pack). A pool.pid that names a
# dead or another process is removed and nothing is signalled.
set -uo pipefail

MARK=.pool-gate-work
POOL_PID=
POOL_RC=
W=
STEP=args

# The fields of /proc/<pid>/stat after its command name: the state first, the start time 20th.
stat_of() {
  local s
  s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  printf '%s' "${s##*) }"
}

# The PID runs (and is no zombie).
running() {
  local f
  f=$(stat_of "$1") || return 1
  [ "${f%% *}" != Z ]
}

start_of() {
  local f a
  f=$(stat_of "$1") || return 1
  read -r -a a <<< "$f"
  printf '%s' "${a[19]}"
}

# The PID leads its own session: setsid made the session in that process, not in a child it
# forked. (The session is the 4th field after the command name.)
leads() {
  local f a
  f=$(stat_of "$1") || return 1
  read -r -a a <<< "$f"
  [ "${a[3]}" = "$1" ]
}

# The PID is the pool this leg started in $W: a plain PID, running, the start time recorded, and
# a command line in the work folder's pack (the launcher, or the node it execs).
ours() {
  local pid=$1 start=$2 cmd
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] && [[ "$start" =~ ^[0-9]+$ ]] || return 1
  running "$pid" || return 1
  [ "$(start_of "$pid")" = "$start" ] || return 1
  # (The shell's own word is turned away before the file is opened: redirections are made in order.)
  cmd=$(tr '\0' ' ' 2>/dev/null < "/proc/$pid/cmdline") || return 1
  case "$cmd" in *"$W/pack/"*) return 0 ;; esac
  return 1
}

# The pool this run started (its child: its PID is not reused before it is waited for) is
# stopped, given 20 s, then killed, and waited for.
end_pool() {
  [ -n "$POOL_PID" ] || return 0
  local i
  kill -TERM "$POOL_PID" 2>/dev/null
  for i in $(seq 1 40); do running "$POOL_PID" || break; sleep 0.5; done
  running "$POOL_PID" && kill -KILL "$POOL_PID" 2>/dev/null
  wait "$POOL_PID" 2>/dev/null
  POOL_RC=$?
  rm -f "$W/pool.pid"
  POOL_PID=
}

# One line, no quote or backslash, no control character, no folder: each word that holds a
# slash keeps only what follows its last slash.
clean() {
  printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '"\\' | tr -cd '[:print:]' | sed -E 's#[^ ]*/##g' | cut -c1-200
}

fail() {
  trap '' INT TERM HUP
  # A pool this leg started does not outlive a failed leg.
  end_pool
  printf '{"pool_gate":"fail","step":"%s","reason":"%s"}\n' "$1" "$(clean "$2")"
  exit 1
}

trap end_pool EXIT
trap 'fail "$STEP" "the leg was stopped by a signal"' INT TERM HUP

usage() {
  echo "usage: scripts/pool_gate.sh <pool pack .tar.gz> <sentinel host:port> <work folder> [--keep]" >&2
  echo "       scripts/pool_gate.sh stop <work folder>" >&2
  echo "       scripts/pool_gate.sh restart <work folder>" >&2
  echo "       scripts/pool_gate.sh held <work folder> <count> [seconds]" >&2
  printf '{"pool_gate":"fail","step":"args","reason":"usage"}\n'
  exit 2
}

# A login is given a job once the pool is caught up with its Sentinel node: up to 10 minutes.
# It waits 20 s for its answer, as a miner does (sheark-miner/quill/pool.js DIAL_MS): a pool
# that is just behind its node holds a login for the next job before it answers.
# Its connection starts with the PROXY v1 line nginx sends, read by the pack's own reader. The
# miner's address it names is one of the documentation range, put together when it runs: no
# address but loopback is written in this script.
LOGIN='const net = require("node:net");
const s = net.connect({ host: "127.0.0.1", port: Number(process.argv[1]) });
let b = "";
const from = [192, 0, 2, 10].join(".");
const done = (line) => { console.log(line); s.destroy(); process.exit(0); };
s.on("connect", () => s.write("PROXY TCP4 " + from + " 127.0.0.1 40000 " + process.argv[1] + "\r\n{\"worker\":\"gate-check\"}\n"));
s.on("data", (d) => { b += d; const i = b.indexOf("\n"); if (i >= 0) done(b.slice(0, i)); });
s.on("error", () => done("{\"ok\":false,\"reason\":\"no_connection\"}"));
s.on("close", () => done("{\"ok\":false,\"reason\":\"hung_up\"}"));
setTimeout(() => done("{\"ok\":false,\"reason\":\"no_answer\"}"), 20000);'

# The pack's pool started with nothing of the caller's environment, on ports $ST and $SS, in
# front of $SENTINEL, with the verifier folder of the work folder; pool.pid names it.
# With job control on (bash -i, set -m) a job leads its own process group, and setsid then forks
# and its first process exits at once, so $! would not name the pool: the pool is started with
# job control off, and setsid, env and the launcher each exec in the one process. pool.pid is
# written only once that PID leads its own session and runs the work folder's pack.
start_pool() {
  local jc= cmd
  case $- in *m*) jc=1; set +m ;; esac
  setsid env -i PATH=/usr/bin:/bin HOME="$W" TMPDIR="$W/boot/tmp" SHEAR_SENTINEL="$SENTINEL" \
    SHEAR_STRATUM="$ST" SHEAR_STRATUM_PROXY=v1 SHEAR_STATS="127.0.0.1:$SS" SHEAR_VERIFY_DIR="$W/boot/verify" \
    "$P/shear-pool" > "$W/pool.out" 2> "$W/pool.err" < /dev/null &
  POOL_PID=$!
  [ -z "$jc" ] || set -m
  # Its start time, for `stop` and a later leg to know it is still this pool. (A pool that is
  # gone already has none: it is waited for in pool_up.)
  POOL_START=$(start_of "$POOL_PID") || POOL_START=
  [ -n "$POOL_START" ] || return 0
  for _ in $(seq 1 50); do
    running "$POOL_PID" || return 0
    cmd=$(tr '\0' ' ' 2>/dev/null < "/proc/$POOL_PID/cmdline") || cmd=
    if leads "$POOL_PID"; then
      case "$cmd" in *"$W/pack/"*) echo "$POOL_PID $POOL_START" > "$W/pool.pid"; return 0 ;; esac
    fi
    sleep 0.1
  done
  fail "$STEP" "the process started is not the pack's pool in a session of its own"
}

# The pool started listens, answers the mainnet book, and gives a login a job once it is caught
# up with its Sentinel node; at the first that fails the step fails.
pool_up() {
  local up= got= ans rc code
  for _ in $(seq 1 240); do
    grep -q '"event":"listening"' "$W/pool.out" 2>/dev/null && { up=1; break; }
    running "$POOL_PID" || break
    sleep 0.5
  done
  if [ -z "$up" ]; then
    if ! running "$POOL_PID"; then
      wait "$POOL_PID"
      rc=$?
      rm -f "$W/pool.pid"
      POOL_PID=
      # The pool's own refusal is one word on its first line; anything else (a stack) is not shown.
      code=$(head -n 1 "$W/pool.err" 2>/dev/null | tr -d '\r')
      [[ "$code" =~ ^[a-z][a-z0-9_]{0,40}$ ]] || code=boot_error
      fail "$STEP" "the pool exited $rc: $code (pool.err)"
    fi
    fail "$STEP" "the pool printed no listening line in 120 s"
  fi
  BOOK=$(curl -fsS --max-time 5 "http://127.0.0.1:$SS/api/stats" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("book"))' 2>/dev/null)
  [ "$BOOK" = shear-mainnet-q1 ] || fail "$STEP" "the stats answer the book '$BOOK', not shear-mainnet-q1"
  LOGIN_END=$(( $(date +%s) + 600 ))
  while [ "$(date +%s)" -lt "$LOGIN_END" ]; do
    ans=$("$P/runtime/node" -e "$LOGIN" "$ST")
    got=$(printf '%s' "$ans" | python3 -c 'import json,sys
a = json.load(sys.stdin)
print("job" if a.get("ok") is True and isinstance(a.get("job"), dict) else a.get("reason"))' 2>/dev/null)
    [ "$got" = job ] && break
    [ "$got" = pool_syncing ] || break
    sleep 2
  done
  [ "$got" = job ] || fail "$STEP" "a login was not given a job: ${got:-no answer}"
}

# For restart and held: the work folder's kept pool, running, and its ports. (The pool is not
# this run's child: it is left running when the run ends.)
kept_pool() {
  W=$(cd "$1" 2>/dev/null && pwd -P) || fail "$STEP" "no pool.pid in the work folder"
  [ -f "$W/pool.pid" ] || fail "$STEP" "no pool.pid in the work folder"
  KPID= KSTART=
  read -r KPID KSTART _ < "$W/pool.pid" || true
  if ! ours "$KPID" "$KSTART"; then
    rm -f "$W/pool.pid"
    if [[ "$KPID" =~ ^[1-9][0-9]*$ ]] && running "$KPID"; then
      fail "$STEP" "pool.pid named a process this leg did not start: pool.pid removed, nothing signalled"
    fi
    fail "$STEP" "the pool of pool.pid is not running: pool.pid removed"
  fi
  ST= SS= SENTINEL=
  read -r ST SS SENTINEL _ < "$W/pool.ports" 2>/dev/null || true
  [[ "$ST" =~ ^[0-9]+$ ]] && [[ "$SS" =~ ^[0-9]+$ ]] && [ -n "$SENTINEL" ] || fail "$STEP" "the kept pool's ports are not recorded"
}

if [ "${1:-}" = restart ]; then
  [ $# -eq 2 ] || usage
  STEP=restart
  kept_pool "$2"
  kill -TERM "$KPID" 2>/dev/null
  for _ in $(seq 1 40); do ours "$KPID" "$KSTART" || break; sleep 0.5; done
  ours "$KPID" "$KSTART" && fail restart "the pool did not stop"
  rm -f "$W/pool.pid"
  P=$(ls -d "$W"/pack/shear-pool-*-linux-x64 2>/dev/null | head -1)
  [ -n "$P" ] && [ -x "$P/shear-pool" ] || fail restart "the work folder holds no unpacked pack"
  start_pool
  pool_up
  # Left running: the EXIT trap no longer stops it.
  POOL_PID=
  printf '{"pool_gate":"restarted","stratum":%s,"stats":%s}\n' "$ST" "$SS"
  exit 0
fi

if [ "${1:-}" = held ]; then
  [ $# -eq 3 ] || [ $# -eq 4 ] || usage
  # A count of 0 would pass at once and prove nothing: it is 1 or more.
  [[ "$3" =~ ^[1-9][0-9]{0,5}$ ]] || usage
  SECS=${4:-60}
  [[ "$SECS" =~ ^[1-9][0-9]{0,3}$ ]] || usage
  STEP=held
  kept_pool "$2"
  END=$(( $(date +%s) + SECS ))
  have=
  while :; do
    line=$(curl -fsS --max-time 5 "http://127.0.0.1:$SS/api/mempool" 2>/dev/null | python3 -c 'import json,sys
a = json.load(sys.stdin)
ok = a.get("ok") is True and all(isinstance(a.get(k), int) and not isinstance(a.get(k), bool) for k in ("pending", "tip", "nodesOnline"))
print(a["pending"], a["tip"], a["nodesOnline"]) if ok else print()' 2>/dev/null)
    if [ -n "$line" ]; then
      read -r have tip online <<< "$line"
      if [ "$have" -ge "$3" ]; then
        printf '{"pool_gate":"held","pending":%s,"tip":%s,"nodesOnline":%s}\n' "$have" "$tip" "$online"
        exit 0
      fi
    fi
    [ "$(date +%s)" -lt "$END" ] || break
    sleep 0.5
  done
  [ -n "$have" ] || fail held "the pool's stats gave no mempool answer in $SECS s"
  fail held "the pool holds $have open transactions, not $3, after $SECS s"
fi

if [ "${1:-}" = stop ]; then
  [ $# -eq 2 ] || usage
  STEP=stop
  W=$(cd "$2" 2>/dev/null && pwd -P) || fail stop "no pool.pid in the work folder"
  [ -f "$W/pool.pid" ] || fail stop "no pool.pid in the work folder"
  pid= start=
  read -r pid start _ < "$W/pool.pid" || true
  if ! ours "$pid" "$start"; then
    rm -f "$W/pool.pid"
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && running "$pid"; then
      fail stop "pool.pid named a process this leg did not start: pool.pid removed, nothing signalled"
    fi
    fail stop "the pool of pool.pid is not running: pool.pid removed"
  fi
  kill -TERM "$pid" 2>/dev/null
  for _ in $(seq 1 40); do ours "$pid" "$start" || break; sleep 0.5; done
  ours "$pid" "$start" && fail stop "the pool did not stop"
  rm -f "$W/pool.pid"
  printf '{"pool_gate":"stopped"}\n'
  exit 0
fi

[ $# -eq 3 ] || [ $# -eq 4 ] || usage
PACK=$1
SENTINEL=$2
WORK=$3
KEEP=${4:-}
[ -z "$KEEP" ] || [ "$KEEP" = --keep ] || usage

# --- the arguments ------------------------------------------------------------------------
[ -f pool/src/main.js ] && [ -f pool/pack/pack_check.py ] || fail args "not run from the POOL tree"
case "$PACK" in
  *-linux-x64.tar.gz) ;;
  *) fail args "not a Linux pack archive" ;;
esac
[ -f "$PACK" ] || fail args "no such pack archive"
[[ "$SENTINEL" =~ ^(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9.-]+):([1-9][0-9]{0,4})$ ]] && [ "${BASH_REMATCH[2]}" -le 65535 ] \
  || fail args "the Sentinel node is not host:port"
[ -n "${SHEAR_PACK_DENY:-}" ] && [ -f "${SHEAR_PACK_DENY}" ] || fail deny "SHEAR_PACK_DENY names no file"
PACK="$(cd "$(dirname "$PACK")" && pwd)/$(basename "$PACK")"
# The work folder is outside the tree, by its real path (links followed, and the part not made
# yet as it is written), before anything is made: what the leg writes there would be changes to
# the tree it runs at.
TREE_REAL=$(pwd -P) || fail args "the tree cannot be read"
WORK_REAL=$(realpath -m -- "$WORK" 2>/dev/null) && [ -n "$WORK_REAL" ] || fail args "the work folder cannot be read"
case "$WORK_REAL/" in
  "$TREE_REAL/"*) fail args "the work folder is in the tree: name one outside it" ;;
esac
# The work folder: new, empty, or the leg's own.
if [ -e "$WORK" ] || [ -L "$WORK" ]; then
  [ -d "$WORK" ] && [ ! -L "$WORK" ] || fail args "the work folder is not a folder"
  W=$(cd "$WORK" && pwd -P) || fail args "the work folder cannot be read"
  if [ -n "$(ls -A "$W")" ] && { [ ! -f "$W/$MARK" ] || [ -L "$W/$MARK" ]; }; then
    W=
    fail args "the work folder is not empty and is not one the leg made"
  fi
else
  mkdir -p "$WORK" || fail args "the work folder cannot be made"
  W=$(cd "$WORK" && pwd -P) || fail args "the work folder cannot be read"
fi
[ -f "$W/$MARK" ] || printf 'the work folder of scripts/pool_gate.sh\n' > "$W/$MARK" || fail args "the work folder cannot be written"
if [ -f "$W/pool.pid" ]; then
  pid= start=
  read -r pid start _ < "$W/pool.pid" || true
  ours "$pid" "$start" && fail args "a pool of this work folder is running: stop it first"
  rm -f "$W/pool.pid"
  echo "pool_gate: pool.pid named no running pool of this work folder: removed, nothing signalled" >&2
fi
# Only the folders the leg makes, in its own work folder.
rm -rf "$W/tmp" "$W/verify" "$W/check" "$W/pack" "$W/boot"
rm -f "$W/pool.ports"
mkdir -p "$W/tmp" "$W/check" "$W/pack" "$W/boot/tmp"
install -d -m 0700 "$W/boot/verify"

# --- 1. the tree --------------------------------------------------------------------------
STEP=tree
HEAD=$(git rev-parse HEAD 2>/dev/null) || fail tree "not a git tree"
[ -z "$(git status --porcelain)" ] || fail tree "the tree has changes: the leg runs at a head"

# --- 2. the pool suite --------------------------------------------------------------------
# A pool the suite starts as a process takes its settings from its environment: none of the
# caller's is passed on but the hash backend's. Nor is any NODE_ setting of the caller's: one
# can change what the test runner runs (a skip pattern in NODE_OPTIONS skips every case and still
# counts each file as passed; NODE_TEST_CONTEXT makes it run no file), so a failing suite would
# print `# fail 0`. The files, the order and the per-test timeout are those of `npm test`
# (package.json): a helper module in pool/tests is no test file. No verifier folder is named,
# as under `npm test`: each case makes its own under TMPDIR.
STEP=suite
UNSET=()
for name in $(compgen -e); do
  case "$name" in
    SHEAR_*) [[ "$name" =~ ^SHEAR_(HASH_BACKEND|TEST_HASH_BACKEND)$ ]] || UNSET+=(-u "$name") ;;
    NODE_*) UNSET+=(-u "$name") ;;
  esac
done
# (UNSET may be empty: bash before 4.4 stops at an empty array expanded plainly under set -u.)
if ! env ${UNSET[@]+"${UNSET[@]}"} TMPDIR="$W/tmp" node --test --test-reporter=tap --test-concurrency=1 --test-timeout=600000 pool/tests/*.test.js pool/tests/test_*.js > "$W/suite.log" 2>&1; then
  fail suite "$(grep -c '^not ok' "$W/suite.log") failing; the first: $(grep -m1 '^not ok' "$W/suite.log" | cut -c1-160) (suite.log)"
fi
SUITE=$(grep -E '^# (tests|pass|fail) ' "$W/suite.log" | tr '\n' ' ')

# --- 3. the release check -----------------------------------------------------------------
STEP=check
python3 pool/pack/pack_check.py check "$PACK" --work "$W/check" --require-deny > "$W/check.log" 2>&1 \
  || fail check "the release check refused the pack (check.log)"

# --- 4. the boot --------------------------------------------------------------------------
STEP=boot
tar -xzf "$PACK" -C "$W/pack" || fail boot "the pack does not unpack"
P=$(ls -d "$W"/pack/shear-pool-*-linux-x64 2>/dev/null | head -1)
[ -n "$P" ] && [ -x "$P/shear-pool" ] || fail boot "the pack has no launcher"
PACK_SHA=$(sha256sum "$PACK" | cut -d' ' -f1)
VERIFIER_SHA=$(sha256sum "$P/bin/shear-qr-binius-spend" | cut -d' ' -f1)
# Two free loopback ports, none of the ports a host's own pool and nodes listen on.
read -r ST SS < <(python3 - <<'PY'
import socket
taken = {1111, 3333, 3334, 8088, 8443, 30303, 44044}
out = []
while len(out) < 2:
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    if p not in taken and p not in out:
        out.append(p)
print(*out)
PY
)
start_pool
pool_up

if [ -n "$KEEP" ]; then
  # The pool is left running: the EXIT trap no longer stops it. Its ports and Sentinel node are
  # kept for `restart` and `held`.
  echo "$ST $SS $SENTINEL" > "$W/pool.ports"
  POOL_PID=
  printf '{"pool_gate":"pass","head":"%s","pack_sha256":"%s","verifier_sha256":"%s","stratum":%s,"stats":%s,"suite":"%s"}\n' \
    "$HEAD" "$PACK_SHA" "$VERIFIER_SHA" "$ST" "$SS" "$SUITE"
  exit 0
fi
STEP=stop
end_pool
[ "$POOL_RC" -eq 0 ] || fail stop "the pool exited $POOL_RC on SIGTERM"
printf '{"pool_gate":"pass","head":"%s","pack_sha256":"%s","verifier_sha256":"%s","stratum":%s,"stats":%s,"suite":"%s"}\n' \
  "$HEAD" "$PACK_SHA" "$VERIFIER_SHA" "$ST" "$SS" "$SUITE"
