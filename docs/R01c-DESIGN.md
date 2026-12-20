# R01c Wallet light mode scan: design

Row R01c (P0, type N, non-consensus), the last ADMITv3 piece. This file
replaces the design note of 12 Nov 2026 (written against v12 d38ee3b4,
sha256 b8ed21b8...). Every gap and line number below was read again at
v12 368749c5, after R07 and R05 landed. Revised after lane rounds 1
and 2 (WH, PA, VS, FUX, PROT at 98717f00 and 12f99d7a) and the owner's
D8 and D9 rulings.

No block rule and no pin changes. Section 5.9 (D9) changes what the
wallet posts, what the send route accepts and what a node attaches
when it relays a send. It does not touch the compact form of a
transaction, which is the merkle leaf of a block. The exact diff of
5.9 goes to the owner for sign-off before any code.

Short names: L = wallet/lib/shear_ledger.dart, RS =
wallet/lib/shear_read_sync.dart, RES = wallet/lib/shear_reserve.dart,
PC = wallet/lib/shear_public_confirm.dart, M = wallet/lib/main.dart,
CLI = wallet/lib/shear_cli.dart, TT = wallet/lib/shear_tip_tick.dart.

## 1. What the row must deliver

Roadmap rule 12: users who run no node use light wallet mode against a
node they choose. The conditions are a local scan, no view key and no
note query to a node, own node by default, a plain warning in
remote-node mode, and the privacy review first.

Two hard locks sit on top of the rule:

- Spendable is the first thing a wallet shows after login and must be
  what a send can actually use. It is never painted.
- No request may carry a dest, dest20, opening, view key, payment code,
  portal id or login to a host.

## 2. Rulings

The owner accepted D1-D7 with every recommended option, and ruled D8
and D9 on 15 Nov 2026:

| # | Ruling |
|---|---|
| D1 | The rule covers every host for chain reads, own node and pool host included. Pool account routes sit on a second, named list for the pool host only. |
| D2 | The legacy notes path and its probe are removed. |
| D3 | History is built from the local scan only. |
| D4 | The Reserve pane reads the whole tranche book and picks its portal locally. |
| D5 | A seed-only restore finds its notes by ownership by key. No format change. |
| D6 | `pool.balance` is traced, then removed unless a pool figure needs it. |
| D7 | The admit-base linkability finding is row R98 (output keys unlinkable), not this row. |
| D8 | The send post may carry exactly the fields of the transaction the chain will publish, and nothing else (owner, 15 Nov 2026, card C-R01c-1). Every read stays under the full rule. |
| D9 | A send must not post the wallet's fixed spend key. Fixed inside R01c (owner, 15 Nov 2026, card C-R01c-3), not left to another row. |

## 3. What exists at 368749c5

- **The local scan.** `scanVerifiedBodies` (L:11425) reads block bodies
  with GET `/block?height=h&wire=1` (`wireBlock`, L:17431), proves each
  body against the merkle root of a header the wallet verified, and
  opens only its own outputs. Product builds start in this mode
  (`kBodyProofShipped`, L:1922; `_bodyProofRequired`, L:11334).
- **The fetch is uniform.** `_scanBodyRange` (L:11627-11671) asks for
  every height of its range in ascending order, one GET each, and
  stops at the first body that fails its proof. Headers are read the
  same way (`_fetchHeaderPage`, L:8933). A node learns the scan cursor
  (where the wallet last stopped), not which blocks hold its outputs.
- **Ownership is by label.** `scanSealedVouts` (L:2238-2505) matches an
  output's noteCommit against the dests the wallet already holds
  (L:2298-2310), then a dest20 fallback (L:2311-2323), the claim payout
  (L:2324-2338) and the one-time seeds (L:2339-2353). An output that
  matches none is skipped (L:2354). Only after a label match does it
  check the key against the seed (L:2413-2446).
- **Spendable** is `spendableOwned` (L:10588-10594), the free sum of
  opened notes; the send planner reads the same function on the same
  input (L:10822). A node's balance answer is held apart as unverified
  external (L:11980-11991) and is not a coin (comment at L:10665).
- **Which notes are spent** is not from the scan. It comes from the
  node's spend-tag set (see G6).

## 4. The gaps, re-verified

### G1. Dests and openings still go to the node (confirmed, wider than the note said)

| Call | Where | Host condition | What leaves |
|---|---|---|---|
| GET `/api/wallet/balance` per dest | `_readNodeBalance` L:11151-11162, called at L:11077 after every body scan | not the pool host (L:11153) | dest, opening; the answer is thrown away |
| GET `/api/wallet/balance` per dest | `_balancesFor` L:12017, from `syncCredits` L:12750 and `syncBalancesOnly` L:12916 | none at all | dest, opening |
| GET `/api/wallet/history` | `syncHistory` L:12931-12945, from `syncCredits` L:12845, M:1243, CLI:1168 | not the pool host (L:12936) | the address and the home dest's opening |
| GET `/notes` per dest, and a probe with the home dest | `collateSpendNotes` L:11297; `_probeNotesRoute` L:11353; `syncCredits` L:12787 | not the pool host; only while a build is not in body-proof mode | dest, opening |
| GET `/notes` per dest | the send fallback, L:15878-15883 | no body-proof gate | dest, opening |
| GET `/api/vault/reserve?dest=` | `reservePortal` L:17445, from `readVaultPortal` RES:844 | not an own node | portal dest |
| GET `/reserve?address=` | `nodeReserve` L:17451, RES:854 | own node, or any node after a 400 or 404 on the first read | portal dest |

