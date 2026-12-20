#!/usr/bin/env python3
"""Fail when a Windows wallet build does not carry libsodium.dll beside
shear_wallet.exe.

The wallet opens libsodium.dll only by full path beside the executable
(ShearSodium.libNamesFor). Without it every ristretto operation runs in pure
Dart, and each scan isolate first rebuilds the base-point table (about 7 s),
so a wallet falls behind its tip after each block.

Takes the Windows zip or the Flutter runner folder it is made from
(build/windows/x64/runner/Release). The DLL's own pin (source sha256,
minisign, the built DLL's sha256 with the pinned gcc) is checked where it is
built, by crypto/native/build-windows-libsodium.sh.

Usage: check_libsodium_bundled.py <zip-or-folder>
"""
from __future__ import annotations

import sys
import zipfile
from pathlib import Path

EXE = "shear_wallet.exe"
DLL = "libsodium.dll"


def _names(path: Path) -> list[str]:
    if path.is_dir():
        return [p.relative_to(path).as_posix() for p in path.rglob("*") if p.is_file()]
    with zipfile.ZipFile(path) as z:
        return z.namelist()


def missing(path: Path) -> list[str]:
    names = _names(path)
    exes = [n for n in names if n == EXE or n.endswith("/" + EXE)]
    if not exes:
        return [f"{EXE} (not a Windows wallet build)"]
    out = []
    for exe in exes:
        folder = exe[: -len(EXE)]
        if folder + DLL not in names:
            out.append(f"{folder}{DLL} beside {exe}")
    return out


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: check_libsodium_bundled.py <zip-or-folder>")
    path = Path(sys.argv[1])
    if not path.exists():
        raise SystemExit(f"missing {path}")
    gone = missing(path)
    if gone:
        for item in gone:
            print("REFUSE missing", item)
        raise SystemExit(1)
    print("LIBSODIUM_BUNDLED_OK", path.name)


if __name__ == "__main__":
    main()
