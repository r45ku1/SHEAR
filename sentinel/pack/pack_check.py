#!/usr/bin/env python3
"""Shear Sentinel: the clean-machine check of a pack.

  pack_check.py <pack> --work <folder> [--contents-only] [--keep]

<pack> is shear-sentinel-<version>-linux-x64.tar.gz, or with --contents-only also
shear-sentinel-<version>-win-x64.zip. It is unpacked into a new empty folder under --work.

Contents (every pack): one top folder named after the version in its sentinel/package.json;
only regular files; exactly the pack's allowed set (the runtime and its PIN, the two launchers,
the two example launchers (the node's and the miner's), the two native modules, the verifier,
the seeds, the notices, and the .js files the two programs
import, walked from sentinel/bin/shear-sentinel.js and sheark-miner/quill/main.js inside the
pack, as collect.mjs walks them);
nothing from the never list (a data folder, a chain file, tip.json, node_modules, the developer
kit, crypto/qr_dev/, tests).

Run (Linux, without --contents-only): every ELF file and .node needs only glibc and the C++
runtime (readelf -d, or objdump -p); runtime/PIN is what runtime/node -v prints; then, with
`env -i PATH=/usr/bin:/bin HOME=<empty folder>`: --version, --help (the program's own first
line: mainnet, the default network, has no corner label; the testnet label comes first only
with --network testnet), then a start with no network named, which is a mainnet start on the
pinned genesis, a testnet start and a regtest start (no seeds, loopback ports): each says
"node up:" with its network's name within 120 s, stops on SIGTERM with exit 0 and leaves no
process.

One PASS or FAIL line per check; exit 1 on any FAIL. The folder is removed unless --keep.
"""
from __future__ import annotations

import argparse
import json
import os
import posixpath
import queue
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import zipfile

ENTRY = "sentinel/bin/shear-sentinel.js"
MINER_ENTRY = "sheark-miner/quill/main.js"
ENTRIES = (ENTRY, MINER_ENTRY)
MINER_PACKAGE = "sheark-miner/quill/package.json"
TESTNET_LABEL = "Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks)"
# The first line of --help when no network is named: mainnet, the default, has no corner label.
SENTINEL_HELP_FIRST = "Shear Sentinel: a full node of Shear's Quantum-Immune Ledger Locks."
MINER_HELP_FIRST = "ShearK-Miner: mining Shear's Quantum-Immune Ledger Locks on your own node, or on a pool."
COMMON = (
    "runtime/PIN",
    "sentinel/package.json",
    MINER_PACKAGE,
    "crypto/native/shearhash.node",
    "crypto/native/qr/hqc/shearhqc.node",
    "config/public_hosts.json",
    "LICENSE",
    "THIRD_PARTY_NOTICES.txt",
    "DEPENDENCIES.md",
    "README.txt",
)
FIXED = {
    "linux": frozenset(COMMON + (
        "runtime/node",
        "sentinel/bin/shear-qr-binius-spend",
        "shear-sentinel",
        "shear-k",
        "shear-sentinel.service",
        "sysusers.d/shear-sentinel.conf",
        "example.sh",
        "example-miner.sh",
    )),
    "windows": frozenset(COMMON + (
        "runtime/node.exe",
        "sentinel/bin/shear-qr-binius-spend.exe",
        "shear-sentinel.cmd",
        "shear-k.cmd",
        "example.bat",
        "example-miner.bat",
    )),
}
CHAIN_FILES = {"tip.json", "chain.bin", "chain.jsonl", "latest.bin"}
DATA_DIRS = {"datadir", "chain", "shear-testnet-q1", "shear-mainnet-q1", "shear-regtest-q1"}
NEEDED_OK = re.compile(r"^(?:(?:libc|libm|libpthread|libdl|librt|libgcc_s|libstdc\+\+)\.so(?:\.\d+)*|ld-linux-x86-64\.so\.2)$")
UP_WAIT_S = 120
STOP_WAIT_S = 60


