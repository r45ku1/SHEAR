// Lanes round 1 red tests. Uncommitted. They drive the range search the miner ships.
// A passing assertion is the behaviour the lanes asked for. On this head the faults fail it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, writeFileSync, unlinkSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { TEMPLATE_KEYS } from '../../crypto/qr/block.js';
import { claimKeyTag } from '../../crypto/qr/dins.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { meetsWork, shareFloorTier, tierWork, blockWork } from '../../crypto/qr/share_dag.js';
import { MINER_MSG as M } from '../../sentinel/src/miner_service.js';
import { poolMiner } from '../quill/pool.js';
import { quillMiner } from '../quill/miner.js';
import { miningCount, threadNotes } from '../quill/machine.js';
import { chooseHashMode } from '../quill/hash_mode.js';
import { openScreen } from '../quill/screen.js';

const LIGHT_BYTES = 136314880;
const GiB = 1024 * 1024 * 1024;

const until = async (what, fn, ms = 3_000) => {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 10));
  }
};

function blankTemplate() {
  const template = {};
  for (const key of TEMPLATE_KEYS) template[key] = key.endsWith('Root') ? Buffer.alloc(48) : 0n;
  return template;
}

function seatOf(bits = 0x00140000) {
  let closed = false;
  const submitted = [];
  let answer = { ok: true };
  return {
    submitted,
    answerWith(next) { answer = next; },
    job: {
      prev: randomBytes(48),
      timeMs: 1n,
      bits,
      template: blankTemplate(),
      dev: false,
      feeBps: 0,
      poolCommitment: Buffer.alloc(48),
    },
    get closed() { return closed; },
    async submit(bytes) {
      submitted.push(bytes);
      return answer;
    },
    close() { closed = true; },
  };
}

function waitForMark(mark, result) {
  return new Promise((resolve) => {
    const timer = setInterval(() => {
      if (mark[0] === 0) return;
      clearInterval(timer);
      resolve(result());
    }, 5);
  });
}

function shareDigest(bits) {
  const floor = shareFloorTier(bits);
  const share = tierWork(floor);
  const block = blockWork(bits);
  for (let i = 0; i < 32; i += 1) {
    for (let v = 1; v < 256; v += 1) {
      const digest = Buffer.alloc(32);
      digest[i] = v;
      if (meetsWork(digest, share) && !meetsWork(digest, block)) return digest;
    }
  }
  throw new Error(`no share digest for bits ${bits}`);
}

