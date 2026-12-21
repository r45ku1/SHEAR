# Start paths and the network they name

Raskul, row 1 (2 Nov 2026): a node names its network. `node/src/node.js` refuses an unset or
empty `SHEAR_NETWORK` (exit 2, `network_missing`), and so does the pool (`pool/src/main.js`),
which also refuses any book but `shear-testnet-v12`, the one it serves (`network_unserved`).
A unit that starts either one sets `RestartPreventExitStatus=2`, so a boot refusal stops the
unit once instead of restarting it every few seconds.

This list holds the two entries themselves and every tracked file outside test code that
starts `node/src/node.js` or `pool/src/main.js`, or tells a reader to (`npm run node`,
`npm run solo`, `npm run pool`).
`tests/test_network_named_inventory.js` fails when a new file like that is not listed, when a
listed file no longer matches, when an entry's "Names network" is not what the file does, and
when any entry says "no": a start path that names no network is fixed or retired.

Kinds: `unit` (systemd unit), `launcher` (pack start script), `doc` (every fenced code line
that starts a node or pool names the network first, and every inline start command names it
in the same span), `script` (the same, for a whole script),
`entry` (the process itself refuses), `help`, `wallet`, `npm` (refusals in
`node/tests/test_npm_scripts_name_network_v12.js`), and four that start nothing here:
`packer` (copies `node.js` into a pack), `import` (imports `node.js` as a module), `note`, and
`site` (pages served from main, checked there by `site/tests/test_site_node_starts.js`).

| Path | Kind | Names network | How |
|---|---|---|---|
| `package.json` | npm | yes | `node` and `solo` start `node.js`, `pool` starts `pool/src/main.js`; each refuses without `SHEAR_NETWORK` |
| `node/src/node.js` | entry | yes | refuses an unset or empty `SHEAR_NETWORK` (`network_missing`, exit 2) at boot |
| `pool/src/main.js` | entry | yes | `poolNetworkGate` refuses `network_missing` / `network_unserved` (exit 2) before the hash check |
| `node/src/help.js` | help | yes | "SHEAR_NETWORK required"; the solo recipe exports it |
| `wallet/lib/shear_closure.dart` | wallet | yes | starts its node with `'SHEAR_NETWORK': kBookMagic` |
| `deploy/shear-pool.service` | unit | yes | `Environment=SHEAR_NETWORK=shear-mainnet-q1` |
| `node/pack/shear-node.sh` | launcher | yes | exports `SHEAR_NETWORK` (testnet-v12 unless the user names one) before `node.js` |
| `node/pack/shear-node.cmd` | launcher | yes | sets `SHEAR_NETWORK` (testnet-v12 unless the user names one) before `node.js` |
| `node/pack/shear-node.bat` | launcher | yes | same as `shear-node.cmd` |
| `README.md` | doc | yes | the build check, the run block and the solo block name `shear-testnet-v12` |
| `docs/V12-DISTRO-PACKS.md` | doc | yes | the `--print-config` check names `shear-testnet-v12` |
| `docs/MAINNET.md` | doc | yes | no code block; the inline start names `SHEAR_NETWORK=shear-v1` |
| `pool/README.md` | doc | yes | installs `deploy/shear-pool.service` from the repo root; its inline starts name `shear-testnet-v12` |
| `node/pack/README.md` | doc | yes | its code blocks start no node |
| `artifacts/fleet-tip-stall-fix-summary.md` | doc | yes | no code block; a fix summary |
| `docs/r70-pq-genesis-plan.md` | doc | yes | no code block; a table names `pool/src/main.js` as a file, not a command |
| `wallet/RELEASES.md` | note | n/a | release notes for past wallet cuts; a record, not instructions |
| `node/pack/zip_node.py` | packer | n/a | packs `node.js` and the launchers above |
| `node/pack/bundle_modules.py` | packer | n/a | walks the imports of `node.js` and `pool/src/main.js` |
| `node/pack/pack_macos.sh` | packer | n/a | packs `node.js` |
| `wallet/pack/pack_linux_de.sh` | packer | n/a | packs `node.js` beside the wallet |
| `wallet/pack/stage_macos_sidecar.py` | packer | n/a | stages `node.js` beside the wallet |
| `wallet/pack/zip_windows.py` | packer | n/a | packs `node.js` beside the wallet |
| `wallet/pack_macos.sh` | packer | n/a | checks `node.js` is inside the app |
| `scripts/ci/debian-fedora/inside.sh` | packer | n/a | `node --check` of `node.js` and `pool/src/main.js`; with `SHEAR_CI_RELEASE=1` packs the node release zip; starts neither |
| `scripts/v12-genesis-cut.mjs` | import | n/a | imports `defaultDataDir` from `node.js` |
| `pool/src/pool_datadir.js` | import | n/a | imports `defaultDataDir` from `node.js` |
| `site/boot/index.html` | site | n/a | served from main; checked there |
| `site/docs/content.js` | site | n/a | served from main; checked there |
| `site/mine.html` | site | n/a | served from main; checked there |
| `site/node/index.html` | site | n/a | served from main; checked there |

## Retired (Raskul, 3 Nov 2026)

- `deploy/shear-pool-v4.service` (no network named) and `pool/deploy/shear-pool.service`
  (the closed `shear-testnet-v4`) are deleted. The pool unit is `deploy/shear-pool.service`.
  `deploy/STRATUM_CHECKLIST.md`, `deploy/reload-stratum-units.sh` and `pool/README.md` point
  at it, and the reload tool refuses a unit with no served network before it restarts.
- A live pool unit must set `Environment=SHEAR_NETWORK=shear-testnet-v12` before this change
  is deployed, or the pool will not start (and with `RestartPreventExitStatus=2` it stops once).

## Retired with the old node and the C miner

- `deploy/shear-node.service`, `deploy/shear-p2p.service` and `scripts/packaging/shear-node`
  started `node/src/node.js`, which the new chain does not have, and are deleted. The node is
  the Shear Sentinel, with its own unit (`sentinel/pack/shear-sentinel.service`).
  `deploy/STRATUM_CHECKLIST.md` and `deploy/reload-stratum-units.sh` described the old
  cleartext stratum on :1111 and are deleted too. `deploy/shear-pool.service` starts the
  mainnet pool (`shear-mainnet-q1`).
