# Shear pool pack: what is inside, and what the machine needs

The pack carries everything the pool runs except the C library and the C++ runtime of the
machine. It downloads nothing when it starts. It carries no npm module, no chain, no fee
folder, no stats and no pay code.

## Dependencies

| Piece | Pin | In the pack | On the machine |
| --- | --- | --- | --- |
| Node.js runtime | the official build named in `pool/pack/NODE-RUNTIME.json` (version and SHA-256): both are checked when the pack is built, and at every start the launcher checks its version against `runtime/PIN` | `runtime/node` (`runtime\node.exe` on Windows) and `runtime/PIN` | no |
| glibc (Linux) | 2.28 or newer for the runtime; the two modules and the verifier need the glibc of the machine that built the pack, or newer | no | yes |
| libstdc++ and libgcc_s (Linux) | the system's own | no: GPL object code, not shipped | yes: the Node.js runtime loads libstdc++ and libgcc_s. Every glibc system has both. |
| `crypto/native/shearhash.node` | ShearHash (RandomX inside, linked in), built against the pinned runtime's headers | yes | no |
| `crypto/native/qr/hqc/shearhqc.node` | HQC-1 from the `hqc-kem` crate, pinned by `crypto/native/qr/hqc/Cargo.lock` | yes | no |
| `bin/shear-qr-binius-spend` (`.exe` on Windows) | the proof verifier, built with `--locked` from `crypto/native/qr/binius-spend/Cargo.lock` and the Binius64 tree at the commit `fetch-binius64.sh` pins, with its four patches | yes | no |
| npm modules | none | no | no |
| A Shear Sentinel node | the mainnet node, on its peer port (30303 unless `SHEAR_SENTINEL` names another) | no: it ships on its own | yes, on public books |
| Licence notices | `LICENSE` (Shear, MIT), `LICENSES/` and `THIRD_PARTY_NOTICES.txt`, made by `scripts/licenses/notices.py pool-pack` from the two `Cargo.lock` files and `scripts/licenses/components.json` | pack root | no |

The two modules link libgcc and libstdc++ statically, and the verifier links the static GCC
unwinder (`pool/pack/static_libgcc.sh`), so all three need only the C library. On Windows
nothing from the MinGW runtime ships: every binary links it statically.

## Listeners

| Listener | When it opens | Address | Port |
| --- | --- | --- | --- |
| Stratum | every start | `127.0.0.1` | `SHEAR_STRATUM` (the unit: 3333; unset: one the system picks) |
| Stats (read only) | when `SHEAR_STATS` is set | `127.0.0.1` only | the port `SHEAR_STATS` names (the unit: 8088) |

Those are the only listeners, and both are on loopback. Miners and the public reach them
through the web server in front (`deploy/`): stratum over TLS on public port 1111, the pages
and `/api/stats` on 443. The pool's node dials its Sentinel node and the nodes `SHEAR_SEEDS`
names, and listens for no peer. The pool sends nothing else: no telemetry, no update check,
no report.

## Packs

| Pack | Built by | Check |
| --- | --- | --- |
| `shear-pool-<version>-linux-x64.tar.gz` and `.sha256` | `pool/pack/build_linux.sh` | `pool/pack/pack_check.py check` |
| `shear-pool_<version>_amd64.deb`, Arch `PKGBUILD` (its source is the tarball, with its SHA-256) | `pool/pack/build_linux.sh`, the .deb when `dpkg-deb` is on the builder | the same tarball |
| `shear-pool-<version>-win-x64.zip` and `.sha256` | `pool/pack/build_windows.sh` (cross-built on Linux with MinGW) | `pool/pack/pack_check.py check` |
| macOS | `pool/pack/build_macos.sh`, on a macOS runner | not built here |

`pack_check.py` has no operator's name or folder in it. Before a release, name a file of your own words in `SHEAR_PACK_DENY` (one a line; blank lines and lines that start with `#` are skipped): the check refuses each, in text and in binaries, case ignored, and names the file but never the word.

The archives are reproducible on one builder: sorted names, owner 0/0, every time set to
`SOURCE_DATE_EPOCH`. `SHA256SUMS` beside the packs is the checksum of that build.