function stripSgr(text) {
  return text.replace(/\x1b\[[0-9;]*m/g, '');
}

function scriptedLink() {
  let tip = { height: 3, id: Buffer.alloc(48, 1), floorTier: 0, topTier: 8, bits: 1 };
  let onTip = null;
  let closed = null;
  const answers = [];
  const waiting = [];
  const sent = [];
  const give = (msg) => {
    if (waiting.length) waiting.shift()(msg);
    else answers.push(msg);
  };
  return {
    sent,
    get tip() { return tip; },
    get closed() { return closed; },
    send(msg) {
      if (closed !== null) return;
      if (msg.t === M.getJob) {
        give({
          t: M.job, id: 1, prev: tip.id, height: tip.height + 1, bits: tip.bits, timeMs: 1n, template: blankTemplate(),
        });
        return;
      }
      if (msg.t === M.share) {
        sent.push(msg);
        give({ t: M.result, job: msg.job, kind: 1 });
      }
    },
    next() {
      if (answers.length) return Promise.resolve(answers.shift());
      if (closed !== null) return Promise.resolve(null);
      return new Promise((r) => waiting.push(r));
    },
    firstTip() { return Promise.resolve(tip); },
    watchTip(fn) { onTip = fn; },
    repeat() { if (typeof onTip === 'function') onTip(tip); },
    close() {
      closed = 'closed';
      for (const w of waiting.splice(0)) w(null);
    },
  };
}

test('A1 a refused dial for the next job is tried again while the search goes on', async () => {
  const first = seatOf();
  const next = seatOf();
  const events = [];
  let dials = 0;
  const miner = poolMiner({
    dial: async () => {
      dials += 1;
      if (dials === 1) return first;
      if (dials === 2) throw new Error('pool_syncing');
      return next;
    },
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, mark) => waitForMark(mark, () => ({ nonce: null, digest: null, hashes: 1 })),
    retryMs: 20,
    minuteMs: 200,
    minuteSlackMs: 0,
    jobLifeMs: 60_000,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('the third dial', () => dials >= 3 && first.closed, 3_000);
    assert.equal(first.closed, true);
  } finally {
    await miner.stop();
  }
});

test('A2 a pool that hangs up ends the search', async () => {
  const seat = seatOf();
  const events = [];
  let mark = null;
  const miner = poolMiner({
    dial: async () => seat,
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, stop) => {
      mark = stop;
      return waitForMark(stop, () => ({ nonce: null, digest: null, hashes: 1 }));
    },
    retryMs: 20,
    minuteMs: 60_000,
    minuteSlackMs: 0,
    jobLifeMs: 120_000,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('the search', () => mark !== null);
    seat.close();
    await until('lost', () => events.some((e) => e.type === 'lost'), 1_000);
    assert.equal(mark[0], 1);
  } finally {
    await miner.stop();
  }
});

test('A2 a node that goes away ends the search', async () => {
  const link = scriptedLink();
  const events = [];
  let mark = null;
  const miner = quillMiner({
    dial: async () => link,
    worker: 'rig1',
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, stop) => {
      mark = stop;
      return waitForMark(stop, () => ({ nonce: null, digest: null, hashes: 1 }));
    },
    retryMs: 20,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('the search', () => mark !== null);
    link.close();
    await until('the mark', () => mark[0] === 1, 1_000);
    assert.equal(events.some((e) => e.type === 'lost'), true);
  } finally {
    miner.stop();
  }
});

test('A3 a pool that raises its fee ends the running search', async () => {
  const seat = seatOf();
  const events = [];
  const marks = [];
  let dials = 0;
  const miner = poolMiner({
    dial: async () => {
      dials += 1;
      if (dials === 1) return seat;
      const err = new Error('pool_fee');
      err.stop = true;
      err.feeBps = 200;
      throw err;
    },
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, mark) => {
      marks.push(mark);
      return waitForMark(mark, () => ({ nonce: null, digest: null, hashes: 1 }));
    },
    retryMs: 20,
    minuteMs: 200,
    minuteSlackMs: 0,
    jobLifeMs: 60_000,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('stopped', () => events.some((e) => e.type === 'stopped'), 3_000);
    await until('the mark', () => marks.length > 1 && marks[marks.length - 1][0] === 1, 1_000);
  } finally {
    await miner.stop();
  }
});

test('A4 a stale answer ends the search on that job', async () => {
  const bits = 0x00140000;
  const digest = shareDigest(bits);
  const seat = seatOf(bits);
  let calls = 0;
  const marks = [];
  let dials = 0;
  const events = [];
  seat.answerWith(new Promise((resolve) => {
    setTimeout(() => resolve({ ok: false, reason: 'share_stale' }), 50);
  }));
  const miner = poolMiner({
    dial: async () => {
      dials += 1;
      return seat;
    },
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, mark) => {
      calls += 1;
      marks.push(mark);
      if (calls === 1) {
        const nonce = header.readBigUInt64LE(112);
        return Promise.resolve({ nonce, digest, hashes: 1 });
      }
      return waitForMark(mark, () => ({ nonce: null, digest: null, hashes: 1 }));
    },
    retryMs: 20,
    minuteMs: 60_000,
    minuteSlackMs: 0,
    jobLifeMs: 120_000,
    onEvent: (e) => events.push(e),
  });
  try {
    miner.start();
    await until('stale', () => events.some((e) => e.type === 'stale'), 3_000);
    await until('the running search ends', () => marks.length > 1 && marks[marks.length - 1][0] === 1, 1_000);
    assert.ok(dials >= 2);
  } finally {
    await miner.stop();
  }
});

test('A5 the speed is true while one search runs', async () => {
  const screen = openScreen({ columns: 100, rows: 40 });
  const miner = poolMiner({
    dial: async () => seatOf(),
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, mark) => new Promise((resolve) => {
      const started = Date.now();
      const timer = setInterval(() => {
        const n = Math.min(12_000, Date.now() - started);
        if (mark.length >= 16) new DataView(mark.buffer, mark.byteOffset, mark.byteLength).setBigUint64(8, BigInt(n), true);
        if (mark[0] === 0) return;
        clearInterval(timer);
        resolve({ nonce: null, digest: null, hashes: 12_000 });
      }, 50);
    }),
    retryMs: 20,
    minuteMs: 60_000,
    minuteSlackMs: 0,
    jobLifeMs: 120_000,
    // Mid-minute, held still, so the search is not ended by the wall clock during these 12 s.
    wall: () => 1_700_000_005_000,
  });
  const sample = setInterval(() => screen.sample(miner.stats.hashes), 250);
  try {
    miner.start();
    await new Promise((r) => setTimeout(r, 12_000));
    const text = stripSgr(screen.text());
    const found = text.match(/([0-9.]+)( k)?Rho\/s now/);
    assert.ok(found, text);
    const rate = Number(found[1]) * (found[2] ? 1000 : 1);
    assert.ok(Math.abs(rate - 1000) / 1000 <= 0.2, `now ${rate}`);
  } finally {
    clearInterval(sample);
    await miner.stop();
  }
});

