// ShearK-Miner's end of a node's miner service (sentinel/src/miner_service.js): the node link
// (crypto/qr/link.js: X25519 and HQC-1, the book checked in the handshake) with wire records on
// it. A tip from the node is kept as the latest tip, whenever it comes; every other answer is
// queued for the request it answers, in order.
import net from 'node:net';
import { linkOver } from '../../crypto/qr/link.js';
import { wireEncode, wireDecode } from '../../crypto/qr/wire.js';
import { MINER_MSG as M } from '../../sentinel/src/miner_service.js';

// How long the dial and the link's handshake may take.
export const DIAL_MS = 20_000;

export function dialNode({ host, port, book, timeoutMs = DIAL_MS }) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, host);
    let opened = false;
    let closed = null;
    let tip = null;
    let onTip = null;
    const tipWaiting = [];
    const answers = [];
    const waiting = [];
    const timer = setTimeout(() => {
      if (!opened) {
        socket.destroy();
        reject(new Error('dial_timeout'));
      }
    }, timeoutMs);
    socket.on('error', () => {});
    let link;
    try {
      link = linkOver(socket, {
        role: 'initiator',
        book,
        onOpen: () => {
          opened = true;
          clearTimeout(timer);
          resolve(api);
        },
        onFrame: (frame) => {
          let msg;
          try {
            msg = wireDecode(frame);
          } catch {
            link.close('miner_answer');
            return;
          }
          if (msg !== null && typeof msg === 'object' && msg.t === M.tip) {
            tip = msg;
            if (typeof onTip === 'function') onTip(msg);
            for (const w of tipWaiting.splice(0)) w(msg);
            return;
          }
          if (waiting.length) waiting.shift()(msg);
          else answers.push(msg);
        },
        onClose: (reason) => {
          closed = reason ?? 'closed';
          clearTimeout(timer);
          for (const w of waiting.splice(0)) w(null);
          for (const w of tipWaiting.splice(0)) w(null);
          if (!opened) reject(new Error(`link_closed:${closed}`));
        },
      });
    } catch (e) {
      // The link could not be made (a wrong book, or no HQC library): the socket goes too.
      clearTimeout(timer);
      socket.destroy();
      reject(e);
      return;
    }
    const api = {
      send: (msg) => {
        if (closed === null) link.send(wireEncode(msg));
      },
      // The next answer, or null once the link is closed.
      next: () => (answers.length ? Promise.resolve(answers.shift()) : closed !== null ? Promise.resolve(null) : new Promise((r) => waiting.push(r))),
      get tip() {
        return tip;
      },
      // The first tip, or null once the link is closed.
      firstTip: () => (tip !== null ? Promise.resolve(tip) : closed !== null ? Promise.resolve(null) : new Promise((r) => tipWaiting.push(r))),
      // Called when a tip arrives, including one that arrives while a search is hashing.
      watchTip: (fn) => { onTip = fn; },
      get closed() {
        return closed;
      },
      close: () => link.close?.('miner_closing') ?? socket.destroy(),
    };
  });
}
