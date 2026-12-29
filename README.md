# Shear

Shear is a proof-of-work coin, a network of Shear's Quantum-Immune Ledger Locks. A send uses a live ADMITv3 proof. Proof of work elects the tip, and the ticker is SHE.

Mainnet is live. Its network is `shear-mainnet-q1`, and every Shear program joins it with no option. Its genesis block holds nothing: 0 SHE, no premine.

Site: https://shear.digital. Docs: https://shear.digital/docs/. Pool: https://pool.shear.digital.

## Download

Continuum 11.3.2, Shear Sentinel 11.3.1 and ShearK-Miner 11.2.0 are on the latest release page of this repository, in both of its homes:

- https://git.shear.digital/russell/SHEAR/releases/latest
- https://github.com/r45ku1/SHEAR/releases/latest

| Program | Platform | File |
| --- | --- | --- |
| Continuum (wallet) | Windows | `shear-wallet-11.3-windows.zip` |
| Continuum (wallet) | Linux | `shear-wallet-11.3-linux.zip` |
| Continuum (wallet) | Arch Linux | `shear-wallet-11.3-archlinux.zip` |
| Continuum (wallet) | Android | `shear-wallet-11.3-android.apk` |
| Shear Sentinel (node, with ShearK-Miner) | Linux x64 | `shear-sentinel-11.3.1-linux-x64.tar.gz` |
| Shear Sentinel (node, with ShearK-Miner) | Debian package | `shear-sentinel_11.3.1_amd64.deb` |
| Shear Sentinel (node, with ShearK-Miner) | Arch Linux | `PKGBUILD` |
| Shear Sentinel (node, with ShearK-Miner) | Windows x64 | `shear-sentinel-11.3.1-win-x64.zip` |
| ShearK-Miner (miner only) | Linux x64 | `ShearK-Miner-11.2.0-linux-x64.tar.gz` |
| ShearK-Miner (miner only) | Windows x64 | `ShearK-Miner-11.2.0-win-x64.zip` |

The 11.3.2 wallet files carry 11.3 in their names.

On Linux, Shear Sentinel needs glibc 2.39 or newer: Ubuntu 24.04, Debian 13, Fedora 40, or newer, or Arch Linux. Debian 12 and Ubuntu 22.04 are not supported in this release. On an older system its packages do not install, and its launcher says so and starts nothing.

On Linux, Continuum needs glibc 2.38 or newer, GTK 3 and libsecret; `NEEDS.txt` in its zip names them. It makes no check of its own: on an older system it does not start.

On Windows, Continuum needs 64-bit Windows 10 or newer, and so does Shear Sentinel.

On Android, Continuum needs Android 10 or newer on a 64-bit ARM phone (arm64-v8a).

The SHA-256 of every file is in `SHA256SUMS.txt` on the same page. Put it in the folder with the files you downloaded, then check them:

```sh
sha256sum -c --ignore-missing SHA256SUMS.txt
```

Each file you have must say `OK`. On Windows, `certutil -hashfile <file> SHA256` prints the sum to compare.

The node and miner packs carry their own Node.js runtime. They need no Node.js on the machine and download nothing when they start.

## Run a node

Shear Sentinel is the node. Unpack it and start it:

```sh
./shear-sentinel
```

On Windows, run `shear-sentinel.cmd`. With no option the node joins `shear-mainnet-q1`, keeps the chain in your own data folder and dials the public seeds. A node that listens for others tells the nodes it dials which port it listens on, and they pass its address on. That is on unless you turn it off: `--no-announce` stops the telling from then on, and a node that has the address already may pass it on for up to 30 days after your node last answered it. A node that goes on listening goes on answering: `docs/COMMUNITY-NODE.md` tells how to run one that only dials out. `--datadir` names another folder, and `--help` lists every option. Stop it with Ctrl+C.

A mainnet node:

- listens for other nodes on port 30303 (`--listen` moves it);
- serves wallets on port 44044, on this machine only (`--wallet-listen` opens it to other machines, `--no-wallet-service` turns it off);
- serves a miner program on port 30505, on this machine only (`--miner-listen` moves it, `--no-miner-service` turns it off).

It opens no other port. It sends nothing but the peer link: no reports and no update checks.

The Debian and Arch packages install the unit `shear-sentinel.service`. The unit is installed, not enabled.

For developers: `--network testnet` joins the public testnet, and `--network regtest --regtest-genesis <UTC time>` starts a developer chain of your own.

## Mine

Open the Flux tab of your wallet. It shows your mining tag (claim tag): it starts with `shc1` and is 87 characters long. Give it with `--claim-key`. What you mine is claimed by that wallet, and by nobody else.

ShearK-Miner is started with `shear-k` (Windows: `shear-k.cmd`). The Sentinel packs carry it; the ShearK-Miner packs carry it alone.

### On your own node

With the node running on this machine, mine on its miner port:

```sh
./shear-k --claim-key shc1...
```

