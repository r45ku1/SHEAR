#!/usr/bin/env python3
"""Shear pool: turn a staged pack folder into the files people download.

  finish_pack.py linux STAGE OUT     the .tar.gz and its .sha256, a .deb when dpkg-deb is on the
                                     builder, an Arch PKGBUILD whose source is the tarball, and
                                     SHA256SUMS
  finish_pack.py windows STAGE OUT   the .zip and its .sha256, and SHA256SUMS
  finish_pack.py put SHIP OUT        move the files of SHIP (a staging folder the two above
                                     wrote, whose pack pack_check.py has passed) into OUT, and
                                     add them to OUT's SHA256SUMS

STAGE is the staged folder (its name is the pack's name, shear-pool-<version>-<platform>).
build_linux.sh and build_windows.sh write the archives into a staging folder in their work
folder, check the pack there, and only then put it in OUT: a refused pack is never in OUT.
Every archive is reproducible on one builder: sorted names, owner 0/0, every time set to
SOURCE_DATE_EPOCH. Nothing here starts the pool, enables the unit or downloads anything.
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

EPOCH = int(os.environ.get("SOURCE_DATE_EPOCH", "1700000000"))
NAME = "shear-pool"
PREFIX = "/opt/shear-pool"
UNIT_DIR = "/usr/lib/systemd/system"
SYSUSERS = "/usr/lib/sysusers.d/shear-pool.conf"
DESCRIPTION = "Shear pool: the mainnet mining pool of Shear's Quantum-Immune Ledger Locks"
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
                raise SystemExit(f"finish_pack: {os.path.relpath(full, stage)} in the staged folder is not a regular file")
            out.append(os.path.relpath(full, stage).replace(os.sep, "/"))
    return sorted(out)


def mode_of(path: str) -> int:
    return 0o755 if os.stat(path).st_mode & stat.S_IXUSR else 0o644


def version_of(stage: str) -> str:
    with open(os.path.join(stage, "package.json"), encoding="utf-8") as fh:
        pkg = json.load(fh)
    if pkg.get("name") != NAME:
        raise SystemExit(f"finish_pack: the staged package is {pkg.get('name')!r}, not {NAME}")
    version = pkg["version"]
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise SystemExit(f"finish_pack: version {version!r} is not N.N.N")
    return version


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
            # cmd.exe does not read a batch file with LF endings reliably (.cmd and .bat alike: the
            # repository stores example.bat with LF); the PIN is read by findstr.
            if rel.endswith((".cmd", ".bat")) or rel == "runtime/PIN":
                data = crlf(data)
            info = zipfile.ZipInfo(f"{top}/{rel}", date_time=when)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = ((stat.S_IFREG | mode_of(full)) & 0xFFFF) << 16
            z.writestr(info, data)


def wrapper() -> str:
    return f'#!/bin/sh\nexec {PREFIX}/{NAME} "$@"\n'


POSTINST = f"""#!/bin/sh
# Make user shear-pool from the package's sysusers file. The unit is not enabled or started.
set -e
if [ "$1" = "configure" ]; then
  if command -v systemd-sysusers >/dev/null 2>&1; then
    systemd-sysusers {SYSUSERS}
  elif ! getent passwd shear-pool >/dev/null 2>&1; then
    adduser --system --group --home /var/lib/shear-pool --no-create-home --shell /usr/sbin/nologin shear-pool
  fi
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload || true
  fi
fi
exit 0
"""

POSTRM = """#!/bin/sh
# /var/lib/shear-pool and user shear-pool stay: a pool with a fee keeps its fee folder there.
set -e
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload || true
fi
if [ "$1" = "purge" ]; then
  echo "shear-pool: /var/lib/shear-pool and user shear-pool were not removed."
