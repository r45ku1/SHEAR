#!/usr/bin/env bash
# The launch gate: every test of the tree, in order, at one clean head. The first red stops the
# gate and nothing after it runs. It ends with one line:
#   LAUNCH_GATE_GREEN head=<sha>     or     LAUNCH_GATE_RED <stage>
#
# Stages, in order:
#   head      print the head; refuse a tree with any change or untracked file
#   verifier  the Shear Sentinel node and the pool resolve the same proof verifier program, byte
#             for byte, and the pinned build when LAUNCH_GATE_VERIFIER_SHA256 names one
#             (tests/launch_gate/verifier_match.js)
#   native    the Rust tests of the wallet library, the proof program, HQC and the admit library
#   js        the JS suite: the chain's code, the Sentinel, the repo's checks, the site
#   pool      the pool and ShearK-Miner
#   wallet    the whole Dart wallet suite (wallet/tool/wallet_suite.sh), with `flutter test
#             --no-pub` on the packages of the lock file (flutter pub get --enforce-lockfile, once)
#             C-1275 (a payment in shows at once, waiting for its block): the js stage must list
#             sentinel/tests/test_sentinel_wallet_waiting.js and the wallet suite must run
#             wallet/test/qr_incoming_waiting_test.dart (gate_waiting_files)
#   regtest   the chain end to end with the real prover (regtest_e2e.test.mjs)
#   e2e       the launch gate's own run of the developer network: Sentinel, miner, wallet, pool
#             (tests/launch_gate/launch_gate_e2e.test.js)
# The files of js, pool, regtest and e2e are worked out from the tree as the stage starts
# (tests/launch_gate/gate_lists.js; rows left out: scripts/launch_gate_exclude.txt). After each
# stage the tree must still be clean and at the same head.
#
# Settings, all from the environment (the gate stops at once, naming any that is wrong):
#   QUILL_BINIUS_BIN        the proof program the tests prove and verify with
#   SHEAR_QR_VERIFIER       the proof verifier program the pool is given
#   SHEAR_QR_PROVER         the prover program the wallet proves with
#   SHEAR_QR_WALLET_LIB     the wallet's native library (libshear_qr_wallet)
#   QUILL_WORK_DIR          a private folder for proof work files (made, mode 0700)
#   TMPDIR                  a folder for the tests' temporary files (must exist)
#   LAUNCH_GATE_LOGS        where the per-file logs go (default: $TMPDIR/launch-gate-logs)
#   LAUNCH_GATE_JOBS        cargo build jobs and Rust test threads (default 3)
#   LAUNCH_GATE_FILE_TIMEOUT  seconds for one Dart test file (default 1800)
#   LAUNCH_GATE_WALLETLIB_TARGET  cargo target folder for the wallet library's tests (default:
#                           the crate's own)
#   LAUNCH_GATE_VERIFIER_SHA256   optional: the sha256 the verifier program must have
#   LAUNCH_GATE_FLUTTER     the flutter command (default: flutter)
#   LAUNCH_GATE_POOL_PACK   optional: a pool pack's work folder, for the pool pack leg of e2e
#   SHEAR_HASH_BACKEND, SHEAR_TEST_HASH_BACKEND   default jit-full (every test that mines)
# and git, node, cargo, timeout and flutter on PATH.
set -uo pipefail

GATE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE_STAGES=(head verifier native js pool wallet regtest e2e)
GATE_HEAD=""

gate_say() { echo "LAUNCH_GATE $*"; }

