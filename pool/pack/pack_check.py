#!/usr/bin/env python3
"""Shear pool: check a pack before anyone downloads it.

  pack_check.py scan DIR                 the private-text scan alone, over every file in DIR
  pack_check.py check ARCHIVE --work W [--require-deny]
                                         unpack the .tar.gz or .zip into a new folder under W,
                                         check its layout and its binaries, then scan it; with
                                         --require-deny (the release builds) SHEAR_PACK_DENY must
                                         name the operator's words, or the check stops (exit 2)

The scan refuses (exit 1, naming each file) a box or home path, a host address that is not
loopback, a wildcard or one of the public seeds in config/public_hosts.json, a private key, and
any file a pack never carries: an env file, a handoff or agent note, a pay-code or seed file,
chain data, or a pool's fee or stats state (by its name, a part or old copy of it, or by what it
holds under any name). The operator's own words (a name, the folders of the machine that builds
the packs) are in no file of this repo: SHEAR_PACK_DENY names a file of the operator's with one
word a line (blank lines and lines that start with # are skipped), and each is refused in file
and folder names, in text and in binaries, case ignored. A named file that cannot be read stops
the check (exit 2).
The report says what kind of thing was found and where, and never what was found: no word of
the operator's, no path, no address, no key. A box or home path in a file or folder name (as a
cross tool writes C:\\Users\\<name>\\x as one file name, or a folder home/<name>/) is refused
too. A file whose path holds one of the operator's words, a host address or a box or home path
is named by its kind alone. A name refused as a secret (a pay-code, seed or spend file, a
key file) is written as [name withheld], in its folder, in every line about it. A file the scan
cannot open, or that is not a plain file (a FIFO, a device), is refused by its kind; a check
that cannot go on (an archive that cannot be read) stops with one line that names no path
(exit 2).
In a binary only private-range addresses are looked for, since an address-like run of bytes
is common there. The pinned Node.js runtime (runtime/node or runtime/node.exe at the top of the
pack) is the official build: it is passed over only when its SHA-256 is the pinned binary's
(pool/pack/NODE-RUNTIME.json), and scanned as any other file otherwise.
"""
from __future__ import annotations

import hashlib
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))

# Every path component is matched against these, case ignored.
# The pay-code, seed and spend files and the key files are named by what they hold (a pay code,
# a seed, a host): their names are never written out (SECRET_NAMES).
FORBIDDEN_NAMES = [
    # .env, x.env, .env.production, x.env.local, .envrc
    (re.compile(r"\.env$|\.env\.|^\.envrc", re.I), "an env file"),
    (re.compile(r"handoff", re.I), "a handoff note"),
    (re.compile(r"^claude\.md$|^claude\.local\.md$|^\.claude$", re.I), "an agent note"),
    (re.compile(r"^(team|wallet|site)$"), "a folder a pool pack never carries"),
    (re.compile(r"^pay[-_.].*\.txt$|^pay\.txt$|\.seed$|^pool-spend", re.I), "a pay-code or seed file"),
    (re.compile(r"^pool-fee-shares\.ndjson|^pool-miner-stats\.json"), "a pool's fee or stats state"),
    (re.compile(r"^(chain|blocks|chaindata)$"), "chain data"),
    (re.compile(r"^\.git$"), "a git folder"),
    (re.compile(r"\.(pem|key|p12|pfx)$", re.I), "a key file"),
]
SECRET_KINDS = {"a pay-code or seed file", "a key file"}
SECRET_NAMES = [p for p, what in FORBIDDEN_NAMES if what in SECRET_KINDS]
WITHHELD = "[name withheld]"

