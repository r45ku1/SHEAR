// The miner search hands one header, a work target and a nonce range to the hash library.
// The threads look at one shared mark between hashes. A stop or a new tip sets that mark,
// so the search ends without walking the range. The first nonce that meets the target is
// kept, and then sent. A nonce found after the tip has moved is not sent.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { TEMPLATE_KEYS } from '../../crypto/qr/block.js';
import { claimKeyTag } from '../../crypto/qr/dins.js';
import { MINER_MSG as M } from '../../sentinel/src/miner_service.js';
import { quillMiner } from '../quill/miner.js';

const until = async (what, fn, ms = 5_000) => {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
};

function blankTemplate() {
  const template = {};
  for (const key of TEMPLATE_KEYS) template[key] = key.endsWith('Root') ? Buffer.alloc(48) : 0n;
  return template;
}

// A node's miner link, scripted: the same messages, with no handshake. tip() reads the tip
// the node would have sent. move() is a new tip.
function scriptedLink() {
  let tip = { height: 3, id: Buffer.alloc(48, 1), floorTier: 0, topTier: 1, bits: 1 };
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
    get tip() {
      return tip;
    },
    get closed() {
      return closed;
    },
    send(msg) {
      if (closed !== null) return;
      if (msg.t === M.getJob) {
        give({
          t: M.job, id: 1, prev: tip.id, height: tip.height + 1, bits: 1, timeMs: 1n, template: blankTemplate(),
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
    firstTip() {
      return Promise.resolve(tip);
    },
    watchTip(fn) {
      onTip = fn;
    },
    move() {
      tip = { height: tip.height + 1, id: Buffer.alloc(48, 2), floorTier: 0, topTier: 1, bits: 1 };
      if (typeof onTip === 'function') onTip(tip);
    },
    close() {
      closed = 'closed';
      for (const w of waiting.splice(0)) w(null);
    },
  };
}

function minerWith(link, hashSearch, events, kept) {
  let path = null;
  const miner = quillMiner({
    dial: async () => link,
    worker: 'rig1',
    claimKey: claimKeyTag(randomBytes(48)),
    keep: (record) => {
      kept.push(record);
      return true;
    },
    hashBatch: async () => {
      path = 'batch';
      throw new Error('batch');
    },
    hashSearch: async (header, workHex, count, mark) => {
      path = 'search';
      return hashSearch(header, workHex, count, mark);
    },
    batch: 16,
    retryMs: 20,
    onEvent: (e) => events.push(e),
  });
  return { miner, path: () => path };
}

test('a stop ends a nonce search by the shared mark', async () => {
  const link = scriptedLink();
  const events = [];
  const kept = [];
  let mark = null;
  let release = null;
  let seen = null;
  const { miner, path } = minerWith(link, (header, workHex, count, stop) => new Promise((resolve) => {
    seen = { header, workHex, count };
    mark = stop;
    release = () => resolve({ nonce: null, digest: null, hashes: 4 });
    const timer = setInterval(() => {
      if (stop[0] === 0) return;
      clearInterval(timer);
      release();
      release = null;
    }, 5);
  }), events, kept);
  try {
    miner.start();
    await until('the search', () => path() !== null);
    assert.equal(path(), 'search');
    assert.equal(Buffer.isBuffer(seen.header), true);
    assert.equal(seen.header.length, 128);
    assert.match(seen.workHex, /^[0-9a-f]+$/);
    assert.ok(seen.count > 256);
    const began = Date.now();
    miner.stop();
    await until('the mark', () => mark[0] === 1 && release === null);
    assert.ok(Date.now() - began < 1000);
    assert.equal(link.sent.length, 0);
    assert.equal(kept.length, 0);
  } finally {
    miner.stop();
  }
});

test('a new tip ends a nonce search by the shared mark and a later nonce is not sent', async () => {
  const link = scriptedLink();
  const events = [];
  const kept = [];
  let mark = null;
  let done = false;
  let seen = null;
  let calls = 0;
  const { miner, path } = minerWith(link, (header, workHex, count, stop) => new Promise((resolve) => {
    calls += 1;
    if (calls === 1) {
      seen = { workHex, count };
      mark = stop;
    }
    const timer = setInterval(() => {
      if (stop[0] === 0) return;
      clearInterval(timer);
      done = calls === 1;
      if (calls > 1) {
        resolve({ nonce: null, digest: null, hashes: 0 });
        return;
      }
      const nonce = header.readBigUInt64LE(112);
      resolve({ nonce: nonce.toString(), digest: Buffer.concat([Buffer.alloc(31), Buffer.from([1])]), hashes: 2 });
    }, 5);
  }), events, kept);
  try {
    miner.start();
    await until('the search', () => path() !== null);
    assert.equal(path(), 'search');
    assert.ok(seen.count > 256);
    assert.match(seen.workHex, /^[0-9a-f]+$/);
    await until('the mark', () => mark !== null);
    link.move();
    await until('the search to end', () => done);
    assert.equal(mark[0], 1);
    await until('the drop', () => events.some((e) => e.type === 'dropped'));
    assert.equal(link.sent.length, 0);
    assert.equal(kept.length, 0);
  } finally {
    miner.stop();
  }
});

test('one nonce is kept and then sent', async () => {
  const link = scriptedLink();
  const events = [];
  const kept = [];
  let returned = null;
  let calls = 0;
  const { miner, path } = minerWith(link, (header, workHex, count, stop) => {
    calls += 1;
    if (calls > 1) {
      return new Promise((resolve) => {
        const timer = setInterval(() => {
          if (stop[0] === 0) return;
          clearInterval(timer);
          resolve({ nonce: null, digest: null, hashes: 0 });
        }, 5);
      });
    }
    const nonce = header.readBigUInt64LE(112);
    returned = nonce;
    const digest = Buffer.concat([Buffer.alloc(31), Buffer.from([1])]);
    return { nonce: nonce.toString(), digest, hashes: 1 };
  }, events, kept);
  try {
    miner.start();
    await until('the search', () => path() !== null);
    assert.equal(path(), 'search');
    await until('the share', () => link.sent.length === 1);
    assert.equal(kept.length, 1);
    assert.equal(link.sent[0].nonce, returned);
    assert.equal(events.some((e) => e.type === 'share'), true);
  } finally {
    miner.stop();
  }
});
