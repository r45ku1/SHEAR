// The mainnet deploy templates. The unit starts the pool on shear-mainnet-q1 in front of its
// Sentinel node, caps its memory, and sets only settings the pool reads. Every port the
// templates open to the public is on the host firewall's open list, which cannot be changed.
// No template names a host by address.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { hostAddressLines } from '../../tests/host_addresses.js';

// Every child a test starts is bounded (tests/test_no_blocking_wait.js): a call that names no
// time of its own ends after ten minutes.
const runSync = (cmd, args = [], opts = {}) => spawnSync(cmd, args, { timeout: 600_000, ...opts });

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

// The host firewall's open ports (Owner ruling of 20 Dec 2026; it cannot be amended).
export const OPEN_PORTS = Object.freeze([22, 53, 80, 443, 1111, 1466, 1474, 1690, 1974, 2690, 2974, 3000, 3334, 4000, 8014, 8080, 8100, 8332, 8545, 10000, 30303, 44044]);

// Every SHEAR_ setting the pool's code reads, from process.env or from the env it is handed.
function settingsRead() {
  const names = new Set();
  const walk = (dir) => {
    for (const e of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
      const rel = `${dir}/${e.name}`;
      if (e.isDirectory()) walk(rel);
      else if (/\.m?js$/.test(e.name)) for (const m of read(rel).matchAll(/\benv\.(SHEAR_[A-Z0-9_]+)/g)) names.add(m[1]);
    }
  };
  walk('pool/src');
  walk('crypto/qr');
  for (const f of ['crypto/shear_hash.js', 'crypto/hash_lane.js']) for (const m of read(f).matchAll(/\benv\.(SHEAR_[A-Z0-9_]+)/g)) names.add(m[1]);
  return names;
}

// The ports a template listens on for the public: every `listen` of an nginx file that is
// not bound to loopback.
function publicListens(conf) {
  const out = [];
  for (const m of conf.matchAll(/^\s*listen\s+([^;]+);/gm)) {
    const at = m[1].trim().split(/\s+/)[0];
    if (/^(127\.0\.0\.1|\[::1\]):/.test(at)) continue;
    const port = Number(at.slice(at.lastIndexOf(':') + 1));
    out.push(port);
  }
  return out;
}

const SITES = ['deploy/nginx-pool.shear.digital.conf', 'pool/deploy/nginx-mypool.site.conf'];

// The locations of an nginx file: { kind ('', '=', '^~', '~', '~*'), path, body }. A block
// inside a location (limit_except) is kept in its body. (The site templates write no brace in
// a comment.)
function locations(conf) {
  return [...conf.matchAll(/^\s*location (?:(=|\^~|~\*?) )?("[^"]+"|\S+) \{/gm)].map((m) => {
    let depth = 0;
    let at = m.index + m[0].length - 1;
    const start = at + 1;
    for (; at < conf.length; at++) {
      if (conf[at] === '{') depth++;
      else if (conf[at] === '}' && --depth === 0) break;
    }
    return { kind: m[1] ?? '', path: m[2], body: conf.slice(start, at) };
  });
}

// A location the stats cache answers (proxy_cache, not off).
const cachedStats = (l) => /^\s*proxy_cache\s+(?!off)/m.test(l.body);

