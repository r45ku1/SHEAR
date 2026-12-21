// The wallet's end of the peer link: the wallet dials a Shear Sentinel node over the link nodes
// use with each other (crypto/qr/link.js, QR-DESIGN section 33; roadmap R164, rulings C-851 and
// C-852), as the initiator. Byte for byte as link.js:
//
// - Key exchange: X25519 and HQC-1 together, fresh keys for every connection. The link hides
//   traffic from a listener; it does not prove who the peer is.
// - Keys: HKDF-SHA-384 over both shared secrets, salted with a hash of the whole handshake. One key
//   for each direction, and a session id that each end confirms first under the new keys.
// - Frames: ChaCha20-Poly1305 under a counter that never repeats. A frame's length is sealed on its
//   own, so its size is checked against the bound before any of it is read; every frame is padded
//   to a bucket (1,024 bytes, then four sizes to each doubling). Keys are renewed after a set number
//   of frames or bytes. A word that bytes came (an ack) carries a count and is no frame.
//
// [QrLinkInitiator] is the end as a machine fed bytes and giving bytes, like LinkEnd: it touches no
// socket. [QrLink] runs one over a socket. X25519, HQC-1 and ChaCha20-Poly1305 run in the wallet's
// native library (qr_wallet_ffi.dart); the key schedule and the frame rules are here. Checked by
// test/qr_link_vector_test.dart against crypto/vectors/qr_link.json (made from link.js) and by
// test/qr_link_live_test.dart against link.js's responder over a loopback socket.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha384;

import 'qr_hold.dart';
import 'qr_suite.dart';
import 'qr_wallet_ffi.dart';

final Uint8List qrLinkMagic = Uint8List.fromList(ascii.encode('QUILL-LINK'));
const int qrLinkVersion = 1;
const int _bookBytes = 48;
const int _x = 32;
const int _tag = 16;
const int _len = 4;
const int _session = 48;
const int _head = 10 + 2 + _bookBytes;
const int _hqcPublic = 2241;
const int _hqcSecret = 2321;
const int _hqcCiphertext = 4433;
const int _hqcShared = 32;
const int _ack = 8;
const int _ackMark = 0x80000000;
const int _maxSafe = 9007199254740991;

/// Where the X25519 key starts in a hello or reply.
const int qrLinkX25519At = _head;

/// The largest frame (QR-DESIGN section 8: the peer frame is 16 MiB).
const int qrLinkMaxFrame = 16 * 1024 * 1024;

/// The smallest padded frame.
const int qrLinkMinBucket = 1024;

/// The initiator's hello: magic, version, book, X25519 key, HQC-1 public key.
const int qrLinkHelloBytes = _head + _x + _hqcPublic;

/// The responder's reply: magic, version, book, X25519 key, HQC-1 ciphertext.
const int qrLinkReplyBytes = _head + _x + _hqcCiphertext;

/// A sealed confirmation: the session id as a frame, the first thing each end sends under the keys.
const int qrLinkConfirmBytes = _len + _tag + qrLinkMinBucket + _tag;

const int qrLinkRekeyFrames = 4294967296;
const int qrLinkRekeyBytes = 1073741824;

/// The whole handshake is done in this time or the connection is dropped.
const Duration qrLinkHandshake = Duration(seconds: 10);

/// An end says that bytes came to it no more often than this; it believes its peer's word no more
/// often than [qrLinkAckPerSec] a second, [qrLinkAckBurst] at once.
const Duration qrLinkAckEvery = Duration(seconds: 30);
const int qrLinkAckPerSec = 20;
const int qrLinkAckBurst = 100;

/// The padded size of a frame of [n] bytes: 1,024 for anything up to that; above it, a frame of
/// more than 2^(k-1) and at most 2^k bytes goes up to the next multiple of 2^(k-3).
int qrLinkBucket(int n) {
  if (n < 0 || n > 2147483648) throw QrError('qr_link_frame_size');
  if (n <= qrLinkMinBucket) return qrLinkMinBucket;
  final step = 1 << ((n - 1).bitLength - 3);
  return ((n + step - 1) ~/ step) * step;
}

