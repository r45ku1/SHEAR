/**
 * Pins docs/testing/known-environment-reds.md. A row there is a machine
 * failure: a gitignored input is absent. It is not a product bug.
 */
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const REL = 'docs/testing/known-environment-reds.md';

function section(text, heading) {
  const marker = `\n## ${heading}\n`;
  const start = text.indexOf(marker);
  assert.ok(start >= 0, `missing section ${heading}`);
  const body = text.slice(start + marker.length);
  const next = body.indexOf('\n## ');
  return next < 0 ? body : body.slice(0, next);
}

describe('known environment reds', () => {
  it('records the absent gitignored android arm64 library', () => {
    const text = fs.readFileSync(path.join(root, REL), 'utf8');
    const body = section(text, 'crypto/android_arm64_libs.test.js');
    assert.match(body, /wallet\/android\/app\/src\/main\/jniLibs\/arm64-v8a\/libshear_admit\.so/);
    assert.match(body, /gitignored/);
    assert.match(body, /libshear_admit\.so is gitignored\. android-admit CI builds it with NDK r27c\./);
    assert.match(body, /not a product bug/);
  });

  it('records the offline node pack smoke', () => {
    const text = fs.readFileSync(path.join(root, REL), 'utf8');
    const body = section(text, 'node/tests/test_node_pack_smoke.js');
    assert.match(body, /SHEAR_NODE_OFFLINE=1/);
    assert.match(body, /missing node-v24\.22\.2-linux-x64\.tar\.xz in the runtime cache and SHEAR_NODE_OFFLINE=1/);
    assert.match(body, /node_modules is missing and SHEAR_NODE_OFFLINE=1/);
    assert.match(body, /not a product bug/);
  });
});
