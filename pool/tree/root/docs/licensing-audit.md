# Shear pool licensing record

The Shear pool is released under the MIT License ([LICENSE](../LICENSE)): `Copyright (c) 2026 Shear contributors`. Contributions are made under the Developer Certificate of Origin 1.1: every commit carries a `Signed-off-by:` line from its author.

The Shear concept was inspired by Roy D Herbert, and the Chronoflux Principia. This is an attribution. It is not a licence grant and adds no terms to any component.

## What the pool process loads

The pool has no npm dependency (`package.json` and `package-lock.json` list none). Its JavaScript is Shear's own: `pool/src/`, the pages in `pool/public/`, and the shared modules under `crypto/` that the pool imports. It uses Node's own modules only. Besides Node.js it loads three native parts, all built from this repository:

- `shearhash.node` (`crypto/native/`): ShearHash on RandomX. Shear's own C is MIT. RandomX (`crypto/randomx/`, upstream commit in `crypto/randomx/audits/README.md`) is BSD-3-Clause, and the Argon2 code inside it is CC0-1.0. Both are linked statically into the module.
- `shearhqc.node` (`crypto/native/qr/hqc/`): HQC-1, the code-based half of the key exchange of the peer link and of note sealing. The Shear crate `shear-qr-hqc` and the RustCrypto `hqc-kem` crate it wraps are MIT OR Apache-2.0, and the crate is loaded by the pool process (`crypto/qr/hqc.js`). The other crates of its `Cargo.lock` are under MIT OR Apache-2.0, except one under BSD-3-Clause and one that adds Unicode-3.0 (read from `cargo metadata` on 20 Dec 2026).
- `shear-qr-binius-spend` (`crypto/native/qr/binius-spend/`): the spend proof verifier, run as a separate program. The Shear crate is MIT. Binius64, fetched by `fetch-binius64.sh` at the pinned commit `487127b4af96f5d0c0bf2c960fcd0c706ef13b11`, is Apache-2.0 per its Cargo metadata. Two functions in `src/main.rs` are copied from Binius64 at that commit (MIT OR Apache-2.0) and are credited there.

Built into those binaries as well:

- The Rust standard library: MIT or Apache-2.0 (`LICENSES/third-party/rust-std/COPYRIGHT`, `LICENSES/third-party/rust-std/LICENSE-MIT`, `LICENSES/Apache-2.0.txt`).
- The GCC runtime, linked statically on Linux and Windows: GPL-3.0-or-later with the GCC Runtime Library Exception 3.1 (`LICENSES/GPL-3.0-or-later.txt`, `LICENSES/GCC-exception-3.1.txt`). No pack ships a GCC runtime library.
- On Windows, MinGW-w64 winpthreads, linked statically: MIT and BSD-3-Clause (`LICENSES/third-party/mingw-w64-winpthreads/COPYING`, `LICENSES/BSD-3-Clause.txt`).

The release packs also carry Node.js, the pinned official build (`pool/pack/NODE-RUNTIME.json`): MIT plus the third-party licences Node.js bundles (`LICENSES/third-party/nodejs/LICENSE`). Shear's own licence text is `LICENSES/MIT.txt`.

## Changes made to Binius64 for Shear

Apache-2.0 asks for a note of changed files. `fetch-binius64.sh` applies four patches to the pinned tree, in this order, and each is in `crypto/native/qr/binius-spend/`:

1. `binius64-128bit.patch`: the 128-bit security setting.
2. `binius64-digest48.patch`: 48-byte digests.
3. `binius64-baseline.patch`: code built for the x86-64 baseline, with no instruction above it (`check-binius64-baseline.sh`).
4. `binius64-queries.patch`: a fixed table of test query counts per rate (`check-binius64-queries.sh`).

## Not shipped

- No font files. The pages ask the web server for `/fonts/greatvibes/` (SIL OFL 1.1), which the site serves, not this repository.
- No RandomX audit report: `crypto/randomx/audits/README.md` links each report upstream.
- The verifier's lock file holds no web client, no TLS stack and no elliptic-curve crate (it was cut down to the verifier's own needs on 18 Dec 2026).

## Pack notices

Each release pack carries `LICENSE`, `LICENSES/` and a `THIRD_PARTY_NOTICES.txt` that `scripts/licenses/notices.py pool-pack` writes when the pack is built. It covers the components `components.json` names under `pool_pack`, every crate the two Rust builds link for the pack target (normal dependencies only, from `cargo metadata`), and Binius64, whose licence text is read from the fetched tree. The build stops when a crate licence is outside the allow list, or when a crate has no licence file and is not one of the three `components.json` allows (`cranelift-bitset`, `hqc-kem` and `wasmtime-internal-core`, which get their SPDX text). `array-util` ships its MIT licence under the file name `LICENESE`; the same file, byte for byte, is `LICENSES/third-party/array-util/LICENSE`, and the notices carry it.
