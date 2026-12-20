#!/usr/bin/env python3
"""Cheap checks for the Windows libsodium gate. No build."""
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from check_libsodium_bundled import missing


def _zip(names):
    handle = tempfile.NamedTemporaryFile(suffix=".zip", delete=False)
    handle.close()
    path = Path(handle.name)
    with zipfile.ZipFile(path, "w") as z:
        for name in names:
            z.writestr(name, b"x")
    return path


def _folder(test, names):
    d = tempfile.TemporaryDirectory()
    test.addCleanup(d.cleanup)
    root = Path(d.name)
    for name in names:
        p = root / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(b"x")
    return root


SHIPPED = ["shear_wallet.exe", "shear_admit.dll", "shear_v3.dll", "flutter_windows.dll"]


class BundleTest(unittest.TestCase):
    def test_zip_with_the_dll_beside_the_exe_passes(self):
        path = _zip(SHIPPED + ["libsodium.dll"])
        self.addCleanup(path.unlink)
        self.assertEqual(missing(path), [])

    def test_zip_without_the_dll_is_refused(self):
        path = _zip(SHIPPED)
        self.addCleanup(path.unlink)
        self.assertEqual(missing(path), ["libsodium.dll beside shear_wallet.exe"])

    def test_dll_in_another_folder_is_refused(self):
        # The wallet opens it only by full path beside the executable.
        path = _zip(SHIPPED + ["lib/libsodium.dll"])
        self.addCleanup(path.unlink)
        self.assertEqual(missing(path), ["libsodium.dll beside shear_wallet.exe"])

    def test_zip_with_a_top_folder(self):
        path = _zip(["Shear Wallet/" + n for n in SHIPPED])
        self.addCleanup(path.unlink)
        self.assertEqual(missing(path), ["Shear Wallet/libsodium.dll beside Shear Wallet/shear_wallet.exe"])

    def test_runner_folder(self):
        self.assertEqual(missing(_folder(self, SHIPPED + ["libsodium.dll"])), [])
        self.assertEqual(missing(_folder(self, SHIPPED)), ["libsodium.dll beside shear_wallet.exe"])

    def test_not_a_windows_build(self):
        path = _zip(["lib/libshear_v3.so"])
        self.addCleanup(path.unlink)
        self.assertEqual(missing(path), ["shear_wallet.exe (not a Windows wallet build)"])


if __name__ == "__main__":
    unittest.main()
