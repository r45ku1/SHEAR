// Node ends of the peer link for wallet/test/qr_link_live_test.dart, on loopback with ports the
// system picks. Started by the test with the pinned Node runtime (SHEAR_LINK_NODE); it ends when
// its standard input closes, so it never outlives the test.
//   echo       a responder (crypto/qr/link.js linkOver, the regtest book) that sends every frame back
//   junkReply  answers a hello with bytes that are no reply
//   junkFrame  a responder that, once the link is open, writes bytes that are no frame
//   silent     takes a connection and says nothing
// It writes one JSON line when it listens ({ ready, ports, book }) and one per event
// ({ server, event, reason? , bytes? }).
import net from 'node:net';
import { randomBytes } from 'node:crypto';

import { linkOver, LINK, LINK_HELLO_BYTES, LINK_REPLY_BYTES } from '../../../crypto/qr/link.js';
import { QR_REGTEST_BOOK } from '../../../crypto/qr/params.js';

const say = (o) => process.stdout.write(`${JSON.stringify(o)}\n`);
const sockets = new Set();

function server(name, onSocket) {
  const s = net.createServer((socket) => {
    sockets.add(socket);
    socket.on('close', () => {
      sockets.delete(socket);
      say({ server: name, event: 'socket_closed' });
    });
    socket.on('error', () => {});
    onSocket(socket);
  });
  return new Promise((done) => s.listen(0, '127.0.0.1', () => done(s)));
}

const responder = (name, socket, { onOpen = () => {}, echo = false } = {}) => {
  const link = linkOver(socket, {
    role: 'responder',
    book: QR_REGTEST_BOOK,
    onOpen: () => {
      say({ server: name, event: 'open' });
      onOpen();
    },
    onFrame: (f) => {
      say({ server: name, event: 'frame', bytes: f.length });
      if (echo) link.send(f);
    },
    onAck: () => say({ server: name, event: 'ack' }),
    onClose: (reason) => say({ server: name, event: 'close', reason }),
  });
  return link;
};

const servers = {
  echo: await server('echo', (socket) => responder('echo', socket, { echo: true })),
  junkReply: await server('junkReply', (socket) => {
    let got = 0;
    let sent = false;
    socket.on('data', (b) => {
      got += b.length;
      if (sent || got < LINK_HELLO_BYTES || socket.destroyed) return;
      sent = true;
      socket.write(randomBytes(LINK_REPLY_BYTES + LINK.confirmBytes));
      say({ server: 'junkReply', event: 'junk_sent' });
    });
  }),
  junkFrame: await server('junkFrame', (socket) => responder('junkFrame', socket, { onOpen: () => socket.write(randomBytes(200)) })),
  // (It reads and drops what comes, or it would never see the wallet hang up.)
  silent: await server('silent', (socket) => socket.resume()),
};

say({ ready: true, ports: Object.fromEntries(Object.entries(servers).map(([k, s]) => [k, s.address().port])), book: QR_REGTEST_BOOK.toString('hex') });

const stop = () => {
  for (const s of sockets) s.destroy();
  for (const s of Object.values(servers)) s.close();
  say({ event: 'exit' });
  process.exit(0);
};
process.stdin.on('end', stop);
process.stdin.on('error', stop);
process.on('SIGTERM', stop);
process.stdin.resume();