TEXT_WORDS = [
    (re.compile(rb"/root/"), "a box path"),
    (re.compile(rb"/home/[A-Za-z0-9_.-]+"), "a home path"),
    # A macOS home folder (/Users/<name>, with or without more after it, as /home/<name>); a
    # Windows one is below.
    (re.compile(rb"(?<![A-Za-z]:)/Users/[A-Za-z0-9_.-]+"), "a home path"),
    (re.compile(rb"/workspace/"), "a box path"),
    # Any drive, in back or forward slashes, case ignored: C:\Users\, C:\\Users\\, d:/users/.
    (re.compile(rb"[A-Za-z]:(?:\\{1,2}|/)Users(?:\\{1,2}|/)", re.I), "a Windows home path"),
    (re.compile(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "a private key"),
]
PATH_KINDS = {"a box path", "a home path", "a Windows home path"}

# What a pool's fee secrets and saved counts hold, under any name (shear_share.js, shear_stats.js).
STATE_TEXT = [
    re.compile(rb'"s"\s*:\s*"[0-9a-f]{64}"\s*,\s*"commitment"\s*:\s*"[0-9a-f]{96}"'),
    re.compile(rb'"v"\s*:\s*[0-9]+\s*,\s*"chain"\s*:\s*"[0-9a-f]{96}"\s*,\s*"savedAt"'),
]

IPV4 = re.compile(rb"(?<![0-9.])((?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3})(?![0-9]|\.[0-9])")

# An IPv6 address as text: hex groups and colons (with an IPv4 tail), checked by ipaddress.
IPV6 = re.compile(rb"(?<![0-9A-Za-z:.])([0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}(?:\.[0-9]{1,3}){0,3})(?![0-9A-Za-z:])")

RUNTIME_FILES = {"runtime/node", "runtime/node.exe"}


def pinned_runtimes() -> set[str]:
    with open(os.path.join(HERE, "NODE-RUNTIME.json"), encoding="utf-8") as fh:
        arts = json.load(fh)["artifacts"]
    return {a["binary"]["sha256"] for a in arts.values() if isinstance(a.get("binary"), dict)}


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def public_seeds() -> set[str]:
    with open(os.path.join(REPO, "config", "public_hosts.json"), encoding="utf-8") as fh:
        return {h["address"] for h in json.load(fh)["hosts"]}


PRIVATE_NETS = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")]


PRIVATE_V6 = [ipaddress.ip_network(n) for n in ("fc00::/7", "fe80::/10")]
GLOBAL_V6 = ipaddress.ip_network("2000::/3")
DOCS_V6 = ipaddress.ip_network("2001:db8::/32")


def v6_problem(text: str, seeds: set[str], binary: bool) -> str | None:
    # Text that only looks like one (a::b, a time, C++ names) is no address: an IPv6 host is
    # three groups or more, in the global or private ranges. A private or link-local one
    # (fc00::/7, fe80::/10: its first group is four digits of those) is two groups or more in
    # text, as fd12::1 or fe80::1; in a binary it is three, as before, since two are common
    # there by chance.
    try:
        ip = ipaddress.IPv6Address(text)
    except ValueError:
        return None
    if ip.ipv4_mapped is not None:
        return address_problem(str(ip.ipv4_mapped), seeds, binary)
    if text in seeds or str(ip) in seeds:
        return None
    groups = len([g for g in text.split(":") if g])
    if any(ip in net for net in PRIVATE_V6) and groups >= (3 if binary else 2):
        return "a private host address"
    if groups < 3 or any(ip in net for net in PRIVATE_V6):
        return None
    if binary or ip not in GLOBAL_V6 or ip in DOCS_V6:
        return None
    return "a host address"


def addresses(data: bytes, seeds: set[str], binary: bool) -> set[str]:
    kinds = set()
    for m in IPV4.finditer(data):
        why = address_problem(m.group(1).decode(), seeds, binary)
        if why:
            kinds.add(why)
    for m in IPV6.finditer(data):
        why = v6_problem(m.group(1).decode("ascii", "replace"), seeds, binary)
        if why:
            kinds.add(why)
    return kinds


def address_problem(text: str, seeds: set[str], binary: bool) -> str | None:
    if text in seeds:
        return None
    ip = ipaddress.ip_address(text)
    if any(ip in net for net in PRIVATE_NETS):
        return "a private host address"
    if binary or ip.is_loopback or ip.is_unspecified or text == "255.255.255.255":
        return None
    return "a host address"


def operator_words() -> list[bytes]:
    path = os.environ.get("SHEAR_PACK_DENY", "")
    if path == "":
        return []
    try:
        with open(path, "rb") as fh:
            lines = fh.read().splitlines()
    except OSError:
        print("pack_check: the file SHEAR_PACK_DENY names cannot be read", file=sys.stderr)
        raise SystemExit(2)
    words = []
    for line in lines:
        word = line.strip()
        if word and not word.startswith(b"#"):
            words.append(word.lower())
    return words


def has_operator_word(text: str, words: list[bytes]) -> bool:
    low = text.lower().encode("utf-8", "surrogateescape")
    return any(w in low for w in words)


# The box and home paths a path holds, read as text with a / before it and after it, so that
# a top folder home/<name>/ or a last folder Users/<name> is read as the path it names.
def path_words(rel: str) -> list[str]:
    data = f"/{rel}/".encode("utf-8", "surrogateescape")
    return [what for pattern, what in TEXT_WORDS if what in PATH_KINDS and pattern.search(data)]


# A path is written out only where it holds none of the operator's words, no host address and
# no box or home path, and with each part whose name is refused as a secret withheld.
def hidden(rel: str, words: list[bytes], seeds: set[str]) -> str:
    if has_operator_word(rel, words):
        return "a file whose path holds one of the operator's words"
    if addresses(rel.encode("utf-8", "surrogateescape"), seeds, False):
        return "a file whose path holds a host address"
    if path_words(rel):
        return "a file whose path holds a home or box path"
    return "/".join(WITHHELD if any(p.search(part) for p in SECRET_NAMES) else part for part in rel.split("/"))


def scan(top: str) -> list[str]:
    seeds = public_seeds()
    words = operator_words()
    runtimes = pinned_runtimes()
    problems = []

    def has_word(text: str) -> bool:
        return has_operator_word(text, words)

    def where(rel: str) -> str:
        return hidden(rel, words, seeds)

    def unread(err: OSError) -> None:
        # A folder that cannot be listed is not passed over unseen.
        rel = os.path.relpath(err.filename or top, top).replace(os.sep, "/")
        problems.append(f"{where(rel)}: a folder that could not be read")

    for dirpath, dirnames, filenames in os.walk(top, onerror=unread):
        dirnames.sort()
        for name in sorted(dirnames + filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, top).replace(os.sep, "/")
            for pattern, what in FORBIDDEN_NAMES:
                if pattern.search(name):
                    problems.append(f"{where(rel)}: {what}")
            if words and has_word(name):
                problems.append(f"{where(rel)}: a name with one of the operator's words (SHEAR_PACK_DENY)")
            for why in sorted(addresses(name.encode("utf-8", "surrogateescape"), seeds, False)):
                problems.append(f"{where(rel)}: {why} in its name")
            # A box or home path in the names down to this one, said once: where it first appears.
            parent = os.path.relpath(dirpath, top).replace(os.sep, "/")
            before = set(path_words(parent)) if parent != "." else set()
            for why in sorted(set(path_words(rel)) - before):
                problems.append(f"{where(rel)}: {why} in its name")
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, top).replace(os.sep, "/")
            if os.path.islink(full):
                problems.append(f"{where(rel)}: a link")
                continue
            # A FIFO or a device is never opened: an open of a FIFO waits for ever.
            if not os.path.isfile(full):
                problems.append(f"{where(rel)}: not a plain file")
                continue
            try:
                if rel in RUNTIME_FILES and sha256_of(full) in runtimes:
                    continue
                with open(full, "rb") as fh:
                    data = fh.read()
            except OSError:
                problems.append(f"{where(rel)}: a file that could not be read")
                continue
            binary = b"\0" in data[:8192]
            for pattern, what in TEXT_WORDS:
                if pattern.search(data):
                    problems.append(f"{where(rel)}: {what}")
            if any(p.search(data) for p in STATE_TEXT):
                problems.append(f"{where(rel)}: a pool's fee or stats state")
            if words:
                low = data.lower()
                if any(w in low for w in words):
                    problems.append(f"{where(rel)}: one of the operator's words (SHEAR_PACK_DENY)")
            for why in sorted(addresses(data, seeds, binary)):
                problems.append(f"{where(rel)}: {why}")
    return problems


