#!/usr/bin/env python3
"""Pack the Flutter Linux release bundle into shear-wallet-<pin>-linux.zip and
shear-wallet-<pin>-archlinux.zip (the same tree with wallet/pack/archlinux/PKGBUILD).

    python3 wallet/pack/zip_linux.py --pin <pin> [--bundle <dir>] [--dist <dir>]

A zip is the whole wallet: unpack it and start shear_wallet. Nothing is downloaded and
nothing is set up. So a bundle is refused when it lacks the runner, the wallet library or the
prover of the new chain (crypto/native/qr/build-desktop-natives.sh, which the Linux CMake
installs under lib/), the range prover or ShearHash; when a file that must run would not
(no run bit in the zip); or when any ELF file in it needs a shared GCC runtime, which a
Linux desktop need not have. It builds nothing and uploads nothing.
"""
from __future__ import annotations

import argparse
import os
import stat
import sys
import zipfile

_PACK = os.path.abspath(os.path.dirname(__file__))
REPO = os.path.abspath(os.path.join(_PACK, "..", ".."))
sys.path.insert(0, os.path.join(REPO, "scripts", "licenses"))
import release_notices  # noqa: E402

RUNNER = "shear_wallet"
PROVER = "lib/shear-qr-binius-spend"
# What the wallet opens at run time, beside Flutter's own files. Without the first two a
# wallet opens and cannot send, lock, vote or claim.
NEEDED = (RUNNER, "lib/libshear_qr_wallet.so", PROVER, "lib/libshear_admit.so", "lib/libshear_v3.so", "lib/libapp.so", "lib/libflutter_linux_gtk.so")
# The files the user or the wallet starts.
RUNS = (RUNNER, PROVER)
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


def add_tree(z: zipfile.ZipFile, root: str) -> None:
    for dp, dns, fns in os.walk(root):
        dns.sort()
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            z.write(p, os.path.relpath(p, root).replace("\\", "/"))


def check_zip(path: str, notices_repo: str) -> None:
    with zipfile.ZipFile(path) as z:
        infos = {i.filename: i for i in z.infolist()}
    for name in NEEDED:
        if name not in infos:
            sys.exit(f"{path} lacks {name}")
    for name in RUNS:
        if not (infos[name].external_attr >> 16) & stat.S_IXUSR:
            sys.exit(f"{path}: {name} has no run bit")
    release_notices.assert_has_notices(list(infos), notices_repo)
    release_notices.assert_linux_zip_clean(path)


def pack(bundle: str, dist: str, pin: str, notices_repo: str = REPO, pkgbuild: str = ARCH_PKGBUILD) -> list[str]:
    check_bundle(bundle)
    if not os.path.isfile(pkgbuild):
        sys.exit(f"missing {pkgbuild}")
    os.makedirs(dist, exist_ok=True)
    linux = os.path.join(dist, f"shear-wallet-{pin}-linux.zip")
    arch = os.path.join(dist, f"shear-wallet-{pin}-archlinux.zip")
    for out in (linux, arch):
        if os.path.exists(out):
            os.remove(out)
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            if out == arch:
                z.write(pkgbuild, "PKGBUILD")
            add_tree(z, bundle)
            release_notices.write_notices(z, notices_repo)
        try:
            check_zip(out, notices_repo)
        except SystemExit:
            # A zip that does not check is not left for anyone to take.
            os.remove(out)
            raise
        print("wrote", out, "bytes", os.path.getsize(out))
    return [linux, arch]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--pin", required=True, help="the wallet pin in the file names (scripts/wallet_pin.sh: WALLET_PIN)")
    ap.add_argument("--bundle", default=os.path.join(REPO, "wallet", "build", "linux", "x64", "release", "bundle"))
    ap.add_argument("--dist", default=os.path.join(REPO, "dist"))
    args = ap.parse_args(argv)
    if not args.pin or any(c in args.pin for c in "/\\ "):
        sys.exit(f"refusing pin {args.pin!r}")
    pack(args.bundle, args.dist, args.pin)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