class Report:
    def __init__(self) -> None:
        self.failed = False

    def check(self, name: str, ok: bool, detail: str = "") -> bool:
        if ok:
            print(f"PASS {name}" + (f": {detail}" if detail else ""))
        else:
            self.failed = True
            print(f"FAIL {name}: {detail}")
        sys.stdout.flush()
        return ok


# --- the never list ---------------------------------------------------------

def never_reason(rel: str) -> str | None:
    """Why rel may never be in a pack, or None."""
    parts = rel.split("/")
    base = parts[-1]
    dirs = parts[:-1]
    if "node_modules" in parts:
        return "an npm module folder"
    if ".git" in parts:
        return "a git folder"
    if base in CHAIN_FILES:
        return "a chain file"
    if base == "solo-shares.jsonl":
        return "a miner's share secrets"
    if any(d in DATA_DIRS for d in dirs):
        return "a data folder"
    if base == "dev_kit.js" or rel.startswith("crypto/qr_dev/"):
        return "the developer kit"
    if "tests" in dirs or "test" in dirs or re.match(r"^test_.*\.(?:m?js|py)$", base) or re.search(r"\.test\.m?js$", base):
        return "a test file"
    return None


# --- the import walk (the same rules as collect.mjs) -------------------------

COMMENT = re.compile(r"^\s*(//|/\*|\*)")


def specifiers_of(text: str) -> dict:
    lines = re.split(r"\r?\n", text)
    imports: list[str] = []
    addons: list[str] = []
    data: list[str] = []
    computed = 0
    i = 0
    while i < len(lines):
        line = lines[i]
        if COMMENT.match(line):
            i += 1
            continue
        bare = re.match(r"""^import\s*(['"])([^'"]+)\1""", line)
        if bare:
            imports.append(bare.group(2))
            i += 1
            continue
        if not (re.match(r"^import[\s{*]", line) or re.match(r"^export\s*[{*]", line)):
            i += 1
            continue
        stmt, j = line, i
        while True:
            m = re.search(r"""\bfrom\s*(['"])([^'"]+)\1""", stmt)
            if m:
                imports.append(m.group(2))
                break
            if line.startswith("export") and re.search(r"[;}]\s*$", lines[j]):
                break
            j += 1
            if j >= len(lines) or j - i > 60:
                break
            stmt += "\n" + lines[j]
        i = j + 1
    for line in lines:
        if COMMENT.match(line):
            continue
        for m in re.finditer(r"\bimport\s*\(\s*([^)]*)\)", line):
            lit = re.match(r"""^(['"])([^'"]+)\1\s*$""", m.group(1).strip())
            if lit:
                imports.append(lit.group(2))
            else:
                computed += 1
        for pat in (r"""createRequire\(\s*import\.meta\.url\s*\)\(\s*(['"])([^'"]+)\1\s*\)""",
                    r"""new URL\(\s*(['"])([^'"]+)\1\s*,\s*import\.meta\.url\s*\)"""):
            for m in re.finditer(pat, line):
                (addons if m.group(2).endswith(".node") else data).append(m.group(2))
    return {"imports": imports, "addons": addons, "data": data, "computed": computed}


