Shear Sentinel: a full node of Shear's Quantum-Immune Ledger Locks, with ShearK-Miner.

This folder holds everything the node and the miner run: their own Node.js runtime (runtime/),
the two programs, the ShearHash and HQC modules, the proof verifier and the public seed list.
It downloads nothing when it starts, and it needs no Node.js on the machine.

Start
  Linux:    ./shear-sentinel
  Windows:  shear-sentinel.cmd (or a double-click on it)

  example.sh (Windows: example.bat) starts the node with its mainnet ports written out. Open
  it in a text editor, put your data folder in DATADIR, then run it.

  With no option the node joins mainnet (shear-mainnet-q1): it needs no setup. It keeps the chain in
  your own data folder, dials the public seeds, and says what it is doing in its window: a
  "node up:" line, then its height and its peers once a minute. Stop it with Ctrl+C.
  --help lists the options. --network testnet joins the public testnet (shear-testnet-q1).
  A developer chain of your own (regtest) starts like this:

    ./shear-sentinel --network regtest --regtest-genesis 2026-12-20T00:00:00Z --datadir ./regtest

  Every node of one developer chain uses the same --regtest-genesis time.

What it does on the network
  It listens for other nodes on one port (mainnet 30303, testnet 2690; a regtest node
  listens on this machine only, port 30603). --listen changes it. Wallets on this machine
  read the chain from it on a second port (mainnet 44044, testnet 2974, regtest 30604).
  To serve wallets on other machines too, give --wallet-listen 0.0.0.0:44044; to serve
  none, --no-wallet-service. A miner program (ShearK-Miner, below) mines on it on a third
  port, on this machine only (mainnet 30505, testnet 30405, regtest 30605); --miner-listen
  moves it, --no-miner-service turns it off. It has no RPC, no stratum and no other socket. It dials the public seeds in config/public_hosts.json;
  --no-seeds goes without them, --peer names a node to connect to. It sends nothing but
  the peer link: no reports, no update checks.

Where it keeps its data
  --datadir, or your own data folder when none is named. Each network has its own folder
  in it. With --solo, solo-shares.jsonl in that folder holds the secret of every share
  your node mined: your wallet needs it to claim them. Keep it, and keep it private.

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
  the share: your wallet needs it to claim. Keep it, and keep it private. It sends nothing
  but the node link: no reports, no update checks.

Linux service
  The deb, rpm and Arch packages install the program in /opt/shear-sentinel and the unit
  shear-sentinel.service. The unit is installed, not enabled. It runs as user shear with
  /var/lib/shear as its data folder, and does not restart by itself.

DEPENDENCIES.md lists what is inside and what the machine must have.
LICENSE is Shear's licence (MIT). THIRD_PARTY_NOTICES.txt holds the licence of every
other part inside.
