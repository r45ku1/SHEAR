#!/usr/bin/env python3
"""Shear Sentinel: turn a staged pack folder into the files people download.

  finish_pack.py linux STAGE OUT     the .tar.gz and its .sha256, a .deb when dpkg-deb is on the
                                     builder, an .rpm when rpmbuild is, an Arch PKGBUILD whose
                                     source is the tarball, and SHA256SUMS
  finish_pack.py windows STAGE OUT   the .zip and its .sha256, and SHA256SUMS

STAGE is the staged folder (its name is the pack's name, shear-sentinel-<version>-<platform>);
build_linux.sh and build_windows.sh make it and check it first. For linux the lowest glibc the
pack runs on is read from the pack's own ELF files, written into STAGE as runtime/GLIBC (the
launchers read it), into the sentences "glibc N or newer" of its README.txt and DEPENDENCIES.md,
and into every package. Every archive is reproducible
on one builder: sorted names, owner 0/0, every time set to SOURCE_DATE_EPOCH. Nothing here
starts the node, enables the unit or downloads anything.
"""
from __future__ import annotations

import gzip
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile

from pack_check import GLIBC_DOCS, GLIBC_SAID, glibc_floor, version_text

EPOCH = int(os.environ.get("SOURCE_DATE_EPOCH", "1700000000"))
PREFIX = "/opt/shear-sentinel"
UNIT_DIR = "/usr/lib/systemd/system"
SYSUSERS = "/usr/lib/sysusers.d/shear-sentinel.conf"
DESCRIPTION = "Shear Sentinel: a full node of Shear's Quantum-Immune Ledger Locks"
MAINTAINER = "Shear packaging <packaging@shear.digital>"


def sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def files_of(stage: str) -> list[str]:
    """Every regular file under stage, relative, sorted. A link or a special file stops the pack."""
    out = []
    for dirpath, dirnames, filenames in os.walk(stage):
        dirnames.sort()
        for fn in filenames:
            full = os.path.join(dirpath, fn)
            if os.path.islink(full) or not os.path.isfile(full):
                raise SystemExit(f"finish_pack: {full} is not a regular file")
            out.append(os.path.relpath(full, stage).replace(os.sep, "/"))
    return sorted(out)


def mode_of(path: str) -> int:
    return 0o755 if os.stat(path).st_mode & stat.S_IXUSR else 0o644


def version_of(stage: str) -> str:
    with open(os.path.join(stage, "sentinel", "package.json"), encoding="utf-8") as fh:
        version = json.load(fh)["version"]
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise SystemExit(f"finish_pack: version {version!r} is not N.N.N")
    return version


