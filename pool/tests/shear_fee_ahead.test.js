// The look ahead of the miner port (shear_login.js, the Owner's card K8-1) on a pool with a fee:
// a share that does not name its own job's fee is not hashed ahead, whichever share is being
// checked, and shares that do are hashed together as they come. A commitment that has paid its
// share is spent: no other share that names it is hashed. The hashes are counted through the
// node's own hash, by header.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { devNode, devShareHash } from '../../crypto/qr/dev_kit.js';
import { claimKeySecret, claimKeyTag } from '../../crypto/qr/dins.js';
import { CLEAR_WITNESS, HASH_AHEAD } from '../../crypto/qr/ledger.js';
import { encodeCoinbase, shareFloorTier } from '../../crypto/qr/share_dag.js';
import { walletKeys } from '../../crypto/qr/tx_build.js';
import { mineShearShare } from '../../sheark-miner/shear_mine.mjs';
import { startStratum } from '../src/shear_login.js';
import { openShearShares } from '../src/shear_share.js';
import { shareBytes, shareOnly } from './support/stratum_rig.js';

const SIG = Buffer.from([0x0d, 0x0a, 0x0d, 0x0a, 0x00, 0x0d, 0x0a, 0x51, 0x55, 0x49, 0x54, 0x0a]);
function v2(ip) {
  const body = Buffer.concat([Buffer.from(ip.split('.').map(Number)), Buffer.from([127, 0, 0, 1]), Buffer.from([0x9c, 0x40, 0x04, 0x57])]);
  return Buffer.concat([SIG, Buffer.from([0x21, 0x11, 0x00, body.length]), body]);
}
async function until(check, what, ms = 10_000) {
  const end = Date.now() + ms;
  while (!check()) {
    if (Date.now() > end) throw new Error(`not ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
}
const tagOf = () => claimKeyTag(claimKeySecret(walletKeys().sk, 0));
const hex = (b) => b.toString('hex');

// The developer hash with a several-core way that keeps what it made, as the real one does.
// made: header (hex) -> how many times it was hashed; ahead: the headers of each call.
function countedHash() {
  const kept = new Map();
  const made = new Map();
  const ahead = [];
  const make = (header) => {
    const key = hex(header);
    if (!kept.has(key)) {
      made.set(key, (made.get(key) ?? 0) + 1);
      kept.set(key, devShareHash(header));
    }
    return Buffer.from(kept.get(key));
  };
  const hash = (header) => make(header);
  Object.defineProperty(hash, CLEAR_WITNESS, { value: true });
  Object.defineProperty(hash, HASH_AHEAD, {
    value: (headers) => {
      ahead.push(headers.map(hex).sort());
      headers.forEach(make);
      return headers.length;
    },
  });
  return {
    hash,
    made: (header) => made.get(hex(header)) ?? 0,
    total: () => [...made.values()].reduce((a, b) => a + b, 0),
    ahead,
    reset() {
      made.clear();
      ahead.length = 0;
    },
  };
}

// A pool of 100 basis points on the developer book, its port behind the front's PROXY header.
async function feePool() {
  const dir = mkdtempSync(join(tmpdir(), 'shear-fee-ahead-'));
  const count = countedHash();
  const { node } = devNode({ shareHash: count.hash });
  const desk = openShearShares({ node, dir });
  const tag = tagOf();
  const fee = { open: () => desk.openFee({ tag, feeBps: 100 }), drop: (c) => desk.dropFee(c) };
  const stratum = await startStratum({ node, proxy: 'v2', admit: (s) => desk.admit(s), fee, aheadWidth: 4 });
  const socks = [];
  const minerTag = tagOf();
  return {
    count,
    // A connection from `ip` with its job; text: every byte the pool sent it after its login.
    async seat(ip, worker) {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
      socks.push(sock);
      const s = { sock, text: '', job: null };
      let head = '';
      sock.on('data', (chunk) => {
        if (s.job !== null) {
          s.text += chunk.toString('latin1');
          return;
        }
        head += chunk.toString('latin1');
        const nl = head.indexOf('\n');
        if (nl < 0) return;
        const login = JSON.parse(head.slice(0, nl));
        assert.equal(login.ok, true, login.reason);
        s.job = login.job;
      });
      sock.on('error', () => {});
      await new Promise((r) => sock.once('connect', r));
      sock.write(Buffer.concat([v2(ip), Buffer.from(`${JSON.stringify({ worker })}\n`)]));
      await until(() => s.job !== null, `${worker} logged in`);
      // A share on this connection's job, at the fee and commitment the job names. (Not one
      // that is a block too, which would move the tip.)
      s.mine = () => {
        const { hash: _h, ...rest } = s.job;
        return shareOnly(() => mineShearShare({ job: { ...rest, hash: 'dev' }, tag: minerTag, tier: shareFloorTier(rest.bits), feeBps: rest.feeBps, poolCommitment: Buffer.from(rest.poolCommitment, 'hex'), dir, send: () => {} }), rest.bits);
      };
      return s;
    },
    async close() {
      for (const s of socks) s.destroy();
      await stratum.close();
      desk.close();
      node.close();
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

test('a share that names another job\'s fee is refused at no hash next to waiting shares, taken before by this pool or never sent to it', async () => {
  const pool = await feePool();
  try {
    const miner = await pool.seat('192.0.2.10', 'miner');
    const taken = miner.mine();
    miner.sock.write(shareBytes(taken));
    await until(() => miner.text.endsWith('\n'), 'the first share answered');
    assert.equal(miner.text, '{"ok":true}\n');
    const rows = [];
    let n = 20;
    for (const ip of ['192.0.2.10', '198.51.100.10']) {
      for (const order of ['first', 'between', 'last']) {
        for (const kind of ['taken', 'never sent']) {
          const other = await pool.seat('192.0.2.11', 'other');
          const copy = kind === 'taken' ? taken : other.mine();
          const from = await pool.seat(ip, 'from');
          const a = await pool.seat(`192.0.2.${n++}`, 'a');
          const b = await pool.seat(`192.0.2.${n++}`, 'b');
          assert.deepEqual([other.job.template, from.job.template, a.job.template, b.job.template], Array(4).fill(miner.job.template), 'one template');
          const own = [a.mine(), b.mine()];
          pool.count.reset();
          // (Written in one turn, so that all three wait before the first is checked.)
          const sends = [() => a.sock.write(shareBytes(own[0])), () => b.sock.write(shareBytes(own[1]))];
          sends.splice(['first', 'between', 'last'].indexOf(order), 0, () => from.sock.write(shareBytes(copy)));
          for (const send of sends) send();
          await until(() => [from, a, b].every((s) => s.text.endsWith('\n')), 'all three answered');
          rows.push({
            ip, order, kind,
            answer: from.text,
            copy: pool.count.made(copy.header),
            own: own.map((s) => pool.count.made(s.header)),
            total: pool.count.total(),
            together: pool.count.ahead.map((l) => l.join()),
            want: [own.map((s) => hex(s.header)).sort().join()],
            others: [a.text, b.text],
          });
        }
      }
    }
    const refused = '{"ok":false,"reason":"pool_commitment"}\n';
    assert.deepEqual(rows.map((r) => [r.ip, r.order, r.kind, r.copy, r.total]), rows.map((r) => [r.ip, r.order, r.kind, 0, 2]), 'hashes: [address, order, share, of the copy, in all]');
    for (const r of rows) {
      assert.equal(r.answer, refused);
      assert.deepEqual(r.own, [1, 1]);
      assert.deepEqual(r.others, ['{"ok":true}\n', '{"ok":true}\n']);
      // The two that name their own fee were made together, in one call, and nothing with them.
      assert.deepEqual(r.together, r.want);
    }
  } finally {
    await pool.close();
  }
});

test('shares that each name their own job\'s fee are hashed ahead together, each once', async () => {
  const pool = await feePool();
  try {
    const seats = [];
    for (let i = 0; i < 4; i++) seats.push(await pool.seat(`203.0.113.${10 + i}`, `r${i}`));
    assert.equal(new Set(seats.map((s) => s.job.poolCommitment)).size, 4, 'a commitment for each job');
    const shares = seats.map((s) => s.mine());
    pool.count.reset();
    seats.forEach((s, i) => s.sock.write(shareBytes(shares[i])));
    await until(() => seats.every((s) => s.text.endsWith('\n')), 'every share answered');
    assert.deepEqual(seats.map((s) => s.text), Array(4).fill('{"ok":true}\n'));
    assert.deepEqual(pool.count.ahead, [shares.map((s) => hex(s.header)).sort()]);
    assert.deepEqual(shares.map((s) => pool.count.made(s.header)), [1, 1, 1, 1]);
  } finally {
    await pool.close();
  }
});

test('once a connection\'s fee has paid its share, no other share it sends on that job is hashed, by itself or with others', async () => {
  const pool = await feePool();
  try {
    const refused = '{"ok":false,"reason":"pool_commitment"}\n';
    const rows = [];
    let n = 40;
    for (const order of ['alone', 'first', 'between', 'last']) {
      const spent = await pool.seat('192.0.2.10', 'spent');
      spent.sock.write(shareBytes(spent.mine()));
      await until(() => spent.text.endsWith('\n'), 'its share answered');
      assert.equal(spent.text, '{"ok":true}\n');
      spent.text = '';
      const others = order === 'alone' ? [] : [await pool.seat(`192.0.2.${n++}`, 'a'), await pool.seat(`192.0.2.${n++}`, 'b')];
      const own = others.map((s) => s.mine());
      // (Three more shares on its job, worked for as any share is.)
      const more = [spent.mine(), spent.mine(), spent.mine()];
      pool.count.reset();
      const sends = others.map((s, i) => () => s.sock.write(shareBytes(own[i])));
      sends.splice(order === 'last' ? 2 : order === 'between' ? 1 : 0, 0, () => spent.sock.write(Buffer.concat(more.map(shareBytes))));
      for (const send of sends) send();
      await until(() => spent.text.split('\n').length === 4 && others.every((s) => s.text.endsWith('\n')), 'every share answered');
      assert.equal(spent.text, refused.repeat(3), order);
      assert.deepEqual(others.map((s) => s.text), others.map(() => '{"ok":true}\n'), order);
      rows.push([order, more.map((s) => pool.count.made(s.header)), own.map((s) => pool.count.made(s.header)), pool.count.total()]);
    }
    assert.deepEqual(rows, rows.map(([order]) => [order, [0, 0, 0], order === 'alone' ? [] : [1, 1], order === 'alone' ? 0 : 2]), '[order, hashes of its later shares, of the others\' shares, in all]');
    // Its next job, on its next login, is hashed ahead as any.
    const next = [await pool.seat('192.0.2.10', 'spent'), await pool.seat('192.0.2.60', 'c')];
    const shares = next.map((s) => s.mine());
    pool.count.reset();
    next.forEach((s, i) => s.sock.write(shareBytes(shares[i])));
    await until(() => next.every((s) => s.text.endsWith('\n')), 'the next job\'s share answered');
    assert.deepEqual(next.map((s) => s.text), ['{"ok":true}\n', '{"ok":true}\n']);
    assert.deepEqual(pool.count.ahead, [shares.map((s) => hex(s.header)).sort()]);
  } finally {
    await pool.close();
  }
});

test('a share refused spends nothing: the one its job is worth is hashed ahead with the others\' after it', async () => {
  const pool = await feePool();
  try {
    const seats = [await pool.seat('203.0.113.20', 'a'), await pool.seat('203.0.113.21', 'b')];
    // Its first share names another connection's job.
    seats[0].sock.write(shareBytes(seats[1].mine()));
    await until(() => seats[0].text.endsWith('\n'), 'its first share answered');
    assert.equal(seats[0].text, '{"ok":false,"reason":"pool_commitment"}\n');
    seats[0].text = '';
    const shares = seats.map((s) => s.mine());
    pool.count.reset();
    seats.forEach((s, i) => s.sock.write(shareBytes(shares[i])));
    await until(() => seats.every((s) => s.text.endsWith('\n')), 'both answered');
    assert.deepEqual(seats.map((s) => s.text), ['{"ok":true}\n', '{"ok":true}\n']);
    assert.deepEqual(pool.count.ahead, [shares.map((s) => hex(s.header)).sort()]);
  } finally {
    await pool.close();
  }
});

test('on a pool with no fee every waiting share goes to the look ahead, whatever fee it names, and those of a connection that had one taken too', async () => {
  const { node } = devNode();
  const lists = [];
  const stratum = await startStratum({ node, proxy: 'v2', admit: () => ({ ok: true }), hashAhead: (l) => lists.push(l.map((s) => s.header[0]).sort()), aheadWidth: 4 });
  const socks = [];
  try {
    const got = [];
    for (let i = 0; i < 3; i++) {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
      socks.push(sock);
      got.push('');
      sock.on('data', (c) => { got[i] += c.toString('latin1'); });
      sock.on('error', () => {});
      await new Promise((r) => sock.once('connect', r));
      sock.write(Buffer.concat([v2(`203.0.113.${30 + i}`), Buffer.from(`{"worker":"n${i}"}\n`)]));
      await until(() => got[i].endsWith('\n'), 'logged in');
    }
    for (const round of [0, 1]) {
      lists.length = 0;
      socks.forEach((sock, i) => sock.write(Buffer.concat([
        Buffer.alloc(128, 10 * round + i + 1),
        encodeCoinbase({ commitment: Buffer.alloc(48, i + 1), tier: 1, feeBps: i === 0 ? 0 : 100, poolCommitment: Buffer.alloc(48, i === 0 ? 0 : 7) }),
      ])));
      await until(() => got.every((t) => t.split('\n').length === 3 + round), 'every share answered');
      assert.deepEqual(got.map((t) => t.split('\n')[1 + round]), Array(3).fill('{"ok":true}'));
      assert.deepEqual(lists, [[1, 2, 3].map((i) => 10 * round + i)], `round ${round}`);
    }
  } finally {
    for (const s of socks) s.destroy();
    await stratum.close();
    node.close();
  }
});

test('a share under its own job\'s commitment that names another fee rate is not hashed ahead', async () => {
  const pool = await feePool();
  try {
    const seats = [];
    for (let i = 0; i < 3; i++) seats.push(await pool.seat(`203.0.113.${60 + i}`, `f${i}`));
    const own = [seats[1].mine(), seats[2].mine()];
    const job = seats[0].job;
    const keepFee = job.feeBps;
    job.feeBps = 50;
    const other = seats[0].mine();
    job.feeBps = keepFee;
    pool.count.reset();
    seats[0].sock.write(shareBytes(other));
    seats[1].sock.write(shareBytes(own[0]));
    seats[2].sock.write(shareBytes(own[1]));
    await until(() => seats.every((s) => s.text.endsWith('\n')), 'all answered');
    assert.equal(seats[0].text, '{"ok":false,"reason":"pool_fee"}\n');
    assert.equal(pool.count.made(other.header), 0);
    assert.deepEqual(own.map((s) => pool.count.made(s.header)), [1, 1]);
  } finally {
    await pool.close();
  }
});