New against the note:

- The opening leaves twice on each read, as `&open=` in the URL and as
  the `X-Shear-Open` header (L:17231-17234, L:16965-16967). It is made
  from the view key (`destProofOpen`, L:13562-13579).
- M:1243 and CLI:1168 pass the identity address (`shear1...`) to
  `syncHistory`, so the wallet's root address goes out, not only a
  one-time dest.
- `_balancesFor` has no host check. The note filed this call under the
  pool host (G3); it goes to whichever host the client is on.
- The current node and pool answer 404 to all three amount routes
  (node/src/rpc.js:97-101 and :848-851; pool/src/wallet_api.js:1277 and
  :1599-1601). The wallet sends its dests and openings and gets nothing
  back.

### G2. Calls that carry the raw view key (confirmed)

`explorerHistory` (L:17258) and `registerView` (L:17266) post the view
key and have no caller in wallet/lib. `history` has a POST branch that
puts the view key in the body (L:17243-17247); no caller passes one.

### G3 and D6. `pool.balance` traced

`_balanceWithOne504Retry` (L:11996-12002) feeds `_balancesFor`. The
answer's fields go to the owed figure (`owedPi`, `confirmingPot`,
L:12018) and to `applyPoolSnapshot` (L:11944-11993): incoming, pending
and an unverified external balance. Every server answers 404 today, so
none of these is ever filled from it. No pool figure needs the call.
Under D6 it is removed with the three fields' dead ingress.

Pool account routes: `poolWithdraw` (L:17388) and `pullPending`
(L:17400) name the mining login. Both are unreachable at 368749c5:
`pullPool` and `signPendingPull` throw `auto_payout` before any request
(L:16509, L:16563) and `fetchPendingPull` has no caller. They stay
under D1 on the pool-only list; the guard pins them to the pool host.

### G4. A seed-only restore misses notes (confirmed by reading)

Change and receives go to a one-time dest from `silentPay`
(`_freshStealthDest`, L:13401; `allocateChangeDest`, L:13460). The dest
is known only from the saved session (`restoreStealthDests`, L:6157).
A wallet restored from its seed alone has no label to match, and
`scanSealedVouts` skips the output at L:2354. The repo's own real-path
test records it (node/tests/real_path/money_scenarios.js:441-443).

The fix needs no new data. A one-time dest carries the wallet's main
admit base (`silentDestFromCode`, shear_identity.dart:313-319), so the
output's key is derived from that base and the blind is already
wrapped to it (`unwrapBlind` with `xBase`, L:2358-2368).

### G5. Nothing enforces the rule (confirmed)

Inside `ShearPoolClient` there are two request sites: `_getRawOnce`
(L:16951-16987, the only `getUrl`) and `_postOn` (L:17047-17077, the
only `postUrl`). Outside it there are five more clients:
`ShearReadSync._get` (RS:1473-1494), `probeNodeSeedHeight`
(RS:362-400), `listenNodeTips` (TT:192-235), `downloadVorticeFromOrigin`
(shear_vortex.dart:273-300) and `continuumTipReport` (L:17462-17486).
All of them dial through `pinWalletHttp` (TT:84-98), which decides
which hosts may be reached. Nothing looks at what a request carries.

### G6. Spent state comes from an unproven answer (PROT, round 1)

`_applyFollowSpentTags` (L:11135-11146) fills the spent set from GET
`/fluxset` with a 2 s timeout and swallows every error. `spendableNote`
(L:792-815) never asks whether that set is known, and the body scan
marks nothing spent. A wallet restored from its seed against a node
that hides tags, is behind, or answers slowly shows spent notes as
Spendable. That breaks the first hard lock and is fixed in this row
(5.8).

### G7. A send posts a spend key (PA and WH, round 1; D9)

Traced end to end at 45250726:

- The flow body carries `spendPub` and `sig` (L:17556-17596). The key
  is chosen at L:1729-1746: the identity key for a coin on the home
  dest (every mining payout), a tweaked key for a one-time dest. A
  tweaked key still hashes to the dest20 of the exact note spent, and
  its payer can recover the identity key from it.
- Nothing verifies the signature on a plain send. The pool and node
  share one handler, which checks only that both fields are present
  (pool/src/wallet_api.js:1301-1303, reached from :1699-1700 and from
  node/src/rpc.js:874-913). The node's check is skipped because the
  body names no `from` and no vin dest20 (node/src/store.js:4429-4437,
  crypto/spend.js:1225). Block validation needs neither field
  (crypto/spend.js:242-249, :1338-1350).
- The mined block drops `spendPub` and keeps `sig`
  (crypto/chronoflux.js:890-895), so anyone holding a candidate key
  can test it against the chain. Relay re-attaches `spendPub`
  (`admitWireTx`, chronoflux.js:1008-1018).
- The FS-1 proof is what authorises the spend. Its body digest binds
  the fee, the anchor, the memo and every output field
  (crypto/fs1_spend.js:138-185). The signature adds only the genesis
  hash, and since it is never checked it adds nothing.

Also found by the lanes:

