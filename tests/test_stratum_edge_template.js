// The stream edge in front of the mainnet pool and wallet port (deploy/nginx-stratum-edge.conf),
// as the live edge runs it. Port 3334 takes miners both ways: a TLS ClientHello goes to a local
// TLS terminator on 127.0.0.1:3335 (TLS 1.2 and 1.3, the pool's certificate), which passes the
// plain stream to the pool on 127.0.0.1:3333; anything else goes straight to 127.0.0.1:3333. A
// wallet's link on public 443 (no TLS) reaches the mainnet Sentinel's wallet port.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { NETWORKS } from '../sentinel/src/config.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const conf = readFileSync(join(ROOT, 'deploy/nginx-stratum-edge.conf'), 'utf8');
// The text of the server block that listens on `listen`, from its `server {` to its closing brace.
function serverOn(listen) {
  const at = conf.indexOf(`listen ${listen}`);
  assert.ok(at > 0, `a server listens on ${listen}`);
  const start = conf.lastIndexOf('server {', at);
  const end = conf.indexOf('\n    }', at);
  return conf.slice(start, end);
}
const squash = (s) => s.replace(/\s+/g, ' ');

test('port 3334 sends a TLS ClientHello to the terminator on 3335 and anything else to the pool', () => {
  assert.match(squash(conf), /map \$ssl_preread_protocol \$shear_3334_upstream \{ "" 127\.0\.0\.1:3333; default 127\.0\.0\.1:3335; \}/);
  const edge = squash(serverOn('3334;'));
  assert.match(edge, /listen \[::\]:3334;/);
  assert.match(edge, /ssl_preread on;/);
  assert.match(edge, /proxy_pass \$shear_3334_upstream;/);
  assert.match(edge, /limit_conn edge_per_client 128;/);
  assert.doesNotMatch(edge, /proxy_protocol on/, 'the pool reads no PROXY header');
});

test('the terminator on 3335 ends TLS 1.2 and 1.3 and passes the plain stream to the pool', () => {
  const tls = squash(serverOn('127.0.0.1:3335 ssl;'));
  assert.match(tls, /ssl_protocols TLSv1\.2 TLSv1\.3;/);
  assert.match(tls, /ssl_certificate \/etc\/letsencrypt\/live\/shear\.digital\/fullchain\.pem;/);
  assert.match(tls, /proxy_pass 127\.0\.0\.1:3333;/);
});

test('the template says what 3334 is, and the wallet route reaches the mainnet wallet port', () => {
  assert.doesNotMatch(conf, /Cleartext stratum is on :3334\./);
  const wallet = squash(serverOn('127.0.0.1:30614 proxy_protocol;'));
  assert.match(wallet, new RegExp(`proxy_pass 127\\.0\\.0\\.1:${NETWORKS.mainnet.walletPort};`));
});
