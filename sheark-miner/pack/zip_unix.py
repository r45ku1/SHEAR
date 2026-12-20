#!/usr/bin/env python3
"""Pack a Unix ShearK-Miner zip built on this machine.

Each zip is one flavor: linux, archlinux, fedora, opensuse, or macos.
The binary must already be ./ShearK-Miner from `make` on that OS.
This script does not cross-compile. It copies libssl and libcrypto, and
every other non-system shared library those need, beside the binary and
points the loader at that directory, then adds example.bat and example.sh.
"""
from __future__ import annotations

import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.abspath(os.path.dirname(__file__))
MINER = os.path.abspath(os.path.join(HERE, ".."))
REPO = os.path.abspath(os.path.join(MINER, ".."))
BIN = os.path.join(MINER, "ShearK-Miner")
BAT = os.path.join(MINER, "example.bat")
SH = os.path.join(MINER, "example.sh")
DIST = os.path.join(REPO, "dist")

sys.path.insert(0, os.path.join(REPO, "scripts", "licenses"))
sys.path.insert(0, HERE)
import dep_table  # noqa: E402
import pack_check  # noqa: E402
import release_notices  # noqa: E402

FLAVORS = {
    "linux": "elf",
    "archlinux": "elf",
    "fedora": "elf",
    "opensuse": "elf",
    "macos": "macho",
}


def version() -> str:
    header = os.path.join(MINER, "src", "shear_hash.h")
    text = open(header, encoding="utf-8").read()
    match = re.search(r'#define\s+SHEAR_VERSION\s+"([^"]+)"', text)
    if not match:
        sys.exit("SHEAR_VERSION missing from shear_hash.h")
    return match.group(1)


def kind_of(path: str) -> str:
    head = open(path, "rb").read(4)
    if head[:4] == b"\x7fELF":
        return "elf"
    if len(head) >= 4 and int.from_bytes(head[:4], "big") in (
        0xFEEDFACE,
        0xFEEDFACF,
        0xCAFEBABE,
        0xCEFAEDFE,
        0xCFFAEDFE,
        0xBEBAFECA,
    ):
        return "macho"
    if head[:2] == b"MZ":
        return "pe"
    return "other"


def unix_info(arcname: str, mode: int) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(arcname)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 3
    info.external_attr = (mode & 0xFFFF) << 16
    return info


def run(cmd: list[str]) -> str:
    result = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if result.returncode != 0:
        sys.exit(f"{' '.join(cmd)} failed: {result.stderr or result.stdout}")
    return result.stdout


SOURCES: list[str] = []


def ldd_map(path: str) -> dict[str, str]:
    found: dict[str, str] = {}
    for line in run(["ldd", path]).splitlines():
        match = re.match(r"\s*(\S+)\s+=>\s+(\S+)", line)
        if not match:
            continue
        name, dest = match.group(1), match.group(2)
        if dest == "not":
            sys.exit(f"{name} is not installed on this machine")
        found[name] = dest if os.path.isabs(dest) else os.path.abspath(dest)
    return found


def resolve_dep(name: str, owner: str, mapping: dict[str, str]) -> str:
    path = mapping.get(name)
    if path and os.path.isfile(path):
        return path
    beside = os.path.join(os.path.dirname(owner), name)
    if os.path.isfile(beside):
        return beside
    sys.exit(f"MISSING {name} (needed by {os.path.basename(owner)})")


def plan_elf_bundle(binary: str) -> list[tuple[str, str]]:
    """(soname, absolute path) for every non-system shared library, direct and transitive."""
    if not shutil.which("ldd"):
        sys.exit("ldd is required to pack a linux-family zip")
    bundled: list[tuple[str, str]] = []
    seen: set[str] = set()
    queue = [os.path.abspath(binary)]
    seen_files: set[str] = set()
    while queue:
        current = queue.pop(0)
        real = os.path.realpath(current)
        if real in seen_files:
            continue
        seen_files.add(real)
        if not os.path.isfile(real):
            continue
        mapping = ldd_map(real)
        for name in release_notices.elf_needed(real):
            if name in seen:
                continue
            seen.add(name)
            if dep_table.gcc_kind("linux", name) == "static-only":
                sys.exit(
                    f"{os.path.basename(real)} needs {name}. "
                    "Link with -static-libgcc -static-libstdc++"
                )
            if dep_table.is_system("linux", name):
                continue
            path = resolve_dep(name, real, mapping)
            bundled.append((name, path))
            queue.append(path)
    return bundled


