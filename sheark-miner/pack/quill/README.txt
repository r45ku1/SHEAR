ShearK-Miner: the miner of Shear's Quantum-Immune Ledger Locks.

This folder holds everything the miner runs: its own Node.js runtime (runtime/), the program,
and the ShearHash and HQC modules. It downloads nothing when it starts, and it needs no
Node.js on the machine.

Start mining on a pool
  1. Open your wallet's Flux tab. It shows your claim tag (it starts with shc1 and is 87
     characters long) and your worker tag (Generate worker tag).
  2. Open example.sh (Linux) or example.bat (Windows) in a text editor. Put the claim tag in
     CLAIM_KEY, the worker tag in WORKER and the pool's host in POOL.
  3. Run it:   ./example.sh        (Windows: double-click example.bat)

  What you mine is claimed by that wallet, and by nobody else. Your wallet finds your miner
  at the pool by the worker tag: a random name that holds no key.

  The example mines on mainnet, and connects to the pool on port 3334, with TLS, the pool's
  certificate checked. Its shear-k lines say --tls, so a port put in its place is TLS too:
  the example never connects in the clear. Until all three are put in, it starts nothing and
  says what to edit.

All options
  Linux:    ./shear-k --help
  Windows:  shear-k.cmd --help

The pool's share
  A pool may take 0, 0.5, 1, 1.5 or 2 percent of each share you find, and never more. The
  miner says what the pool takes as it starts. --max-fee sets the most you allow (default 2);
  the miner does not mine on a pool that asks more.

Your shares file
  The miner keeps the secret of every share it finds in a file in your data folder before it
  sends the share. Your wallet needs it to claim. Keep it, and keep it private. --shares
  names another file, --datadir another folder.

  With --pickup-key (your wallet's pickup key, shp1...) each secret is also left at the pool,
  sealed so that only your wallet opens it, and your wallet fetches it by itself. A pickup
  key needs the TLS connection the example uses.

What it sends
  The pool is told your worker tag and nothing else of you. The miner sends nothing but the
  pool link (and, with a pickup key, the sealed secrets): no reports, no update checks.

Mining on your own node
  Without --pool the miner mines on the miner port of a Shear Sentinel node of yours
  (--node host:port). The Shear Sentinel pack carries the node.

What the machine needs
  Linux: a 64-bit x86 system with glibc; the Node.js runtime loads the system's libstdc++
  and libgcc_s, which every glibc system has. Windows: 64-bit Windows 10 or later.

LICENSE is Shear's licence (MIT). THIRD_PARTY_NOTICES.txt holds the licence of every other
part inside.
