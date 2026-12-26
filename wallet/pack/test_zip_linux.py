#!/usr/bin/env python3
"""Checks for the Linux wallet zip (zip_linux.py) on a made-up bundle. No Flutter build.

    python3 wallet/pack/test_zip_linux.py

Work files go under SHEAR_PACK_WORK when it is set, else beside this file; never the
system's temporary folder.
"""
import contextlib
import hashlib
import io
import os
import re
import shutil
import stat
import struct
import sys
import unittest
import unittest.mock
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import zip_linux  # noqa: E402

WORK = Path(os.environ.get("SHEAR_PACK_WORK") or HERE) / f".zip-linux-test-{os.getpid()}"


def elf(*versions, needed=()):
    """An ELF file of a header, a dynamic section that asks for these libraries, and these glibc
    version names, as a string table holds them."""
    names = b"\0" + b"".join(n.encode() + b"\0" for n in needed)
    at, dynamic = 1, b""
    for n in needed:
        dynamic += struct.pack("<qQ", 1, at)
        at += len(n) + 1
    start = 64 + 2 * 56
    strings = start + len(dynamic) + 32
    dynamic += struct.pack("<qQqQ", 5, strings, 0, 0)
    size = strings + len(names)
    head = b"\x7fELF\x02\x01\x01" + bytes(9) + struct.pack("<HHIQQQIHHHHHH", 3, 62, 1, 0, 64, 0, 0, 64, 56, 2, 64, 0, 0)
    head += struct.pack("<II6Q", 1, 4, 0, 0, 0, size, size, 4096)
    head += struct.pack("<II6Q", 2, 4, start, start, start, len(dynamic), len(dynamic), 8)
    return head + dynamic + names + b"".join(b"\0GLIBC_" + v.encode() + b"\0" for v in versions)


PLUGIN = "lib/libflutter_secure_storage_linux_plugin.so"
SODIUM = "lib/libsodium.so.23"
SODIUM_BODY = elf("2.33", needed=("libc.so.6", "ld-linux-x86-64.so.2")) + b"\x001.0.18\x00"
FILES = {name: b"made-up " + name.encode() for name in zip_linux.NEEDED}
# As numbers: 2.4 < 2.34 < 2.38.
FILES["shear_wallet"] = elf("2.4", "2.34", needed=("libflutter_linux_gtk.so", "libflutter_secure_storage_linux_plugin.so", "libgtk-3.so.0", "libglib-2.0.so.0", "libc.so.6"))
FILES["lib/libshear_v3.so"] = elf("2.38", "2.17", needed=("libm.so.6", "libc.so.6"))
FILES[PLUGIN] = elf("2.4", needed=("libflutter_linux_gtk.so", "libsecret-1.so.0", "libc.so.6"))
FILES[SODIUM] = SODIUM_BODY
FILES["lib/licenses/libsodium.so.23/copyright"] = b"ISC\n"
FILES["RUNTIME-VERSIONS.txt"] = b"libsodium 1.0.18\n"
FILES["data/flutter_assets/version.json"] = b"{}"
FILES["data/icudtl.dat"] = b"icu"

# A bundle whose packer adds the licence and the versions of its libsodium itself.
BARE = {"leave_out": ("lib/licenses/libsodium.so.23/copyright", "RUNTIME-VERSIONS.txt")}


