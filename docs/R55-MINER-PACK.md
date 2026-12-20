# R55 self-contained ShearK-Miner pack

Scope. R55 is P2, type N, a self-contained ShearK-Miner pack on Linux
and Windows. macOS is a handoff file. No consensus pin, genesis,
payout, or hash output moves. Nothing under `node/src` changes. The shared
distro image is not this row.

What a pack is. `sheark-miner/pack/zip_unix.py` and `zip_windows.py` copy
OpenSSL next to the miner and every other shared library those files still
need. RandomX, libstdc++, and libgcc are linked into the executable. The
dependency table is `sheark-miner/pack/DEPENDENCIES.md`. Licence notices for
the bundled pieces are `sheark-miner/pack/NOTICES-BUNDLED.txt` plus the
repo `LICENSE`, `THIRD_PARTY_NOTICES.txt`, and `LICENSES/`. The pack-check
is `sheark-miner/pack/pack_check.py`. It exits 1 when a zip still has a
MISSING library or a missing notice.

The copier before this row kept only `libssl` and `libcrypto` from the
miner. A library those files need, and which is not the host C library,
was left out of the zip. The pack-check rejects that shape.

## macOS

`sheark-miner/pack/MACOS-HANDOFF.md`. Not built here.

## Left for later

The combined Debian, Fedora, openSUSE, and Ubuntu image, and the `.deb` and
`.rpm` path, stay a follow-up after R56. This row does not edit
`scripts/packaging/stage_packs.py`, `scripts/packaging/smoke.sh`,
`scripts/packaging/build-all.sh`, `scripts/packaging/build-inside.sh`,
`scripts/packaging/Dockerfile.*`, `scripts/packaging/sheark-run`,
`scripts/packaging/shear-node`, or `scripts/packaging/systemd/`.

## Quick check

```bash
python3 sheark-miner/tests/pack_deps.py
```

That check builds no ShearK-Miner. It rejects a zip shaped like the old
copier and accepts one that contains the missing library.

## Host runs

These build the miner or a distro image. They were not run for this row.

```bash
make -C sheark-miner
node sheark-miner/tests/pack_linux.js
bash sheark-miner/pack/smoke_zip.sh dist/ShearK-Miner-<ver>-linux.zip
```

Windows, on a Windows host:

```bash
node sheark-miner/tests/pack_windows.js
python scripts/scan_shipped_zip.py dist/ShearK-Miner-<ver>-windows.zip --built ShearK-Miner.exe=sheark-miner/ShearK-Miner.exe ShearK-Miner.exe
```

Clean machine, red on a zip from the old copier and green on a zip from
this row: Debian 13, Fedora 44, a generic Linux host, and Windows. On each,
after the platform build:

```bash
python3 sheark-miner/pack/pack_check.py dist/ShearK-Miner-<ver>-<flavor>.zip
```

`<flavor>` is `linux` on Debian and on a generic Linux host, and `fedora`
on Fedora. The arch and openSUSE zips use the same `zip_unix.py` closure
walk inside the existing distro job of `.github/workflows/sheark-packs.yml`.
No soak. Rebuilds and publishes still need a cut GO.
