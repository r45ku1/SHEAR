// The wallet for a round on a device, on a made-up wallet: NOT the wallet. Built only by phone.py, from a copy of the
// wallet in which the network is the developers' own and the node is the one below, inside the app: nothing is asked
// of the network and nothing of value is in it. Everything else is the wallet's own code and screens.
//
// Over the screens stands a strip: the longest time the screen's thread was held, how often it was held for over
// 100 ms, the blocks read and the chain's height, and the memory. The same goes to rounds.txt every ten seconds, and
// to the app's own log. Held down, the strip starts again at nothing; tapped twice, it holds the two ways of making
// the key from a password against each other ([_keys]).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_password_key.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_sodium.dart';

const madeUpPassword = 'made-up-wallet-1';

/// The chain made on the build host: its headers, its last blocks, and one more block every 90 seconds.
class _Chain {
  _Chain(Map<String, dynamic> j, this.start, this.genesisTimeMs)
      : first = j['tip'] as int,
        headers = [for (final h in j['headers'] as List) base64.decode(h as String)],
        served = {for (final e in (j['served'] as Map).entries) int.parse(e.key as String): base64.decode(e.value as String)};
  final int first;
  final DateTime start;
  final BigInt genesisTimeMs;
  final List<Uint8List> headers;
  final Map<int, Uint8List> served;
  int get tip => min(first + DateTime.now().difference(start).inSeconds ~/ 90, headers.length);
}

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.chain);
  final _Chain chain;
  static const _link = Duration(milliseconds: 150);
  int _end(int from) => min(from + qrWalletRange - 1, chain.tip);
  @override
  Future<QrWalletStatus> hello() => Future.delayed(_link, () => QrWalletStatus(chain.tip, qrWalletRange, chain.genesisTimeMs));
  @override
  Future<List<Uint8List>> headers(int from) => Future.delayed(_link, () => [for (var h = from; h <= _end(from); h++) chain.headers[h - 1]]);
  @override
  Future<List<QrWalletBlock>> scan(int from) => Future.delayed(_link, () => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(chain.served[h]!), null)]);
  // As the real one, it takes its time over a proof. No block ever has what it takes.
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => Future.delayed(const Duration(seconds: 30), () => const QrSubmitAnswer(true, null));
  @override
  void close([String reason = 'done']) {}
}

/// How long the screen's thread could do nothing else: the gaps of a 4 ms timer.
class _Meter {
  _Meter(this.log, this.chain) {
    Timer.periodic(const Duration(milliseconds: 4), (_) => _beat());
    Timer.periodic(const Duration(seconds: 1), (_) => tick.value++);
    Timer.periodic(const Duration(seconds: 10), (_) => _tell(line));
    WidgetsBinding.instance.addTimingsCallback((all) {
      for (final t in all) {
        _build = max(_build, t.buildDuration.inMilliseconds);
        _raster = max(_raster, t.rasterDuration.inMilliseconds);
      }
    });
  }
  final File log;
  final _Chain chain;
  final Stopwatch _clock = Stopwatch()..start();
  final ValueNotifier<int> tick = ValueNotifier(0);
  int _last = 0, longest = 0, over = 0, _recent = 0, _build = 0, _raster = 0;
  String keys = '';

  void _tell(String said) {
    // ignore: avoid_print
    print('SHEAR-TEST $said');
    log.writeAsString('$said\n', mode: FileMode.append);
  }

  Future<void> checkKeys() async {
    if (keys == 'keys ...') return;
    keys = 'keys ...';
    keys = await Isolate.run(_keys);
    _tell(keys);
  }

  void _beat() {
    final now = _clock.elapsedMilliseconds, gap = now - _last;
    _last = now;
    // Asleep behind a dark screen is no block: the system stopped the whole app.
    if (gap > 60000) return;
    longest = max(longest, gap);
    _recent = max(_recent, gap);
    if (gap > 100) over++;
  }

  void zero() => longest = over = 0;

  String get line {
    final r = _recent, b = _build, d = _raster;
    _recent = _build = _raster = 0;
    return '${DateTime.now().toUtc().toIso8601String().substring(0, 19)}Z longest=$longest over100=$over last10s=$r frame_build=$b frame_draw=$d chain=${chain.tip} rss_mb=${ProcessInfo.currentRss >> 20} peak_mb=${ProcessInfo.maxRss >> 20}';
  }
}