def bundle_elf(binary: str, stage: str) -> list[str]:
    if not shutil.which("patchelf") or not shutil.which("ldd"):
        sys.exit("patchelf and ldd are required to pack a linux-family zip")
    planned = plan_elf_bundle(binary)
    names = [name for name, _path in planned]
    if not any(name.startswith("libssl") for name in names):
        sys.exit("binary does not link libssl; refusing a cleartext pack")
    if not any(name.startswith("libcrypto") for name in names):
        sys.exit("binary does not link libcrypto; refusing a cleartext pack")
    SOURCES.extend(os.path.realpath(path) for _name, path in planned)
    staged = os.path.join(stage, "ShearK-Miner")
    shutil.copy2(binary, staged)
    os.chmod(staged, 0o755)
    copied = [staged]
    for name, path in planned:
        dest = os.path.join(stage, name)
        shutil.copy2(path, dest)
        os.chmod(dest, 0o644)
        run(["patchelf", "--set-rpath", "$ORIGIN", dest])
        copied.append(dest)
    run(["patchelf", "--set-rpath", "$ORIGIN", staged])
    return copied


def macho_deps(path: str) -> list[str]:
    deps = []
    for line in run(["otool", "-L", path]).splitlines()[1:]:
        match = re.match(r"\s+(\S+)\s+\(compatibility version", line)
        if match:
            deps.append(match.group(1))
    return deps


def plan_macho_bundle(binary: str) -> list[tuple[str, str]]:
    """(absolute src, basename) for every non-system dylib, direct and transitive."""
    if not shutil.which("otool"):
        sys.exit("otool is required to pack the macOS zip")
    bundled: list[tuple[str, str]] = []
    seen: set[str] = set()
    queue = [os.path.abspath(binary)]
    seen_files: set[str] = set()
    while queue:
        current = queue.pop(0)
        real = os.path.realpath(current)
        if real in seen_files or not os.path.isfile(real):
            continue
        seen_files.add(real)
        for dep in macho_deps(real):
            base = os.path.basename(dep)
            if base in seen:
                continue
            if dep_table.is_system("macos", dep):
                seen.add(base)
                continue
            if dep.startswith("@executable_path/") or dep.startswith("@loader_path/") or dep.startswith("@rpath/"):
                cand = os.path.join(os.path.dirname(real), base)
            else:
                cand = dep
            if not os.path.isfile(cand):
                sys.exit(f"MISSING {base} (needed by {os.path.basename(real)})")
            seen.add(base)
            bundled.append((os.path.abspath(cand), base))
            queue.append(cand)
    return bundled


