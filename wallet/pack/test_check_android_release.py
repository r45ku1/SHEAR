#!/usr/bin/env python3
"""Decision tests for the release APK gate. The live APK run is separate."""
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import unittest
import zipfile

from check_android_release import gate, libsodium_errors, normalize_sha256

PIN = "BE:4A:F2:81:B6:D5:F6:12:02:55:E9:19:F3:AD:43:B6:90:36:B3:8C:4A:F0:12:15:4B:A7:D2:01:5F:E3:C6:65"
BADGING = """package: name='com.shear.shear_wallet' versionCode='93' versionName='0.68.0'
native-code: 'arm64-v8a'
"""
CERTS = "Signer #1 certificate SHA-256 digest: " + PIN.replace(":", "").lower() + "\n"


class GateTest(unittest.TestCase):
    def test_pin_normalizes_colons(self):
        self.assertEqual(normalize_sha256(PIN), normalize_sha256(PIN.replace(":", "")))
        self.assertEqual(len(normalize_sha256(PIN)), 64)

    def test_matching_arm64_release_passes(self):
        errors, info = gate("ignored.apk", PIN, BADGING, CERTS)
        self.assertEqual(errors, [])
        self.assertEqual(info["versionCode"], 93)
        self.assertEqual(info["package"], "com.shear.shear_wallet")

    def test_wrong_cert_is_refused(self):
        errors, _info = gate("ignored.apk", "aa" * 32, BADGING, CERTS)
        self.assertTrue(any("SHA-256" in err for err in errors))

    def test_debug_signer_is_refused(self):
        errors, _info = gate("ignored.apk", PIN, BADGING, CERTS + "CN=Android Debug\n")
        self.assertTrue(any("debug" in err for err in errors))

    def test_old_version_code_is_refused(self):
        old = BADGING.replace("versionCode='93'", "versionCode='92'")
        errors, _info = gate("ignored.apk", PIN, old, CERTS)
        self.assertTrue(any("versionCode" in err for err in errors))

    def test_default_build_number_49_is_refused(self):
        old = BADGING.replace("versionCode='93'", "versionCode='49'")
        errors, _info = gate("ignored.apk", PIN, old, CERTS)
        self.assertTrue(any("not above 92" in err for err in errors))

    def test_an_abi_the_wallet_does_not_ship_is_refused(self):
        # The build file ships arm64-v8a alone: the prover and the wallet
        # libraries exist for no other ABI, so a package that claims another
        # one would start there without them.
        for line in ("native-code: 'armeabi-v7a' 'arm64-v8a' 'x86_64'",
                     "native-code: 'arm64-v8a' 'x86_64'",
                     "native-code: 'x86_64'"):
            other = BADGING.replace("native-code: 'arm64-v8a'", line)
            errors, _info = gate("ignored.apk", PIN, other, CERTS)
            self.assertTrue(any("native ABIs" in err for err in errors), line)

    def test_no_native_code_line_is_refused(self):
        none = BADGING.replace("native-code: 'arm64-v8a'\n", "")
        errors, _info = gate("ignored.apk", PIN, none, CERTS)
        self.assertTrue(any("native ABIs" in err for err in errors))

    def test_shipped_abis_are_the_build_file_filter(self):
        gradle = open(os.path.join(os.path.dirname(__file__), "..", "android", "app", "build.gradle.kts")).read()
        from check_android_release import SHIPPED_ABIS
        self.assertEqual(sorted(re.findall(r'abiFilters\.add\("([^"]+)"\)', gradle)), sorted(SHIPPED_ABIS))

    def test_wrong_application_id_is_refused(self):
        other = BADGING.replace("com.shear.shear_wallet", "com.example.other")
        errors, _info = gate("ignored.apk", PIN, other, CERTS)
        self.assertTrue(any("applicationId" in err for err in errors))



class LibsodiumTest(unittest.TestCase):
    def apk_and_lock(self, d, so):
        lock = os.path.join(d, "libsodium.lock.json")
        good = b"\x7fELF..1.0.22\x00.."
        json.dump({"version": "1.0.22", "ndk": "r27d", "abis": {"arm64-v8a": {
            "so_sha256_with_pinned_ndk": hashlib.sha256(good).hexdigest()}}}, open(lock, "w"))
        apk = os.path.join(d, "app.apk")
        with zipfile.ZipFile(apk, "w") as z:
            if so is not None:
                z.writestr("lib/arm64-v8a/libsodium.so", so)
        return apk, lock, good

    def test_pinned_build_passes(self):
        with tempfile.TemporaryDirectory() as d:
            apk, lock, _ = self.apk_and_lock(d, b"\x7fELF..1.0.22\x00..")
            self.assertEqual(libsodium_errors(apk, lock), [])

    def test_missing_or_other_libsodium_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            apk, lock, _ = self.apk_and_lock(d, None)
            self.assertTrue(any("missing" in e for e in libsodium_errors(apk, lock)))
        with tempfile.TemporaryDirectory() as d:
            apk, lock, _ = self.apk_and_lock(d, b"\x7fELF..1.0.18\x00..")
            errors = libsodium_errors(apk, lock)
            self.assertTrue(any("does not report libsodium 1.0.22" in e for e in errors))
            self.assertTrue(any("sha256" in e for e in errors))

    def test_committed_lock_matches_its_build_script(self):
        lock = json.load(open(os.path.join(os.path.dirname(__file__), "..", "android", "libsodium.lock.json")))
        self.assertRegex(lock["sha256"], r"^[0-9a-f]{64}$")
        self.assertIn("arm64-v8a", lock["abis"])
        self.assertRegex(lock["abis"]["arm64-v8a"]["so_sha256_with_pinned_ndk"], r"^[0-9a-f]{64}$")
        self.assertTrue(all(u.endswith("libsodium-%s.tar.gz" % lock["version"]) for u in lock["urls"]))