/// How many bytes a frame of [n] bytes is on the link, sealed.
int qrLinkSealedBytes(int n) => _len + 2 * _tag + qrLinkBucket(n);

void _wipe(Uint8List? b) => b?.fillRange(0, b.length, 0);

Uint8List _cat(List<List<int>> parts) {
  final out = Uint8List(parts.fold(0, (n, p) => n + p.length));
  var at = 0;
  for (final p in parts) {
    out.setRange(at, at + p.length, p);
    at += p.length;
  }
  return out;
}

/// Equal bytes, in a time that does not depend on where they differ.
bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

/// HKDF with SHA-384 (RFC 5869): what node:crypto hkdfSync('sha384', ...) gives. What it is made
/// from inside is wiped.
Uint8List _hkdf(Uint8List ikm, Uint8List salt, List<int> info, int length) {
  final prk = Uint8List.fromList(Hmac(sha384, salt).convert(ikm).bytes);
  final out = Uint8List(length);
  var t = Uint8List(0);
  for (var i = 1, at = 0; at < length; i++) {
    final input = _cat([t, info, [i]]);
    final next = Uint8List.fromList(Hmac(sha384, prk).convert(input).bytes);
    _wipe(input);
    _wipe(t);
    t = next;
    final k = min(t.length, length - at);
    out.setRange(at, at + k, t);
    at += k;
  }
  _wipe(t);
  _wipe(prk);
  return out;
}

final List<int> _keysInfo = ascii.encode('QUILL link v1 keys');
final List<int> _rekeyInfo = ascii.encode('QUILL link v1 rekey');
final List<int> _transcriptDomain = ascii.encode('QUILL link v1 transcript');

/// The keys of a link: one for each direction and the session id.
class QrLinkKeys {
  QrLinkKeys(this.toResponder, this.toInitiator, this.sessionId);
  final Uint8List toResponder;
  final Uint8List toInitiator;
  final Uint8List sessionId;

  void wipe() {
    _wipe(toResponder);
    _wipe(toInitiator);
    _wipe(sessionId);
  }
}

/// The keys of a link from its two shared secrets and the hash of its handshake.
QrLinkKeys qrLinkKeys({required Uint8List x25519, required Uint8List hqc, required Uint8List transcript}) {
  if (x25519.length != _x || hqc.length != _hqcShared || transcript.length != 48) throw QrError('qr_link_keys');
  final both = _cat([x25519, hqc]);
  final okm = _hkdf(both, transcript, _keysInfo, 32 + 32 + _session);
  final keys = QrLinkKeys(Uint8List.fromList(okm.sublist(0, 32)), Uint8List.fromList(okm.sublist(32, 64)), Uint8List.fromList(okm.sublist(64)));
  _wipe(both);
  _wipe(okm);
  return keys;
}

// The native primitives. Every native copy of a secret is wiped before it is freed.
T _native<T>(T Function(QrWalletLib lib, QrNativeBuffers b) f) {
  final b = QrNativeBuffers();
  try {
    return f(QrWalletLib.instance, b);
  } finally {
    b.free();
  }
}

Uint8List _x25519Public(Uint8List secret) => _native((lib, b) {
      final out = b.output(_x);
      if (lib.x25519Public(b.input(secret), out) != 0) throw QrError('qr_link_key');
      return Uint8List.fromList(out.asTypedList(_x));
    });

Uint8List _x25519Shared(Uint8List secret, Uint8List peer) => _native((lib, b) {
      final out = b.output(_x);
      if (lib.x25519Shared(b.input(secret), b.input(peer), out) != 0) throw QrError('qr_link_key');
      return Uint8List.fromList(out.asTypedList(_x));
    });

(Uint8List, Uint8List) _hqcKeygen(Uint8List seed) => _native((lib, b) {
      final pk = b.output(_hqcPublic), sk = b.output(_hqcSecret);
      if (lib.hqcKeygen(b.input(seed), pk, sk) != 0) throw QrError('qr_link_hqc');
      return (Uint8List.fromList(pk.asTypedList(_hqcPublic)), Uint8List.fromList(sk.asTypedList(_hqcSecret)));
    });