def walk(root: str) -> tuple[set[str], set[str], set[str], list[str]]:
    """(js, addons, data, problems) of the program in the unpacked folder root."""
    js: set[str] = set()
    addons: set[str] = set()
    data: set[str] = set()
    problems: list[str] = []
    todo = list(ENTRIES)

    def inside(rel_dir: str, spec: str) -> str | None:
        p = posixpath.normpath(posixpath.join(rel_dir, spec))
        return None if p.startswith("../") or p == ".." or p.startswith("/") else p

    while todo:
        rel = todo.pop()
        if rel in js:
            continue
        js.add(rel)
        full = os.path.join(root, *rel.split("/"))
        if not os.path.isfile(full):
            problems.append(f"{rel}: imported, and not in the pack")
            continue
        with open(full, encoding="utf-8", errors="replace") as fh:
            found = specifiers_of(fh.read())
        here = posixpath.dirname(rel)
        if found["computed"]:
            problems.append(f"{rel}: a dynamic import with a computed name")
        for spec in found["imports"]:
            if spec.startswith("node:"):
                continue
            if "dev_kit" in spec:
                problems.append(f"{rel}: imports the developer kit ({spec})")
                continue
            if not spec.startswith(("./", "../")):
                problems.append(f'{rel}: imports "{spec}", which is not a relative file or a node: builtin')
                continue
            to = inside(here, spec)
            if to is None or not re.search(r"\.m?js$", to):
                problems.append(f"{rel}: imports {spec}, outside the pack or not a .js file")
                continue
            todo.append(to)
        for kind, specs in (("addon", found["addons"]), ("data", found["data"])):
            for spec in specs:
                to = inside(here, spec)
                if to is None:
                    problems.append(f"{rel}: loads {spec}, outside the pack")
                else:
                    (addons if kind == "addon" else data).add(to)
    return js, addons, data, problems


# --- unpacking --------------------------------------------------------------

def safe_name(name: str) -> str | None:
    name = name.replace("\\", "/")
    if name.startswith("/") or re.match(r"^[A-Za-z]:", name):
        return None
    parts = [p for p in name.split("/") if p not in ("", ".")]
    if not parts or ".." in parts:
        return None
    return "/".join(parts)


def unpack(pack: str, dest: str, report: Report) -> list[str] | None:
    """Unpack regular files only. Returns their names, or None (with a FAIL) on a bad member."""
    names: list[str] = []
    bad: list[str] = []

    def put(name: str, data: bytes, mode: int) -> None:
        target = os.path.join(dest, *name.split("/"))
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as fh:
            fh.write(data)
        os.chmod(target, 0o755 if mode & 0o100 else 0o644)
        names.append(name)

    try:
        if pack.endswith(".zip"):
            with zipfile.ZipFile(pack) as z:
                for info in z.infolist():
                    name = safe_name(info.filename)
                    kind = (info.external_attr >> 16) & 0o170000
                    if info.is_dir():
                        continue
                    if name is None or kind not in (0, stat.S_IFREG):
                        bad.append(info.filename)
                        continue
                    put(name, z.read(info), (info.external_attr >> 16) or 0o644)
        else:
            with tarfile.open(pack, "r:gz") as tar:
                for member in tar.getmembers():
                    name = safe_name(member.name)
                    if member.isdir():
                        continue
                    if name is None or not member.isreg():
                        bad.append(member.name)
                        continue
                    put(name, tar.extractfile(member).read(), member.mode)
    except (OSError, tarfile.TarError, zipfile.BadZipFile, EOFError) as e:
        report.check("unpack", False, f"{pack}: {e}")
        return None
    if bad:
        report.check("unpack", False, "not a plain file, or a path that leaves the folder: " + ", ".join(sorted(bad)[:20]))
        return None
    report.check("unpack", True, f"{len(names)} files")
    return names


# --- contents ---------------------------------------------------------------

