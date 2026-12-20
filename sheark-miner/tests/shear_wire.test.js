// The packed miner must not put an address or a view delegation on the login line,
// and the operator surfaces must not describe a payout loop.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '../..');
const read = (rel) => readFileSync(join(repo, rel), 'utf8');

function slice(text, from, to) {
  const start = text.indexOf(from);
  const end = text.indexOf(to, start + from.length);
  assert.ok(start >= 0 && end > start, `${from} .. ${to}`);
  return text.slice(start, end);
}

test('the packed miner login does not send an address or a view delegation', () => {
  const source = read('sheark-miner/src/sheark_miner.c');
  const ident = slice(source, 'static void identity_json', 'static int view_host_loopback');
  assert.equal(ident.includes('"dest"'), false);
  assert.equal(ident.includes('mineBase'), false);
  const login = slice(source, 'static int send_login', 'static int send_stats');
  assert.equal(login.includes('viewDeleg'), false);
  assert.equal(source.includes('is_shear_login'), false);
  assert.equal(source.includes('auto-payout'), false);
});

test('the unit file does not name a public pool or a thread count', () => {
  const unit = read('sheark-miner/sheark-v4-afk.default');
  assert.equal(unit.includes('pool.shear.digital'), false);
  assert.equal(unit.includes('SHEARK_THREADS'), false);
  assert.equal(unit.includes('payout dest'), false);
});
