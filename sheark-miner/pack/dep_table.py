"""Classify one ShearK-Miner dependency as bundled, system-guaranteed, or MISSING.

RandomX and the GCC runtime are bundled by the static link. Shared libraries
the loader still names are bundled by the zip when they are not part of the
host C library or the Windows system directory. A name this module does not
treat as system-guaranteed is MISSING until the zip contains it.
"""
from __future__ import annotations

import os
import re

# glibc and the dynamic loader. libz is not here: several distro OpenSSL
# builds need libz.so.1, and a pack that omits it does not start without an
# extra install.
LINUX_SYSTEM = frozenset({
    "libc.so.6",
    "libm.so.6",
    "libpthread.so.0",
    "libdl.so.2",
    "librt.so.1",
    "libresolv.so.2",
    "libutil.so.1",
    "ld-linux-x86-64.so.2",
    "ld-linux-aarch64.so.1",
    "ld-linux.so.2",
    "linux-vdso.so.1",
})

# Windows loader libraries. The MinGW GCC runtime is not in this set; it is
# linked statically and a pack that still imports those DLLs is refused.
WINDOWS_SYSTEM = frozenset({
    "kernel32.dll",
    "kernelbase.dll",
    "ntdll.dll",
    "user32.dll",
    "gdi32.dll",
    "advapi32.dll",
    "sechost.dll",
    "rpcrt4.dll",
    "ws2_32.dll",
    "wsock32.dll",
    "crypt32.dll",
    "bcrypt.dll",
    "bcryptprimitives.dll",
    "msvcrt.dll",
    "ucrtbase.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    "shell32.dll",
    "ole32.dll",
    "oleaut32.dll",
    "combase.dll",
    "shlwapi.dll",
    "iphlpapi.dll",
    "dnsapi.dll",
    "mswsock.dll",
    "nsi.dll",
    "setupapi.dll",
    "cfgmgr32.dll",
    "wintrust.dll",
    "cryptbase.dll",
    "imm32.dll",
    "normaliz.dll",
    "psapi.dll",
    "version.dll",
    "userenv.dll",
    "wldap32.dll",
    "secur32.dll",
    "sspicli.dll",
    "cryptsp.dll",
    "rsaenh.dll",
    "ncrypt.dll",
    "ntasn1.dll",
    "imagehlp.dll",
    "dbghelp.dll",
    "powrprof.dll",
    "umpdc.dll",
})

MINGW_RUNTIME = frozenset({
    "libgcc_s_seh-1.dll",
    "libstdc++-6.dll",
    "libwinpthread-1.dll",
})


def base_name(name: str) -> str:
    return name.replace("\\", "/").rsplit("/", 1)[-1]


def gcc_kind(platform: str, name: str) -> str | None:
    """'static-only' for the GCC runtime Shear links into the binary, or None."""
    base = base_name(name)
    low = base.lower()
    if platform == "windows" and low in MINGW_RUNTIME:
        return "static-only"
    if base.startswith("libstdc++.so") or base.startswith("libgcc_s.so"):
        return "static-only"
    return None


def is_system(platform: str, name: str) -> bool:
    if gcc_kind(platform, name) == "system":
        return True
    if gcc_kind(platform, name) == "static-only":
        return False
    base = base_name(name)
    if platform == "windows":
        low = base.lower()
        return low.startswith("api-ms-win-") or low in WINDOWS_SYSTEM
    if platform == "macos":
        if base.startswith("libssl") or base.startswith("libcrypto"):
            return False
        if name.startswith("/usr/lib/") or name.startswith("/System/"):
            return True
        return base.startswith("libSystem")
    return base in LINUX_SYSTEM


def classify_dep(platform: str, name: str, present: bool) -> tuple[str, str]:
    """Return (status, detail). status is bundled, system-guaranteed, MISSING, or REFUSE."""
    kind = gcc_kind(platform, name)
    if kind == "static-only":
        if present:
            return ("REFUSE", "link this runtime statically and do not ship the shared library")
        return ("MISSING", "static link failed; the shared GCC runtime is not in the pack")
    if is_system(platform, name):
        return ("system-guaranteed", "the host provides this")
    if present:
        return ("bundled", "copied into the pack")
    return ("MISSING", "the pack does not contain this")


def member_has(members: set[str], name: str, platform: str) -> bool:
    want = base_name(name)
    if platform == "windows":
        want = want.lower()
        have = {base_name(m).lower() for m in members}
        return want in have
    have = {base_name(m) for m in members}
    return want in have


