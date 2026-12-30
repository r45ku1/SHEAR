// ShearK-Miner thread count: --threads, -t, and SHEAR_THREADS (quill/config.js, quill/main.js,
// quill/machine.js). The refusals and the start line go through the shear-k command itself.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { encodeClaimTag } from '../../crypto/qr/claim_tag_text.js';
import { hashWorkerBytes } from '../../crypto/shear_hash.js';
import { minerConfig, MinerConfigError, USAGE } from '../quill/config.js';
import { BATCH as NODE_BATCH } from '../quill/miner.js';
import { BATCH as POOL_BATCH } from '../quill/pool.js';

const MAIN = fileURLToPath(new URL('../quill/main.js', import.meta.url));
const tag = encodeClaimTag(randomBytes(48));
const at = { platform: 'linux', env: {}, home: '/home/tester' };
const cfg = (argv, more = {}) => minerConfig(argv, { ...at, ...more });
const run = (args, env = {}, timeout = 60_000) => spawnSync(process.execPath, [MAIN, ...args], {
  encoding: 'utf8', timeout, env: { ...process.env, ...env },
});

// The real shear-k command, pointed at a closed port, stopped once its start line is out.
function startOnce(args, env) {
  const dir = mkdtempSync(join(tmpdir(), 'sheark-threads-'));
  const child = spawn(process.execPath, [MAIN, '--network', 'regtest', '--claim-key', tag, '--node', '127.0.0.1:1', '--shares', join(dir, 's.jsonl'), ...args], {
    env: { ...process.env, ...env },
  });
  let out = '';
  let err = '';
  child.stdout.on('data', (d) => { out += d; });
  child.stderr.on('data', (d) => { err += d; });
  return new Promise((resolve) => {
    const timer = setTimeout(() => finish('timeout'), 30_000);
    let settled = false;
    const finish = (seen) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      const done = () => {
        rmSync(dir, { recursive: true, force: true });
        resolve({ seen, out, err });
      };
      if (child.exitCode !== null || child.signalCode !== null) done();
      else {
        child.once('exit', done);
        child.kill('SIGTERM');
      }
    };
    const poke = () => {
      if (/mining on /.test(out) || child.exitCode !== null) finish('seen');
    };
    child.stdout.on('data', poke);
    child.on('exit', poke);
  });
}

const REFUSAL = /threads: give a whole number from 1 to 256/;
// The hash library says which pages it took. Those lines are not the thread count, and
// this test does not judge them. Any other stderr line still fails.
const PAGE_LINES = [
  'ShearK-Miner: huge pages unavailable, using 4K pages',
  'ShearK-Miner: jit-full uses the full dataset (1 GB pages, then 2 MB, then normal); pool/node still light-verify (same digest)',
  'ShearK-Miner: 1 GB pages unavailable; full dataset is on 2 MB huge pages.',
  'ShearK-Miner: full dataset is on normal pages. 1 GB pages and 2 MB huge pages were not available.',
  'ShearK-Miner: fix: enable huge pages (Linux: vm.nr_hugepages for 2 MB, hugepagesz=1G hugepages=N for 1 GB; Windows: Lock Pages in Memory / SeLockMemoryPrivilege). Hashrate is lower on normal pages.',
];
const PAGE_NOTE = new RegExp(`^(?:${PAGE_LINES.map((line) => line.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|')})\\n`, 'gm');
const aside = (text) => String(text).replaceAll(tag, '<tag>').replace(PAGE_NOTE, '').replace(/secrets kept in \S+/g, 'secrets kept in <file>');
const named = (args) => args.filter((a) => a !== tag).join(' ') || '(no thread option)';