def bundle(leave_out=(), no_run_bit=(), more=None):
    root = WORK / "bundle"
    shutil.rmtree(root, ignore_errors=True)
    for name, body in {**FILES, **(more or {})}.items():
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

    def test_the_arch_package_takes_the_zip_of_the_release_tag_and_names_what_the_wallet_loads(self):
        _, arch = zip_linux.pack(bundle(), str(WORK / "dist"), "9.99")
        with zipfile.ZipFile(arch) as z:
            text = z.read("PKGBUILD").decode("utf-8")
        pkgver = re.search(r"^pkgver=(\S+)$", text, re.M).group(1)
        release = re.search(r"^_release=(\S+)$", text, re.M).group(1)
        source = re.search(r'^source=\("(.+)"\)$', text, re.M).group(1).replace("${pkgver}", pkgver).replace("${_release}", release)
        # The release tag is v and the name of the release the wallet shows (kWalletRelease): the packs of
        # a later release of the same pin have the same file names, and only the tag tells them apart.
        main = (HERE.parent / "lib" / "main.dart").read_text(encoding="utf-8")
        shown = re.search(r"^const kWalletRelease = '(\d+\.\d+\.\d+)';$", main, re.M).group(1)
        self.assertEqual(release, shown)
        self.assertTrue(shown.startswith(pkgver + "."))
        self.assertEqual(source, f"https://git.shear.digital/russell/SHEAR/releases/download/v{shown}/shear-wallet-{pkgver}-linux.zip")
        # A package of the same pkgver as the one before is an update only with a higher pkgrel.
        self.assertEqual(int(re.search(r"^pkgrel=(\d+)$", text, re.M).group(1)), int(shown.split(".")[2]))
        depends = re.search(r"^depends=\((.*)\)$", text, re.M).group(1).split()
        self.assertEqual(depends, ["'gtk3'", "'libsecret'", "'glibc>=2.38'"])

    def test_the_arch_package_names_the_sum_of_the_linux_zip(self):
        linux, arch = zip_linux.pack(bundle(), str(WORK / "dist"), "9.99")
        with zipfile.ZipFile(arch) as z:
            text = z.read("PKGBUILD").decode("utf-8")
            self.assertEqual((z.getinfo("PKGBUILD").external_attr >> 16) & 0o777, 0o644)
        self.assertEqual(re.search(r"^sha256sums=\('(.*)'\)$", text, re.M).group(1), hashlib.sha256(Path(linux).read_bytes()).hexdigest())
        self.assertNotRegex(text, r"SKIP|@[A-Z0-9_]+@")

    def test_a_pkgbuild_that_would_keep_no_sum_or_no_glibc_is_refused(self):
        source = Path(zip_linux.ARCH_PKGBUILD).read_text(encoding="utf-8")
        for old, new in (("@LINUX_ZIP_SHA256@", "SKIP"), ("@GLIBC@", "2.4"), ("pkgrel=2", "pkgrel=@REL@")):
            self.assertIn(old, source)
            WORK.mkdir(parents=True, exist_ok=True)
            other = WORK / "PKGBUILD"
            other.write_text(source.replace(old, new), encoding="utf-8")
            with self.assertRaises(SystemExit) as refused:
                zip_linux.pack(bundle(), str(WORK / "dist"), "9.99", pkgbuild=str(other))
            self.assertIn("PKGBUILD", str(refused.exception))
            self.assertFalse(any((WORK / "dist").iterdir()), "no zip is left")

    def test_the_zips_say_what_the_wallet_needs(self):
        for path in zip_linux.pack(bundle(), str(WORK / "dist"), "9.99"):
            with zipfile.ZipFile(path) as z:
                text = z.read("NEEDS.txt").decode("utf-8")
            self.assertIn("glibc 2.38 or newer", text)
            self.assertIn("GTK 3", text)
            self.assertIn("libsecret", text)

    def test_the_fedora_zip_is_the_linux_one_with_what_the_builder_adds(self):
        licence = WORK / "copyright"
        licence.write_text("licence\n", encoding="utf-8")
        extra = {"members": [(str(licence), "lib/licenses/libsodium.so.23/copyright")], "texts": {"RUNTIME-VERSIONS.txt": "libsodium 1\n"}}
        three = zip_linux.pack(bundle(**BARE), str(WORK / "dist"), "9.99", flavors=("linux", "archlinux", "fedora"), **extra)
        self.assertEqual([os.path.basename(p) for p in three], [f"shear-wallet-9.99-{f}.zip" for f in ("linux", "archlinux", "fedora")])
        shutil.rmtree(WORK / "dist")
        alone = zip_linux.pack(bundle(**BARE), str(WORK / "dist"), "9.99", flavors=("fedora",), **extra)
        self.assertEqual([p.name for p in (WORK / "dist").iterdir()], ["shear-wallet-9.99-fedora.zip"])
        with zipfile.ZipFile(alone[0]) as z:
            self.assertIn("glibc 2.38 or newer", z.read("NEEDS.txt").decode("utf-8"))
            self.assertEqual(z.read("lib/licenses/libsodium.so.23/copyright"), licence.read_bytes())
            self.assertEqual(z.read("RUNTIME-VERSIONS.txt"), b"libsodium 1\n")
            self.assertNotIn("PKGBUILD", z.namelist())
            self.assertEqual(len(z.namelist()), len(set(z.namelist())), "no file twice")

    def test_a_flavor_this_does_not_make_is_refused(self):
        for flavors in ((), ("suse",), ("archlinux",), ("archlinux", "linux")):
            with self.assertRaises(SystemExit):
                zip_linux.pack(bundle(), str(WORK / "dist"), "9.99", flavors=flavors)
            self.assertFalse((WORK / "dist").exists() and any((WORK / "dist").iterdir()), str(flavors))

    def test_a_bundle_that_names_no_glibc_is_refused(self):
        root = bundle()
        for name in ("shear_wallet", "lib/libshear_v3.so", PLUGIN, SODIUM):
            (Path(root) / name).write_bytes(elf())
            (Path(root) / name).chmod(0o755)
        with self.assertRaises(SystemExit) as refused:
            zip_linux.pack(root, str(WORK / "dist"), "9.99")
        self.assertIn("glibc", str(refused.exception))
        self.assertFalse((WORK / "dist").exists() and any((WORK / "dist").iterdir()))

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

    def refused(self, **what):
        """What pack() says when it refuses this bundle. No zip may be left."""
        with self.assertRaises(SystemExit) as refused:
            zip_linux.pack(bundle(**what), str(WORK / "dist"), "9.99")
        if (WORK / "dist").exists():
            self.assertEqual(list((WORK / "dist").iterdir()), [], "no zip is left")
        return str(refused.exception)

    def test_a_library_that_is_neither_in_the_bundle_nor_a_named_system_one_is_refused(self):
        said = self.refused(more={"lib/libshear_v3.so": elf("2.38", needed=("libc.so.6", "libfoo.so.1"))})
        self.assertIn("lib/libshear_v3.so needs libfoo.so.1", said)
        # A library of the bundle that is gone is as missing as one that never was there.
        self.assertIn("shear_wallet needs libflutter_secure_storage_linux_plugin.so", self.refused(leave_out=(PLUGIN,)))

    def test_a_bundle_without_libsodium_is_refused(self):
        self.assertIn("libsodium", self.refused(leave_out=(SODIUM,)))
        # A file of that name that is no library is none.
        self.assertIn("libsodium", self.refused(more={SODIUM: b"text"}))
        self.assertIn("licence", self.refused(leave_out=("lib/licenses/libsodium.so.23/copyright",)))
        self.assertIn("RUNTIME-VERSIONS.txt", self.refused(leave_out=("RUNTIME-VERSIONS.txt",)))

    def needs(self, **what):
        with zipfile.ZipFile(zip_linux.pack(bundle(**what), str(WORK / "dist"), "9.99")[0]) as z:
            return z.read("NEEDS.txt").decode("utf-8")

    def test_the_zip_names_the_system_libraries_its_own_files_ask_for(self):
        text = self.needs()
        self.assertRegex(text, r"(?m)^  - GTK 3, with what it brings \(libglib-2\.0\.so\.0, libgtk-3\.so\.0\)$")
        self.assertRegex(text, r"(?m)^  - libsecret \(libsecret-1\.so\.0\)$")
        self.assertNotIn("libflutter", text)
        self.assertNotIn("libpango", text)
        self.assertIn("libpango-1.0.so.0", self.needs(more={"lib/libshear_v3.so": elf("2.38", needed=("libpango-1.0.so.0",))}))

    def test_the_release_command_puts_the_systems_libsodium_in(self):
        system = WORK / "system"
        system.mkdir(parents=True, exist_ok=True)
        bare = dict(leave_out=(SODIUM, *BARE["leave_out"]))
        args = ["--pin", "9.99", "--dist", str(WORK / "dist")]
        with unittest.mock.patch.object(zip_linux, "SODIUM_DIRS", (str(system),), create=True):
            with self.assertRaises(SystemExit) as refused:
                zip_linux.main(args + ["--bundle", bundle(**bare)])
            self.assertIn("libsodium", str(refused.exception))
            (system / "libsodium.so.23").write_bytes(SODIUM_BODY)
            self.assertEqual(zip_linux.main(args + ["--bundle", bundle(**bare)]), 0)
        for flavor in ("linux", "archlinux"):
            with zipfile.ZipFile(WORK / "dist" / f"shear-wallet-9.99-{flavor}.zip") as z:
                self.assertEqual(z.read(SODIUM), SODIUM_BODY)
                self.assertIn("1.0.18", z.read("RUNTIME-VERSIONS.txt").decode("utf-8"))
                self.assertTrue(any(n.startswith("lib/licenses/libsodium.so.23/") for n in z.namelist()))
        workflow = (HERE.parent.parent / ".github" / "workflows" / "wallet-release.yml").read_text(encoding="utf-8")
        self.assertRegex(workflow, r"apt-get install -y clang .*\blibsodium-dev\b")

    def test_a_bundle_that_names_a_folder_of_the_build_machine_is_refused(self):
        for name, more, kind in (
            ("lib/libshear_v3.so", FILES["lib/libshear_v3.so"] + b"/home/builder/src", "a home folder"),
            ("lib/libapp.so", b"file:///C:/Users/builder/src", "a home folder"),
            ("data/x.bin", "C:\\Users\\builder\\src".encode("utf-16-le"), "a home folder"),
            ("data/key.properties", b"x", "a file that holds secrets, by its name"),
        ):
            said = self.refused(more={name: more})
            self.assertRegex(said, rf"shear-wallet-9\.99-linux\.zip:{re.escape(name)}:\d+:{kind}")
            self.assertNotIn("builder", said)

    def test_a_private_list_of_words_is_looked_for_and_a_run_without_one_says_so(self):
        more = {"data/x.bin": b"D:/made-up-workspace/one"}
        listed = WORK / "words.txt"
        listed.write_text("Made-Up-Workspace\n", encoding="utf-8")
        args = ["--pin", "9.99", "--dist", str(WORK / "dist"), "--bundle"]
        with unittest.mock.patch.dict(os.environ), unittest.mock.patch.object(zip_linux, "add_libsodium", lambda _bundle: ([], {})):
            os.environ.pop("SHEAR_PACK_WORDS", None)
            with contextlib.redirect_stdout(io.StringIO()) as said:
                self.assertEqual(zip_linux.main(args + [bundle(more=more)]), 0)
            self.assertIn("NOTE words: no private word list given", said.getvalue())
            with self.assertRaises(SystemExit) as refused:
                zip_linux.main(args + [bundle(more=more), "--words", str(listed)])
            self.assertRegex(str(refused.exception), r"data/x\.bin:\d+:word 1 of the list")
            # The other Linux packers call pack() and check_zip(), which read the variable.
            os.environ["SHEAR_PACK_WORDS"] = str(listed)
            self.assertRegex(self.refused(more=more), r"data/x\.bin:\d+:word 1 of the list")

    def test_the_arch_zip_that_names_another_linux_zip_is_refused(self):
        linux, arch = zip_linux.pack(bundle(), str(WORK / "dist"), "9.99")
        zip_linux.check_zip(arch, zip_linux.REPO, linux)
        with open(linux, "ab") as fh:
            fh.write(b"\0")
        with self.assertRaises(SystemExit) as refused:
            zip_linux.check_zip(arch, zip_linux.REPO, linux)
        self.assertIn("PKGBUILD names another sum", str(refused.exception))

    def test_the_pin_is_a_plain_name(self):
        for pin in ("", "a/b", "a b", "..\\x"):
            with self.assertRaises(SystemExit):
                zip_linux.main(["--pin", pin, "--bundle", bundle(), "--dist", str(WORK / "dist")])

    def test_the_release_workflow_packs_with_this_script(self):
        text = (HERE.parent.parent / ".github" / "workflows" / "wallet-release.yml").read_text(encoding="utf-8")
        self.assertIn('python3 wallet/pack/zip_linux.py --pin "$PIN"\n', text)
        self.assertNotIn("def add_tree(z, root):", text, "the workflow packs nothing by itself")
        self.assertIn("python3 wallet/pack/test_zip_linux.py\n", text)

    def test_the_other_linux_packers_write_every_zip_with_this_script(self):
        repo = HERE.parent.parent
        for path, flavors in (
            (repo / ".github" / "workflows" / "wallet-linux.yml", ('flavors=("linux", "archlinux", "fedora")',)),
            (HERE / "pack_linux_de.sh", ('("fedora",)', '("linux", "archlinux")')),
        ):
            text = path.read_text(encoding="utf-8")
            self.assertEqual(text.count("zip_linux.pack("), 1, path.name)
            for flavor in flavors:
                self.assertIn(flavor, text, path.name)
            # It writes no zip, and copies none, by itself.
            self.assertNotRegex(text, r"""ZipFile\([^)]*["'][wax]["']|ZIP_DEFLATED|\.write(str)?\((src|p|pkgbuild)\b|\.writestr\(|def add_tree|copyfile\(|make_archive|\bzip -""", path.name)


if __name__ == "__main__":
    unittest.main()
