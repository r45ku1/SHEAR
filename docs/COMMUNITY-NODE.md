# Run your own Shear Sentinel node

A Shear Sentinel is a full node of Shear's Quantum-Immune Ledger Locks: it checks every block,
share and proof itself and takes no one's word for the chain. The network is the nodes people
run. No node is special, and none is needed by the others: this page is how to add yours, how
it finds the others again when the seeds it ships with are gone, and how a wallet, a miner and a pool
use it with no service of anyone else's in between.

What a node needs: a 64-bit Linux or Windows machine, a few GB of memory, disk for the chain,
and a clock that is right. It needs no account and no permission.

## One command

Get the release files and `SHA256SUMS.txt` from any place that publishes them (they are the
same bytes everywhere; `docs/RELEASE-VERIFY-AND-MIRROR.md` says how to check that). The
installer below checks the SHA-256 of the file before it unpacks it and stops when it differs.

**Linux, as a service (systemd):**

```sh
sudo bash install-linux.sh shear-sentinel-<version>-linux-x64.tar.gz --start
```

The pack goes to `/opt/shear-sentinel`, the chain to `/var/lib/shear`, and the node runs as
the user `shear` under the unit the pack carries (`shear-sentinel.service`, which shuts the
node in: no new privileges, a read-only system, its own data folder and nothing else). Its
log: `journalctl -u shear-sentinel -f`. Without `--start` the unit is installed and not
enabled, and a node that is running is left as it is: the installer stops and says so. To
upgrade, run the same command with `--start`: the node is stopped, the new pack put in (the
old one is moved aside, not deleted) and the node started. A node that a package installed
(deb, rpm, Arch) is upgraded with the package, which leaves a running node as it is: start it again
after the upgrade (`systemctl restart shear-sentinel`). The installer stops when a package owns the folder,
and also while a program of the pack runs outside the service (a node started by hand).
A unit you changed yourself is
kept, and the pack's unit is put beside it as `shear-sentinel.service.new`. A unit you
masked is left masked, and if the new pack cannot be put in place the old one is put back.
The installer needs systemd; on a machine without it, run the node by hand (below). The unit
is `Restart=no`: a node that ends for any reason (a crash, the machine out of memory) stays
down until you start it, so look at it now and then, or add `Restart=on-failure` in a
drop-in if you would rather it came back by itself. To give the
service options (`--seed`, `--proxy`), write them in a config file (say
`/etc/shear/sentinel.json`, one JSON object: `{"proxy": "127.0.0.1:9050"}`) and name it in a
drop-in, which an upgrade leaves alone. `systemctl edit shear-sentinel`, then:

```ini
[Service]
ExecStart=
ExecStart=/opt/shear-sentinel/shear-sentinel --datadir /var/lib/shear --config /etc/shear/sentinel.json
```