class WholeRunTest(unittest.TestCase):
    """The check as it is run on a release, with stand-ins for aapt and apksigner."""

    def run_on(self, members, *flags, words=None):
        here = os.path.dirname(os.path.abspath(__file__))
        with tempfile.TemporaryDirectory() as d:
            apk = os.path.join(d, "app.apk")
            with zipfile.ZipFile(apk, "w") as z:
                for name, body in members.items():
                    z.writestr(name, body)
            pin = os.path.join(d, "pin.txt")
            open(pin, "w").write(PIN)
            env = dict(os.environ)
            env.pop("SHEAR_PACK_WORDS", None)
            if words is not None:
                env["SHEAR_PACK_WORDS"] = os.path.join(d, "words.txt")
                open(env["SHEAR_PACK_WORDS"], "w").write(words)
            for key, tool, said in (("AAPT", "aapt", BADGING), ("APKSIGNER", "apksigner", CERTS)):
                path = os.path.join(d, tool)
                open(path, "w").write("#!/bin/sh\ncat <<'EOF'\n%sEOF\n" % said)
                os.chmod(path, stat.S_IRWXU)
                env[key] = path
            got = subprocess.run([sys.executable, os.path.join(here, "check_android_release.py"), apk, "--pin-file", pin, *flags],
                                 capture_output=True, text=True, env=env)
        self.assertEqual(got.stderr, "")
        self.said = got.stdout
        # (These made-up packages hold no libsodium, which is refused by itself.)
        return got.returncode, [l for l in got.stdout.splitlines() if l.startswith("REFUSE") and "libsodium" not in l]

    def test_a_package_that_names_the_build_machine_is_refused(self):
        self.assertEqual(self.run_on({"lib/arm64-v8a/libapp.so": b"\x7fELF S:/wallet/lib/main.dart"})[1], [])
        code, said = self.run_on({
            "lib/arm64-v8a/libapp.so": b"\x7fELF file:///C:/Users/builder/x /srv/job/x",
            "assets/a.jar": self.jar({"b.txt": "/home/builder/x"}),
            "assets/key.properties": "x",
        })
        self.assertEqual(code, 1)
        for want in (r"libapp\.so:13:a home folder", r"libapp\.so:\d+:a build folder", r"assets/a\.jar!b\.txt:0:a home folder", r"assets/key\.properties:0:a file that holds secrets"):
            self.assertTrue(any(re.search(want, line) for line in said), "%s in %s" % (want, said))
        self.assertNotIn("builder", "".join(said))

    def test_a_private_list_of_words_is_looked_for_and_a_run_without_one_says_so(self):
        members = {"lib/arm64-v8a/libapp.so": b"\x7fELF D:/made-up-workspace/one"}
        self.assertEqual(self.run_on(members)[1], [])
        self.assertIn("NOTE words: no private word list given", self.said)
        code, said = self.run_on(members, words="Made-Up-Workspace\n")
        self.assertEqual(code, 1)
        self.assertTrue(any(re.search(r"libapp\.so:\d+:word 1 of the list", line) for line in said), said)
        self.assertNotIn("no private word list given", self.said)
        self.assertNotIn("made-up-workspace", self.said.lower())
        with tempfile.TemporaryDirectory() as d:
            listed = os.path.join(d, "words.txt")
            open(listed, "w").write("made-up-workspace\n")
            self.assertEqual(len(self.run_on(members, "--words", listed)[1]), 1)

    def jar(self, members):
        import io

        out = io.BytesIO()
        with zipfile.ZipFile(out, "w") as z:
            for name, body in members.items():
                z.writestr(name, body)
        return out.getvalue()

    def test_expect_revision_reads_the_packages_own_record(self):
        record = "META-INF/version-control-info.textproto"
        rev = "ab" * 20
        good = {record: 'repositories {\n  system: GIT\n  local_root_path: "$PROJECT_DIR"\n  revision: "%s"\n}\n' % rev}
        self.assertEqual(self.run_on(good, "--expect-revision", rev)[1], [])
        self.assertEqual(self.run_on(good)[1], [])
        for members in (good, {record: "generate_error_reason: NO_SUPPORTED_VCS_FOUND\n"}, {"a": "b"}):
            code, said = self.run_on(members, "--expect-revision", "cd" * 20)
            self.assertEqual(code, 1)
            self.assertTrue(any("revision" in line for line in said), said)


if __name__ == "__main__":
    unittest.main()
