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

How it hashes
  The miner hashes the fast way, on the full dataset. When the machine does not
  have enough free memory for that, it hashes the light way and says so in one
  line as it starts.

How many threads
  One miner uses your whole rig: every thread the machine can run, and fewer only
  when the memory cannot hold them. --threads <n> or -t <n> uses that many, a whole
  number from 1 to 256. SHEAR_THREADS=<n> sets the same count, and the option wins.
  The fast way keeps one 260 MiB dataset and one 128 MiB cache, plus about 2 MiB
  for each thread. The light way keeps about 130 MiB for each thread. When the
  count you give is above the machine's cores, or above what its memory can hold,
  the miner says so as it starts and still uses that count.
  Updating: close your old miner windows, then start the new one.

The window
  In a terminal the miner redraws about once a second. Speeds are in Rho/s.
  A picture of the window shows the worker name.
  --plain prints a plain line once a minute, and one line for each event.
  When this miner finds a block the window says BLOCK FOUND!! and that Sentinels
  are committing it. When the pool's next job is built on that block, the window
  says "Committed to the chain: the next block is being built on yours".
  The pool only passes work and shares along. A figure the miner does not have
  is left out of the window.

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
  Linux: a 64-bit x86 system with glibc 2.39 or newer.
  Debian 12 and Ubuntu 22.04 are not supported in this release: there shear-k says so and
  starts nothing.
  The Node.js runtime also loads the system's libstdc++ and libgcc_s. Windows: 64-bit Windows 10 or later.

LICENSE is Shear's licence (MIT). THIRD_PARTY_NOTICES.txt holds the licence of every other
part inside.
