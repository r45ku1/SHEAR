#!/usr/bin/env python3
"""Red on a ShearK zip that omits a transitive library, green once it is bundled.

Does not build ShearK-Miner. The fixtures are tiny ELFs and one real gcc
closure the old copier would have dropped.
"""
from __future__ import annotations

import os
import subprocess
import sys
import zipfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
PACK = os.path.join(ROOT, "sheark-miner", "pack")
SCRATCH = os.environ.get("TMPDIR") or os.path.join(ROOT, "scratch", "r55-pack-deps")
if SCRATCH == "/tmp" or SCRATCH.startswith("/tmp/"):
    sys.exit(f"refusing TMPDIR {SCRATCH}")
os.makedirs(SCRATCH, exist_ok=True)
sys.path.insert(0, PACK)
sys.path.insert(0, os.path.join(ROOT, "scripts", "licenses"))

import dep_table  # noqa: E402
import pack_check  # noqa: E402
import zip_unix  # noqa: E402


def write_zip(path: str, files: dict[str, bytes]) -> None:
    with zipfile.ZipFile(path, "w") as zipped:
        for name, data in files.items():
            zipped.writestr(name, data)


def run_check(path: str, platform: str, libs_only: bool = False) -> subprocess.CompletedProcess[str]:
    cmd = [sys.executable, os.path.join(PACK, "pack_check.py"), path, "--platform", platform]
    if libs_only:
        cmd.append("--libs-only")
    return subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT)


def linux_fixture(include_libz: bool) -> str:
    miner = dep_table.elf_with_needed([b"libssl.so.3", b"libcrypto.so.3", b"libc.so.6"])
    ssl = dep_table.elf_with_needed([b"libcrypto.so.3", b"libc.so.6"])
    crypto = dep_table.elf_with_needed([b"libz.so.1", b"libc.so.6"])
    libz = dep_table.elf_with_needed([b"libc.so.6"])
    files = {
        "ShearK-Miner": miner,
        "libssl.so.3": ssl,
        "libcrypto.so.3": crypto,
    }
    if include_libz:
        files["libz.so.1"] = libz
    dest = os.path.join(SCRATCH, "with-libz.zip" if include_libz else "old-copier.zip")
    write_zip(dest, files)
    return dest


def notices(files: dict[str, bytes]) -> None:
    files["LICENSE"] = b"license\n"
    files["THIRD_PARTY_NOTICES.txt"] = b"notices\n"
    files["RUNTIME-VERSIONS.txt"] = b"OpenSSL: 3.0.0\n"
    files["NOTICES-BUNDLED.txt"] = b"bundled\n"
    files["LICENSES/BSD-3-Clause.txt"] = b"bsd\n"
    files["openssl-licenses/libssl.so.3/copyright"] = b"openssl\n"


