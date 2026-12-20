# Shared helpers for the host-rebuild scripts.
# Sourced by those scripts. No network, no live inventory, no package install.
# The only literal addresses a config may contain are 127.0.0.1 and ::1.
# A two- or three-octet dotted form is refused. An IPv6 zone id (addr%zone)
# is refused unless the address is exact loopback (::1).

hr_die() {
  echo "host-rebuild: $*" >&2
  exit 1
}

hr_require_workspace_tmpdir() {
  if [[ -z "${TMPDIR:-}" ]]; then
    hr_die "set TMPDIR to a workspace directory"
  fi
  case "$TMPDIR" in
    /tmp|/tmp/*)
      hr_die "refusing TMPDIR under /tmp"
      ;;
    /*)
      ;;
    *)
      hr_die "TMPDIR must be an absolute workspace directory"
      ;;
  esac
  if [[ "$TMPDIR" == "/" || ! -d "$TMPDIR" ]]; then
    hr_die "TMPDIR is not a usable directory"
  fi
}

hr_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Return 0 when the line must be refused because it names chain state.
# Comments are refused too, so a forbidden name cannot hide in one.
hr_refuse_chain_copy_line() {
  local line="$1"
  local lower
  lower=$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')
  if [[ "$lower" == *tip.json* ]]; then
    echo "host-rebuild: refusing tip.json copy" >&2
    return 0
  fi
  if [[ "$lower" == *datadir* ]]; then
    echo "host-rebuild: refusing datadir copy" >&2
    return 0
  fi
  return 1
}

hr_check_ipv4_literal() {
  local addr="$1"
  local a b c d
  # inet_aton short forms (a.b and a.b.c). Exact 127.0.0.1 has four octets.
  if [[ "$addr" =~ ^[0-9]{1,10}(\.[0-9]{1,10}){1,2}$ ]]; then
    echo "host-rebuild: refusing literal address" >&2
    return 1
  fi
  [[ "$addr" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 0
  a="${BASH_REMATCH[1]}"
  b="${BASH_REMATCH[2]}"
  c="${BASH_REMATCH[3]}"
  d="${BASH_REMATCH[4]}"
  if (( 10#$a > 255 || 10#$b > 255 || 10#$c > 255 || 10#$d > 255 )); then
    return 0
  fi
  if [[ "$addr" != "127.0.0.1" ]]; then
    echo "host-rebuild: refusing literal address" >&2
    return 1
  fi
  return 0
}

hr_check_ipv6_literal() {
  local addr="$1"
  # A zone id is part of the token (addr%zone). Only exact ::1 is loopback.
  if [[ "$addr" == *%* ]]; then
    addr="${addr%%\%*}"
  fi
  if [[ "$addr" == "::1" ]]; then
    return 0
  fi
  echo "host-rebuild: refusing literal address" >&2
  return 1
}

hr_scan_word_address() {
  local w="$1"
  local captured=""
  [[ -n "$w" ]] || return 0
  if [[ "$w" =~ ^\[(.+)\]:([0-9]+)$ ]]; then
    captured="${BASH_REMATCH[1]}"
    hr_check_ipv6_literal "$captured" || return 1
    return 0
  fi
  if [[ "$w" =~ ^\[(.+)\]$ ]]; then
    captured="${BASH_REMATCH[1]}"
    hr_check_ipv6_literal "$captured" || return 1
    return 0
  fi
  if [[ "$w" =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3}):([0-9]+)$ ]]; then
    captured="${BASH_REMATCH[1]}"
    hr_check_ipv4_literal "$captured" || return 1
    return 0
  fi
  if [[ "$w" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
    hr_check_ipv4_literal "$w" || return 1
    return 0
  fi
  if [[ "$w" =~ ^([0-9]{1,10}(\.[0-9]{1,10}){1,2})(:[0-9]+)?$ ]]; then
    captured="${BASH_REMATCH[1]}"
    hr_check_ipv4_literal "$captured" || return 1
    return 0
  fi
  if [[ "$w" == *:* && "$w" == *.*.*.* ]]; then
    echo "host-rebuild: refusing literal address" >&2
    return 1
  fi
  # Unbracketed IPv6 with a zone id: addr%zone.
  if [[ "$w" == *%* && "$w" == *:* ]]; then
    hr_check_ipv6_literal "$w" || return 1
    return 0
  fi
  if [[ "$w" =~ ^[0-9A-Fa-f:]+$ && "$w" == *:*:* ]]; then
    hr_check_ipv6_literal "$w" || return 1
    return 0
  fi
  if [[ "$w" =~ [0-9]{1,3}(\.[0-9]{1,3}){3} ]]; then
    captured="${BASH_REMATCH[0]}"
    hr_check_ipv4_literal "$captured" || return 1
    return 0
  fi
  if [[ "$w" =~ [0-9]{1,10}(\.[0-9]{1,10}){1,2} ]]; then
    captured="${BASH_REMATCH[0]}"
    hr_check_ipv4_literal "$captured" || return 1
    return 0
  fi
  return 0
}

hr_scan_line_addresses() {
  local line="$1"
  local flat word
  local noglob=0
  if [[ $- != *f* ]]; then
    set -f
    noglob=1
  fi
  flat=$(printf '%s\n' "$line" | tr '=/"'"'"',;(){}' ' ')
  for word in $flat; do
    if ! hr_scan_word_address "$word"; then
      [[ "$noglob" -eq 1 ]] && set +f
      return 1
    fi
  done
  [[ "$noglob" -eq 1 ]] && set +f
  return 0
}

# Print "name port" lines. Refuse an empty list, a bad token, or a duplicate.
hr_each_port() {
  local file="$1"
  local line trimmed name port mark
  local -i n=0
  local -A seen_name=()
  local -A seen_port=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    trimmed=$(hr_trim "$line")
    [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
    if [[ ! "$trimmed" =~ ^([a-z][a-z0-9-]{0,30})[[:space:]]+([0-9]+)([[:space:]]+([a-z][a-z0-9-]{0,30}))?$ ]]; then
      hr_die "refusing port config line"
    fi
    name="${BASH_REMATCH[1]}"
    port="${BASH_REMATCH[2]}"
    mark="${BASH_REMATCH[4]:-}"
    if [[ "$port" == "18332" || "$mark" == "loopback" ]]; then
      hr_die "refusing loopback port"
    fi
    if [[ -n "$mark" ]]; then
      hr_die "refusing port config line"
    fi
    if (( 10#$port < 1 || 10#$port > 65535 )); then
      hr_die "refusing port config line"
    fi
    if [[ -n "${seen_name[$name]:-}" || -n "${seen_port[$port]:-}" ]]; then
      hr_die "refusing duplicate port"
    fi
    seen_name["$name"]=1
    seen_port["$port"]=1
    printf '%s %s\n' "$name" "$port"
    n+=1
  done < "$file"
  if (( n == 0 )); then
    hr_die "refusing empty port list"
  fi
}

hr_key_or_wallet_path() {
  local path="$1"
  local lower seg
  lower=$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')
  case "$lower" in
    *wallet*|*keystore*|*id_rsa*|*id_ed25519*|*id_ecdsa*)
      return 0
      ;;
    *.key|*.key/*|*.key.*)
      return 0
      ;;
  esac
  local IFS='/'
  read -ra parts <<< "$lower"
  for seg in "${parts[@]}"; do
    case "$seg" in
      key|keys|private|priv)
        return 0
        ;;
    esac
  done
  return 1
}

hr_backup_path_allowed() {
  [[ "$1" =~ ^(inventory|firewall|units|launch-log|updates)/[A-Za-z0-9._-]+$ ]]
}

# --apply may write only to this exact directory, or to a child of TMPDIR.
hr_apply_destdir_allowed() {
  local dest="$1"
  local canon="" tmpcanon=""
  case "$dest" in
    /*) ;;
    *) hr_die "refusing destdir" ;;
  esac
  canon=$(realpath -m -- "$dest") || hr_die "refusing destdir"
  tmpcanon=$(realpath -m -- "$TMPDIR") || hr_die "refusing destdir"
  if [[ "$canon" == "/var/lib/shear-rebuild" ]]; then
    return 0
  fi
  if [[ -n "$tmpcanon" && "$tmpcanon" != "/" && "$canon" == "$tmpcanon"/* ]]; then
    return 0
  fi
  hr_die "refusing destdir"
}

hr_in_container() {
  [[ "${SHEAR_REBUILD_CONTAINER:-}" == "1" ]] || return 1
  if [[ -f /.dockerenv || -f /run/.containerenv ]]; then
    return 0
  fi
  if [[ -r /proc/1/cgroup ]] && grep -qE 'docker|containerd|podman|lxc' /proc/1/cgroup; then
    return 0
  fi
  return 1
}