- A plain send posts a `dest20` on each output row when the sealed
  row has one (wallet/lib/shear_note.dart:407, L:2808-2822). The block
  keeps it (chronoflux.js:615-631), so D8 covers it.
- A withdraw post carries a top-level `portalId` and `dest20`
  (wallet/lib/shear_withdraw.dart:55-56). Lock, claim and withdraw
  fields are all kept by the block (chronoflux.js:385-399).
- A roll with no proof posts the portal dest as `from` and `to`
  (RES:1351-1353 into L:17627-17628). The block does not need them.

## 5. Design

### 5.1 Remove the leaking reads

Removed, with their callers and their fake-node routes in tests:
`_readNodeBalance`, `_balancesFor` and `_balanceWithOne504Retry`,
`balance`, `history` (both forms), `syncHistory`'s node read,
`collateSpendNotes`' node read, `_probeNotesRoute`, `notes`,
`explorerHistory`, `registerView`, `reservePortal`, `nodeReserve`, and
the `open` parameter of `_get` with the `X-Shear-Open` header. Dead
code that only these reach goes too (`syncSpendable`, L:10553).

Notes, balances and history then have one source, the proven-body
scan. Which notes are spent moves to the same source in 5.8. The
servers answer 404 on the removed routes today, so no figure a user
sees moves when they go.

### 5.2 Reserve pane from whole-book data (D4)

Round 1 (VS, FUX) showed the first form of this section named a source
that does not exist: the node's `/stats` has no Reserve field
(node/src/rpc.js:257-281) and a tranche row holds only a commit, an
epoch, the time left and a principal flag (crypto/reserve_vault.js:
2118-2133). The pane and the withdraw and vote drivers need the public
vault view: current epoch, epoch start, rate, vote tally, totals and
banks (`currentEpoch` is written only from the pane read, RES:1834;
without it no tranche counts as matured, RES:1124).

So this row adds one field on the server. The answer to GET
`/api/vault/reserve?view=tranches` (pool/src/wallet_api.js:1963-1967,
served by the node through the same handler) gains `vault`, the
`publicVaultView` the per-portal read already returns
(node/src/rpc.js:707-746). It is public data on a public route and
names no portal.

`readVaultPortal(pool, dest)` keeps its signature and makes that one
request. It returns the public view and no portal figure. The portal's
own figures are filled by one new function, `ownPortalFigures(reserve,
ledger, dest)` in RES, called after the public view is applied
(`_syncVaults`, M:5558-5580, and the e2e driver):

- staked, idle and joined from the wallet's own lock, withdraw and
  roll notes, which the scan rebuilds from the seed
  (`restoredLockNoteOf`, L:2137). Today principal is assigned only
  inside `applyRemotePortal` when the answer carries `staked` or
  `idle` (RES:1769-1795), and the replay it falls back to reads
  transactions (M:4150-4160), which a seed-only restore does not have.
  So a restored wallet shows a stake of 0, cannot vote and cannot roll
  (RES:1308). The new function reads notes, not transactions.
- the vote from the wallet's own vote transaction, which the scan
  finds by its vote-change output (`_oneTimeSeedFor`, L:2097-2109).
- accrued: no figure moves. The node computes it on the portal's
  public stake integer, which is 0 for a hidden lock
  (node/src/rpc.js:164-182), and every lock the wallet posts is
  hidden. The pane keeps showing 0 there; rewards arrive as claims.
  The pane computes its figure from the stake when the node gives none
  (RES:1651-1671), so `ownPortalFigures` sets the accrued figure to 0
  for a hidden lock; otherwise filling the stake would paint a number
  the chain does not pay.

A lock mined below the height a scan starts from is found because a
seed-only restore scans from the first block; a wallet that starts
from a saved cursor has the lock in its saved notes.

The wallet recognises its own tranche rows by commit; the node learns
nothing but that the book was read. The book has no size cap today on
either side (reserve_vault.js:2100, L:16972): the client caps the
answer it will read, and `tranchesFromNode` (RES:912-945) drops its
quadratic pass.

### 5.3 One guard for every request

A new file, wallet/lib/shear_request_guard.dart, holds one function,
`requestRefusal({method, uri, host, identifiers, headers, body,
remoteWarningSeen})`. It returns null for a request that may leave and
a short reason for one that may not. Beside it: `enum HostClass
{ownLocal, ownRemote, publicSeed, poolHost}`, `hostClassOf(url,
ownNode:)` and `remoteWarningNeeded(host)`. Every request site in
section 4 G5 calls it before it opens a connection, in every build:

- **Host class**: this device, own node elsewhere, public seed, pool
  host. Any loopback host is this device, whether or not it is the Own
  node field; loopback on the pool ledger port is the pool class. The
  guard needs the class only for the pool list.
- **Chain-read list**, the same for every host: `/stats`, `/headers`,
  `/header`, `/block`, `/blocks`, `/compactblock`, `/compactblocks`,
  `/jroot`, `/fluxset`, `/events`, their `/api/...` twins,
  `/api/explorer/dag`, `/api/mempoolPressure`,
  `/api/vault/reserve?view=tranches`, and POST `/api/wallet/send`.
  Each route has a fixed set of query names (`height`, `from`, `to`,
  `wire`, `view`) and number-only values, so no free text rides on a
  read.
- **Pool account list**, pool host only: `/api/pool/withdraw` and
  `/api/pool/pullPending`.