(The empty `ExecStart=` clears the unit's own line; without it systemd refuses two.) Then
`systemctl restart shear-sentinel`: a node that is running keeps the options it was started
with until then. The unit as shipped names no config file, so one that is not named this
way is not read. The Debian and Arch packages install the same unit. The installer is not
in the release's sums file: take it from a clone of the repository at the release's tag.

**Linux, by hand:** unpack the tarball and run `./shear-sentinel`. That is the whole setup.

**Windows:** unzip the pack and double-click `shear-sentinel.cmd`. That is the whole setup.

The Linux installer is in `sentinel/pack/community/` and is run in the project's tests.

### What is open to the network, and what is not

| Port | What | By default |
| --- | --- | --- |
| 30303 | other nodes (the peer link) | every address of the machine |
| 44044 | wallets | this machine only |
| 30505 | a miner program | this machine only |

Open 30303 for incoming connections on your firewall or router if you want other nodes to be
able to reach yours: that is what makes your node a way into the network for others. A node
that cannot be reached still works; it dials out. The node has no other socket: no RPC, no
remote control, no reports, no update checks.

A node says how it is doing once a minute: its height, its peers, and `HALTED` with the reason
if its own disk or state failed it. A halted node waits for you: look at the reason, fix the
machine, start it again. It comes back from its own folder.

## Finding peers, with the seeds or without them

A new node knows the public seed that ships with it (`config/public_hosts.json`). It is
a first way in and nothing more. From then on:

- **It keeps what it finds.** Every node it has dialled and been greeted by is saved in its
  chain folder (`peers.json`) and dialled again at the next start.
- **Its peers tell it of others.** A node asks the peers it dialled for addresses, and is told
  a few that the peer has itself dialled with success. It passes on only what it has seen for
  itself, never what it was only told, and only nodes that listen on the network's own port,
  port 30303 on mainnet. A node on another port is reached by naming it (`--peer`, `--seed`).
- **It tells the nodes it dials which port it listens on.** A node that listens for others
  (the default) does so, and a node that has then reached it passes its address on to nodes
  that ask. So the address of a node that listens becomes known across the network as one
  that runs a Shear node. This is on unless you turn it off. `--no-announce` stops the telling
  from then on; a node that has the address already may pass it on for up to 30 days after
  your node last answered it, and may keep it for its own dials longer. A node that goes on
  listening goes on answering. `--no-peer-exchange` stops the
  asking, the telling and the saving, and `--listen 127.0.0.1:30303` makes a node that only
  dials out. A node behind `--proxy` never tells its port.
- **A seed keeps a bounded number of places.** A node keeps 24 places for nodes that come to
  it, at most 8 for one address group (an IPv4 /24, an IPv6 /64). Every new node comes to its
  seed first and keeps that link, so a seed's places fill. `--places` (24 to 120) gives a
  seed more; with 120 the node may hold about 2 GiB for its peers, where a node with 24 may
  hold about 0.5 GiB. A
  new node that finds every place at its seed taken, and knows no other node yet, waits for a
  place; give it another node with `--peer` or `--seed` to get it going. A node with no place
  at its seed, and no node you named, has no node up to hand its payments to first (below):
  each payment of its wallet waits about a minute and is then handed to a node it found, and
  that is the rule for it, not the exception, until it has a place or you name a node.
- **So a node that has been on the network once finds it again with every seed gone.** The
  seeds can all disappear, with their names and their addresses, and the nodes that are left
  go on finding each other.
- **A payment handed in at the node is handed on first to a node you or the release chose.**
  If you named a node with `--peer`, that is a node you named and no other: the seeds are
  then not among them. If you named none, it is the shipped seed or a seed of your own
  (`--seed`). The shipped seed has a name too, which your node tries when the seed's address
  does not answer: what answers for the name is the seed only at the shipped address, and at
  any other address, and always behind `--proxy`, a node yours found. The chosen node sees your
  node's address and the payment together, so name one you trust. Your node also shows the
  payment to all its peers itself after a wait (39 seconds on average), unless it has seen it
  come back in the open by then: to the nodes it found too, which, where no other node dials
  yours, see it come from your node first. If the chosen node's link has gone by then, it waits for a
  chosen node again, about a minute in all and under two at the most, and after it at most two more hold-backs of the payment before your node shows it itself (39 seconds each on average, ten minutes at the very most), whatever chosen node comes and goes in that time. (A chosen node whose link is full at that moment can make it three hold-backs in all.) A payment that another node has given your node a copy of meanwhile is
  handed on from then as any payment your node passes on. While no chosen node
  is up, the payment waits at your node for about a minute (its status line says so). If none
  has come up by then, your node hands the payment to a node it found through its peers (or,
  where you named a node, to a seed), as it hands on any payment it passes on, so that no payment stays behind (that node too sees
  your node's address and the payment together); with no such node
  either, it shows the payment to its peers itself. So the first node to get your payment is
  a chosen one whenever one is up and its link has room, and one your node only found when
  none has for a minute; whoever can keep your node from its chosen nodes that long can bring that about.
  Naming two nodes you trust with `--peer`, or a second seed with `--seed` if you name no
  peer, makes that less likely. A node with no seed and no named peer (`--no-seeds` alone) hands its
  payments to the nodes it found at once, and so does a node that is its own only seed: if others use
  your node as their seed or for their wallets, name another node with `--peer`. Of two nodes
  on one machine, let only one name the other. The shares a node mines are not under this rule.

No one party can pick a node's peers for it: the book takes a bounded number of addresses from
one source and from one address group, dials go to different groups, only peers the node chose
to dial are asked, and the shipped seeds and your named peers are dialled whatever the book
holds: a peer from the book never takes a seed's place.

A brand-new node on a day when every shipped seed is gone needs one address of any node that
is up, from anyone who runs one:

```sh
./shear-sentinel --seed 203.0.113.7:30303
```

Any node will do. From it your node learns of the rest.

| Option | What it does |
| --- | --- |
| `--seed host:port` | one more seed of your own choosing, dialled while the node has too few peers; may be a name. A seed given by address is kept in the book like any node it dialled, and may be told to peers |
| `--peer host:port`, `--addnode host:port` | a node always kept dialled, and not told to anyone once the node has reached it by its address (a peer named by name behind `--proxy`, whose address the node never learns, may be told of by its address if another peer tells of it) |
| `--connect host:port` | these nodes and no others: no seed, no saved peer, no peer exchange |
| `--no-seeds` | do not dial the shipped seeds |
| `--proxy host:port` | every dial goes through this SOCKS5 proxy; needed for a `.onion` address. With it the node listens on this machine only (`127.0.0.1`) unless `--listen` names another address |
| `--no-peer-exchange` | ask no peer for addresses, tell none, save none |
| `--no-announce` | do not tell the peers this node dials which port it listens on |
| `--places <24-120>` | how many nodes that come to this one it keeps places for (default 24); for a seed |

All of them can be written in a config file instead (`--config`: `seedNodes`, `peers`,
`connect`, `seeds`, `proxy`, `peerExchange`, `announce`, `places`).

### Through Tor

With Tor running on the machine, every dial of the node can go through it:

```sh
./shear-sentinel --proxy 127.0.0.1:9050 --seed <address>.onion:30303
```

Names are handed to the proxy as written and never looked up by the node, and a node behind a
proxy tells no one where it listens. With `--proxy` the node listens on this machine only
(`127.0.0.1`), so no peer comes to it from the open network past the proxy. To take such
peers as well, name the address with `--listen` (say `--listen 0.0.0.0:30303`): they then
see the machine's own address. `--connect` changes what the node dials, not what it listens
for. The node gives the proxy no login of its own: with Tor, its dials may share circuits.

To be reachable as an onion service, point a Tor onion service at the node's port and start
the node with `--listen 127.0.0.1:30303`; give its `.onion` address to the people who should
dial it. Peer exchange carries IP addresses only: `.onion` addresses are passed between
people, not between nodes. Know three things before you do:

- Every peer that comes through the onion service is seen at this machine's own address, so
  all of them are one address group: at most 8 of them are peers at once.
- **Do not run an onion service on a node that serves a pool on its own machine, or that is
  started with `--own-peer`.** A node gives a peer of its own machine more trust than any
  other, and a peer from the onion service is seen as one. Run the pool's node and the
  onion node as two nodes.
- Each peer of the onion service has its own count of blocks served. What bounds them is
  the rate of blocks and bytes of each link.

## Your wallet on your node

Continuum reads the chain and sends through a Sentinel's wallet service. It uses no explorer
and no hosted gateway for balance, send or receive.

- **Wallet and node on one machine:** nothing to set. The wallet looks for a node on its own
  machine first and uses it when it answers.
- **Node on another machine of yours:** start the node with `--wallet-listen` on an address
  the wallet can reach, for example

  ```sh
  ./shear-sentinel --wallet-listen 0.0.0.0:44044
  ```

  and in the wallet choose "My own node" and give `host:44044`. Open that port only to
  machines you mean to serve; a private network or a tunnel between the two is the safe way.
  On a public network the wallet also knows one public node and may use that one; a
  node on the wallet's own machine always comes first.

A program that speaks to a node the way the wallet does can be pointed at any Sentinel's
wallet port in the same way: the port serves whoever reaches it, and what it serves is checked
by the one who reads it.

## Mining with no pool

Mining needs a node and your wallet's mining tag (`shc1...`). No pool, no account.

```sh
./shear-sentinel --solo --claim-key shc1...
```

mines on the node itself. Or run the miner program beside the node, where it uses every core:

```sh
./shear-k --claim-key shc1...
```

`--node host:port` mines on a node on another machine of yours (start that node with
`--miner-listen`). The node or the miner keeps the secret of every share it finds in a file in
your data folder: your wallet needs it to claim. Keep it, and keep it private.

### Pools, and when a pool is gone

A pool is one more program in front of a node; the rules of the chain name no pool and treat
them all alike. A miner on a pool gives `--pool host:port`. While that pool is gone the miner
keeps dialling it and mines nothing. The way to stay mining through a pool's outage is to mine
on your own node (the command above needs nothing but the node), or to start the miner again
with another pool's address.

### Running a pool of your own

The pool server is in this repository (`pool/`), under the same licence as the node, and is
meant to be run by anyone: `pool/README.md` is its guide and gives the command that starts one, and
`pool/deploy/` holds the web server settings for a public one. A pool needs a Sentinel on its
own machine, started with `--own-peer 127.0.0.1`, and holds no wallet: what miners earn is
claimed by their own wallets from the chain. The more pools there are, the less any one matters.

## Building it yourself

`README.md` ("Build from source") has the commands for the node packs; the wallet is the
Flutter app in `wallet/`. `docs/RELEASE-VERIFY-AND-MIRROR.md` covers checking a build and
keeping copies of a release where no single host can take them away.
