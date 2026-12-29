Shear pool
==========

The Shear mainnet pool (shear-mainnet-q1), with its own Node.js runtime. It stands in front of
a Shear Sentinel node on the same machine, from the same release: that node checks every block
and owns the tip. The pool holds no miner rewards and has no payout. A miner claims.

How far the pool trusts its Sentinel node: the node runs on the same machine as the pool, from
the same release, and the pool's link to it is on loopback. Start the Sentinel node with
--own-peer 127.0.0.1, so that it keeps a place for the pool's link. The link does not prove
which node answers: any process on the machine could take its port or its place (while the
Sentinel node is down, or before it), and the pool would take it for its node. So no other user
of the machine may be able to listen there. Pinning the Sentinel node's link key in the pool's
settings, so that the pool links only to that node, is to come.

Start
-----

Linux:    ./shear-pool
Windows:  shear-pool.cmd

example.sh (Linux and macOS) and example.bat (Windows) are example starts: they set the usual
settings below for a pool on the same machine as its Sentinel node, make its folders in your
own (~/.shear-pool, or %LOCALAPPDATA%\shear-pool), and start the launcher. A fee and the TLS
front are shown in them, not set. Copy one and change what you need.

The pool reads its settings from the environment. With none it opens shear-mainnet-q1 on its
pinned genesis and follows the Sentinel node at 127.0.0.1:30303. It prints one line when it
is up:

  {"event":"listening","book":"shear-mainnet-q1","port":<stratum port>}

The usual settings:

  SHEAR_VERIFY_DIR=<folder>        the proof verifier's private work folder, which also
                                   holds the node's chain (optional, see below)
  SHEAR_STRATUM=3333               the stratum port, on 127.0.0.1
  SHEAR_STRATUM_PROXY=v1           behind the TLS front: read each miner's address from it
                                   (v1: the PROXY v1 line stock nginx sends; v2: a v2 header)
  SHEAR_STATS=127.0.0.1:8088       the read-only stats service (/api/stats)
  SHEAR_SENTINEL=host:port         a Sentinel node other than 127.0.0.1:30303
  SHEAR_SEEDS=host:port,...        other public nodes (config/public_hosts.json): counted among
                                   the nodes online while at the pool's tip, and told the
                                   pool's blocks; a seed's own blocks are taken only while
                                   the link to the Sentinel node is down
  SHEAR_STATS_DIR=<folder>         keep the pool's totals between runs (no worker name)
  SHEAR_POOL_HOST=<host>           the host the public reaches this pool at

Restart the Sentinel node only while the pool is level with it. To see whether it is, compare
"tip" in the stats service's /api/mempool with the height in the line the Sentinel node writes
to its own log each minute, as that line comes: level, they are the same. (The stats service
is there only with SHEAR_STATS set.) README.md in the source says why it matters.

With SHEAR_STRATUM_PROXY the stratum port takes each miner's address from the line or header
the front sends first. The port listens on this machine only, and with the line or header it
takes the address it names: any process on the machine that connects to it could name any
address, or send a header with none (each such connection, and one the front marks UNKNOWN, is
an address of its own).

Without SHEAR_VERIFY_DIR the pool makes a temporary folder of its own and removes it when it
stops: a private folder in the system's temp folder, so its node syncs the chain from the
Sentinel node again at each start, and no share it holds at a stop is kept for the next
start. The service sets /var/lib/shear-pool/verify, which is kept.

A pool with a fee also sets SHEAR_FEE_BPS (50, 100, 150 or 200), SHEAR_FEE_TAG (the owner's
claim-key tag, 96 hex) and SHEAR_FEE_DIR. The secret of each fee is one line of
pool-fee-shares.ndjson in that folder, which the owner's wallet reads to claim it. Keep that
folder as a wallet is kept.

