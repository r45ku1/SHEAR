# The node files the pool runs, and where its copy differs from the node's release

The pool runs the node files of the release it is built on (`crypto/`), as they are. Its copy
differs from that release in two files, `crypto/qr/peer.js` (four places) and `crypto/qr/node.js`
(one place), listed below. Each is for a pool alone, and a node that does not ask for it behaves
as the release does. The test kit `crypto/qr/dev_kit.js` passes `keepProofs` on to a node it
makes, for the tests of that place. The test kit `crypto/qr_dev/peer_kit.js` counts the ports its
dialling test peers tell from 20 000 where the release counts from 40 000, below the ports a
system gives a listening socket: tests alone, no node runs it.

A later node release must carry these five over, or the pool loses what they give. The tests
named fail if one is missing.

| What | Where in `crypto/qr/peer.js` | Why the pool needs it | A node that does not ask | Tests |
|---|---|---|---|---|
| `close({ openHeld })` | `close`, `#sendHeld`, `#heldPace` and `heldPace()` (the same pace, read by the pool when it tells its node at a start of the shares it kept), `#closeNow`, `BLOCK_TOLD_STAY_MS`, the field `toldAt` set in `#tell` (for a branch change too) | At a stop the pool opens the shares of its own miners that it still holds alone, tells its node of them at the pace a node reads, and waits until they are sent. | `close()` with no option lets go of what it holds and tells no peer, as before. | `crypto/qr_peer_close_held.test.js`, `pool/tests/shear_stop_held.test.js` |
| `givenTip()` | `givenTip`, the field `given` of a peer, `#tell` | The pool's count of nodes online: a block that is given is not answered, so a peer the pool gave its block to would read as one block behind. | Nothing of a sync or of what is asked of a peer reads it. | `pool/tests/shear_nodes_online.test.js` |
| `unheld` | the constructor, `#holdFalse` | The pool's own node above it, on the same machine, is not held off: a pool has that one node above it. | With no address named every peer is held off as in the release. Only an address of this machine can be named. | `pool/tests/shear_sentinel_fault.test.js` |
| `openShare(share)` | `openShare` in `crypto/qr/peer.js` | A share the pool kept over its stop is taken into the open at its next start and every peer is told of it as of any open share. Called again for a share that is in the open here already, it tells the peers that were not told (a link made since), so the pool can tell its node again when the link went in between. A share goes on a stem once; put into the node's share pool alone, no node would be told of it, and it would be paid only by a block the pool itself finds. | The method is never called. | `crypto/qr_peer_close_held.test.js`, `pool/tests/shear_stop_held.test.js` |
| `keepProofs` | the constructor, `#pruneSome` and `pruneProofs` in `crypto/qr/node.js` | The pool's own node drops no proof of its chain: its public supply figures are checked from every proof, and proofs dropped from its folder cannot be put back there. | It prunes the proofs of blocks 1,000 or more below its tip, as the release does. | `crypto/qr_node_keep_proofs.test.js`, `pool/tests/shear_keep_proofs.test.js`, `pool/tests/shear_mainnet.test.js` |

Base release: Shear Sentinel 11.3.1.