- **Content check**: the ledger registers what names this wallet: the
  identity address, every dest and dest20, every opening, the view
  key, the payment code, the portal ids and the mining login. A
  request whose URL (raw and percent-decoded), headers or body holds
  one of them is refused before it leaves.
- A test hook (`debugTreatHostAsRemote`, with the client's
  `remoteWarningSeen`) lets a loopback test stand in for a remote
  node, as `debugBodyProofShipped` does for the build mode.
- The ledger tells the client what names the wallet
  (`registerIdentifiers`) when an identity is bound and whenever it
  draws a new dest.
- A refusal throws its own error type (`RequestRefused`). The paths that swallow or walk
  errors today (`_getRawFirst`, `_get` with `noteFailure`, `_post`'s
  fallback to the public pool, `_postSpend` walking its targets,
  L:16989-17176) rethrow it at once: a refused request is not tried on
  another path or another host, and it is not counted as a node fault.
- `host`, `identifiers` and `remoteWarningSeen` are required
  parameters, so a site that forgets one does not compile. Nothing
  defaults to "allowed".
- The mining login is on the identifier list everywhere except on the
  two pool account routes.
- Cost: a block or header read has a number-only query and no body, so
  the content check there is a scan of a short URL. Only a post has a
  body to scan.

The vortice download (an arbitrary origin the user pasted) keeps its
own dial rule and passes through the content check only.

A source test pins every way to open a connection in wallet/lib (the
`*Url` calls, the socket connects, the host-and-port forms) to the
guarded sites; wallet/bin holds only the e2e test driver, whose
control socket to the harness is not a wallet request. The test also
pins that each such file calls the guard at least once per connection
it opens, and that every path that catches and walks errors rethrows
a refusal first. A behaviour test shows a refused post and a refused
read never arrive at a recording node.

### 5.4 The send post (D8, D9)

A transaction has to reach a node, and it holds what the chain will
publish. The guard lets the send post carry the transaction's own
fields and nothing else (section 6). After 5.9 a plain send has no
`spendPub` and no `sig`. `walletSendBody`'s last branch
(L:17626-17656) can still build a body with `from`, `to`, `open`,
`portalOpen` and `spendPub`; a proofless roll reaches it today
(RES:1351-1353). That branch is removed; a roll posts its proved form
or is refused in the wallet. The guard refuses those field names in
any post.

### 5.5 Ownership by key (D5)

One function decides "is this output mine by key", from the seed and
the output as the chain holds it. `scanSealedVouts` calls it for every
output that no label matched, before the skip at L:2354. A hit is
opened, unwrapped and range-checked exactly like a labelled note.

- At 368749c5 the key is `admitPub = B + delta*G` with a public delta
  (shear_admit.dart:42-61), so the test is one fixed-base multiply
  over the kind bytes.
