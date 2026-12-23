# Shear Sentinel pack: what is inside, and what the machine needs

The pack carries everything the node and its miner (ShearK-Miner, `shear-k`) run except the C library and the C++ runtime of the
machine. It downloads nothing when it starts. It carries no npm module, no chain, no data
folder and no tip.

## Dependencies

| Piece | Pin | In the pack | On the machine |
| --- | --- | --- | --- |
| Node.js runtime | the official build named in `sentinel/pack/NODE-RUNTIME.json` (version and SHA-256). The SHA-256 is checked when the pack is built, and the version again by the launcher at every start | `runtime/node` (`runtime\node.exe` on Windows) and `runtime/PIN` | no |
| glibc (Linux) | the pack names its own lowest glibc in `runtime/GLIBC`: the highest version its files ask for, set by the machine that built it. The packages ask for it, and the launchers check it before they start anything. The Linux pack needs glibc 2.39 or newer. Debian 12 and Ubuntu 22.04 are not supported in this release. | the version, not the library | yes |
| Windows | 64-bit Windows 10 or newer, or Windows Server 2016 or newer: the Node.js runtime starts on nothing older | no | yes |
| libstdc++ and libgcc_s (Linux) | the system's own | no: GPL object code, not shipped | yes: the Node.js runtime loads libstdc++ and libgcc_s, and the proof verifier (Rust) loads libgcc_s for its unwinder. The usual systems have both; a cut-down one may need them installed. |
| `crypto/native/shearhash.node` | ShearHash (RandomX inside, linked in), built against the pinned runtime's headers | yes | no |
| `crypto/native/qr/hqc/shearhqc.node` | HQC-1 from the `hqc-kem` crate, pinned by `crypto/native/qr/hqc/Cargo.lock` | yes | no |
| `sentinel/bin/shear-qr-binius-spend` (`.exe` on Windows) | the proof verifier, built with `--locked` from `crypto/native/qr/binius-spend/Cargo.lock` and the Binius64 tree at the commit `fetch-binius64.sh` pins | yes | no |
| npm modules | none | no | no |
| Licence notices | `LICENSE` (Shear, MIT) and `THIRD_PARTY_NOTICES.txt`, made by `scripts/licenses/notices.py sentinel-pack` from the two `Cargo.lock` files and `scripts/licenses/components.json` | pack root | no |

The two modules link libgcc and libstdc++ statically, so they need only the C library. On
Windows nothing from the MinGW runtime ships: every binary Shear builds links it
statically.

## Listeners

| Listener | When it opens | Default address | Default port |
| --- | --- | --- | --- |
| Peer link (mainnet) | every start on the mainnet | `0.0.0.0` | 30303 |
| Peer link (testnet) | every start on the testnet | `0.0.0.0` | 2690 |
| Peer link (regtest) | every start on a developer chain | `127.0.0.1` | 30603 |
| Wallet service (mainnet) | every start, unless `--no-wallet-service` | `127.0.0.1` | 44044 |
| Wallet service (testnet) | every start, unless `--no-wallet-service` | `127.0.0.1` | 2974 |
| Wallet service (regtest) | every start, unless `--no-wallet-service` | `127.0.0.1` | 30604 |
| Miner service (mainnet) | every start, unless `--no-miner-service` | `127.0.0.1` | 30505 |
| Miner service (testnet) | every start, unless `--no-miner-service` | `127.0.0.1` | 30405 |
| Miner service (regtest) | every start, unless `--no-miner-service` | `127.0.0.1` | 30605 |