test('shear-k takes --threads and -t, and a wrong count is refused in plain words', async () => {
  const faults = [];
  const help = run(['--help']);
  if (help.status !== 0) faults.push(`help status ${help.status}`);
  if (!help.stdout.includes('-t, --threads <n>')) faults.push('help does not name -t, --threads');
  if (!help.stdout.includes('SHEAR_THREADS')) faults.push('help does not name SHEAR_THREADS');
  if (!help.stdout.includes('whole rig')) faults.push('help does not say one miner uses the whole rig');
  if (help.stdout.includes('default: 4')) faults.push('help still says the default is 4');
  if (help.stdout !== USAGE.trimEnd() + '\n' && !help.stdout.includes('-t, --threads <n>')) faults.push('help is not the command usage');

  const honest = ['--network', 'regtest', '--claim-key', tag];
  for (const args of [
    [...honest, '-t', '0'],
    [...honest, '--threads', '257'],
    [...honest, '--threads', '1.5'],
    [...honest, '-t', 'two'],
    [...honest, '--threads', '08'],
    ['-t', '0'],
  ]) {
    const r = run(args);
    const err = aside(r.stderr);
    if (r.status !== 2) faults.push(`${named(args)} status ${r.status}`);
    if (!REFUSAL.test(err)) faults.push(`${named(args)} said ${JSON.stringify(err)}`);
    if (/at\s+\S+\s+\(|node:internal/.test(err)) faults.push(`${named(args)} printed a trace`);
  }
  const envBad = run([...honest, '--node', '127.0.0.1:1'], { SHEAR_THREADS: '0' }, 20_000);
  if (envBad.status !== 2 || !/SHEAR_THREADS: give a whole number from 1 to 256/.test(aside(envBad.stderr))) {
    faults.push(`SHEAR_THREADS=0 said status ${envBad.status} ${JSON.stringify(aside(envBad.stderr))}`);
  }
  const twice = run([...honest, '-t', '2', '--threads', '3']);
  if (twice.status !== 2 || !/--threads is given twice/.test(aside(twice.stderr))) {
    faults.push(`-t and --threads said status ${twice.status} ${JSON.stringify(aside(twice.stderr))}`);
  }
  const bare = run([...honest, '-t']);
  if (bare.status !== 2 || !/needs a value/.test(aside(bare.stderr))) faults.push(`bare -t said ${JSON.stringify(aside(bare.stderr))}`);

  try {
    if (cfg(honest).threads !== null) faults.push(`unset threads is ${cfg(honest).threads}`);
    if (cfg([...honest, '--threads', '8']).threads !== 8) faults.push(' --threads 8 was not 8');
    if (cfg([...honest, '--threads=2']).threads !== 2) faults.push('--threads=2 was not 2');
    if (cfg([...honest, '-t', '3']).threads !== 3) faults.push('-t 3 was not 3');
    if (cfg([...honest, '-t', '64']).threads !== 64) faults.push('-t 64 was not 64');
    if (cfg([...honest, '-t', '256']).threads !== 256) faults.push('-t 256 was not 256');
    if (cfg(honest, { env: { SHEAR_THREADS: '5' } }).threads !== 5) faults.push('SHEAR_THREADS 5 was not 5');
    if (cfg(honest, { env: { SHEAR_THREADS: '' } }).threads !== null) faults.push('empty SHEAR_THREADS was not unset');
    if (cfg([...honest, '-t', '6'], { env: { SHEAR_THREADS: '5' } }).threads !== 6) faults.push('the option did not win');
  } catch (e) {
    faults.push(`settings threw ${e instanceof MinerConfigError ? e.message : e}`);
  }

  // The batch, the note, and the call that sets the count before mining. On the published
  // miner these are absent, so this one failure lists them with the option checks above.
  try {
    const { batchFor, BATCH_PER_THREAD, threadNotes } = await import('../quill/machine.js');
    const MiB = 1024 * 1024;
    if (BATCH_PER_THREAD !== 64) faults.push(`BATCH_PER_THREAD is ${BATCH_PER_THREAD}`);
    if (batchFor(1) !== 64) faults.push(`batchFor(1) is ${batchFor(1)}`);
    if (batchFor(2) !== 128) faults.push(`batchFor(2) is ${batchFor(2)}`);
    if (batchFor(4) !== NODE_BATCH) faults.push(`batchFor(4) is ${batchFor(4)}, not today's ${NODE_BATCH}`);
    if (!(batchFor(1) < NODE_BATCH)) faults.push('one thread still waits on the four-thread batch');
    const cores = threadNotes({ threads: 12, cpus: 8, workerBytes: 130 * MiB, totalMem: 16_384 * MiB });
    if (!cores.some((n) => n.includes('more than the 8'))) faults.push(`no cores note: ${JSON.stringify(cores)}`);
    const mem = threadNotes({ threads: 8, cpus: 8, workerBytes: 130 * MiB, totalMem: 1_024 * MiB });
    if (!mem.some((n) => n.includes('more than 80%'))) faults.push(`no memory note: ${JSON.stringify(mem)}`);
  } catch (e) {
    faults.push(`batch and notes: ${e instanceof Error && e.code === 'ERR_MODULE_NOT_FOUND' ? 'machine.js is not there' : (e instanceof Error ? e.message : e)}`);
  }
  try {
    const src = readFileSync(new URL('../quill/main.js', import.meta.url), 'utf8');
    const call = src.indexOf('setUpThreads(config, plan)');
    const start = src.indexOf('miner.start()');
    if (!(call > 0 && start > call)) faults.push('the count is not set before mining starts');
    if (src.indexOf('setHashWorkers(count)') < 0) faults.push('setHashWorkers is not called before the first batch');
    if (!src.includes('One miner uses your whole rig')) faults.push('an unset count does not say it uses the whole rig');
    if (!src.includes('batchFor(threads)')) faults.push('the batch does not follow the count');
  } catch (e) {
    faults.push(`main.js: ${e instanceof Error ? e.message : e}`);
  }

  const os = await import('node:os');
  const { miningCount, THREADS_MAX } = await import('../quill/machine.js');
  const cpus = os.availableParallelism();
  if (!(cpus < THREADS_MAX)) faults.push(`this machine reports ${cpus} cores, so a legal count cannot sit above them`);
  else {
    const above = cpus + 1;
    const whole = miningCount({ asked: null, cpus, workerBytes: hashWorkerBytes(), totalMem: os.totalmem(), freeBytes: os.freemem() });
    const word = `${whole} ${whole === 1 ? 'thread' : 'threads'}`;
    const lines = [
      { args: [], env: {}, line: new RegExp(`One miner uses your whole rig: ${word}`), also: /Updating: close your old miner windows, then start the new one\./, mining: new RegExp(`; ${word}$`, 'm'), name: 'the whole machine' },
      { args: ['-t', '2'], env: { SHEAR_THREADS: '8' }, line: /; 2 threads$/m, quiet: /whole rig/, name: '-t 2 over SHEAR_THREADS' },
      { args: [], env: { SHEAR_THREADS: '1' }, line: /; 1 thread$/m, quiet: /whole rig/, name: 'SHEAR_THREADS 1' },
      { args: ['-t', String(above)], env: {}, line: new RegExp(`; ${above} threads$`, 'm'), note: new RegExp(`${above} threads is more than the ${cpus} this machine runs at once`), quiet: /whole rig/, name: 'above the cores' },
    ];
    for (const c of lines) {
      const got = await startOnce(c.args, c.env);
      const err = aside(got.err);
      const mining = aside(got.out).trim().split('\n').filter((l) => /mining on /.test(l)).join(' | ');
      if (got.seen !== 'seen' || !/mining on /.test(got.out)) faults.push(`no start line for ${c.name}: ${JSON.stringify(err)}`);
      else if (!c.line.test(got.out)) faults.push(`start line for ${c.name} does not say the count: ${mining}`);
      if (c.mining && !c.mining.test(got.out)) faults.push(`mining line for ${c.name} does not say the count: ${mining}`);
      if (c.also && !c.also.test(got.out)) faults.push(`missing the update line for ${c.name}`);
      if (c.note && !c.note.test(got.out)) faults.push(`no cores note for ${c.name}`);
      if (c.quiet && c.quiet.test(got.out)) faults.push(`${c.name} speaks of the whole rig`);
      if (err !== '') faults.push(`stderr for ${c.name}: ${JSON.stringify(err)}`);
    }
  }
  assert.deepEqual(faults, []);
});

test('attack: one bad count on an otherwise honest command is the plain refusal', () => {
  const honest = ['--network', 'regtest', '--claim-key', tag, '-t', '4'];
  assert.equal(cfg(honest).threads, 4);
  for (const bad of ['0', '257', '-1', '1.5', 'two', '', '08', ' 4']) {
    const r = run(['--network', 'regtest', '--claim-key', tag, '--threads', bad]);
    assert.equal(r.status, 2, r.stderr);
    assert.match(r.stderr, REFUSAL, bad);
  }
});

test('the option wins over SHEAR_THREADS', () => {
  assert.equal(cfg(['--claim-key', tag, '-t', '2'], { env: { SHEAR_THREADS: '8' } }).threads, 2);
  assert.equal(cfg(['--claim-key', tag], { env: { SHEAR_THREADS: '8' } }).threads, 8);
  assert.equal(cfg(['--claim-key', tag]).threads, null);
});

test('the batch follows the count, and four threads keep today\'s 256', async () => {
  const { batchFor, BATCH_PER_THREAD } = await import('../quill/machine.js');
  assert.equal(BATCH_PER_THREAD, 64);
  assert.equal(NODE_BATCH, 256);
  assert.equal(POOL_BATCH, 256);
  assert.equal(batchFor(1), 64);
  assert.equal(batchFor(2), 128);
  assert.equal(batchFor(3), 192);
  assert.equal(batchFor(4), 256);
  assert.equal(batchFor(4), NODE_BATCH);
  assert.equal(batchFor(8), 256);
  assert.equal(batchFor(64), 256);
  assert.ok(batchFor(1) < NODE_BATCH);
});

test('a note when the count is above the machine\'s cores or its memory', async () => {
  const { threadNotes } = await import('../quill/machine.js');
  const MiB = 1024 * 1024;
  assert.deepEqual(threadNotes({ threads: 4, cpus: 8, workerBytes: 130 * MiB, totalMem: 16_384 * MiB }), []);
  assert.deepEqual(threadNotes({ threads: 12, cpus: 8, workerBytes: 130 * MiB, totalMem: 16_384 * MiB }), [
    '12 threads is more than the 8 this machine runs at once: the extra threads take turns and add little',
  ]);
  assert.deepEqual(threadNotes({ threads: 8, cpus: 8, workerBytes: 130 * MiB, totalMem: 1_024 * MiB }), [
    '8 threads take about 1040 MiB of memory, more than 80% of the 1024 MiB this machine has',
  ]);
  assert.deepEqual(threadNotes({ threads: 8, cpus: 8, workerBytes: null, totalMem: 1_024 * MiB }), []);
});

test('the command sets the count before it mines, and the batch it asks for follows the count', () => {
  const src = readFileSync(new URL('../quill/main.js', import.meta.url), 'utf8');
  const call = src.indexOf('setUpThreads(config, plan)');
  const start = src.indexOf('miner.start()');
  assert.ok(call > 0 && start > call, 'the count is set before mining starts');
  assert.ok(src.indexOf('setHashWorkers(count)') > 0, 'the library is told the count');
  assert.match(src, /One miner uses your whole rig/);
  assert.ok(src.includes('batchFor(threads)'), 'the batch follows the count');
  assert.equal(src.split('miner.start()').length, 3, 'both the node and the pool start after the count is set');
});

// The start line, read from the command, then the process is stopped. Nothing is mined:
// the node port is closed. A count above this machine's cores is still a plain note.
test('the start line says how many threads run', async () => {
  const os = await import('node:os');
  const { miningCount, THREADS_MAX } = await import('../quill/machine.js');
  const cpus = os.availableParallelism();
  assert.ok(cpus < THREADS_MAX, `this machine reports ${cpus} cores, so a legal count cannot sit above them`);
  const above = cpus + 1;
  const whole = miningCount({ asked: null, cpus, workerBytes: hashWorkerBytes(), totalMem: os.totalmem(), freeBytes: os.freemem() });
  const word = `${whole} ${whole === 1 ? 'thread' : 'threads'}`;
  const cases = [
    { args: [], env: {}, line: new RegExp(`One miner uses your whole rig: ${word}`), also: /Updating: close your old miner windows, then start the new one\./, mining: new RegExp(`; ${word}$`, 'm') },
    { args: ['-t', '2'], env: { SHEAR_THREADS: '8' }, line: /; 2 threads$/m, quiet: /whole rig/ },
    { args: [], env: { SHEAR_THREADS: '1' }, line: /; 1 thread$/m, quiet: /whole rig/ },
    { args: ['-t', String(above)], env: {}, line: new RegExp(`; ${above} threads$`, 'm'), note: new RegExp(`${above} threads is more than the ${cpus} this machine runs at once`), quiet: /whole rig/ },
  ];
  for (const c of cases) {
    const got = await startOnce(c.args, c.env);
    assert.equal(got.seen, 'seen', `no start line\n${aside(got.out)}\n${aside(got.err)}`);
    assert.match(got.out, c.line, aside(got.out));
    if (c.mining) assert.match(got.out, c.mining, aside(got.out));
    if (c.also) assert.match(got.out, c.also, aside(got.out));
    if (c.note) assert.match(got.out, c.note, aside(got.out));
    if (c.quiet) assert.doesNotMatch(got.out, c.quiet, aside(got.out));
    assert.equal(aside(got.err), '');
  }
});

// No shear-k process: the count is chosen here, and the program text is read.
test('no count uses the machine, and a given count is kept', async () => {
  const { miningCount, THREADS_MAX } = await import('../quill/machine.js');
  const MiB = 1024 * 1024;
  const worker = 130 * MiB;
  const plenty = 64 * 1024 * MiB;
  assert.equal(THREADS_MAX, 256);
  assert.equal(miningCount({ asked: null, cpus: 6, workerBytes: worker, totalMem: plenty }), 6);
  assert.equal(miningCount({ asked: 2, cpus: 6, workerBytes: worker, totalMem: plenty }), 2);
  assert.equal(miningCount({ asked: null, cpus: 8, workerBytes: worker, totalMem: 1024 * MiB }), 6);
  assert.equal(miningCount({ asked: 8, cpus: 8, workerBytes: worker, totalMem: 1024 * MiB }), 8);
  assert.equal(miningCount({ asked: null, cpus: 400, workerBytes: worker, totalMem: plenty }), THREADS_MAX);
  assert.equal(miningCount({ asked: null, cpus: 4, workerBytes: null, totalMem: plenty }), 4);
  assert.equal(miningCount({ asked: null, cpus: 0, workerBytes: worker, totalMem: plenty }), 1);

  const honest = ['--network', 'regtest', '--claim-key', tag];
  assert.equal(cfg(honest).threads, null);
  assert.equal(cfg([...honest, '-t', '256']).threads, 256);
  assert.throws(() => cfg([...honest, '--threads', '257']), (e) => e instanceof MinerConfigError && /give a whole number from 1 to 256/.test(e.message));
  assert.match(USAGE, /whole rig/);
  assert.equal(USAGE.includes('default: 4'), false);
  assert.equal(/split|several copies|one copy only/i.test(USAGE), false);

  const src = readFileSync(new URL('../quill/main.js', import.meta.url), 'utf8');
  assert.match(src, /setHashWorkers\(count\)/);
  assert.match(src, /One miner uses your whole rig/);
  assert.match(src, /Updating: close your old miner windows, then start the new one\./);
  assert.equal(/split|several copies|one copy only/i.test(src), false);

  const readme = readFileSync(new URL('../pack/quill/README.txt', import.meta.url), 'utf8');
  assert.match(readme, /One miner uses your whole rig/);
  assert.match(readme, /Updating: close your old miner windows, then start the new one\./);
  assert.equal(/split|several copies|one copy only/i.test(readme), false);

  const native = readFileSync(new URL('../../crypto/native/shearhash.c', import.meta.url), 'utf8');
  const hashJs = readFileSync(new URL('../../crypto/shear_hash.js', import.meta.url), 'utf8');
  assert.match(native, /#define SHEAR_HASH_WORKERS_MAX 256\b/);
  assert.match(hashJs, /HASH_WORKERS_MAX = 256\b/);
});
