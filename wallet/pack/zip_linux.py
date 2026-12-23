#!/usr/bin/env python3
"""Pack the Flutter Linux release bundle into shear-wallet-<pin>-linux.zip and
shear-wallet-<pin>-archlinux.zip (the same tree with wallet/pack/archlinux/PKGBUILD).

    python3 wallet/pack/zip_linux.py --pin <pin> [--bundle <dir>] [--dist <dir>]

A zip is the whole wallet: unpack it and start shear_wallet. Nothing is downloaded and
nothing is set up. So a bundle is refused when it lacks the runner, the wallet library or the
prover of the new chain (crypto/native/qr/build-desktop-natives.sh, which the Linux CMake
installs under lib/), the range prover or ShearHash; when a file that must run would not
(no run bit in the zip); or when any ELF file in it needs a shared GCC runtime, which a
Linux desktop need not have; when an ELF file asks for a library that is neither in the bundle
nor one of SYSTEM below; when libsodium is not in it (the wallet would fall back to slow Dart
code without a word); or when a file names a folder of the machine that built it
(sentinel/pack/pack_scan.py). NEEDS.txt in each zip names what the machine must have: the
glibc and the system libraries, both read from the bundle's own ELF files; the PKGBUILD names
that glibc and the SHA-256 of the linux zip written beside it. Run as a command it copies this
machine's libsodium, with its licence and version, into the bundle first (Debian and Ubuntu:
the package libsodium-dev). wallet-linux.yml and pack_linux_de.sh put theirs in themselves and
write their zips, the Fedora one too, with pack() here. It builds nothing and uploads nothing.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import re
import shutil
import stat
import sys
import time
import zipfile

_PACK = os.path.abspath(os.path.dirname(__file__))
REPO = os.path.abspath(os.path.join(_PACK, "..", ".."))
sys.path.insert(0, os.path.join(REPO, "scripts", "licenses"))
sys.path.insert(0, os.path.join(REPO, "sentinel", "pack"))
import glibc_floor as glibc  # noqa: E402
import pack_scan  # noqa: E402
import release_notices  # noqa: E402

RUNNER = "shear_wallet"
PROVER = "lib/shear-qr-binius-spend"
# What the wallet opens at run time, beside Flutter's own files. Without the first two a
# wallet opens and cannot send, lock, vote or claim.
NEEDED = (RUNNER, "lib/libshear_qr_wallet.so", PROVER, "lib/libshear_admit.so", "lib/libshear_v3.so", "lib/libapp.so", "lib/libflutter_linux_gtk.so")
# The names the wallet opens libsodium by (wallet/lib/shear_sodium.dart), one of which is in the
# bundle, and where a build machine has it.
SODIUM = ("lib/libsodium.so.26", "lib/libsodium.so.23")
SODIUM_DIRS = ("/usr/lib/x86_64-linux-gnu", "/usr/lib64", "/usr/lib", "/usr/local/lib")
# What a bundle may ask of the machine: what NEEDS.txt calls it, and the libraries it stands for.
# Any other library is in the bundle's lib folder or the bundle is refused.
SYSTEM = {
    "glibc": ("libc.so.6", "libm.so.6", "libdl.so.2", "libpthread.so.0", "librt.so.1", "ld-linux-x86-64.so.2"),
    "GTK 3, with what it brings": (
        "libgtk-3.so.0", "libgdk-3.so.0", "libgdk_pixbuf-2.0.so.0", "libglib-2.0.so.0", "libgobject-2.0.so.0",
        "libgio-2.0.so.0", "libgmodule-2.0.so.0", "libpango-1.0.so.0", "libpangocairo-1.0.so.0", "libpangoft2-1.0.so.0",
        "libharfbuzz.so.0", "libatk-1.0.so.0", "libcairo.so.2", "libcairo-gobject.so.2", "libepoxy.so.0",
        "libfontconfig.so.1", "libfreetype.so.6", "libz.so.1",
    ),
    "libsecret": ("libsecret-1.so.0",),
}
# The files the user or the wallet starts.
RUNS = (RUNNER, PROVER)
# The zips there are: the archlinux one has a PKGBUILD more, the fedora one is the linux one by another name.
FLAVORS = ("linux", "archlinux", "fedora")
ARCH_PKGBUILD = os.path.join(_PACK, "archlinux", "PKGBUILD")


def check_bundle(bundle: str) -> None:
    for name in NEEDED:
        path = os.path.join(bundle, *name.split("/"))
        if not os.path.isfile(path):
            hint = "crypto/native/qr/build-desktop-natives.sh, then " if "qr" in name else ""
            sys.exit(f"missing {path}: run {hint}flutter build linux --release first")
    for name in RUNS:
        path = os.path.join(bundle, *name.split("/"))
        if not os.stat(path).st_mode & stat.S_IXUSR:
            sys.exit(f"{path} may not be run: it has no run bit")
    if not any(os.path.isfile(p) and release_notices.is_elf(p) for p in (os.path.join(bundle, *n.split("/")) for n in SODIUM)):
        sys.exit(f"{bundle} holds no libsodium ({' or '.join(SODIUM)}): without it the wallet runs its slow Dart code")


def system_libraries(bundle: str) -> dict[str, list[str]]:
    """What the bundle's ELF files ask of the machine, by its name in SYSTEM."""
    lib = os.path.join(bundle, "lib")
    own = set(os.listdir(lib))
    names = {so: name for name, sos in SYSTEM.items() for so in sos}
    found: dict[str, set[str]] = {name: set() for name in SYSTEM}
    bad = []
    for dp, _dns, fns in os.walk(bundle):
        for fn in sorted(fns):
            path = os.path.join(dp, fn)
            if not release_notices.is_elf(path):
                continue
            for so in release_notices.elf_needed(path):
                if so in names:
                    found[names[so]].add(so)
                elif so not in own:
                    bad.append(f"{os.path.relpath(path, bundle).replace(os.sep, '/')} needs {so}")
    if bad:
        sys.exit(f"{'; '.join(sorted(bad))}: neither in the bundle's lib folder nor a system library NEEDS.txt names")
    return {name: sorted(sos) for name, sos in found.items() if sos}