def main() -> int:
    for name in ("pack_android.sh", "pack_android.py"):
        if os.path.exists(os.path.join(PACK, name)):
            sys.exit(f"android pack still ships: {name}")
    old = linux_fixture(False)
    red = run_check(old, "linux", libs_only=True)
    if red.returncode == 0 or "MISSING\tlibz.so.1" not in red.stdout:
        sys.exit(f"old copier shape was not red:\n{red.stdout}{red.stderr}")
    print("red old-copier", red.stdout.strip().splitlines()[0])

    green = run_check(linux_fixture(True), "linux", libs_only=True)
    if green.returncode != 0 or "bundled\tlibz.so.1" not in green.stdout:
        sys.exit(f"closure shape was not green:\n{green.stdout}{green.stderr}")
    if "MISSING" in green.stdout:
        sys.exit(green.stdout)
    print("green closure libz bundled")

    bare = {
        "ShearK-Miner": dep_table.elf_with_needed([b"libssl.so.3", b"libc.so.6"]),
        "libssl.so.3": dep_table.elf_with_needed([b"libc.so.6"]),
    }
    notices(bare)
    bare_zip = os.path.join(SCRATCH, "no-license.zip")
    dropped = dict(bare)
    dropped.pop("LICENSE")
    write_zip(bare_zip, dropped)
    missing_notice = run_check(bare_zip, "linux", libs_only=False)
    if missing_notice.returncode == 0 or "MISSING\tLICENSE" not in missing_notice.stdout:
        sys.exit(f"missing licence was not red:\n{missing_notice.stdout}")
    print("red missing LICENSE")

    gcc = os.path.join(SCRATCH, "gcc-closure")
    os.makedirs(gcc, exist_ok=True)
    sources = {
        "extra.c": "int extra_sym(void) { return 1; }\n",
        "ssl.c": "int extra_sym(void); int ssl_sym(void) { return extra_sym(); }\n",
        "crypto.c": "int extra_sym(void); int crypto_sym(void) { return extra_sym(); }\n",
        "main.c": "int ssl_sym(void); int crypto_sym(void); int main(void) { return ssl_sym() + crypto_sym(); }\n",
    }
    for name, body in sources.items():
        with open(os.path.join(gcc, name), "w", encoding="utf-8") as fh:
            fh.write(body)
    def gcc_cmd(cmd: list[str]) -> None:
        result = subprocess.run(cmd, cwd=gcc, capture_output=True, text=True)
        if result.returncode != 0:
            sys.exit(result.stderr)

    gcc_cmd(["gcc", "-shared", "-fPIC", "-Wl,-soname,libextra.so.1", "-o", "libextra.so.1", "extra.c"])
    os.symlink("libextra.so.1", os.path.join(gcc, "libextra.so"))
    gcc_cmd(["gcc", "-shared", "-fPIC", "-Wl,-soname,libssl.so.3", "-o", "libssl.so.3", "ssl.c", "-L.", "-lextra", "-Wl,-rpath,$ORIGIN"])
    gcc_cmd(["gcc", "-shared", "-fPIC", "-Wl,-soname,libcrypto.so.3", "-o", "libcrypto.so.3", "crypto.c", "-L.", "-lextra", "-Wl,-rpath,$ORIGIN"])
    os.symlink("libssl.so.3", os.path.join(gcc, "libssl.so"))
    os.symlink("libcrypto.so.3", os.path.join(gcc, "libcrypto.so"))
    gcc_cmd(["gcc", "-o", "miner", "main.c", "-L.", "-lssl", "-lcrypto", "-Wl,-rpath,$ORIGIN"])
    planned = [name for name, _path in zip_unix.plan_elf_bundle(os.path.join(gcc, "miner"))]
    if "libextra.so.1" not in planned or "libssl.so.3" not in planned or "libcrypto.so.3" not in planned:
        sys.exit(f"plan_elf_bundle dropped the closure: {planned}")
    if any(name.startswith("libc.so") for name in planned):
        sys.exit(f"plan bundled libc: {planned}")
    print("plan bundles", " ".join(planned))

    exe = dep_table.pe_with_imports(["KERNEL32.dll", "libssl-3-x64.dll", "zlib1.dll"])
    dll = dep_table.pe_with_imports(["KERNEL32.dll"])
    win = os.path.join(SCRATCH, "win-missing.zip")
    write_zip(win, {"ShearK-Miner.exe": exe, "libssl-3-x64.dll": dll})
    win_red = run_check(win, "windows", libs_only=True)
    if win_red.returncode == 0 or "MISSING\tzlib1.dll" not in win_red.stdout:
        sys.exit(f"windows closure was not red:\n{win_red.stdout}")
    if "system-guaranteed\tKERNEL32.dll" not in win_red.stdout:
        sys.exit(win_red.stdout)
    win_ok = os.path.join(SCRATCH, "win-ok.zip")
    write_zip(win_ok, {"ShearK-Miner.exe": exe, "libssl-3-x64.dll": dll, "zlib1.dll": dll})
    win_green = run_check(win_ok, "windows", libs_only=True)
    if win_green.returncode != 0 or "bundled\tzlib1.dll" not in win_green.stdout:
        sys.exit(f"windows closure was not green:\n{win_green.stdout}")
    print("windows zlib red then bundled")

    gcc_shipped = os.path.join(SCRATCH, "gcc-shipped.zip")
    write_zip(gcc_shipped, {
        "ShearK-Miner": dep_table.elf_with_needed([b"libc.so.6", b"libstdc++.so.6"]),
        "libstdc++.so.6": dep_table.elf_with_needed([b"libc.so.6"]),
    })
    refused = run_check(gcc_shipped, "linux", libs_only=True)
    if refused.returncode == 0 or "REFUSE\tlibstdc++.so.6" not in refused.stdout:
        sys.exit(f"shipped GCC runtime was not refused:\n{refused.stdout}")
    print("refuse shipped libstdc++")

    table = open(os.path.join(PACK, "DEPENDENCIES.md"), encoding="utf-8").read()
    statuses = []
    for line in table.splitlines():
        if not line.startswith("| ") or line.startswith("| ---") or line.startswith("| Platform"):
            continue
        cells = [cell.strip() for cell in line.strip("|").split("|")]
        if len(cells) < 3:
            sys.exit(f"short row {line}")
        statuses.append((cells[0], cells[2]))
    platforms = {platform for platform, _status in statuses}
    for need in ("linux", "windows", "macos"):
        if need not in platforms:
            sys.exit(f"dependency table has no {need} row")
    bad = [row for row in statuses if row[1] not in ("bundled", "system-guaranteed")]
    if bad:
        sys.exit(f"dependency table status is not final: {bad}")
    print(f"dependency table rows {len(statuses)}")

    android_pack_retired()
    windows_allowlist()
    android_guard()
    print("pack_deps ok")
    return 0