Uint8List _hqcDecaps(Uint8List secret, Uint8List ciphertext) => _native((lib, b) {
      final out = b.output(_hqcShared);
      if (lib.hqcDecaps(b.input(secret), b.input(ciphertext), out) != 0) throw QrError('qr_link_hqc');
      return Uint8List.fromList(out.asTypedList(_hqcShared));
    });

Uint8List _aeadSeal(Uint8List key, Uint8List nonce, Uint8List plain) => _native((lib, b) {
      final out = b.output(plain.length + _tag);
      if (lib.aeadSeal(b.input(key), b.input(nonce), nullptr, 0, b.input(plain), plain.length, out) != 0) throw QrError('qr_link_seal');
      return Uint8List.fromList(out.asTypedList(plain.length + _tag));
    });

Uint8List _aeadOpen(Uint8List key, Uint8List nonce, Uint8List sealed) => _native((lib, b) {
      final n = sealed.length - _tag;
      if (n < 0) throw QrError('qr_link_auth');
      final out = b.output(n == 0 ? 1 : n);
      if (lib.aeadOpen(b.input(key), b.input(nonce), nullptr, 0, b.input(sealed), sealed.length, out) != 0) throw QrError('qr_link_auth');
      return Uint8List.fromList(out.asTypedList(n));
    });

/// One direction of a link: a key and a counter that is used once.
class _Lane {
  _Lane(this.key, this.sessionId, this.rekeyFrames, this.rekeyBytes);
  Uint8List key;
  final Uint8List sessionId;
  final int rekeyFrames;
  final int rekeyBytes;
  int counter = 0;
  int frames = 0;
  int bytes = 0;
  int rekeys = 0;
  bool counting = false;

  Uint8List _nonce() {
    final n = Uint8List(12);
    ByteData.sublistView(n).setUint64(4, counter);
    counter += 1;
    return n;
  }

  Uint8List seal(Uint8List plain) => _aeadSeal(key, _nonce(), plain);

  Uint8List open(Uint8List sealed) => _aeadOpen(key, _nonce(), sealed);

  // A whole frame has passed in this direction: renew the key when its time has come. Both ends
  // count the same frames, so both renew at the same place. The key that is done with is wiped.
  void passed(int n) {
    if (!counting) return;
    frames += 1;
    bytes += n;
    if (frames < rekeyFrames && bytes < rekeyBytes) return;
    final old = key;
    key = _hkdf(old, sessionId, _rekeyInfo, 32);
    _wipe(old);
    counter = 0;
    frames = 0;
    bytes = 0;
    rekeys += 1;
  }
}

/// Unread bytes, in order.
class _Held {
  final List<Uint8List> _parts = [];
  int length = 0;

  void add(Uint8List b) {
    if (b.isNotEmpty) _parts.add(b);
    length += b.length;
  }

  Uint8List? take(int n) {
    if (length < n) return null;
    final out = Uint8List(n);
    var at = 0;
    while (at < n) {
      final p = _parts.first;
      final k = min(p.length, n - at);
      out.setRange(at, at + k, p);
      if (k == p.length) {
        _parts.removeAt(0);
      } else {
        _parts[0] = Uint8List.sublistView(p, k);
      }
      at += k;
    }
    length -= n;
    return out;
  }

  void clear() {
    _parts.clear();
    length = 0;
  }
}

/// The randomness of one link: for the known-answer test only. A link leaves it out and draws its
/// own. The two buffers are taken over by the end, and wiped once used.
class QrLinkRandom {
  QrLinkRandom(this.xSecret, this.hqcSeed);
  final Uint8List xSecret;
  final Uint8List hqcSeed;
}

/// What bytes from the peer gave: what to send back, the frames that are now whole, the counts of
/// the peer's words that bytes came to it, and the fault that ended the end after frames that came
/// whole before it (the end is closed then, and the next call throws).
class QrLinkFeed {
  QrLinkFeed(this.send, this.frames, this.acks, [this.fault]);
  final List<Uint8List> send;
  final List<Uint8List> frames;
  final List<int> acks;
  final QrError? fault;
}

class _Got {
  _Got(this.frame, this.ack);
  final Uint8List? frame;
  final int? ack;
}

enum _State { fresh, reply, open, closed }

