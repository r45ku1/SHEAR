# HQC-1 module: what it is built from

- **`hqc-kem` 0.1.0-rc.2** (RustCrypto, https://github.com/RustCrypto/KEMs). Licence: MIT OR
  Apache-2.0. Copyright (c) the RustCrypto developers. Pure Rust implementation of HQC-KEM as in
  the NIST draft standard FIPS 207 (HQC specification v5). Pinned to this exact version in
  `Cargo.toml`; `Cargo.lock` pins it and every crate it pulls in by checksum. It is a release
  candidate and has had no outside audit; the standard is still a draft (ruling C-852, Q1 A).
- **`kat/hqc-1.rsp`**: the 100 official known-answer vectors for HQC-1, as shipped with that
  crate (from the HQC reference implementation, https://pqc-hqc.org). Test data only.
  SHA-256 `f4135530c7c6bab0d2a49eca78118310c06721518d8df3774cc5201e66ae9cd2`.
- The crates `hqc-kem` pulls in (see `Cargo.lock`) are MIT OR Apache-2.0 or more permissive.
- **`zeroize` 1.9.2** (RustCrypto, https://github.com/RustCrypto/utils). Licence: Apache-2.0 OR
  MIT. Copyright (c) the RustCrypto developers. One of the crates `hqc-kem` already pulls in;
  this module now also uses it itself, to wipe the secrets it holds, at that same version.

The generated licence inventory (`docs/licensing-audit.md`) covers the release packs. The
quantum-resistant native crates (this one, the prover and the workspace beside it) are in no
pack yet and are added to the inventory when they are.
