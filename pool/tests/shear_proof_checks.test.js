// The pool's node of a real chain is given what checks proofs beside the pool's one thread
// (pool/src/shear_boot.js offThread), at both places a node is made, on four threads at most,
// and the pool ends those checks when it stops. With any of it left out
// no test of the pool's own folder would fail (the test that starts a pool in front
// of a Sentinel node is beside the Sentinel's tests, sentinel/tests/test_pool_checks_off_thread.js):
// the source is read as text here.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import * as boot from '../src/shear_boot.js';
import { aheadThreads } from '../../crypto/qr/binius.js';

const HERE = dirname(fileURLToPath(import.meta.url));
// The source without its comment lines: a line that was commented out is not there.
const SOURCE = readFileSync(join(HERE, '..', 'src', 'shear_boot.js'), 'utf8').split('\n').filter((l) => !/^\s*\/\//.test(l)).join('\n');

test('the proofs of blocks are checked on four threads at most, and never on more than a Sentinel node takes by itself', () => {
  assert.equal(boot.POOL_PROOF_THREADS, 4);
  assert.deepEqual([1, 2, 3, 4, 5, 6, 12, 64].map((cores) => boot.poolProofThreads(cores)), [1, 1, 2, 3, 4, 4, 4, 4]);
  for (const cores of [1, 2, 4, 8, 12, 64]) assert.ok(boot.poolProofThreads(cores) <= aheadThreads(cores));
  assert.equal(SOURCE.split('biniusVerifiers(').length, 2, 'one place makes the verifier');
  assert.match(SOURCE, /biniusVerifiers\(\{ bin, workDir, threads: poolProofThreads\(\) \}\)/);
});

test('both nodes of a real chain are given the checks beside the thread, of one proof and of a list', () => {
  assert.match(SOURCE, /^const offThread = \(verifier\) => \(\{ proofsAhead: verifier\.ahead, aheadThreads: verifier\.threads, proofLater: verifier\.later \}\);$/m);
  const made = SOURCE.split('new QNode({').slice(1).map((part) => part.slice(0, part.indexOf('});')));
  assert.equal(made.length, 2, 'the mainnet node and the node of a developer chain');
  for (const node of made) assert.match(node, /^\s*\.\.\.offThread\(verifier\),$/m);
});

test('the pool\'s peer layer is asked to wait for no proof on the thread: once, where it is made', () => {
  const made = SOURCE.split('new QPeers({').slice(1).map((part) => part.slice(0, part.indexOf('onEvent:')));
  assert.equal(made.length, 1);
  assert.match(made[0], /^\s*allBeside: true,$/m);
});

test('the verifier processes of a pool that can run at once, and what one may hold, are named for the service\'s memory sum', () => {
  // The list check of a block, two single checks, the supply replay's one; a batch of 8 each.
  assert.deepEqual([boot.POOL_VERIFIERS_AT_ONCE, boot.POOL_VERIFIER_MIB], [4, 1024]);
});

test('a pool that stops gives up its checks of proofs: after its links are closed, before its chain is', () => {
  const at = ['told = await peers.close(', 'await endChecks();', 'node.close();'].map((call) => {
    assert.equal(SOURCE.split(call).length, 2, `the stop has "${call}" once`);
    return SOURCE.indexOf(call);
  });
  assert.deepEqual(at, [...at].sort((a, b) => a - b), 'the links, then the checks, then the chain');
  assert.equal(SOURCE.split('endChecks: () => verifier.close(),').length, 2);
});