- R98 (branch claude/r98-output-key, not merged) keys every body row
  from the row's own ephemeral secret: `delta = H(x_base * rEph,
  noteCommit, C)`. The owner still needs only the seed and the row.
  The function then costs one more multiply per output. R01c builds
  against whichever form v12 holds when its code starts, in that one
  function.
- Outputs keyed to a one-time seed (withdraw payout and change, vote
  change, lock change, portal spends) keep their seed-derived paths
  (`_oneTimeSeedFor`, L:2075-2127); they already restore from the seed.
- The label match stays as the fast path. A labelled output whose key
  is not ours is still not Spendable (L:2438-2444).
- A note found only by key is kept under the home dest label. That is
  the label Spendable and the send planner read (L:10592, L:10822), and
  the prover needs only the kind, the commits, the blind and the seed
  (wallet/lib/shear_fs1.dart:550-556), so such a note is spendable and
  Spendable does not overclaim (WH, round 1).
- Only rows of a body already proven against a verified header reach
  the match. The match is the first test on a row and the cheapest:
  the kind bytes give two distinct deltas today (shear_admit.dart:
  13-28), so two fixed-base multiplies per row at most, then the
  unwrap and the proofs only on a hit. It runs in the follow worker,
  never on the UI thread (L:1535-1547).
- The scan applies its rows page by page. Today `_scanBodyRange`
  (L:11622-11672) holds the whole range below the pin in memory until
  the end; the range is cut into pages of a fixed number of blocks.
- The session's one-time dest map is no longer needed to find money.
  It stays for showing which receive address a payment came to.

### 5.6 History from the scan (D3)

History rows come from the proven bodies and the wallet's own records
of what it posted: receives, sends, change (not listed as income),
coinbase, lock, withdraw, vote and claim. Memos are opened locally.
`syncHistory` becomes a local read with no network call.

A row the wallet posts (send, lock, withdraw, vote, roll, claim) has
no height when it is posted (L:15579 for a lock), and today gets one
only from the node history read this design removes; the e2e shows a
mined send row with height null. Every such row takes the height of
the proven body that holds the transaction (its spend tags, or for a
lock its leaf), for a live wallet as for a restored one. The vote
gate depends on it: `reserveLockConfirmations` (RES:2178-2181) counts
from the lock row's height and returns 0 without one, so a wallet that
locked could never vote (VS, final read).

A restore has no record of what it posted, so it rebuilds a send row
from the proven body that spends its notes: the block where the spend
tags of its own notes appear (5.8) is the send's height, and the
amount is the notes spent, less the fee the transaction states, less
the outputs of that transaction the key match gives back to the
wallet (its change). That is the amount paid, the figure the live
wallet's row shows (L:15113; change is inputs less pay less fee,
L:14805). Change is never a row of its own, for a live wallet or a
restored one.

### 5.7 Modes and the warning

A node on this device is the default and shows no warning. Any other
node shows one plain text, the same for a public seed, the pool and
an own node on another machine:

> This node is not on this device. It sees your IP address, when you
> sync and each transaction you send through it. Reading your balance
> and history sends it nothing about your addresses or keys.

The first form of the text said the node "never receives your
addresses, keys or balances". With a transaction's own fields allowed
on the send post (D8) that would overclaim, so the text says what is
true of reads and names sends plainly.

The text is `kRemoteNodeWarning` in PC and replaces
`kPublicNodeEverySendCopy` (PC:19-23, "history requests carry your
view key") and the helper at M:5809 ("LAN http exposes your read
openings"). The Reserve disclaimer (M:5221) and the docs page that
quotes the old copy (site/docs/content.js:236, on v12 in this tree) follow, in this row's own PR.

The gate is in the guard: a request to a node that is not on this
device is refused with `remote_warning` until the warning was seen.
Each flow that can reach such a node shows the text and records the
answer in the session:

- first unlock and the Settings switch (the existing confirm dialog,
  `_confirmPublicIp`, M:4433-4460, with the new text);
- a saved own node on another machine at login, and an upgrade that
  carries the old public consent: the same dialog, once;
- the follow worker: the follow spec carries the state beside
  `publicConsent` (L:12553);
- an own node entered or changed in Settings during a session
  (M:4642-4682): the same dialog before the client is pointed at it;
- the CLI: it prints the text and needs `--public-ok` for any node
  that is not on this device, not only for a public one (CLI:640-646).

No new screen: the existing dialog, switch and field stay where they
are. The dialog's button (M:4454, "I already use a VPN / I accept
exposing my IP") stays. Its title (M:4439, "Public node may see your
IP") would be wrong for an own node on another machine, so it reads
"This node may see your IP" for every node that is not on this
device. The dialog keeps its existing keys
(`reserve-unprivate-confirm`, `-accept`, `-cancel`) and also carries
`remote-node-warning` on the text and `remote-node-warning-accept` on
the accept button, the two keys test 10 asks for. No site passes the warning state to the
guard as a constant; it is always the session's recorded answer.

### 5.8 Spent state from proven bodies (G6)

The scan already reads every transaction of every proven body. Each
spend publishes its spend tag. The wallet derives the tag of each of
its own notes from its seed, and a note is spent from the height of
the proven body that holds its tag. Rules:

- A note is Spendable only when the proven scan has reached the
  verified tip and no proven body holds its tag.
- The node's `/fluxset` answer stays, because the prover needs the
  set. It may mark a note spent earlier (Spendable understates), and
  it can never clear a note the scan marked spent or make one
  Spendable.
- A restore therefore shows the same Spendable as the live wallet
  whatever the node says about tags: a failed read, a slow one, or an
  answer with an empty set. The four places that read the node's set
  as the truth today (L:11114, L:14340, L:14404, L:14437, merge inputs
  among them) read the scan's marks.
- The marks are saved with the scan cursor and rewound with it: a
  reorg that removes a proven body clears the marks that body made.
- While the proven scan is short of the verified tip the figure is
  not ready: the screen shows its syncing text, not a number, and the
  Send button plans nothing (`spendableFigureReady`, L:10578-10586,
  stays true today; M:1403-1407 would paint the stale figure).
- A node that serves a stale tip is the existing header-chain rule
  (the wallet's own verified tip), unchanged by this row.

### 5.9 A send carries no spend key (D9, G7)

The change that meets the ruling without touching a block rule:

- **Wallet**: a plain send is not signed with the spend key and its
  body has no `spendPub` and no `sig` (L:17560-17570, L:17581-17582;
  the signing at L:14918-14933, L:16224-16247, L:16324-16339). The fee
  weight stops padding for them (wallet/lib/shear_levy.dart:84-95).
  A stored merge body (L:14955-14967) is built the same way, and one
  saved by an older build is rebuilt without the fields before it is
  re-posted (L:14489).
- **Pool and node send route**: the presence check and the two copies
  go (pool/src/wallet_api.js:1301-1303, :1312-1313), and a body that
  still carries `sig`, `signature` or `spendPub` is refused with
  `send_key`. The route is the wallet's API, not a block rule.
- **Relay**: a node attaches no `spendPub` to a send or a transfer it
  relays (crypto/chronoflux.js:1012-1016; the kinds the wallet posts
  through the send route). `spendPub` is already on the strip
  list (crypto/arrival_fields.js:30-35): a row with or without it is
  the same body.

What it must not change, and why the first form of this section was
wrong (PROT, round 2):

- **The compact form.** `compactTx` keeps a send's `sig` when the row
  has one (chronoflux.js:890-891), and the compact row is the merkle
  leaf (node/src/chain.js:261-269, checked at :2311-2314). The first
  form dropped `sig` there. That would have made a 5.9 node refuse a
  block that holds a signed send as a merkle fault, with no
  fingerprint to tell the two kinds of node apart. `compactTx` is not
  edited. A send the wallet builds has no `sig`, so the blocks that
  hold wallet sends have none; a block that does hold one stays as
  valid as it is today.
- **Arrival rules.** `sig` is body and is not on the strip list. A
  send that arrives with a `sig` by p2p or `/queuetx` is still
  admitted and still mined, as today. Refusing it is a block rule: it
  is rule U7 of R68 (uniform transaction shape), with a fingerprint
  token, at the R14 pin move. This section is the non-consensus half
  and leaves that rule to R68.
- Spend authority and body integrity: both are the FS-1 proof, whose
  digest already covers more than the signature did.
- The hello fingerprint: no token names anything this section edits.

What it needs with it:

- The pool and the node ship before or with the wallet: an older send
  route answers 403 `unsigned` to a body without the fields. The
  wallet names that refusal in its send error (today it shows the
  generic failure text, L:4337-4340).
- `signedForAnotherChain` (node/src/store.js:2794-2798) evicts every
  held wallet send when the genesis changes, because their unverifiable
  signature never matches. Without the fields that stops, so the FS-1
  re-check sweep (`dropStaleFlowSpends`, store.js:2760-2791) must
  cover a genesis change; a test pins it.
- R71 (dandelion, code on its own branch) edits `admitWireTx`'s
  callers and pool/src/wallet_api.js; the two meet in those files.

What it does not claim: sends are not made unlinkable by this. The
change row of a send still lets a chain reader recover the sender's
fixed admit base (D7); that is R98.

Rejected: a fresh key per transaction (leaves a dead, malleable field
in every block); moving home-dest coins to one-time dests first (the
tweaked key still names the note and its payer can recover the
identity key).

## 6. D8, as ruled

A lock post carries `portalId` and `dest20` as transaction fields
(L:17604-17613); claim and withdraw posts carry a vout `dest20`
(RES:221-244, RES:1211-1215). These are part of the transaction, and
the mined block publishes them. The owner ruled option (a): the send
post may carry exactly the fields of the transaction the chain will
publish; every other field is refused. Option (b), a literal reading
that would stop every Reserve post until a new transaction form
exists, was not taken.

A plain send's output rows carry a `dest20` when the sealed row has
one, and a withdraw carries a top-level `portalId` and `dest20`; the
block keeps all of these, so they are under the same ruling.

The guard therefore holds, per transaction kind, the list of field
names a post may carry. `from`, `to`, `open`, `portalOpen`, `viewKey`,
`address`, `spendPub`, `sig` and `signature` are on none of them.

The content check runs on the whole body with one exemption, and the
exemption is the shortest list the block itself publishes:

- the value of `dest20` in an output row of any posted transaction;
- on a lock: the top-level `portalId`, `dest20` and `ownerPub`, and
  the `portalId` its output rows carry (L:3152, L:3319);
- on a withdraw: the top-level `portalId` and `dest20`, and the
  `portalId` of its output rows.

No other kind has a top-level exemption. A vote carries no `portalId`
(the wallet refuses to post one, RES:2499-2500) and nothing posts a
`payoutPortalId` (RES:1235; the send route refuses it on a lock,
pool/src/wallet_api.js:1730), so the guard refuses both. Every other value is checked,
`memoCt`, `id`, the vin rows and the other output fields included; a
plain send has no top-level `portalId` or `dest20` at all.

## 7. Found on the way (filed as their own rows, not built here)

Under the owner's rule of 15 Nov 2026 (C-351) every finding outside
this row's scope is its own roadmap row; none is fixed here.

- R104: the pool fails to seal (seal_failed levy_split) and stalls
  when a miner switches dest with a send in the mempool; seen in this
  row's first e2e run; a possible liveness fault of pool and node.
- R106: `readContinuityFigures` (L:10485-10494) builds a pool client
  without consent and by reading never reads the pool.
- R107: with env `SHEAR_DUMP_SEND` set, the client writes each send
  body to a file (L:17060-17063); keep or remove for shipped builds.
- R108: `policy` (L:17442), `ShearReadSync.blockInfo` (RS:1148),
  `pullPool` (L:16503) and `fetchPendingPull` (L:16548) have no caller.

The first finding of this section, F1 (a send posts the spend key),
was ruled into this row by the owner as D9 and is designed in 5.9.

## 8. Files and overlap

Edited when the build starts: L, RS, RES, PC, M, CLI, TT,
wallet/lib/shear_vortex.dart, shear_levy.dart,
wallet/bin/e2e_wallet.dart, and site/docs/content.js (the docs page
that quotes the old warning copy; it is on v12, read by three wallet
tests, so it changes in this row's PR, not on main). New: wallet/lib/shear_request_guard.dart
and the test files of section 9.

Node and pool, for 5.2 and 5.9 only: pool/src/wallet_api.js (the
tranche-book answer gains `vault`; the send route stops asking for
the key), crypto/chronoflux.js (relay attaches no `spendPub` to a
send; `compactTx` is not edited), node/src/store.js (the stale-send sweep on a genesis
change). The first form of this section said no node or pool change
was needed; rounds 1 and D9 changed that.

Overlap:

- R02 (draft PR 66, head 53ffb93c) edits L, shear_pack.dart and
  shear_withdraw.dart in wallet/lib. R85/R92 edit L, RS and RES. No
  code line of L, RS or RES is edited in this row until R02 is on v12;
  then v12 is merged in with a signed-off merge commit and the suite
  is run.
- R98 changes the key form used in 5.5. R01c does not wait for it
  (CoS C-333) and matches whichever form v12 holds.
- R71 meets 5.9 in crypto/chronoflux.js (`admitWireTx`) and
  pool/src/wallet_api.js. R68 takes over the refusal of `sig` on a
  send as a block rule.

An older branch, claude/r01c-wallet-privacy (27 Oct 2026, base before
v12), holds an earlier attempt. It is read for ideas only and is not
merged.

Tests that pin the removed lines and move with the build:
wallet/test/shear_wallet_test.dart:4781-4792 (source pins on
`pool!.notes` and `destProofOpen(homeDest(address))`),
continuum_071_book_test.dart:120-127, body_proven_ingress_test.dart:243,
body_scan_ruling6_test.dart:142 and :437, public_dial_pin_test.dart:63
(the old copy), the three wallet tests that pin the docs page's copy
of it (site/docs/content.js:236: flow_public_consent_test.dart:20,
privacy_hop_absent_test.dart:71, public_dial_pin_test.dart:73), the fake-node routes in
continuum_070_spendable_test.dart, change_height_test.dart and
shear_wallet_test.dart:13573-13635, wallet/test/t18_off_ui_check.dart
(:217, :237, :248, the off-UI signer of a plain send), and the pool
and node tests that post a send with `sig` and `spendPub`.

## 9. Red-first tests

All in new files, except one command added to the test driver
wallet/bin/e2e_wallet.dart (`history`). Each is committed red before
any fix. The first eleven are section 8 of the note; 12 and 13 came
from lane round 1 and D9.

| # | Test | File | At 368749c5 (Dart files and server test run at branch head 1b76e0fc, 9b and 13 again at a5be2edc, test 11 at b70edeaa; 15 Nov 2026) |
|---|---|---|---|
| 1 | No request names the wallet: login, scan, balances, history and the Reserve pane against a recording node, for a node by address and an own node. | wallet/test/r01c_request_guard_test.dart | red: balance, history and Reserve reads carry dests and openings |
| 2 | One pin per removed call, route, call site and stale copy; the send body has no spend key and no from/to/open. | wallet/test/r01c_removed_calls_test.dart | 31 red, 1 green (the builder exists) |
| 3 | Allow-list: routes, query names, pool-only routes, identifiers in any place, post field names; every connection site is guarded; no default lets a request through. | wallet/test/r01c_allow_list_test.dart | red at compile: the guard file does not exist |
| 4 | Spendable only from proven bodies, as a shipped build and as a test build, against a node that lies on balance, notes and history. | wallet/test/r01c_spendable_local_test.dart | red, 4 of 4: a made-up history row is adopted; the test build stays on the notes list; with the scan short of the tip the figure is not ready, yet the planner would still plan a send |
| 5 | History from the scan: one row per payment of the chain, and reading it sends nothing. | wallet/test/r01c_history_local_test.dart | red: reading history sends the node a request |
| 6 | Restore parity: live wallet and seed-only restore agree on notes, Spendable and Pending for coins on a one-time dest. | wallet/test/r01c_restore_parity_test.dart | red: one-time outputs are skipped |
| 7 | Key match is exact: found from the seed alone and kept under the home label; another wallet's output never; our label under another key never. | wallet/test/r01c_key_match_test.dart | 4 pass, 2 red: the two one-time cases |
| 8 | Uniform fetch: a paid and an unpaid wallet make the same requests, whole range, in order. | wallet/test/r01c_uniform_fetch_test.dart | green (a lock): the block requests and the shape of every other request are equal |
| 9 | Reserve pane: one request, the whole book; the public view (current epoch included) equals the node's; no portal figure comes from the node; the wallet's own lock note is found by the scan. | wallet/test/r01c_reserve_book_test.dart | red: the pane names its dest and the book answer has no public view |
| 9b | Pane stake: a seed-only restore shows its own lock as staked and joined, accrued as today; a wallet with no lock shows none. | wallet/test/r01c_reserve_stake_test.dart | red at compile: `ownPortalFigures` does not exist |
| 10 | Warning: the text, the host classes, the request gate, and that the app, the follow worker and the CLI carry the state. | wallet/test/r01c_remote_warning_test.dart | red at compile |
| 11 | Real path on regtest through a recording proxy: mine, send, restore from the seed; same notes, Spendable, Pending and history, change not listed as a row; the same against a node whose tag read fails and one that answers an empty set; the restored wallet sends nearly all it shows and its change is used; the request log names no wallet (only an output row's dest20 value is exempt, and a self-check proves the dest20 check fires). | node/tests/test_r01c_light_scan_e2e_v12.js | 4 pass (toolchain, boot and login, payouts, the send mined and the live wallet right), 6 red (run at b70edeaa; the same at c3a3dda5, 4b25c9fc and c200e790): the live send row has no height; the restore shows 36.630 SHE and 38 notes against 42.319 and 39 live (the change note is missing); against a node that hides its tags on every route it serves them (both self-checks pass) the restore shows 42.570, above the live figure by 0.251 (the send plus its fee: the spent inputs of its own send are counted) and still misses the change note; the restored send is gated; the reads carry dests and openings, the pane read names its dest, and the send posts spendPub and sig |
| 12 | The guard runs at the post site and the read site; a refused post never arrives and is not counted as a node fault; every walk site rethrows a refusal; refused field names; the warning gate at the read site. | wallet/test/r01c_guard_sites_test.dart | red at compile |
| 13 | Server side: the tranche-book answer carries the public vault view; the send route asks for no key and refuses a body that has one; relay attaches no spendPub to a send or a transfer; the compact form of a signed send is unchanged; a b-spend keeps its key. | node/tests/test_r01c_server_v12.js | red: the two tranche-book cases, "does not refuse", "refuses a key", "relay attaches none" for a send and for a transfer; green: the fixture guard, the keyless send, the unchanged compact form, the b-spend |

Tests 3, 10 and 12 import the guard file and 9b a function that do
not exist yet, so they are red at compile time; every other red is an
assertion. Every compile error in the run log was read: all but one
name something this design adds (the guard file and its names,
`registerIdentifiers`, the two warning hooks, `ownPortalFigures`,
`kRemoteNodeWarning`). The one that did not, a name imported twice
in test 9b, was a fault of the test and is fixed after that run.
Test 1 drives the reads in Dart; the send leg and the send, change,
history and restore rows run on the real path in test 11. Test 10
pins the text, the classes, the gate and the wiring; the tap-through
widget test of the dialog with the new text is written in the build
round, on the existing consent dialog test.

Test 5 in the note compared local history with the node's answer. The
node no longer answers that route, so the test compares with what the
fixture chain paid.

Still to write in the build round, each with its cases, named so they
are not lost:

- The warning dialog, on the existing consent widget test
  (flow_public_consent_test.dart:800-850): the new text is shown; no
  request before accept; cancel leaves the node unused; shown once;
  shown for an own node on another machine at login, for one entered
  in Settings mid-session and after an upgrade that carries the old
  consent; not shown for loopback.
- The syncing state on screen (5.8): the figure text and the Send
  button while the scan is short of the tip.
- Spent marks (5.8): cleared on a rewind; saved with the cursor; the
  merge-input and send-planning readers (L:14340, L:14404, L:14437)
  take a spent note from the scan's marks when the node's set is
  empty.
- The send error text against an older send route (5.9).
- A stored merge body from an older build is re-posted without a key
  (5.9).
- A Reserve lock, claim, withdraw and roll through the guard (D8).
- A lock the wallet posts gets its row height from the proven body
  that holds it, and `reserveLockConfirmations` then counts up and the
  vote opens after the wait; the same for withdraw, vote, roll and
  claim rows (5.6).
- The vote after a seed-only restore, the stake of a restored wallet
  after its withdraw or its roll is mined, and under which heading
  (Staked or Idle) the pane shows a restored leaf against the vault's
  epoch (5.2).
- The tranche-book size cap (5.2), the scan page bound and the
  key-match cost per row (5.5).
- Allow-list URL forms: case, doubled slashes, dot segments, a query
  on a route that takes none (5.3).
- Host class from the address a name resolves to, not from the name:
  `localhost`, a name that resolves to loopback, and a name that
  resolves to a public address (5.3, 5.7).
- An outer time cap for the e2e file in tests/slow_caps.js.
- No retry with two send targets really on the path (5.3). On
  loopback a client has one target (RS:206-208, L:17001-17007), so
  this needs the recording client double of the consent tests
  (flow_public_consent_test.dart:977-1116) with consent on and two
  public-class targets; a refusal reaches neither.
- The guard at the four request sites outside the ledger client
  (`ShearReadSync._get`, `probeNodeSeedHeight`, `listenNodeTips`,
  the vortice download): a refused request never arrives (5.3).
- The e2e checker also lists the view key, the full payment code, the
  admit base and the dest openings: the driver derives them in its
  own process and reports only whether a request it made held one.
- The pane's accrued figure stays 0 with the vault past its first
  epoch and the restored leaf under Staked (the fixture chain is in
  epoch 0, where the figure is 0 before any stake is read) (5.2).
- An answer size cap on every read the wallet makes (stats, headers,
  block bodies, the tag set), beside the tranche book (5.2, 5.3).
- The genesis-change sweep with an empty live set (node/src/store.js:
  2762) and with a held send that has no signature (5.9).
- A node that lies on `/stats` or serves a changed body after the
  routes of test 4 are gone; the keyless send queued and mined on a
  node (test 11 does it on the real path).

## 10. Not verified

The design is from reading at 368749c5. The tests of section 9 except
test 11 were run red at 1b76e0fc on 15 Nov 2026 (twelve Dart files and
the server test; G4 is confirmed by test 6: a seed-only restore holds
none of the payments to a one-time dest). Not yet verified:

- The stages of test 11 behind the restore (the restored wallet's own
  send) have not run: they are gated on the restore stage, which is
  red today.
- That the wallet can derive the spend tag of each of its own notes
  from the seed without building a proof (5.8; test 11's hidden-tags
  stage).
- That a note found only by key spends (WH read it as sound; test 11
  sends nearly all of a restored wallet's coins).
- That no hello fingerprint token moves under 5.9 (test_r40
  fingerprint on the pool).
- That stale held sends are swept after a genesis change once they
  carry no signature (5.9).
- That the block-side levy weight check is unaffected by the two
  missing fields (5.9).
- R106 (filed as its own row).
