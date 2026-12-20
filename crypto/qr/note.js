// Quantum-resistant coin rules: keys, notes, nullifiers (docs/qr/QR-DESIGN.md, section 4).
import { H, need32, need48, u64le, u32le } from './suite.js';

// seed -> spend secret sk -> nullifier key nk. A view-only wallet holds nk and cannot spend.
export function spendSecret(seed) {
  return H('sk', need32(seed, 'seed'));
}

export function nullifierKey(sk) {
  return H('nk', need48(sk, 'sk'));
}

export function diversifier(seed, index) {
  return H('div', need32(seed, 'seed'), u32le(index, 'diversifier'));
}

// The owner tag inside a note. Two addresses of one wallet share nk and are unlinkable.
export function ownerTag(nk, d) {
  return H('addr', need48(nk, 'nk'), need48(d, 'd'));
}

// The asset tag is inside the commitment, hidden like the amount.
export function noteCommit({ value, asset, addr, rho, r }) {
  return H('cm', u64le(value, 'value'), need48(asset, 'asset'), need48(addr, 'addr'), need48(rho, 'rho'), need32(r, 'r'));
}

export function nullifier(nk, rho) {
  return H('nf', need48(nk, 'nk'), need48(rho, 'rho'));
}

// rho of output i of a transaction: public, and unique because nullifiers are unique on the chain.
export function outputRho(nf0, nf1, i) {
  if (i !== 0 && i !== 1) throw new Error('qr_output_index');
  return H('rho', need48(nf0, 'nf0'), need48(nf1, 'nf1'), Buffer.from([i]));
}
