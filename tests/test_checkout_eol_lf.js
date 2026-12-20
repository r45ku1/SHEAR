// Every tracked text file checks out with LF line ends on every platform, unless .gitattributes
// names another ending for it on purpose (the Windows pack's .cmd/.bat scripts; the two wallet
// tests stored with CRLF). Many tests read source files as text and look for "\n" (function
// bodies, pinned lines); a Windows checkout with core.autocrlf=true gave them CRLF and they went
// red there (test_soft_fail's wiring case on the laptop, 3 Dec 2026). The attribute, not the
// developer's git config, decides the ending.
import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function git(args) {
  return execFileSync('git', args, { cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
}

// Paths whose ending is set to something other than LF on purpose.
const OTHER_ENDING = [/^wallet\/test\/merge_start_slice_test\.dart$/,
  /^wallet\/test\/w18_one_source_test\.dart$/];

describe('checkout line endings', () => {
  it('every tracked text file has eol=lf from .gitattributes, unless it is named for another ending', () => {
    // `git ls-files --eol`: index info, worktree info, attributes, path (tab before the path).
    const rows = git(['ls-files', '--eol']).split('\n').filter(Boolean);
    assert.ok(rows.length > 1000, `the tree is listed (${rows.length} rows)`);
    const text = rows
      .map((row) => {
        const [info, file] = row.split('\t');
        return { index: info.split(/\s+/)[0], file };
      })
      .filter((r) => r.index === 'i/lf' || r.index === 'i/crlf' || r.index === 'i/mixed');
    assert.ok(text.length > 1000, `text files are found (${text.length})`);
    const files = text.map((r) => r.file);
    const eol = new Map();
    for (let i = 0; i < files.length; i += 500) {
      const out = git(['check-attr', 'eol', '--', ...files.slice(i, i + 500)]);
      for (const line of out.split('\n').filter(Boolean)) {
        const m = line.match(/^(.*): eol: (\S+)$/);
        if (m) eol.set(m[1], m[2]);
      }
    }
    const wrong = files.filter((f) => !OTHER_ENDING.some((re) => re.test(f)) && eol.get(f) !== 'lf');
    assert.deepEqual(wrong.slice(0, 20), [], `${wrong.length} text files without eol=lf`);
  });

  it('the two wallet tests stored with CRLF are -text, so no renormalize turns them to LF', () => {
    const kept = ['wallet/test/merge_start_slice_test.dart', 'wallet/test/w18_one_source_test.dart'];
    for (const f of kept) {
      assert.match(git(['check-attr', 'text', '--', f]), /: text: unset$/m, `${f} is -text`);
      const row = git(['ls-files', '--eol', '--', f]).split('\n').filter(Boolean);
      assert.equal(row.length, 1, `${f} is tracked`);
      assert.equal(row[0].split(/\s+/)[0], 'i/crlf', `${f} stays CRLF in the index`);
    }
  });
});
