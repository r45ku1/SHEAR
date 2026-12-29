# The node files the pool runs, and the eight places in them that only a pool asks for

The pool runs the node's own files (`crypto/`), as they are: there is one node code, and the
pool has no copy of its own. Two of those files, `crypto/qr/peer.js` (seven places) and
`crypto/qr/node.js` (one place), hold eight places that are there for a pool. Each is off unless
it is asked for, and only the pool asks (`pool/src/shear_boot.js`): the Sentinel has no setting
for any of them. The test kit `crypto/qr/dev_kit.js` passes `keepProofs` on to a node it makes,
for the tests of that place. The test kit `crypto/qr_dev/peer_kit.js` counts the ports its
dialling test peers tell from 20 000, below the ports a system gives a listening socket: tests
alone, no node runs it.

A change to these files must keep the eight, or the pool loses what they give. The tests named
fail if one is missing.

| What | Where in `crypto/qr/peer.js` | Why the pool needs it | A node that does not ask | Tests |
|---|---|---|---|---|
| `close({ openHeld })` | `close`, `#sendHeld`, `#heldPace` and `heldPace()` (the same pace, read by the pool when it tells its node at a start of the shares it kept), `#closeNow`, `BLOCK_TOLD_STAY_MS`, the field `toldAt` set in `#tell` (for a branch change too) | At a stop the pool opens the shares of its own miners that it still holds alone, tells its node of them at the pace a node reads, and waits until they are sent. | `close()` with no option lets go of what it holds and tells no peer, as before. | `crypto/qr_peer_close_held.test.js`, `pool/tests/shear_stop_held.test.js` |
| `givenTip()` | `givenTip`, the field `given` of a peer, `#tell` | The pool's count of nodes online: a block that is given is not answered, so a peer the pool gave its block to would read as one block behind. | Nothing of a sync or of what is asked of a peer reads it. | `pool/tests/shear_nodes_online.test.js` |
| `unheld` | the constructor, `#holdFalse` | The pool's own node above it, on the same machine, is not held off: a pool has that one node above it. | With no address named that node is held off as any peer is. Only an address of this machine can be named. | `pool/tests/shear_sentinel_fault.test.js` |
| `openShare(share)` | `openShare` in `crypto/qr/peer.js` | A share the pool kept over its stop is taken into the open at its next start and every peer is told of it as of any open share. Called again for a share that is in the open here already, it tells the peers that were not told (a link made since), so the pool can tell its node again when the link went in between. A share goes on a stem once; put into the node's share pool alone, no node would be told of it, and it would be paid only by a block the pool itself finds. | The method is never called. | `crypto/qr_peer_close_held.test.js`, `pool/tests/shear_stop_held.test.js` |
| `allBeside` | the constructor, `#onNamed`, `#openRead` (`asked` 'named'), `#keep` (`sure`), `#askNamed`, `#assemble` in `crypto/qr/peer.js` | With the ways to check proofs beside the thread, it waits for no proof in two more places. A payment a block names, asked of the block's sender, is checked beside the thread in its turn and kept until then (one answer's worth for a peer at most: that peer is asked for no more meanwhile). A block in short form of which the node lacks a payment is left to a sync, whose proofs are checked as a list. | A named payment is checked, and a short-form block's missing payments are asked for and the block taken. | `crypto/qr_named_fetch_peer.test.js`, `sentinel/tests/test_pool_checks_off_thread.js`, `pool/tests/shear_proof_checks.test.js` |
| `checkingAhead()` | `checkingAhead` in `crypto/qr/peer.js` | A block a worker of the pool finds while the pool's node checks a block its Sentinel node named is taken as a share only (`pool/src/shear_share.js`): the chain has a block at that height already. | It is a question that changes nothing: nothing of a sync or of what is asked of a peer reads it. | `crypto/qr_peer_proofs_ahead.test.js`, `pool/tests/shear_block_aside.test.js`, `sentinel/tests/test_pool_checks_off_thread.js` |
| `nodeAbove` | the constructor, `#aboveLinked`, `#othersLead`, `#considerSync`, `#race`, `#syncEnd` (`moved`), `#onCompact`, `#assemble`, `#pump`, `#closed` in `crypto/qr/peer.js` | The pool gives work on the chain its own Sentinel node holds. While that node is linked the pool's node follows its chain alone, and what a seed itself names or gives is not taken: another peer the pool dialled (a seed) is not asked for its headers, a sync a seed leads ends when the node is linked, and a block a seed gives fresh is not read. A seed is asked for blocks of the run that node leads, is told the pool's blocks, and its own blocks are taken only while the link is down. | With no node named every peer that names more work is asked. | `crypto/qr_peer_node_above.test.js`, `crypto/qr_peer_proofs_ahead.test.js`, `pool/tests/shear_seed_ahead.test.js` |
| `keepProofs` | the constructor, `#pruneSome` and `pruneProofs` in `crypto/qr/node.js` | The pool's own node drops no proof of its chain: its public supply figures are checked from every proof, and proofs dropped from its folder cannot be put back there. | It prunes the proofs of blocks 1,000 or more below its tip. | `crypto/qr_node_keep_proofs.test.js`, `pool/tests/shear_keep_proofs.test.js`, `pool/tests/shear_mainnet.test.js` |

## A node that does not ask

- `close()` with no option and a node made without `keepProofs`, `unheld` or `nodeAbove` do what the
  column "A node that does not ask" says: the tests named in those four rows hold it.
- `givenTip()`, `openShare()` and `checkingAhead()` are calls. A node that never makes them is held by
  `sentinel/tests/test_one_node_code.js`: the Sentinel's code names none of the eight, so whoever
  makes the Sentinel ask for one by its name meets that test, and changes what a node does and,
  for `openHeld` and `openShare`, what its peers can learn of whose shares they are.
- Two things are kept on every node, asked or not, and read by the pool's calls alone: for each
  peer the block it was last given (`given`, set only for a peer that was at the block before),
  and the time a block was last told (`toldAt`).
  Both are in memory only, are sent to nobody and go with the link or the node.
- One more node file differs from release 11.3.1, and not for a pool alone: `close()` of the
  proof verifiers (`crypto/qr/binius.js`) now gives a promise of the time the checks it gave up
  have ended, their processes gone and their work files removed. Every node's verifier has it.
  The pool's stop waits for it; the Sentinel's stop calls `close()` as the release does and does
  not wait, so a Sentinel stops as before. Tests: `crypto/qr_binius_ahead.test.js`,
  `sentinel/tests/test_pool_checks_off_thread.js`.

## Where the eight came from

Five were first in the pool's own copy of the two files, on the node release 11.3.1, which did
not have them. From v11.4.0 the node release is built from these same files. The sixth,
`allBeside`, came after it and was never in a copy. The seventh, `checkingAhead()`, came after
that too and was never in a copy: a question only, asked by the pool's share desk. The eighth, `nodeAbove`,
came last, with seeds in mind, and was never in a copy.
