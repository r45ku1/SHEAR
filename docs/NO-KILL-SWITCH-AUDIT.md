# No kill switch: an audit of the node and the wallet's chain code

This is a reading of the code of Shear Sentinel (the full node of Shear's Quantum-Immune Ledger
Locks) and of the Continuum wallet's chain code, asking one question: can anyone, the project
included, turn the network off, pause it, or decide who may mine, relay or validate?

The answer the code gives is no. Each finding below names the file that shows it, so that anyone
can check it. Where something is a dependency in practice (not in the rules), it is listed under
"What still leans on someone" with what was done about it.

Scope: `crypto/qr/` (the node's rules and its peer layer), `sentinel/src/` (the node as a
program), `wallet/lib/qr/` and `wallet/lib/shear_checkpoint.dart` (the wallet's chain code).
Not read: the native proof verifier and hash sources, the pool server, and the rest of the
wallet (`wallet/lib/` outside `qr/`). That rest holds code that speaks HTTP to hosts of the
project (a pool, nodes, a first-start address); whether a wallet on mainnet still reaches it
was not traced, so nothing below speaks for it.

## 1. No keys of an operator

- The node checks no signature of any operator, has no alert message, no allow-list and no
  deny-list for blocks, shares or transactions. The only fixed values in `crypto/qr/params.js`
  are the genesis of each public network, the opening-note commitment of the testnet, one
  pinned block of mainnet (section 4), and the source commit of the proof system. None of them
  is a key.
- There is no developer fee, no founder address and no payee written into the rules. Mainnet
  opens with no allocation (`crypto/qr/block.js`). What a block pays is worked out from the
  shares in it (`crypto/qr/payout.js`); a pool fee is chosen by whoever makes the share, from a
  fixed list of steps, and no pool is named anywhere (`crypto/qr/share_dag.js`).
- The one figure that moves without a new release, the hash bonus, moves by the ballot of lock
  holders that the rules define, one step an epoch (`crypto/qr/reserve.js`,
  `crypto/qr/payout.js`). No key sets it.

## 2. No remote control

- The node opens one kind of outbound connection: the link to a peer (`crypto/qr/peer.js`).
  It fetches no URL, checks for no update, reads no time server and sends no report
  (`sentinel/src/sentinel.js` says so at its head, and a search of both folders for any other
  network call finds none).
- No message of the peer protocol tells a node to stop, pause or halt. A peer that sends what
  no honest node sends is hung up on, and for ten minutes a link under the same key is not
  taken (a key is an address and port the node dialled, or a port of its own machine; a peer
  that came from afar has a new key with every link). That hold is in memory, of at most 64
  keys, set only by what the peer itself sent, and gone at a restart. No list of peers to
  refuse ships with the node, and none is kept for longer
  (`crypto/qr/peer.js`, `crypto/qr_peer_no_bans.test.js`).
- The program reads its settings from the command line and a config file. From the
  environment it reads where the user's data folder is (`sentinel/src/config.js`) and
  settings of speed and memory that change no rule: `SHEAR_HASH_AHEAD=off` turns hashing ahead
  of time off (`crypto/qr/pow.js`); `SHEAR_HASH_BACKEND`, `SHEAR_VERIFY_LANE_BACKEND`,
  `SHEAR_VERIFY_DATASET` and `SHEAR_VERIFY_DATASET_SPARE_BYTES` choose how hashes are worked
  out and whether the large table is kept in memory (`crypto/hash_lane.js`). The same hash
  comes out whatever they say. On Windows the program puts the folder of its own hash
  library at the front of `PATH`, for itself only (`crypto/shear_hash.js`). A hash worker
  module beside these (`crypto/hash_offloop.js`) reads `SHEAR_HASH_WORKER_TIMEOUT_MS` and
  names that begin `SHEAR_TEST_` or `SHEAR_HASH_LANE_TEST`, which delay or end that worker for
  the tests of its failures; no file of the node, the pool or the miner loads that module (a
  search for its name finds only its tests). The pool in front of a node reads
  `SHEAR_QR_VERIFIER` (where the proof verifier is); the node takes that from `--verifier`.
  (This list is of the node's JavaScript. The sources of the native hash addon and of the
  verifier program were not read for it.) Its status can be asked
  only by the process that started it (`sentinel/src/command.js`); nothing on the network can.

## 3. What can stop one node (and only that node)

A node sets itself to `halted` when its own machine fails it: its store cannot be read or
written, or its state after a block does not match the block's header
(`crypto/qr/node.js`, every place `this.halted` is set). A halted node refuses further blocks
rather than go on with a state it cannot trust. This is local: it is not sent to anyone, no
peer can order it, and the node comes back from its folder at the next start if the cause is
gone. A halted node logs `HALTED` once a minute and does not exit by itself, so its operator
has to look.

A clock that is far wrong also stops a single node from following the chain: headers more than
a few seconds ahead of the machine's clock are refused. Keep the machine's clock right.

## 4. The pinned block protects the past and cannot stop the future

Mainnet pins one block, number 224, by its id (`crypto/qr/params.js`, `pinnedCheckpoint`). The
testnet pins none, and a developer chain has none.

What the pin does (`crypto/qr/node.js`):

- a block at height 224 with another id is refused (`#leavesPin`), on the tip and in headers;
- once a node's own chain holds block 224, a side branch from at or below that height is not
  kept (`#offPin`);
- a chain from genesis that would replace the node's chain and does not reach height 224 is
  not taken (`reorg_checkpoint`).

Every one of these looks at height 224 or below. No check compares a block above the pin with
the pin, so the pin can never refuse or delay a new block on the chain that holds it. It has no
end date, no highest height and no version cut-off: a node of this release goes on taking new
blocks for as long as the rules of the chain stay the same, with no new release and no word
from anyone. The wallet pins the same block and nothing else
(`wallet/lib/shear_checkpoint.dart`, `wallet/lib/qr/qr_wallet_sync.dart`).

A search of the scope for any date, height or version after which the program stops working
found none.

## 5. Anyone may mine

- Mining alone needs a node and the mining tag of one's own wallet: `shear-sentinel --solo
  --claim-key <tag>` (`sentinel/src/solo.js`). No pool, no account, no registration, and no
  other peer needs to agree.
- A share is valid by its work and its commitments. The rules compare no share and no block
  with any named pool or payee (`crypto/qr/share_dag.js`).
- The miner service of a node takes any miner program that reaches it; it listens on its own
  machine unless its operator moves it (`sentinel/src/miner_service.js`).

## 6. The wallet's chain code needs no gateway

This section is of `wallet/lib/qr/` only (see Scope).

- The wallet reads the chain, and sends, over the link to a Sentinel node's wallet service. No
  explorer and no hosted HTTP service is on that path (`wallet/lib/qr/qr_wallet_client.dart`).
- The nodes it uses when the user names none are one public node, a name under one
  registered domain (`wallet/lib/qr/qr_closest.dart`). If that one domain were lost, a wallet
  with no node of its own named would find none until its user names one: see the table below.
- A node of the user's own choosing can be named: "My own node", host and port
  (`wallet/lib/qr/qr_add_node.dart`). A node on the same machine is used first when it answers.
- In this folder HTTP is used for three optional things only: miner figures and share pickup from a pool,
  each against a pool the user can name, and the privacy VPN panel, which speaks to a
  separate app on the same machine (`wallet/lib/qr/qr_privacy_vpn.dart`). Balance, send and
  receive do not use them.

## What still leans on someone, and what was done

| Finding | State |
| --- | --- |
| A node finds its first peers at the seeds that ship with it, or at peers its operator names. | A node keeps the peers it finds and peers tell each other of more, so a node that has been on the network once finds it again with no seed: peer exchange, saved peers, `--seed`, `--connect`, `--proxy` (see `docs/COMMUNITY-NODE.md`, "Finding peers"). A payment of its own goes first to a seed or a node its operator named; while none is up the payment waits about a minute and then goes on by a node it found, so no payment needs a seed. A seed keeps a bounded number of places for nodes that come (24, up to 120 with `--places`): a new node that finds them all taken and knows no other node needs one named (`--peer`, `--seed`). |
| The Sentinel refuses to start when its seed file is missing from the pack, unless `--no-seeds` is given. | Kept: a pack without the file is an incomplete pack. `--no-seeds` with `--seed` or `--peer` goes without it. |
| The wallet offers one public node, and the user can name a node of their own. | A node on the wallet's own machine is used first. |
| The wallet's default node is a name under one registered domain. A wallet with no node of its own named depends on that domain. | "My own node" takes any host and port, and a node on the wallet's own machine is used first. |
| A seed that ships with the node is an address. Its name is dialled in its place only where the shipped file gives it one; a seed with no name has no such second way. | A node that has been on the network once does not need its seeds to stay on it: it dials its saved peers (its own payments wait about a minute for a seed or a named node and then go on by a node it found, see above). An operator can name seeds of their own, by address or by name (`--seed`). |
| A node reached through an onion service sees every such peer at its own machine's address. They share the eight places one address group may hold among the peers that come, and the node sees each as a peer of its own machine. | Documented in the runbook ("Through Tor"): no onion service on a node that serves a pool of its own machine or has `--own-peer`. |
| The wallet's default pool for miner figures is a hosted one. | Optional features only; the pool can be named by the user. |
| A halted node waits for its operator. | Documented in the runbook. |
| A miner on a pool depends on that pool being there. | The miner takes any pool's address, and mines on one's own node with no pool at all. |
| Releases are published with SHA-256 sums and no signature. | `scripts/release/verify-release.sh` checks sums and, when a signature is published, the signature; `docs/RELEASE-VERIFY-AND-MIRROR.md` lists what is needed to sign and mirror. |

## Could not be shown by reading

- That no valid block can make a node's own code throw after the block is taken (which would
  halt that node). None was found; proving there is none needs fuzzing.
- What the native verifier and hash programs do beyond their interfaces.

## What the limits on serving cost an honest node

Two of the node's limits are shared by more than one honest party, and are written down here
so that nobody meets them by surprise. Neither refuses anyone for good.

- The count of blocks sent is kept for an address group (an IPv4 /24, an IPv6 /48), in
  memory. Several nodes behind one such group that sync from the same node in the same hours
  share the one count: past a few times the chain between them, the next ask for blocks is
  answered that there are none for it now, with the link kept, and they sync from the node's
  other peers or a little later, one after the other. One of them that
  keeps asking can keep the count spent for the others of its group. The same holds where
  every peer is seen at one address that is not the machine's own (a container whose
  published port shows each peer at the gateway's address).
- Peers that reach a node through an onion service, or a proxy on its machine, are seen at
  the machine's own address. Each such link has a count of its own, so one of them cannot
  spend another's; a peer that comes again there begins a new count, and what holds it is
  the rate of blocks and bytes of each link, and the eight places such peers share.
- What a node tells of its address book is the same short list to every asker for a day. Two
  asks on the same day, at two addresses of one node, give the same list, so they show the two
  addresses to be one node.
