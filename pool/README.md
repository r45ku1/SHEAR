# Shear pool

This is the Shear pool. The locks are Shear's Quantum-Immune Ledger Locks.

A stranger can clone this repository and run the pool on the developer book. The pool listens on this machine only. It does not hold miner rewards, and it has no payout. A miner claims. A share may opt in to a fee of 0, 0.5, 1, 1.5, or 2 percent. Any other rate is refused. A fee of zero carries no pool commitment.

## Books

The pool accepts only these books:

- `shear-testnet-q1`
- `shear-mainnet-q1`
- `shear-regtest-q1`

`shear-regtest-q1` starts on its own, on the developer node. Given `SHEAR_SENTINEL` and `SHEAR_REGTEST_GENESIS` it runs in front of a Sentinel node of a developer chain instead (see below). `shear-mainnet-q1` is the book when `SHEAR_NETWORK` is unset. It starts on mainnet's pinned genesis when `SHEAR_SENTINEL=host:port` names its Sentinel node (that node's peer port). It takes no `SHEAR_GENESIS` and no pay file: its ledger opens empty, and a start that names either exits 2 and prints `book_unready`. `shear-testnet-q1` starts when `SHEAR_GENESIS` is the genesis time, written `YYYY-MM-DDTHH:MM:SSZ`, `SHEAR_GENESIS_PAY_FILE` is a file of one pay-code line, and `SHEAR_SENTINEL` names its Sentinel node. The pool opens that genesis in memory. It does not open a sentinel's chain folder. The proof verifier is `shear-qr-binius-spend`. `SHEAR_QR_VERIFIER` names that program when it is not in the source tree; the pool then runs that program and no other. With it unset, the pool looks where the Sentinel node looks: beside the Sentinel program (`sentinel/bin`), then the source tree's build (`crypto/native/qr/binius-spend/target/release`). `SHEAR_VERIFY_DIR` is a private folder for its work files. Without those two settings the process exits 2 and prints `book_unready`. Any other name exits 2 and prints `book_refused`.

## Run the developer book

From the repository root, with Node.js:

```
SHEAR_NETWORK=shear-regtest-q1 SHEAR_STRATUM=3333 node pool/src/main.js
```

The process prints one line on standard output and keeps running:

```
{"event":"listening","book":"shear-regtest-q1","port":3333}
```

Leave `SHEAR_STRATUM` unset, or set it to `0`, to let the system choose a free port. The listening line reports that port.

## Run the developer book in front of a Sentinel node

A Sentinel node of a developer chain is started with `--network regtest --regtest-genesis <time>`. Give the pool that node and the same time:

```
SHEAR_NETWORK=shear-regtest-q1 SHEAR_SENTINEL=127.0.0.1:30603 SHEAR_REGTEST_GENESIS=YYYY-MM-DDTHH:MM:SSZ SHEAR_VERIFY_DIR=verify SHEAR_STRATUM=0 node pool/src/main.js
```

`SHEAR_REGTEST_GENESIS` is the genesis time of that chain, written `YYYY-MM-DDTHH:MM:SSZ`, exactly as the node's `--regtest-genesis`. The pool then opens a node of that chain in memory, as it does for the public books: it checks every block, share and proof with the proof verifier and ShearHash, reads the wall clock, follows the Sentinel node's tip, and gives work only while it is level with that node. Without `SHEAR_SENTINEL`, or with a time that is not written that way, the process exits 2 and prints `book_unready`. The setting is for `shear-regtest-q1` only: any other book given it exits 2 and prints `book_unready`.

The proof verifier is the program `shear-qr-binius-spend`, found by the Sentinel node's own rule (`sentinel/src/verifier_place.js`). With no `SHEAR_QR_VERIFIER`, as in the lines here, the pool takes the one beside the Sentinel program (`sentinel/bin`, where a pack puts it), and else the one this source tree builds (`crypto/native/qr/binius-spend/target/release`). `SHEAR_QR_VERIFIER=<path>` names another program: that program is used, never another in its place, and when no file is at that path the process exits 1 and prints `verifier_missing`. A path that is not absolute is read from the folder the pool is started in.

## Run mainnet