test('A6 the seat file drives the range search', () => {
  const src = readFileSync(new URL('./quill_pool_seat.test.js', import.meta.url), 'utf8');
  assert.match(src, /hashSearch:/);
});

test('B1 light mode takes no more threads than free memory holds', () => {
  const free = 250 * 1024 * 1024;
  const choice = chooseHashMode(free, { threads: 16 });
  const count = miningCount({ asked: null, cpus: 16, workerBytes: LIGHT_BYTES, totalMem: 8 * GiB, freeBytes: free });
  const fast = chooseHashMode(264 * 1024 * 1024);
  const kept = miningCount({ asked: 16, cpus: 16, workerBytes: LIGHT_BYTES, totalMem: 8 * GiB, freeBytes: free });
  const fits = count === 1 || count * LIGHT_BYTES <= free;
  assert.equal(choice.mode, 'jit');
  assert.equal(choice.line.includes('\n'), false);
  assert.match(choice.line, /uses 1 thread/);
  assert.ok(fits, `count ${count}`);
  assert.equal(count, 1);
  assert.notEqual(fast.mode, 'jit-full');
  assert.equal(kept, 16);
});

test('B2 fast mode keeps every thread the memory can hold', () => {
  const total = 4 * GiB;
  const count = miningCount({ asked: null, cpus: 32, workerBytes: LIGHT_BYTES, totalMem: total, freeBytes: total });
  const notes = threadNotes({ threads: 32, cpus: 32, workerBytes: LIGHT_BYTES, totalMem: total, mode: 'jit-full' });
  const wide = miningCount({ asked: null, cpus: 64, workerBytes: LIGHT_BYTES, totalMem: 8 * GiB, freeBytes: 8 * GiB });
  const readme = readFileSync(new URL('../pack/quill/README.txt', import.meta.url), 'utf8');
  const help = readFileSync(new URL('../quill/config.js', import.meta.url), 'utf8');
  assert.equal(count, 32, `count ${count}`);
  assert.deepEqual(notes, []);
  assert.equal(wide, 64);
  assert.equal(readme.includes('Each thread holds about 130 MiB'), false);
  assert.match(readme, /260 MiB/);
  assert.match(readme, /2 MiB/);
  assert.equal(help.includes('Each holds about 130 MiB'), false);
});

test('C1 a tag-shaped name or reason is hidden and does not throw', async () => {
  const login = parseMinerLogin({ worker: 'xxSHC1xx' });
  assert.equal(login.ok, true);
  const screen = openScreen({ columns: 100, rows: 40 });
  const faults = [];
  try {
    screen.facts({ worker: 'xxSHC1xx' });
    if (screen.text().toLowerCase().includes('shc1')) faults.push('facts drew the name');
  } catch (e) {
    faults.push(`facts ${e.message}`);
  }
  const seat = seatOf(0x00140000);
  seat.answerWith({ ok: false, reason: 'shc1' });
  const events = [];
  const digest = shareDigest(0x00140000);
  const miner = poolMiner({
    dial: async () => seat,
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header) => {
      const nonce = header.readBigUInt64LE(112);
      return Promise.resolve({ nonce, digest, hashes: 1 });
    },
    minuteMs: 60_000,
    minuteSlackMs: 0,
    jobLifeMs: 120_000,
    onEvent: (e) => {
      events.push(e);
      try {
        screen.event(e);
      } catch (err) {
        faults.push(`event ${err.message}`);
      }
    },
  });
  try {
    miner.start();
    await until('a refusal', () => events.some((e) => e.type === 'refused'), 3_000);
    if (stripSgr(screen.text()).toLowerCase().includes('shc1')) faults.push('event drew the reason');
    assert.deepEqual(faults, []);
  } finally {
    await miner.stop();
  }
});

test('C3 the screen does not show the node address', () => {
  const screen = openScreen({ columns: 100, rows: 40 });
  screen.facts({ node: { name: '203.0.113.9:31405' } });
  assert.equal(screen.text().includes('203.0.113.9'), false);
});

test('C5 text from a node holds no control byte', () => {
  const screen = openScreen({ columns: 80, rows: 40 });
  assert.doesNotThrow(() => screen.event({ type: 'refused', reason: 'x\x1b]52;c;QQ==\x07\ny' }));
  const drawn = stripSgr(screen.text());
  assert.equal(drawn.includes('\x1b'), false);
  assert.equal(drawn.includes('\x07'), false);
});