`--node host:port` mines on a node on another machine of yours; start that node with `--miner-listen`. A node can also mine by itself:

```sh
./shear-sentinel --solo --claim-key shc1...
```

### On the public pool

The public pool is `pool.shear.digital:3334`, over TLS:

```sh
./shear-k --claim-key shc1... --pool pool.shear.digital:3334 --tls --worker YOUR-WORKER-TAG
```

Keep `--tls`: the miner uses TLS by itself on port 443 only. Put the worker tag from Flux (Generate worker tag) in place of `YOUR-WORKER-TAG`. It is a random name that holds no key, and the pool is told that name and nothing else of you.

A pool may take 0, 0.5, 1, 1.5 or 2 percent of each share you find, and never more. The miner says what the pool takes as it starts, and `--max-fee` sets the most you allow. With `--pickup-key shp1...` (the pickup key your wallet shows) each share's secret is also left at the pool, sealed so that only your wallet opens it.

### Your shares file

The miner keeps the secret of every share it finds in a file in your data folder before it sends the share (with `--solo`, the node does). Your wallet needs that file to claim. Keep it, and keep it private.

## Wallet

Continuum is the wallet, for Windows, Linux, Arch Linux and Android. It reads the chain from a Shear Sentinel: run your own Sentinel on the same machine and the wallet reads it on port 44044, or let it use Shear's public Sentinels or a node you add under Closure. A node that is not on your device sees your IP address, when you sync and each transaction you send through it.

Its tabs:

- **Continuum**: Spendable first, then Pending, then your payment code.
- **Flow**: send and receive.
- **Flux**: mining: Claim, mined shares, your claim tag, worker tag and miner stats.
- **Vortex**: contracts deployed into your wallet.
- **Shearview**: your own history.
- **Closure**: password, backup, restore and the node connection.

A coin is spendable after 9 confirmations.

## The Reserve

The Reserve locks SHE for an epoch. On mainnet an epoch is 150 days: 144,000 blocks, in 16 periods of 9,000 blocks. Each full period's locked return is claimed with its stake claim.

## Network

| | Mainnet |
| --- | --- |
| Network | `shear-mainnet-q1` |
| Ticker | SHE |
| Genesis | 0 SHE, no premine |
| Block time | one block every 90 s on average |
| Proof of work | ShearHash, built on RandomX |
| Send proof | ADMITv3 |
| Peer port | 30303 |
| Wallet service | 44044, this machine only by default |
| Miner service | 30505, this machine only by default |
| Public pool | `pool.shear.digital:3334`, TLS |
| Reserve epoch | 150 days: 144,000 blocks, 16 periods of 9,000 blocks |
| Public seeds | `config/public_hosts.json`, shipped with the node |

## Build from source

To build from source, build the packs the way the release does. On Linux x86-64 the builder needs git, curl, gcc and g++, make, cmake, python3 and Rust (cargo):

```sh
git clone https://git.shear.digital/russell/SHEAR.git
cd SHEAR
bash sentinel/pack/build_linux.sh
```

It downloads the pinned Node.js runtime (`sentinel/pack/NODE-RUNTIME.json`) and the pinned proof verifier source, checks both, and writes `dist/sentinel-pack/`: the tarball and its `.sha256`, a `.deb` and an `.rpm` when `dpkg-deb` and `rpmbuild` are on the builder, an Arch `PKGBUILD`, and `SHA256SUMS`. The pack names its own lowest glibc, read from the files it holds and set by the machine that built it, so build on the oldest system you ship to.

`bash sentinel/pack/build_windows.sh` cross-builds the Windows pack on Linux. It also needs MinGW-w64, the Rust target `x86_64-pc-windows-gnu` and the Rust `rust-src` component.

`sentinel/pack/DEPENDENCIES.md` lists what is inside a pack and what the machine needs.

Continuum is a Flutter app in `wallet/`, built with Flutter 3.44.6. The release workflows in `.github/workflows/` (`wallet-release.yml`, `wallet-linux.yml`) are its build steps.

## Tests

The tests run with `node --test`. Build the native modules first (Rust is needed for one of them):

```sh
bash scripts/randomx_build.sh
make -C crypto/native
node --test tests/test_readme_mainnet.js
```

`npm test` runs every Node.js suite; it takes a long time. The workflows in `.github/workflows/` show what each suite needs.

## Licence and contributing

Shear is released under the MIT License ([LICENSE](LICENSE)).

The Shear concept was inspired by Roy D Herbert, and the Chronoflux Principia.

That line is an attribution. It is not a licence grant.

Shear includes third-party code under its own licences. [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) carries every licence text and copyright line, [LICENSES/](LICENSES/) holds the full licence texts, and every release pack ships the notices. [docs/licensing-audit.md](docs/licensing-audit.md) lists each component and the licensing decisions.

Contributions are signed off under the Developer Certificate of Origin: see [CONTRIBUTING.md](CONTRIBUTING.md).
