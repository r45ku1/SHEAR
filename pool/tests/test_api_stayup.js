import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { hostAddressLines } from '../../tests/host_addresses.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '../..');

describe('pool UI/API cannot vanish on restart', () => {
  it('cgroup-caps the pool so RandomX cannot eat the box', () => {
    const unit = fs.readFileSync(path.join(root, 'deploy/shear-pool.service'), 'utf8');
    assert.match(unit, /MemoryMax=1536M/);
    assert.match(unit, /MemoryHigh=1024M/);
    assert.match(unit, /Restart=always/);
  });

  it('nginx serves last-good /api/stats in 2s if the pool is restarting', () => {
    const cache = fs.readFileSync(path.join(root, 'deploy/nginx-shear-stats-cache.conf'), 'utf8');
    assert.match(cache, /keys_zone=shear_stats/);
    const sites = [
      'deploy/nginx-shear.digital.conf',
      'deploy/nginx-pool.shear.digital.conf',
      'deploy/nginx-explorer.shear.digital.conf',
      'deploy/nginx-mempool.shear.digital.conf',
    ];
    for (const rel of sites) {
      const conf = fs.readFileSync(path.join(root, rel), 'utf8');
      assert.match(conf, /proxy_connect_timeout 1s/, rel);
      assert.match(conf, /proxy_read_timeout 2s/, rel);
      assert.match(conf, /proxy_cache_use_stale/, rel);
    }
    const poolNgx = fs.readFileSync(path.join(root, 'deploy/nginx-pool.shear.digital.conf'), 'utf8');
    assert.match(poolNgx, /location ~\* \^\/miner\/\(she1\|shear1\)/);
    assert.match(poolNgx, /access_log off;/);
    // The pool answers 404 at /fingerprint: no public config proxies it (Owner ruling).
    const mypoolNgx = fs.readFileSync(path.join(root, 'pool/deploy/nginx-mypool.site.conf'), 'utf8');
    for (const [rel, conf] of [['deploy/nginx-pool.shear.digital.conf', poolNgx], ['pool/deploy/nginx-mypool.site.conf', mypoolNgx]]) {
      assert.doesNotMatch(conf, /location\s+(=\s*|\^~\s*|~\*?\s*)?\S*\/fingerprint\b/, `${rel} has no /fingerprint location`);
      assert.doesNotMatch(conf, /\/fingerprint\b/, `${rel} names no /fingerprint route`);
    }
    const poolUnit = fs.readFileSync(path.join(root, 'deploy/shear-pool.service'), 'utf8');
    assert.match(poolUnit, /SHEAR_DATA=\/var\/lib\/shear\/testnet-v13-pool$/m);
    assert.doesNotMatch(poolUnit, /testnet-v4-pool/);
    assert.match(poolUnit, /SHEAR_P2P_IPC=127\.0\.0\.1:30313/);
    assert.doesNotMatch(poolUnit, /SHEAR_P2P_PORT=30303/);
    assert.doesNotMatch(poolUnit, /SHEAR_P2P_BIND=/);
    assert.match(poolUnit, /pool\/src\/main\.js/);
    assert.deepEqual(hostAddressLines(poolUnit), [], 'names hosts by name, never by address');
    const sideUnit = fs.readFileSync(path.join(root, 'deploy/shear-p2p.service'), 'utf8');
    const nodeUnit = fs.readFileSync(path.join(root, 'deploy/shear-node.service'), 'utf8');
    for (const unit of [sideUnit, nodeUnit]) {
      assert.match(unit, /--mode=p2p-sync/);
      assert.match(unit, /SHEAR_P2P_PORT=30303/);
      assert.match(unit, /p2p\.shear\.digital:30303/);
      assert.match(unit, /r2r\.shear\.digital:30303/);
      assert.match(unit, /b2b\.shear\.digital:30303/);
      assert.doesNotMatch(unit, /pool\/src\/main/);
      assert.doesNotMatch(unit, /SHEAR_HTTP=8088/);
      assert.doesNotMatch(unit, /SHEAR_STRATUM=1111/);
      assert.deepEqual(hostAddressLines(unit), [], 'names hosts by name, never by address');
    }
    assert.match(sideUnit, /SHEAR_P2P_IPC=127\.0\.0\.1:30313/);
    assert.match(sideUnit, /SHEAR_DATA=\/var\/lib\/shear\/testnet-v13-p2p$/m);
    const p2pNgx = fs.readFileSync(path.join(root, 'deploy/nginx-p2p.shear.digital.conf'), 'utf8');
    const r2rNgx = fs.readFileSync(path.join(root, 'deploy/nginx-r2r.shear.digital.conf'), 'utf8');
    const b2bNgx = fs.readFileSync(path.join(root, 'deploy/nginx-b2b.shear.digital.conf'), 'utf8');
    assert.match(p2pNgx, /server_name p2p\.shear\.digital;/);
    assert.match(r2rNgx, /server_name r2r\.shear\.digital;/);
    assert.match(b2bNgx, /server_name b2b\.shear\.digital;/);
    for (const ngx of [p2pNgx, r2rNgx, b2bNgx]) {
      assert.match(ngx, /continuum-rpc-18332/);
      assert.match(ngx, /location = \/stats \{ proxy_pass http:\/\/127\.0\.0\.1:18332; \}/);
      assert.match(ngx, /location = \/api\/stats \{ proxy_pass http:\/\/127\.0\.0\.1:18332; \}/);
      assert.match(ngx, /location = \/compactblocks \{ proxy_pass http:\/\/127\.0\.0\.1:18332; \}/);
      assert.match(ngx, /location = \/headers \{ proxy_pass http:\/\/127\.0\.0\.1:18332; \}/);
      assert.match(ngx, /location = \/events \{/);
      assert.match(ngx, /try_files \$uri \$uri\/ \/index\.html;/);
      assert.doesNotMatch(ngx, /proxy_pass http:\/\/127\.0\.0\.1:8088/);
      assert.doesNotMatch(ngx, /pool\.shear\.digital/);
    }
    assert.deepEqual(hostAddressLines(p2pNgx), [], 'names hosts by name, never by address');
    assert.deepEqual(hostAddressLines(r2rNgx), [], 'names hosts by name, never by address');
    assert.deepEqual(hostAddressLines(b2bNgx), [], 'names hosts by name, never by address');
  });
});