test('C5 a long reason stays on a few lines', () => {
  const wide = openScreen({ columns: 80, rows: 4000 });
  wide.event({ type: 'refused', reason: `z${'a'.repeat(100_000)}` });
  const lines = wide.text().split('\n');
  assert.ok(lines.length < 40, `lines ${lines.length}`);
});

test('D1 a repeated tip does not hash the same nonces again', { timeout: 10_000 }, async () => {
  const link = scriptedLink();
  const headers = [];
  const miner = quillMiner({
    dial: async () => link,
    worker: 'rig1',
    claimKey: claimKeyTag(randomBytes(48)),
    keep: () => true,
    hashSearch: (header, workHex, count, mark) => {
      headers.push(Buffer.from(header));
      // Past two searches the answer is already known. Resolving here keeps a repeat from spinning.
      if (headers.length > 2) return Promise.resolve({ nonce: null, digest: null, hashes: 100 });
      return waitForMark(mark, () => ({ nonce: null, digest: null, hashes: 100 }));
    },
    retryMs: 20,
  });
  try {
    miner.start();
    await until('the first search', () => headers.length >= 1);
    link.repeat();
    await until('the second search', () => headers.length >= 2, 3_000);
    const first = headers[0].readBigUInt64LE(112);
    const second = headers[1].readBigUInt64LE(112);
    assert.equal(second, first + 100n);
  } finally {
    miner.stop();
  }
});

function nodeMiner(link, keep, hashSearch, events = []) {
  return quillMiner({
    dial: async () => link,
    worker: 'rig1',
    claimKey: claimKeyTag(randomBytes(48)),
    keep,
    hashSearch,
    retryMs: 20,
    onEvent: (e) => events.push(`${e.type}${e.reason ? ':' + e.reason : ''}`),
  });
}

function winningSearch(header) {
  const nonce = header.readBigUInt64LE(112);
  const digest = Buffer.concat([Buffer.alloc(31), Buffer.from([1])]);
  return { nonce: nonce.toString(), digest, hashes: 1 };
}

// The first call is the share. Later calls wait on the mark, as a search that found nothing does.
function oneShareSearch() {
  let calls = 0;
  return (header, workHex, count, mark) => {
    calls += 1;
    if (calls > 1) return waitForMark(mark, () => ({ nonce: null, digest: null, hashes: 1 }));
    return winningSearch(header);
  };
}

test('D4 the secret is on disk before the nonce is sent', async () => {
  const link = scriptedLink();
  const events = [];
  let atKeep = null;
  const miner = nodeMiner(link, () => {
    atKeep = link.sent.length;
    return true;
  }, oneShareSearch(), events);
  try {
    miner.start();
    await until('the send', () => link.sent.length === 1);
    assert.equal(atKeep, 0);
  } finally {
    miner.stop();
  }
});

test('D4 a swapped keep and send is caught', async () => {
  const srcUrl = new URL('../quill/miner.js', import.meta.url);
  const swapUrl = new URL('../quill/miner.lanes-swap.js', import.meta.url);
  const from = `        const id = headerId(hit);
        try {
          keep({ s, commitment, tier, id, height: job.height });
        } catch (e) {
          throw fail(String(e?.message ?? e));
        }
        l.send({ t: M.share, job: job.id, nonce });`;
  const to = `        const id = headerId(hit);
        l.send({ t: M.share, job: job.id, nonce });
        try {
          keep({ s, commitment, tier, id, height: job.height });
        } catch (e) {
          throw fail(String(e?.message ?? e));
        }`;
  const src = readFileSync(srcUrl, 'utf8');
  const parts = src.split(from);
  assert.equal(parts.length, 2);
  writeFileSync(swapUrl, parts.join(to));
  try {
    const swapped = await import(`../quill/miner.lanes-swap.js?t=${Date.now()}`);
    const link = scriptedLink();
    let atKeep = null;
    const miner = swapped.quillMiner({
      dial: async () => link,
      worker: 'rig1',
      claimKey: claimKeyTag(randomBytes(48)),
      keep: () => {
        atKeep = link.sent.length;
        return true;
      },
      hashSearch: oneShareSearch(),
      retryMs: 20,
    });
    try {
      miner.start();
      await until('the send', () => link.sent.length === 1);
      // The copy sends first, so the secret is recorded after that send.
      assert.equal(atKeep, 1);
    } finally {
      miner.stop();
    }
  } finally {
    unlinkSync(swapUrl);
  }
});
