# R71: Dandelion++ transaction relay

Row R71. Non-consensus (Type N): no block rule, pin, fingerprint or payout
changes. The relay design is the one in the Dandelion++ paper (Fanti et al.,
2018). The design and parts of the relay code follow an earlier draft of this
row (Cursor, PR 27, never merged); the store, link and wallet-paint parts are
new here.

## What it does

A node hides which peer a transaction first came from. A new transaction is
first passed along a short private path, one peer at a time (the stem), and
only then broadcast to everyone (the fluff). A watcher who sees the broadcast
sees it start at the end of the stem, not at the sender.

## What it does not do

- It does not hide amounts, notes or the transaction graph. Those are the
  job of the confidential transaction layer.
- It does not stop an adversary who watches every link, or who controls most
  of a node's peers. It makes linking a transaction to a network address
  harder for an adversary who runs some of the peers.
- A diffuser still stems its own sends. A stem peer that also sees this node
  diffuse other transactions in the same epoch can tell which ones were this
  node's own. This is a known limit of the design.
- A peer that already has a transaction's body (it is on the stem path, or it
  made the transaction) can learn whether this node holds it on the stem
  from a second spend of a note held on the stem, which is refused. This is
  in the design. A stem copy of a held row is answered as a new stem of it
  would be (see Loop), so that it is not a tell. Two narrow ones remain,
  as the owner ruled, because a node cannot tell a prober from an honest
  peer that gave it the row: an honest giver in the prober's address group
  leaves the prober seven answered copies at that node, not eight; and if
  the prober closes every connection it copied a held row from while an
  honest giver stays connected, the row goes the giver's way where a node
  the prober gave it to uses its own slot (one bit, half the time).
  The idle clock adds nothing to this: a copy of a held row counts as traffic
  from its sender exactly as a row new to this node would. (The one peer it
  does not count for is the peer that stemmed the row here, which knows.)
  Nor does the work the node does: a relayed stem it would fluff at once (a
  diffuser epoch, or no edge) is admitted as a public row in one admit
  check, the same as releasing a held row. Timing finer than one admit check
  is not hidden.
- A stem edge that swallows what it is sent, and watches who broadcasts each
  row when its embargo fires, can sort this node's own sends from the ones it
  relayed: a relayed row is held by the nodes before this one too, each with
  an embargo of its own, so one of them often fires first; an own send can
  only come from here. With no edge retired, such an edge keeps this view
  until the epoch ends.
- A stem that reaches a newly dialed peer a few seconds after its hello, or
  several stems arriving together after a quiet spell, are more likely this
  node's own sends that were waiting for an edge than relayed ones. The wait
  before they go is random; it does not make them look like relayed traffic.
- The reward-claim route answers `double_mint` while a claim for the same
  nullifier is waiting at this host, on the stem or public. Anyone who holds
  the nullifier can ask.
- A party with several connections to one node gets one fluff wait per
  connection, and the earliest of them is close to the moment the row went
  public there. The per-connection wait blurs that moment for a peer with one
  connection, not for one with many; the public hold cannot blur what the
  fluff itself gives away.
- On a pool host the pool process and the sidecar each give the same row a
  public hold of their own, so the pool's pages (the pool store) and its
  network-pending list (the sidecar store) can show it at slightly different
  times: two readings of one moment for someone polling the page.
- A dead stem edge is not detected. Every send mapped to it waits out its
  embargo and is then broadcast from this node, until the epoch ends and the
  edges are redrawn (see Black hole below for why no edge is retired).
- After the sidecar restarts, the stem rows the pool process still holds come
  back to it over the link, and its relay treats all of them as this host's
  own, relayed ones included: they are stemmed again and not fluffed, even in
  a diffuser epoch.
- Transaction sizes are not padded.
- There is no Tor or other transport layer here.

## The stem decision is made at admit, in the store

`queueTx` takes the decision as an input (`opts.stem`):

- `true`: a stem relayed by a peer.
- `false`: a public transaction (a fluff, a row from the mempool listing).
- not given: a local send. It goes on the stem if a relay is listening to the
  store, and is public at once if none is.

A store that nothing listens to for stem rows never parks a row: nobody could
release it. So a host with no p2p at all publishes a send at once, and a relay
or link that closes takes its listeners off the store.

