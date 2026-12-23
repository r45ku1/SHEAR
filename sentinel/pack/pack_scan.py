#!/usr/bin/env python3
"""What a pack may not carry of the machine that built it. Every pack check uses this file.

  pack_scan.py [--words <file>] <pack> ...

<pack> is any release file: .tar.gz, .zip, .apk, .deb, .rpm. It is read and never unpacked to
disk. Archives inside it (a jar, the data.tar of a .deb, a gzip file) are opened too, whatever
they are named. Two things are looked for:

  - in the listing of every archive: an owner or group that is not root, a set-user or
    set-group bit, a file everyone may write, a path that leaves the folder, and in the names
    and in where links lead the same things as in files;
  - in every file, programs included, as plain text and as UTF-16: a path under a home folder
    or a build folder of a real machine, and a private key. And files that hold secrets by
    their name (a keystore, key.properties, .env).

One line for each find: <pack>:<member>:<offset>:<kind>. What was found is not printed, so a
secret in a pack does not end up in a log too; a member whose name is the find is called by its
number in the archive. --words names a file of more words to look for,
one a line (an account, a host): that file stays with its owner and is no part of the source.
SHEAR_PACK_WORDS names it where no option does. Every pack check takes both, and says on a line
of its own (NOTE words) that it had no list, or how many words it looked for.
Exit 0: nothing found; 1: something was; 2: a pack could not be read.

What is not a find: the neutral folders a build is made in so that nothing of the machine shows
(/mnt/shear, /mnt/cargo, a drive of its own like S:\\wallet), the standard library's own
/rustc/<hash>/, and where a pack is installed (/opt/shear-sentinel, /var/lib/shear). None of the
patterns below matches them. What a pattern matches and is allowed is in ALLOWED, with its reason.
"""
from __future__ import annotations

import argparse
import bz2
import gzip
import io
import lzma
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import zipfile
import zlib
from typing import Iterator, NamedTuple

WORDS_ENV = "SHEAR_PACK_WORDS"
DEPTH_MAX = 8
# The name of a person's or a job's folder. (No quote and no bracket: /home/<you>/ is no one's.)
_NAME = rb"[A-Za-z0-9_][A-Za-z0-9._-]{0,63}"
KINDS = (
    ("a home folder", re.compile(rb"/home/" + _NAME + rb"/|[A-Za-z]:(?:\\{1,2}|/)Users(?:\\{1,2}|/)|/Users/" + _NAME + rb"/")),
    ("root's home folder", re.compile(rb"/root/")),
    ("a build folder", re.compile(rb"/srv/|/tmp/" + _NAME + rb"/")),
    ("a user's application data folder", re.compile(rb"[\\/]AppData[\\/]")),
    ("a package cache of a user", re.compile(rb"\.pub-cache|\.cargo[/\\]{1,2}registry")),
    # A key itself, not the words a library looks for: the line and then its base64.
    ("a private key", re.compile(
        rb"-----BEGIN (?:[A-Z0-9]+ ){0,4}PRIVATE KEY(?: BLOCK)?-----(?:\\[rn]|\s){1,8}(?:[A-Za-z-]{1,40}: [^\r\n]{0,200}\s{1,4}){0,4}[A-Za-z0-9+/=]{32}"
        rb"|untrusted comment: [^\r\n]{0,200}secret key\r?\n")),
)
SECRET_NAME = re.compile(r"^(?:key\.properties|\.env(?:\..*)?|.*\.(?:jks|keystore))$", re.I)
# (the member, the bytes, why). The bytes are passed over in that member alone.
ALLOWED = (
    # The official Node.js build, taken whole from nodejs.org at a pinned SHA-256
    # (NODE-RUNTIME.json): the folders of the Node.js project's own public build machine.
    (re.compile(r"(?:^|[/!])runtime/node$"), b"/home/iojs/build/"),
    (re.compile(r"(?:^|[/!])runtime/node$"), b"/opt/rh/gcc-toolset-12/root/"),
)
WIDE = re.compile(rb"(?:[\x20-\x7e]\x00){6,}")


class Hit(NamedTuple):
    member: str
    offset: int
    kind: str


class CannotRead(Exception):
    pass


# --- one file ----------------------------------------------------------------

def kinds_with(words: tuple[bytes, ...]) -> list:
    return list(KINDS) + [(f"word {n} of the list", re.compile(re.escape(w), re.I)) for n, w in enumerate(words, 1)]


