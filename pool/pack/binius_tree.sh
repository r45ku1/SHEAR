# Shear pool packs: the Binius64 tree the proof verifier builds from. Sourced by build_linux.sh
# and build_windows.sh (bash), with the repository as the working folder.
#
# binius_tree   fetches the tree at the pin and applies the four patches (fetch-binius64.sh),
#               or with POOL_OFFLINE=1 checks a tree that is already there: at the pin, and
#               holding each of the four patches.
binius_tree() {
  local dir=crypto/native/qr/binius-spend pin tree=crypto/native/qr/binius64-s128
  pin="$(sed -n 's/^PIN=//p' "${dir}/fetch-binius64.sh")"
  if [ "${POOL_OFFLINE:-}" != "1" ]; then
    sh "${dir}/fetch-binius64.sh"
    return
  fi
  if [ "$(git -C "${tree}" rev-parse HEAD 2>/dev/null)" != "${pin}" ]; then
    echo "POOL_OFFLINE=1 and ${tree} is not at the pin ${pin}" >&2
    return 1
  fi
  grep -q '^pub const SECURITY_BITS: usize = 128;$' "${tree}/crates/verifier/src/verify.rs" \
    || { echo "${tree}: the 128-bit patch is not applied" >&2; return 1; }
  [ "$(grep -c 'if !mem::size_of::<T>().is_power_of_two() || ' "${tree}/crates/alloc/src/buffer_pool.rs")" = 2 ] \
    || { echo "${tree}: the digest patch is not applied" >&2; return 1; }
  sh "${dir}/check-binius64-baseline.sh" "${tree}"
  sh "${dir}/check-binius64-queries.sh" "${tree}"
}