// The library's key and the Dart package's for the same password and salt, on this device, and how long each takes.
Future<String> _keys() async {
  final lib = ShearSodiumArgon.tryLoad();
  if (lib == null) return 'keys: NO LIBRARY';
  const all = ['', 'a', madeUpPassword, 'пароль-кошелька', '钱包的密码', 'caf\u00e9-passe', 'cafe\u0301-passe', 'smile\u{1F600}', '  lead and trail  '];
  var same = 0, native = 0, dart = 0;
  for (final (i, pw) in [...all, 'long password ' * 400].indexed) {
    final salt = Uint8List.fromList([for (var k = 0; k < 16; k++) (i * 37 + k * 101) & 255]);
    final clock = Stopwatch()..start();
    final a = lib.key(utf8.encode(pw), salt, memoryKib: shewallArgonMemoryKib, iterations: shewallArgonIters, parallel: shewallArgonParallel, length: shewallArgonKeyLen);
    native += clock.elapsedMilliseconds;
    clock.reset();
    final b = await shearPasswordKeyDart(pw, salt);
    dart += clock.elapsedMilliseconds;
    if (a != null && base64.encode(a) == base64.encode(b)) same++;
  }
  final n = all.length + 1;
  return 'keys: $same of $n the same, ${native ~/ n} ms and ${dart ~/ n} ms each';
}

class _Strip extends StatelessWidget {
  const _Strip(this.meter);
  final _Meter meter;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: meter.tick,
        builder: (_, _, _) => GestureDetector(
          onLongPress: meter.zero,
          onDoubleTap: meter.checkKeys,
          child: Container(
            color: meter.over == 0 ? const Color(0xFF14532D) : const Color(0xFF7F1D1D),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              'TEST  longest ${meter.longest} ms  over 100 ms: ${meter.over}  chain ${meter.chain.tip}  ${ProcessInfo.currentRss >> 20} MB  ${meter.keys}',
              style: const TextStyle(color: Colors.white, fontSize: 11, decoration: TextDecoration.none),
            ),
          ),
        ),
      );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ShearSession.defaultStore(), folder = store.parent;
  // Never the place of a real wallet: beside the program, or in the folder Android gives this app id alone.
  final own = p.join(p.dirname(Platform.resolvedExecutable), 'test-data');
  final apart = Platform.isAndroid ? RegExp(r'\.test\d+/').hasMatch(store.path) : p.isWithin(own, store.path);
  if (!apart) {
    stderr.writeln('TEST BUILD: not a place of its own, nothing was read or written');
    exit(3);
  }
  if (!store.existsSync()) {
    folder.createSync(recursive: true);
    // A big one comes in pieces, so that laying it down needs little memory. Written beside its place, then moved.
    const pieces = int.fromEnvironment('MADE_UP_PIECES');
    final part = File('${store.path}.laying')..writeAsBytesSync(const []);
    for (var i = 0; i < (pieces == 0 ? 1 : pieces); i++) {
      final made = await rootBundle.load('assets/made-up/session.json${pieces == 0 ? '' : '.$i'}');
      part.writeAsBytesSync(made.buffer.asUint8List(made.offsetInBytes, made.lengthInBytes), mode: FileMode.append, flush: true);
    }
    part.renameSync(store.path);
  }
  final begun = File('${folder.path}/begun.txt');
  if (!begun.existsSync()) begun.writeAsStringSync('${DateTime.now().millisecondsSinceEpoch}');
  final chain = _Chain(
    jsonDecode(await rootBundle.loadString('assets/made-up/chain.json', cache: false)) as Map<String, dynamic>,
    DateTime.fromMillisecondsSinceEpoch(int.parse(begun.readAsStringSync())),
    BigInt.parse(const String.fromEnvironment('MADE_UP_GENESIS_MS')),
  );
  final meter = _Meter(File('${folder.path}/rounds.txt'), chain);
  runApp(Directionality(
    textDirection: TextDirection.ltr,
    child: Column(children: [
      SafeArea(bottom: false, child: Align(alignment: Alignment.centerLeft, child: _Strip(meter))),
      Expanded(child: ShearWalletApp(
        newChain: true,
        qrConnect: (_) async => _Node(chain),
        // No pool and no VPN app: a test wallet asks nobody.
        qrMinerStatsFetch: (_) async => throw const SocketException('test build'),
        qrPickupFetch: (_) async => throw const SocketException('test build'),
        privacyVpnLink: QrPrivacyVpnLink(dial: () async => throw const SocketException('test build')),
        openUrl: (_) async => false,
      )),
    ]),
  ));
}
