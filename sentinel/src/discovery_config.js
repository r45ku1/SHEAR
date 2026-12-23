// Shear Sentinel: the settings for how a node finds its peers when the seeds that ship with
// it are not enough, or are gone. On the command line and in the config file, as the rest
// (config.js, which reads these through this file).
//
//   --seed <host:port>      one more seed, of the operator's own choosing (any network): dialled
//                           as the shipped seeds are, while the node has too few peers
//   --addnode <host:port>   the same as --peer: a node always kept dialled
//   --connect <host:port>   these nodes and no others: no seed is dialled, no saved peer, and
//                           the node neither asks for other nodes' addresses nor tells any
//   --proxy <host:port>     a SOCKS5 proxy every dial goes through (Tor's, say); a name, a
//                           .onion address among them, is then given to the proxy as written
//   --no-peer-exchange      ask no peer for other nodes' addresses, tell none, save none
//   --no-announce           do not tell the peers this node dials which port it listens on
import { isIP } from 'node:net';

export const DISCOVERY_FLAGS = Object.freeze({
  '--seed': 'list', '--addnode': 'list', '--connect': 'list', '--proxy': 'value', '--no-peer-exchange': 'flag', '--no-announce': 'flag',
});
export const DISCOVERY_FILE_KEYS = Object.freeze(['seedNodes', 'connect', 'proxy', 'peerExchange', 'announce']);
// The most seeds of its own, and the most nodes for --connect, an operator may name.
export const MAX_OWN_SEEDS = 16;
export const MAX_CONNECT = 8;

const onion = (host) => /\.onion\.?$/i.test(host);

// The config file's keys of this file, checked: bad(text) throws the config error.
export function checkDiscoveryFile(v, bad) {
  for (const k of ['seedNodes', 'connect']) {
    if (v[k] !== undefined && (!Array.isArray(v[k]) || v[k].some((p) => typeof p !== 'string'))) bad(`config file: ${k} is not a list of host:port`);
  }
  if (v.proxy !== undefined && typeof v.proxy !== 'string') bad('config file: proxy is not text');
  for (const k of ['peerExchange', 'announce']) if (v[k] !== undefined && typeof v[k] !== 'boolean') bad(`config file: ${k} is not true or false`);
}

// The settings: { seedNodes, connect, proxy, peerExchange, announce }. peers: the named peers
// (--peer and --addnode together, read by config.js). listen: where the node listens.
export function discoveryConfig({ args, file, network, peers, listen, parseHostPort, bad }) {
  const listOf = (flag, key, what, most) => {
    const out = [];
    for (const text of [...(args[flag] ?? []), ...(args[flag] ? [] : file[key] ?? [])]) {
      const p = parseHostPort(text, what);
      if (p.port === 0) bad(`${what}: "${text}" has no port`);
      if (!out.some((q) => q.host === p.host && q.port === p.port)) out.push(p);
    }
    if (out.length > most) bad(`${what}: more than ${most} named`);
    return out;
  };
  const seedNodes = listOf('--seed', 'seedNodes', 'seed', MAX_OWN_SEEDS);
  const connect = listOf('--connect', 'connect', 'connect', MAX_CONNECT);
  if (connect.length > 0 && seedNodes.length > 0) bad('connect is set together with seed nodes (--seed, or seedNodes in the config file): a node of --connect dials no seed');
  if (connect.length > 0 && peers.length > 0) bad('connect is set together with named peers (--peer, --addnode, or peers in the config file): name every node with --connect');
  const proxyText = args['--proxy'] ?? file.proxy;
  let proxy = null;
  if (proxyText !== undefined) {
    proxy = parseHostPort(proxyText, 'proxy');
    if (proxy.port === 0) bad(`proxy: "${proxyText}" has no port`);
    if (onion(proxy.host)) bad('proxy: give the address of the SOCKS5 proxy itself (127.0.0.1:9050 for Tor on this machine)');
  }
  // A .onion address is reached through a proxy and no other way.
  for (const p of [...peers, ...seedNodes, ...connect]) {
    if (onion(p.host) && proxy === null) bad(`"${p.host}" is a .onion address: it needs --proxy (127.0.0.1:9050 for Tor on this machine)`);
  }
  const exchangeOff = args['--no-peer-exchange'] === true || file.peerExchange === false;
  // A developer chain of one machine exchanges addresses too: its nodes are ports of one address.
  const peerExchange = !exchangeOff && connect.length === 0;
  // The port is told only by a node that can be reached at it: one that listens on more than
  // this machine, or a developer chain. Never by a node behind a proxy, whose own address the
  // proxy is there to keep to itself.
  const loop = listen.host === '::1' || /^127\./.test(listen.host);
  const announce = peerExchange && args['--no-announce'] !== true && file.announce !== false && proxy === null && (network === 'regtest' || (!loop && isIP(listen.host) !== 0));
  return {
    seedNodes: Object.freeze(seedNodes.map((p) => Object.freeze(p))),
    connect: Object.freeze(connect.map((p) => Object.freeze(p))),
    proxy: proxy === null ? null : Object.freeze(proxy),
    peerExchange,
    announce,
  };
}

export const DISCOVERY_USAGE = `  --addnode <host:port>                 the same as --peer
  --seed <host:port>                    one more seed of your own choosing: dialled while this node
                                        has too few peers (may be given more than once)
  --connect <host:port>                 connect to these nodes and no others: no seed, no saved peer,
                                        no peer exchange (may be given more than once)
  --proxy <host:port>                   a SOCKS5 proxy every dial goes through (Tor: 127.0.0.1:9050);
                                        needed for a .onion address
  --no-peer-exchange                    ask no peer for other nodes' addresses, tell none, save none
  --no-announce                         do not tell the peers this node dials which port it listens on
`;
