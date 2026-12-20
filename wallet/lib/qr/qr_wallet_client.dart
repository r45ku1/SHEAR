// A wallet's side of a Sentinel node's wallet service (sentinel/src/wallet_service.js; R158,
// R161). The wallet asks in fixed ranges of 16 blocks that start at 1, 17, 33 and so on, never for
// one block: headers, then scan-only bodies. The node learns which ranges were read, never which
// block or note in them matters. Every answer is read strictly; a node that answers anything else
// is hung up on (`qr_wallet_answer`), and the wallet asks another node. What the answers hold is
// checked after, against the chain's rules: qr_header_check.dart and qr_scan.dart.
//
//   hello { v: 1 }        -> status { height, range }
//   getHeaders { from }   -> headers { from, headers } (up to 16, fewer at the tip)
//   getScan { from }      -> scan { height, served } (or { height, reason }) for each block of the
//                            range in order, then scanEnd { from, count }
//   submit { item }       -> submitted { ok: true } or { ok: false, reason }: a transaction's wire
//                            item handed to the node, which checks it and sends it on
//   getWaiting {}         -> waiting { tip, items } for each page, then waitingEnd { tip, count,
//                            gone }: what the node's open mempool holds that the link was not sent
//                            yet, and what it was sent that is gone (qr_incoming_poll.dart, C-1275)
//
// Every ask has a time bound (WH P2-1, PROT P3-2): bytes of the answer must come within
// [qrWalletIdleTimeout] of the ask or of the bytes before them (PROT P3-1, round 2: bytes, not
// whole frames, so a 6 MB scan frame on a slow link is read). Past it the ask ends with
// qr_wallet_timeout and the link is closed, so a node that stops in the middle of an answer, or
// never answers, does not hold the wallet behind the tip, and its late answer is never read as
// the answer to the next request. A slow node whose bytes keep coming is read to the end,
// however long the whole answer takes; an answer's own bounds (a range's blocks, what waits:
// qrWaitingMaxBytes) bound what a node that drips it can make the wallet read.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'qr_block.dart';
import 'qr_incoming_poll.dart';
import 'qr_link.dart';
import 'qr_suite.dart';
import 'qr_wire.dart';

/// The kinds of message (wallet_service.js WALLET_MSG).
abstract final class QrWalletMsg {
  static const int hello = 1;
  static const int status = 2;
  static const int getHeaders = 3;
  static const int headers = 4;
  static const int getScan = 5;
  static const int scan = 6;
  static const int scanEnd = 7;
  static const int submit = 8;
  static const int submitted = 9;
}

/// The blocks of one range.
const int qrWalletRange = 16;

/// The most a session waits for the next bytes of an answer (over the wallet's link transport;
/// for the next whole frame over a transport that does not say when bytes come). A frame is at
/// most a block's scan-only body, a few MB for a full block (its proofs are dropped), and its
/// bytes come all the while it is sent, however slow the link.
const Duration qrWalletIdleTimeout = Duration(seconds: 60);

/// The first block of the range that holds `height`.
int qrWalletRangeStart(int height) {
  if (height < 1) throw QrError('qr_wallet_range');
  return height - (height - 1) % qrWalletRange;
}

int _aligned(int from) {
  if (from < 1 || (from - 1) % qrWalletRange != 0) throw QrError('qr_wallet_range');
  return from;
}

Uint8List qrWalletHello() => qrWireEncode({'t': QrWalletMsg.hello, 'v': 1});
Uint8List qrWalletGetHeaders(int from) => qrWireEncode({'t': QrWalletMsg.getHeaders, 'from': _aligned(from)});
Uint8List qrWalletGetScan(int from) => qrWireEncode({'t': QrWalletMsg.getScan, 'from': _aligned(from)});

Uint8List qrWalletSubmit(Map<String, Object?> item) => qrWireEncode({'t': QrWalletMsg.submit, 'item': item});

/// What a node says of a transaction handed in: taken, or refused with its reason.
class QrSubmitAnswer {
  const QrSubmitAnswer(this.ok, this.reason);
  final bool ok;
  final String? reason;
}