From the repository root, with the pool's Sentinel node (a mainnet node's peer port is 30303):

```
SHEAR_SENTINEL=127.0.0.1:30303 SHEAR_VERIFY_DIR=verify SHEAR_STRATUM=0 node pool/src/main.js
```

The listening line names `shear-mainnet-q1`. A worker name logs in the same way as on the developer book.

`pool/example.sh` and `pool/example.bat` make this start with the settings written out. Put the Sentinel node's peer address in `SENTINEL` and the verifier's folder in `VERIFY_DIR`; until then they start nothing and say what to edit.

Start that Sentinel node with `--own-peer 127.0.0.1`. The pool dials its node and has no peer port of its own, so the node knows it only by the address it comes from. With that setting the node keeps one place for a peer from this machine that no other address can fill, and reads what it sends at once, so a crowd of other peers never shuts the pool out of its own node. The setting trusts every program on the machine as that peer: run the pool and its Sentinel on a machine you alone use. The node does not yet prove to the pool which node it is; on loopback the pool reaches the node it was pointed at, and pinning the node's link key is later work.

## Run the public testnet book

From the repository root, with the genesis time, the pay-code file and the pool's Sentinel node (a testnet node's peer port is 2690):

```
SHEAR_NETWORK=shear-testnet-q1 SHEAR_GENESIS=YYYY-MM-DDTHH:MM:SSZ SHEAR_GENESIS_PAY_FILE=pay.txt SHEAR_SENTINEL=127.0.0.1:2690 SHEAR_VERIFY_DIR=verify SHEAR_STRATUM=0 node pool/src/main.js
```

The pay file is one line and the process does not print it. The listening line names `shear-testnet-q1`. A worker name logs in the same way as on the developer book. The job is for that genesis.

## Log in

Connect to `127.0.0.1` on the listening port and send one JSON line:

```
{"worker":"rig1"}
```

The worker name is 1 to 32 characters: letters, digits, `_`, and `-`. An address, a key, a signature, a password, or any extra field is refused, and the connection is hung up. A refused connection may try again.

On a good login the pool sends one job. The job's block size, claim room, epoch length, and vote cutoff are the figures the node reported when the job was made. The pool does not choose those numbers.

## Stats

The pool counts what it sees of each worker name: the shares it took, the shares it refused, the stale ones, the blocks among them, and a hashrate reckoned from the work of the shares it took over the last ten minutes. The counts are kept in memory and begin again when the pool starts. They are what this pool saw. The pool holds no coins, and a miner's credit is on the chain.

Set `SHEAR_STATS=127.0.0.1:8088` to start a small read-only HTTP service for those counts. It listens on this machine only, and any other address is refused. Put a web server in front of it for the public; `pool/deploy/nginx-mypool.site.conf` is an example. The listening line then also reports `stats`, the port.

- `GET /api/stats` gives the pool as a whole: miners connected, connections, hashrate, shares taken, stale and refused, blocks, the book and the height. It names no worker.
- `GET /api/miner/<tag>` gives one worker name: `tag`, `connected`, `connections`, `hashrate`, `accepted`, `stale`, `refused`, `blocks`, `blocksSession`, `firstSeen`, `lastSeen` and `since`. Times are Unix milliseconds. A name the pool has not seen gets 404 and `unknown_miner`.

A name is matched exactly as it was given at login: `Rig1` and `rig1` are two miners. A worker name is not a secret, and anyone who knows it can read its figures. It is not a wallet either: the service holds no address, key or pay code, writes no log and reads no client address. Any other path gets 404, and any method but `GET` gets 405.

Set `SHEAR_POOL_HOST=pool.example.org` as well, the host the public reaches the pool at, and the service also answers a wallet that checks the pool. `POST /api/mineview/challenge` gives `ok`, `poolHost` and `poolFee`, the fee the pool opened. The wallet takes the pool only when `poolHost` is the host its user set. Nothing of the request is read, and the answer is the same for everyone.

## Miner

ShearK-Miner builds a share from that job. Give it only the claim key's public tag. The steps are in `sheark-miner/README.md`.

## Testnet label

Public testnet pages carry this corner label: Public Testnet: Shear v13 (Shear's Quantum-Immune Ledger Locks).