A stemmed row is parked in a stem pool, apart from the public mempool, before
anything is announced. The store announces a public row as `tx` and a stem
row as `stem`; only the relay and the pool/sidecar link listen for `stem`.

### A stem row is pending for every check and public for none

`pendingRows()` returns the public rows followed by the stem rows.

| Use | Reads |
|---|---|
| Duplicate body, reused id | pending rows |
| Second spend of a note | the tag index over pending rows |
| Pool cap (4096), reserve action cap, drawn mints | pending rows, in the admit check itself: public plus stem never exceed the cap |
| The reserve vault trial an arrival is checked against | pending rows |
| Block append: prune of sealed bodies and spent notes | both pools |
| Stale-spend sweep, fee retarget, reorg, adopt image | both pools |
| The sender's Spendable debit and the claim route's waiting-claim check in the wallet API | pending rows |
| Templates; the node's RPC pending list and pressure (loopback by default) | public mempool, at once |
| The mempool listing sent to peers, the sidecar's network-pending report, and the pool's pages (lattice and pending list, pressure, incoming paint, reserve paint) | public rows past their public hold |

So painted Spendable drops as soon as a send is queued and never shows coins
a second send cannot use, while a payee, the explorer and a miner see the row
only after its fluff. The sender's change shows under Pending after the
fluff: the figure can understate for a short time and never overstates.

### The public hold