/// The longest reason a node gives (wallet_service.js REASON_MAX).
const int qrSubmitReasonMax = 96;

class QrWalletStatus {
  const QrWalletStatus(this.height, this.range, this.start);
  final int height;
  final int range;

  /// The chain's genesis time (PL-11 B): with the genesis id, which chain the node is on.
  final BigInt start;
}

/// One block of a scan range: its scan-only body as served, or the reason the node could not
/// serve it (a block whose body it no longer holds).
class QrWalletBlock {
  const QrWalletBlock(this.height, this.served, this.reason);
  final int height;
  final Object? served;
  final String? reason;
}

Never _wrong() => throw QrError('qr_wallet_answer');

Map<String, Object?> _record(Uint8List frame, int kind, List<String> keys) {
  final Object? v;
  try {
    v = qrWireDecode(frame);
  } on QrError {
    _wrong();
  }
  if (v is! Map<String, Object?> || v['t'] != kind) _wrong();
  final got = v.keys.toList()..sort();
  final want = [...keys, 't']..sort();
  if (got.length != want.length) _wrong();
  for (var i = 0; i < got.length; i++) {
    if (got[i] != want[i]) _wrong();
  }
  return v;
}

int _height(Object? v) => v is int && v >= 0 ? v : _wrong();

QrWalletStatus qrReadStatus(Uint8List frame) {
  final r = _record(frame, QrWalletMsg.status, ['height', 'range', 'start']);
  final range = _height(r['range']);
  if (range != qrWalletRange) _wrong();
  final start = r['start'];
  if (start is! BigInt) _wrong();
  return QrWalletStatus(_height(r['height']), range, start);
}

/// The answer to a submit: ok and nothing else, or not ok and a short printable reason.
QrSubmitAnswer qrReadSubmitted(Uint8List frame) {
  final Object? v;
  try {
    v = qrWireDecode(frame);
  } on QrError {
    _wrong();
  }
  if (v is Map<String, Object?> && v.containsKey('reason')) {
    final r = _record(frame, QrWalletMsg.submitted, ['ok', 'reason']);
    final why = r['reason'];
    if (r['ok'] != false || why is! Uint8List || why.isEmpty || why.length > qrSubmitReasonMax || why.any((c) => c < 0x21 || c > 0x7e)) _wrong();
    return QrSubmitAnswer(false, String.fromCharCodes(why));
  }
  final r = _record(frame, QrWalletMsg.submitted, ['ok']);
  if (r['ok'] != true) _wrong();
  return const QrSubmitAnswer(true, null);
}

/// The headers of the range from `from`: at most a range of 128-byte headers.
List<Uint8List> qrReadHeaders(Uint8List frame, {required int from}) {
  final r = _record(frame, QrWalletMsg.headers, ['from', 'headers']);
  if (r['from'] != from) _wrong();
  final list = r['headers'];
  if (list is! List || list.length > qrWalletRange) _wrong();
  return [for (final h in list) h is Uint8List && h.length == qrHeaderLen ? h : _wrong()];
}

/// What carries frames to and from a node: a QrLink, or a test's stand-in.
abstract interface class QrWalletTransport {
  Stream<Uint8List> get frames;
  void send(Uint8List frame);
  void close(String reason);
}

/// A transport that also says when bytes of the node come, before the frame they are part of is
/// whole (PROT P3-1, round 2): a session's bound is on progress, so a long frame on a slow link is
/// seen coming and is not cut.
abstract interface class QrWalletBytesTransport implements QrWalletTransport {
  /// Called each time bytes of the node come; null for none.
  set onBytes(void Function()? f);
}

/// A QrLink as a transport. The link gives whole frames only, so the socket under it is read
/// through [_TappedSocket], which says when bytes come ([onBytes]).
class QrWalletLinkTransport implements QrWalletBytesTransport {
  QrWalletLinkTransport._(this._frames);

