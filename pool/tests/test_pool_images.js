// The images the pool serves and every pack ships (pool/public). A PNG carries only the chunks
// that show it: no text, no Exif, no provenance record and no private chunk, so no image says
// what made it, who, or when.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '../..');

// The image itself, and the three colour chunks a browser reads to show it right.
export const PNG_KEEP = Object.freeze(['IHDR', 'PLTE', 'tRNS', 'IDAT', 'IEND', 'gAMA', 'sRGB', 'cHRM']);
const SIG = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

function pngs(dir) {
  const out = [];
  for (const e of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    const rel = `${dir}/${e.name}`;
    if (e.isDirectory()) out.push(...pngs(rel));
    else if (/\.png$/i.test(e.name)) out.push(rel);
  }
  return out;
}

// The chunks of a PNG, each { kind, body }, checked for their CRC and for no bytes past IEND.
function chunks(buf, rel) {
  assert.ok(buf.subarray(0, 8).equals(SIG), `${rel}: not a PNG`);
  const out = [];
  let at = 8;
  for (;;) {
    assert.ok(at + 12 <= buf.length, `${rel}: cut short`);
    const n = buf.readUInt32BE(at);
    const kind = buf.subarray(at + 4, at + 8).toString('latin1');
    const body = buf.subarray(at + 8, at + 8 + n);
    assert.equal(zlib.crc32(buf.subarray(at + 4, at + 8 + n)), buf.readUInt32BE(at + 8 + n), `${rel}: ${kind} CRC`);
    out.push({ kind, body });
    at += 12 + n;
    if (kind === 'IEND') break;
  }
  assert.equal(at, buf.length, `${rel}: bytes after IEND`);
  return out;
}

describe('pool images', () => {
  it('every PNG under pool/public carries only the chunks that show it', () => {
    const files = pngs('pool/public');
    assert.ok(files.length >= 5, 'the brand images');
    for (const rel of files) {
      const cs = chunks(fs.readFileSync(path.join(root, rel)), rel);
      for (const { kind } of cs) assert.ok(PNG_KEEP.includes(kind), `${rel} carries a ${kind} chunk`);
      assert.equal(cs[0].kind, 'IHDR', rel);
      assert.ok(cs.some((c) => c.kind === 'IDAT'), rel);
    }
  });

  it('the test knows a provenance or text chunk when it sees one', () => {
    const chunk = (kind, body) => {
      const head = Buffer.alloc(8);
      head.writeUInt32BE(body.length, 0);
      head.write(kind, 4, 'latin1');
      const crc = Buffer.alloc(4);
      crc.writeUInt32BE(zlib.crc32(Buffer.concat([head.subarray(4), body])));
      return Buffer.concat([head, body, crc]);
    };
    const ihdr = Buffer.from([0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0]);
    const idat = zlib.deflateSync(Buffer.from([0, 0]));
    for (const kind of ['tEXt', 'zTXt', 'iTXt', 'eXIf', 'caBX', 'iCCP', 'pHYs']) {
      const png = Buffer.concat([SIG, chunk('IHDR', ihdr), chunk(kind, Buffer.from('x')), chunk('IDAT', idat), chunk('IEND', Buffer.alloc(0))]);
      const kinds = chunks(png, kind).map((c) => c.kind);
      assert.ok(kinds.includes(kind) && !PNG_KEEP.includes(kind), kind);
    }
  });
});