A row that has just gone public is held off the listings others read for its
public hold: 15 seconds (the longest a fluff can take to reach a connection)
plus an exponential draw of its own (mean 2.5 seconds). Without it, a peer
polling the mempool listing, or anyone polling a pool's page, would see the
row the instant it went public on this host, ahead of its fluff; with a fixed
15 seconds alone, the poller would subtract 15 and have the instant back. A
peer that asks for the listing inside a row's hold is sent the row when the
hold ends, once however often it asked, and only if the row is still in the
public pool then. The same check is made when a fluff's wait on a connection
ends: a row a block has sealed is not sent. A send skipped this way is kept
for ten minutes. If a reorg puts the row back, the send goes 30 seconds after
the reorg (after the last one, if several follow), and not in the instant the
reorg commits: a peer still on the losing chain has the row in a block, would
refuse it and count that against this node, and the wait is its time to
follow. The ten minutes are judged when that wait ends, so a reorg in their
last 30 seconds sends nothing, and a row a block seals again inside the wait
is not sent and stays kept. Any other send of a row the reorg put back whose
own wait ends inside those 30 seconds (a fluff, a listing row past its hold)
is held the same way and goes when they end, if the row is still public;
and a peer that asks for the listing inside them is not listed those rows
but sent each when they end. Such a row that comes back inside them as a
stem (the bounce refused it and the wallet or a peer sends it again) takes
no stem then: the edge may be on the losing chain too. A stem that reaches
routing, own or relayed, waits unrouted, and when they end each such stem is
routed after a delay of its own (drawn as an own send's retry is), and no
retry or new epoch routes it sooner. (A relayed stem that a diffuser epoch
or a missing edge makes public at once is fluffed instead, as at any time,
and that fluff is held the same way.) A peer's stem copy of such a row is
answered as any held row's is (see Loop): inside the wait it is held for one
full admit check (or released, and its fluff held, where relayed stems are
fluffed at once), and when the wait ends the row leaves the way of the most
recent stem of it here whose peer is still connected (a copier, or the
giver; a peer that left is not followed), else this node's own slot, never
back to that peer. Treating own and relayed alike
matters: a block makes a row's body public, not its sender. A body the
winning chain seals again, or whose note it spends in another body, is not
put back, and a body the bounce kept public stays known. Sends of every
other row keep their own times:
holding them would make a node that has just reorged a sink for fluffs. A
reorg that drops no block (a new block sent together with the tip) starts
no wait. (A peer that has still not followed after the wait refuses the row;
that is the limit of it.) After the ten minutes, or if the
connection drops, this node sends that peer nothing more for the row. That
holds for a connection that drops and comes back before the reorg too: the
kept send went with the old connection. Such a peer has the row from another
peer, or from a listing it asks for once the row is public again. Templates
read a public row at once, and so do the checks,
the sender's own guards and the node's own RPC. The hold is kept by the row's
body, so it survives a template being built. A reorg starts no hold for a
row it puts back from a disconnected block: every node saw it in that block.
(A body put back inside the hold it already had keeps what is left of it.)

A stem row that leaves the store unpublished is announced as `stemdrop`, with
why: `sealed` (a block sealed its body or spent its note), `stale` (it no
longer passes the admit check) or `dropped` (its relay gave it up). Its
embargo ends and it is never published. A sealed row is remembered like a
public one, so a late copy from a peer is not checked or flooded; a stale or
dropped row is not remembered, so a later valid copy is judged on its own.
A reorg announces the rows it drops only once it has committed; one that
aborts restores them and announces nothing.

### Release

The fluff is `releaseStem(key)`: the row leaves the stem pool and is admitted
as a public row by the same check as any arrival. A row that went stale while
on the stem is refused there and dropped, not published. Public plus stem
rows are capped together, so a release cannot push the public pool past the
cap. A public copy of a body held on the stem (its fluff arriving from a
peer) releases the held row.

## The relay (node/src/p2p.js)

- **Epochs.** An epoch lasts 10 minutes plus a uniform 0 to 30 seconds. At
  each epoch the node draws one coin: with probability 0.20 it is a diffuser
  for the epoch (a relayed stem is fluffed here), otherwise a relay (a
  relayed stem is passed on). Its own sends always go on the stem.
- **Edges.** A stem goes only to peers this node dialed. Two of them are the
  epoch's stem edges, each in a slot. Each inbound peer, and the node's own
  sends, are mapped to one slot for the whole epoch. A slot is given another
  outbound peer only when its edge's socket is gone; a row uses the other
  slot only while its own is empty. A stem is never sent back to the peer it
  came from. Whether a row is this node's own is decided by where it came
  from, never by how a peer's frame spells it.
- **Wire.** A stem is `{ type: 'tx', tx, stem: true }`. There is no hop count.
  An own stem and a relayed stem are the same message. Only `stem: true` is a
  stem.
- **Embargo.** Each held row has an embargo, exponential with a mean of 39
  seconds. If the row has not been seen fluffed when it fires, this node
  fluffs it. A dropped stem socket fails over to the slot's new edge or the
  other slot, or to a fluff in a diffuser epoch.
- **Black hole.** No edge is retired for letting embargoes fire. The earlier
  draft retired an edge after two; every form of that rule could be driven or
  read by someone else. A peer chooses what it stems through this node, and
  on a pool host anyone can post a send that the relay counts as this node's
  own, so sends made to die on an honest edge would retire it and steer real
  sends elsewhere, and an edge could post a probe send to learn whether it
  had been retired and so which rows had been ours. The embargo is the whole
  answer to a dead edge: the row is fluffed here when it fires.
- **Loop.** A stem copy of a row a node holds (a loop, a probe, a resend)
  is answered as a new stem of it would be at a node that does not hold it,
  never by the loop fluff of the paper: one full admit check, then routed
  the way the copier's stems go (never back to it), and from then on as a
  relayed row, the way of the most recent stem of it whose peer is still
  connected; or, where that node fluffs
  relayed stems at once (a diffuser epoch, no edge), released and fluffed
  as such a node fluffs a new relayed stem. A loop fluff would tell
  a prober who knows the body (a dropped block's, a resend's) that the node
  holds it. A loop ends at the embargo. Each copier (address and port) is
  answered once, and at most eight stems of one body per address group (an
  IPv6 /64, an IPv4 /24), the arrival included, so a reconnect buys
  bounded work (the limit this leaves is under "What it does not do"). A
  held reserve row's check builds the vault trial without it, and its
  release builds it again, with funding checked afresh: one trial build a
  new arrival does not pay, a known limit (a trial that leaves one row out
  without a rebuild is its own row).
- **Fluff.** A public row leaves on each connection after that connection's
  own exponential wait (mean 2.5 seconds, at most 15), so the first node to
  broadcast is not simply the one every peer hears first. It is not sent
  back to the peer whose public copy it was.
- **Listing.** The mempool listing a peer asks for holds public rows past
  their public hold only (above). The asker is sent a row still inside its
  hold when the hold ends.
- **Seen once.** A body known public here is never flooded again from any
  copy. The set of known bodies is bounded (8000). One thing clears an entry:
  a reorg that drops the block holding the body makes it new again here, so
  if the store admits it afresh later (the pool was full at the reorg, and
  the wallet or a peer gives it again) it is spread again, held for the
  put-back wait like every send of it.
- **One listing per ask window.** A peer is sent one mempool listing per 30
  seconds on a connection; it asks once, in its hello, and an ask inside the
  window is not answered. Each listing is built from the whole pool.
- **Randomness.** Every draw (epoch length, coin, edges, mappings, embargo,
  per-connection wait) comes from the system CSPRNG.
- **Not served.** A stem row is not in the mempool listing, not in the
  pending count, and a stem of a body already public here is dropped
  silently. There is no transaction `inv` or `getdata` on v12 and none is
  added.

### Fail-open cases

These end the stem early. Each is a deliberate choice of delivery over
privacy, and each leaves the transaction valid and relayed.

- **No stem edge for an own send** (no dialed peer, or no edge left): the
  send is held. When a new outbound peer appears it takes the send after a
  wait drawn like a fluff's, never in its hello: only an own send can be
  waiting for an edge, so an instant send would name its origin. It is
  broadcast from this node only when its embargo fires.
- **No stem edge for a relayed stem:** it is fluffed here.
- **Black hole:** an edge that never fluffs costs every send mapped to it one
  embargo wait, and this node then broadcasts it, for the rest of the epoch.
- **A restart** drops rows on the stem, as it drops the public mempool. The
  wallet sends again.

## Pool and sidecar

On a host where the pool process and the p2p sidecar are two processes, each
has its own store, joined by the loopback link (node/src/p2p_ipc.js).

- A public row crosses the link as `ipc_tx`, as before.
- A stem row crosses only as `ipc_stem`. The far side parks it too: it is in
  neither process's public mempool, templates or pages. (The wallet API's
  two own-guards, the sender's Spendable debit and the claim route's
  waiting-claim check, do read it.) A side that refuses it answers
  `ipc_stem_nak`; that row is then never stemmed, and goes public at this
  pool first, after one embargo wait.