  /// Dial a node's wallet port and open the link.
  static Future<QrWalletLinkTransport> dial(String host, int port, {required Uint8List book, Duration handshake = qrLinkHandshake}) async {
    // (QrLink.dial's own check: a book is 48 bytes.)
    if (book.length != 48) throw QrError('qr_link');
    final frames = StreamController<Uint8List>();
    final t = QrWalletLinkTransport._(frames);
    final Socket socket;
    try {
      socket = await Socket.connect(host, port, timeout: handshake);
    } on SocketException {
      throw QrError('qr_link_connect');
    }
    final QrLink link;
    try {
      link = QrLink.over(_TappedSocket(socket, () => t._onBytes?.call()), book: book, handshake: handshake, onFrame: frames.add, onClose: (_) => frames.close());
    } catch (_) {
      socket.destroy();
      rethrow;
    }
    t._link = await link.opened;
    return t;
  }

  late final QrLink _link;
  final StreamController<Uint8List> _frames;
  void Function()? _onBytes;

  @override
  set onBytes(void Function()? f) => _onBytes = f;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  void send(Uint8List frame) => _link.send(frame);

  @override
  void close(String reason) {
    _onBytes = null;
    _link.close(reason);
  }
}

/// A socket read through a tap: `came` is called when bytes come, before the link reads them.
/// Everything else is the socket's own.
class _TappedSocket extends StreamView<Uint8List> implements Socket {
  _TappedSocket(this._s, this._came) : super(_s);
  final Socket _s;
  final void Function() _came;

  @override
  StreamSubscription<Uint8List> listen(void Function(Uint8List event)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) => _s.listen(
        (bytes) {
          _came();
          onData?.call(bytes);
        },
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  Encoding get encoding => _s.encoding;
  @override
  set encoding(Encoding value) => _s.encoding = value;
  @override
  void add(List<int> data) => _s.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) => _s.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<List<int>> stream) => _s.addStream(stream);
  @override
  Future<void> close() => _s.close();
  @override
  Future<void> get done => _s.done;
  @override
  Future<void> flush() => _s.flush();
  @override
  void write(Object? object) => _s.write(object);
  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) => _s.writeAll(objects, separator);
  @override
  void writeCharCode(int charCode) => _s.writeCharCode(charCode);
  @override
  void writeln([Object? object = '']) => _s.writeln(object);
  @override
  InternetAddress get address => _s.address;
  @override
  InternetAddress get remoteAddress => _s.remoteAddress;
  @override
  int get port => _s.port;
  @override
  int get remotePort => _s.remotePort;
  @override
  void destroy() => _s.destroy();
  @override
  bool setOption(SocketOption option, bool enabled) => _s.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) => _s.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _s.setRawOption(option);
}

/// One wallet's session with one node: one request at a time, each answer read in full.
/// What a wallet reads from a node: a QrWalletSession, or a test's own.
abstract class QrWalletSource {
  Future<QrWalletStatus> hello();
  Future<List<Uint8List>> headers(int from);
  Future<List<QrWalletBlock>> scan(int from);
  void close([String reason = 'done']);
}

/// A node that takes a transaction from the wallet: a QrWalletSession, or a test's own.
abstract interface class QrWalletSubmitter {
  Future<QrSubmitAnswer> submit(Map<String, Object?> item);
}

