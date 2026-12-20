// The Windows addons link N-API from node.exe through an import library that dlltool builds from
// crypto/native/win_node_import.def (crypto/native/Makefile). A name the C sources call but the
// .def lacks leaves the link with an undefined reference, so the Windows node pack cannot be
// built (W2: ten names were missing since R04). Plain text: no native build.
//
// Every addon that links that library is read: the two in crypto/native and the HQC addon in
// crypto/native/qr/hqc, which the Sentinel pack links against the same library
// (sentinel/pack/build_windows.sh). The first Windows Sentinel build (C-1165) stopped on two
// names only that addon calls, which this test did not read.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const nativeDir = path.join(root, 'crypto', 'native');

/** Every napi_* function the C source calls, comments and strings left out. */
function napiCalls(text) {
  const code = text
    .replace(/\/\*[\s\S]*?\*\//g, ' ')
    .replace(/\/\/[^\n]*/g, ' ')
    .replace(/"(?:[^"\\\n]|\\.)*"/g, '""');
  return [...code.matchAll(/\b(napi_[a-z0-9_]+)\s*\(/g)].map((m) => m[1]);
}

function defNames() {
  const lines = fs.readFileSync(path.join(nativeDir, 'win_node_import.def'), 'utf8').split(/\r?\n/);
  assert.equal(lines[0].trim(), 'EXPORTS', 'the .def opens with EXPORTS');
  return lines.slice(1).map((l) => l.trim()).filter(Boolean);
}

describe('Windows node import library', () => {
  it('lists every N-API function the native C sources call', () => {
    // [folder, the sources that must be among those read]
    const folders = [
      [nativeDir, ['shearhash.c', 'admit_napi.c']],
      [path.join(nativeDir, 'qr', 'hqc'), ['hqc_napi.c']],
    ];
    const listed = new Set(defNames());
    const missing = [];
    for (const [dir, must] of folders) {
      const sources = fs.readdirSync(dir).filter((n) => n.endsWith('.c')).sort();
      for (const name of must) assert.ok(sources.includes(name), `${name} is read: ${sources}`);
      let used = 0;
      for (const name of sources) {
        const calls = new Set(napiCalls(fs.readFileSync(path.join(dir, name), 'utf8')));
        used += calls.size;
        for (const fn of [...calls].sort()) if (!listed.has(fn)) missing.push(`${name}: ${fn}`);
      }
      assert.ok(used > 0, `the sources in ${path.relative(root, dir)} call N-API`);
    }
    assert.deepEqual(missing, [], 'every napi_* call is exported by win_node_import.def');
  });

  it('no other addon source in the tree calls N-API unread', () => {
    // A new addon folder must be added to the list above, or its names can go missing again.
    const read = new Set([nativeDir, path.join(nativeDir, 'qr', 'hqc')]);
    const skip = new Set(['node_modules', 'target', 'build', '.git', 'vendor', 'randomx']);
    const unread = [];
    const walk = (dir) => {
      for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
        if (e.isDirectory()) {
          if (!skip.has(e.name)) walk(path.join(dir, e.name));
        } else if (e.name.endsWith('.c') && !read.has(dir)) {
          if (napiCalls(fs.readFileSync(path.join(dir, e.name), 'utf8')).length > 0) unread.push(path.relative(root, path.join(dir, e.name)));
        }
      }
    };
    walk(nativeDir);
    assert.deepEqual(unread, [], 'every C source that calls N-API is in a folder this test reads');
  });

  it('lists each name once, in order, and only N-API names', () => {
    const names = defNames();
    assert.deepEqual(names.filter((n) => !/^napi_[a-z0-9_]+$/.test(n)), [], 'only napi_* names');
    assert.deepEqual(names, [...new Set(names)].sort(), 'sorted, no name twice');
  });
});
