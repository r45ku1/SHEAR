#!/usr/bin/env python3
"""Pack the Flutter Windows release tree into shear-wallet-<pin>-windows.zip.

Wallet zip is GUI only. Official miner is a separate GitHub release.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import zipfile

_PACK_DIR = os.path.abspath(os.path.dirname(__file__))
sys.path.insert(0, os.path.abspath(os.path.join(_PACK_DIR, "..", "..", "scripts", "licenses")))
sys.path.insert(0, os.path.abspath(os.path.join(_PACK_DIR, "..", "..", "sentinel", "pack")))
import pack_scan  # noqa: E402
import release_notices  # noqa: E402

_PACK = os.path.abspath(os.path.dirname(__file__))
_WALLET_ROOT = os.path.abspath(os.path.join(_PACK, ".."))
# Monorepo (shear/wallet/pack) vs release repo (shear-wallet/pack).
if os.path.isfile(os.path.join(_WALLET_ROOT, "lib", "main.dart")):
    REPO = _WALLET_ROOT
    BUNDLE = os.path.join(REPO, "build", "windows", "x64", "runner", "Release")
    DIST = os.path.join(REPO, "dist")
    MAIN_DART = os.path.join(REPO, "lib", "main.dart")
else:
    REPO = os.path.abspath(os.path.join(_PACK, "..", ".."))
    BUNDLE = os.path.join(REPO, "wallet", "build", "windows", "x64", "runner", "Release")
    DIST = os.path.join(REPO, "dist")
    MAIN_DART = os.path.join(REPO, "wallet", "lib", "main.dart")
EXE_NAME = "shear_wallet.exe"
# The wallet library and the prover of the new chain (crypto/native/qr), which the Windows
# CMake installs beside the exe. Without them a wallet opens and cannot send.
QR_BINS = ("shear_qr_wallet.dll", "shear-qr-binius-spend.exe")
MINER_BASENAMES = {
    "shear-miner.exe",
    "shear-miner",
    "shear-miner.bat",
    "sheark-miner.exe",
    "sheark-miner",
}

def public_pin() -> str:
    """Asset name is the full kWalletVersion, so 0.55.2 does not reuse the 0.55 zip."""
    with open(MAIN_DART, encoding="utf-8") as f:
        for line in f:
            if "kWalletVersion" in line and "=" in line:
                return line.split("'")[1]
    return os.environ.get("SHEAR_WALLET_PIN", "0.32")


PUBLIC_PIN = public_pin()
OUT_NAME = f"shear-wallet-{PUBLIC_PIN}-windows.zip"


def add_tree(z: zipfile.ZipFile, root: str) -> None:
    for dp, dns, fns in os.walk(root):
        # The wallet ships no node_modules; a stray copy in the Flutter output stays out.
        dns[:] = [d for d in dns if d != "node_modules"]
        for fn in fns:
            p = os.path.join(dp, fn)
            z.write(p, os.path.relpath(p, root).replace("\\", "/"))


def pubspec_version() -> tuple[str, str]:
    pubspec = os.path.join(REPO, "pubspec.yaml")
    with open(pubspec, encoding="utf-8") as f:
        for line in f:
            if line.startswith("version:"):
                raw = line.split(":", 1)[1].strip()
                name, _, build = raw.partition("+")
                return name, build
    sys.exit(f"pubspec missing version: {pubspec}")


def ensure_version_json(exe: str) -> None:
    """Flutter's Windows bundle omitted version.json. Write the asset from pubspec.

    The runner's own FileVersion must already carry that pubspec pin. This does
    not relabel an older exe.
    """
    version, build = pubspec_version()
    if not version.startswith(PUBLIC_PIN + ".") or not build or build == "49":
        sys.exit(f"refusing pubspec {version}+{build} for pin {PUBLIC_PIN}")
    blob = open(exe, "rb").read()
    pin = version.encode("ascii")
    pin_wide = version.encode("utf-16le")
    if pin not in blob and pin_wide not in blob:
        sys.exit(f"runner {exe} does not contain pubspec version {version}")
    assets = os.path.join(BUNDLE, "data", "flutter_assets")
    if not os.path.isdir(assets):
        sys.exit(f"missing Flutter assets {assets}")
    body = (
        '{"app_name":"shear_wallet","version":"%s","build_number":"%s","package_name":"shear_wallet"}'
        % (version, build)
    )
    path = os.path.join(assets, "version.json")
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(body)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--words", help=f"a file of private words no pack may hold, one a line (or {pack_scan.WORDS_ENV})")
    words = pack_scan.word_list(ap.parse_args(argv).words)
    exe = os.path.join(BUNDLE, EXE_NAME)
    if not os.path.isfile(exe):
        sys.exit(f"missing Flutter runner {exe} — run flutter build windows --release first")
    ensure_version_json(exe)
    # The pinned libsodium (crypto/native/build-windows-libsodium.sh), which
    # the Windows CMake installs beside the exe. Without it the wallet runs
    # ristretto in pure Dart and falls behind its tip after each block.
    sodium = os.path.join(BUNDLE, "libsodium.dll")
    if not os.path.isfile(sodium):
        sys.exit(f"missing {sodium}: run crypto/native/build-windows-libsodium.sh before flutter build windows")
    qr_bins = [os.path.join(BUNDLE, n) for n in QR_BINS]
    for b in qr_bins:
        if not os.path.isfile(b):
            sys.exit(f"missing {b}: run crypto/native/qr/build-desktop-natives.sh before flutter build windows")
    # None of the three may load libgcc_s_seh-1.dll, libstdc++-6.dll or libwinpthread-1.dll:
    # a Windows machine has none of them and the zip ships none.
    release_notices.assert_no_mingw_runtime([sodium, *qr_bins])
    runtime_bins = [sodium]

    os.makedirs(DIST, exist_ok=True)
    out = os.path.join(DIST, OUT_NAME)
    if os.path.exists(out):
        os.remove(out)

    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        add_tree(z, BUNDLE)
        node_root = os.path.abspath(os.path.join(os.path.dirname(MAIN_DART), "..", ".."))
        # No node rides in the wallet zip: the wallet follows a Shear Sentinel node the user adds.
        release_notices.write_notices(z, node_root)
        # Licence and exact version of the bundled runtime: libsodium.dll.
        for src, arc in release_notices.runtime_license_members(runtime_bins, "runtime/licenses", node_root):
            z.write(src, arc)
        z.writestr(release_notices.RUNTIME_VERSIONS, release_notices.runtime_versions_text(runtime_bins))

    # A zip that names a folder of this machine, or holds a secret, is not left for anyone to take.
    traces = pack_scan.problems(out, words)
    if traces:
        os.remove(out)
        sys.exit("the zip carries traces of the machine that built it: " + "; ".join(traces))

    size = os.path.getsize(out)
    names = zipfile.ZipFile(out).namelist()
    print("wrote", out, "bytes", size)
    for n in names:
        print(" ", n)

    if size < 1_000_000:
        sys.exit(f"refusing tiny zip {out}")
    version_name = "data/flutter_assets/version.json"
    if version_name not in names:
        sys.exit(f"missing {version_name} — Flutter asset pin, not a painted label")
    want_version, want_build = pubspec_version()
    pinned = json.loads(zipfile.ZipFile(out).read(version_name).decode("utf-8"))
    if pinned.get("app_name") != "shear_wallet" or pinned.get("package_name") != "shear_wallet":
        sys.exit(f"version.json identity {pinned}")
    if pinned.get("version") != want_version or str(pinned.get("build_number")) != want_build:
        sys.exit(f"version.json {pinned.get('version')}+{pinned.get('build_number')} != pubspec {want_version}+{want_build}")
    if not str(pinned.get("version", "")).startswith(PUBLIC_PIN + "."):
        sys.exit(f"version.json {pinned.get('version')} does not match kWalletVersion {PUBLIC_PIN}")
    if want_build == "49":
        sys.exit("refusing BUILD_NUMBER 49")
    if EXE_NAME not in names:
        sys.exit(f"missing {EXE_NAME} at zip root")
    for n in QR_BINS:
        if n not in names:
            sys.exit(f"missing {n} at zip root")
    for dead in ("node/src/", "node_modules/", "runtime/node"):
        if any(n.startswith(dead) for n in names):
            sys.exit(f"wallet zip must not ship a node: {dead}")
    if release_notices.RUNTIME_VERSIONS not in names:
        sys.exit(f"Continuum zip must record the bundled runtime versions in {release_notices.RUNTIME_VERSIONS}")
    shipped_runtime = [n for n in names if n.rsplit("/", 1)[-1].lower() in release_notices.MINGW_RUNTIME_DLLS]
    if shipped_runtime:
        sys.exit(f"Continuum zip must not ship the MinGW runtime: {', '.join(shipped_runtime)}")
    release_notices.assert_has_notices(names, node_root)
    banned = []
    for n in names:
        base = n.replace("\\", "/").rstrip("/").split("/")[-1].lower()
        if base in MINER_BASENAMES:
            banned.append(n)
    if banned:
        sys.exit(f"wallet zip must not include miner: {banned}")
    print("ok", OUT_NAME, "pin", PUBLIC_PIN)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