- An `ipc_tx` for a body the receiver holds on the stem is the fluff report:
  the held row is released.
- A stem row given up unpublished crosses as `ipc_stem_drop`, with why.
- Both ends hand their stem rows over when the link comes up.
- A wallet send posted to the pool process is parked there, handed to the
  sidecar as a stem row, and treated by the sidecar's relay as that node's
  own send. The pool issues no new job for a parked send. When a row goes
  public, the job built for it follows after a short random wait (an
  exponential draw, mean 2.5 seconds), and a job asked for inside that wait
  (a miner logging in) is the one already out. A job built for another
  reason inside the wait, a new tip above all, carries the row: that job's
  timing is the tip's, not the row's. The pool's pages leave the row out
  until its public hold has ended, in the live job's rows as well. The job
  itself is not hidden from the pages: the pool page and `/api/stats` show
  the job id change when a miner would see it, after the job wait and not
  after the public hold.

The pool process waits for the sidecar's fluff report. While the link is up
the sidecar's relay owns the wait; the pool keeps only a long backstop
behind it (10 minutes from when the row was first parked,
`STEM_LINK_BACKSTOP_MS`) for a sidecar that is up but never reports. While
the link is down, or when the sidecar has refused the row, the pool waits one
embargo draw of its own (the relay's constant and distribution) and then
releases the row as public.

What a lost link does and does not hide: the wait is drawn as a relay's
embargo is, so its length says nothing. But the row then becomes public in
the pool process first (its templates and wallet API), and reaches the
network only when the sidecar is back and broadcasts it from this host. A
send posted while the sidecar is down is therefore never stemmed.

## Old constants

`STEM_MAX_HOPS`, `FLUFF_MIN_MS` and `FLUFF_MAX_MS` stay exported for the
modules and guards that read them. They are the figures of the relay this
row replaces and are no longer the rule.

## Tests

- node/tests/test_dandelion_store_v12.js: the store (hold, release, prune,
  conflict, reorg, an aborted reorg, stale release, cap, a lock on the stem).
- node/tests/test_dandelion_ipc_v12.js: two stores over the real link.
- node/tests/test_dandelion_v12.js: the relay on the wire, with real nodes
  and raw socket peers.
- pool/tests/test_dandelion_paint_v12.js: the wallet paints and the claim
  route.
- pool/tests/test_dandelion_pool_v12.js: a real pool and a send posted
  through its wallet route.