def walk(needed_by: dict[str, list[str]], roots: list[str]) -> list[tuple[str, str]]:
    """(dep, owner) in discovery order. needed_by maps a file basename to its direct deps."""
    seen: set[str] = set()
    out: list[tuple[str, str]] = []
    queue = list(roots)
    queued = set(roots)
    while queue:
        owner = queue.pop(0)
        for dep in needed_by.get(owner, []):
            key = base_name(dep)
            if key in seen:
                continue
            seen.add(key)
            out.append((dep, owner))
            if key not in queued:
                queue.append(key)
                queued.add(key)
    return out


def static_rows(platform: str, dynamic_statuses: list[tuple[str, str, str]]) -> list[tuple[str, str, str]]:
    """Components that are inside the binary rather than named as a shared library."""
    gcc_broken = any(
        status in ("MISSING", "REFUSE") and ("GCC runtime" in detail or "link this runtime statically" in detail)
        for status, _name, detail in dynamic_statuses
    )
    rows = [("RandomX", "bundled", "static librandomx.a inside the miner")]
    if platform == "macos":
        rows.append(("libc++", "system-guaranteed", "macOS"))
        return rows
    if not gcc_broken:
        if platform == "windows":
            rows.append(("libstdc++ and libgcc and winpthread", "bundled", "static link"))
        else:
            rows.append(("libstdc++ and libgcc", "bundled", "static link"))
    return rows


def elf_with_needed(sonames: list[bytes]) -> bytes:
    """ELF64 whose DT_NEEDED entries are exactly sonames. Test fixture, not a loader image."""
    import struct

    blobs = b"".join(name + b"\0" for name in sonames)
    dyn_off = 64 + 56 * 2
    dyn_size = (len(sonames) + 2) * 16
    str_off = dyn_off + dyn_size
    filesz = str_off + len(blobs)
    vbase = 0x400000
    ehdr = struct.pack(
        "<16sHHIQQQIHHHHHH",
        b"\x7fELF\x02\x01\x01" + b"\0" * 9,
        3, 0x3E, 1,
        0, 64, 0, 0,
        64, 56, 2, 0, 0, 0,
    )
    load = struct.pack("<IIQQQQQQ", 1, 5, 0, vbase, vbase, filesz, filesz, 0x1000)
    dynamic = struct.pack(
        "<IIQQQQQQ", 2, 6, dyn_off, vbase + dyn_off, vbase + dyn_off, dyn_size, dyn_size, 8,
    )
    dyn = b""
    off = 0
    for name in sonames:
        dyn += struct.pack("<qQ", 1, off)
        off += len(name) + 1
    dyn += struct.pack("<qQ", 5, vbase + str_off)
    dyn += struct.pack("<qQ", 0, 0)
    return ehdr + load + dynamic + dyn + blobs


def pe_with_imports(dlls: list[str]) -> bytes:
    """PE32+ image whose import directory names dlls. Test fixture."""
    import struct

    sect_rva, sect_raw = 0x1000, 0x200
    desc = 20 * (len(dlls) + 1)
    names, blob = [], b""
    for dll in dlls:
        names.append(sect_rva + desc + len(blob))
        blob += dll.encode() + b"\0"
    body = b"".join(struct.pack("<IIIII", 0, 0, 0, n, 0) for n in names) + b"\0" * 20 + blob
    opt = bytearray(240)
    struct.pack_into("<H", opt, 0, 0x20B)
    struct.pack_into("<II", opt, 112 + 8, sect_rva, desc)
    section = b".idata\0\0" + struct.pack("<IIII", len(body), sect_rva, len(body), sect_raw) + b"\0" * 16
    pe = 0x40
    head = bytearray(sect_raw)
    head[:2] = b"MZ"
    struct.pack_into("<I", head, 0x3C, pe)
    head[pe:pe + 4] = b"PE\0\0"
    struct.pack_into("<HHIIIHH", head, pe + 4, 0x8664, 1, 0, 0, 0, len(opt), 0x2022)
    head[pe + 24:pe + 24 + len(opt)] = opt
    head[pe + 24 + len(opt):pe + 24 + len(opt) + 40] = section
    return bytes(head) + body


def miner_version(miner_dir: str) -> str:
    header = os.path.join(miner_dir, "src", "shear_hash.h")
    text = open(header, encoding="utf-8").read()
    match = re.search(r'#define\s+SHEAR_VERSION\s+"([^"]+)"', text)
    if not match:
        raise SystemExit("SHEAR_VERSION missing from shear_hash.h")
    return match.group(1)
