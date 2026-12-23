#!/usr/bin/env python3
"""The lowest glibc a folder of built files runs on, read from the files themselves."""
from __future__ import annotations

import os
import re

GLIBC_VERSION = re.compile(rb"GLIBC_(\d+)\.(\d+)(?:\.(\d+))?")


def glibc_floor(root: str) -> tuple[int, ...] | None:
    """The highest glibc symbol version named in any ELF file under root, as numbers; None if none is.

    A program that needs a symbol version carries its name ("GLIBC_2.39") as plain text in its
    dynamic string table, and the loader refuses the program on a glibc without it. So no
    version the files need is higher than the highest one found anywhere in their bytes: the
    answer can be too high (a name in a file that is only data), never too low. One name has no
    number: a file linked with packed relocations asks for GLIBC_ABI_DT_RELR, which came in 2.36.
    """
    found = []
    for dirpath, _dirs, files in os.walk(root):
        for fn in files:
            with open(os.path.join(dirpath, fn), "rb") as fh:
                if fh.read(4) != b"\x7fELF":
                    continue
                body = fh.read()
            for m in GLIBC_VERSION.finditer(body):
                found.append(tuple(int(n) for n in m.groups() if n is not None))
            if b"GLIBC_ABI_DT_RELR" in body:
                found.append((2, 36))
    return max(found) if found else None


def version_text(version: tuple[int, ...]) -> str:
    return ".".join(str(n) for n in version)