/// The initiator's end of a link as a machine fed bytes and giving bytes (link.js LinkEnd, role
/// 'initiator'). Any fault throws a [QrError] with link.js's reason and ends this end for good.
class QrLinkInitiator {
  QrLinkInitiator({required Uint8List book, this.maxFrame = qrLinkMaxFrame, int rekeyFrames = qrLinkRekeyFrames, int rekeyBytes = qrLinkRekeyBytes, QrLinkRandom? random})
      : _rekeyFrames = rekeyFrames,
        _rekeyBytes = rekeyBytes,
        _random = random,
        _book = Uint8List.fromList(book) {
    bool count(int n, int max) => n >= 1 && n <= max;
    if (book.length != _bookBytes) throw QrError('qr_link');
    if (!count(maxFrame, qrLinkMaxFrame) || !count(rekeyFrames, qrLinkRekeyFrames) || !count(rekeyBytes, qrLinkRekeyBytes)) throw QrError('qr_link');
    if (random != null && (random.xSecret.length != _x || random.hqcSeed.length != 32)) throw QrError('qr_link');
  }

  final int maxFrame;
  final int _rekeyFrames;
  final int _rekeyBytes;
  final Uint8List _book;
  QrLinkRandom? _random;
  _State _state = _State.fresh;
  final _Held _held = _Held();
  Uint8List? _xSecret;
  Uint8List? _hqcSecretKey;
  Uint8List? _hello;
  _Lane? _out;
  _Lane? _in;
  Uint8List? _sessionId;
  int? _want;
  bool _isAck = false;

  bool get isOpen => _state == _State.open;

  Uint8List? get sessionId => _sessionId == null ? null : Uint8List.fromList(_sessionId!);

  /// Unread bytes held.
  int get pending => _held.length;

  int get rekeysOut => _out?.rekeys ?? 0;
  int get rekeysIn => _in?.rekeys ?? 0;

  Uint8List _headBytes() {
    final v = Uint8List(2);
    ByteData.sublistView(v).setUint16(0, qrLinkVersion);
    return _cat([qrLinkMagic, v, _book]);
  }

  // Refuse a reply of another protocol, version or book, before any key work.
  void _checkHead(Uint8List bytes) {
    if (!_same(Uint8List.sublistView(bytes, 0, qrLinkMagic.length), qrLinkMagic)) throw QrError('qr_link_magic');
    if (ByteData.sublistView(bytes).getUint16(qrLinkMagic.length) != qrLinkVersion) throw QrError('qr_link_version');
    if (!_same(Uint8List.sublistView(bytes, qrLinkMagic.length + 2, _head), _book)) throw QrError('qr_link_book');
  }

  /// The initiator's first bytes.
  Uint8List start() {
    if (_state != _State.fresh) throw QrError('qr_link_state');
    final rng = Random.secure();
    Uint8List draw(int n) => Uint8List.fromList(List<int>.generate(n, (_) => rng.nextInt(256)));
    final xSecret = _random?.xSecret ?? draw(_x);
    final seed = _random?.hqcSeed ?? draw(32);
    _random = null;
    try {
      final xPublic = _x25519Public(xSecret);
      final (hqcPublic, hqcSecret) = _hqcKeygen(seed);
      _xSecret = xSecret;
      _hqcSecretKey = hqcSecret;
      _hello = _cat([_headBytes(), xPublic, hqcPublic]);
    } catch (_) {
      _wipe(xSecret);
      rethrow;
    } finally {
      // The seed gives the HQC-1 secret key again.
      _wipe(seed);
    }
    _state = _State.reply;
    return Uint8List.fromList(_hello!);
  }

  void _keys(Uint8List x25519, Uint8List hqc, Uint8List hello, Uint8List reply) {
    final transcript = Uint8List.fromList(sha384.convert(_cat([_transcriptDomain, hello, reply])).bytes);
    final keys = qrLinkKeys(x25519: x25519, hqc: hqc, transcript: transcript);
    _wipe(x25519);
    _wipe(hqc);
    _sessionId = keys.sessionId;
    _out = _Lane(keys.toResponder, keys.sessionId, _rekeyFrames, _rekeyBytes);
    _in = _Lane(keys.toInitiator, keys.sessionId, _rekeyFrames, _rekeyBytes);
  }

