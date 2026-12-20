// A junk line is a hang-up. The socket leaves the live set before the next
// connection is given its serving share. A later login still works.
import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import { devNode } from '../../crypto/qr/dev_kit.js';
import { fairServeBytes } from '../src/shear_fair.js';

test('a junk line is dropped before the next connection is capped', async () => {
  const { startStratum } = await import('../src/shear_login.js');
  const { node } = devNode();
  const stratum = await startStratum({ node, host: '127.0.0.1', port: 0 });
  try {
    const junk = await new Promise((resolve, reject) => {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port, allowHalfOpen: true });
      const timer = setTimeout(() => reject(new Error('junk_fin_timeout')), 4000);
      sock.on('error', () => {});
      sock.on('end', () => {
        clearTimeout(timer);
        resolve(sock);
      });
      sock.on('connect', () => sock.write('not-json\n'));
    });

    const second = await new Promise((resolve) => {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
      const timer = setTimeout(() => resolve({ destroyed: sock.destroyed, sock }), 300);
      sock.on('close', () => {
        clearTimeout(timer);
        resolve({ destroyed: true, sock });
      });
      sock.on('error', () => {});
      sock.on('connect', () => sock.write(Buffer.alloc(fairServeBytes(1), 0x61)));
    });
    assert.equal(second.destroyed, false);

    const third = await new Promise((resolve) => {
      const sock = net.connect({ host: '127.0.0.1', port: stratum.port });
      let buf = '';
      const finish = (out) => {
        sock.destroy();
        resolve(out);
      };
      sock.setTimeout(4000);
      sock.on('timeout', () => finish({ timeout: true, buf }));
      sock.on('data', (chunk) => {
        buf += chunk.toString('utf8');
        if (buf.includes('\n')) finish({ buf });
      });
      sock.on('connect', () => sock.write('{"worker":"rig-b"}\n'));
    });
    assert.equal(third.buf.includes('\n'), true, JSON.stringify(third));
    const line = JSON.parse(third.buf.slice(0, third.buf.indexOf('\n')));
    assert.equal(line.ok, true);
    junk.destroy();
    second.sock.destroy();
  } finally {
    await stratum.close();
  }
});
