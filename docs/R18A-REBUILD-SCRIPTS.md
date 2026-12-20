# R18a rebuild scripts

Scripts for a future rebuild of a host onto the OS mainnet will use. They
record the procedure and render a tree a container can check. They do not
wipe a machine, call a provider, change DNS, or install a Shear binary.

A live wipe or reinstall still needs Raskul's GO, one host at a time, after
shear-dev. This tree is the November scripting work only.

## What the scripts cover

The scriptable parts of roadmap items 3–9:

1. **Inventory template.** `inventory/render-inventory-template.sh` prints a
   blank record of services, timers, cron jobs, users, ports, and disk. Any
   extra argument, including `--probe`, is refused. The script does not read
   a live machine.
2. **Backup allowlist.** `backup/check-backup-plan.sh` accepts only relative
   paths under `inventory/`, `firewall/`, `units/`, `launch-log/`, and
   `updates/`. It refuses a plan that names `tip.json` or a datadir, a
   wallet, a private key, or a copy command (`cp`, `rsync`, `scp`, `tar`).
   Remote access and certificate keys are re-established by the operator.
   They are outside the backup set.
3. **Address check.** `ip/check-config-ips.sh` reads a config file or
   directory. The only literal addresses it accepts are `127.0.0.1` and
   `::1` (a zone id is accepted only on exact `::1`). A two- or three-octet
   dotted form is refused. Any other literal, including a private or
   unspecified address, is refused, and the literal is not printed. A
   symlink in a scanned directory is refused. DNS names such as
   `seed.example.invalid` and `${VARIABLE}` binds are accepted. A config
   line that names `tip.json` or a datadir is refused.
   `ip/ip-persistence-placeholder.sh` prints `ip-persistence: deferred` and
   `provider API: placeholder`. It has no provider client. The live
   persistence check stays out of band.
4. **Fresh-image procedure.** `rebuild.sh` (and
   `reinstall/reinstall-from-image.sh`) dry-runs debian, fedora, and ubuntu.
   Allowed image tokens are `debian:13`, `fedora:44`, `ubuntu:26.04`, and
   `FRESH_IMAGE_PLACEHOLDER`. The default mode is `--dry-run`. `--apply`
   runs only when `SHEAR_REBUILD_CONTAINER=1` and the process is inside a
   container. After `realpath`, the destination must be
   `/var/lib/shear-rebuild` or a child of the workspace `TMPDIR`. It does
   not partition a disk or install packages.
5. **Firewall template.** `firewall/render-firewall.sh` reads a name/port
   config and writes an nftables table with `policy drop`, ICMP
   echo-request, ICMP destination-unreachable frag-needed, and ipv6-icmp
   neighbour solicit, neighbour advert, and router advert. Other accepts
   are the named TCP ports. Port 18332 and any line marked `loopback` are
   refused, so RPC stays on loopback. The render fails unless the file
   names an `ssh` or `admin` port, or `--no-admin` is passed.
   `firewall/ports.example.conf` names `ssh` and the p2p port. A live
   rebuild passes its own file. The per-host list stays in the
   maintainers' tracker.
6. **Update routine.** Debian and Ubuntu get
   `updates/apt-unattended-security.conf` (security origin only,
   `Automatic-Reboot` false). Fedora gets
   `updates/dnf-automatic-security.conf` (`upgrade_type = security`,
   `reboot = never`). A kernel reboot is done by hand and appended with
   `updates/log-kernel-reboot.sh`. That script does not reboot the machine.
7. **Post-rebuild check.** `post/post-rebuild-check.sh` lists `*.service`
   files, the named ports, and the files in a tree. It writes a launch log
   whose runtime and listener fields are `not observed`. A unit without
   `Restart=no`, or with any other `Restart=` value, fails the check. The
   placeholder unit
   `scripts/host-rebuild/post/shear-placeholder.service` is `Restart=no` and
   its `ExecStart` is `/bin/true`. It does not start a node.

## Left for a later GO