def unpack(archive: str, work: str) -> str:
    dest = tempfile.mkdtemp(prefix=".check-", dir=work)
    try:
        return unpack_into(archive, dest)
    except BaseException:
        shutil.rmtree(dest, ignore_errors=True)
        raise


# A pack the check cannot take apart stops it (exit 2), as an archive that cannot be read does:
# its one line says what is wrong, never a name from inside the pack.
class Stop(Exception):
    pass


def unpack_into(archive: str, dest: str) -> str:
    if archive.endswith(".tar.gz"):
        with tarfile.open(archive, "r:gz") as tar:
            for m in tar.getmembers():
                if not (m.isfile() or m.isdir()) or m.name.startswith("/") or ".." in m.name.split("/"):
                    # (Its name is not written out: it may hold anything.)
                    raise Stop("a member of the pack is not a plain file inside it")
            tar.extractall(dest, filter="data")
    elif archive.endswith(".zip"):
        with zipfile.ZipFile(archive) as z:
            for n in z.namelist():
                if n.startswith("/") or ".." in n.split("/") or "\\" in n:
                    raise Stop("a member of the pack is not a plain path inside it")
            z.extractall(dest)
    else:
        raise Stop("the archive is a .tar.gz or a .zip")
    tops = os.listdir(dest)
    if len(tops) != 1:
        raise Stop(f"the pack has {len(tops)} top folders, not one")
    return os.path.join(dest, tops[0])


