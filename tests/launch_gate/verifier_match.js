// Do the Shear Sentinel node and the pool resolve the same proof verifier program, byte for byte?
//
// Each program is asked the way it asks itself, by its own exported lookup. The Sentinel: its
// settings as its command line (and config file) give them, read by its own sentinelConfig, then
// verifierOf (sentinel/src/sentinel.js, what startSentinel runs). The pool: verifierBin
// (pool/src/shear_boot.js, what its boot runs), from SHEAR_QR_VERIFIER. Both keep one rule
// (sentinel/src/verifier_place.js); this asks each, so a program that left it would show here.
//
// The tree pins the source of the verifier (crypto/native/qr/binius-spend/fetch-binius64.sh) but
// no hash of the built program; LAUNCH_GATE_VERIFIER_SHA256, when set, is the hash both must be.
//
// As a program (the launch gate's verifier stage):
//   node tests/launch_gate/verifier_match.js [Sentinel settings ...]
// reads the pool's from the environment, prints what each resolves, and ends 0 only on a match.
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, realpathSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { sentinelConfig } from '../../sentinel/src/config.js';
import { verifierOf } from '../../sentinel/src/sentinel.js';
import { verifierBin } from '../../pool/src/shear_boot.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

// The program the pool runs, from its environment: its path, or null.
export function poolVerifier(env = process.env, exists = existsSync) {
  return verifierBin({ env, exists });
}

// The program the Sentinel runs, from its settings: its path, or null.
export function sentinelVerifier(argv = [], { env = process.env, exists = existsSync } = {}) {
  return verifierOf(sentinelConfig(argv, { env }), exists);
}

const sha256 = (file) => createHash('sha256').update(readFileSync(file)).digest('hex');

// { ok, sentinel: { path, sha256 }, pool: { path, sha256 }, pin, faults: [] }
export function verifierMatch({ sentinelArgs = [], env = process.env, pin = env.LAUNCH_GATE_VERIFIER_SHA256 || null } = {}) {
  const faults = [];
  const side = (path, who) => {
    if (path === null || !existsSync(path)) {
      faults.push(`the ${who} finds no verifier program`);
      return { path, sha256: null };
    }
    return { path: realpathSync(path), sha256: sha256(path) };
  };
  const sentinel = side(sentinelVerifier(sentinelArgs, { env }), 'Sentinel');
  const pool = side(poolVerifier(env), 'pool');
  if (sentinel.sha256 !== null && pool.sha256 !== null && sentinel.sha256 !== pool.sha256) {
    faults.push(`the Sentinel's verifier (sha256 ${sentinel.sha256}) is not the pool's (sha256 ${pool.sha256})`);
  }
  if (pin !== null) {
    if (!/^[0-9a-f]{64}$/.test(pin)) faults.push('LAUNCH_GATE_VERIFIER_SHA256 is not 64 hex digits');
    for (const [who, s] of [['Sentinel', sentinel], ['pool', pool]]) {
      if (s.sha256 !== null && s.sha256 !== pin) faults.push(`the ${who}'s verifier is not the pinned build (${pin})`);
    }
  }
  return { ok: faults.length === 0, sentinel, pool, pin, faults };
}

// A place as a log may show it: inside the tree, its path there; else only the program's name
// (a log names no folder of the machine).
export function shown(path) {
  if (path === null) return 'none';
  const root = realpathSync(ROOT);
  return path.startsWith(`${root}/`) ? path.slice(root.length + 1) : `${basename(path)} (outside the tree)`;
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const r = verifierMatch({ sentinelArgs: process.argv.slice(2) });
  console.log(`Sentinel verifier: ${shown(r.sentinel.path)} sha256 ${r.sentinel.sha256 ?? '-'}`);
  console.log(`pool verifier:     ${shown(r.pool.path)} sha256 ${r.pool.sha256 ?? '-'}`);
  console.log(`pinned sha256:     ${r.pin ?? 'none in the tree; LAUNCH_GATE_VERIFIER_SHA256 not set'}`);
  for (const f of r.faults) console.log(`fault: ${f}`);
  console.log(r.ok ? 'VERIFIER_MATCH' : 'VERIFIER_MISMATCH');
  process.exitCode = r.ok ? 0 : 1;
}