def android_pack_retired() -> None:
    """The Android miner pack is retired. These files must not tell anyone to build it."""
    rels = (
        "docs/R55-MINER-PACK.md",
        "sheark-miner/pack/pack_check.py",
        "sheark-miner/pack/dep_table.py",
        "sheark-miner/pack/NOTICES-BUNDLED.txt",
    )
    r55 = open(os.path.join(ROOT, rels[0]), encoding="utf-8").read()
    if "pack_deps.js" in r55:
        sys.exit("R55 cites pack_deps.js")
    if "pack_deps.py" not in r55:
        sys.exit("R55 does not cite pack_deps.py")
    for rel in rels:
        body = open(os.path.join(ROOT, rel), encoding="utf-8").read()
        if "android" in body.lower():
            sys.exit(f"android miner pack mention still in {rel}")


def windows_allowlist() -> None:
    sys.path.insert(0, os.path.join(ROOT, "scripts", "licenses"))
    import release_notices

    zpath = os.path.join(SCRATCH, "zlib-allow.zip")
    with zipfile.ZipFile(zpath, "w") as zipped:
        for name in ("ShearK-Miner.exe", "libssl-3-x64.dll", "libcrypto-3-x64.dll", "zlib1.dll", "libzstd.dll"):
            zipped.writestr(name, b"MZ")
    dlls = [name for name in zipfile.ZipFile(zpath).namelist() if name.lower().endswith(".dll")]
    try:
        release_notices.assert_windows_dlls_covered(dlls)
    except SystemExit as exc:
        sys.exit(f"RED windows allowlist: {exc}")
    try:
        release_notices.assert_windows_dlls_covered(dlls + ["libmystery-1.dll"])
    except SystemExit as exc:
        if "libmystery-1.dll" not in str(exc):
            sys.exit(f"unknown DLL refusal did not name it: {exc}")
    else:
        sys.exit("unknown non-system DLL was allowed")
    print("windows allowlist accepts zlib1.dll and libzstd.dll; libmystery-1.dll refused")


def android_guard() -> None:
    path = os.path.join(ROOT, "sheark-miner", "src", "shear_hash.c")
    text = open(path, encoding="utf-8").read()
    start = text.find("static void rx_lock_init")
    end = text.find("static void cpu_relax", start)
    fn = text[start:end]
    if "#if defined(__linux__) && defined(__GLIBC__)" not in fn:
        sys.exit("RED android guard: rx_lock_init is not limited to glibc\n" + fn)
    glibc_arm, rest = fn.split("#else", 1)
    if "pthread_rwlockattr_setkind_np" not in glibc_arm:
        sys.exit("RED android guard: setkind_np is outside the glibc arm")
    if "pthread_rwlock_init(&g_rx, NULL)" not in rest:
        sys.exit("RED android guard: the non-glibc arm dropped the plain rwlock")
    header = open(os.path.join(ROOT, "sheark-miner", "src", "dataset_mode.h"), encoding="utf-8").read()
    digest = "e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4"
    if digest not in text and digest not in header:
        sys.exit("selftest digest constant moved")
    print("android rwlock guard is __linux__ && __GLIBC__")


if __name__ == "__main__":
    raise SystemExit(main())