# The platform of a pack: a .zip is the Windows pack; a .tar.gz is the macOS pack when its top
# folder is shear-pool-<version>-darwin-<arch> (build_macos.sh), and the Linux pack otherwise.
def platform_of(archive: str, root: str) -> str:
    if archive.endswith(".zip"):
        return "windows"
    return "macos" if re.search(r"-darwin-(arm64|x64)$", os.path.basename(root)) else "linux"


def layout(root: str, platform: str) -> list[str]:
    windows = platform == "windows"
    macos = platform == "macos"
    problems = []
    words = operator_words()
    seeds = public_seeds()
    exe = ".exe" if windows else ""
    need = [
        "package.json", "LICENSE", "THIRD_PARTY_NOTICES.txt", "DEPENDENCIES.md", "README.txt",
        "runtime/PIN", f"runtime/node{exe}", f"bin/shear-qr-binius-spend{exe}",
        "crypto/native/shearhash.node", "crypto/native/qr/hqc/shearhqc.node",
        "pool/src/main.js", "pool/src/shear_supply_worker.js", "crypto/qr/params.js",
        "pool/public/index.html", "config/public_hosts.json",
        "shear-pool.cmd" if windows else "shear-pool",
        "example.bat" if windows else "example.sh",
    ]
    # The Linux pack carries the unit and its user; the macOS and Windows packs have neither.
    if platform == "linux":
        need += ["shear-pool.service", "sysusers.d/shear-pool.conf"]
    for rel in need:
        if not os.path.isfile(os.path.join(root, rel)):
            problems.append(f"{rel}: missing")
    for dirpath, _dirs, names in os.walk(root):
        for n in names:
            rel = os.path.relpath(os.path.join(dirpath, n), root).replace(os.sep, "/")
            if "/tests/" in f"/{rel}" or n.endswith((".test.js", ".map", ".o", ".a", ".d", ".pdb")):
                problems.append(f"{hidden(rel, words, seeds)}: a test or build file")
    # Each binary is for the pack's platform: PE for Windows, Mach-O for macOS (64-bit, or
    # universal), ELF for Linux.
    magics = {"windows": (b"MZ",), "macos": (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"), "linux": (b"\x7fELF",)}[platform]
    word = {"windows": "Windows", "macos": "macOS", "linux": "Linux"}[platform]
    for rel in (f"runtime/node{exe}", f"bin/shear-qr-binius-spend{exe}", "crypto/native/shearhash.node", "crypto/native/qr/hqc/shearhqc.node"):
        full = os.path.join(root, rel)
        if os.path.isfile(full):
            with open(full, "rb") as fh:
                head = fh.read(4)
            if not any(head.startswith(m) for m in magics):
                problems.append(f"{rel}: not a {word} binary")
    pkg_path = os.path.join(root, "package.json")
    if os.path.isfile(pkg_path):
        with open(pkg_path, encoding="utf-8") as fh:
            pkg = json.load(fh)
        for k in ("dependencies", "optionalDependencies", "peerDependencies"):
            if pkg.get(k):
                problems.append(f"package.json: {k} is not empty")
    if os.path.isdir(os.path.join(root, "node_modules")):
        problems.append("node_modules: a pack carries no npm module")
    # No GCC or MinGW runtime library beside the binaries, and none needed by them. (The macOS
    # binaries are built with the system's cc, which links no GCC runtime, and the check reads
    # ELF and PE only: there the libraries' names below are looked for alone.)
    rn = os.path.join(REPO, "scripts", "licenses", "release_notices.py")
    shear_bins = [os.path.join(root, r) for r in (f"bin/shear-qr-binius-spend{exe}", "crypto/native/shearhash.node", "crypto/native/qr/hqc/shearhqc.node")]
    shear_bins = [b for b in shear_bins if os.path.isfile(b)]
    if shear_bins and not macos:
        r = subprocess.run([sys.executable, rn, "no-mingw-runtime" if windows else "no-gcc-runtime", *shear_bins],
                           capture_output=True, text=True)
        if r.returncode != 0:
            # (Its words name the work folder's whole path: they are not written out.)
            names = [os.path.relpath(b, root).replace(os.sep, "/") for b in shear_bins]
            said = r.stdout + r.stderr
            which = [hidden(n, words, seeds) for n in names if n in said or os.path.basename(n) in said]
            problems.append(f"the GCC runtime check refused {', '.join(which) if which else 'a Shear-built binary'}: it needs a GCC or MinGW runtime library, or could not be read")
    for dirpath, _dirs, names in os.walk(root):
        for n in names:
            if re.fullmatch(r"libgcc_s.*|libstdc\+\+.*|libwinpthread.*\.dll|libgcc_s_seh.*\.dll", n):
                problems.append(f"{hidden(os.path.relpath(os.path.join(dirpath, n), root).replace(os.sep, '/'), words, seeds)}: a GCC runtime library")
    return problems


def main(argv: list[str]) -> int:
    if len(argv) == 2 and argv[0] == "scan":
        problems = scan(argv[1])
    elif len(argv) in (4, 5) and argv[0] == "check" and argv[2] == "--work" and argv[4:] in ([], ["--require-deny"]):
        if argv[4:] == ["--require-deny"] and os.environ.get("SHEAR_PACK_DENY", "") == "":
            print("pack_check: SHEAR_PACK_DENY is not set: a release pack is checked with the operator's words", file=sys.stderr)
            return 2
        if argv[4:] == ["--require-deny"] and not operator_words():
            print("pack_check: the file SHEAR_PACK_DENY names holds no word: a release pack is checked with the operator's words", file=sys.stderr)
            return 2
        archive, work = os.path.abspath(argv[1]), os.path.abspath(argv[3])
        os.makedirs(work, exist_ok=True)
        root = unpack(archive, work)
        try:
            problems = layout(root, platform_of(archive, root)) + scan(root)
        finally:
            shutil.rmtree(os.path.dirname(root), ignore_errors=True)
    else:
        print(__doc__, file=sys.stderr)
        return 2
    for p in problems:
        print("pack_check:", p)
    if problems:
        return 1
    print("pack_check: ok")
    return 0


# What stops a check is said in one line: the kind of fault, never its path or a traceback.
def stopped(err: BaseException) -> str:
    if isinstance(err, Stop):
        return str(err)
    if isinstance(err, FileNotFoundError):
        return "a file it needs is not there"
    if isinstance(err, PermissionError):
        return "a file it needs cannot be opened"
    if isinstance(err, (tarfile.TarError, zipfile.BadZipFile, EOFError)) or type(err).__name__ == "BadGzipFile":
        return "the archive cannot be read"
    if isinstance(err, OSError):
        return "a file it needs cannot be read"
    return f"an error in the check ({type(err).__name__})"


if __name__ == "__main__":
    try:
        code = main(sys.argv[1:])
    except Exception as err:  # noqa: BLE001 - one line, no path, for every fault
        print(f"pack_check: stopped: {stopped(err)}", file=sys.stderr)
        code = 2
    raise SystemExit(code)
