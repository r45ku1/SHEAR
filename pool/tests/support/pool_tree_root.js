// The root of the pool's own tree, for the tests of the pool's root files (its README, its
// package.json, its licence record, the build scripts of its tree).
//
// In the pool's own tree (pool/tree/make_tree.py) those files are at the root, and this gives
// that root. In the whole repository the root holds the node release's files of the same names
// and the pool's are under pool/tree/root: there this puts the pool's tree together once in a
// temporary folder, from the working files and by the same three rules as the script (the pool
// folder whole, the files TREE.json names, the pool's root files on top), and gives that. So a
// test of the pool's root files checks the pool's files in both, and no test is left out of
// either. (Whether the script itself makes the right tree from a commit is
// test_pool_tree.js's to say; this is no stand-in for it.)
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const at = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const own = join(at, 'pool/tree/root');
let made = null;

export function poolTreeRoot() {
  if (!existsSync(own)) return at;
  if (made !== null) return made;
  const out = mkdtempSync(join(tmpdir(), 'shear-pool-tree-'));
  process.on('exit', () => rmSync(out, { recursive: true, force: true }));
  const plan = JSON.parse(readFileSync(join(at, 'pool/tree/TREE.json'), 'utf8'));
  cpSync(join(at, 'pool'), join(out, 'pool'), { recursive: true, filter: (src) => src !== own && !src.startsWith(own + sep) });
  for (const path of plan.paths) {
    mkdirSync(dirname(join(out, path)), { recursive: true });
    cpSync(join(at, path), join(out, path));
  }
  cpSync(own, out, { recursive: true });
  made = out;
  return out;
}
