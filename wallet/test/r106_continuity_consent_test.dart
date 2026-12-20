import 'package:shear_wallet/shear_identity.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_read_sync.dart';
import 'package:shear_wallet/shear_tip_tick.dart';

void main() {
  test('W12 (seam 589c17f, PA P3-2, CA P3-3): the continuity reader refuses a read that names a wallet identifier', () async {
    final saw = _Hit();
    final http = _JsonHttp(saw, _statsBody(hashrate: 424242, circulatingNanos: 9000));
    final book = ShearPoolClient(baseUrl: 'https://node.example', http: http);
    addTearDown(book.close);
    book.publicConsent = true;
    book.remoteWarningSeen = true;
    final id = createIdentity();
    final ledger = ShearLedger(pool: book)..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final other = _Hit();
    final changed = await ledger.readContinuityFigures(open: (base) {
      // A reader whose route names the wallet's dest.
      return ShearPoolClient(baseUrl: '$base/$dest', http: _JsonHttp(other, _statsBody(hashrate: 1, circulatingNanos: 1)));
    });
    expect(changed, isFalse);
    expect(other.uris, isEmpty, reason: 'the reader carries the book identifiers, so nothing left');
  });

  test('a consented pool client supplies continuity figures and does not move the tip', () async {
    final saw = _Hit();
    final http = _JsonHttp(saw, _statsBody(hashrate: 424242, circulatingNanos: 9000));
    final pool = ShearPoolClient(baseUrl: kPublicPoolHttp, http: http);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    final ledger = ShearLedger(pool: pool);
    final tip = ledger.sealedHeight;
    final live = pool.liveTip;
    final built = <String>[];
    final changed = await ledger.readContinuityFigures(open: (base) {
      built.add(base);
      final other = _Hit();
      return ShearPoolClient(
        baseUrl: base,
        http: _JsonHttp(other, _statsBody(hashrate: 1, circulatingNanos: 1)),
      );
    });
    expect(built, isEmpty, reason: 'the read builds a new pool client');
    expect(changed, isTrue);
    expect(ledger.networkHashrate, 424242);
    expect(ledger.circulatingNanos, 9000);
    expect(ledger.sealedHeight, tip);
    expect(pool.liveTip, live);
    expect(saw.uris, isNotEmpty);
    final host = Uri.parse(pool.baseUrl).host;
    expect(saw.uris.every((u) => u.host == host), isTrue);
    expect(saw.uris.any((u) => _loopback(u.host)), isFalse);
  });

  test('no consent leaves figures unchanged and contacts neither loopback nor a new client', () async {
    final saw = _Hit();
    final http = _JsonHttp(saw, _statsBody(hashrate: 424242, circulatingNanos: 9000));
    final pool = ShearPoolClient(baseUrl: kPublicPoolHttp, http: http);
    addTearDown(pool.close);
    final ledger = ShearLedger(pool: pool);
    final before = ledger.networkHashrate;
    final built = <String>[];
    final changed = await ledger.readContinuityFigures(open: (base) {
      built.add(base);
      return ShearPoolClient(baseUrl: base, http: http);
    });
    expect(pool.publicConsent, isFalse);
    expect(changed, isFalse);
    expect(built, isEmpty);
    expect(ledger.networkHashrate, before);
    expect(saw.uris.where((u) => _loopback(u.host)), isEmpty);
    expect(saw.uris.where((u) => u.host == Uri.parse(kPublicPoolHttp).host), isEmpty);
  });

  test('a consented book whose remote warning is not answered does not read the pool feed', () async {
    final saw = _Hit();
    final http = _JsonHttp(saw, _statsBody(hashrate: 424242, circulatingNanos: 9000));
    final pool = ShearPoolClient(baseUrl: kPublicPoolHttp, http: http);
    addTearDown(pool.close);
    pool.publicConsent = true;
    final ledger = ShearLedger(pool: pool);
    final before = ledger.networkHashrate;
    final changed = await ledger.readContinuityFigures();
    expect(changed, isFalse);
    expect(ledger.networkHashrate, before);
    expect(saw.uris, isEmpty, reason: 'R01c: no remote read before the warning is answered');
  });

  test('a loopback book does not call the public pool', () async {
    final saw = _Hit();
    final http = _JsonHttp(saw, _statsBody(hashrate: 7, circulatingNanos: 7));
    final pool = ShearPoolClient(baseUrl: kWalletDefaultSeed, http: http);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    final ledger = ShearLedger(pool: pool);
    final built = <String>[];
    final changed = await ledger.readContinuityFigures(open: (base) {
      built.add(base);
      return ShearPoolClient(baseUrl: base, http: http);
    });
    expect(changed, isFalse);
    expect(built, isEmpty);
    expect(ledger.networkHashrate, isNull);
    expect(saw.uris.where((u) => u.host == Uri.parse(kPublicPoolHttp).host), isEmpty);
  });

  test('a consented node book reads the pool feed, not node stats or loopback', () async {
    final node = kPublicNodeSeeds.first;
    final saw = _Hit();
    final http = _JsonHttp(
      saw,
      '',
      pick: (url) {
        if (url.host == Uri.parse(kPublicPoolHttp).host) {
          return _statsBody(hashrate: 424242, circulatingNanos: 9000);
        }
        return jsonEncode({'ok': true, 'height': 4, 'header': 'aa'});
      },
    );
    final sync = ShearReadSync(
      http: http,
      seeds: kPublicNodeSeeds,
      jitter: Duration.zero,
    );
    sync.liveBase = node;
    final pool = ShearPoolClient(http: http, sync: sync);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    expect(Uri.parse(pool.baseUrl).host, Uri.parse(node).host);
    final ledger = ShearLedger(pool: pool);
    final tip = ledger.sealedHeight;
    final live = pool.liveTip;
    final changed = await ledger.readContinuityFigures();
    final poolHost = Uri.parse(kPublicPoolHttp).host;
    expect(saw.uris.map((u) => u.host).toSet(), {poolHost},
        reason: 'a consented node book reads the pool feed');
    expect(saw.uris.any((u) => _loopback(u.host)), isFalse);
    expect(changed, isTrue);
    expect(ledger.networkHashrate, 424242);
    expect(ledger.circulatingNanos, 9000);
    expect(ledger.sealedHeight, tip);
    expect(pool.liveTip, live);
  });

  test('an unconsented book pinned to a private LAN node does not read the pool feed', () async {
    final saw = _Hit();
    final http = _JsonHttp(saw, _statsBody(hashrate: 424242, circulatingNanos: 9000));
    final pool = ShearPoolClient(baseUrl: 'http://node.lan:18332', http: http);
    addTearDown(pool.close);
    expect(pool.publicConsent, isFalse);
    expect(Uri.parse(pool.baseUrl).host, 'node.lan',
        reason: 'a private node is not hidden without consent');
    final ledger = ShearLedger(pool: pool);
    final before = ledger.networkHashrate;
    final changed = await ledger.readContinuityFigures();
    final poolHost = Uri.parse(kPublicPoolHttp).host;
    expect(changed, isFalse);
    expect(ledger.networkHashrate, before);
    expect(saw.uris.where((u) => u.host == poolHost), isEmpty,
        reason: 'no consent, so no request to the pool host');
  });

  test('after the pool read a revoke turns the shared dial off', () async {
    final dials = <bool>[];
    final armed = walletConnect;
    addTearDown(() => walletConnect = armed);
    walletConnect = (uri, {required allowPublic, proxyHost, proxyPort}) async {
      dials.add(allowPublic);
      throw const SocketException('recorded');
    };
    final saw = _Hit();
    final http = _JsonHttp(
      saw,
      '',
      pick: (url) => url.host == Uri.parse(kPublicPoolHttp).host
          ? _statsBody(hashrate: 424242, circulatingNanos: 9000)
          : jsonEncode({'ok': true, 'height': 4, 'header': 'aa'}),
    );
    final sync = ShearReadSync(http: http, seeds: kPublicNodeSeeds, jitter: Duration.zero);
    sync.liveBase = kPublicNodeSeeds.first;
    final pool = ShearPoolClient(http: http, sync: sync);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    expect(pool.debugConnectPinned, isTrue);
    final ledger = ShearLedger(pool: pool);
    expect(await ledger.readContinuityFigures(), isTrue);
    pool.publicConsent = false;
    final dial = (pool.debugHttp as _JsonHttp).connectionFactory;
    expect(dial, isNotNull);
    await expectLater(
      dial!(Uri.parse(kPublicPoolHttp), null, null),
      throwsA(isA<SocketException>()),
    );
    expect(dials, [false],
        reason: 'the shared client dials with the book consent again, so a revoke closes it');
  });

  test('a revoke during the pool read closes the public path at once', () async {
    final poolHost = Uri.parse(kPublicPoolHttp).host;
    final dials = <(String, bool)>[];
    final stalled = Completer<Socket>();
    final armed = walletConnect;
    addTearDown(() => walletConnect = armed);
    walletConnect = (uri, {required allowPublic, proxyHost, proxyPort}) async {
      dials.add((uri.host, allowPublic));
      return ConnectionTask.fromSocket(stalled.future, () {
        if (!stalled.isCompleted) {
          stalled.completeError(const SocketException('cancelled'));
        }
      });
    };
    final sync = ShearReadSync(
      http: _JsonHttp(_Hit(), ''),
      seeds: kPublicNodeSeeds,
      jitter: Duration.zero,
    );
    sync.liveBase = kPublicNodeSeeds.first;
    // The wallet's own book owns its HttpClient, as main.dart builds it.
    final pool = ShearPoolClient(sync: sync);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    expect(pool.debugConnectPinned, isTrue);
    final ledger = ShearLedger(pool: pool);
    final before = ledger.networkHashrate;
    final read = ledger.readContinuityFigures();
    for (var i = 0; i < 400 && dials.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(dials, [(poolHost, true)], reason: 'the pool read is waiting on its socket');
    pool.publicConsent = false;
    if (!stalled.isCompleted) {
      stalled.completeError(const SocketException('stalled'));
    }
    final changed = await read;
    expect(changed, isFalse, reason: 'a read cut by the revoke changes nothing');
    expect(ledger.networkHashrate, before);
    expect(dials, [(poolHost, true)],
        reason: 'no request goes out after the revoke');
    // A new socket on the book client goes through the book dial.
    await expectLater(
      pool.debugHttp.getUrl(Uri.parse(kPublicPoolHttp)),
      throwsA(anything),
    );
    expect(dials.last, (poolHost, false),
        reason: 'the book dial after the revoke refuses public hosts');
  });

  test('a revoke during the pool read on an injected client abandons the read', () async {
    final poolHost = Uri.parse(kPublicPoolHttp).host;
    final saw = _Hit();
    final gate = Completer<void>();
    final http = _JsonHttp(
      saw,
      '',
      pick: (url) => url.host == poolHost
          ? _statsBody(hashrate: 424242, circulatingNanos: 9000)
          : jsonEncode({'ok': true, 'height': 4, 'header': 'aa'}),
      hold: (url) => url.host == poolHost ? gate.future : Future<void>.value(),
    );
    final sync = ShearReadSync(http: http, seeds: kPublicNodeSeeds, jitter: Duration.zero);
    sync.liveBase = kPublicNodeSeeds.first;
    // The book does not own this client, so a revoke must not close it.
    final pool = ShearPoolClient(http: http, sync: sync);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    final ledger = ShearLedger(pool: pool);
    final before = ledger.networkHashrate;
    final read = ledger.readContinuityFigures();
    for (var i = 0; i < 400 && !saw.uris.any((u) => u.host == poolHost); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(saw.uris.map((u) => u.host), [poolHost], reason: 'the pool read is in flight');
    // Let the read reach its held answer, so the request is really out.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    pool.publicConsent = false;
    expect(http.aborted.map((u) => u.host), [poolHost],
        reason: 'the revoke abandons the in-flight pool read');
    gate.complete();
    final changed = await read;
    expect(changed, isFalse, reason: 'a read cut by the revoke changes nothing');
    expect(ledger.networkHashrate, before);
    expect(saw.uris.map((u) => u.host), [poolHost],
        reason: 'no request goes out after the revoke');
    expect(http.closed, isFalse, reason: 'the book does not close a client it does not own');
  });

  test('a revoke during a pool-host book read on an injected client abandons the read', () async {
    final poolHost = Uri.parse(kPublicPoolHttp).host;
    final saw = _Hit();
    final gate = Completer<void>();
    final http = _JsonHttp(
      saw,
      _statsBody(hashrate: 424242, circulatingNanos: 9000),
      hold: (url) => gate.future,
    );
    final pool = ShearPoolClient(baseUrl: kPublicPoolHttp, http: http);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    final ledger = ShearLedger(pool: pool);
    final before = ledger.networkHashrate;
    final read = ledger.readContinuityFigures();
    for (var i = 0; i < 400 && saw.uris.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(saw.uris.map((u) => u.host), [poolHost], reason: 'the book read is in flight');
    pool.publicConsent = false;
    expect(http.aborted.map((u) => u.host), [poolHost],
        reason: 'the revoke abandons the book read on a client it does not own');
    gate.complete();
    expect(await read, isFalse);
    expect(ledger.networkHashrate, before);
    expect(saw.uris.map((u) => u.host), [poolHost],
        reason: 'no request goes out after the revoke');
    expect(http.closed, isFalse);
  });

  test('a revoke aborts the book own public read on an injected client', () async {
    final poolHost = Uri.parse(kPublicPoolHttp).host;
    final saw = _Hit();
    final gate = Completer<void>();
    final http = _JsonHttp(
      saw,
      _statsBody(hashrate: 424242, circulatingNanos: 9000),
      hold: (url) => url.host == poolHost ? gate.future : Future<void>.value(),
    );
    final pool = ShearPoolClient(baseUrl: kPublicPoolHttp, http: http);
    addTearDown(pool.close);
    pool.publicConsent = true;
    // R01c (design 5.7): the remote-node warning is answered too.
    pool.remoteWarningSeen = true;
    final got = pool.stats().then((_) => null, onError: (_) => null);
    for (var i = 0; i < 400 && saw.uris.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    pool.publicConsent = false;
    expect(http.aborted.map((u) => u.host), [poolHost],
        reason: 'the book cannot close a client it does not own, so it aborts the read');
    gate.complete();
    await got;
    expect(saw.uris.where((u) => u.host == poolHost), hasLength(1),
        reason: 'no public request goes out after the revoke');
    expect(http.closed, isFalse);
  });
}

String _statsBody({required int hashrate, required int circulatingNanos}) =>
    jsonEncode({
      'ok': true,
      'hashrate': hashrate,
      'circulatingNanos': circulatingNanos,
      'height': 4,
    });

bool _loopback(String host) =>
    host == '127.0.0.1' || host == 'localhost' || host == '::1';

class _Hit {
  final uris = <Uri>[];
}

class _JsonHttp implements HttpClient {
  _JsonHttp(this.hit, this.body, {this.pick, this.hold});

  final _Hit hit;
  final String body;
  final String Function(Uri url)? pick;

  /// Holds a request's answer until the returned future completes.
  final Future<void> Function(Uri url)? hold;
  final aborted = <Uri>[];
  bool closed = false;

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;
  @override
  void addCredentials(Uri url, String realm, HttpClientCredentials credentials) {}
  @override
  void addProxyCredentials(String host, int port, String realm, HttpClientCredentials credentials) {}
  @override
  Future<ConnectionTask<Socket>> Function(Uri url, String? proxyHost, int? proxyPort)? connectionFactory;
  @override
  Future<bool> Function(Uri url, String scheme, String realm)? authenticate;
  @override
  Future<bool> Function(String host, int port, String scheme, String realm)? authenticateProxy;
  @override
  bool Function(X509Certificate cert, String host, int port)? badCertificateCallback;
  @override
  void Function(String line)? keyLog;
  @override
  void close({bool force = false}) {
    closed = true;
  }

  @override
  String Function(Uri url)? findProxy;

  Future<HttpClientRequest> _req(Uri url) async =>
      _JsonRequest(url, pick == null ? body : pick!(url), http: this);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => _req(url);
  @override
  Future<HttpClientRequest> get(String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    hit.uris.add(url);
    return _req(url);
  }

  @override
  Future<HttpClientRequest> head(String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> headUrl(Uri url) => _req(url);
  @override
  Future<HttpClientRequest> open(String method, String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => _req(url);
  @override
  Future<HttpClientRequest> patch(String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => _req(url);
  @override
  Future<HttpClientRequest> post(String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> postUrl(Uri url) => _req(url);
  @override
  Future<HttpClientRequest> put(String host, int port, String path) => _req(Uri());
  @override
  Future<HttpClientRequest> putUrl(Uri url) => _req(url);
}

class _JsonRequest implements HttpClientRequest {
  _JsonRequest(this.uri, this.body, {this.http});

  final String body;
  final _JsonHttp? http;
  final _abort = Completer<void>();

  @override
  bool bufferOutput = true;
  @override
  int contentLength = -1;
  @override
  late Encoding encoding;
  @override
  bool followRedirects = true;
  @override
  final HttpHeaders headers = _JsonHeaders();
  @override
  void add(List<int> data) {}
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<List<int>> stream) async {}
  @override
  Future<HttpClientResponse> close() async {
    final held = http?.hold?.call(uri);
    if (held != null) await Future.any([held, _abort.future]);
    if (_abort.isCompleted) throw const HttpException('aborted');
    return _JsonResponse(body);
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    if (_abort.isCompleted) return;
    http?.aborted.add(uri);
    _abort.complete();
  }
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  List<Cookie> get cookies => const [];
  @override
  Future<HttpClientResponse> get done async => _JsonResponse(body);
  @override
  Future<void> flush() async {}
  @override
  int maxRedirects = 5;
  @override
  String get method => 'GET';
  @override
  bool persistentConnection = true;
  @override
  final Uri uri;
  @override
  void write(Object? obj) {}
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {}
  @override
  void writeCharCode(int charCode) {}
  @override
  void writeln([Object? obj = '']) {}
}

class _JsonResponse extends Stream<List<int>> implements HttpClientResponse {
  _JsonResponse(String body) : _bytes = utf8.encode(body);

  final List<int> _bytes;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  final HttpHeaders headers = _JsonHeaders()..contentType = ContentType.json;
  @override
  int get statusCode => 200;
  @override
  int get contentLength => _bytes.length;
  @override
  X509Certificate? get certificate => null;
  @override
  HttpConnectionInfo? get connectionInfo => null;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  List<Cookie> get cookies => const [];
  @override
  Future<Socket> detachSocket() => Future<Socket>.error(UnsupportedError('json'));
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  String get reasonPhrase => 'OK';
  @override
  Future<HttpClientResponse> redirect([String? method, Uri? url, bool? followLoops]) =>
      Future<HttpClientResponse>.error(UnsupportedError('json'));
  @override
  List<RedirectInfo> get redirects => const [];
}

class _JsonHeaders implements HttpHeaders {
  @override
  List<String>? operator [](String name) => const [];
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  late bool chunkedTransferEncoding;
  @override
  void clear() {}
  @override
  int contentLength = -1;
  @override
  ContentType? contentType;
  @override
  DateTime? date;
  @override
  DateTime? expires;
  @override
  void forEach(void Function(String name, List<String> values) f) {}
  @override
  String? host;
  @override
  DateTime? ifModifiedSince;
  @override
  void noFolding(String name) {}
  @override
  late bool persistentConnection;
  @override
  int? port;
  @override
  void remove(String name, Object value) {}
  @override
  void removeAll(String name) {}
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  String? value(String name) => null;
}
