#!/usr/bin/env python3
"""Checks for the Windows wallet zip (zip_windows.py) on a made-up bundle. No Flutter build.

    python3 wallet/pack/test_zip_windows.py

Work files go under SHEAR_PACK_WORK when it is set, else beside this file; never the
system's temporary folder.
"""
import contextlib
import io
import os
import random
import re
import shutil
import sys
import unittest
import unittest.mock
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import zip_windows  # noqa: E402

WORK = Path(os.environ.get("SHEAR_PACK_WORK") or HERE) / f".zip-windows-test-{os.getpid()}"


class ZipWindowsTest(unittest.TestCase):
    def setUp(self):
        shutil.rmtree(WORK, ignore_errors=True)
        version, _build = zip_windows.pubspec_version()
        self.files = {
            zip_windows.EXE_NAME: b"MZ " + version.encode("utf-16-le"),
            "libsodium.dll": b"MZ \x001.0.22\x00",
            # (A release is never this small: the packer refuses a zip under a megabyte.)
            "flutter_windows.dll": b"MZ" + random.Random(1).randbytes(1_100_000),
            "data/flutter_assets/x.json": b"{}",
            **{name: b"MZ" for name in zip_windows.QR_BINS},
        }

    def tearDown(self):
        shutil.rmtree(WORK, ignore_errors=True)

    def pack(self, **more):
        for name, body in {**self.files, **more.get("more", {})}.items():
            path = WORK / "bundle" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(body)
        with unittest.mock.patch.multiple(zip_windows, BUNDLE=str(WORK / "bundle"), DIST=str(WORK / "dist")), \
                unittest.mock.patch.object(zip_windows.release_notices, "assert_no_mingw_runtime"), \
                contextlib.redirect_stdout(io.StringIO()) as self.said:
            return zip_windows.main(more.get("flags", []))

    def test_a_clean_bundle_is_packed(self):
        self.assertEqual(self.pack(more={"data/app.so": b"S:/wallet/lib/main.dart"}), 0)
        self.assertEqual([p.name for p in (WORK / "dist").iterdir()], [zip_windows.OUT_NAME])

    def test_a_bundle_that_names_a_folder_of_the_build_machine_is_refused_and_no_zip_is_left(self):
        for name, body, kind in (
            ("data/app.so", b"file:///C:/Users/builder/src", "a home folder"),
            ("local_auth_windows_plugin.dll", "C:\\Users\\builder\\src".encode("utf-16-le"), "a home folder"),
            ("shear_admit.dll", b"/root/.cargo/registry/src", "root's home folder"),
            ("data/release.jks", b"x", "a file that holds secrets, by its name"),
        ):
            with self.subTest(name):
                shutil.rmtree(WORK, ignore_errors=True)
                with self.assertRaises(SystemExit) as refused:
                    self.pack(more={name: body})
                self.assertRegex(str(refused.exception), rf"{re.escape(zip_windows.OUT_NAME)}:{re.escape(name)}:\d+:{kind}")
                self.assertNotIn("builder", str(refused.exception))
                self.assertEqual(list((WORK / "dist").iterdir()), [])

    def test_a_private_list_of_words_is_looked_for_and_a_run_without_one_says_so(self):
        more = {"data/app.so": b"D:/made-up-workspace/one"}
        with unittest.mock.patch.dict(os.environ):
            os.environ.pop("SHEAR_PACK_WORDS", None)
            self.assertEqual(self.pack(more=more), 0)
            self.assertIn("NOTE words: no private word list given", self.said.getvalue())
            listed = WORK / "words.txt"
            listed.write_text("Made-Up-Workspace\n", encoding="utf-8")
            os.environ["SHEAR_PACK_WORDS"] = str(listed)
            with self.assertRaises(SystemExit) as refused:
                self.pack(more=more)
            self.assertRegex(str(refused.exception), r"data/app\.so:\d+:word 1 of the list")
            self.assertEqual(list((WORK / "dist").iterdir()), [])
            del os.environ["SHEAR_PACK_WORDS"]
            with self.assertRaises(SystemExit) as refused:
                self.pack(more=more, flags=["--words", str(listed)])
            self.assertRegex(str(refused.exception), r"data/app\.so:\d+:word 1 of the list")


if __name__ == "__main__":
    unittest.main()