def scan_bytes(member: str, data: bytes, words: tuple[bytes, ...] = ()) -> Iterator[Hit]:
    for where, literal in ALLOWED:
        if where.search(member) and literal in data:
            data = data.replace(literal, b" " * len(literal))
    kinds = kinds_with(words)
    for kind, pattern in kinds:
        for m in pattern.finditer(data):
            yield Hit(member, m.start(), kind)
    for run in WIDE.finditer(data):
        plain = run.group()[::2]
        for kind, pattern in kinds:
            for m in pattern.finditer(plain):
                yield Hit(member, run.start() + 2 * m.start(), kind)


def name_kinds(path: str, words: tuple[bytes, ...]) -> list[str]:
    """What a path shows of a machine. (Archives take the first slash off a name.)"""
    data = b"/" + path.encode("utf-8", "surrogateescape")
    return [kind for kind, pattern in kinds_with(words) if pattern.search(data)]


def called(member: str, name: str, n: int, words: tuple[bytes, ...]) -> str:
    """What the finds call the n-th member of an archive: its name, unless that is itself a find."""
    own = f"(name of member {n})" if name_kinds(name, words) else name
    return f"{member}!{own}" if member else own


def scan_name(member: str, name: str, words: tuple[bytes, ...]) -> Iterator[Hit]:
    """name: the path as the archive holds it, or where a link leads."""
    for kind in name_kinds(name, words):
        yield Hit(member, 0, kind)
    path = name.replace("\\", "/")
    if path.startswith("/") or re.match(r"^[A-Za-z]:", path) or ".." in path.split("/"):
        yield Hit(member, 0, "a path that leaves the folder")
    if SECRET_NAME.match(path.rstrip("/").rsplit("/", 1)[-1]):
        yield Hit(member, 0, "a file that holds secrets, by its name")


def scan_owner(member: str, ids: tuple[int, ...] = (), names: tuple[str, ...] = ()) -> Iterator[Hit]:
    if any(ids) or any(n not in ("", "root") for n in names):
        yield Hit(member, 0, "an owner or group that is not root")


def scan_mode(member: str, mode: int) -> Iterator[Hit]:
    if mode & (stat.S_ISUID | stat.S_ISGID):
        yield Hit(member, 0, "a set-user or set-group bit")
    if mode & stat.S_IWOTH:
        yield Hit(member, 0, "a file everyone may write")


# --- archives ----------------------------------------------------------------

def unzstd(data: bytes) -> bytes:
    if not shutil.which("zstd"):
        raise CannotRead("it holds zstd data and this machine has no zstd program")
    got = subprocess.run(["zstd", "-dc"], input=data, capture_output=True)
    if got.returncode != 0:
        raise CannotRead("zstd could not read it")
    return got.stdout


COMPRESSED = (
    (b"\x1f\x8b", gzip.decompress),
    (b"\xfd7zXZ\x00", lzma.decompress),
    (b"BZh", bz2.decompress),
    (b"\x28\xb5\x2f\xfd", unzstd),
)


def gzip_name(data: bytes) -> bytes:
    """The file name and comment a gzip header carries."""
    at, flags = 10, data[3]
    if flags & 4:
        at += 2 + int.from_bytes(data[at:at + 2], "little")
    out = b""
    for flag in (8, 16):
        if flags & flag:
            end = data.index(b"\x00", at)
            out += data[at:end] + b"\n"
            at = end + 1
    return out


def scan_tar(member: str, data: bytes, words, depth: int) -> Iterator[Hit]:
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as tar:
        for n, info in enumerate(tar, 1):
            name = called(member, info.name + "/" * info.isdir(), n, words)
            yield from scan_name(name, info.name + "/" * info.isdir(), words)
            if info.issym() or info.islnk():
                yield from scan_name(name, info.linkname + "/", words)
            else:
                yield from scan_mode(name, info.mode)
            yield from scan_owner(name, (info.uid, info.gid), (info.uname, info.gname))
            if info.isreg():
                yield from scan_any(name, tar.extractfile(info).read(), words, depth)


def zip_ids(extra: bytes) -> tuple[int, ...]:
    """The user and group numbers the zip program writes beside a file."""
    ids: list[int] = []
    at = 0
    while at + 4 <= len(extra):
        tag, size = struct.unpack_from("<HH", extra, at)
        body = extra[at + 4:at + 4 + size]
        at += 4 + size
        if tag == 0x7855 and len(body) >= 4:
            ids += struct.unpack_from("<HH", body)
        elif tag == 0x7875 and len(body) >= 3:
            n = body[1]
            ids += [int.from_bytes(body[2:2 + n], "little"), int.from_bytes(body[3 + n:3 + n + body[2 + n]], "little")]
    return tuple(ids)


