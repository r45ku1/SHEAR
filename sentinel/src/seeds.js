// Shear Sentinel: the seeds (Owner ruling C-1039, PL-1 B). A short list of public nodes ships
// with the node in one file, config/public_hosts.json, the only place their addresses are
// written. A node dials them at start and whenever it has too few peers it dialled itself.
// Nodes do not tell each other of third nodes here (C, a later job before mainnet).
import { isIP } from 'node:net';
import { networkInterfaces } from 'node:os';

import { NETWORKS } from './config.js';

// The networks that have seeds. A developer chain (regtest) has none.
export const SEED_NETWORKS = Object.freeze(['testnet', 'mainnet']);
export const MAX_SEEDS = 16;

// The port a listed host is dialled at on `network`: the one the file names for it ("ports":
// { "testnet": n }), where its nodes listen on another port than a node's default; else the
// network's own port. Every port the host names is checked, whichever network is asked for.
function seedPort(h, i, network) {
  if (h.ports === undefined) return NETWORKS[network].port;
  if (h.ports === null || typeof h.ports !== 'object' || Array.isArray(h.ports)) throw new Error(`public hosts file: host ${i}: ports is not a port for each network`);
  for (const [name, port] of Object.entries(h.ports)) {
    if (!SEED_NETWORKS.includes(name)) throw new Error(`public hosts file: host ${i}: ports names "${name}", which has no seeds`);
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error(`public hosts file: host ${i}: the ${name} port is not a port`);
  }
  return Object.hasOwn(h.ports, network) ? h.ports[network] : NETWORKS[network].port;
}

// The seeds of `network` from the public file's text: [{ host, port }], each an IP address at
// the port its nodes listen on (seedPort). A file that is not what it should be is an error
// that says why.
export function seedsFrom(text, network) {
  if (!SEED_NETWORKS.includes(network)) return [];
  let doc;
  try {
    doc = JSON.parse(text);
  } catch {
    throw new Error('public hosts file: not JSON');
  }
  if (doc === null || typeof doc !== 'object' || !Array.isArray(doc.hosts)) throw new Error('public hosts file: no hosts list');
  if (doc.hosts.length > MAX_SEEDS) throw new Error(`public hosts file: more than ${MAX_SEEDS} hosts`);
  const seen = new Set();
  return doc.hosts.map((h, i) => {
    if (h === null || typeof h !== 'object' || typeof h.address !== 'string') throw new Error(`public hosts file: host ${i} has no address`);
    if (isIP(h.address) === 0) throw new Error(`public hosts file: host ${i}: "${h.address}" is not an IP address`);
    if (seen.has(h.address)) throw new Error(`public hosts file: host ${i} is listed twice`);
    seen.add(h.address);
    return { host: h.address, port: seedPort(h, i, network) };
  });
}

// This machine's own addresses (zone ids dropped), so a seed never dials itself. Where the
// interfaces cannot be read (a service sandbox that allows no netlink socket), only loopback
// counts: the node still starts, and a seed that is this machine costs one refused dial.
export function ownAddresses(read = networkInterfaces) {
  const own = new Set(['127.0.0.1', '::1']);
  let ifaces;
  try {
    ifaces = read();
  } catch {
    return own;
  }
  for (const list of Object.values(ifaces ?? {})) for (const a of list ?? []) own.add(String(a.address).replace(/%.*$/, ''));
  return own;
}

// What to dial now. named: the operator's peers, always kept dialled, wherever they are (a
// second node on this machine is a peer like any other). seeds: dialled only while fewer than
// `want` peers this node dialled are up, and never at this machine's own addresses (`own`),
// so a seed does not dial itself. up: keys ('host:port') of the peers up now.
export function toDial({ named, seeds, up, outbound, want, own }) {
  const have = new Set(up);
  const out = [];
  const add = (p, isSeed) => {
    const key = `${p.host}:${p.port}`;
    if (have.has(key) || (isSeed && own.has(p.host))) return;
    have.add(key);
    out.push(p);
  };
  for (const p of named) add(p, false);
  if (outbound < want) for (const p of seeds) add(p, true);
  return out;
}
