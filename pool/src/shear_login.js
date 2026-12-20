// Shear pool login and the stratum connection. Login is the worker-name rule in crypto/qr.
// The first line is that object and nothing else. After that, the bytes are one share: a
// 128-byte header and a 99-byte coinbase. The pool admits that share. A text line after
// login hangs the connection up and drops it from the live set.
import net from 'node:net';
import { QHEADER_LEN } from '../../crypto/qr/block.js';
import { parseMinerLogin } from '../../crypto/qr/miner_login.js';
import { COINBASE_LEN, decodeCoinbase, tierWork } from '../../crypto/qr/share_dag.js';
import { fairCheckMs, fairServeBytes } from './shear_fair.js';
import { makeJob } from './shear_job.js';

const SHARE_WIRE = QHEADER_LEN + COINBASE_LEN;

export function acceptLogin(msg) {
  return parseMinerLogin(msg);
}

function hangUp(sockets, socket) {
  if (socket.hung) return;
  socket.hung = true;
  sockets.delete(socket);
  socket.end(() => socket.destroy());
}

function writeLine(socket, obj) {
  socket.write(`${JSON.stringify(obj)}\n`);
}

// ready(): whether the pool may give work now (shear_boot.js: it has its Sentinel node and is
// not behind it). A worker that logs in while it may not is told `pool_syncing` and hung up on;
// it can dial again at once.
// stats: the pool's counts by worker name (shear_stats.js), or none. A worker is counted from
// the job it is given, under the name it logged in with and nothing else of its connection.
// box: the pool's pickup boxes (shear_box.js), or none. With them, the answer to a share the
// pool took carries a one-time token: the right to leave one sealed receipt for that share
// under the worker's name, which only the miner that sent the share is given.
// fee: the pool's fee, or none: { open(), drop(poolCommitment) } (shear_share.js). Every job
// names the fee and a pool commitment opened for that job alone (`feeBps`, `poolCommitment`;
// 0 and zeros where the pool takes none), and a share is taken only at that fee and under
// that commitment: the fee is the share's own choice, so the miner is told it before it mines.
const NO_POOL = Buffer.alloc(48);

export function startStratum({ node, book = null, host = '127.0.0.1', port = 0, admit = null, ready = () => true, stats = null, box = null, fee = null } = {}) {
  if (!node) throw new Error('pool_node');
  const sockets = new Set();
  const server = net.createServer((socket) => {
    sockets.add(socket);
    let buf = Buffer.alloc(0);
    let phase = 'login';
    let template = null;
    let block = null;
    let seat = null;
    let worker = null;
    // The fee of this connection's job: { feeBps, poolCommitment }.
    let due = null;
    // What the pool said of a share, for its counts: the work is the share's own tier's.
    const counted = (result, coinbase = null) => {
      if (seat === null) return;
      let work = 0n;
      try {
        if (result && result.ok && coinbase) work = tierWork(coinbase.tier);
      } catch {
        work = 0n;
      }
      seat.share(result, work);
    };
    socket.on('data', (chunk) => {
      if (socket.hung) return;
      buf = Buffer.concat([buf, chunk]);
      const cap = fairServeBytes(sockets.size);
      socket.allowMs = fairCheckMs(sockets.size);
      if (buf.length > cap) {
        hangUp(sockets, socket);
        return;
      }
      if (phase === 'login') {
        const nl = buf.indexOf(0x0a);
        if (nl < 0) return;
        const line = buf.subarray(0, nl).toString('utf8');
        buf = buf.subarray(nl + 1);
        let msg;
        try {
          msg = JSON.parse(line);
        } catch {
          hangUp(sockets, socket);
          return;
        }
        const login = acceptLogin(msg);
        if (!login.ok) {
          hangUp(sockets, socket);
          return;
        }
        phase = 'open';
        if (!ready()) {
          writeLine(socket, { ok: false, reason: 'pool_syncing' });
          hangUp(sockets, socket);
          return;
        }
        const made = makeJob(node);
        if (!made.ok) {
          writeLine(socket, { ok: false, reason: made.reason });
          hangUp(sockets, socket);
          return;
        }
        let openedFee = null;
        try {
          openedFee = fee === null ? { ok: true, feeBps: 0, poolCommitment: NO_POOL } : fee.open();
        } catch {
          openedFee = null;
        }
        if (!openedFee || !openedFee.ok) {
          writeLine(socket, { ok: false, reason: 'fee_unopened' });
          hangUp(sockets, socket);
          return;
        }
        due = { feeBps: openedFee.feeBps, poolCommitment: openedFee.poolCommitment };
        template = made.template;
        block = made.block;
        if (stats !== null) seat = stats.login(login.worker);
        worker = login.worker;
        writeLine(socket, { ok: true, book, job: { ...made.job, feeBps: due.feeBps, poolCommitment: due.poolCommitment.toString('hex') }, figures: made.figures });
      }
      if (phase !== 'open' || socket.hung) return;
      if (!admit) {
        if (buf.length === 0 || buf.indexOf(0x0a) < 0) return;
        hangUp(sockets, socket);
        return;
      }
      while (!socket.hung && buf.length > 0) {
        if (buf[0] === 0x7b) {
          hangUp(sockets, socket);
          return;
        }
        if (buf.length < SHARE_WIRE) return;
        const raw = buf.subarray(0, SHARE_WIRE);
        buf = buf.subarray(SHARE_WIRE);
        let coinbase;
        try {
          coinbase = decodeCoinbase(raw.subarray(QHEADER_LEN));
        } catch {
          counted({ ok: false, reason: 'malformed' });
          writeLine(socket, { ok: false, reason: 'malformed' });
          continue;
        }
        let result;
        try {
          result = admit({
            header: Buffer.from(raw.subarray(0, QHEADER_LEN)),
            coinbase,
            template,
            block,
            fee: due,
          });
        } catch {
          result = { ok: false, reason: 'malformed' };
        }
        counted(result, coinbase);
        if (result && result.ok) writeLine(socket, box !== null && worker !== null ? { ok: true, receipt: box.token(worker) } : { ok: true });
        else writeLine(socket, { ok: false, reason: (result && result.reason) || 'refused' });
      }
    });
    socket.on('close', () => {
      sockets.delete(socket);
      if (seat !== null) seat.close();
      // The job goes with its miner, and its fee with the job.
      if (fee !== null && due !== null) fee.drop(due.poolCommitment);
    });
    socket.on('error', () => hangUp(sockets, socket));
  });
  return new Promise((resolve) => {
    server.listen(port, host, () => {
      resolve({
        port: server.address().port,
        book,
        close() {
          for (const s of sockets) s.destroy();
          return new Promise((done) => server.close(() => done()));
        },
      });
    });
  });
}
