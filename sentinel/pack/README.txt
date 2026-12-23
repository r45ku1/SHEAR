Shear Sentinel: a full node of Shear's Quantum-Immune Ledger Locks, with ShearK-Miner.

This folder holds everything the node and the miner run: their own Node.js runtime (runtime/),
the two programs, the ShearHash and HQC modules, the proof verifier and the public seed list.
It downloads nothing when it starts, and it needs no Node.js on the machine.

Start
  Linux:    ./shear-sentinel
  Windows:  shear-sentinel.cmd (or a double-click on it)

  example.sh (Windows: example.bat) starts the node on mainnet, with the port for wallets written out. Open
  it in a text editor, put your data folder in DATADIR, then run it.

  On Linux it needs glibc 2.39 or newer.
  Debian 12 and Ubuntu 22.04 are not supported in this release: there the programs say so
  and start nothing.
  On Windows it needs 64-bit Windows 10 or newer.

  With no option the node joins mainnet (shear-mainnet-q1): it needs no setup. It keeps the chain in
  your own data folder, dials the public seeds, and says what it is doing in its window: a
  "node up:" line, then its height and its peers once a minute. Stop it with Ctrl+C.
  --help lists the options. --network testnet joins the public testnet (shear-testnet-q1).
  A developer chain of your own (regtest) starts like this:

    ./shear-sentinel --network regtest --regtest-genesis 2026-12-20T00:00:00Z --datadir ./regtest

  Every node of one developer chain uses the same --regtest-genesis time.

