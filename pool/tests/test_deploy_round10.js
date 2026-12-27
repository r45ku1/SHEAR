// The site templates, by the round-10 lanes: a receipt sent to a pickup box (POST
// /api/miner/<tag>/receipts) has a ceiling for all viewers of its own, so readers of the stats
// paths, honest or not, do not turn receipts away while their tokens run out.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');
const SITES = ['deploy/nginx-pool.shear.digital.conf', 'pool/deploy/nginx-mypool.site.conf'];
const RECEIPTS = 'location ~ "^/api/miner/[^/]+/receipts$" {';

test('receipts_ceiling_of_their_own: receipts have their own all-viewer zone, the viewer\'s own limit, and come after the address-shaped tag\'s 404', () => {
  const cache = read('deploy/nginx-shear-stats-cache.conf');
  assert.match(cache, /^limit_req_zone \$server_name zone=shear_all_receipts:1m rate=\d+r\/s;$/m);
  for (const rel of SITES) {
    const conf = read(rel);
    const at = conf.indexOf(RECEIPTS);
    assert.ok(at >= 0, `${rel}: a location for receipts`);
    // (Regex locations are tried in order: the address-shaped tag's 404 is first.)
    assert.ok(conf.indexOf('location ~* "^/(api/)?miner/(she1') < at, `${rel}: after the address-shaped tag's 404`);
    const body = conf.slice(at, conf.indexOf('\n    }', at));
    assert.match(body, /^\s*limit_req zone=shear_view burst=40 nodelay;$/m, rel);
    assert.match(body, /^\s*limit_req zone=shear_all_receipts burst=\d+ nodelay;$/m, rel);
    assert.doesNotMatch(body, /shear_all_view/, `${rel}: not the stats paths' ceiling`);
    assert.match(body, /^\s*limit_req_status 429;$/m, rel);
    assert.match(body, /^\s*access_log off;$/m, rel);
    assert.match(body, /^\s*limit_except GET POST \{ deny all; \}$/m, rel);
    assert.match(body, /proxy_pass http:\/\/127\.0\.0\.1:8088;/, rel);
  }
});
