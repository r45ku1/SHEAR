// The encoding of what two nodes say to each other (crypto/qr/wire.js): strict, one form for
// each value, and bounded, so that what a peer sends is either a value this node would have
// written itself or is refused before anything looks at it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';

import { wireEncode, wireDecode, wireSize, WIRE } from './qr/wire.js';

const round = (v) => wireDecode(wireEncode(v));

test('every value a message is made of goes over and comes back the same', () => {
  const values = [
    null, true, false, 0, 1, 255, 65536, Number.MAX_SAFE_INTEGER,
    0n, 1n, 255n, 256n, 2n ** 64n, 2n ** 255n - 19n, 2n ** 256n - 1n,
    Buffer.alloc(0), Buffer.from('abc'), randomBytes(4873),
    [], [1, [2, [3]]], {}, { a: 1 }, { header: randomBytes(128), list: [randomBytes(48), 7n], inner: { deep: [null, true] } },
  ];
  for (const v of values) assert.deepEqual(round(v), v);
  // Its size is known without making it.
  for (const v of values) assert.equal(wireSize(v), wireEncode(v).length);
  assert.throws(() => wireSize(undefined), /^Error: qr_wire_value$/);
  // A number and a whole number of any size are told apart, as the node tells them apart.
  assert.equal(typeof round(5), 'number');
  assert.equal(typeof round(5n), 'bigint');
  // A record's keys are written in one order whatever order they were set in.
  assert.ok(wireEncode({ b: 1, a: 2 }).equals(wireEncode({ a: 2, b: 1 })));
  // What comes back shares nothing with what was sent.
  const frame = wireEncode({ bytes: Buffer.from('shared?') });
  const kept = Buffer.from(frame);
  const back = wireDecode(frame);
  back.bytes[0] ^= 1;
  assert.ok(frame.equals(kept));
});

test('a value that has no encoding is not written', () => {
  for (const v of [undefined, 1.5, -1, -1n, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1, 2n ** 256n, 'text', new Map(), new Set(), () => 1, Symbol('s'), new Date(0), new Uint8Array(2)]) {
    assert.throws(() => wireEncode(v), /^Error: qr_wire_value$/, String(v));
    assert.throws(() => wireEncode({ a: [v] }), /^Error: qr_wire_value$/);
  }
  for (const key of ['', 'a b', 'ä', 'x'.repeat(33), '__proto__', 'a-b']) assert.throws(() => wireEncode({ [key]: 1 }), /^Error: qr_wire_value$/, key);
  // Nesting has an end.
  let deep = 1;
  for (let i = 0; i < WIRE.maxDepth; i++) deep = [deep];
  assert.deepEqual(round(deep), deep);
  assert.throws(() => wireEncode([deep]), /^Error: qr_wire_value$/);
  const loop = [];
  loop.push(loop);
  assert.throws(() => wireEncode(loop), /^Error: qr_wire_value$/);
});

test('bytes that are not the one encoding of a value are refused', () => {
  const refused = (bytes, why) => assert.throws(() => wireDecode(bytes), /^Error: qr_wire$/, why);
  refused(Buffer.alloc(0), 'nothing');
  refused('00', 'not bytes');
  refused(Buffer.from([0xff]), 'unknown tag');
  refused(Buffer.concat([wireEncode(1), Buffer.from([0])]), 'bytes after the value');
  const whole = wireEncode({ a: [1n, Buffer.from('xyz')], b: null });
  for (let cut = 0; cut < whole.length; cut++) refused(whole.subarray(0, cut), `cut at ${cut}`);
  // A number above what a number holds exactly; a whole number with a leading zero byte, or
  // longer than 32 bytes.
  refused(Buffer.from([0x03, 0, 0x20, 0, 0, 0, 0, 0, 0]), 'number too large');
  refused(Buffer.from([0x04, 2, 0, 1]), 'leading zero');
  refused(Buffer.from([0x04, 33, ...Buffer.alloc(33, 1)]), 'whole number too long');
  // Keys out of order, twice, or not a name.
  const rec = (...pairs) => Buffer.concat([Buffer.from([0x07, pairs.length]), ...pairs.map(([k, v]) => Buffer.concat([Buffer.from([k.length]), Buffer.from(k, 'latin1'), wireEncode(v)]))]);
  assert.deepEqual(wireDecode(rec(['a', 1], ['b', 2])), { a: 1, b: 2 });
  refused(rec(['b', 1], ['a', 2]), 'keys out of order');
  refused(rec(['a', 1], ['a', 2]), 'a key twice');
  refused(rec(['a b', 1]), 'a key that is no name');
  refused(rec(['', 1]), 'an empty key');
  // A length that says more than is there costs nothing: no room is made for it.
  refused(Buffer.from([0x05, 0xff, 0xff, 0xff, 0xff]), 'bytes that are not there');
  refused(Buffer.from([0x06, 0xff, 0xff, 0xff, 0xff]), 'a list that is not there');
  // Nesting deeper than the bound, and more values than the bound.
  let nested = Buffer.from([0x00]);
  for (let i = 0; i <= WIRE.maxDepth; i++) nested = Buffer.concat([Buffer.from([0x06, 0, 0, 0, 1]), nested]);
  refused(nested, 'too deep');
  assert.throws(() => wireDecode(wireEncode(Array.from({ length: 50 }, () => 1)), { maxValues: 50 }), /^Error: qr_wire$/);
  assert.equal(wireDecode(wireEncode(Array.from({ length: 49 }, () => 1)), { maxValues: 50 }).length, 49);
  // Random bytes never throw anything but the one refusal.
  for (let i = 0; i < 2000; i++) {
    const junk = randomBytes(1 + (i % 64));
    try {
      wireEncode(wireDecode(junk));
    } catch (e) {
      assert.equal(e.message, 'qr_wire');
    }
  }
});

test('what decodes, encodes back to the very bytes it came from', () => {
  // So no two byte strings are the same message.
  for (let i = 0; i < 3000; i++) {
    const junk = randomBytes(1 + (i % 40));
    junk[0] = i % 8;
    let v;
    try {
      v = wireDecode(junk);
    } catch {
      continue;
    }
    assert.ok(wireEncode(v).equals(junk));
  }
});