  // The frame's length sealed, then the frame sealed with zeros after it up to its bucket.
  Uint8List _sealFrame(Uint8List payload, [int mark = 0]) {
    final len = Uint8List(_len);
    ByteData.sublistView(len).setUint32(0, payload.length | mark);
    final padded = Uint8List(qrLinkBucket(payload.length))..setAll(0, payload);
    final sealed = _cat([_out!.seal(len), _out!.seal(padded)]);
    _out!.passed(padded.length);
    return sealed;
  }

  /// A frame as the bytes to send.
  Uint8List seal(Uint8List payload) {
    if (_state != _State.open) throw QrError('qr_link_state');
    if (payload.length > maxFrame) throw QrError('qr_link_frame_size');
    return _sealFrame(payload);
  }

  /// The word that bytes came to this end, with how many it has had from its socket in all. It
  /// is no frame: the other end gives it apart.
  Uint8List sealAck(int count) {
    if (_state != _State.open) throw QrError('qr_link_state');
    if (count < 0 || count > _maxSafe) throw QrError('qr_link_frame');
    final n = Uint8List(_ack);
    ByteData.sublistView(n).setUint64(0, count);
    return _sealFrame(n, _ackMark);
  }

  // The next frame of the peer, or null when not all of it is here yet.
  _Got? _frame() {
    if (_want == null) {
      final sealed = _held.take(_len + _tag);
      if (sealed == null) return null;
      final n = ByteData.sublistView(_in!.open(sealed)).getUint32(0);
      _isAck = n == (_ack | _ackMark);
      if (!_isAck && n > maxFrame) throw QrError('qr_link_frame_size');
      _want = _isAck ? _ack : n;
    }
    // The frame comes padded to its bucket; what follows it there is not looked at.
    final sealed = _held.take(qrLinkBucket(_want!) + _tag);
    if (sealed == null) return null;
    final padded = _in!.open(sealed);
    final payload = Uint8List.fromList(Uint8List.sublistView(padded, 0, _want!));
    _want = null;
    _in!.passed(padded.length);
    if (!_isAck) return _Got(payload, null);
    return _Got(null, ByteData.sublistView(payload).getUint64(0));
  }

  bool _confirmed() {
    final said = _frame();
    if (said == null) return false;
    final f = said.frame;
    if (f == null || f.length != _session || !_same(f, _sessionId!)) throw QrError('qr_link_confirm');
    return true;
  }

  /// Bytes from the peer.
  QrLinkFeed feed(Uint8List bytes) {
    if (_state == _State.closed) throw QrError('qr_link_closed');
    try {
      if (_state == _State.fresh) throw QrError('qr_link_state');
      _held.add(Uint8List.fromList(bytes));
      final send = <Uint8List>[];
      final frames = <Uint8List>[];
      final acks = <int>[];
      if (_state == _State.reply) {
        // Nothing follows the node's confirmation until this end has confirmed.
        if (_held.length > qrLinkReplyBytes + qrLinkConfirmBytes) throw QrError('qr_link_hello');
        if (_in == null) {
          final reply = _held.take(qrLinkReplyBytes);
          if (reply == null) return QrLinkFeed(send, frames, acks);
          _checkHead(reply);
          final shared = _x25519Shared(_xSecret!, Uint8List.sublistView(reply, _head, _head + _x));
          final secret = _hqcDecaps(_hqcSecretKey!, Uint8List.sublistView(reply, _head + _x));
          _wipe(_hqcSecretKey);
          _keys(shared, secret, _hello!, reply);
          _wipe(_xSecret);
          _xSecret = null;
          _hqcSecretKey = null;
          _hello = null;
        }
        if (!_confirmed()) return QrLinkFeed(send, frames, acks);
        send.add(_sealFrame(_sessionId!));
        _opened();
      }
      if (_state == _State.open) {
        try {
          for (var f = _frame(); f != null; f = _frame()) {
            if (f.frame != null) {
              frames.add(f.frame!);
            } else {
              acks.add(f.ack!);
            }
          }
        } catch (e) {
          if (frames.isEmpty) rethrow;
          close();
          return QrLinkFeed(send, frames, acks, e is QrError ? e : QrError('qr_link_fault'));
        }
      }
      return QrLinkFeed(send, frames, acks);
    } catch (_) {
      close();
      rethrow;
    }
  }

