// A dial through a SOCKS5 proxy (RFC 1928), with no login: the proxy is asked to join this
// node to host:port, and the socket is then the peer's, as if dialled. A name (a .onion
// address, or any other) is given to the proxy as written and is never looked up here, so a
// node behind a proxy asks no name server of its own. Nothing here is trusted: what answers
// at the far end is judged as any peer is (link.js, peer.js).
import net from 'node:net';

export const SOCKS = Object.freeze({ timeoutMs: 60_000, nameMost: 255 });

// The request that asks the proxy to connect to host:port.
export function socksRequest(host, port) {
  if (typeof host !== 'string' || !Number.isInteger(port) || port < 1 || port > 65535) throw new Error('qr_socks_address');
  const end = Buffer.alloc(2);
  end.writeUInt16BE(port);
  if (net.isIPv4(host)) return Buffer.concat([Buffer.from([5, 1, 0, 1]), Buffer.from(host.split('.').map(Number)), end]);
  if (net.isIPv6(host)) {
    // (The proxy reads the address itself: it is sent as a name would be only where it has a
    // form this does not write as 16 bytes.)
    const [head, tail] = host.split('::');
    const left = head ? head.split(':') : [];
    const right = tail ? tail.split(':') : [];
    const words = host.includes('::') ? [...left, ...new Array(Math.max(0, 8 - left.length - right.length)).fill('0'), ...right] : left;
    if (words.length === 8 && words.every((w) => /^[0-9a-fA-F]{1,4}$/.test(w))) {
      const a = Buffer.alloc(16);
      words.forEach((w, i) => a.writeUInt16BE(parseInt(w, 16), 2 * i));
      return Buffer.concat([Buffer.from([5, 1, 0, 4]), a, end]);
    }
  }
  const name = Buffer.from(host, 'latin1');
  if (name.length < 1 || name.length > SOCKS.nameMost || !/^[A-Za-z0-9.:-]+$/.test(host)) throw new Error('qr_socks_address');
  return Buffer.concat([Buffer.from([5, 1, 0, 3, name.length]), name, end]);
}

// Resolves to a socket joined to host:port through the proxy; rejects (and closes the socket)
// when the proxy is not there, is no SOCKS5 proxy, wants a login, refuses, or is too slow.
// dials: a set the dial puts its own ending in while it is on its way (called, the dial ends
// at once as `qr_socks_ended`): for the one that closes before the proxy has answered.
export function socksConnect({ proxy, host, port, timeoutMs = SOCKS.timeoutMs, connect = net.connect, dials = null }) {
  return new Promise((done, failed) => {
    let request;
    try {
      request = socksRequest(host, port);
    } catch (e) {
      failed(e);
      return;
    }
    const socket = connect(proxy.port, proxy.host);
    let step = 'method';
    let need = 2;
    let timer = null;
    const cut = () => end(new Error('qr_socks_ended'));
    const end = (e) => {
      clearTimeout(timer);
      dials?.delete(cut);
      socket.off('readable', read);
      socket.off('error', onError);
      socket.off('close', onClose);
      if (e) {
        socket.on('error', () => {});
        socket.destroy();
        failed(e);
      } else done(socket);
    };
    const onError = () => end(new Error('qr_socks_closed'));
    const onClose = () => end(new Error('qr_socks_closed'));
    // Exactly the bytes of each answer are read, so nothing of the peer's is taken here.
    function read() {
      for (;;) {
        const got = socket.read(need);
        if (got === null) return;
        if (step === 'method') {
          if (got[0] !== 5 || got[1] !== 0) return void end(new Error('qr_socks_method'));
          socket.write(request);
          step = 'head';
          need = 4;
        } else if (step === 'head') {
          if (got[0] !== 5 || got[2] !== 0) return void end(new Error('qr_socks_reply'));
          if (got[1] !== 0) return void end(new Error(`qr_socks_refused:${got[1]}`));
          if (got[3] === 1) need = 4 + 2;
          else if (got[3] === 4) need = 16 + 2;
          else if (got[3] === 3) {
            step = 'name';
            need = 1;
            continue;
          } else return void end(new Error('qr_socks_reply'));
          step = 'bound';
        } else if (step === 'name') {
          need = got[0] + 2;
          step = 'bound';
          if (need === 2) continue;
        } else {
          return void end(null);
        }
      }
    }
    timer = setTimeout(() => end(new Error('qr_socks_timeout')), timeoutMs);
    dials?.add(cut);
    socket.on('error', onError);
    socket.on('close', onClose);
    socket.on('readable', read);
    socket.once('connect', () => socket.write(Buffer.from([5, 1, 0])));
  });
}
