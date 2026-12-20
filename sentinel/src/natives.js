// The native modules a Shear Sentinel node and ShearK-Miner need: the ShearHash library, for the
// proof of work, and the HQC library, for the key exchange of every link. A program without one
// says so at its start, not at its first connection.
import { hashBackendKind } from '../../crypto/shear_hash.js';
import { hqcAvailable } from '../../crypto/qr/hqc.js';

// What is missing, as a line for the operator, or null when both load.
export function nativesMissing({ hashKind = hashBackendKind(), hqcOk = hqcAvailable() } = {}) {
  if (hashKind !== 'native') return 'the ShearHash library (shearhash.node) is missing or did not load: this program is not complete';
  if (!hqcOk) return 'the HQC library (shearhqc.node) is missing or did not load: this program is not complete';
  return null;
}
