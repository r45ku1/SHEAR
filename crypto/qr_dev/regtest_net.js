// A regtest network of several node processes on this machine (QR-DESIGN section 35), for
// tests and for a developer's own runs. Each node is its own process (regtest_node_proc.js)
// with its own DiskStore folder under the work folder it is given, listening on a loopback
// port the system picks; nodes reach each other only through the peer link, as on a network.
//
// Every process started here is recorded by its PID (in memory and in `<work>/pids/`), stopped
// by that PID alone, and checked to be gone. Nothing is ever stopped by name.
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync, rmSync, readdirSync, readFileSync, existsSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const PROC = join(dirname(fileURLToPath(import.meta.url)), 'regtest_node_proc.js');
const pause = (ms) => new Promise((done) => { setTimeout(done, ms); });

function alive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
}

export class RegtestNet {
  // work: a folder for this network alone (made here; node folders and the PID folder go in
  // it). genesisTimeMs: the same for every node; by default 20 days ago, so that some 19,000
  // blocks 90 seconds apart fit behind the wall clock.
  constructor({ work, genesisTimeMs = BigInt(Date.now()) - 20n * 86_400_000n, limits = {} } = {}) {
    if (typeof work !== 'string' || work.length === 0) throw new Error('qr_regtest_net');
    this.work = work;
    this.genesisTimeMs = genesisTimeMs;
    this.limits = limits;
    this.nodes = new Map();
    // Every PID this network ever started, to be checked at the end.
    this.started = [];
    mkdirSync(join(work, 'pids'), { recursive: true, mode: 0o700 });
  }

  dir(name) {
    return join(this.work, `node-${name}`);
  }

  // Start (or start again, on the folder it had) the node `name`. Resolves to { port, pid, height }.
  async start(name, { random = null, limits = {} } = {}) {
    if (!/^[a-z0-9]{1,16}$/.test(name) || this.nodes.get(name)?.child) throw new Error('qr_regtest_name');
    const known = this.nodes.get(name) ?? { name, seed: randomBytes(32).toString('hex'), dir: this.dir(name) };
    const child = spawn(process.execPath, [PROC], { stdio: ['ignore', 'ignore', 'pipe', 'ipc'], serialization: 'advanced' });
    const n = { ...known, child, pid: child.pid, next: 1, waiting: new Map(), stderr: '', exit: null };
    n.gone = new Promise((done) => {
      child.once('exit', (code, signal) => {
        n.exit = { code, signal };
        n.child = null;
        for (const w of n.waiting.values()) w.failed(new Error(`node ${name} ended (${signal ?? code})`));
        n.waiting.clear();
        done(n.exit);
      });
    });
    child.stderr.on('data', (b) => { n.stderr = (n.stderr + b).slice(-4000); });
    child.on('message', ({ id, ok, result, error }) => {
      const w = n.waiting.get(id);
      if (!w) return;
      n.waiting.delete(id);
      if (ok) w.done(result);
      else w.failed(new Error(`${name}: ${error}`));
    });
    this.nodes.set(name, n);
    this.started.push(n.pid);
    writeFileSync(join(this.work, 'pids', `${n.pid}.pid`), `${name}\n`);
    const at = await this.call(name, 'start', { dir: n.dir, seed: n.seed, genesisTimeMs: this.genesisTimeMs.toString(), limits: { ...this.limits, ...limits }, random });
    n.port = at.port;
    n.key = `127.0.0.1:${at.port}`;
    return at;
  }

  call(name, cmd, args = {}) {
    const n = this.nodes.get(name);
    if (!n?.child) return Promise.reject(new Error(`node ${name} is not running`));
    return new Promise((done, failed) => {
      const id = n.next++;
      n.waiting.set(id, { done, failed });
      n.child.send({ id, cmd, args });
    });
  }

  status(name) {
    return this.call(name, 'status');
  }

  // a dials b.
  async connect(a, b) {
    const key = await this.call(a, 'connect', { port: this.nodes.get(b).port });
    if (key !== this.nodes.get(b).key) throw new Error(`${a} could not reach ${b}`);
    return key;
  }

  // Cut the link between two nodes, whoever dialled.
  async cut(a, b) {
    const [x, y] = [this.nodes.get(a), this.nodes.get(b)];
    const linked = async () => (await this.status(a)).peers.includes(y.key) || (await this.status(b)).peers.includes(x.key);
    if (!(await linked())) throw new Error(`${a} and ${b} are not linked`);
    await this.call(a, 'disconnect', { key: y.key });
    await this.call(b, 'disconnect', { key: x.key });
    await this.until(async () => !(await linked()), `${a} and ${b} parted`);
  }

  async until(check, what, ms = 60_000) {
    const end = Date.now() + ms;
    for (;;) {
      const got = await check();
      if (got) return got;
      if (Date.now() > end) throw new Error(`not ${what} in time`);
      await pause(20);
    }
  }

  // Every named node is the same node: tip, height, work and state. Resolves to that status.
  async converged(names, what = 'converged', ms = 60_000) {
    return this.until(async () => {
      const all = await Promise.all(names.map((n) => this.status(n)));
      const [first] = all;
      return all.every((s) => s.tip === first.tip && s.height === first.height && s.work === first.work && s.state === first.state && s.storeHeight === s.height) ? first : null;
    }, what, ms);
  }

  // Ask the node to close its links and its store, and wait for the process to end.
  async stop(name) {
    const n = this.nodes.get(name);
    if (!n?.child) return;
    await this.call(name, 'stop').catch(() => {});
    await Promise.race([n.gone, pause(5000)]);
    if (n.child) await this.kill(name);
  }

  // End the node's process at once, by its recorded PID, as a crash would: nothing is closed.
  async kill(name) {
    const n = this.nodes.get(name);
    if (!n?.child) return;
    process.kill(n.pid, 'SIGKILL');
    await n.gone;
  }

  // End every process this network started, by PID, and check each one is gone. Resolves to
  // the PIDs still alive (an empty list, or the test fails on it).
  async teardown() {
    for (const name of this.nodes.keys()) await this.stop(name);
    const end = Date.now() + 5000;
    let left = this.started.filter(alive);
    while (left.length > 0 && Date.now() < end) {
      await pause(20);
      left = this.started.filter(alive);
    }
    for (const pid of this.started) if (!left.includes(pid)) rmSync(join(this.work, 'pids', `${pid}.pid`), { force: true });
    return left;
  }

  // Node processes still running that this network started or that this process is the parent
  // of: after teardown, none. (Linux: read from /proc; elsewhere only the recorded PIDs.)
  strays() {
    const out = new Set(this.started.filter(alive));
    if (existsSync('/proc/self/stat')) {
      for (const entry of readdirSync('/proc')) {
        if (!/^[0-9]+$/.test(entry)) continue;
        try {
          const args = readFileSync(`/proc/${entry}/cmdline`, 'utf8').split('\0');
          const stat = readFileSync(`/proc/${entry}/stat`, 'utf8');
          const [state, parent] = stat.slice(stat.lastIndexOf(')') + 2).split(' ');
          if (args.includes(PROC) && Number(parent) === process.pid && state !== 'Z') out.add(Number(entry));
        } catch {
          // The process ended while it was read.
        }
      }
    }
    return [...out];
  }
}
