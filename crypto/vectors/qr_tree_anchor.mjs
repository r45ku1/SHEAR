// The shared vector of a note's path under an anchor (docs/qr/QR-DESIGN.md, sections 4 and 5):
// the root and the 40 siblings of a leaf in the note tree as it was at an earlier size, made by
// the chain's own tree. A spend proves its notes under an anchor, which is the tree some blocks
// back, so the wallet must give the path at that size and not at the tip.
// wallet/test/qr_tree_anchor_test.dart checks the wallet makes the same bytes.
// Run it to write the file again after a rule change: node crypto/vectors/qr_tree_anchor.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { H } from '../qr/suite.js';
import { NoteTree } from '../qr/tree.js';

const hex = (b) => Buffer.from(b).toString('hex');

export function qrTreeAnchorVectors() {
  const tree = new NoteTree();
  const leaves = [];
  for (let i = 0; i < 45; i++) {
    const cm = H('cm', Buffer.from(Array.from({ length: 184 }, (_, k) => (i * 31 + 7 * k) & 0xff)));
    leaves.push(hex(cm));
    tree.append(cm);
  }
  // Sizes that leave the right subtree empty, part filled and full at several levels.
  const cases = [];
  for (const size of [1, 2, 3, 5, 8, 13, 16, 21, 32, 33, 40, 45]) {
    for (const index of [0, 1, 4, 7, 12, 17, 31, 32, 44]) {
      if (index >= size) continue;
      cases.push({ size, index, root: hex(tree.rootAt(size)), siblings: tree.pathAt(index, size).map(hex) });
    }
  }
  return { leaves, marked: [0, 1, 4, 7, 12, 17, 31, 32, 44], cases };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const out = path.join(path.dirname(fileURLToPath(import.meta.url)), 'qr_tree_anchor.json');
  fs.writeFileSync(out, `${JSON.stringify(qrTreeAnchorVectors())}\n`);
  console.log('wrote', path.basename(out));
}