def check_contents(unpacked: str, names: list[str], platform: str, report: Report) -> str | None:
    """The listing checks. Returns the pack's own folder, or None if it has no single top folder."""
    tops = {n.split("/", 1)[0] for n in names}
    if len(tops) != 1 or any("/" not in n for n in names):
        report.check("layout", False, f"one top folder expected, found: {', '.join(sorted(tops)[:10])}")
        return None
    top = tops.pop()
    root = os.path.join(unpacked, top)
    rels = sorted(n.split("/", 1)[1] for n in names)
    version = None
    try:
        with open(os.path.join(root, "sentinel", "package.json"), encoding="utf-8") as fh:
            version = json.load(fh).get("version")
    except (OSError, ValueError):
        pass
    want = f"shear-sentinel-{version}-{'linux' if platform == 'linux' else 'win'}-x64"
    report.check("layout", top == want, f"top folder {top}" + ("" if top == want else f", expected {want} (sentinel/package.json)"))

    never = [f"{r} ({never_reason(r)})" for r in rels if never_reason(r)]
    report.check("never-list", not never, "nothing from it" if not never else "never in a pack: " + "; ".join(never))

    js, addons, data, problems = walk(root)
    report.check("imports", not problems, f"{len(js)} .js files from {' and '.join(ENTRIES)}" if not problems else "; ".join(sorted(problems)))
    fixed = FIXED[platform]
    stray = sorted((addons | data) - fixed - {"sentinel/package.json", MINER_PACKAGE})
    report.check("loads", not stray, "the modules and files the code loads are in the allowed set" if not stray else "the code loads files outside the allowed set: " + ", ".join(stray))
    allowed = fixed | js
    unknown = sorted(r for r in rels if r not in allowed and not never_reason(r))
    report.check("allowed-set", not unknown, "every file is in it" if not unknown else "not in the allowed set: " + ", ".join(unknown))
    missing = sorted(r for r in allowed if r not in rels and r not in js)
    report.check("complete", not missing, "every required file is there" if not missing else "missing: " + ", ".join(missing))

    pin_text = ""
    try:
        with open(os.path.join(root, "runtime", "PIN"), encoding="utf-8") as fh:
            pin_text = fh.read()
    except OSError:
        pass
    report.check("pin-format", bool(re.fullmatch(r"v\d+\.\d+\.\d+\r?\n?", pin_text)), f"runtime/PIN reads {pin_text.strip()!r}")
    return root


# --- run checks (Linux) -----------------------------------------------------

def needed_of(path: str) -> list[str] | None:
    for cmd, pat in ((["readelf", "-d", path], r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]"),
                     (["objdump", "-p", path], r"^\s*NEEDED\s+(\S+)")):
        if not shutil.which(cmd[0]):
            continue
        out = subprocess.run(cmd, capture_output=True, text=True)
        if out.returncode != 0:
            return None
        return re.findall(pat, out.stdout, re.M)
    raise SystemExit("pack_check: neither readelf nor objdump is on this machine")


def check_elf(root: str, report: Report) -> None:
    bad = []
    seen = 0
    for dirpath, _dirs, files in os.walk(root):
        for fn in files:
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            with open(full, "rb") as fh:
                elf = fh.read(4) == b"\x7fELF"
            if not elf and not fn.endswith(".node"):
                continue
            if not elf:
                bad.append(f"{rel}: not an ELF file")
                continue
            seen += 1
            needed = needed_of(full)
            if needed is None:
                bad.append(f"{rel}: readelf could not read it")
                continue
            extra = [n for n in needed if not NEEDED_OK.match(n)]
            if extra:
                bad.append(f"{rel} needs {', '.join(extra)}")
    report.check("elf-needed", not bad and seen > 0, f"{seen} ELF files need only glibc and the C++ runtime" if not bad else "; ".join(bad))


def clean_env(home: str) -> list[str]:
    return ["env", "-i", "PATH=/usr/bin:/bin", f"HOME={home}"]


def run(cmd: list[str], cwd: str, timeout: int = 60) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)


def processes_of(pgid: int, folder: str) -> list[int]:
    """Processes still in the run's group, or running a program from the unpacked folder."""
    out = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        try:
            with open(f"/proc/{pid}/stat", encoding="utf-8", errors="replace") as fh:
                fields = fh.read().rsplit(")", 1)[1].split()
            if fields[0] == "Z":
                continue
            if int(fields[2]) == pgid:
                out.append(pid)
                continue
            exe = os.readlink(f"/proc/{pid}/exe")
            if exe.startswith(folder + os.sep):
                out.append(pid)
        except (OSError, IndexError, ValueError):
            continue
    return sorted(set(out))


