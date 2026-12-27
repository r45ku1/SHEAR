# Shear pool packs: staging shared by build_linux.sh and build_windows.sh (bash), with the
# repository as the working folder.
#
# stage_listed LIST STAGE VERIFIER ADDONS   the files collect.mjs listed: each .js file and page
#                                           as it is, each native module from ADDONS (a folder of
#                                           the platform's builds; empty: the clone's own path),
#                                           and the verifier under bin/
# stage_common STAGE NOTICES                what every pack carries beside the program
stage_listed() {
  local list="$1" stage="$2" verifier="$3" addons="$4" kind path
  while IFS=$'\t' read -r kind path; do
    case "${kind}" in
      js|page) install -D -m 0644 "${path}" "${stage}/${path}" ;;
      addon)
        if [ -n "${addons}" ]; then install -D -m 0755 "${addons}/$(basename "${path}")" "${stage}/${path}"
        else install -D -m 0755 "${path}" "${stage}/${path}"; fi ;;
      bin) install -D -m 0755 "${verifier}" "${stage}/${path}" ;;
      *) echo "collect.mjs: unknown kind ${kind}" >&2; return 1 ;;
    esac
  done < "${list}"
}

stage_common() {
  local stage="$1" notices="$2" f licences
  # The licence files are the tracked ones. A tree that is no git clone lists none: a pack
  # is not staged without them.
  licences="$(git ls-files LICENSES)" || licences=
  if [ -z "${licences}" ]; then
    echo "stage_common: no licence file is listed (git ls-files LICENSES gave none): build the pack in a git clone" >&2
    return 1
  fi
  install -m 0644 package.json "${stage}/package.json"
  install -m 0644 LICENSE "${stage}/LICENSE"
  for f in ${licences}; do install -D -m 0644 "${f}" "${stage}/${f}"; done
  install -m 0644 "${notices}" "${stage}/THIRD_PARTY_NOTICES.txt"
  install -m 0644 pool/pack/DEPENDENCIES.md "${stage}/DEPENDENCIES.md"
  install -m 0644 pool/pack/README.txt "${stage}/README.txt"
  install -D -m 0644 config/public_hosts.json "${stage}/config/public_hosts.json"
  install -D -m 0644 pool/deploy/nginx-stratum-tls.conf "${stage}/deploy/nginx-stratum-tls.conf"
  install -D -m 0644 pool/deploy/nginx-mypool.site.conf "${stage}/deploy/nginx-mypool.site.conf"
  install -D -m 0644 deploy/nginx-shear-stats-cache.conf "${stage}/deploy/nginx-shear-stats-cache.conf"
}