def add_libsodium(bundle: str) -> tuple[list[tuple[str, str]], dict[str, str]]:
    """Copy this machine's libsodium into the bundle. Returns pack()'s members and texts for it:
    its licence and its exact version."""
    for name in SODIUM:
        for folder in SODIUM_DIRS:
            src = os.path.join(folder, os.path.basename(name))
            if os.path.isfile(src):
                os.makedirs(os.path.join(bundle, "lib"), exist_ok=True)
                dest = os.path.join(bundle, *name.split("/"))
                shutil.copyfile(src, dest)
                os.chmod(dest, 0o644)
                return (release_notices.runtime_license_members([src], "lib/licenses", REPO),
                        {release_notices.RUNTIME_VERSIONS: release_notices.runtime_versions_text([src])})
    sys.exit(f"this machine has no libsodium ({' or '.join(os.path.basename(n) for n in SODIUM)}): install libsodium-dev, then pack again")


def add_tree(z: zipfile.ZipFile, root: str) -> None:
    for dp, dns, fns in os.walk(root):
        dns.sort()
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            z.write(p, os.path.relpath(p, root).replace("\\", "/"))


def add_text(z: zipfile.ZipFile, name: str, text: str) -> None:
    info = zipfile.ZipInfo(name, time.localtime()[:6])
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 3
    info.external_attr = (stat.S_IFREG | 0o644) << 16
    z.writestr(info, text)


def glibc_of(bundle: str) -> str:
    floor = glibc.glibc_floor(bundle)
    if floor is None:
        sys.exit(f"no ELF file under {bundle} names a glibc version")
    return glibc.version_text(floor)


def needs_text(glibc: str, system: dict[str, list[str]]) -> str:
    rest = "".join(f"  - {name} ({', '.join(sos)})\n" for name, sos in system.items() if name != "glibc")
    return (
        "Continuum for Linux needs, on the machine:\n"
        f"  - a 64-bit x86 system with glibc {glibc} or newer\n"
        + rest +
        "On an older glibc it does not start. Debian 12 and Ubuntu 22.04 are not supported in this release.\n"
    )


def arch_pkgbuild(pkgbuild: str, linux: str, glibc: str) -> str:
    """The PKGBUILD of the arch zip: the source one with the glibc and the sum of the linux zip in it."""
    with open(pkgbuild, encoding="utf-8") as fh:
        text = fh.read()
    with open(linux, "rb") as fh:
        digest = hashlib.sha256(fh.read()).hexdigest()
    if "'glibc>=@GLIBC@'" not in text or "sha256sums=('@LINUX_ZIP_SHA256@')" not in text:
        sys.exit(f"PKGBUILD {pkgbuild} has no place for the glibc or for the sum of the zip")
    text = text.replace("@GLIBC@", glibc).replace("@LINUX_ZIP_SHA256@", digest)
    left = re.findall(r"@[A-Z0-9_]+@|\bSKIP\b", text)
    if left:
        sys.exit(f"PKGBUILD {pkgbuild} still holds {', '.join(left)}")
    return text


