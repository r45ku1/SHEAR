// The miner page (/miner/<tag>): one sentence and the way back to the pool, the same for every
// address, and no figure of a name (Owner ruling FS-8). Both nginx site templates serve the
// page at /miner/<tag>.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pageVm } from './support/page_vm.mjs';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');

test('both nginx site templates serve the miner page at /miner/<tag>', () => {
  for (const rel of ['deploy/nginx-pool.shear.digital.conf', 'pool/deploy/nginx-mypool.site.conf']) {
    const conf = read(rel);
    const at = conf.match(/\n\s*location \/miner\/ \{([^}]*)\}/);
    assert.ok(at, `${rel} has a /miner/ location`);
    assert.match(at[1], /try_files \/miner\.html =404;/, rel);
    assert.match(at[1], /add_header Cache-Control "no-store";/, rel);
    assert.match(at[1], /add_header Strict-Transport-Security "max-age=31536000" always;/, rel);
    // A plain prefix: a regex location (an address-shaped tag is refused) still comes first.
    assert.doesNotMatch(conf, /location \^~ \/miner\//, rel);
  }
  assert.equal(read('deploy/nginx-shear-stats-cache.conf').includes('/api/miners/'), false);
});
