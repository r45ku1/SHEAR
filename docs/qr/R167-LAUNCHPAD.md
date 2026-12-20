# R167: the token launchpad, an addable vortice

Built to docs/qr/R09-QUILL-TOKEN-SPEC.md (sections 2.1, 2.2, 2.4, 2.5 and 2.7) and the Technical
Paper ("Confidential tokens": token issuance rules are not part of the launch consensus). Public
copy names the ledger "Shear's Quantum-Immune Ledger Locks" in full.

## What is built

- Rust core, `crypto/native/qr/wallet/src/launchpad.rs` (C-955), in the wallet's native library:
  the creator phrase and secret, fingerprints, token tags, and every check a node makes of a
  creation and of a later issuance, against the registry the wallet holds. C interface
  `shear_lp_*`; 0 is done, any other number a reason (`kQrLaunchpadReasons`).
- JavaScript rule, `crypto/qr/token.js`, and the shared vector `crypto/vectors/qr_launchpad.{json,txt}`
  (`node crypto/vectors/qr_launchpad.mjs`), checked by `crypto/qr_launchpad.test.js`, the Rust
  tests (`crypto/native/qr/wallet/tests/launchpad.rs`) and the wallet (`wallet/test/qr_launchpad_test.dart`).
- Shear's own creator word list, `crypto/qr/creator_words.txt` (SY-24 A): 2,048 plain words of 4 to
  8 letters, a to z, in order, each told apart by its first four letters. Written for Shear; no
  list was taken from elsewhere.
- Wallet: `wallet/lib/qr/qr_launchpad.dart` (binding, registry, vortice key), the tab
  `wallet/lib/qr/qr_launchpad_panel.dart`, the shipped hash `wallet/lib/qr/qr_launchpad_code.dart`
  (`node wallet/tool/launchpad_code.mjs`; `--check` fails when it is stale), and the Vortex wiring
  in `wallet/lib/main.dart`. The creator secret is kept sealed in the wallet file
  (`launchpadCreator`); the phrase is never kept. The stretch runs on a worker isolate
  (`qrCreatorSecretAway`), the tab busy meanwhile; the words are plain, unselectable text; a secret
  that is not kept (a failed save, a tab closed first) is wiped.

## Formats

All digests are SHA-384 as H(domain byte || input) (crypto/qr/suite.js).

| what | form | domain |
|---|---|---|
| phrase checksum | first byte of H(32 phrase bytes) | 0xf5 `creatorSum` (wallet only) |
| phrase | 32 bytes and the checksum byte as 24 numbers of 11 bits, high bit first | |
| creator secret | s = H(bytes), then s = H(s \|\| u32le(i)), i = 1 .. 100,000 | 0xf6 `creatorKey`, 0xf7 `creatorStretch` (wallet only) |
| fingerprint | H(secret \|\| name length \|\| name padded with zeros to 12) | 0x32 `tokenFp` |
| token tag | H(name length \|\| name \|\| fingerprint) | 0x13 `asset` (SHE's is H(3 \|\| "SHE"), never equal by length) |
| code hash | H(id length \|\| id \|\| per file: u16le path length \|\| path \|\| u32le length \|\| content, CRLF as LF) | 0xf8 `vortCode` (wallet only) |
| vortice key | bech32m, prefix `vort`: 1 \|\| id length \|\| id \|\| code hash | |
| registry entry (C interface) | name length, name padded to 12, tag, fingerprint, decimals, u64le maximum, u64le issued: 126 bytes | |

The launchpad's program id is `shear-token-launchpad-v1`; its code is the four files of
`kQrLaunchpadFiles`. Its key changes whenever one of them changes, and the wallet shows a kept
launchpad only while its hash is the shipped one. The new chain downloads no vortice: the v12 key
(`vort1.` with an origin) is refused (`vortice_old`).

Reasons: `token_name`, `token_name_reserved`, `token_name_taken`, `token_tag`, `token_tag_taken`,
`token_decimals`, `token_max`, `token_amount`, `token_levy`, `asset`, `token_unknown`,
`token_auth`, `token_supply`, `token_fixed`, `token_registry`; `phrase_words`, `phrase_word`,
`phrase_checksum`; `vortice_key_*`, `vortice_code`, `vortice_unknown`, `vortice_mint`, `vortice_old`.

## Waits for R10

The chain keeps no token registry and takes no `issue` kind yet. Until it does, the tab reads
`QrTokenRegistry.unknown()`, shows no token, runs every check of a creation or an issuance and
says plainly that nothing was sent; no levy is paid. A token's balance is
`QrWalletLedger.spendableOf(tag)`: the unspent notes the wallet opened from the chain under that
tag that the newest anchor holds, so it is 0 on the launch chain. R10 then adds the `tokenRoot`,
the `issue` kind with its Binius64 proof of the creator's authority, and the wallet's reading of
the registry; the fingerprint and tag above are the forms a node then works out.