  // The confirmations are not counted towards renewing the keys: the count starts here.
  void _opened() {
    _state = _State.open;
    _out!.counting = true;
    _in!.counting = true;
  }

  /// End this end: it reads and seals nothing more, and its keys are wiped.
  void close() {
    _state = _State.closed;
    _wipe(_out?.key);
    _wipe(_in?.key);
    _wipe(_hqcSecretKey);
    _wipe(_xSecret);
    _wipe(_random?.xSecret);
    _wipe(_random?.hqcSeed);
    _random = null;
    _hqcSecretKey = null;
    _xSecret = null;
    _held.clear();
  }
}

final Stopwatch _clock = Stopwatch()..start();

/// The wallet's end of a link on a socket (link.js linkOver, role 'initiator'). The handshake has
/// [qrLinkHandshake] in all. Whatever ends the link (a fault in what the peer sent, the time
/// running out, the peer going, or [close] here) destroys the socket and is told once: [closed]
/// completes with the reason, and [opened] fails with it if the link never opened. Frames are given
/// to onFrame in order. This end says that bytes came to it (an ack, at most every
/// [qrLinkAckEvery]); the peer's word is believed only when it says more than before and no more
/// than this end gave its socket (`ack_false`), and no more often than [qrLinkAckPerSec]
/// (`ack_flood`).
class QrLink {
  QrLink.over(
    this._socket, {
    required Uint8List book,
    int maxFrame = qrLinkMaxFrame,
    Duration handshake = qrLinkHandshake,
    Duration ackEvery = qrLinkAckEvery,
    this.onFrame,
    this.onAck,
    this.onClose,
  })  : _end = QrLinkInitiator(book: book, maxFrame: maxFrame),
        _ackEveryMs = ackEvery.inMilliseconds {
    _opened.future.ignore();
    // When the handshake time runs out, the verdict waits one turn, so that bytes that came in
    // time are read first.
    _timer = Timer(handshake, () => Timer.run(() {
          if (!_told) close('handshake_timeout');
        }));
    try {
      _socket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}
    try {
      qrArmKeepAlive(_socket);
    } catch (_) {}
    _socket.done.then((_) {}, onError: (_) {});
    _sub = _socket.listen(_data, onError: (_) => close('peer_closed'), onDone: () => close('peer_closed'), cancelOnError: true);
    _write(_end.start());
  }

  /// Dial [host]:[port] and open a link: the link once it is open, or a [QrError] with the reason
  /// it ended before it opened. This is the one place a node link's connection is opened; a
  /// caller that must see the socket's bytes go by gives [through], which is handed the
  /// connected socket and gives back the one the link reads and writes.
  static Future<QrLink> dial(
    String host,
    int port, {
    required Uint8List book,
    int maxFrame = qrLinkMaxFrame,
    Duration handshake = qrLinkHandshake,
    Duration ackEvery = qrLinkAckEvery,
    void Function(Uint8List frame)? onFrame,
    void Function()? onAck,
    void Function(String reason)? onClose,
    Socket Function(Socket socket)? through,
  }) async {
    if (book.length != _bookBytes) throw QrError('qr_link');
    final Socket socket;
    try {
      socket = await Socket.connect(host, port, timeout: handshake);
    } on SocketException {
      throw QrError('qr_link_connect');
    }
    final QrLink link;
    try {
      link = QrLink.over(through == null ? socket : through(socket), book: book, maxFrame: maxFrame, handshake: handshake, ackEvery: ackEvery, onFrame: onFrame, onAck: onAck, onClose: onClose);
    } catch (_) {
      socket.destroy();
      rethrow;
    }
    return link.opened;
  }

  final Socket _socket;
  final QrLinkInitiator _end;
  final int _ackEveryMs;
  /// A frame of the peer that came whole.
  final void Function(Uint8List frame)? onFrame;

  /// The peer said that bytes came to it, and was believed.
  final void Function()? onAck;

