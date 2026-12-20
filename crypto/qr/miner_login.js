// Quantum-resistant coin rules: miner login (whitepaper section 8). A miner connects to a pool
// using only a worker name. No wallet address, key or signature is sent at login, so a pool
// never learns which wallet a miner is; the miner is paid by private claims (dins.js), not by
// anything the pool holds. This replaces the address-and-signature login of QR-DESIGN section 9.
export const WORKER_NAME_MAX = 32;
const WORKER_NAME = /^[A-Za-z0-9_-]+$/;
// The human-readable prefixes of Shear wallet names (rest-frame identity, Silent ID, chain
// destination): a worker name that starts with one is an address, whatever follows.
const ADDRESS_PREFIX = /^(shear1|she1|ssa1)/i;
// 32 hex characters are 16 bytes: key material, not a name.
const KEY_LIKE = /^[0-9a-fA-F]{32}$/;

// The login message a pool accepts: an object with the one field `worker`.
// Returns { ok: true, worker } or { ok: false, reason }.
export function parseMinerLogin(msg) {
  const fail = (reason) => ({ ok: false, reason });
  if (msg === null || typeof msg !== 'object' || Array.isArray(msg)) return fail('login_shape');
  const { worker } = msg;
  if (typeof worker !== 'string' || worker.length < 1 || worker.length > WORKER_NAME_MAX || !WORKER_NAME.test(worker)) return fail('login_worker');
  if (Object.keys(msg).length !== 1) return fail('login_extra_field');
  if (ADDRESS_PREFIX.test(worker)) return fail('login_worker_is_address');
  if (KEY_LIKE.test(worker)) return fail('login_worker_is_key');
  return { ok: true, worker };
}
