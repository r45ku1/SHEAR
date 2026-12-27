// The explorer's and the mempool's sites pass /api/ to the pool's read-only service. A miner's
// paths (/api/miner/<worker name>...) are the pool's own site's alone, where each viewer is
// limited and no line is logged (deploy/nginx-pool.shear.digital.conf). On these two sites they
// are closed. And the unit of the pool, which expects a PROXY line from its TLS
// front, says that the stream edge of this folder sends none.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => readFileSync(join(ROOT, rel), 'utf8');

for (const site of ['deploy/nginx-explorer.shear.digital.conf', 'deploy/nginx-mempool.shear.digital.conf']) {
  test(`${site}: a miner's paths are closed, and no line with a worker name is logged`, () => {
    const conf = read(site);
    const m = conf.match(/^    location \^~ \/api\/miner\/ \{\n([\s\S]*?)^    \}/m);
    assert.notEqual(m, null, 'a location of its own for /api/miner/');
    assert.match(m[1], /^\s+access_log off;$/m);
    assert.match(m[1], /^\s+return 404;$/m);
    assert.doesNotMatch(m[1], /proxy_pass/);
    // Every server of the site has it: the one that passes /api/ to the pool, and the port 80
    // one, whose log would hold the path of a plain http address all the same.
    const servers = conf.split(/^server \{$/m).slice(1);
    assert.ok(servers.length >= 2);
    for (const sv of servers) {
      const own = sv.match(/^    location \^~ \/api\/miner\/ \{\n([\s\S]*?)^    \}/m);
      assert.notEqual(own, null, 'each server closes /api/miner/');
      assert.match(own[1], /^\s+access_log off;$/m);
      assert.match(own[1], /^\s+return 404;$/m);
    }
    // And what is passed to the pool is limited for each viewer and for all together.
    const api = conf.match(/^    location \/api\/ \{\n([\s\S]*?)^    \}/m);
    assert.notEqual(api, null);
    assert.match(api[1], /^\s+limit_req zone=shear_view /m);
    assert.match(api[1], /^\s+limit_req zone=shear_all_view /m);
    // The explorer's paths have the explorer's own, smaller limit: one viewer cannot use up
    // the whole of its budget.
    const ex = [...conf.matchAll(/^    location (?:= )?\/api\/explorer\/\S* \{\n([\s\S]*?)^    \}/gm)].map((x) => x[1]);
    assert.ok(ex.length >= 2, 'the explorer paths have locations of their own');
    for (const b of ex) {
      assert.match(b, /^\s+limit_req zone=shear_(explorer|circulation) /m);
      assert.match(b, /^\s+limit_req zone=shear_all_explorer /m);
      assert.match(b, /^\s+proxy_pass http:\/\/127\.0\.0\.1:8088;$/m);
    }
    assert.ok(ex.some((b) => /zone=shear_explorer /.test(b)), 'a location for every explorer path');
    const zones = read('deploy/nginx-shear-stats-cache.conf');
    assert.match(zones, /^limit_req_zone \S+ zone=shear_view:/m);
    assert.match(zones, /^limit_req_zone \S+ zone=shear_all_view:/m);
  });
}

test('the pool\'s unit expects a PROXY line, the stream edge sends none, and the unit says so', () => {
  const unit = read('deploy/shear-pool.service');
  const edge = read('deploy/nginx-stratum-edge.conf');
  assert.match(unit, /^Environment=SHEAR_STRATUM_PROXY=v1$/m);
  // (Each server of the edge that passes to the pool's port: none sends the line.)
  const toPool = [...edge.matchAll(/server \{[^}]*\}/g)].map((m) => m[0]).filter((b) => /proxy_pass\s+127\.0\.0\.1:3333;/.test(b));
  assert.ok(toPool.length >= 1, 'a server of the edge passes to the pool');
  for (const b of toPool) assert.doesNotMatch(b, /^\s*proxy_protocol on;/m, b.slice(0, 80));
  assert.match(unit, /deploy\/nginx-stratum-edge\.conf is one\) leave it out/);
  assert.match(unit, /^TimeoutStopSec=90$/m);
});