  /// The link ended, for this reason.
  final void Function(String reason)? onClose;
  late final StreamSubscription<Uint8List> _sub;
  late final Timer _timer;
  Timer? _late;
  final Completer<QrLink> _opened = Completer<QrLink>();
  final Completer<String> _closed = Completer<String>();
  bool _isClosed = false;
  bool _told = false;
  // The bytes that came from the socket and that were given to it, in all; how many of those the
  // peer has said came to it; when this end last said what came, and what it said.
  int _got = 0;
  int _given = 0;
  int _peerGot = 0;
  int? _said;
  int _saidGot = 0;
  double _ackRoom = qrLinkAckBurst.toDouble();
  int _ackAt = _clock.elapsedMilliseconds;

  Future<QrLink> get opened => _opened.future;

  /// The reason the link ended, once it has.
  Future<String> get closed => _closed.future;

  bool get isOpen => !_isClosed && _end.isOpen;
  bool get isClosed => _isClosed;
  Uint8List? get sessionId => _end.sessionId;

  /// Bytes given to the socket in all.
  int get given => _given;

  /// Bytes given to the socket that the peer has not said came.
  int get unread => _given - _peerGot;

  static String _faultName(Object e) => e is QrError && RegExp(r'^qr_link_[a-z_]+$').hasMatch(e.reason) ? e.reason : 'qr_link_fault';

  void _data(Uint8List bytes) {
    if (_isClosed) return;
    _got += bytes.length;
    final QrLinkFeed out;
    try {
      out = _end.feed(bytes);
    } catch (e) {
      close(_faultName(e));
      return;
    }
    for (final b in out.send) {
      _write(b);
    }
    if ((_end.isOpen || out.fault != null) && !_told && !_isClosed) {
      _told = true;
      _timer.cancel();
      _opened.complete(this);
    }
    for (final count in out.acks) {
      if (_isClosed) return;
      _acked(count);
    }
    var came = false;
    for (final f in out.frames) {
      if (_isClosed) return;
      came = true;
      onFrame?.call(f);
    }
    // Bytes of a frame that is not whole yet have come: the peer is sending.
    if (!_isClosed && _told && _end.pending > 0) came = true;
    if (out.fault != null) {
      close(_faultName(out.fault!));
      return;
    }
    if (!_isClosed && _told && came) _ack();
  }

  void _acked(int count) {
    final now = _clock.elapsedMilliseconds;
    _ackRoom = min(qrLinkAckBurst.toDouble(), _ackRoom + max(0, now - _ackAt) * qrLinkAckPerSec / 1000) - 1;
    _ackAt = now;
    if (_ackRoom < 0) {
      close('ack_flood');
      return;
    }
    if (count <= _peerGot || count > _given) {
      close('ack_false');
      return;
    }
    _peerGot = count;
    onAck?.call();
  }

  // Say that bytes came, when that was not said for the ack time; what came within it is said
  // when it ends, unless later bytes said it first.
  void _ack() {
    if (_isClosed || _got == _saidGot) return;
    final now = _clock.elapsedMilliseconds;
    if (_said != null && now - _said! < _ackEveryMs) {
      _late ??= Timer(Duration(milliseconds: _said! + _ackEveryMs - now), () {
        _late = null;
        _ack();
      });
      return;
    }
    _said = now;
    _saidGot = _got;
    _write(_end.sealAck(_got));
  }

  void _write(Uint8List sealed) {
    if (sealed.isEmpty || _isClosed) return;
    _given += sealed.length;
    try {
      _socket.add(sealed);
    } catch (_) {
      close('peer_closed');
    }
  }

  /// Send a frame: true when it was handed to the socket, false when the link is not open.
  bool send(Uint8List frame) {
    if (_isClosed || !_end.isOpen) return false;
    _write(_end.seal(frame));
    return true;
  }

  /// End the link: the socket is destroyed and the keys are wiped.
  void close([String reason = 'closed']) {
    if (_isClosed) return;
    _isClosed = true;
    _timer.cancel();
    _late?.cancel();
    _late = null;
    _end.close();
    _sub.cancel();
    _socket.destroy();
    if (!_opened.isCompleted) _opened.completeError(QrError(reason));
    _closed.complete(reason);
    onClose?.call(reason);
  }
}