def bundle_macho(binary: str, stage: str) -> list[str]:
    for tool in ("otool", "install_name_tool", "codesign"):
        if not shutil.which(tool):
            sys.exit(f"{tool} is required to pack the macOS zip")
    planned = plan_macho_bundle(binary)
    if not any(base.startswith("libssl") for _src, base in planned):
        sys.exit("macOS binary does not link libssl; refusing a cleartext pack")
    if not any(base.startswith("libcrypto") for _src, base in planned):
        sys.exit("macOS binary does not link libcrypto; refusing a cleartext pack")
    SOURCES.extend(os.path.realpath(src) for src, _base in planned)
    staged = os.path.join(stage, "ShearK-Miner")
    shutil.copy2(binary, staged)
    os.chmod(staged, 0o755)
    copied = [staged]
    staged_libs = []
    bundled_bases = {base for _src, base in planned}
    for src, base in planned:
        dest = os.path.join(stage, base)
        shutil.copy2(src, dest)
        os.chmod(dest, 0o755)
        staged_libs.append(dest)
        copied.append(dest)
    for dest in staged_libs:
        base = os.path.basename(dest)
        run(["install_name_tool", "-id", f"@executable_path/{base}", dest])
        for dep in macho_deps(dest):
            if dep.startswith("@executable_path/"):
                continue
            dep_base = os.path.basename(dep)
            if dep_base in bundled_bases:
                run(["install_name_tool", "-change", dep, f"@executable_path/{dep_base}", dest])
    for dep in macho_deps(staged):
        dep_base = os.path.basename(dep)
        if dep_base in bundled_bases and not dep.startswith("@executable_path/"):
            run(["install_name_tool", "-change", dep, f"@executable_path/{dep_base}", staged])
    for path in staged_libs:
        run(["codesign", "--force", "--sign", "-", path])
    run(["codesign", "--force", "--sign", "-", staged])
    return copied


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) != 1 or args[0] not in FLAVORS:
        sys.exit(f"usage: zip_unix.py {'|'.join(FLAVORS)}")
    flavor = args[0]
    expect = FLAVORS[flavor]
    if not os.path.isfile(BIN):
        sys.exit(f"missing {BIN}; build ShearK-Miner on this OS first")
    if not os.path.isfile(BAT) or not os.path.isfile(SH):
        sys.exit("missing example.bat or example.sh")
    got = kind_of(BIN)
    if got != expect:
        sys.exit(f"{flavor} pack expected {expect}, found {got}. Refusing a cross-compile.")
    os.makedirs(DIST, exist_ok=True)
    ver = version()
    out = os.path.join(DIST, f"ShearK-Miner-{ver}-{flavor}.zip")
    with tempfile.TemporaryDirectory(prefix=f"sheark-{flavor}-") as stage:
        bundled = bundle_elf(BIN, stage) if expect == "elf" else bundle_macho(BIN, stage)
        if os.path.exists(out):
            os.remove(out)
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zipped:
            for path in bundled:
                mode = stat.S_IMODE(os.stat(path).st_mode)
                zipped.writestr(unix_info(os.path.basename(path), mode), open(path, "rb").read())
            bat = open(BAT, "rb").read().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
            zipped.writestr("example.bat", bat)
            sh = open(SH, "rb").read().replace(b"\r\n", b"\n")
            zipped.writestr(unix_info("example.sh", 0o755), sh)
            note = (
                f"ShearK-Miner {ver} ({flavor})\n"
                "Keep ShearK-Miner next to the OpenSSL libraries and the other shared libraries in this zip.\n"
                "Sample launchers in this zip: example.bat and example.sh.\n"
                "Edit example.sh, chmod +x ShearK-Miner example.sh, then ./example.sh.\n"
                "From the repository root: SHEAR_NETWORK=shear-regtest-q1 SHEAR_STRATUM=3333 node pool/src/main.js\n"
                "Books: shear-testnet-q1, shear-mainnet-q1, and shear-regtest-q1. All three start; shear-mainnet-q1 is the default.\n"
                "Do not pass --tls-pin. There is no --tls-insecure.\n"
                "Use the zip built for this operating system.\n"
                "Licences: LICENSE, THIRD_PARTY_NOTICES.txt, LICENSES/, NOTICES-BUNDLED.txt, and openssl-licenses/ for the bundled OpenSSL.\n"
                "Exact OpenSSL version: RUNTIME-VERSIONS.txt.\n"
            )
            zipped.writestr("README.txt", note)
            zipped.write(os.path.join(HERE, "NOTICES-BUNDLED.txt"), "NOTICES-BUNDLED.txt")
            release_notices.write_notices(zipped, REPO)
            for src, arc in release_notices.runtime_license_members(SOURCES, "openssl-licenses", REPO):
                zipped.write(src, arc)
            zipped.writestr(release_notices.RUNTIME_VERSIONS, release_notices.runtime_versions_text(SOURCES))
        names = zipfile.ZipFile(out).namelist()
    release_notices.assert_has_notices(names, REPO)
    rows = pack_check.check_zip(out, "linux" if expect == "elf" else "macos", False)
    if pack_check.failed(rows):
        pack_check.emit(rows)
        sys.exit(1)
    release_notices.assert_ships_no_gcc_runtime(names)
    if expect == "elf":
        release_notices.assert_no_gcc_runtime([BIN])
    for need in ("ShearK-Miner", "example.bat", "example.sh"):
        if need not in names:
            sys.exit(f"{out} missing {need}: {names}")
    if not any(name.startswith("libssl") for name in names):
        sys.exit(f"{out} missing libssl")
    if not any(name.startswith("libcrypto") for name in names):
        sys.exit(f"{out} missing libcrypto")
    print("wrote", out, "members", " ".join(names))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
