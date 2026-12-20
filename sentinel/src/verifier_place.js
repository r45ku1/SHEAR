// Where the proof verifier program (shear-qr-binius-spend) is found: one rule, for the Shear
// Sentinel node (sentinel.js, --verifier) and for the pool in front of it (pool/src/shear_boot.js,
// SHEAR_QR_VERIFIER), so the two never check proofs with different programs of one tree.
//
// A program named in the settings is that program, or none: never another in its place. With
// none named, the one beside the Sentinel program (sentinel/bin, where a pack puts it), then the
// one a source tree builds.
import { existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const EXE = process.platform === 'win32' ? '.exe' : '';

// The places looked in when none is named, in order: beside this program (a pack), then where a
// source tree builds it.
export function verifierPlaces(here = HERE, exe = EXE) {
  return [
    join(here, '..', 'bin', `shear-qr-binius-spend${exe}`),
    join(here, '..', '..', 'crypto', 'native', 'qr', 'binius-spend', 'target', 'release', `shear-qr-binius-spend${exe}`),
  ];
}

// named: the program the settings name, or null (or '') for none. exists(path): whether a file
// is there. Gives the path of the program to run, or null when there is none.
export function findVerifier({ named = null, exists = existsSync, here = HERE, exe = EXE } = {}) {
  if (typeof named === 'string' && named !== '') {
    const bin = resolve(named);
    return exists(bin) ? bin : null;
  }
  return verifierPlaces(here, exe).find((p) => exists(p)) ?? null;
}