def check_zip(path: str, notices_repo: str, linux: str | None = None, words=None) -> None:
    """linux: the linux zip an arch zip's PKGBUILD must name. words: as in pack()."""
    with zipfile.ZipFile(path) as z:
        infos = {i.filename: i for i in z.infolist()}
        pkgbuild = z.read("PKGBUILD").decode("utf-8") if "PKGBUILD" in infos else None
    if pkgbuild is not None:
        with open(linux, "rb") as fh:
            digest = hashlib.sha256(fh.read()).hexdigest()
        if re.findall(r"^sha256sums=\((.*)\)$", pkgbuild, re.M) != [f"'{digest}'"]:
            sys.exit(f"{path}: PKGBUILD names another sum than that of {os.path.basename(linux)}")
    for name in NEEDED:
        if name not in infos:
            sys.exit(f"{path} lacks {name}")
    for name in RUNS:
        if not (infos[name].external_attr >> 16) & stat.S_IXUSR:
            sys.exit(f"{path}: {name} has no run bit")
    for name in SODIUM:
        if name in infos and not any(n.startswith(f"lib/licenses/{os.path.basename(name)}/") for n in infos):
            sys.exit(f"{path} lacks the licence of {name}")
    if release_notices.RUNTIME_VERSIONS not in infos:
        sys.exit(f"{path} lacks {release_notices.RUNTIME_VERSIONS}")
    traces = pack_scan.problems(path, pack_scan.word_list() if words is None else words)
    if traces:
        sys.exit("the zip carries traces of the machine that built it: " + "; ".join(traces))
    release_notices.assert_has_notices(list(infos), notices_repo)
    release_notices.assert_linux_zip_clean(path)


def pack(bundle: str, dist: str, pin: str, notices_repo: str = REPO, pkgbuild: str = ARCH_PKGBUILD, flavors=("linux", "archlinux"), members=(), texts=None, words=None) -> list[str]:
    """Write a zip for each flavor, in order. The one place a Linux wallet zip is written.
    members: more files, as (path, name in the zip). texts: more text files, name to text.
    words: what pack_scan.word_list() gave; left out, SHEAR_PACK_WORDS names the list."""
    words = pack_scan.word_list() if words is None else words
    if not flavors or any(f not in FLAVORS for f in flavors) or ("archlinux" in flavors and "linux" not in flavors[:flavors.index("archlinux")]):
        sys.exit(f"refusing flavors {flavors!r}: of {', '.join(FLAVORS)}, with linux before archlinux, whose PKGBUILD names its sum")
    check_bundle(bundle)
    if not os.path.isfile(pkgbuild):
        sys.exit(f"missing {pkgbuild}")
    glibc = glibc_of(bundle)
    needs = needs_text(glibc, system_libraries(bundle))
    os.makedirs(dist, exist_ok=True)
    outs = {f: os.path.join(dist, f"shear-wallet-{pin}-{f}.zip") for f in flavors}
    try:
        for flavor, out in outs.items():
            if os.path.exists(out):
                os.remove(out)
            text = arch_pkgbuild(pkgbuild, outs["linux"], glibc) if flavor == "archlinux" else None
            with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
                if text is not None:
                    add_text(z, "PKGBUILD", text)
                add_text(z, "NEEDS.txt", needs)
                add_tree(z, bundle)
                for src, name in members:
                    z.write(src, name)
                for name, said in (texts or {}).items():
                    add_text(z, name, said)
                release_notices.write_notices(z, notices_repo)
            check_zip(out, notices_repo, outs.get("linux"), words)
            print("wrote", out, "bytes", os.path.getsize(out))
    except SystemExit:
        # Zips of a run that was refused are not left for anyone to take.
        for out in outs.values():
            if os.path.exists(out):
                os.remove(out)
        raise
    return list(outs.values())


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--pin", required=True, help="the wallet pin in the file names (scripts/wallet_pin.sh: WALLET_PIN)")
    ap.add_argument("--bundle", default=os.path.join(REPO, "wallet", "build", "linux", "x64", "release", "bundle"))
    ap.add_argument("--dist", default=os.path.join(REPO, "dist"))
    ap.add_argument("--words", help=f"a file of private words no pack may hold, one a line (or {pack_scan.WORDS_ENV})")
    args = ap.parse_args(argv)
    words = pack_scan.word_list(args.words)
    if not args.pin or any(c in args.pin for c in "/\\ "):
        sys.exit(f"refusing pin {args.pin!r}")
    members, texts = add_libsodium(args.bundle)
    pack(args.bundle, args.dist, args.pin, members=members, texts=texts, words=words)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