def check_run(root: str, work: str, report: Report) -> None:
    with open(os.path.join(root, "sentinel", "package.json"), encoding="utf-8") as fh:
        version = json.load(fh)["version"]
    home = os.path.join(work, "home")
    os.makedirs(home)
    env = clean_env(home)
    launcher = "./shear-sentinel"

    pin = open(os.path.join(root, "runtime", "PIN"), encoding="utf-8").read().strip()
    got = run(env + ["./runtime/node", "-v"], root)
    report.check("runtime-pin", got.returncode == 0 and got.stdout.strip() == pin, f"runtime/node -v is {got.stdout.strip()!r}, runtime/PIN is {pin!r}")

    r = run(env + [launcher, "--version"], root)
    report.check("version", r.returncode == 0 and r.stdout.strip() == f"shear-sentinel {version}", f"exit {r.returncode}, {r.stdout.strip()!r} {r.stderr.strip()!r}")

    r = run(env + [launcher, "--help"], root)
    first = r.stdout.split("\n", 1)[0]
    text = r.stdout + r.stderr
    ok = r.returncode == 0 and first == SENTINEL_HELP_FIRST and "default: mainnet" in text and "Testnet" not in text and "v12" not in text and "QUILL" not in text
    report.check("help", ok, f"exit {r.returncode}, first line {first!r}" + ("" if "v12" not in text and "QUILL" not in text else ", names v12 or QUILL"))

    r = run(env + [launcher, "--help", "--network", "testnet"], root)
    first = r.stdout.split("\n", 1)[0]
    report.check("help-testnet-label", r.returncode == 0 and first == TESTNET_LABEL, f"exit {r.returncode}, first line {first!r}")

    # ShearK-Miner, the pack's second program: it loads, says its version and its help (mainnet
    # is its default network too), and refuses a start with no claim key (it mines nothing here).
    miner = "./shear-k"
    with open(os.path.join(root, MINER_PACKAGE), encoding="utf-8") as fh:
        miner_version = json.load(fh)["version"]
    r = run(env + [miner, "--version"], root)
    report.check("miner-version", r.returncode == 0 and r.stdout.strip() == f"shear-k {miner_version}", f"exit {r.returncode}, {r.stdout.strip()!r} {r.stderr.strip()!r}")
    r = run(env + [miner, "--help"], root)
    first = r.stdout.split("\n", 1)[0]
    text = r.stdout + r.stderr
    ok = r.returncode == 0 and first == MINER_HELP_FIRST and "default: mainnet" in text and "Testnet" not in text and "v12" not in text and "QUILL" not in text
    report.check("miner-help", ok, f"exit {r.returncode}, first line {first!r}" + ("" if "v12" not in text and "QUILL" not in text else ", names v12 or QUILL"))
    r = run(env + [miner], root)
    report.check("miner-needs-claim-key", r.returncode == 2 and "--claim-key is needed" in r.stderr, f"exit {r.returncode}, {(r.stdout + r.stderr).strip()[:300]!r}")

    # Mainnet, on the genesis the pack carries: no network and no genesis option, its own data
    # folder under the empty home. No seed is dialled and every port is this machine's own and
    # free, so the check joins no network and meets no node that is already running here.
    check_start(root, work, env, report, "mainnet", "node up: shear-mainnet-q1, height 0, ",
                [launcher, "--no-seeds", "--listen", "127.0.0.1:0", "--wallet-listen", "127.0.0.1:0", "--miner-listen", "127.0.0.1:0"])
    left = sorted(os.listdir(default_datadir(home))) if os.path.isdir(default_datadir(home)) else []
    report.check("mainnet-datadir", left == ["shear-mainnet-q1"], f"the data folder under the home holds {left}")

    # The public testnet, kept beside it: named, on its own pinned genesis, in the same way.
    check_start(root, work, env, report, "testnet", "node up: shear-testnet-q1, height 0, ",
                [launcher, "--network", "testnet", "--no-seeds", "--listen", "127.0.0.1:0", "--wallet-listen", "127.0.0.1:0", "--miner-listen", "127.0.0.1:0"])
    left = sorted(os.listdir(default_datadir(home))) if os.path.isdir(default_datadir(home)) else []
    report.check("testnet-datadir", left == ["shear-mainnet-q1", "shear-testnet-q1"], f"the data folder under the home holds {left}")

    genesis = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 4 * 3600))
    check_start(root, work, env, report, "regtest", "node up: shear-regtest-q1, ",
                [launcher, "--network", "regtest", "--regtest-genesis", genesis,
                 "--datadir", os.path.join(work, "r"), "--listen", "127.0.0.1:0"])


