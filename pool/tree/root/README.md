# POOL

The software which Shear runs for the central pool: the Shear mainnet pool (`shear-mainnet-q1`), with its pages, its deploy templates and the three natives it loads.

- [pool/README.md](pool/README.md): what the pool does, how to build and run it, and its settings.
- [docs/licensing-audit.md](docs/licensing-audit.md): what the pool loads and under which licence.
- `pool/pack/`: the release packs (Linux x64 tarball, Debian package, Arch PKGBUILD, Windows x64 zip, and the macOS build script), each with an example start.
- `npm test`: the pool's tests.
- `scripts/pool_gate.sh`: the pool's leg of the mainnet launch gate: the pool's tests, the release check of a Linux pack, and that pack started in front of the Sentinel node it is given, until a login is given a job. Its last line says pass or fail, with the hash of the pack's verifier. With `--keep` the pool is left running for the gate: `restart` starts a kept pool again from the same pack and ports, and `held` waits until it holds as many open transactions as named, so the gate can see a pool started again hold what its Sentinel node holds before any block names it.

MIT License ([LICENSE](LICENSE)).
