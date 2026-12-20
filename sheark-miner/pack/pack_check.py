#!/usr/bin/env python3
"""Fail a ShearK-Miner zip that still has a MISSING dependency or a missing licence notice.

Usage: pack_check.py <zip> [--platform linux|windows|macos] [--libs-only]

Each direct dependency of each ELF or PE member is bundled, system-guaranteed,
MISSING, or REFUSE. RandomX is recorded as bundled because it is linked
statically. The process exits 1 when any row is MISSING or REFUSE.
"""
from __future__ import annotations

import argparse
import os
import sys
import tempfile
import zipfile

HERE = os.path.abspath(os.path.dirname(__file__))
MINER = os.path.abspath(os.path.join(HERE, ".."))
REPO = os.path.abspath(os.path.join(MINER, ".."))
sys.path.insert(0, os.path.join(REPO, "scripts", "licenses"))
sys.path.insert(0, HERE)

import dep_table  # noqa: E402
import release_notices  # noqa: E402

REQUIRED_NOTICES = (
    "LICENSE",
    "THIRD_PARTY_NOTICES.txt",
    "RUNTIME-VERSIONS.txt",
    "NOTICES-BUNDLED.txt",
)

ROOTS = ("ShearK-Miner", "ShearK-Miner.exe")
STATUS_ORDER = {"MISSING": 0, "REFUSE": 1, "bundled": 2, "system-guaranteed": 3}


def scratch_dir() -> str:
    env = os.environ.get("TMPDIR") or ""
    if not env or env == "/tmp" or env.startswith("/tmp/"):
        env = os.path.join(REPO, "scratch", "sheark-pack")
    os.makedirs(env, exist_ok=True)
    return env


def platform_of(path: str, forced: str | None) -> str:
    if forced:
        return forced
    name = os.path.basename(path).lower()
    if "windows" in name:
        return "windows"
    if "macos" in name or "darwin" in name:
        return "macos"
    return "linux"


def rows_for(platform: str, needed_by: dict[str, list[str]], members: set[str], libs_only: bool) -> list[tuple[str, str, str]]:
    roots = [name for name in ROOTS if dep_table.member_has(members, name, platform)]
    if not roots:
        roots = sorted({dep_table.base_name(m) for m in members})
    dynamic: list[tuple[str, str, str]] = []
    for dep, owner in dep_table.walk(needed_by, [dep_table.base_name(r) for r in roots]):
        present = dep_table.member_has(members, dep, platform)
        status, detail = dep_table.classify_dep(platform, dep, present)
        dynamic.append((status, dep_table.base_name(dep), f"{detail}; needed by {dep_table.base_name(owner)}"))
    rows = dynamic + [(status, name, detail) for name, status, detail in dep_table.static_rows(platform, dynamic)]
    if platform == "macos":
        for stem in ("libssl", "libcrypto"):
            if not any(dep_table.base_name(m).startswith(stem) for m in members):
                rows.append(("MISSING", stem, "macOS zip has no bundled OpenSSL library"))
    if not libs_only:
        have = {n.replace("\\", "/") for n in members}
        for notice in REQUIRED_NOTICES:
            if notice not in have:
                rows.append(("MISSING", notice, "licence notice"))
        if not any(n.startswith("LICENSES/") for n in have):
            rows.append(("MISSING", "LICENSES/", "licence notice"))
        if platform in ("linux", "macos") and not any(n.startswith("openssl-licenses/") for n in have):
            if any(dep_table.base_name(m).startswith("libssl") or dep_table.base_name(m).startswith("libcrypto") for m in members):
                rows.append(("MISSING", "openssl-licenses/", "OpenSSL licence for the bundled libraries"))
    return rows


def needed_from_tree(root: str) -> dict[str, list[str]]:
    needed: dict[str, list[str]] = {}
    for dirpath, _dirs, files in os.walk(root):
        for name in files:
            path = os.path.join(dirpath, name)
            base = dep_table.base_name(name)
            if release_notices.is_elf(path):
                needed[base] = release_notices.elf_needed(path)
            elif open(path, "rb").read(2) == b"MZ":
                needed[base] = release_notices.pe_imports(path)
    return needed


def check_zip(path: str, platform: str, libs_only: bool) -> list[tuple[str, str, str]]:
    with zipfile.ZipFile(path) as zipped:
        members = set(zipped.namelist())
        with tempfile.TemporaryDirectory(prefix="sheark-check-", dir=scratch_dir()) as tmp:
            for info in zipped.infolist():
                if info.is_dir():
                    continue
                data = zipped.read(info)
                if data[:4] != b"\x7fELF" and data[:2] != b"MZ":
                    continue
                dest = os.path.join(tmp, str(len(os.listdir(tmp))))
                with open(dest, "wb") as fh:
                    fh.write(data)
                os.rename(dest, os.path.join(tmp, dep_table.base_name(info.filename)))
            needed = needed_from_tree(tmp)
    return rows_for(platform, needed, members, libs_only)


def check_dir(path: str, platform: str, libs_only: bool) -> list[tuple[str, str, str]]:
    members = set()
    for dirpath, _dirs, files in os.walk(path):
        for name in files:
            rel = os.path.relpath(os.path.join(dirpath, name), path).replace(os.sep, "/")
            members.add(rel)
    return rows_for(platform, needed_from_tree(path), members, libs_only)


def failed(rows: list[tuple[str, str, str]]) -> bool:
    return any(status in ("MISSING", "REFUSE") for status, _name, _detail in rows)


def emit(rows: list[tuple[str, str, str]]) -> None:
    ordered = sorted(rows, key=lambda row: (STATUS_ORDER.get(row[0], 9), row[1]))
    for status, name, detail in ordered:
        print(f"{status}\t{name}\t{detail}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check a ShearK-Miner pack for MISSING dependencies")
    parser.add_argument("path")
    parser.add_argument("--platform", choices=("linux", "windows", "macos"))
    parser.add_argument("--libs-only", action="store_true")
    args = parser.parse_args(argv)
    if not os.path.exists(args.path):
        print(f"MISSING\t{args.path}\tpack path does not exist", file=sys.stderr)
        return 1
    platform = platform_of(args.path, args.platform)
    if os.path.isdir(args.path):
        rows = check_dir(args.path, platform, args.libs_only)
    else:
        rows = check_zip(args.path, platform, args.libs_only)
    emit(rows)
    if failed(rows):
        return 1
    print(f"pack-check ok {platform} {os.path.basename(args.path)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