def scan_zip(member: str, data: bytes, words, depth: int) -> Iterator[Hit]:
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        yield from scan_bytes(f"{member}(comment)", z.comment, words)
        for n, info in enumerate(z.infolist(), 1):
            name = called(member, info.orig_filename, n, words)
            yield from scan_name(name, info.orig_filename, words)
            # (The mode means something only where a Unix program wrote it.)
            if info.create_system == 3 and not stat.S_ISLNK(info.external_attr >> 16):
                yield from scan_mode(name, info.external_attr >> 16)
            # The numbers stand in the file's own header, which zipfile does not read.
            size, more = struct.unpack_from("<HH", data, info.header_offset + 26)
            local = data[info.header_offset + 30 + size:info.header_offset + 30 + size + more]
            yield from scan_owner(name, zip_ids(info.extra) + zip_ids(local))
            yield from scan_bytes(f"{name}(comment)", info.comment, words)
            if info.create_system == 3 and stat.S_ISLNK(info.external_attr >> 16):
                yield from scan_name(name, z.read(info).decode("utf-8", "surrogateescape") + "/", words)
            elif not info.is_dir():
                yield from scan_any(name, z.read(info), words, depth)


def scan_ar(member: str, data: bytes, words, depth: int) -> Iterator[Hit]:
    at, n = 8, 0
    while at + 60 <= len(data):
        head = data[at:at + 60]
        raw = head[:16].decode("latin-1").strip().rstrip("/")
        size = int(head[48:58])
        n += 1
        name = called(member, raw, n, words)
        yield from scan_name(name, raw, words)
        yield from scan_owner(name, (int(head[28:34].strip() or b"0"), int(head[34:40].strip() or b"0")))
        yield from scan_mode(name, int(head[40:48].strip() or b"0", 8))
        yield from scan_any(name, data[at + 60:at + 60 + size], words, depth)
        at += 60 + size + size % 2


def rpm_header(data: bytes, at: int) -> tuple[dict[int, list], int]:
    """The strings and 16-bit numbers of an rpm header by tag, and where the header ends."""
    if data[at:at + 4] != b"\x8e\xad\xe8\x01":
        raise CannotRead("an rpm header is not where it must be")
    count, size = struct.unpack_from(">II", data, at + 8)
    store = at + 16 + 16 * count
    tags: dict[int, list] = {}
    for i in range(count):
        tag, kind, offset, n = struct.unpack_from(">IIII", data, at + 16 + 16 * i)
        pos = store + offset
        if kind == 3:
            tags[tag] = list(struct.unpack_from(f">{n}H", data, pos))
        elif kind in (6, 8, 9):
            tags[tag] = []
            for _ in range(n):
                end = data.index(b"\x00", pos)
                tags[tag].append(data[pos:end].decode("utf-8", "replace"))
                pos = end + 1
    return tags, store + size


def scan_rpm(member: str, data: bytes, words, depth: int) -> Iterator[Hit]:
    _signature, end = rpm_header(data, 96)
    tags, payload = rpm_header(data, end + -end % 8)
    head = f"{member}(header)"
    yield from scan_bytes(head, data[96:payload], words)
    yield from scan_owner(head, (), tuple(tags.get(1039, []) + tags.get(1040, [])))
    if any(h not in ("", "localhost") for h in tags.get(1007, [])):
        yield Hit(head, 0, "the name of the machine that built it")
    body = data[payload:]
    for magic, read in COMPRESSED:
        if body.startswith(magic):
            body = read(body)
            break
    at, n = 0, 0
    while True:  # the payload: a cpio archive
        if body[at:at + 6] not in (b"070701", b"070702"):
            raise CannotRead("the rpm's files are packed in a way this does not know")
        fields = [int(body[at + 6 + 8 * i:at + 14 + 8 * i], 16) for i in range(13)]
        mode, uid, gid, size, length = fields[1], fields[2], fields[3], fields[6], fields[11]
        raw = body[at + 110:at + 109 + length].decode("utf-8", "replace") + "/" * stat.S_ISDIR(mode)
        start = at + 110 + length
        start += -start % 4
        if raw == "TRAILER!!!":
            return
        n += 1
        name = called(member, raw, n, words)
        yield from scan_name(name, raw, words)
        yield from scan_owner(name, (uid, gid))
        if stat.S_ISLNK(mode):
            yield from scan_name(name, body[start:start + size].decode("utf-8", "surrogateescape") + "/", words)
        else:
            yield from scan_mode(name, mode)
        yield from scan_any(name, body[start:start + size], words, depth)
        at = start + size
        at += -at % 4