What it does on the network
  It listens for other nodes on one port (mainnet 30303, testnet 2690; a regtest node
  listens on this machine only, port 30603). --listen changes it. With --proxy the node
  listens on this machine only, unless --listen names another address. Wallets on this machine
  read the chain from it on a second port (mainnet 44044, testnet 2974, regtest 30604).
  To serve wallets on other machines too, give --wallet-listen 0.0.0.0:44044; to serve
  none, --no-wallet-service. A miner program (ShearK-Miner, below) mines on it on a third
  port, on this machine only (mainnet 30505, testnet 30405, regtest 30605); --miner-listen
  moves it, --no-miner-service turns it off. A miner on another machine is given a payment or a
  share to mine 15 seconds after it came into the open here; one on this machine at once, and a
  miner that comes through a proxy or a tunnel on this machine counts as one on it.
  It has no RPC, no stratum and no other socket. It dials the public seeds in config/public_hosts.json;
  --no-seeds goes without them, --peer names a node to connect to, --seed adds a
  seed of your own. A seed given by name is looked up by this machine's own name service
  (through the proxy, with --proxy). The shipped seed has a name too, which is tried when its
  address does not answer: what answers for the name is the seed only at the shipped address,
  and at any other address, and always with --proxy, a node this one found. It keeps the nodes it finds (peers.json in its chain folder) and its
  peers tell it of others, so it finds the network again when the seeds are gone. It sends nothing but
  the peer link: no reports, no update checks.
  A node that listens for others tells the nodes it dials which port it listens on, and a
  node that has reached it passes its address on to nodes that ask: the address becomes
  known as one that runs a Shear node. This is on unless you turn it off. --no-announce
  stops the telling from then on; a node that has the address already may pass it on for up
  to 30 days after this node last answered it, and may keep it for its own dials longer. A
  node that goes on listening goes on answering. --listen
  127.0.0.1:30303 makes a node that only dials out; a node behind --proxy never tells.
  A payment a wallet hands in here is handed on first to a node you named with --peer and to
  no other; if you named none, to a seed (the shipped one, or yours: --seed). That node sees this node's
  address and the payment together, and this node shows the payment to all its peers itself
  after a wait, the nodes it found among them: where no other node dials this one, they see
  it come from here first. (One that another node has given this node a copy of meanwhile is handed on as
  any payment this node passes on.) While no such node is up the payment waits here for about
  a minute; then the node hands it to a node it found through its peers (or, where you named
  a node, to a seed), so that no payment
  stays behind (that node too sees this node's address and the payment together), and with
  no such node either it shows the payment itself. So whoever can keep
  this node from its seed or named nodes for a minute gets its payments handed to a found
  node first; two nodes named with --peer, or a second seed (--seed) where none is named,
  make that less likely. A seed keeps a bounded number of places (below): a node that finds
  them taken has no such node up, and for it the minute's wait and the found node are the rule
  for every payment, until it has a place or you name a node. A node with no seed and
  no named peer hands its payments to the nodes it found at once.
  A node keeps 24 places for nodes that come to it. --places (24 to 120) gives a seed, which
  new nodes come to first, more; with 120 it may hold about 2 GiB for its peers, where a
  node with 24 may hold about 0.5 GiB.
  --own-peer names an address whose peers this node trusts as its own, such as a pool beside
  it. 127.0.0.1 covers everything that comes through an onion service or a proxy on this machine
  too: do not name it on a node that is reached that way.
  A node that is stopped drops the payments and shares it holds that are not in the open yet.
  Continuum 11.3.0 hands its payment in again to the same node when it is back on it; an
  older wallet frees the notes of such a payment by itself after some minutes.

Catching up with the chain
  A new node first takes the whole chain from its peers. While it does, it checks proofs and
  hashes beside its own work, on one thread fewer than the machine has cores (8 at most), so
  that a wallet on the same machine stays quick. --sync-threads sets that number (1 to 64):
  lower it on a machine that does other work, raise it on one that only runs the node.
  Memory: the hashes are made on 4 threads at most, and each one that has been used keeps
  about 130 MiB while the node runs (about 520 MiB with 4); the proof verifier takes about
  1.1 GB more while it checks, and more on more threads. With less memory free the node
  uses fewer threads for hashes; with less than about 640 MiB free at the start it uses
  none and makes the hashes itself, and a wallet on the machine waits longer for its
  answers meanwhile. The proof of each payment that comes in is checked by a process of its
  own: about 330 MiB for a payment, about 1 GiB for a batch of 8, and two at once only on
  four cores or more with 2.5 GiB free. The verifier writes short-lived files in the chain folder (verify/),
  which it removes.

Where it keeps its data
  --datadir, or your own data folder when none is named. Each network has its own folder
  in it. With --solo, solo-shares.jsonl in that folder holds the secret of every share
  your node mined: your wallet needs it to claim them. Keep it, and keep it private.
  It has one line for each share, in the order they were found: the secret, the share's
  commitment, its tier, its id and its height, so whoever reads it knows what you mined.
  The node's log gives a count of shares now and then, and the height of each block mined:
  it names each block this machine found, so do not post it if you want that kept private.

Mining with ShearK-Miner
  shear-k mines on your node's miner port with every core the ShearHash module uses. Give it
  the mining tag your wallet shows (shc1..., 87 characters): what you mine is claimed by that
  wallet, and by nobody else. With the node running on this machine:

    ./shear-k --claim-key shc1...        (Windows: shear-k.cmd ...)

  That mines on mainnet; add --network testnet for the public testnet, or --network regtest for
  a developer chain.

  example-miner.sh (Windows: example-miner.bat) mines on mainnet on a pool. Open it in a text
  editor and put in your claim tag, your worker tag and the pool's host; until then it starts
  nothing and says what to edit.

  --node host:port mines on a node on another machine of yours (start that node with
  --miner-listen). --worker names this machine; it is never an address. The miner keeps the
  secret of every share it finds in sheark-shares.jsonl in your data folder before it sends
  the share: your wallet needs it to claim. Keep it, and keep it private. On a node it sends
  nothing but the node link. On a pool it sends the pool link and, when you give a pickup key,
  the sealed secrets of your shares to that pool's web address. Either way: no reports, no
  update checks.

Linux service
  The deb, rpm and Arch packages install the program in /opt/shear-sentinel and the unit
  shear-sentinel.service. The unit is installed, not enabled. It runs as user shear with
  /var/lib/shear as its data folder, and does not restart by itself. A package upgrade leaves a
  running node as it is, on the program it was started from: start it again after the upgrade
  (systemctl restart shear-sentinel).

DEPENDENCIES.md lists what is inside and what the machine must have.
LICENSE is Shear's licence (MIT). THIRD_PARTY_NOTICES.txt holds the licence of every
other part inside.
