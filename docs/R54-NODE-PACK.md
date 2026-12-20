# R54 self-contained node pack

Scope. R54 is P2, type N, "Self-contained node pack on every platform"
(`docs/ROADMAP.md` on `main`, ref `rf-27a5d1aa7e`). The public note is
commit `707d5312`: Debian `.deb`, Fedora and openSUSE `.rpm`, Arch, a
generic Linux tarball, Windows, Android, and a macOS handoff; a dependency
table; a clean-machine check; Node.js 24.22.2; licence notices. The
maintainers' tracker is not in this checkout. R55 (miner) and R56 (wallet)
are not this row. No consensus pin, genesis, payout, or hash output moves.
`scripts/packaging/build-inside.sh` still builds the combined image with
Node.js 22.23.3, because that image also builds the miner and the wallet.

What a pack is. `node/pack/build_linux_pack.sh` copies the official Node.js
24.22.2 linux-x64 binary after checking `node/pack/NODE-RUNTIME.json`,
builds `shearhash.node` and `shearadmit.node` against that runtime, and
writes a tarball the launcher can start. The launcher does not download a
runtime. A pack with `runtime/PIN` does not fall back to a system `node`.
An empty `SHEAR_SEEDS` dials nobody. `SHEAR_HTTP_FOLLOW` defaults to 0.
The archive has no `tip.json`, `chain.bin`, or datadir. The dependency
table is `node/pack/DEPENDENCIES.md`. Licence notices are the ones
`zip_node.py` already requires.

## Built and started on this Linux host

Command:

```bash
node --test --test-concurrency=1 --test-timeout=1800000 node/tests/test_node_pack_smoke.js
```

The smoke test builds the pack,
extracts it in a temp directory, checks `runtime/node --version` and
`--print-config`, starts the node with empty seeds and loopback binds,
reads `http://127.0.0.1:<rpc>/stats` and `/network`, then stops it.

`countLiveOnline` counts this node, so `/network` `peersLive` is 1 when
nothing has dialed.

Reproducibility is per-host, not cross-host. The native addons are
compiled on the machine that builds the pack. Two builds on one host can
match. A different compiler on another host will not. `SHA256SUMS` next
to the artifacts is the checksum for that build. Verify a pack against
that file. Do not treat a hash recorded on one host as the hash for
every host.

The node that was started was the extracted tarball. `dpkg-deb -c` and
`rpm -qpl` checked the packages. Neither package was installed. The unit
is `node/pack/shear-node.service`. It is not enabled. `Restart=no`.
P2P binds `0.0.0.0`. RPC binds `127.0.0.1`. A private node sets
`SHEAR_P2P_BIND=127.0.0.1`. The service user is `shear`. The datadir
`/var/lib/shear/testnet-v12` is mode `0700`. A purge does not delete it.

`MemoryDenyWriteExecute` is off. JIT returned a hash without that
restriction and segfaulted when writable-executable mappings were rejected.

Fedora and openSUSE share one rpm. `License` is MIT, and the rpm installs
`/usr/share/licenses/shear-node/LICENSE`. It was not installed on either
distro here.

Arch: the script writes a `PKGBUILD` whose sha256 lines are filled from
that build. It installs `sysusers.d` and `tmpfiles.d`. Those create the
`shear` user and the `0700` datadirs. The datadirs are not files of the
package, so upgrade and removal do not delete them. `makepkg` was not run.

## Scripted only

| Platform | Script | What did not happen |
| --- | --- | --- |
| Windows | `node/pack/pack_windows.ps1` (and `pack_windows.sh`, which exits 2 here) | No Windows binary was built or started. The script takes a local official zip and checks the pin. It does not download. |
| macOS | `node/pack/pack_macos.sh`, `node/pack/MACOS-HANDOFF.md` | Not built. No Mac on this host. |
| Android | `node/pack/pack_android.sh` exits 2 | Not built. Node.js publishes no Android binary, and this tree has no Android node target. |

`node/pack/NODE-RUNTIME.json` records the official sha256 for linux-x64,
linux-arm64, win-x64, darwin-x64, and darwin-arm64. Only the linux-x64
tarball was downloaded, and only at build time, then checked. The running
node does not fetch it.