class QrWalletSession implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  QrWalletSession(this._t, {this.idle = qrWalletIdleTimeout}) {
    _sub = _t.frames.listen(_frame, onDone: _ended, onError: (_) => _ended());
    final t = _t;
    if (t is QrWalletBytesTransport) t.onBytes = _bytes;
  }

  final QrWalletTransport _t;

  /// The most the session waits, while an answer is asked for, with no bytes of it coming
  /// ([qrWalletIdleTimeout]): over a transport that says when bytes come
  /// ([QrWalletBytesTransport]), any byte of the node re-arms it; over one that does not, each
  /// whole frame.
  final Duration idle;

  // Bytes of the node came: while an answer is asked for, its bound starts again.
  void _bytes() {
    if (_waiting != null && !_closed) _arm();
  }
  late final StreamSubscription<Uint8List> _sub;
  void Function(Uint8List frame)? _take;
  Completer<Object?>? _waiting;
  bool _closed = false;
  Timer? _idle;

  // The bound for the next frame of the answer asked for, from now.
  void _arm() {
    _idle?.cancel();
    _idle = Timer(idle, () => _fail('qr_wallet_timeout'));
  }

  void _frame(Uint8List f) {
    final take = _take;
    if (take == null) return _fail('qr_wallet_answer');
    _arm();
    try {
      take(f);
    } on QrError catch (e) {
      _fail(e.reason);
    }
  }

  void _ended() {
    _closed = true;
    _finish(error: QrError('qr_wallet_closed'));
  }

  void _fail(String reason) {
    _finish(error: QrError(reason));
    close(reason);
  }

  void _finish({Object? value, QrError? error}) {
    _idle?.cancel();
    _idle = null;
    final w = _waiting;
    _waiting = null;
    _take = null;
    if (w == null || w.isCompleted) return;
    error == null ? w.complete(value) : w.completeError(error);
  }

  Future<T> _ask<T>(Uint8List request, void Function(Uint8List frame, void Function(T value) done) read) {
    if (_closed) return Future.error(QrError('qr_wallet_closed'));
    if (_waiting != null) return Future.error(QrError('qr_wallet_busy'));
    final w = Completer<Object?>();
    _waiting = w;
    _take = (f) => read(f, (v) => _finish(value: v));
    _t.send(request);
    _arm();
    return w.future.then((v) => v as T);
  }

  @override
  Future<QrWalletStatus> hello() => _ask<QrWalletStatus>(qrWalletHello(), (f, done) => done(qrReadStatus(f)));

  @override
  Future<List<Uint8List>> headers(int from) {
    final request = qrWalletGetHeaders(from);
    return _ask<List<Uint8List>>(request, (f, done) => done(qrReadHeaders(f, from: from)));
  }

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => _ask<QrSubmitAnswer>(qrWalletSubmit(item), (f, done) => done(qrReadSubmitted(f)));

  /// What the node's open mempool holds that this link was not sent yet, and what it was sent
  /// that is gone (getWaiting), once the node has said the list ended.
  @override
  Future<QrWaitingAnswer> waiting() {
    final read = QrWaitingReader();
    return _ask<QrWaitingAnswer>(qrWalletGetWaiting(), (f, done) {
      final got = read.take(f);
      if (got != null) done(got);
    });
  }

  /// Every block of the range from `from`, in order, once the node has said the range ended.
  @override
  Future<List<QrWalletBlock>> scan(int from) {
    final request = qrWalletGetScan(from);
    final blocks = <QrWalletBlock>[];
    return _ask<List<QrWalletBlock>>(request, (f, done) {
      final Object? v;
      try {
        v = qrWireDecode(f);
      } on QrError {
        _wrong();
      }
      if (v is Map<String, Object?> && v['t'] == QrWalletMsg.scanEnd) {
        final r = _record(f, QrWalletMsg.scanEnd, ['count', 'from']);
        if (r['from'] != from || r['count'] != blocks.length) _wrong();
        return done(List.unmodifiable(blocks));
      }
      final Map<String, Object?> r;
      if (v is Map<String, Object?> && v.containsKey('reason')) {
        r = _record(f, QrWalletMsg.scan, ['height', 'reason']);
        final why = r['reason'];
        if (why is! Uint8List || why.isEmpty || why.length > 64 || why.any((c) => c < 0x21 || c > 0x7e)) _wrong();
      } else {
        r = _record(f, QrWalletMsg.scan, ['height', 'served']);
      }
      if (r['height'] != from + blocks.length || blocks.length >= qrWalletRange) _wrong();
      final why = r['reason'];
      blocks.add(QrWalletBlock(r['height'] as int, r['served'], why is Uint8List ? String.fromCharCodes(why) : null));
    });
  }

  @override
  void close([String reason = 'done']) {
    if (_closed) return;
    _closed = true;
    _finish(error: QrError('qr_wallet_closed'));
    _t.close(reason);
    _sub.cancel();
  }
}