A setting the owner must fix stops the pool with exit 2 and one word on standard error
(natives_missing adds which library), and the service does not start it again:

  book_refused             a book the pool does not serve
  genesis_pinned           a genesis date or pay-code file was given
  book_unready             the mainnet genesis does not build, or no Sentinel node is named,
                           or SHEAR_REGTEST_GENESIS is set (a developer setting: a mainnet
                           pool takes none)
  sentinel_refused, seeds_refused, stats_refused, pool_host_refused, stratum_refused,
  stratum_proxy_refused    that setting is not of its form
  fee_unopened             a fee rate that is not one of the rates, or no tag or folder
  fee_refused              a fee the pool could not open
  fee_folder, stats_folder the fee or stats folder is not the owner's alone
  natives_missing          the ShearHash or the HQC library of this pack is missing or does
                           not load on this machine
  verifier_missing         no proof verifier
  verify_dir_refused       a verifier work folder that anyone else can open or that is not
                           the owner's, that is not a folder, or that is named through a
                           link; or a chain or supply place in it that is a file, a link,
                           another user's or open to anyone else

Anything else exits 1 and the service starts it again. SIGTERM stops it cleanly (exit 0;
exit 1 where a part of it failed to close or its shares could not be written, after it
kept what shares it could).
A stop can take up to a minute: the pool first keeps the shares it still holds and tells
its node of them. Do not kill it before it exits (the service gives it 90 seconds).
README.md in the source names the JSON lines the pool prints for its owner.

The developer book needs no node: SHEAR_NETWORK=shear-regtest-q1.

Service (Linux packages)
------------------------

The .deb and the Arch package install the pool in /opt/shear-pool, the unit shear-pool.service,
and a sysusers file that makes user shear-pool. The unit runs as shear-pool with
/var/lib/shear-pool as its state folder. It is installed, not enabled.

The pool's memory holds each miner's address beside its worker name, so the unit keeps no core
file of a crash and none of the pool in swap (LimitCORE=0, MemorySwapMax=0), and the Linux
launcher starts the pool with ulimit -c 0. On Windows, Node writes no crash dump by default.
Windows Error Reporting local dumps must stay off for the pool's process (no LocalDumps key,
neither for all programs nor for node.exe), as such a dump would hold the same memory. Its
report queue must stay off for it too: with no LocalDumps key a crash still leaves a report
with a small dump of the process in ProgramData\Microsoft\Windows\WER\ReportQueue, and may send
it, unless Windows Error Reporting names node.exe under its ExcludedApplications key (or is
Disabled). Windows also writes memory out to its paging file (pagefile.sys), and no setting
keeps one program out of it, so the paging file must be off on the pool's machine. Hibernation
writes all of memory to disk too (on Windows to hiberfil.sys; on Linux to swap, and
MemorySwapMax=0 does not keep the pool out of it), so hibernation must be off on the pool's
machine (powercfg /hibernate off on Windows; no hibernate or suspend to disk on Linux).

The web server in front
-----------------------

deploy/ holds nginx templates: nginx-stratum-tls.conf (TLS stratum on public port 1111, plain
stratum to the pool on loopback, with each miner's address in a PROXY v1 line, which the pool
holds in memory only and never logs or saves), nginx-mypool.site.conf (the pages in pool/public and the
stats service's own paths under /api/, for a host name you fill in) and
nginx-shear-stats-cache.conf (a one-second cache for /api/stats, which serves no copy past its
second, so a pool that is down or hung reads as down, and the limits of requests for each
viewer, an IPv6 viewer counted by its /48: one a second for the explorer's block answers and
one each two seconds for its circulation answer, fifty for /api/stats, which the cache
answers, so many pages open behind one address are not held back, ten for the stats service's
other paths; and, for all viewers together, a hundred a second for the explorer and two
hundred for the stats service's other paths; 429 past them. Each path takes only the methods
the pool answers there. The site template needs it in /etc/nginx/conf.d/).

The TLS front must hold more miners than the pool's port, which takes 4619 connections, or the
front fills first and the pool's own rules for a full port never run. Each miner takes two of
an nginx worker's connections, and stock nginx gives a worker 768. Set these in nginx.conf
itself (the stream file cannot hold them): worker_rlimit_nofile 32768; in the main context,
and worker_connections 16384; in its events block.

DEPENDENCIES.md says what is in the pack and what the machine needs. LICENSE and
THIRD_PARTY_NOTICES.txt are the licences.