def default_datadir(home: str) -> str:
    """Where a Linux node keeps its data when no folder is named (sentinel/src/config.js), with no XDG_DATA_HOME set."""
    return os.path.join(home, ".local", "share", "shear")


def check_start(root: str, work: str, env: list[str], report: Report, label: str, want: str, args: list[str]) -> None:
    """Start the node, wait for its `want` line, stop it with SIGTERM, and see that no process is left."""
    cmd = env + args
    proc = subprocess.Popen(cmd, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
    pgid = proc.pid
    lines: queue.Queue = queue.Queue()
    seen: list[str] = []

    def pump() -> None:
        for line in proc.stdout:
            lines.put(line)
        lines.put(None)

    threading.Thread(target=pump, daemon=True).start()
    try:
        up = False
        end = time.monotonic() + UP_WAIT_S
        while time.monotonic() < end:
            try:
                line = lines.get(timeout=max(0.1, end - time.monotonic()))
            except queue.Empty:
                break
            if line is None:
                break
            seen.append(line.rstrip("\n"))
            if want in line:
                up = True
                break
        report.check(f"{label}-up", up, (seen[-1] if seen else "no output") if up else f"no {want!r} line in {UP_WAIT_S} s: " + " | ".join(seen[-8:]))
        if proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
        try:
            code = proc.wait(timeout=STOP_WAIT_S)
        except subprocess.TimeoutExpired:
            code = None
        report.check(f"{label}-stop", up and code == 0, f"exit {code} after SIGTERM")
        time.sleep(1)
        left = processes_of(pgid, os.path.dirname(root))
        report.check(f"{label}-no-process-left", not left, "none" if not left else f"still running: {left}")
    finally:
        try:
            os.killpg(pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        for pid in processes_of(pgid, os.path.dirname(root)):
            try:
                os.kill(pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="The clean-machine check of a Shear Sentinel pack")
    parser.add_argument("pack")
    parser.add_argument("--work", required=True, help="a folder for the check's own new folder")
    parser.add_argument("--contents-only", action="store_true", help="the listing checks only: no ELF check, no run")
    parser.add_argument("--keep", action="store_true", help="leave the unpacked folder")
    args = parser.parse_args(argv)
    report = Report()
    pack = os.path.abspath(args.pack)
    if pack.endswith(".zip"):
        platform = "windows"
    elif pack.endswith((".tar.gz", ".tgz")):
        platform = "linux"
    else:
        report.check("pack", False, f"{pack}: not a .tar.gz or a .zip")
        return 1
    if not os.path.isfile(pack):
        report.check("pack", False, f"{pack}: not found")
        return 1
    if platform == "windows" and not args.contents_only:
        report.check("pack", False, "a Windows pack is run on Windows; here only --contents-only checks it")
        return 1
    os.makedirs(args.work, exist_ok=True)
    work = tempfile.mkdtemp(prefix="sentinel-check-", dir=os.path.abspath(args.work))
    try:
        unpacked = os.path.join(work, "pack")
        os.makedirs(unpacked)
        names = unpack(pack, unpacked, report)
        root = check_contents(unpacked, names, platform, report) if names is not None else None
        if root is not None and not args.contents_only:
            if report.failed:
                print("SKIP run checks: the contents failed")
            else:
                check_elf(root, report)
                check_run(root, work, report)
    finally:
        if args.keep:
            print(f"kept {work}")
        else:
            shutil.rmtree(work, ignore_errors=True)
    print("pack-check " + ("FAIL" if report.failed else "ok") + f" {os.path.basename(pack)}")
    return 1 if report.failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
