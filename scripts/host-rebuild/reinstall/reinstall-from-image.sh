#!/bin/bash
# Dry-run the fresh-image reinstall procedure, or render its tree inside a container.
# Does not partition a disk, call a provider, install packages, or start a service.
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/lib/common.sh"
HR_ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"

hr_require_workspace_tmpdir

mode=""
saw_dry=0
saw_apply=0
os=""
image=""
config=""
plan=""
ports=""
destdir=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run|--apply)
      ;;
    --os|--image|--config|--backup-plan|--ports|--destdir)
      [[ $# -ge 2 ]] || hr_die "missing arguments"
      ;;
  esac
  case "$1" in
    --dry-run)
      saw_dry=1
      shift
      ;;
    --apply)
      saw_apply=1
      shift
      ;;
    --os)
      os="$2"
      shift 2
      ;;
    --image)
      image="$2"
      shift 2
      ;;
    --config)
      config="$2"
      shift 2
      ;;
    --backup-plan)
      plan="$2"
      shift 2
      ;;
    --ports)
      ports="$2"
      shift 2
      ;;
    --destdir)
      destdir="$2"
      shift 2
      ;;
    *)
      hr_die "unknown argument"
      ;;
  esac
done

if [[ "$saw_dry" -eq 1 && "$saw_apply" -eq 1 ]]; then
  hr_die "refusing mixed mode"
fi
if [[ "$saw_apply" -eq 1 ]]; then
  mode="apply"
else
  mode="dry-run"
fi

if [[ -z "$os" || -z "$image" || -z "$config" || -z "$plan" || -z "$ports" ]]; then
  hr_die "usage: rebuild.sh --dry-run|--apply --os debian|fedora|ubuntu --image IMAGE --config DIR --backup-plan FILE --ports FILE [--destdir DIR]"
fi

case "$os:$image" in
  debian:debian:13|debian:FRESH_IMAGE_PLACEHOLDER) ;;
  fedora:fedora:44|fedora:FRESH_IMAGE_PLACEHOLDER) ;;
  ubuntu:ubuntu:26.04|ubuntu:FRESH_IMAGE_PLACEHOLDER) ;;
  *)
    hr_die "refusing os or image"
    ;;
esac

bash "$HR_ROOT/ip/check-config-ips.sh" "$config"
bash "$HR_ROOT/ip/check-config-ips.sh" "$ports"
bash "$HR_ROOT/backup/check-backup-plan.sh" "$plan"

if [[ "$mode" == "apply" ]]; then
  if [[ -z "$destdir" ]]; then
    hr_die "missing --destdir"
  fi
  hr_apply_destdir_allowed "$destdir"
  if ! hr_in_container; then
    hr_die "refusing --apply outside a container"
  fi
else
  destdir="$TMPDIR/rebuild-out"
  hr_apply_destdir_allowed "$destdir"
  rm -rf "$destdir"
fi

mkdir -p "$destdir/units" "$destdir/inventory" "$destdir/firewall" "$destdir/updates" "$destdir/launch-log"

bash "$HR_ROOT/inventory/render-inventory-template.sh" > "$destdir/inventory/record.json"
cp "$HR_ROOT/post/shear-placeholder.service" "$destdir/units/shear-placeholder.service"
cp "$ports" "$destdir/firewall/ports.conf"
bash "$HR_ROOT/firewall/render-firewall.sh" "$ports" > "$destdir/firewall/ports.nft"
cp "$HR_ROOT/updates/kernel-reboot-log.template" "$destdir/updates/kernel-reboot-log.template"

case "$os" in
  debian|ubuntu)
    cp "$HR_ROOT/updates/apt-unattended-security.conf" "$destdir/updates/apt-unattended-security.conf"
    update_template="apt-unattended-security.conf"
    packages="nftables unattended-upgrades"
    ;;
  fedora)
    cp "$HR_ROOT/updates/dnf-automatic-security.conf" "$destdir/updates/dnf-automatic-security.conf"
    update_template="dnf-automatic-security.conf"
    packages="nftables dnf-automatic"
    ;;
esac

bash "$HR_ROOT/post/post-rebuild-check.sh" \
  --units "$destdir/units" \
  --ports "$ports" \
  --tree "$destdir" \
  --launch-log "$destdir/launch-log/entry.txt"

bash "$HR_ROOT/ip/ip-persistence-placeholder.sh"

printf '%s\n' "mode: $mode"
printf '%s\n' "os: $os"
printf '%s\n' "image: $image"
printf '%s\n' "ip-check: pass"
printf '%s\n' "backup-check: pass"
printf '%s\n' "firewall: rendered"
printf '%s\n' "restart: no"
printf '%s\n' "runtime: not observed"
printf '%s\n' "reboot: manual"
printf '%s\n' "update-template: $update_template"
printf '%s\n' "packages-not-installed: $packages"
printf '%s\n' "tree: $destdir"
printf '%s\n' \
  "procedure: inventory-template" \
  "procedure: backup-allowlist" \
  "procedure: address-check" \
  "procedure: ip-persistence-deferred" \
  "procedure: fresh-image" \
  "procedure: firewall-from-config" \
  "procedure: security-updates-only" \
  "procedure: unit-restart-no" \
  "procedure: post-rebuild-check"