- A real-host inventory, a provider address-persistence call, a DNS TTL
  change, and a live reinstall.
- Installing the recorded packages (`nftables`, `unattended-upgrades` or
  `dnf-automatic`) and enabling their timers. The firewall render at that
  install must name an `ssh` or `admin` port, or the operator passes
  `--no-admin` on purpose. Port 18332 stays on loopback and is not opened.
  `--apply` may write only to `/var/lib/shear-rebuild` or a child of the
  workspace TMPDIR.
- Installing a node, pool, miner, or wallet binary, and replacing the
  placeholder unit's `ExecStart`.
- Debian and Fedora CI jobs. Those belong to the sibling workflow sub-job.
- openSUSE. The pack images include it. This procedure's OS switch is
  debian, fedora, and ubuntu.

## Quick check

From a checkout of this branch, with `TMPDIR` pointed at a workspace
directory:

```bash
export TMPDIR="$PWD/.shear/r18a"
mkdir -p "$TMPDIR"
bash scripts/host-rebuild/tests/test_rebuild_guards.sh
```

The test sets its own workspace `TMPDIR` under `.shear/` and refuses to use
`/tmp`. It finishes in seconds.

Dry-run one OS by hand:

```bash
export TMPDIR="$PWD/.shear/r18a"
mkdir -p "$TMPDIR"
bash scripts/host-rebuild/rebuild.sh --dry-run \
  --os debian --image debian:13 \
  --config scripts/host-rebuild/config/example \
  --backup-plan scripts/host-rebuild/backup/backup-plan.example.txt \
  --ports scripts/host-rebuild/firewall/ports.example.conf
```

Swap `--os fedora --image fedora:44` or `--os ubuntu --image ubuntu:26.04`.
`FRESH_IMAGE_PLACEHOLDER` is accepted for any of the three OS names.

## Container checks for our hosts

These pull base images and start containers. Run them on our hosts, not as
part of the agent quick check. Each command runs the guard test, a dry-run,
`--apply` into the container's own filesystem, and the post-rebuild check
against that tree. The container is removed afterwards. No host inventory,
provider call, DNS change, or disk reinstall is included.

```bash
work=$PWD
run_one() {
  local image="$1"
  local os="$2"
  docker run --rm \
    -v "$work:/src:ro" \
    -e SHEAR_REBUILD_CONTAINER=1 \
    "$image" \
    bash -lc "mkdir -p /workspace-tmp && export TMPDIR=/workspace-tmp \
      && bash /src/scripts/host-rebuild/tests/test_rebuild_guards.sh \
      && bash /src/scripts/host-rebuild/rebuild.sh --dry-run \
           --os ${os} --image ${image} \
           --config /src/scripts/host-rebuild/config/example \
           --backup-plan /src/scripts/host-rebuild/backup/backup-plan.example.txt \
           --ports /src/scripts/host-rebuild/firewall/ports.example.conf \
      && bash /src/scripts/host-rebuild/rebuild.sh --apply \
           --os ${os} --image ${image} \
           --config /src/scripts/host-rebuild/config/example \
           --backup-plan /src/scripts/host-rebuild/backup/backup-plan.example.txt \
           --ports /src/scripts/host-rebuild/firewall/ports.example.conf \
           --destdir /var/lib/shear-rebuild \
      && bash /src/scripts/host-rebuild/post/post-rebuild-check.sh \
           --units /var/lib/shear-rebuild/units \
           --ports /src/scripts/host-rebuild/firewall/ports.example.conf \
           --tree /var/lib/shear-rebuild \
           --launch-log /workspace-tmp/launch-log.txt \
      && grep -F 'runtime_services: not observed' /workspace-tmp/launch-log.txt \
      && grep -F 'Restart=no' /var/lib/shear-rebuild/units/shear-placeholder.service"
}
run_one debian:13 debian
run_one fedora:44 fedora
run_one ubuntu:26.04 ubuntu
```

There is no longer disk-image or package-install rehearsal in this tree.
`--apply` writes the rendered files and stops.