# The settings, checked before any stage.
gate_settings() {
  local bad=0 v
  for v in QUILL_BINIUS_BIN SHEAR_QR_VERIFIER SHEAR_QR_PROVER; do
    if [ -z "${!v:-}" ]; then gate_say "setting $v is not set"; bad=1
    elif [ ! -f "${!v}" ] || [ ! -x "${!v}" ]; then gate_say "setting $v names no program"; bad=1; fi
  done
  if [ -z "${SHEAR_QR_WALLET_LIB:-}" ]; then gate_say "setting SHEAR_QR_WALLET_LIB is not set"; bad=1
  elif [ ! -f "$SHEAR_QR_WALLET_LIB" ]; then gate_say "setting SHEAR_QR_WALLET_LIB names no file"; bad=1; fi
  if [ -z "${QUILL_WORK_DIR:-}" ]; then gate_say "setting QUILL_WORK_DIR is not set"; bad=1; fi
  if [ -z "${TMPDIR:-}" ] || [ ! -d "${TMPDIR:-}" ]; then gate_say "setting TMPDIR names no folder"; bad=1; fi
  case "${LAUNCH_GATE_JOBS:-3}" in ''|*[!0-9]*|0) gate_say "setting LAUNCH_GATE_JOBS is not a whole number above 0"; bad=1 ;; esac
  case "${LAUNCH_GATE_FILE_TIMEOUT:-1800}" in ''|*[!0-9]*|0) gate_say "setting LAUNCH_GATE_FILE_TIMEOUT is not a whole number above 0"; bad=1 ;; esac
  if [ -n "${LAUNCH_GATE_VERIFIER_SHA256:-}" ] && ! [[ "$LAUNCH_GATE_VERIFIER_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
    gate_say "setting LAUNCH_GATE_VERIFIER_SHA256 is not 64 hex digits"; bad=1
  fi
  for v in git node cargo timeout "${LAUNCH_GATE_FLUTTER:-flutter}"; do
    command -v "$v" >/dev/null 2>&1 || { gate_say "program $v is not on PATH"; bad=1; }
  done
  [ "$bad" = 0 ] || return 1
  export SHEAR_HASH_BACKEND="${SHEAR_HASH_BACKEND:-jit-full}" SHEAR_TEST_HASH_BACKEND="${SHEAR_TEST_HASH_BACKEND:-jit-full}"
  export CARGO_BUILD_JOBS="${LAUNCH_GATE_JOBS:-3}" RUST_TEST_THREADS="${LAUNCH_GATE_JOBS:-3}"
  export SHEAR_LINK_NODE="${SHEAR_LINK_NODE:-$(command -v node)}"
  export LAUNCH_GATE_FLUTTER="${LAUNCH_GATE_FLUTTER:-flutter}"
  GATE_LOGS="${LAUNCH_GATE_LOGS:-$TMPDIR/launch-gate-logs}"
  mkdir -p "$GATE_LOGS" || { gate_say "cannot make the log folder"; return 1; }
  mkdir -p "$QUILL_WORK_DIR" && chmod 700 "$QUILL_WORK_DIR" || { gate_say "cannot make QUILL_WORK_DIR"; return 1; }
  gate_say "settings: hash backend $SHEAR_HASH_BACKEND, jobs $CARGO_BUILD_JOBS, Dart file timeout ${LAUNCH_GATE_FILE_TIMEOUT:-1800}s"
}

# Is the tree clean, at the head the gate began at?
gate_tree_clean() {
  local changed head
  changed="$(git -C "$GATE_ROOT" status --porcelain --untracked-files=normal)" || { gate_say "git status failed"; return 1; }
  if [ -n "$changed" ]; then
    gate_say "the tree is not clean: $(printf '%s\n' "$changed" | wc -l) changed or untracked paths"
    printf '%s\n' "$changed" | head -10 | sed 's/^/LAUNCH_GATE   /'
    return 1
  fi
  head="$(git -C "$GATE_ROOT" rev-parse HEAD)" || return 1
  if [ -n "$GATE_HEAD" ] && [ "$head" != "$GATE_HEAD" ]; then gate_say "the head moved from $GATE_HEAD to $head"; return 1; fi
}

stage_head() {
  gate_say "head=$GATE_HEAD"
  gate_tree_clean
}

stage_verifier() {
  (cd "$GATE_ROOT" && node tests/launch_gate/verifier_match.js --verifier "$QUILL_BINIUS_BIN")
}

# One Rust crate's tests, as the local runner runs them: release, locked, the summary lines kept.
gate_cargo() {
  local name=$1 dir=$2 rc
  shift 2
  gate_say "native $name"
  (cd "$GATE_ROOT/$dir" && "$@") 2>&1 | tee "$GATE_LOGS/native-$name.log" | grep -E "^test result|^running [0-9]+ test|FAILED|panicked|^error|failures:|^test .* FAILED" | cut -c1-200
  rc=${PIPESTATUS[0]}
  [ "$rc" = 0 ] || { gate_say "native $name red rc=$rc"; return 1; }
}

stage_native() {
  local target=()
  [ -n "${LAUNCH_GATE_WALLETLIB_TARGET:-}" ] && target=(--target-dir "$LAUNCH_GATE_WALLETLIB_TARGET")
  gate_cargo wallet-lib crypto/native/qr/wallet env RUSTFLAGS="-C target-cpu=x86-64 --cfg poly1305_force_soft" cargo test --release --locked "${target[@]}" || return 1
  gate_cargo binius-spend crypto/native/qr/binius-spend env RUSTFLAGS="-C target-cpu=x86-64" cargo test --release --locked || return 1
  gate_cargo hqc crypto/native/qr/hqc env RUSTFLAGS="-C target-cpu=x86-64" cargo test --release --locked || return 1
  gate_cargo admit crypto/native/admit cargo test --release --locked || return 1
}

# The files of a list, one at a time, as the local runner runs them: `node --test` with one test
# at a time; a file is red when it ends non-zero or counts a failed test.
gate_node_files() {
  local tag=$1 list n=0 tests=0 f log rc p fl sk t0
  list="$(cd "$GATE_ROOT" && node tests/launch_gate/gate_lists.js "$tag")" || { gate_say "$tag: no list"; return 1; }
  gate_say "$tag: $(printf '%s\n' "$list" | grep -c .) files"
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    n=$((n + 1))
    log="$GATE_LOGS/$tag-$(printf '%s' "$f" | tr '/' '_').log"
    t0=$(date +%s)
    (cd "$GATE_ROOT" && node --test --test-concurrency=1 "$f") > "$log" 2>&1
    rc=$?
    p=$(sed -n 's/^ℹ pass \([0-9]*\).*/\1/p' "$log" | tail -1)
    fl=$(sed -n 's/^ℹ fail \([0-9]*\).*/\1/p' "$log" | tail -1)
    sk=$(sed -n 's/^ℹ skipped \([0-9]*\).*/\1/p' "$log" | tail -1)
    tests=$((tests + ${p:-0}))
    gate_say "$tag $n $f pass=${p:-?} fail=${fl:-?} skipped=${sk:-?} rc=$rc $(( $(date +%s) - t0 ))s"
    if [ "$rc" != 0 ] || [ "${fl:-1}" != 0 ]; then
      gate_say "$tag red: $f"
      grep -E "^✖|not ok|Error|expected|actual|at .*:[0-9]+" "$log" | head -40 | cut -c1-240
      return 1
    fi
  done <<< "$list"
  gate_say "$tag files=$n passed=$tests"
}

stage_js() { gate_waiting_files && gate_node_files js; }
stage_pool() { gate_node_files pool; }

# C-1275: the two files that hold the order are in the gate: listed for js (not excluded), and
# present and not excluded from the wallet suite.
gate_waiting_files() {
  local js=sentinel/tests/test_sentinel_wallet_waiting.js dart=test/qr_incoming_waiting_test.dart
  (cd "$GATE_ROOT" && node tests/launch_gate/gate_lists.js js) | grep -qxF "$js" || { gate_say "waiting: $js is not in the js stage"; return 1; }
  [ -f "$GATE_ROOT/wallet/$dart" ] || { gate_say "waiting: wallet/$dart is missing"; return 1; }
  if [ -f "$GATE_ROOT/wallet/test/suite_exclude.txt" ] && grep -qE "^[[:space:]]*$dart([[:space:]]|$)" "$GATE_ROOT/wallet/test/suite_exclude.txt"; then
    gate_say "waiting: wallet/$dart is excluded from the wallet suite"; return 1
  fi
  gate_say "waiting: $js and wallet/$dart are in the gate"
}

# The wallet suite runs `flutter test` by PATH, one file at a time. The gate puts first on PATH a
# `flutter` of its own, outside the tree, that runs LAUNCH_GATE_FLUTTER with `test --no-pub` for
# `test` and passes anything else on as it is: no test run fetches packages or writes the lock
# file. The packages come once, before the suite, from the lock file as it is. Gives the folder.
gate_flutter_no_pub() {
  local bin="$GATE_LOGS/flutter-no-pub"
  mkdir -p "$bin" || return 1
  cat > "$bin/flutter" <<'EOF'
#!/usr/bin/env bash
# The launch gate's flutter (scripts/launch_gate.sh gate_flutter_no_pub).
if [ "${1:-}" = test ]; then
  shift
  exec "$LAUNCH_GATE_FLUTTER_REAL" test --no-pub "$@"
fi
exec "$LAUNCH_GATE_FLUTTER_REAL" "$@"
EOF
  chmod 755 "$bin/flutter" || return 1
  printf '%s\n' "$bin"
}

stage_wallet() {
  local so real nopub
  for so in "$GATE_ROOT/crypto/native/admit/target/release/libshear_admit.so" "$GATE_ROOT/wallet/native/libshear_v3.so"; do
    [ -f "$so" ] || gate_say "wallet: ${so#"$GATE_ROOT"/} is missing; the wallet suite builds it"
  done
  real="$(command -v "$LAUNCH_GATE_FLUTTER")" || { gate_say "wallet: no program $LAUNCH_GATE_FLUTTER"; return 1; }
  nopub="$(gate_flutter_no_pub)" || { gate_say "wallet: cannot make the gate's flutter"; return 1; }
  gate_say "wallet: packages from the lock file (flutter pub get --enforce-lockfile), then flutter test --no-pub"
  if ! (cd "$GATE_ROOT/wallet" && "$real" pub get --enforce-lockfile) > "$GATE_LOGS/wallet-pub-get.log" 2>&1; then
    gate_say "wallet: flutter pub get --enforce-lockfile is red"
    tail -20 "$GATE_LOGS/wallet-pub-get.log"
    return 1
  fi
  (cd "$GATE_ROOT/wallet" && LAUNCH_GATE_FLUTTER_REAL="$real" PATH="$nopub:$(dirname "$real"):$PATH" OUT="$GATE_LOGS/wallet" FILE_TIMEOUT="${LAUNCH_GATE_FILE_TIMEOUT:-1800}" bash tool/wallet_suite.sh)
}

stage_regtest() { gate_node_files regtest; }

# The standalone pool's leg (C-1264): a pool pack, kept running, holds the 2 waiting
# transactions, is started again, and holds them again, by scripts/pool_gate.sh. Run when
# LAUNCH_GATE_POOL_PACK names the pack's work folder; skipped, saying so, when it is not set.
# The pool is kept there beforehand, by `scripts/pool_gate.sh <pack> <sentinel> <work> --keep`:
# a work folder with no kept pool is red, and says so. Stop it after with
# `scripts/pool_gate.sh stop <work>`.
gate_pool_pack_leg() {
  local work="${LAUNCH_GATE_POOL_PACK:-}"
  if [ -z "$work" ]; then
    gate_say "pool pack leg skipped: LAUNCH_GATE_POOL_PACK is not set (no pool pack to run)"
    return 0
  fi
  [ -d "$work" ] || { gate_say "pool pack leg: LAUNCH_GATE_POOL_PACK names no folder"; return 1; }
  [ -f "$GATE_ROOT/scripts/pool_gate.sh" ] || { gate_say "pool pack leg: scripts/pool_gate.sh is missing"; return 1; }
  [ -f "$work/pool.pid" ] || { gate_say "pool pack leg: no pool is kept in the work folder (scripts/pool_gate.sh with --keep starts one)"; return 1; }
  (cd "$GATE_ROOT" && bash scripts/pool_gate.sh held "$work" 2 20) || { gate_say "pool pack leg red: held 2"; return 1; }
  (cd "$GATE_ROOT" && bash scripts/pool_gate.sh restart "$work") || { gate_say "pool pack leg red: restart"; return 1; }
  (cd "$GATE_ROOT" && bash scripts/pool_gate.sh held "$work" 2 20) || { gate_say "pool pack leg red: held 2 after restart"; return 1; }
}

stage_e2e() { gate_node_files e2e && gate_pool_pack_leg; }

gate_main() {
  local s
  gate_say "start $(date -u +%T)"
  if ! gate_settings; then echo "LAUNCH_GATE_RED settings"; return 1; fi
  # The head every stage runs at: the tree must still be at it after each stage.
  GATE_HEAD="$(git -C "$GATE_ROOT" rev-parse HEAD)"
  if [ -z "$GATE_HEAD" ]; then gate_say "no git head"; echo "LAUNCH_GATE_RED head"; return 1; fi
  for s in "${GATE_STAGES[@]}"; do
    gate_say "stage $s start $(date -u +%T)"
    if ! "stage_$s"; then echo "LAUNCH_GATE_RED $s"; return 1; fi
    if ! gate_tree_clean; then echo "LAUNCH_GATE_RED $s"; return 1; fi
    gate_say "stage $s green $(date -u +%T)"
  done
  echo "LAUNCH_GATE_GREEN head=$GATE_HEAD"
}

# Run when started; only its functions when sourced (tests/test_launch_gate_script.js).
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  gate_main "$@"
  exit $?
fi
