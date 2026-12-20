#!/usr/bin/env python3
"""Checks for the Linux wallet zip (zip_linux.py) on a made-up bundle. No Flutter build.

    python3 wallet/pack/test_zip_linux.py

Work files go under SHEAR_PACK_WORK when it is set, else beside this file; never the
system's temporary folder.
"""
import os
import shutil
import stat
import sys
import unittest
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import zip_linux  # noqa: E402

WORK = Path(os.environ.get("SHEAR_PACK_WORK") or HERE) / f".zip-linux-test-{os.getpid()}"
# No file here is a real ELF file, so nothing is asked of readelf.
FILES = {name: b"made-up " + name.encode() for name in zip_linux.NEEDED}
FILES["data/flutter_assets/version.json"] = b"{}"
FILES["data/icudtl.dat"] = b"icu"


def bundle(leave_out=(), no_run_bit=()):
    root = WORK / "bundle"
    shutil.rmtree(root, ignore_errors=True)
    for name, body in FILES.items():
        if name in leave_out:
            continue
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(body)
        runs = name in zip_linux.RUNS and name not in no_run_bit
        path.chmod(0o755 if runs else 0o644)
    return str(root)


class ZipLinuxTest(unittest.TestCase):
    def setUp(self):
        WORK.mkdir(parents=True, exist_ok=True)
        self.old_tmp = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = str(WORK)

    def tearDown(self):
        if self.old_tmp is None:
            os.environ.pop("TMPDIR", None)
        else:
            os.environ["TMPDIR"] = self.old_tmp
        shutil.rmtree(WORK, ignore_errors=True)

    def test_the_two_zips_hold_the_whole_wallet_and_what_runs_may_run(self):
        linux, arch = zip_linux.pack(bundle(), str(WORK / "dist"), "9.99")
        self.assertEqual([os.path.basename(linux), os.path.basename(arch)], ["shear-wallet-9.99-linux.zip", "shear-wallet-9.99-archlinux.zip"])
        for path in (linux, arch):
            with zipfile.ZipFile(path) as z:
                infos = {i.filename: i for i in z.infolist()}
                for name, body in FILES.items():
                    self.assertEqual(z.read(name), body, name)
            for name in ("shear_wallet", "lib/shear-qr-binius-spend"):
                self.assertTrue((infos[name].external_attr >> 16) & stat.S_IXUSR, name)
            self.assertFalse((infos["lib/libshear_qr_wallet.so"].external_attr >> 16) & stat.S_IXUSR)
            self.assertIn("THIRD_PARTY_NOTICES.txt", infos)
            self.assertIn("LICENSE", infos)
            self.assertEqual("PKGBUILD" in infos, path == arch)
            self.assertFalse(any("miner" in n.lower() for n in infos))

    def test_a_bundle_without_a_file_the_wallet_opens_is_refused(self):
        for name in zip_linux.NEEDED:
            with self.assertRaises(SystemExit) as refused:
                zip_linux.pack(bundle(leave_out=(name,)), str(WORK / "dist"), "9.99")
            said = str(refused.exception)
            self.assertIn("missing ", said)
            self.assertIn(name.split("/")[-1], said)
            self.assertEqual("build-desktop-natives.sh" in said, "qr" in name, said)
            self.assertFalse((WORK / "dist").exists() and any((WORK / "dist").iterdir()), "no zip is left of a refused bundle")

    def test_a_runner_or_prover_that_may_not_run_is_refused(self):
        for name in zip_linux.RUNS:
            with self.assertRaises(SystemExit) as refused:
                zip_linux.pack(bundle(no_run_bit=(name,)), str(WORK / "dist"), "9.99")
            self.assertIn("no run bit", str(refused.exception))

    def test_a_zip_that_lost_a_file_or_a_run_bit_is_refused(self):
        linux, _ = zip_linux.pack(bundle(), str(WORK / "dist"), "9.99")
        for drop, strip in (("lib/shear-qr-binius-spend", None), (None, "shear_wallet")):
            other = str(WORK / "other.zip")
            with zipfile.ZipFile(linux) as src, zipfile.ZipFile(other, "w") as dst:
                for info in src.infolist():
                    if info.filename == drop:
                        continue
                    if info.filename == strip:
                        info.external_attr = 0o100644 << 16
                    dst.writestr(info, src.read(info.filename))
            with self.assertRaises(SystemExit) as refused:
                zip_linux.check_zip(other, zip_linux.REPO)
            self.assertIn("lacks lib/shear-qr-binius-spend" if drop else "shear_wallet has no run bit", str(refused.exception))

    def test_the_pin_is_a_plain_name(self):
        for pin in ("", "a/b", "a b", "..\\x"):
            with self.assertRaises(SystemExit):
                zip_linux.main(["--pin", pin, "--bundle", bundle(), "--dist", str(WORK / "dist")])

    def test_the_release_workflow_packs_with_this_script(self):
        text = (HERE.parent.parent / ".github" / "workflows" / "wallet-release.yml").read_text(encoding="utf-8")
        self.assertIn('python3 wallet/pack/zip_linux.py --pin "$PIN"\n', text)
        self.assertNotIn("def add_tree(z, root):", text, "the workflow packs nothing by itself")
        self.assertIn("python3 wallet/pack/test_zip_linux.py\n", text)


if __name__ == "__main__":
    unittest.main()
