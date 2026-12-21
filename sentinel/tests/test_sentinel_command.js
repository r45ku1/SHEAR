// Shear Sentinel: the command's stop. A stop asked for while the node starts (SIGINT, SIGTERM,
// or the starting program gone) is not lost and does not kill the process: the node starts,
// is stopped at once, and the command exits 0 with the chain folder closed. (Before, the
// handlers were put on only after the start; a service manager that stopped the node while
// it opened its chain killed it with its folder open.) Nothing here opens a chain: the start
// is one the test resolves when it chooses.
import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';

import { runCommand } from '../src/command.js';

const STOPS = ['SIGINT', 'SIGTERM', 'disconnect'];
const ARGS = ['--network', 'regtest', '--regtest-genesis', '2026-12-20T00:00:00Z', '--datadir', '/nonexistent-sentinel-command-test', '--no-wallet-service', '--no-miner-service'];

// A process, as far as the command uses one: its events, its channel and its exit.
function fakeProcess() {
  const proc = new EventEmitter();
  proc.sent = [];
  proc.exits = [];
  proc.send = (m) => { proc.sent.push(m); };
  proc.exit = (code) => { proc.exits.push(code); };
  return proc;
}

// A start the test finishes: `begun` resolves when the command has called it (with how many
// stop handlers the process had by then), finish(running) or fail(error) ends it.
function heldStart(proc) {
  const held = {};
  held.begun = new Promise((done) => { held.began = done; });
  held.start = () => {
    held.began(Object.fromEntries(STOPS.map((s) => [s, proc.listenerCount(s)])));
    return new Promise((done, failed) => { held.finish = done; held.fail = failed; });
  };
  return held;
}

function fakeRunning() {
  const r = { stops: 0, port: 1, walletPort: null, minerPort: null, node: { height: 0 } };
  r.stop = async () => { r.stops += 1; };
  return r;
}

const quiet = { say: () => {}, stamp: () => {}, sayError: () => {} };
const turns = async (n = 20) => {
  for (let i = 0; i < n; i++) await new Promise((done) => { setImmediate(done); });
};

test('the stop handlers are on the process before the start is asked for', async () => {
  const proc = fakeProcess();
  const held = heldStart(proc);
  const ran = runCommand(ARGS, { proc, start: held.start, ...quiet });
  assert.deepEqual(await held.begun, { SIGINT: 1, SIGTERM: 1, disconnect: 1 });
  held.finish(fakeRunning());
  assert.equal(await ran, null);
});

for (const signal of STOPS) {
  test(`a ${signal} while the node starts stops it once it is up, and the command exits 0 without saying it is up`, async () => {
    const proc = fakeProcess();
    const held = heldStart(proc);
    const ran = runCommand(ARGS, { proc, start: held.start, ...quiet });
    await held.begun;
    proc.emit(signal);
    await turns();
    assert.deepEqual(proc.exits, [], 'nothing ends while the start runs');
    const running = fakeRunning();
    held.finish(running);
    await ran;
    await turns();
    assert.equal(running.stops, 1);
    assert.deepEqual(proc.exits, [0]);
    assert.deepEqual(proc.sent, [], 'no `up` for a node that was asked to stop');
    // A second ask is not a second stop.
    for (const s of STOPS) proc.emit(s);
    await turns();
    assert.equal(running.stops, 1);
  });
}

test('a stop asked for while a start is refused leaves the refusal: exit 2 and nothing to stop', async () => {
  const { SentinelStartError } = await import('../src/sentinel.js');
  const proc = fakeProcess();
  const held = heldStart(proc);
  const ran = runCommand(ARGS, { proc, start: held.start, ...quiet });
  await held.begun;
  proc.emit('SIGTERM');
  held.fail(new SentinelStartError('refused for the test'));
  assert.equal(await ran, 2);
  await turns();
  assert.deepEqual(proc.exits, []);
  // The process has its own way with a signal again.
  assert.deepEqual(STOPS.map((s) => proc.listenerCount(s)), [0, 0, 0]);
});

test('a node that is up stops on a signal once, as before', async () => {
  const proc = fakeProcess();
  const held = heldStart(proc);
  const ran = runCommand(ARGS, { proc, start: held.start, ...quiet });
  await held.begun;
  const running = fakeRunning();
  held.finish(running);
  assert.equal(await ran, null);
  assert.equal(proc.sent[0]?.type, 'up');
  proc.emit('SIGTERM');
  proc.emit('SIGINT');
  await turns();
  assert.equal(running.stops, 1);
  assert.deepEqual(proc.exits, [0]);
});

// The release a Sentinel ships in is the one it names (sentinel/package.json, which the packs
// are named by too): 11.2.1, the release of the mainnet pin at block 224.
test('--version names the release this Sentinel ships in, 11.2.1', async () => {
  const said = [];
  const code = await runCommand(['--version'], { proc: fakeProcess(), start: () => { throw new Error('no start for --version'); }, say: (t) => { said.push(t); }, stamp: () => {}, sayError: () => {} });
  assert.equal(code, 0);
  assert.deepEqual(said, ['shear-sentinel 11.2.1']);
});
