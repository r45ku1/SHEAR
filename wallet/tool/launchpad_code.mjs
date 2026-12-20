// The token launchpad's code hash and vortice key (R167; R09 section 2.7, C-954): the SHA-384
// hash of the launchpad's code as the wallet ships it, and the vort1 key that names it. Writes
// wallet/lib/qr/qr_launchpad_code.dart; with --check, writes nothing and exits 1 when that file
// is not what the code makes (wallet/test/qr_launchpad_code_test.dart makes the same hash in Dart).
//
// The hash: H(vortCode, id length || id || for each file below, in this order: u16le path
// length || path || u32le length || content), each file's CRLF read as LF so a Windows checkout
// gives the same hash. Run from the repository: node wallet/tool/launchpad_code.mjs [--check]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { H } from '../../crypto/qr/suite.js';
import { bech32mEncode } from '../../crypto/qr/bech32m.js';

export const LAUNCHPAD_PROGRAM = 'shear-token-launchpad-v1';
// The launchpad's code: its Rust core, the word list it reads, its binding and its tab.
export const LAUNCHPAD_FILES = Object.freeze([
  'crypto/native/qr/wallet/src/launchpad.rs',
  'crypto/qr/creator_words.txt',
  'wallet/lib/qr/qr_launchpad.dart',
  'wallet/lib/qr/qr_launchpad_panel.dart',
]);

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const OUT = path.join(ROOT, 'wallet/lib/qr/qr_launchpad_code.dart');

const lf = (b) => Buffer.from(b.toString('latin1').replace(/\r\n/g, '\n'), 'latin1');

export function launchpadCodeHash(root = ROOT) {
  const id = Buffer.from(LAUNCHPAD_PROGRAM, 'ascii');
  const parts = [Buffer.from([id.length]), id];
  for (const f of LAUNCHPAD_FILES) {
    const p = Buffer.from(f, 'utf8');
    const content = lf(fs.readFileSync(path.join(root, f)));
    const pl = Buffer.alloc(2);
    pl.writeUInt16LE(p.length);
    const cl = Buffer.alloc(4);
    cl.writeUInt32LE(content.length);
    parts.push(pl, p, cl, content);
  }
  return H('vortCode', Buffer.concat(parts));
}

export function launchpadKey(hash) {
  const id = Buffer.from(LAUNCHPAD_PROGRAM, 'ascii');
  return bech32mEncode('vort', Buffer.concat([Buffer.from([1, id.length]), id, hash]));
}

export function launchpadCodeDart(root = ROOT) {
  const hash = launchpadCodeHash(root);
  return `// Made by wallet/tool/launchpad_code.mjs from the launchpad's code; do not edit by hand.
// test/qr_launchpad_code_test.dart fails when it is not the hash of the files below.
// (R167; docs/qr/R09-QUILL-TOKEN-SPEC.md section 2.7.)

/// The launchpad's program id.
const String kQrLaunchpadProgram = '${LAUNCHPAD_PROGRAM}';

/// The files that make the launchpad's code, in the order they are hashed.
const List<String> kQrLaunchpadFiles = [
${LAUNCHPAD_FILES.map((f) => `  '${f}',`).join('\n')}
];

/// The SHA-384 hash of that code as this wallet ships it.
const String kQrLaunchpadCodeHash = '${hash.toString('hex')}';

/// The vortice key that adds the launchpad to this build of the wallet.
const String kQrLaunchpadKey = '${launchpadKey(hash)}';
`;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const want = launchpadCodeDart();
  if (process.argv.includes('--check')) {
    const have = fs.existsSync(OUT) ? fs.readFileSync(OUT, 'utf8').replace(/\r\n/g, '\n') : '';
    if (have !== want) {
      console.error('wallet/lib/qr/qr_launchpad_code.dart is stale: run node wallet/tool/launchpad_code.mjs');
      process.exit(1);
    }
    console.log('launchpad code hash up to date');
  } else {
    fs.writeFileSync(OUT, want);
    console.log(`wrote wallet/lib/qr/qr_launchpad_code.dart (${launchpadKey(launchpadCodeHash())})`);
  }
}