Those are the only listeners. `--listen <host:port>` moves the peer link; with `--proxy` and no `--listen` the peer link opens on `127.0.0.1` only. The wallet service
is where wallets read the chain from this node, over the same encrypted link, in fixed ranges
of 16 blocks; it serves wallets on this machine only, unless its operator opens it to others
with `--wallet-listen 0.0.0.0:44044` (the public seed hosts do). The miner service is where a
miner program (`shear-k`) mines on this node, over the same encrypted link: it logs in by a
worker name only and sends back nonces; `--miner-listen` opens it to the miner's other
machines. A config file can turn off either service too. `shear-k` listens on nothing: it dials
a node's miner port, or with `--pool` a pool (and, with a pickup key, the pool's web address,
where it leaves the sealed secrets). There is no RPC, no stratum and no IPC socket. The program
that started the node may ask it how it stands over the process channel it made; nothing on the
network can use that channel.

The node dials other nodes only, through the proxy `--proxy` names if you give one, and answers
the wallets and miners that dial its two services: no telemetry, no update check, no report. It
dials the public seeds in `config/public_hosts.json`, the only place in the pack their addresses
are written (a seed's name is dialled when its address does not answer),
the seeds and peers named with `--seed` and `--peer`, and nodes it dialled before or was told
of by its peers (kept in `peers.json`, below). `--no-seeds` goes without the shipped seeds;
`--connect` dials the nodes it names and no others. A developer chain
has no seeds.

`--own-peer <address>` names an address as the node's own peer: a pool that mines on this
node dials it and has no peer port, so the node knows it only by where it comes from. The
node keeps one place for each such name, which no other address can fill, and reads that
peer at once. No address is ever held off or timed out by this. The name is an address and
nothing more: whoever can come from it is trusted as that peer, and `127.0.0.1` means every
program on this machine. None is named unless the operator names one.

## Data folder

`--datadir <folder>`, or the user's own data folder when none is named (the service passes
`/var/lib/shear`). Each network has its own folder in it, named after its book, so two
networks never share one:

| Path | What it is |
| --- | --- |
| `<datadir>/<book>/chain/` | the chain this node synced from its peers and checked itself; one node at a time holds it |
| `<datadir>/<book>/peers.json` | the addresses of nodes this node has dialled or was told of, so that it finds the network again with no seed. Not secret, and safe to delete: the node starts from its seeds again |
| `<datadir>/<book>/verify/` | the proof verifier's work files, made and removed as proofs are checked |
| `<datadir>/<book>/solo-shares.jsonl` | only with `--solo`: one line per share this node mined, with the share's secret. Mode 0600. The wallet reads it to claim what the node mined. The node never sends it. Lose it and those shares can never be claimed. |

The folders are made with mode 0700. The pack copies no chain and no tip from anywhere: a
new node syncs from its peers.

## Service account (Linux packages)

The `.deb`, `.rpm` and Arch packages install the program in `/opt/shear-sentinel`, the unit
`shear-sentinel.service` in the system unit folder, and `sysusers.d/shear-sentinel.conf`,
which creates user and group `shear`. The unit runs as `shear` with `/var/lib/shear` as its
state folder (mode 0700) and may write only there and in a private temporary folder. It is
installed, not enabled, and it does not restart by itself (`Restart=no`). A package upgrade
leaves a running node as it is, on the program it was started from: start it again after the
upgrade (`systemctl restart shear-sentinel`). Removing a package leaves the data folder and
the user in place.

## Packs

| Pack | Built by | Contents check |
| --- | --- | --- |
| `shear-sentinel-<version>-linux-x64.tar.gz` and `.sha256` | `sentinel/pack/build_linux.sh` | `sentinel/pack/pack_check.py` |
| `.deb`, `.rpm`, Arch `PKGBUILD` (its source is the tarball, with its SHA-256) | `sentinel/pack/build_linux.sh`, when `dpkg-deb` and `rpmbuild` are on the builder | the same tarball |
| `shear-sentinel-<version>-win-x64.zip` | `sentinel/pack/build_windows.sh` (cross-built on Linux with MinGW) | `pack_check.py --contents-only` |

The tarball is reproducible on one builder: sorted names, owner 0/0, every time set to
`SOURCE_DATE_EPOCH`. `SHA256SUMS` beside the packs is the checksum of that build.