def scan_any(member: str, data: bytes, words: tuple[bytes, ...] = (), depth: int = 0) -> Iterator[Hit]:
    if depth > DEPTH_MAX:
        raise CannotRead(f"{member}: archives in archives, more than {DEPTH_MAX} deep")
    try:
        for magic, scan in ((b"PK\x03\x04", scan_zip), (b"PK\x05\x06", scan_zip), (b"!<arch>\n", scan_ar), (b"\xed\xab\xee\xdb", scan_rpm)):
            if data.startswith(magic):
                yield from scan(member, data, words, depth + 1)
                return
        if data[257:262] == b"ustar":
            yield from scan_tar(member, data, words, depth + 1)
            return
        for magic, read in COMPRESSED:
            if data.startswith(magic):
                if magic == b"\x1f\x8b":
                    yield from scan_bytes(f"{member}(gzip header)", gzip_name(data), words)
                yield from scan_any(member, read(data), words, depth + 1)
                return
    except (OSError, EOFError, ValueError, IndexError, RuntimeError, NotImplementedError, struct.error, zlib.error, lzma.LZMAError, tarfile.TarError, zipfile.BadZipFile) as e:
        raise CannotRead(f"{member or 'the file'} could not be opened: {type(e).__name__}") from e
    yield from scan_bytes(member, data, words)


IS = {".zip": b"PK", ".apk": b"PK", ".gz": b"\x1f\x8b", ".tgz": b"\x1f\x8b", ".deb": b"!<arch>\n", ".rpm": b"\xed\xab\xee\xdb"}


def scan_pack(path: str, words: tuple[bytes, ...] = ()) -> list[Hit]:
    with open(path, "rb") as fh:
        data = fh.read()
    end = os.path.splitext(path)[1].lower()
    if not data.startswith(IS.get(end, b"")):
        raise CannotRead(f"it is not a {end} file")
    return list(scan_any("", data, words))


def lines(path: str, hits: list[Hit]) -> list[str]:
    return [f"{os.path.basename(path)}:{h.member}:{h.offset}:{h.kind}" for h in hits]


def word_list(path: str | None = None) -> tuple[bytes, ...]:
    """The owner's private words: of the file at path (--words), else of the one SHEAR_PACK_WORDS
    names. It prints which it was, and never a word or the file's name. A list that is named and
    cannot be read, or holds no word, ends the check: it is not the same as none."""
    path = path or os.environ.get(WORDS_ENV)
    if not path:
        print(f"NOTE words: no private word list given (--words or {WORDS_ENV}): only the built-in patterns are looked for")
        return ()
    try:
        with open(path, "rb") as fh:
            words = tuple(w.strip() for w in fh.read().removeprefix(b"\xef\xbb\xbf").splitlines() if w.strip())
    except OSError as e:
        sys.exit(f"the private word list could not be read: {type(e).__name__}")
    if not words:
        sys.exit("the private word list holds no word")
    print(f"NOTE words: {len(words)} of a private list are looked for too")
    return words


def problems(path: str, words: tuple[bytes, ...], most: int = 20) -> list[str]:
    """What a check says of a pack: its first finds, or that it could not be read; [] is a clean pack.
    words: what word_list() gave."""
    try:
        said = lines(path, scan_pack(path, words))
    except CannotRead as e:
        return [f"{os.path.basename(path)}: NOT READ: {e}"]
    return said[:most] + ([f"and {len(said) - most} more (pack_scan.py lists them)"] if len(said) > most else [])


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="What a pack carries of the machine that built it")
    parser.add_argument("pack", nargs="+")
    parser.add_argument("--words", help=f"a file of more words to look for, one a line (or {WORDS_ENV})")
    args = parser.parse_args(argv)
    words = word_list(args.words)
    code = 0
    for pack in args.pack:
        try:
            hits = scan_pack(pack, words)
        except (OSError, CannotRead) as e:
            print(f"pack_scan: {os.path.basename(pack)}: NOT READ: {e}", file=sys.stderr)
            code = 2
            continue
        for line in lines(pack, hits):
            print(line)
        print(f"{os.path.basename(pack)}: {len(hits)} found")
        if hits and code == 0:
            code = 1
    return code


if __name__ == "__main__":
    raise SystemExit(main())
