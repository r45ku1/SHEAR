# Shear pool packs: the pinned Node.js runtime. Sourced by build_linux.sh and
# build_windows.sh (bash), with the repository as the working folder.
#
# pinned_runtime <artifact>   artifact is a key of pool/pack/NODE-RUNTIME.json (linux-x64,
#                             win-x64, darwin-x64, darwin-arm64). Sets RUNTIME_VERSION (no leading v) and RUNTIME_FILE, the
#                             cached download, checked against the pin's SHA-256. Downloads from
#                             nodejs.org only when the cache lacks it and POOL_OFFLINE is not 1.
#                             A cached file that fails the pin is removed.
pinned_runtime() {
  local artifact="$1" cache="${POOL_RUNTIME_CACHE:-${PWD}/dist/node-runtime}" file sha partial
  mkdir -p "${cache}"
  eval "$(python3 - "${artifact}" << 'PY'
import json, sys
pin = json.load(open("pool/pack/NODE-RUNTIME.json"))
art = pin["artifacts"][sys.argv[1]]
print(f'RUNTIME_VERSION={pin["version"]}')
print(f'file={art["file"]}')
print(f'sha={art["sha256"]}')
PY
)"
  RUNTIME_FILE="${cache}/${file}"
  partial="${RUNTIME_FILE}.partial"
  rm -f "${partial}"
  if [ -f "${RUNTIME_FILE}" ] && ! echo "${sha}  ${RUNTIME_FILE}" | sha256sum -c - >/dev/null; then
    echo "the cached ${file} fails the pin; removing it" >&2
    rm -f "${RUNTIME_FILE}"
  fi
  if [ ! -f "${RUNTIME_FILE}" ]; then
    if [ "${POOL_OFFLINE:-}" = "1" ]; then
      echo "${file} is not in the runtime cache (POOL_RUNTIME_CACHE), and POOL_OFFLINE=1" >&2
      return 1
    fi
    if ! curl -fsSL -o "${partial}" "https://nodejs.org/dist/v${RUNTIME_VERSION}/${file}"; then
      rm -f "${partial}"
      return 1
    fi
    if ! echo "${sha}  ${partial}" | sha256sum -c - >/dev/null; then
      rm -f "${partial}"
      echo "the downloaded ${file} fails the pin" >&2
      return 1
    fi
    mv "${partial}" "${RUNTIME_FILE}"
  fi
  if ! echo "${sha}  ${RUNTIME_FILE}" | sha256sum -c - >/dev/null; then
    rm -f "${RUNTIME_FILE}"
    echo "${file} fails the pin before use" >&2
    return 1
  fi
}