fi
exit 0
"""


def install_tree(stage: str, root: str) -> None:
    """The installed layout of the deb."""
    shutil.copytree(stage, root + PREFIX, symlinks=False)
    os.makedirs(root + "/usr/bin", exist_ok=True)
    with open(root + "/usr/bin/" + NAME, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(wrapper())
    os.chmod(root + "/usr/bin/" + NAME, 0o755)
    os.makedirs(root + UNIT_DIR, exist_ok=True)
    shutil.copy2(os.path.join(stage, "shear-pool.service"), root + UNIT_DIR + "/shear-pool.service")
    os.chmod(root + UNIT_DIR + "/shear-pool.service", 0o644)
    os.makedirs(os.path.dirname(root + SYSUSERS), exist_ok=True)
    shutil.copy2(os.path.join(stage, "sysusers.d", "shear-pool.conf"), root + SYSUSERS)
    os.chmod(root + SYSUSERS, 0o644)
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames + filenames:
            os.utime(os.path.join(dirpath, name), (EPOCH, EPOCH), follow_symlinks=False)


def write_deb(stage: str, out: str, version: str) -> str | None:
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
                f"Package: {NAME}\n"
                f"Version: {version}\n"
                "Section: net\n"
                "Priority: optional\n"
                "Architecture: amd64\n"
                f"Maintainer: {MAINTAINER}\n"
                "Depends: libc6 (>= 2.28), libstdc++6, libgcc-s1, systemd\n"
                f"Description: {DESCRIPTION}\n"
                " A self-contained pool with its own Node.js runtime, in /opt/shear-pool.\n"
                " It stands in front of a Shear Sentinel node on the same machine. The unit\n"
                " shear-pool.service is installed, not enabled, and runs as user shear-pool\n"
                " with /var/lib/shear-pool as its state folder.\n"
            )
        for name, body in (("postinst", POSTINST), ("postrm", POSTRM)):
            path = os.path.join(debian, name)
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.write(body)
            os.chmod(path, 0o755)
        dest = os.path.join(out, f"{NAME}_{version}_amd64.deb")
        subprocess.check_call(["dpkg-deb", "--root-owner-group", "-Zxz", "-z6", "--build", root, dest],
                              stdout=subprocess.DEVNULL)
        return dest
    finally:
        shutil.rmtree(root, ignore_errors=True)


def write_pkgbuild(out: str, tar_name: str, tar_sha: str, version: str) -> str:
    """Arch: the source is the tarball beside this file, by name, with its real SHA-256."""
    top = tar_name[: -len(".tar.gz")]
    lines = [
        "# Shear pool for Arch Linux. Build with makepkg beside the tarball it names.",
        f"pkgname={NAME}",
        f"pkgver={version}",
        "pkgrel=1",
        f'pkgdesc="{DESCRIPTION}"',
        "arch=('x86_64')",
        "license=('MIT')",
        "depends=('glibc' 'gcc-libs' 'systemd')",
        "options=('!strip' '!debug')",
        f"source=('{tar_name}')",
        f"sha256sums=('{tar_sha}')",
        "",
        "package() {",
        '  install -d "${pkgdir}/opt" "${pkgdir}/usr/bin"',
        f'  cp -a "${{srcdir}}/{top}" "${{pkgdir}}{PREFIX}"',
        f'  install -Dm644 "${{pkgdir}}{PREFIX}/shear-pool.service" "${{pkgdir}}{UNIT_DIR}/shear-pool.service"',
        f'  install -Dm644 "${{pkgdir}}{PREFIX}/sysusers.d/shear-pool.conf" "${{pkgdir}}{SYSUSERS}"',
        f'  install -Dm644 "${{pkgdir}}{PREFIX}/LICENSE" "${{pkgdir}}/usr/share/licenses/{NAME}/LICENSE"',
        f"  printf '%s\\n' '#!/bin/sh' 'exec {PREFIX}/{NAME} \"$@\"' > \"${{pkgdir}}/usr/bin/{NAME}\"",
        f'  chmod 755 "${{pkgdir}}/usr/bin/{NAME}"',
        "}",
        "",
    ]
    dest = os.path.join(out, "PKGBUILD")
    with open(dest, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines))
    return dest


def write_sums(out: str, paths: list[str]) -> None:
    """SHA256SUMS of every pack in OUT, the ones made here and any made before (the other platform)."""
    rows = {}
    old = os.path.join(out, "SHA256SUMS")
    if os.path.exists(old):
        with open(old, encoding="utf-8") as fh:
            for line in fh:
                digest, _, name = line.rstrip("\n").partition("  ")
                if name and os.path.exists(os.path.join(out, name)):
                    rows[name] = digest
    for p in paths:
        rows[os.path.basename(p)] = sha256(p)
    with open(old, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("".join(f"{rows[n]}  {n}\n" for n in sorted(rows)))


def put(ship: str, out: str) -> list[str]:
    """Every file of SHIP but its own SHA256SUMS moves into OUT; each but a .sha256 is added to
    OUT's SHA256SUMS, beside the rows of the packs already there."""
    os.makedirs(out, exist_ok=True)
    names = sorted(n for n in os.listdir(ship) if n != "SHA256SUMS")
    for n in names:
        full = os.path.join(ship, n)
        if os.path.islink(full) or not os.path.isfile(full):
            raise SystemExit(f"finish_pack: {n} in the staging folder is not a regular file")
    moved = []
    for n in names:
        dest = os.path.join(out, n)
        shutil.move(os.path.join(ship, n), dest)
        if not n.endswith(".sha256"):
            moved.append(dest)
    old = os.path.join(ship, "SHA256SUMS")
    if os.path.exists(old):
        os.remove(old)
    write_sums(out, moved)
    return moved


def main(argv: list[str]) -> int:
    if len(argv) == 3 and argv[0] == "put":
        for p in put(os.path.abspath(argv[1]), os.path.abspath(argv[2])):
            print("put out", os.path.basename(p))
        return 0
    if len(argv) != 3 or argv[0] not in ("linux", "windows"):
        raise SystemExit(__doc__)
    platform, stage, out = argv[0], os.path.abspath(argv[1]), os.path.abspath(argv[2])
    version = version_of(stage)
    want = f"{NAME}-{version}-{'linux' if platform == 'linux' else 'win'}-x64"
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
        archive = os.path.join(out, want + ".tar.gz")
        write_tar(stage, archive)
        tar_sha = write_sha256(archive)
        made.append(archive)
        deb = write_deb(stage, out, version)
        if deb:
            made.append(deb)
        made.append(write_pkgbuild(out, os.path.basename(archive), tar_sha, version))
    write_sums(out, made)
    for p in made:
        print("wrote", os.path.basename(p))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
