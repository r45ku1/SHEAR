# Shear wallet 0.72

GUI (Flutter) and CLI. Same identity, same encrypted `shewall.bin`, same book magic `shear-testnet-v12`.

Tabs: Continuum, Flow, Resistance, Vortex, Shearview, Closure. The Reserve lives under Vortex.

Backup file: encrypted `shewall.bin`. Offer `she1` when someone pays you. Incoming coin lands on a revolving `ssa1` dest. Rest-frame `shear1` stays in Closure.

Mine with **Copy dest**: the Continuum `ssa1` shown on screen (Copy dest copies that mailbox; it does not mint a new one). Log ShearK in as `ssa1.worker`. A found block seals hash bonus (no 1% fee) and your pot share after the 1% fee to that `ssa1`.

Pool: public `stratum+ssl://pool.shear.digital:443`. Cleartext migrate `pool.shear.digital:1111` (cleartext TCP). Localhost solo stays cleartext TCP. Magic: `shear-testnet-v12`.

Continuum is spendable, pending transfers until nine confirmations, and Copy ID. It reads a node at `127.0.0.1:18332`, or Connect Bare when no node is on this device. The node returns every note sealed to your dest, including seals from while the wallet was closed. Spendable is an opened coin with 9 confirmations. A pool balance does not raise that sum. Open-round hashes stay pending until the next sealed block. Shearview lists your landings (height, from/to, date, amount, snippet); tap a row for full Resistance detail. Hash bonus and the pot share sit in the blockfound row. The pool does not hold them for a later send. This wallet does not mine. Public pool HTTP submit is an advanced toggle. `shear restore` opens the password-sealed `shewall.bin`. Node pin: Shear Sentinel v19 (product 19.0). Wallet pin is Continuum 0.72. Build it from `wallet/` in this tree. Git tag `v16` stays on the same commit as tag `0.66`. How-to: https://shear.digital/docs/#/surfaces

Windows, Linux, Arch, Fedora, and Android: build Continuum 0.72 from `wallet/` in this tree. This cut has no macOS disk image. Do not invent or upload one from Windows.

| Platform | Install |
|----------|---------|
| Windows | Build from `wallet/`, run `shear_wallet.exe` |
| Linux | Build from `wallet/`, run `./shear_wallet` |
| Arch | Build from `wallet/` (the tree includes `PKGBUILD`) or run `./shear_wallet` |
| Fedora | Build from `wallet/`, run `./shear_wallet` |
| Android | Sideload the APK you built (`com.shear.shear_wallet`). Debug-signed 0.65/0.66: export, uninstall, then install this release-signed APK once |
| macOS | Parked. This cut has no disk image. Do not invent or upload one from Windows |

## CLI

```bash
cd wallet
dart run bin/shear.dart help
dart run bin/shear.dart create --store ./session.json --password-file ./pw
dart run bin/shear.dart dest --store ./session.json --password-file ./pw
dart run bin/shear.dart send --to she1… --amount 0.001 --password-file ./pw
dart run bin/shear.dart vote --choice hold --password-file ./pw
dart run bin/shear.dart rewards
dart run bin/shear.dart vortex create --id mydapp --origin https://host/dapp.json --source-file ./dapp.json
dart run bin/shear.dart backup --out shewall.bin --password-file ./pw
dart run bin/shear.dart restore --file shewall.bin --password-file ./pw
```

Closure backup/restore is the **same** `exportEncryptedShewall` / `importEncryptedShewall` path as the GUI. A v1 (PBKDF2) `shewall.bin` still opens and reseals to v2 (Argon2id). Password never belongs on argv.

GUI-only: theme toggle, biometrics, camera QR. Everything else has a CLI command (`shear help`).

The 0.72 prebuilt is not published yet; build from source. A `flutter run` debug build is much hotter on CPU/fans; idle Continuum in a release build stays quiet while still following the live tip.

Idle 0.48 polls the tip every ~4s when nothing moved; 1s only when the tip, a pending receive, or history is behind.

Mainnet is `shear-mainnet-q1`, a network of Shear's Quantum-Immune Ledger Locks, and the wallet's default network. A mainnet node serves wallets on port 44044; a `shear-testnet-q1` node serves them on port 2974.