// The top-level server blocks of an nginx file, comments left out: { head, body }, where head
// is the body's own lines (those outside any inner block).
function serverBlocks(conf) {
  const text = conf.replace(/#[^\n]*/g, '');
  const out = [];
  for (const m of text.matchAll(/^server \{/gm)) {
    let depth = 0;
    let at = m.index + m[0].length - 1;
    const start = at + 1;
    for (; at < text.length; at++) {
      if (text[at] === '{') depth++;
      else if (text[at] === '}' && --depth === 0) break;
    }
    const body = text.slice(start, at);
    let head = '';
    let d = 0;
    for (const ch of body) {
      if (ch === '{') d++;
      else if (ch === '}') d--;
      else if (d === 0) head += ch;
    }
    out.push({ head, body });
  }
  return out;
}

// nginx's own short form of an IPv6 address (ngx_inet6_ntop): no leading zeros, and the first
// longest run of two or more zero words written as ::.
function ntop6(words) {
  let best = -1;
  let len = 0;
  for (let i = 0; i < 8;) {
    if (words[i] !== 0) {
      i++;
      continue;
    }
    let j = i;
    while (j < 8 && words[j] === 0) j++;
    if (j - i > len) [best, len] = [i, j - i];
    i = j;
  }
  const hex = words.map((w) => w.toString(16));
  if (len < 2) return hex.join(':');
  return `${hex.slice(0, best).join(':')}::${hex.slice(best + len).join(':')}`;
}

// The value an nginx map of the shared cache file gives: its "" entry, its regex entries in
// order (named captures filled in, a value naming another map read from that map), then its
// default. vars holds the request's own variables.
function mapValue(conf, name, vars) {
  const block = conf.match(new RegExp(`^map \\$(\\w+) \\$${name} \\{\\n([\\s\\S]*?)\\n\\}$`, 'm'));
  assert.ok(block, `map ${name}`);
  const entries = [...block[2].matchAll(/^\s+("(?:[^"\\]|\\.)*"|\S+)\s+("(?:[^"\\]|\\.)*"|\S+);$/gm)].map((m) => [m[1].replace(/^"|"$/g, ''), m[2].replace(/^"|"$/g, '')]);
  const value = (v, groups = {}) => v.replace(/\$(\w+)/g, (_, n) => (n in groups ? groups[n] : n in vars ? vars[n] : mapValue(conf, n, vars)));
  const source = vars[block[1]];
  // nginx tries the plain strings first, then the regexes in their order.
  const exact = entries.find(([k]) => k !== 'default' && !k.startsWith('~') && k === source);
  if (exact) return value(exact[1]);
  for (const [k, v] of entries) {
    if (!k.startsWith('~')) continue;
    let pat = k.slice(1);
    let flags = '';
    if (pat.startsWith('*')) [pat, flags] = [pat.slice(1), 'i'];
    if (pat.startsWith('(?s)')) [pat, flags] = [pat.slice(4), `${flags}s`];
    const m = new RegExp(pat.replace(/\\z$/, '$'), flags).exec(source);
    if (m) return value(v, m.groups ?? {});
  }
  const d = entries.find(([k]) => k === 'default');
  assert.ok(d, `map ${name} has a default`);
  return value(d[1]);
}

const v6bytes = (words) => Buffer.from(words.flatMap((w) => [w >> 8, w & 0xff])).toString('latin1');

describe('mainnet pool deploy templates', () => {
  it('the unit gives a stop the time the pool takes to tell its node of the shares it holds, and to write its files', async () => {
    const { STOP_HELD_MS } = await import('../src/shear_boot.js');
    const unit = read('deploy/shear-pool.service');
    const m = unit.match(/^TimeoutStopSec=(\d+)$/m);
    assert.notEqual(m, null, 'the unit names its stop time: a system default may be shorter');
    assert.ok(Number(m[1]) >= STOP_HELD_MS / 1000 + 20, `${m[1]} s for a telling of ${STOP_HELD_MS / 1000} s`);
  });

  it('the unit starts the mainnet pool in front of its Sentinel node, capped, and sets only what the pool reads', () => {
    const unit = read('deploy/shear-pool.service');
    assert.match(unit, /^Environment=SHEAR_NETWORK=shear-mainnet-q1$/m);
    assert.match(unit, /^Environment=SHEAR_SENTINEL=127\.0\.0\.1:30303$/m);
    assert.match(unit, /^Environment=SHEAR_STRATUM=3333$/m);
    // The port behind the TLS front is told each miner's address by it (Owner ruling C-1246),
    // in the v1 line stock nginx sends (Owner card R4-1).
    assert.match(unit, /^Environment=SHEAR_STRATUM_PROXY=v1$/m);
    // (And says what that setting goes with: behind a front that sends no such line the pool hangs up on every miner.)
    assert.match(unit, /behind a front\n# that sends no such line \(deploy\/nginx-stratum-edge\.conf is one\) leave it out/);
    assert.match(unit, /^Environment=SHEAR_STATS=127\.0\.0\.1:8088$/m);
    assert.match(unit, /^Environment=SHEAR_VERIFY_DIR=\/var\/lib\/shear-pool\/verify$/m);
    assert.match(unit, /^Environment=SHEAR_STATS_DIR=\/var\/lib\/shear-pool\/stats$/m);
    assert.match(unit, /^ExecStart=\/opt\/shear-pool\/shear-pool$/m);
    assert.match(unit, /Restart=always/);
    // A boot refusal is a setting to fix, not a restart loop.
    assert.match(unit, /^RestartPreventExitStatus=2$/m);
    assert.doesNotMatch(unit, /testnet/i);
    assert.doesNotMatch(unit, /SHEAR_GENESIS/);
    const known = settingsRead();
    const set = [...unit.matchAll(/^Environment=(SHEAR_[A-Z0-9_]+)=/gm)].map((m) => m[1]);
    assert.ok(set.length > 0);
    for (const name of set) assert.ok(known.has(name), `the pool reads no ${name}`);
    assert.deepEqual(hostAddressLines(unit), [], 'names hosts by name, never by address');
  });

  it('the stratum front ends TLS on an open port and hands the pool plain stratum on loopback', () => {
    const conf = read('pool/deploy/nginx-stratum-tls.conf');
    assert.match(conf, /server 127\.0\.0\.1:3333;/);
    // The front tells the pool each miner's address in a PROXY v2 header (Owner ruling C-1246),
    // for its turns and its room by address: every server that hands the pool a miner does.
    const servers = conf.split(/^#? ?server \{$/m).slice(1);
    assert.ok(servers.length >= 2, 'the TLS server and the cleartext one');
    for (const srv of servers) assert.match(srv, /^#?\s+proxy_protocol on;$/m, srv.slice(0, 60));
    assert.match(conf, /SHEAR_STRATUM_PROXY=v1/);
    assert.doesNotMatch(conf, /proxy_protocol v2|SHEAR_STRATUM_PROXY=v2/);
    assert.doesNotMatch(conf, /SHEAR_STRATUM_(BIND|AUTH|PROXY_PROTOCOL)/);
    assert.match(conf, /listen 1111 ssl;/);
    // Every miner reaches the pool from this front, so the pool's cap on connections is one for
    // all of them: the front holds each address to its share of it.
    // An IPv6 address counts by its /48 (Owner card R4-2), an IPv4 one by itself.
    assert.match(conf, /^map \$binary_remote_addr \$shear_stratum_net \{$/m);
    assert.match(conf, /^\s+"~\(\?s\)\^\(\?<shear_net48>\.\{6\}\)\.\{10\}\\z" \$shear_net48;$/m);
    assert.doesNotMatch(conf, /\/64|net64/);
    assert.match(conf, /^\s+default \$binary_remote_addr;$/m);
    assert.match(conf, /^limit_conn_zone \$shear_stratum_net zone=shear_stratum_ip:\d+m;$/m);
    // Its refusals and its failed connections to the pool would write miners' addresses: it
    // writes no error log.
    assert.match(conf, /^\s+error_log \/dev\/null;$/m);
    assert.doesNotMatch(conf, /quiet|[Ii]dle miner sockets are kept/);
    const per = conf.match(/^\s+limit_conn shear_stratum_ip (\d+);$/m);
    assert.ok(per, 'the TLS server limits connections from one address');
    assert.ok(Number(per[1]) >= 1 && Number(per[1]) <= 256, per[1]);
    // No front keeps a socket that has not begun its TLS greeting: nginx's own handshake time.
    assert.match(conf, /^\s+ssl_handshake_timeout \d+s;$/m);
    assert.deepEqual(hostAddressLines(conf), []);
  });

  it('the site templates refuse a tag shaped as an address or a key, forward no viewer address, and log none', () => {
    for (const rel of ['deploy/nginx-pool.shear.digital.conf', 'pool/deploy/nginx-mypool.site.conf']) {
      const conf = read(rel);
      // (Quoted in nginx: a pattern with braces in it must be.)
      const refuse = conf.match(/location ~\* "([^"]+)" \{\n\s+access_log off;\n\s+return 404;\n\s+\}/);
      assert.ok(refuse, `${rel} refuses address- and key-shaped tags`);
      const re = new RegExp(refuse[1], 'i');
      for (const path of ['/miner/she1abc', '/miner/SHEAR1x', '/miner/ssa1qq', `/miner/${'ab'.repeat(16)}`, '/api/miner/ssa1qq', `/api/miner/${'AB'.repeat(16)}`]) assert.match(path, re, `${rel} ${path}`);
      for (const path of ['/miner/rig-a', '/api/miner/rig-a', `/miner/${'ab'.repeat(16)}x`, '/miner/she', '/api/stats']) assert.doesNotMatch(path, re, `${rel} ${path}`);
      // The refusal comes before the page's own location.
      assert.ok(conf.indexOf(refuse[0]) < conf.indexOf('location /miner/ {'), rel);
      // The pool reads no client address: none is sent to it.
      assert.doesNotMatch(conf, /X-Real-IP|X-Forwarded-For/i, rel);
    }
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    for (const m of cache.matchAll(/^log_format \S+ (.*)$/gm)) assert.doesNotMatch(m[1], /\$remote_addr|\$binary_remote_addr|\$proxy_protocol_addr/);
    assert.doesNotMatch(cache, /X-Real-IP/);
  });

  it('the unit gives the pool the memory its own bounds take', async () => {
    const unit = read('deploy/shear-pool.service');
    const { BOX_BYTES_MAX } = await import('../src/shear_box.js');
    const { SUPPLY_HEAP_MB } = await import('../src/shear_supply.js');
    const { MEMPOOL_MAX_BYTES } = await import('../../crypto/qr/mempool.js');
    const { PEER } = await import('../../crypto/qr/peer.js');
    const { SERVE_BUDGET, SHARE_WIRE } = await import('../src/shear_fair.js');
    const max = unit.match(/^MemoryMax=(\d+)([MG])$/m);
    const high = unit.match(/^MemoryHigh=(\d+)([MG])$/m);
    assert.ok(max && high);
    const toMb = (m) => Number(m[1]) * (m[2] === 'G' ? 1024 : 1);
    // The boxes, the replay's thread, what the pool's node may hold (its open transactions and
    // its peer layer's bounds), and half a GiB for the pool's own thread and its natives.
    const node = (MEMPOOL_MAX_BYTES + PEER.serveBytes + PEER.joinBytes + PEER.syncBufferBytes) / (1 << 20);
    // And the miner port's sockets: its room (shear_login.js maxSockets) and one in eight more
    // that wait past it (pendingRoom). A miner may send more than the pool reads: a paused socket
    // holds up to 64 KiB in Node's stream (a socket's readable highWaterMark on Node 24, the
    // pack's runtime), and the kernel holds up to 128 KiB more in its receive buffer (Linux's
    // default tcp_rmem), which cgroup v2 charges to the unit: 192 KiB a socket.
    const SOCKET_READ_BYTES = 64 * 1024 + 128 * 1024;
    const room = Math.floor(SERVE_BUDGET / SHARE_WIRE);
    const sockets = room + Math.floor(room / 8);
    const port = (sockets * SOCKET_READ_BYTES) / (1 << 20);
    // And the hash's own threads the port's look ahead hashes on (shear_login.js PORT_AHEAD_MAX,
    // the Owner's card K8-1): each holds a RandomX cache and a scratchpad once it has hashed.
    const { hashBatchNowBytes } = await import('../../crypto/shear_hash.js');
    const threads = hashBatchNowBytes();
    assert.ok(Number.isFinite(threads) && threads > 0, 'the addon names its threads\' memory');
    const ahead = threads / (1 << 20);
    // And the proof verifier's processes, which are the pool's children and counted to its unit
    // (shear_boot.js POOL_VERIFIERS_AT_ONCE: a block's list check, two single checks, the supply
    // replay's one), and the payments its node asked its peers for and keeps until their check:
    // one answer's worth for each node it dials, no more than a fresh block counts
    // (crypto/qr/peer.js allBeside, #askNamed).
    const { POOL_VERIFIERS_AT_ONCE, POOL_VERIFIER_MIB, POOL_SEEDS_MAX } = await import('../src/shear_boot.js');
    const { MAX_FRESH_BLOCK_BYTES } = await import('../../crypto/qr/params.js');
    const verifiers = POOL_VERIFIERS_AT_ONCE * POOL_VERIFIER_MIB;
    const named = ((1 + POOL_SEEDS_MAX) * MAX_FRESH_BLOCK_BYTES) / (1 << 20);
    assert.ok(Number.isFinite(verifiers) && verifiers > 0 && Number.isFinite(named) && named > 0);
    const total = BOX_BYTES_MAX / (1 << 20) + SUPPLY_HEAP_MB + node + 512 + port + ahead + verifiers + named;
    assert.ok(toMb(high) >= total, `MemoryHigh ${high[0]} < ${Math.ceil(total)} MiB`);
    assert.ok(toMb(max) > toMb(high), `MemoryMax ${max[0]}`);
    // The unit's own comment names the port's sockets and the sum.
    assert.ok(unit.includes(`${room} connections`), 'the comment names the port\'s room');
    assert.ok(unit.includes(`${Math.ceil(ahead)} MiB`) && /hash's own threads/.test(unit), 'the comment names the hash threads');
    assert.ok(unit.includes(`${verifiers} MiB`) && /verifier/.test(unit), 'the comment names the verifier processes');
    assert.ok(unit.includes(`${Math.ceil(named)} MiB`), 'the comment names the payments kept until their check');
    assert.ok(unit.includes(`${Math.ceil(total)} MiB in all`), `the comment names the sum, ${Math.ceil(total)} MiB`);
    // A stop is told to the pool alone: its verifier processes are ended by the pool itself, in
    // its order, and whatever is left of the unit only at the end of the stop time.
    assert.match(unit, /^KillMode=mixed$/m);
  });

  it('the site templates hand the stats service only the paths it answers', async () => {
    const { STATS_ROUTES } = await import('../src/shear_http.js');
    assert.ok(Array.isArray(STATS_ROUTES) && STATS_ROUTES.length > 0);
    for (const rel of ['deploy/nginx-pool.shear.digital.conf', 'pool/deploy/nginx-mypool.site.conf']) {
      const conf = read(rel);
      for (const m of conf.matchAll(/location (=|\^~)? ?(\/\S*) \{([^}]*)\}/g)) {
        if (!/proxy_pass http:\/\/127\.0\.0\.1:8088/.test(m[3])) continue;
        const path = m[2];
        assert.ok(STATS_ROUTES.some((r) => r === path || (m[1] !== '=' && r.startsWith(path))), `${rel} hands the pool ${path}, which it does not answer`);
      }
      for (const gone of ['/fingerprint', '/api/wallet/', '/api/mempoolPressure', 'x-shear-view', '#k=']) assert.equal(conf.includes(gone), false, `${rel}: ${gone}`);
    }
  });

  it('every public port of the templates is on the open list', () => {
    for (const rel of ['pool/deploy/nginx-stratum-tls.conf', 'pool/deploy/nginx-mypool.site.conf', 'deploy/nginx-pool.shear.digital.conf']) {
      const ports = publicListens(read(rel));
      assert.ok(ports.length > 0, rel);
      for (const p of ports) assert.ok(OPEN_PORTS.includes(p), `${rel} listens on ${p}, which the firewall does not open`);
    }
  });

  it('the pool site caches /api/stats for a second, reads the pool in 2s, and logs no viewer address', () => {
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    assert.match(cache, /keys_zone=shear_stats/);
    assert.match(cache, /log_format shear_noaddr '- - /);
    const conf = read('deploy/nginx-pool.shear.digital.conf');
    assert.match(conf, /proxy_connect_timeout 1s/);
    assert.match(conf, /proxy_read_timeout 2s/);
    assert.match(conf, /^\s*proxy_cache shear_stats;$/m);
    assert.match(conf, /access_log off;/);
    assert.match(conf, /access_log \S+ shear_noaddr;/);
    assert.deepEqual(hostAddressLines(conf), []);
    assert.deepEqual(hostAddressLines(cache), []);
  });

  it('a down or hung pool reads as down: no site serves a copy of /api/stats past its second', () => {
    // No copy is served stale at all. A copy is good for a second. Past it a viewer waits for a
    // fresh read, behind the one under way for at most the lock's time and then on its own, and
    // an error, a timeout or a 5xx from the pool reaches the page, which then paints dashes.
    let cached = 0;
    for (const rel of SITES) {
      const conf = read(rel).replace(/#[^\n]*/g, '');
      assert.doesNotMatch(conf, /^\s*proxy_cache_use_stale\b(?!\s+off;)/m, `${rel}: proxy_cache_use_stale`);
      assert.doesNotMatch(conf, /stale-if-error|stale-while-revalidate|proxy_cache_background_update\s+on/, rel);
      for (const m of conf.matchAll(/^\s*proxy_cache_valid\s+([^;]*);/gm)) assert.equal(m[1].trim(), '200 1s', `${rel}: proxy_cache_valid ${m[1]}`);
      for (const l of locations(conf).filter((x) => /^\s*proxy_cache\s+(?!off)/m.test(x.body))) {
        cached++;
        const where = `${rel} ${l.path}`;
        assert.match(l.body, /^\s*proxy_cache_valid 200 1s;$/m, where);
        assert.match(l.body, /^\s*proxy_cache_lock on;$/m, where);
        // The pool's own headers give a copy no longer life and no stale window.
        const ignore = l.body.match(/^\s*proxy_ignore_headers ([^;]+);$/m);
        assert.ok(ignore, `${where}: proxy_ignore_headers`);
        for (const h of ['Cache-Control', 'Expires', 'X-Accel-Expires']) assert.ok(ignore[1].trim().split(/\s+/).includes(h), `${where}: ${h} ignored`);
        const secs = (name) => {
          const m = l.body.match(new RegExp(`^\\s*${name} (\\d+)(ms|s);$`, 'm'));
          assert.ok(m, `${where}: ${name}`);
          return Number(m[1]) / (m[2] === 'ms' ? 1000 : 1);
        };
        const lock = secs('proxy_cache_lock_timeout');
        assert.ok(lock <= 2, `${where}: proxy_cache_lock_timeout ${lock}s`);
        // A viewer that finds no fresh copy has its answer, or its error, within five seconds.
        const worst = lock + secs('proxy_connect_timeout') + secs('proxy_read_timeout');
        assert.ok(worst <= 5, `${where}: a viewer may wait ${worst}s`);
      }
    }
    assert.ok(cached >= 1, 'the pool site keeps a copy of /api/stats');
    // A copy no request has read in a short while is dropped, not kept for an hour.
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    const inactive = cache.match(/^proxy_cache_path [^;]*\binactive=(\d+)(s|m|h|d)?\b/m);
    assert.ok(inactive, 'the stats cache names its inactive time');
    const secs = Number(inactive[1]) * { s: 1, m: 60, h: 3600, d: 86400 }[inactive[2] ?? 's'];
    assert.ok(secs <= 60, `inactive=${inactive[1]}${inactive[2] ?? ''}`);
    // Neither the cache's file nor README.txt says a copy is served stale while one is read.
    assert.doesNotMatch(cache.replace(/\s+/g, ' '), /stale only while|while a fresh one is being read/);
    // README.txt does not promise the last good figures while the pool is down.
    const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
    assert.doesNotMatch(txt, /last good figures/);
    assert.match(txt, /serves no copy past its second, so a pool that is down or hung reads as down/);
  });

  it('every path a site hands the stats service is read in a short time: a hung pool is an error within seconds', () => {
    // nginx's own default read timeout is 60 s: a pool that takes the connection and never
    // answers would hold a page at its last figures, read as live, for a minute.
    for (const rel of SITES) {
      const passed = locations(read(rel)).filter((l) => /proxy_pass /.test(l.body));
      assert.ok(passed.length >= 8, rel);
      for (const l of passed) {
        const where = `${rel} ${l.path}`;
        for (const [name, most] of [['proxy_connect_timeout', 1], ['proxy_send_timeout', 2], ['proxy_read_timeout', 2]]) {
          const m = l.body.match(new RegExp(`^\\s*${name} (\\d+)s;$`, 'm'));
          assert.ok(m, `${where}: ${name}`);
          assert.ok(Number(m[1]) <= most, `${where}: ${name} ${m[1]}s`);
        }
      }
    }
  });

  it('every path a site hands the stats service is limited for each viewer, who is told 429 past it', () => {
    // The stats service's other paths have a zone of their own, kept by the same viewer key as
    // the explorer's (an IPv6 viewer counted by its /48).
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    const zone = cache.match(/^limit_req_zone \$shear_explorer_key zone=shear_view:1m rate=(\d+)r\/s;$/m);
    assert.ok(zone, 'the shared file holds the stats paths\' zone, by the explorer\'s viewer key');
    // A wallet reads a name's path each time its owner opens it, and a miner its receipts' path:
    // several of either behind one address are not held back. (The miner page reads nothing:
    // test_deploy_round9.js, miner_page_asks_nothing.)
    assert.ok(Number(zone[1]) >= 5 && Number(zone[1]) <= 20, `rate=${zone[1]}r/s`);
    for (const rel of SITES) {
      const all = locations(read(rel));
      for (const l of all.filter((x) => /proxy_pass /.test(x.body))) {
        const where = `${rel} ${l.path}`;
        // A location the cache answers has a zone of its own (the case below).
        if (cachedStats(l)) continue;
        const want = l.path === '/api/explorer/circulation' ? 'shear_circulation' : l.path.startsWith('/api/explorer/') ? 'shear_explorer' : 'shear_view';
        const lim = l.body.match(/^\s*limit_req zone=(\w+) burst=(\d+) nodelay;$/m);
        assert.ok(lim, `${where}: limit_req`);
        assert.equal(lim[1], want, where);
        assert.ok(Number(lim[2]) >= 1 && Number(lim[2]) <= 100, `${where}: burst=${lim[2]}`);
        assert.match(l.body, /^\s*limit_req_status 429;$/m, where);
      }
      // The pages and the served files keep no limit.
      for (const l of all.filter((x) => !/proxy_pass /.test(x.body))) assert.doesNotMatch(l.body, /limit_req/, `${rel} ${l.path}`);
    }
  });

  it('the /api/stats cache key holds no query, and the pool is passed none', () => {
    // The cache key is the path alone, and no query is passed on.
    let cached = 0;
    for (const rel of SITES) {
      for (const l of locations(read(rel)).filter(cachedStats)) {
        cached++;
        const where = `${rel} ${l.path}`;
        assert.equal(l.path, '/api/stats', where);
        const key = l.body.match(/^\s*proxy_cache_key ([^;]+);$/m);
        assert.ok(key, `${where}: proxy_cache_key`);
        assert.doesNotMatch(key[1], /\$(args|request_uri|query_string|is_args|arg_\w+|request)\b/, `${where}: ${key[1]}`);
        assert.match(key[1], /\$uri\b/, `${where}: ${key[1]}`);
        // Nor is a query handed to the pool, so what the copy holds is the same for every query.
        assert.match(l.body, /^\s*set \$args "";$/m, `${where}: the query is dropped`);
        assert.ok(l.body.search(/^\s*set \$args "";$/m) < l.body.search(/^\s*proxy_pass /m), `${where}: before proxy_pass`);
        assert.match(l.body, /^\s*#[^\n]*\bquery\b/im, `${where}: the comment says why`);
      }
    }
    assert.ok(cached >= 1, 'the pool site keeps a copy of /api/stats');
  });

  it('the cached /api/stats is limited by a zone of its own, high enough for a household or a CGNAT address; the uncached stats paths keep theirs', () => {
    // Every pool page reads /api/stats once a second (a miner page never does),
    // and everyone behind one IPv4 address (a household, a school, a CGNAT) or one /48 is one
    // viewer: at the stats paths' ten a second an eleventh open page there paints dashes. The
    // cache answers all but one read a second, so the cached path takes a limit of its own.
    const PAGES = 50;
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    const zone = cache.match(/^limit_req_zone \$shear_explorer_key zone=shear_stats_view:1m rate=(\d+)r\/s;$/m);
    assert.ok(zone, 'the shared file holds the cached path\'s zone, by the explorer\'s viewer key');
    assert.ok(Number(zone[1]) >= PAGES && Number(zone[1]) <= 200, `rate=${zone[1]}r/s`);
    assert.match(cache.replace(/\s+/g, ' '), /CGNAT/);
    const view = cache.match(/^limit_req_zone \$shear_explorer_key zone=shear_view:1m rate=(\d+)r\/s;$/m);
    assert.ok(view && Number(view[1]) <= 20, 'the uncached paths keep their own limit');
    let cached = 0;
    for (const rel of SITES) {
      for (const l of locations(read(rel)).filter((x) => /proxy_pass /.test(x.body))) {
        const where = `${rel} ${l.path}`;
        const lim = l.body.match(/^\s*limit_req zone=(\w+) burst=(\d+) nodelay;$/m);
        assert.ok(lim, `${where}: limit_req`);
        if (cachedStats(l)) {
          cached++;
          assert.equal(lim[1], 'shear_stats_view', where);
          // Pages opened together (a browser that restores its tabs) are not held back.
          assert.ok(Number(lim[2]) >= 4 * PAGES && Number(lim[2]) <= 1000, `${where}: burst=${lim[2]}`);
          assert.match(l.body, /^\s*limit_req_status 429;$/m, where);
        } else {
          assert.notEqual(lim[1], 'shear_stats_view', `${where}: an uncached path keeps the stats paths' zone`);
        }
      }
    }
    assert.ok(cached >= 1, 'the pool site keeps a copy of /api/stats');
  });

  it('every site template, the one the pack ships included, serves /api/stats from the one-second cache, by the query-free key and its own limit', () => {
    // The pack ships pool/deploy/nginx-mypool.site.conf (stage_common.sh) beside the shared
    // cache file: its operators get the same cache and limits as the pool's own site, and
    // README.txt's "a one-second cache for /api/stats" holds for the template they get.
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    assert.match(cache, /keys_zone=shear_stats:/);
    const zone = cache.match(/^limit_req_zone \$shear_explorer_key zone=shear_stats_view:1m rate=(\d+)r\/s;$/m);
    assert.ok(zone && Number(zone[1]) === 50, 'shear_stats_view: 50 r/s');
    for (const rel of SITES) {
      const conf = read(rel);
      const l = locations(conf).find((x) => x.path === '/api/stats' && x.kind === '=');
      assert.ok(l, `${rel}: location = /api/stats`);
      const where = `${rel} /api/stats`;
      const body = l.body.replace(/#[^\n]*/g, '');
      assert.match(body, /^\s*proxy_cache shear_stats;$/m, where);
      assert.match(body, /^\s*proxy_cache_valid 200 1s;$/m, where);
      assert.match(body, /^\s*proxy_cache_lock on;$/m, where);
      const lock = body.match(/^\s*proxy_cache_lock_timeout (\d+)s;$/m);
      assert.ok(lock && Number(lock[1]) <= 2, `${where}: proxy_cache_lock_timeout`);
      assert.doesNotMatch(body, /proxy_cache_use_stale|proxy_cache_background_update/, where);
      const ignore = body.match(/^\s*proxy_ignore_headers ([^;]+);$/m);
      assert.ok(ignore, `${where}: proxy_ignore_headers`);
      for (const h of ['Cache-Control', 'Expires', 'X-Accel-Expires']) assert.ok(ignore[1].trim().split(/\s+/).includes(h), `${where}: ${h}`);
      assert.match(body, /^\s*set \$args "";$/m, where);
      const key = body.match(/^\s*proxy_cache_key ([^;]+);$/m);
      assert.ok(key, `${where}: proxy_cache_key`);
      assert.doesNotMatch(key[1], /\$(args|request_uri|query_string|is_args|arg_\w+|request)\b/, where);
      assert.match(body, /^\s*limit_req zone=shear_stats_view burst=200 nodelay;$/m, where);
      assert.match(body, /^\s*limit_req_status 429;$/m, where);
      for (const [name, most] of [['proxy_connect_timeout', 1], ['proxy_send_timeout', 2], ['proxy_read_timeout', 2]]) {
        const m = body.match(new RegExp(`^\\s*${name} (\\d+)s;$`, 'm'));
        assert.ok(m && Number(m[1]) <= most, `${where}: ${name}`);
      }
    }
    // The pack's template needs the shared file (its cache and zones), and the pack carries it.
    assert.match(read('pool/deploy/nginx-mypool.site.conf'), /nginx-shear-stats-cache\.conf/);
    assert.match(read('pool/pack/stage_common.sh'), /deploy\/nginx-shear-stats-cache\.conf "\$\{stage\}\/deploy\/nginx-shear-stats-cache\.conf"/);
    assert.match(read('pool/pack/README.txt').replace(/\s+/g, ' '), /a one-second cache for \/api\/stats/);
  });

  it('no site log format writes the referer or any field that holds a query', () => {
    const confs = [];
    for (const dir of ['deploy', 'pool/deploy']) for (const f of fs.readdirSync(path.join(root, dir))) if (f.endsWith('.conf')) confs.push(`${dir}/${f}`);
    assert.ok(confs.length >= 4, confs.join(' '));
    let formats = 0;
    for (const rel of confs) {
      const conf = read(rel).replace(/#[^\n]*/g, '');
      for (const m of conf.matchAll(/^\s*log_format\s+\S+\s+([^;]*);/gm)) {
        formats++;
        // The referer is a page's address with its query (explorer.html?block=...&height=...);
        // $request, $request_uri, $args and $arg_* hold the request's own query.
        assert.doesNotMatch(m[1], /\$(http_referer|request_uri|args|query_string|arg_\w+|is_args)\b|\$request(?!_)\b/, `${rel}: ${m[1]}`);
      }
    }
    assert.ok(formats >= 3, `log formats read: ${formats}`);
  });

  it('the pool pages name only settings the pool reads', () => {
    const known = settingsRead();
    for (const rel of ['pool/public/index.html', 'pool/public/explorer.html', 'pool/public/miner.html']) {
      for (const m of read(rel).matchAll(/\bSHEAR_[A-Z0-9_]+/g)) assert.ok(known.has(m[0]), `${rel} names ${m[0]}, which the pool does not read`);
    }
  });

  it('the site templates give each path the stats service answers a location of its own, and hand it nothing else', async () => {
    const { STATS_ROUTES } = await import('../src/shear_http.js');
    for (const rel of SITES) {
      const conf = read(rel);
      const passed = locations(conf).filter((l) => /proxy_pass /.test(l.body));
      assert.equal(passed.length, [...conf.matchAll(/proxy_pass /g)].length, `${rel}: every proxy_pass is in a location of its own`);
      for (const l of passed) {
        // (Round 10: a pickup box's receipts, a path under /api/miner/, have a location of their
        // own, for a ceiling of their own: test_deploy_round10.js.)
        if (l.kind === '~' && l.path === '"^/api/miner/[^/]+/receipts$"' && STATS_ROUTES.includes('/api/miner/')) continue;
        assert.ok(STATS_ROUTES.includes(l.path), `${rel} hands the pool ${l.path}, which is none of its paths`);
        // A path that ends in / is a prefix (a name follows it); any other is the path alone.
        assert.equal(l.kind, l.path.endsWith('/') ? '' : '=', `${rel}: ${l.kind} ${l.path}`);
        assert.match(l.body, /proxy_pass http:\/\/127\.0\.0\.1:8088[/;]/, `${rel} ${l.path}`);
      }
      for (const r of STATS_ROUTES) assert.equal(passed.filter((l) => l.path === r).length, 1, `${rel} has one location for ${r}`);
      // No catch-all: any other path is nginx's 404, and the served files stay as they are.
      assert.doesNotMatch(conf, /location \/api\/ \{/, rel);
      assert.doesNotMatch(conf, /@pool/, rel);
      assert.match(conf, /^\s*location \/ \{ try_files \$uri \$uri\/ =404; \}$/m, rel);
    }
  });

  it('the miner page and a name\'s stats write no log line: no log names a worker', () => {
    for (const rel of SITES) {
      const conf = read(rel);
      for (const p of ['/miner/', '/api/miner/']) {
        const l = locations(conf).find((x) => x.path === p && x.kind === '');
        assert.ok(l, `${rel} has a ${p} location`);
        assert.match(l.body, /^\s*access_log off;$/m, `${rel} ${p}: no access log`);
        // A failed read of the pool, or a missing page, would write the request line.
        assert.match(l.body, /^\s*error_log \/dev\/null;$/m, `${rel} ${p}: no error log`);
      }
    }
  });

  it('the explorer\'s answers are limited for each viewer, and a viewer past the limit is told 429', () => {
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    // Behind the host's stream edge $remote_addr is the edge's own loopback address, so the
    // viewer is the PROXY header's address there, and the connection's on any other server.
    assert.match(cache, /^map \$proxy_protocol_addr \$shear_explorer_key \{$/m);
    // (Round 9: one a second, five at once, of the block answers, so one viewer takes at most a
    // tenth of the explorer's budget; the circulation answer one each two seconds, three at
    // once. test_deploy_round9.js holds the reasons.)
    assert.match(cache, /^limit_req_zone \$shear_explorer_key zone=shear_explorer:1m rate=1r\/s;$/m);
    assert.match(cache, /^limit_req_zone \$shear_explorer_key zone=shear_circulation:1m rate=30r\/m;$/m);
    for (const m of cache.matchAll(/^log_format \S+ (.*)$/gm)) assert.doesNotMatch(m[1], /\$shear_(explorer|vw|view)/);
    for (const rel of SITES) {
      const conf = read(rel);
      assert.doesNotMatch(conf, /limit_req_zone/, `${rel}: the zone is the shared file's`);
      const explorer = locations(conf).filter((l) => l.path.startsWith('/api/explorer/'));
      assert.ok(explorer.length >= 4, rel);
      for (const l of explorer) {
        const own = l.path === '/api/explorer/circulation' ? /^\s*limit_req zone=shear_circulation burst=2 nodelay;$/m : /^\s*limit_req zone=shear_explorer burst=4 nodelay;$/m;
        assert.match(l.body, own, `${rel} ${l.path}`);
        assert.match(l.body, /^\s*limit_req_status 429;$/m, `${rel} ${l.path}`);
      }
      // The other paths keep no limit of the explorer's (the stats service's other paths have
      // their own: the test below).
      for (const l of locations(conf).filter((x) => !x.path.startsWith('/api/explorer/'))) assert.doesNotMatch(l.body, /limit_req zone=shear_(explorer|circulation)\b/, `${rel} ${l.path}`);
    }
  });

  it('no port-80 server writes an access log', () => {
    for (const rel of SITES) {
      const plain = serverBlocks(read(rel)).filter((s) => /^\s*listen (\[::\]:)?80;$/m.test(s.head));
      assert.ok(plain.length >= 1, `${rel} has a port-80 server`);
      for (const s of plain) {
        assert.match(s.head, /^\s*access_log off;$/m, `${rel}: the port-80 server writes no access log`);
        assert.doesNotMatch(s.body, /^\s*access_log (?!off;)/m, `${rel}: no access log anywhere in the port-80 server`);
        assert.match(s.head, /^\s*error_log \/dev\/null;$/m, `${rel}: nor an error log`);
      }
    }
  });

  it('the unit keeps no core file and no swap of the pool: its memory holds miners\' addresses beside their names', () => {
    const unit = read('deploy/shear-pool.service');
    assert.match(unit, /^LimitCORE=0$/m);
    assert.match(unit, /^MemorySwapMax=0$/m);
    const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
    assert.match(txt, /LimitCORE=0/);
    assert.match(txt, /MemorySwapMax=0/);
    assert.match(txt, /ulimit -c 0/);
  });

  it('the pack README says how a Windows pool keeps no crash dump', () => {
    // shear-pool.cmd has no guard of its own: a dump from Windows Error Reporting would hold the
    // same memory as a core file, so the owner is told to keep its local dumps off.
    const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
    assert.match(txt, /On Windows, Node writes no crash dump by default\./);
    assert.match(txt, /Windows Error Reporting local dumps must stay off for the pool's process \(no LocalDumps key, neither for all programs nor for node\.exe\)/);
    // With no LocalDumps key a crash still leaves a report with a small dump of the process in
    // Windows Error Reporting's report queue, which it may also send; and Windows writes memory
    // to its paging file, with no setting that keeps one program out of it.
    assert.match(txt, /report queue/);
    assert.match(txt, /ProgramData\\Microsoft\\Windows\\WER\\ReportQueue/);
    assert.match(txt, /node\.exe under its ExcludedApplications key/);
    assert.match(txt, /paging file \(pagefile\.sys\)/);
    assert.match(txt, /the paging file must be off on the pool's machine/);
  });

  it('the Linux launcher starts the pool with no core file, soft or hard', () => {
    const launcher = read('pool/pack/shear-pool');
    const lines = launcher.split('\n');
    const cut = lines.findIndex((l) => /^ulimit -c 0$/.test(l));
    const exec = lines.findIndex((l) => /^exec "\$NODE" /.test(l));
    assert.ok(cut >= 0, 'the launcher sets ulimit -c 0');
    assert.ok(exec > cut, 'before it starts node');
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pool-deploy-'));
    try {
      fs.mkdirSync(path.join(dir, 'runtime'));
      fs.writeFileSync(path.join(dir, 'shear-pool'), launcher, { mode: 0o755 });
      fs.writeFileSync(path.join(dir, 'runtime/PIN'), 'v24.22.2\n');
      fs.writeFileSync(path.join(dir, 'runtime/node'), '#!/bin/sh\nif [ "$1" = -v ]; then echo v24.22.2; exit 0; fi\necho "soft=$(ulimit -S -c)"\necho "hard=$(ulimit -H -c)"\n', { mode: 0o755 });
      // Started from a shell that allows core files as far as its hard limit does.
      const r = runSync('sh', ['-c', 'ulimit -S -c "$(ulimit -H -c)" 2>/dev/null; exec "$0"', path.join(dir, 'shear-pool')], { encoding: 'utf8', env: { PATH: process.env.PATH } });
      assert.equal(r.status, 0, r.stderr);
      assert.match(r.stdout, /^soft=0$/m);
      assert.match(r.stdout, /^hard=0$/m);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('the TLS front holds more miners than the pool\'s port does, so the port\'s own rules for a full port run', async () => {
    const { MAX_SOCKETS, SERVE_BUDGET, SHARE_WIRE } = await import('../src/shear_fair.js');
    // The port's room as startStratum takes it by default (shear_login.js maxSockets).
    const room = Math.floor(SERVE_BUDGET / SHARE_WIRE);
    assert.equal(room, MAX_SOCKETS);
    const conf = read('pool/deploy/nginx-stratum-tls.conf');
    // The stream file cannot hold them (it is read inside stream {}): its header names them for
    // nginx.conf, commented.
    const wc = conf.match(/^#\s+worker_connections (\d+);/m);
    const nofile = conf.match(/^#\s+worker_rlimit_nofile (\d+);/m);
    assert.ok(wc && nofile, 'the header names worker_connections and worker_rlimit_nofile');
    assert.doesNotMatch(conf, /^\s*(worker_connections|worker_rlimit_nofile|events)\b/m, 'not as live lines of the stream file');
    // Each miner holds two of a worker's connections (the miner's own and the one to the pool).
    // The front holds the whole room, one more address's limit past it (the connection that
    // finds the port full), and room for the sites the same nginx serves.
    const per = Number(conf.match(/^\s+limit_conn shear_stratum_ip (\d+);$/m)[1]);
    const need = 2 * (room + per) + 1024;
    assert.ok(Number(wc[1]) >= need, `worker_connections ${wc[1]} < ${need}`);
    assert.ok(Number(nofile[1]) >= Number(wc[1]), `worker_rlimit_nofile ${nofile[1]} < worker_connections ${wc[1]}`);
    assert.match(conf, new RegExp(`\\b${room} connections\\b`), 'the header names the port\'s room');
    // The pack's README tells the owner the same lines.
    const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
    assert.ok(txt.includes(`worker_connections ${wc[1]};`), 'README.txt: worker_connections');
    assert.ok(txt.includes(`worker_rlimit_nofile ${nofile[1]};`), 'README.txt: worker_rlimit_nofile');
  });

  it('the pack README says that with the PROXY setting any process on the machine can name any address', () => {
    const txt = read('pool/pack/README.txt').replace(/\s+/g, ' ');
    assert.match(txt, /any process on the machine that connects to it could name any address, or send a header with none/);
  });

  it('the explorer limit counts an IPv6 viewer by its /48, as the stratum front counts a miner', () => {
    const cache = read('deploy/nginx-shear-stats-cache.conf');
    const key = (vars) => mapValue(cache, 'shear_explorer_key', { proxy_protocol_addr: '', binary_remote_addr: '', ...vars });
    // A direct connection: the first 6 bytes of a 16-byte address, an IPv4 address whole.
    const site = [0x2001, 0xdb8, 0xaaaa];
    const direct = (words) => key({ binary_remote_addr: v6bytes(words) });
    assert.equal(direct([...site, 1, 0, 0, 0, 1]), direct([...site, 0xffff, 2, 3, 4, 5]));
    assert.notEqual(direct([...site, 0, 0, 0, 0, 1]), direct([0x2001, 0xdb8, 0xaaab, 0, 0, 0, 0, 1]));
    assert.notEqual(key({ binary_remote_addr: '\xc0\x00\x02\x04' }), key({ binary_remote_addr: '\xc0\x00\x02\x05' }));
    // Behind the edge: the PROXY header's address, as nginx writes it, in each of its forms.
    const proxied = (words) => key({ proxy_protocol_addr: ntop6(words), binary_remote_addr: '\x7f\x00\x00\x01' });
    for (const prefix of [site, [0x2001, 0xdb8, 0], [0x2001, 0, 0], [0x2001, 0xdb8, 0x10]]) {
      const keys = new Set();
      for (const tail of [[0, 0, 0, 0, 1], [1, 0, 0, 0, 1], [0, 0, 0, 0, 0], [0xffff, 2, 3, 4, 5], [0, 7, 0, 0, 0], [5, 0, 0, 6, 0]]) keys.add(proxied([...prefix, ...tail]));
      assert.equal(keys.size, 1, `${ntop6([...prefix, 0, 0, 0, 0, 0])}/48: ${[...keys].join(' ')}`);
      const other = [...prefix];
      other[2] ^= 1;
      assert.ok(!keys.has(proxied([...other, 0, 0, 0, 0, 1])), `${ntop6([...other, 0, 0, 0, 0, 0])}/48 is another viewer`);
    }
    // An IPv4 viewer behind the edge is its own address, and is not counted with the edge.
    const v4 = (ip) => key({ proxy_protocol_addr: ip, binary_remote_addr: '\x7f\x00\x00\x01' });
    assert.equal(v4('192.0.2.4'), '192.0.2.4');
    assert.notEqual(v4('192.0.2.4'), v4('192.0.2.5'));
    assert.notEqual(v4('198.51.100.7'), key({ binary_remote_addr: '\x7f\x00\x00\x01' }));
  });
});