def write_glibc_floor(stage: str) -> str:
    """The lowest glibc the pack runs on, measured: runtime/GLIBC, and what the pack's documents
    say. With none found, or a document that does not say it, nothing is made. (The miner pack is
    measured with this too.)"""
    floor = glibc_floor(stage)
    if floor is None:
        raise SystemExit(f"finish_pack: no ELF file under {stage} names a glibc version")
    with open(os.path.join(stage, "runtime", "GLIBC"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(version_text(floor) + "\n")
    for rel in GLIBC_DOCS:
        path = os.path.join(stage, rel)
        with open(path, encoding="utf-8", newline="") as fh:
            text, said = GLIBC_SAID.subn(f"glibc {version_text(floor)} or newer", fh.read())
        if not said:
            raise SystemExit(f"finish_pack: {rel} does not say which glibc the pack needs (glibc N or newer)")
        with open(path, "w", encoding="utf-8", newline="") as fh:
            fh.write(text)
    return version_text(floor)


def write_sha256(path: str) -> str:
    digest = sha256(path)
    with open(path + ".sha256", "w", encoding="utf-8", newline="\n") as fh:
        fh.write(f"{digest}  {os.path.basename(path)}\n")
    return digest


def write_tar(stage: str, dest: str) -> None:
    top = os.path.basename(stage.rstrip("/"))
    with open(dest, "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=EPOCH) as gz:
            with tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tar:
                for rel in files_of(stage):
                    full = os.path.join(stage, rel)
                    info = tarfile.TarInfo(f"{top}/{rel}")
                    info.size = os.path.getsize(full)
                    info.mode = mode_of(full)
                    info.mtime = EPOCH
                    info.uid = info.gid = 0
                    info.uname = info.gname = "root"
                    with open(full, "rb") as fh:
                        tar.addfile(info, fh)


def crlf(data: bytes) -> bytes:
    return data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")


def write_zip(stage: str, dest: str) -> None:
    top = os.path.basename(stage.rstrip("/"))
    when = time.gmtime(max(EPOCH, 315532800))[:6]
    with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED) as z:
        for rel in files_of(stage):
            full = os.path.join(stage, rel)
            with open(full, "rb") as fh:
                data = fh.read()
            # cmd.exe reads a batch file with LF endings as one line; the PIN is read by findstr.
            if rel.endswith(".cmd") or rel == "runtime/PIN":
                data = crlf(data)
            info = zipfile.ZipInfo(f"{top}/{rel}", date_time=when)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = ((stat.S_IFREG | mode_of(full)) & 0xFFFF) << 16
            z.writestr(info, data)


# The commands on the PATH: the node, and ShearK-Miner, which mines on it.
COMMANDS = ("shear-sentinel", "shear-k")


def wrapper(command: str) -> str:
    return f'#!/bin/sh\nexec {PREFIX}/{command} "$@"\n'


POSTINST = f"""#!/bin/sh
# Make user shear from the package's sysusers file. The unit is not enabled or started.
set -e
if [ "$1" = "configure" ]; then
  if command -v systemd-sysusers >/dev/null 2>&1; then
    systemd-sysusers {SYSUSERS}
  elif ! getent passwd shear >/dev/null 2>&1; then
    adduser --system --group --home /var/lib/shear --no-create-home --shell /usr/sbin/nologin shear
  fi
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload || true
  fi
fi
exit 0
"""

POSTRM = """#!/bin/sh
# The data folder /var/lib/shear and user shear stay: they may hold a chain and mined shares.
set -e
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload || true
fi
if [ "$1" = "purge" ]; then
  echo "shear-sentinel: /var/lib/shear and user shear were not removed."
fi
exit 0
"""


def install_tree(stage: str, root: str) -> None:
    """The installed layout, the same for the deb and the rpm."""
    opt = root + PREFIX
    shutil.copytree(stage, opt, symlinks=False)
    os.makedirs(root + "/usr/bin", exist_ok=True)
    for command in COMMANDS:
        with open(root + "/usr/bin/" + command, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(wrapper(command))
        os.chmod(root + "/usr/bin/" + command, 0o755)
    os.makedirs(root + UNIT_DIR, exist_ok=True)
    shutil.copy2(os.path.join(stage, "shear-sentinel.service"), root + UNIT_DIR + "/shear-sentinel.service")
    os.chmod(root + UNIT_DIR + "/shear-sentinel.service", 0o644)
    os.makedirs(os.path.dirname(root + SYSUSERS), exist_ok=True)
    shutil.copy2(os.path.join(stage, "sysusers.d", "shear-sentinel.conf"), root + SYSUSERS)
    os.chmod(root + SYSUSERS, 0o644)
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames + filenames:
            os.utime(os.path.join(dirpath, name), (EPOCH, EPOCH), follow_symlinks=False)


def write_deb(stage: str, out: str, version: str, glibc: str) -> str | None:
    if not shutil.which("dpkg-deb"):
        print("finish_pack: no dpkg-deb on this builder, no .deb")
        return None
    root = tempfile.mkdtemp(prefix=".deb-", dir=out)
    try:
        install_tree(stage, root)
        debian = os.path.join(root, "DEBIAN")
        os.makedirs(debian)
        with open(os.path.join(debian, "control"), "w", encoding="utf-8", newline="\n") as fh:
            fh.write(
                "Package: shear-sentinel\n"
                f"Version: {version}\n"
                "Section: net\n"
                "Priority: optional\n"
                "Architecture: amd64\n"
                f"Maintainer: {MAINTAINER}\n"
                # Pre-Depends: dpkg reads it before it unpacks over a node that is there, and
                # Depends only after.
                f"Pre-Depends: libc6 (>= {glibc})\n"
                "Depends: libstdc++6, libgcc-s1, systemd\n"
                f"Description: {DESCRIPTION}\n"
                " A self-contained node with its own Node.js runtime, in /opt/shear-sentinel.\n"
                " The unit shear-sentinel.service is installed, not enabled, and runs as\n"
                " user shear with /var/lib/shear as its data folder. No chain is shipped.\n"
            )
        for name, body in (("postinst", POSTINST), ("postrm", POSTRM)):
            path = os.path.join(debian, name)
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(body)
            os.chmod(path, 0o755)
        dest = os.path.join(out, f"shear-sentinel_{version}_amd64.deb")
        subprocess.check_call(["dpkg-deb", "--root-owner-group", "-Zxz", "-z6", "--build", root, dest])
        return dest
    finally:
        shutil.rmtree(root, ignore_errors=True)


def write_rpm(stage: str, out: str, version: str, glibc: str) -> str | None:
    if not shutil.which("rpmbuild"):
        print("finish_pack: no rpmbuild on this builder, no .rpm")
        return None
    top = tempfile.mkdtemp(prefix=".rpm-", dir=out)
    try:
        for sub in ("BUILD", "BUILDROOT", "RPMS", "SOURCES", "SPECS", "SRPMS"):
            os.makedirs(os.path.join(top, sub))
        tree = os.path.join(top, "tree")
        install_tree(stage, tree)
        spec = os.path.join(top, "SPECS", "shear-sentinel.spec")
        with open(spec, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(
                "%global _build_id_links none\n"
                "%global source_date_epoch_from_env 1\n"
                "%global clamp_mtime_to_source_date_epoch 1\n"
                "%define _binary_payload w9.gzdio\n"
                "%define __os_install_post %{nil}\n"
                "%define debug_package %{nil}\n"
                "Name: shear-sentinel\n"
                f"Version: {version}\n"
                "Release: 1\n"
                f"Summary: {DESCRIPTION}\n"
                "License: MIT\n"
                "URL: https://shear.digital\n"
                "BuildArch: x86_64\n"
                "AutoProv: no\n"
                # libstdc++ and libgcc_s by soname, from rpm's own scan of the binaries: the
                # package names differ between Fedora and openSUSE. (rpm checks Requires before
                # it unpacks anything.)
                f"Requires: glibc >= {glibc}, systemd\n"
                "\n"
                "%description\n"
                "A self-contained node with its own Node.js runtime, in /opt/shear-sentinel.\n"
                "The unit shear-sentinel.service is installed, not enabled, and runs as\n"
                "user shear with /var/lib/shear as its data folder. No chain is shipped.\n"
                "Erasing the package leaves /var/lib/shear and user shear in place.\n"
                "\n"
                "%install\n"
                "rm -rf %{buildroot}\n"
                "mkdir -p %{buildroot}\n"
                f'cp -a "{tree}/." %{{buildroot}}/\n'
                "mkdir -p %{buildroot}/usr/share/licenses/shear-sentinel\n"
                f"install -m 0644 %{{buildroot}}{PREFIX}/LICENSE %{{buildroot}}/usr/share/licenses/shear-sentinel/LICENSE\n"
                "\n"
                "%post\n"
                "if command -v systemd-sysusers >/dev/null 2>&1; then\n"
                f"  systemd-sysusers {SYSUSERS}\n"
                "elif ! getent passwd shear >/dev/null 2>&1; then\n"
                "  getent group shear >/dev/null || groupadd --system shear\n"
                "  useradd --system --gid shear --home-dir /var/lib/shear --no-create-home --shell /sbin/nologin shear\n"
                "fi\n"
                "\n"
                "%files\n"
                "%license /usr/share/licenses/shear-sentinel/LICENSE\n"
                f"{PREFIX}\n"
                "/usr/bin/shear-sentinel\n"
                "/usr/bin/shear-k\n"
                f"{UNIT_DIR}/shear-sentinel.service\n"
                f"{SYSUSERS}\n"
            )
        subprocess.check_call(["rpmbuild", "-bb", "--define", f"_topdir {top}", spec])
        found = []
        for dirpath, _dirs, names in os.walk(os.path.join(top, "RPMS")):
            found += [os.path.join(dirpath, n) for n in names if n.endswith(".rpm")]
        if len(found) != 1:
            raise SystemExit(f"finish_pack: expected one rpm, got {found}")
        dest = os.path.join(out, os.path.basename(found[0]))
        shutil.copy2(found[0], dest)
        return dest
    finally:
        shutil.rmtree(top, ignore_errors=True)


def write_pkgbuild(out: str, tar_name: str, tar_sha: str, version: str, glibc: str) -> str:
    """Arch: the source is the tarball beside this file, by name, with its real SHA-256."""
    top = tar_name[: -len(".tar.gz")]
    lines = [
        "# Shear Sentinel for Arch Linux. Build with makepkg beside the tarball it names.",
        "pkgname=shear-sentinel",
        f"pkgver={version}",
        "pkgrel=1",
        f'pkgdesc="{DESCRIPTION}"',
        "arch=('x86_64')",
        "license=('MIT')",
        f"depends=('glibc>={glibc}' 'gcc-libs' 'systemd')",
        "options=('!strip' '!debug')",
        f"source=('{tar_name}')",
        f"sha256sums=('{tar_sha}')",
        "",
        "package() {",
        '  install -d "${pkgdir}/opt" "${pkgdir}/usr/bin"',
        f'  cp -a "${{srcdir}}/{top}" "${{pkgdir}}{PREFIX}"',
        f'  install -Dm644 "${{pkgdir}}{PREFIX}/shear-sentinel.service" "${{pkgdir}}{UNIT_DIR}/shear-sentinel.service"',
        f'  install -Dm644 "${{pkgdir}}{PREFIX}/sysusers.d/shear-sentinel.conf" "${{pkgdir}}{SYSUSERS}"',
        f'  install -Dm644 "${{pkgdir}}{PREFIX}/LICENSE" "${{pkgdir}}/usr/share/licenses/shear-sentinel/LICENSE"',
        f"  printf '%s\\n' '#!/bin/sh' 'exec {PREFIX}/shear-sentinel \"$@\"' > \"${{pkgdir}}/usr/bin/shear-sentinel\"",
        f"  printf '%s\\n' '#!/bin/sh' 'exec {PREFIX}/shear-k \"$@\"' > \"${{pkgdir}}/usr/bin/shear-k\"",
        '  chmod 755 "${pkgdir}/usr/bin/shear-sentinel" "${pkgdir}/usr/bin/shear-k"',
        "}",
        "",
    ]
    dest = os.path.join(out, "PKGBUILD")
    with open(dest, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines))
    return dest


def write_sums(out: str, paths: list[str]) -> None:
    rows = [f"{sha256(p)}  {os.path.basename(p)}" for p in sorted(paths)]
    with open(os.path.join(out, "SHA256SUMS"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(rows) + "\n")


def main(argv: list[str]) -> int:
    if len(argv) != 3 or argv[0] not in ("linux", "windows"):
        raise SystemExit(__doc__)
    platform, stage, out = argv[0], os.path.abspath(argv[1]), os.path.abspath(argv[2])
    version = version_of(stage)
    want = f"shear-sentinel-{version}-{'linux' if platform == 'linux' else 'win'}-x64"
    if os.path.basename(stage) != want:
        raise SystemExit(f"finish_pack: the staged folder is {os.path.basename(stage)}, not {want}")
    os.makedirs(out, exist_ok=True)
    made = []
    if platform == "windows":
        archive = os.path.join(out, want + ".zip")
        write_zip(stage, archive)
        write_sha256(archive)
        made.append(archive)
    else:
        glibc = write_glibc_floor(stage)
        print(f"finish_pack: the pack needs glibc {glibc}")
        archive = os.path.join(out, want + ".tar.gz")
        write_tar(stage, archive)
        tar_sha = write_sha256(archive)
        made.append(archive)
        for extra in (write_deb(stage, out, version, glibc), write_rpm(stage, out, version, glibc)):
            if extra:
                made.append(extra)
        made.append(write_pkgbuild(out, os.path.basename(archive), tar_sha, version, glibc))
    write_sums(out, made)
    for p in made:
        print("wrote", p)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
