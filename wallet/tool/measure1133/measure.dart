// Times what the wallet does on the thread that also draws the screen. See README.md.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrItemDigest;
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_history.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart' show QrDeliveryKeys;
import 'package:shear_wallet/qr/qr_open_off_ui.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_share_pickup_box.dart';
import 'package:shear_wallet/qr/qr_state_text.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart' show QrNodeAddress;
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart' show QrWaitingAnswer, QrWaitingSource;

import '../test/qr_pickup_fakes.dart';
import '../test/support/qr_test_chain.dart';

const _password = 'made-up-wallet-1';
const _tag = 'madeup0000000001';
const _extra = 60; // blocks after the wallet's tip, for the wallet to read
const _deep = 1056; // blocks after the bulk: every kept state then holds every note

String _hex(List<int> b) => qrHexOf(Uint8List.fromList(b));

// ---- shares ----

Uint8List _secret(int i, int kind) {
  final s = Uint8List(32)..[31] = kind;
  ByteData.sublistView(s).setUint32(0, i + 1);
  return s;
}

({String text, List<Uint8List> cms}) _shares(Uint8List claimTag, int n, int kind) {
  final cms = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final s = _secret(i, kind);
    cms.add(qrShareCommit(claimTag, s));
    lines.writeln(jsonEncode({'s': _hex(s), 'commitment': _hex(cms.last)}));
  }
  return (text: lines.toString(), cms: cms);
}

// ---- the node: the chain's headers and its last blocks, up to a height the caller moves ----

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.headersAll, this.served, this.tipNow);
  final List<Uint8List> headersAll;
  final Map<int, Uint8List> served;
  int Function() tipNow;
  int taken = 0;
  void Function(Map<String, Object?> item)? given;
  // How long an ask takes on the link, and a hand-in until the node has checked its proof.
  Duration link = Duration.zero, answer = Duration.zero;
  // Never in the asker's own turn: an answer comes over a socket.
  Future<void> _wait(Duration d) => Future<void>.delayed(d);
  int _end(int from, int tip) => min(from + qrWalletRange - 1, tip);

  @override
  Future<QrWalletStatus> hello() async {
    await _wait(link);
    return QrWalletStatus(tipNow(), qrWalletRange, testRegtest.genesis.timeMs);
  }

  @override
  Future<List<Uint8List>> headers(int from) async {
    await _wait(link);
    return [for (var h = from; h <= _end(from, tipNow()); h++) headersAll[h - 1]];
  }

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    await _wait(link);
    return [for (var h = from; h <= _end(from, tipNow()); h++) QrWalletBlock(h, qrWireDecode(served[h]!), null)];
  }

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    await _wait(link + answer);
    taken += 1;
    given?.call(item);
    return const QrSubmitAnswer(true, null);
  }

  @override
  void close([String reason = 'done']) {}
}

class _Side implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  _Side(this.n);
  final _Node n;
  bool _out1 = false, _closed = false;
  static int most = 0, live = 0;
  bool _counted = false;
  Future<T> _ask<T>(Future<T> Function() f) async {
    if (_closed) throw QrError('qr_wallet_closed');
    if (_out1) throw StateError('two asks at once on one link');
    _out1 = true;
    if (!_counted) {
      _counted = true;
      if (++live > most) most = live;
    }
    try {
      return await f();
    } finally {
      _out1 = false;
    }
  }

  @override
  Future<QrWalletStatus> hello() => _ask(n.hello);
  @override
  Future<List<Uint8List>> headers(int from) => _ask(() => n.headers(from));
  @override
  Future<List<QrWalletBlock>> scan(int from) => _ask(() => n.scan(from));
  @override
  Future<QrWaitingAnswer> waiting() => _ask(() async {
        await n._wait(n.link);
        return QrWaitingAnswer(n.tipNow(), const []);
      });
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) => _ask(() => n.submit(item));
  @override
  void close([String reason = 'done']) {
    if (_counted && !_closed) live -= 1;
    _closed = true;
  }
}

// ---- the meter ----

int _kb(String field) {
  for (final l in File('/proc/self/status').readAsLinesSync()) {
    if (l.startsWith('$field:')) return int.parse(RegExp(r'\d+').firstMatch(l)!.group(0)!);
  }
  return 0;
}

void _out(Map<String, Object?> line) => stdout.writeln('M ${jsonEncode(line)}');
double _ms(Stopwatch w) => (w.elapsedMicroseconds / 100).round() / 10;

/// Runs `work` and tells how long the thread could do nothing else: the gaps of a 2 ms timer.
Future<T> _phase<T>(String name, FutureOr<T> Function() work, {Map<String, Object?> Function(T got)? more}) async {
  await Future<void>.delayed(const Duration(milliseconds: 60));
  final before = _kb('VmRSS');
  File('/proc/self/clear_refs').writeAsStringSync('5'); // the high mark of memory starts here
  final clock = Stopwatch()..start();
  var last = 0;
  final gaps = <int>[];
  void beat() {
    final now = clock.elapsedMicroseconds;
    gaps.add(now - last);
    last = now;
  }

  final timer = Timer.periodic(const Duration(milliseconds: 2), (_) => beat());
  final got = await work();
  final wall = _ms(clock);
  await Future<void>.delayed(const Duration(milliseconds: 10));
  timer.cancel();
  final over = gaps.where((g) => g > 100000).toList()..sort((a, b) => b - a);
  _out({
    'phase': name,
    'wall_ms': wall,
    'longest_ms': (gaps.isEmpty ? 0 : gaps.reduce(max)) / 1000,
    'blocks_over_100ms': over.length,
    'over_100ms_sum': over.fold(0, (s, g) => s + g) / 1000,
    'blocks_over_16ms': gaps.where((g) => g > 16000).length,
    'top': [for (final g in over.take(6)) (g / 1000).round()],
    'rss_before_mb': before ~/ 1024,
    'rss_peak_mb': _kb('VmHWM') ~/ 1024,
    ...?more?.call(got),
  });
  return got;
}

/// One piece of work that never lets go of the thread: its own time is the block.
T _piece<T>(String name, T Function() work, [Map<String, Object?> Function(T got)? more]) {
  final w = Stopwatch()..start();
  final got = work();
  w.stop();
  _out({'piece': name, 'ms': _ms(w), ...?more?.call(got)});
  return got;
}

// ---- make ----

Future<void> _make(String dir, int notes, int credits, int shares) async {
  Directory(dir).createSync(recursive: true);
  final session = ShearSession(store: File('$dir/session.json'));
  await session.loadOrCreate();
  await session.setPassword(_password);
  final keys = QrWalletKeys.fromSeed(session.identity!.seedBytes);
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  final spent = _shares(claimTag, notes, 1), open = _shares(claimTag, shares, 2), later = _shares(claimTag, _extra, 3);

  final maker = testLedger(keys)..importMinedShares(spent.text + open.text + later.text);
  final chain = TestChain([maker], testRegtest.genesis);
  var strangers = 0;
  Map<String, Object> credit(Uint8List cm, int i) => {'amount': testShe ~/ BigInt.from(7 + i % 5), 'commitment': cm};
  Map<String, Object> stranger() {
    final cm = Uint8List(qrDigestLen)..[47] = 0xee;
    ByteData.sublistView(cm).setUint32(0, ++strangers);
    return credit(cm, strangers);
  }

  chain.empty(9);
  // The notes: each a claim the product's builder makes, of one credited share.
  for (var at = 0; at < notes; at += 100) {
    final end = min(at + 100, notes);
    chain.add(credits: [for (var i = at; i < end; i++) credit(spent.cms[i], i)]);
    chain.add(items: [
      for (final p in [for (final s in maker.claimableShares) s.position]) qrBuildClaim(ledger: maker, fee: testLevy, book: testBook, positions: [p]).wireItem(Uint8List(0)),
    ]);
  }
  // The chain's other credits, this wallet's unclaimed shares among them; then blocks of 6 as the chain has them.
  final bulk = credits - notes - 6 * _deep;
  if (bulk < shares) throw StateError('too few credits');
  var mine = 0;
  for (var done = 0; done < bulk;) {
    final n = min(250, bulk - done);
    final own = min(shares - mine, max(1, (shares * n / bulk).ceil()));
    chain.add(credits: [
      for (var i = 0; i < own; i++) credit(open.cms[mine + i], i),
      for (var i = own; i < n; i++) stranger(),
    ]);
    mine += own;
    done += n;
  }
  if (mine != shares) throw StateError('shares left over: $mine of $shares');
  for (var i = 0; i < _deep; i++) {
    chain.add(credits: [for (var k = 0; k < 6; k++) stranger()]);
  }
  final tip = chain.height;
  for (var i = 0; i < _extra; i++) {
    chain.add(credits: [credit(later.cms[i], i), for (var k = 0; k < 5; k++) stranger()]);
  }
  stdout.writeln('chain $tip blocks');

  final from = tip - 64;
  final served = {for (var h = 1; h <= chain.height; h++) h: qrWireEncode((chain.blocks[h - 1].served! as Map).cast<String, Object?>())};
  final headers = [for (final b in chain.blocks) b.header];
  Map<String, Object?>? kept;
  final w = qrOpenWallet(
    seed: session.identity!.seedBytes,
    network: testRegtest,
    saved: null,
    nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
    connect: (_) async => _Node(headers, served, () => tip),
    save: (s) async => kept = s,
    hash: (_) => null,
    nowMs: () => testNow,
  );
  final c = w.controller;
  await c.importMinedShares(spent.text + open.text + later.text);
  await c.round(timed: false);
  await c.saveState();
  final ledger = c.sync.ledger;
  if (c.phase != QrWalletPhase.atTip || ledger.height != tip) throw StateError('not at the tip: ${c.lastFault}');
  if (ledger.notes.length != notes || ledger.claimableShares.length != shares) throw StateError('${ledger.notes.length} notes, ${ledger.claimableShares.length} shares');
  session.qrState = jsonDecode(jsonEncode(kept)) as Map<String, dynamic>;
  await session.persist();
  File('$dir/chain.json').writeAsStringSync(jsonEncode({
    'tip': tip,
    'headers': [for (final h in headers) base64.encode(h)],
    'served': {for (final e in served.entries) if (e.key > from) '${e.key}': base64.encode(e.value)},
  }));
  _out({
    'made': dir,
    'notes': notes,
    'credits': ledger.claimTree.size,
    'shares_open': shares,
    'shares_held': notes + shares + _extra,
    'blocks': tip,
    'kept_states': (kept!['snaps'] as Map).length,
    'file_mb': (File('$dir/session.json').lengthSync() / 1e5).round() / 10,
    'spendable': '${c.spendable}',
    'claimable': '${c.claimable}',
  });
  c.dispose();
}

// ---- the open wallet, as main.dart opens it (_qrJoin and _openPickup) ----

class _App {
  _App(this.dir, {Directory? left}) {
    final j = jsonDecode(File('$dir/chain.json').readAsStringSync()) as Map<String, dynamic>;
    tip = j['tip'] as int;
    node = _Node(
      [for (final h in j['headers'] as List) base64.decode(h as String)],
      {for (final e in (j['served'] as Map).entries) int.parse(e.key as String): base64.decode(e.value as String)},
      () => tip,
    );
    final work = left ?? (Directory('$dir/work-$pid')..createSync());
    file = File('${work.path}/session.json');
    if (left == null) File('$dir/session.json').copySync(file.path);
    session = ShearSession(store: file);
  }
  final String dir;
  late int tip;
  late final _Node node;
  late final File file;
  late final ShearSession session;
  late final QrOpenWallet w;
  QrWalletController get c => w.controller;
  QrWalletLedger get ledger => c.sync.ledger;

  int saves = 0;
  bool tellWhy = false;
  Future<void> lastSave = Future.value();
  int proofs = 0;
  Duration proofTime = Duration.zero;
  int? failAt;

  Future<void> unlock() async {
    await session.loadOrCreate();
    await session.unlock(_password);
  }

  Future<void> open() async {
    Future<void> keep(QrStateText state) async {
      session.qrStateText = state;
      await session.persist();
    }

    w = await qrOpenWalletOffUi(
      seed: session.identity!.seedBytes,
      network: testRegtest,
      saved: session.qrStateText,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => _Side(node),
      // main.dart _qrJoin, word for word.
      save: (state) => throw StateError('the app hands over text'),
      saveText: (state) {
        saves += 1;
        if (tellWhy) _out({'save': saves, 'for': '${StackTrace.current}'.split('\n').where((l) => l.contains('QrWalletController.')).map((l) => l.replaceAll(RegExp(r'^#\d+\s+|\s*\(.*'), '').split('.').last).join(' < ')});
        return lastSave = keep(state);
      },
      hash: (_) => null,
      openOff: qrOpenNotesOffUi,
      breath: () => Future<void>.delayed(Duration.zero),
      nowMs: () => testNow,
      hold: true,
      prove: prove,
      outbox: session.qrOutbox,
    );
    if (w.startedAgain != null) throw StateError('the file did not open: ${w.startedAgain}');
  }

  Future<Uint8List> prove(Map<String, Object?> inputs) async {
    final n = proofs++;
    // Never in the asker's own turn: the app's proof comes from another process (qr_prover.dart).
    await Future<void>.delayed(proofTime);
    if (n == failAt) throw QrError('qr_prover_exit');
    return Uint8List(200000);
  }

  // main.dart _openPickup: the shares and the place in the box in one save.
  Future<void> takePage(String text, QrPickupCursor cursor) => c.importMinedShares(text, withSave: () => session.fluxPickup = {'name': 'made-up', ...cursor.toJson()});

  Future<void> saveCursor(QrPickupCursor cursor) async {
    session.fluxPickup = {'name': 'made-up', ...cursor.toJson()};
    saves += 1;
    await (lastSave = session.persist());
  }

  void clean() => file.parent.deleteSync(recursive: true);
}

Future<QrPickupRead> _read(_App a, PickupBox box, QrDeliveryKeys pickup, Uint8List claimTag, QrPickupCursor? at, {bool take = true}) => qrPickupReadBox(
      fetch: box.fetch,
      poolAddress: 'https://pool.example',
      workerTag: _tag,
      keys: pickup,
      claimTag: claimTag,
      cursor: at,
      import: take ? a.c.importMinedShares : (_) async {},
      saved: take ? a.saveCursor : null,
      page: take ? a.takePage : null,
    );

// Pieces timed alone, each in a function that ends: what they make (the whole file as maps, several times the wallet's
// own size) must not stay held by the waiting run. The app holds none of it, and the memory cleaner's work on it was
// counted as the wallet's.
void _keptPieces(_App a) {
  final saved = a.session.qrStateText!.decode();
  _piece('J1 the ledger of the file', () => QrLedgerSnapshot.fromJson(saved['ledger'], a.w.keys));
  _piece('J1 its kept states', () {
    for (final s in (saved['snaps'] as Map).values) {
      QrLedgerSnapshot.fromJson(s, a.w.keys);
    }
  }, (_) => {'states': (saved['snaps'] as Map).length});
}

void _savePieces(_App a) {
  final state = _piece('J2 part: the state is built', () => a.c.sync.toJson());
  final text = _piece('J2 part: written as text', () => jsonEncode(state), (t) => {'mb': (t.length / 1e5).round() / 10});
  _piece('J2 part: read back from text', () => jsonDecode(text));
}

Future<void> _run(String dir) async {
  final a = _App(dir);
  final hash = Stopwatch()..start();
  final two = [Uint8List(48), Uint8List(48)];
  for (var i = 0; i < 20000; i++) {
    qrH('node', two);
  }
  _out({'dir': dir, 'hash_us': hash.elapsedMicroseconds / 20000, 'load': File('/proc/loadavg').readAsStringSync().trim()});

  await _phase('unlock', a.unlock);
  // What the shell does as the wallet is entered (main.dart, _enterWallet), piece by piece.
  final id = a.session.identity!, book = ShearLedger(pool: ShearPoolClient());
  _piece('enter: prepared', book.prepareFullWalletUnlock);
  await _phase('enter: the keys worked out beside', () => prepareIdentityBind(id));
  _piece('enter: the identity bound', () => book.bindIdentity(id));
  _piece('enter: the identity bound again', () => book.bindIdentity(id));
  _piece('enter: the vault', () => book.bindVaultDest(restFrame: id.address, viewKey: id.viewKey));
  _piece('enter: the pay code', () => id.paymentCodeFull);
  _piece('enter: the pay code again', () => id.paymentCodeFull);
  await _phase('J1 open', a.open);
  _keptPieces(a);
  await _phase('first round, no new block', () => a.c.round(timed: false), more: (_) => {'phase_now': a.c.phase.name, 'saves': a.saves});

  // What a redraw asks for.
  final history = QrHistoryCache();
  void figures() => [a.c.spendable, a.c.pending, a.c.anchoring, a.c.claimable, a.c.locked];
  _piece('J5 claim list, first ask after a change', () => a.ledger.claimableShares, (l) => {'shares': l.length});
  _piece('J5 claimableLeft', () => a.c.claimableLeft);
  _piece('J5 claimNext', () => a.c.claimNext);
  _piece('redraw: the figures, first', figures);
  _piece('redraw: the figures, again', figures);
  _piece('redraw: history rows, first', () => history.rows(a.ledger, timeAt: a.c.sync.timeMsAt), (r) => {'rows': r.length});
  _piece('redraw: history rows, again', () => history.rows(a.ledger, timeAt: a.c.sync.timeMsAt));

  // Blocks, with no save: five, then on to the next kept state.
  Future<void> follow() async {
    final r = await a.c.sync.follow(a.node, work: QrWorkPolicy.trustedNode());
    if (!r.ok) throw StateError('follow: ${r.reason}');
  }

  for (var i = 0; i < 5; i++) {
    if ((a.tip + 1) % qrWalletRange == 0) a.tip += 1;
    a.tip += 1;
    await _phase('J7 one block', follow);
  }
  a.tip += qrWalletRange - 1 - a.tip % qrWalletRange;
  await _phase('J7 up to the kept state', follow);
  a.tip += 1;
  await _phase('J7 the block of a kept state', follow, more: (_) => {'height': a.ledger.height});
  final header = a.node.headersAll[a.ledger.height], block = qrWireDecode(a.node.served[a.ledger.height + 1]!);
  _piece('J7 openJob alone', () => a.ledger.openJob(a.ledger.height + 1, header, block));

  // A save, whole and in its parts.
  await _phase('J2 a save', () async {
    await a.c.saveState();
  }, more: (_) => {'file_mb': (a.file.lengthSync() / 1e5).round() / 10});
  _savePieces(a);
  await _phase('J2 part: the session file', a.session.persist);
  a.tip += 1;
  await _phase('a new block at the tip, as the app takes it', () async {
    await a.c.round(timed: false);
    await a.lastSave;
  });

  // Pickup: a page of 256, and one share.
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(a.w.keys.sk));
  final pickup = qrPickupKeys(a.w.keys.seed);
  final box = PickupBox('0123456789abcdef');
  await box.take(PickupMiner(claimTag, pickup, 5), 256);
  await _phase('J3 part: 256 receipts opened, nothing kept', () => _read(a, box, pickup, claimTag, null, take: false), more: (r) => {'shares': r.shares});
  var had = a.saves;
  final read = await _phase('J3 a page of 256', () => _read(a, box, pickup, claimTag, null), more: (r) => {'shares': r.shares, 'saves': a.saves - had});
  await box.take(PickupMiner(claimTag, pickup, 6), 1);
  had = a.saves;
  await _phase('J3 a page of 1', () => _read(a, box, pickup, claimTag, read.cursor), more: (r) => {'shares': r.shares, 'saves': a.saves - had});

  // A claim, and a run of claims whose third proof fails.
  if (a.ledger.claimableShares.length >= 26) {
    final next = a.c.claimNext;
    _piece('J4 part: the paths of 26 shares', () => a.ledger.claimAnchorPaths(next), (_) => {'credits': a.ledger.claimTree.size});
    _piece('J4 part: the claim built', () => qrBuildClaim(ledger: a.ledger, fee: testLevy, book: testBook, positions: next));
    had = a.saves;
    await _phase('J4 one claim, proof left out', () => a.c.claim(fee: testLevy, book: testBook, prove: a.prove), more: (_) => {'saves': a.saves - had, 'taken': a.node.taken});
    a.failAt = a.proofs + 2;
    had = a.saves;
    final want = (a.ledger.claimableShares.length - 26 + 25) ~/ 26;
    await _phase('J6 claim all, third proof fails', () => a.c.claimAll(fee: testLevy, book: testBook, prove: a.prove),
        more: (l) => {'claims_wanted': want, 'claims_made': l.length, 'fault': a.c.claimFault, 'saves': a.saves - had});
  }

  // Closed in the middle of a save, the program left running.
  await _phase('J8 closed during a save', () async {
    final clock = Stopwatch()..start();
    final saving = a.c.saveState();
    await Future<void>.delayed(Duration.zero);
    a.c.dispose();
    final closed = _ms(clock);
    await saving;
    return (closed, _ms(clock));
  }, more: (t) => {'dispose_back_ms': t.$1, 'save_landed_ms': t.$2});
  a.clean();
}

/// The program ends as soon as the new file is being written: what stays in the folder.
Future<void> _kill(String dir) async {
  final a = _App(dir);
  await a.unlock();
  await a.open();
  final folder = a.file.parent;
  final clock = Stopwatch()..start();
  unawaited(a.c.saveState());
  Timer.periodic(const Duration(milliseconds: 1), (_) {
    final parts = folder.listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')).toList();
    if (parts.isEmpty && clock.elapsed < const Duration(minutes: 2)) return;
    // Written at once: a line to stdout is lost when the program ends here.
    File('$dir/killed.jsonl').writeAsStringSync('M ${jsonEncode({'phase': 'J8 the program ends during the write', 'tmp_seen': parts.length, 'after_ms': _ms(clock)})}\n', mode: FileMode.append);
    exit(0);
  });
  await Completer<void>().future; // the timer ends the program
}

/// What is there after [_kill]: does the wallet open, and is the part file still there.
Future<void> _after(String dir) async {
  for (final d in Directory(dir).listSync().whereType<Directory>().where((d) => d.path.contains('/work-'))) {
    int tmps() => d.listSync().where((f) => f.path.endsWith('.tmp')).length;
    final before = tmps();
    final s = ShearSession(store: File('${d.path}/session.json'));
    await s.loadOrCreate();
    await s.unlock(_password);
    final mb = d.listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')).fold(0, (n, f) => n + f.lengthSync()) / 1e6;
    await s.persist();
    _out({'phase': 'J8 opened after', 'tmp_before': before, 'tmp_mb': mb.round(), 'tmp_after_open_and_save': tmps(), 'state_there': s.qrState != null});
    d.deleteSync(recursive: true);
  }
}

/// Killed `ms` after its work began, blocks, saves, a pickup and claims all at once: no goodbye, as a power cut to
/// the program. What was true by then is in facts.txt, written before the wallet could go on.
Future<void> _cut(String dir, int ms) async {
  final a = _App(dir);
  await a.unlock();
  await a.open();
  final facts = File('${a.file.parent.path}/facts.txt');
  void fact(String s) => facts.writeAsStringSync('$s\n', mode: FileMode.append, flush: true);
  fact('begun');
  a.node.given = (item) => fact('given ${_hex(qrItemDigest(item, testBook))}');
  Timer(Duration(milliseconds: ms), () => Process.killPid(pid, ProcessSignal.sigkill));
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(a.w.keys.sk)), pickup = qrPickupKeys(a.w.keys.seed);
  final box = PickupBox('0123456789abcdef');
  final miner = PickupMiner(claimTag, pickup, 8);
  final first = a.tip;
  final blocks = Timer.periodic(const Duration(milliseconds: 400), (t) => a.tip = min(first + t.tick, first + _extra - 2));
  a.c.start(every: const Duration(milliseconds: 100));
  a.proofTime = const Duration(milliseconds: 20);
  unawaited(() async {
    QrPickupCursor? at;
    while (true) {
      await box.take(miner, 3);
      at = (await _read(a, box, pickup, claimTag, at)).cursor;
      fact('place ${at.next}');
    }
  }());
  while (true) {
    if (a.c.phase == QrWalletPhase.atTip && a.c.claimNext.isNotEmpty) {
      try {
        await a.c.claim(fee: testLevy, book: testBook, prove: a.prove);
      } on QrError catch (e) {
        fact('claim ${e.reason}');
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (!blocks.isActive) return;
  }
}

/// Every wallet [_cut] left behind, opened: nothing that was true is lost.
Future<void> _whole(String dir) async {
  final base = _App(dir);
  await base.unlock();
  await base.open();
  List<String> notes(_App a, int upTo) => [for (final n in a.ledger.notes) if (n.height <= upTo) '${n.position} ${n.value} ${n.height}'];
  int shares(_App a) => ((a.session.qrStateText!.decode()['ledger'] as Map)['shares'] as List).length;
  final height = base.ledger.height, want = notes(base, height).join('/'), had = shares(base), credited = base.ledger.claimableShares.length;
  base.c.dispose();
  base.clean();
  var opened = 0, wrong = 0, withPart = 0, mostClaims = 0, mostPlace = 0;
  for (final d in Directory(dir).listSync().whereType<Directory>().where((d) => d.path.contains('/work-'))) {
    int parts() => d.listSync().where((f) => f.path.endsWith('.tmp')).length;
    final faults = <String>[];
    if (parts() > 0) withPart += 1;
    final facts = File('${d.path}/facts.txt').readAsLinesSync();
    try {
      final a = _App(dir, left: d);
      await a.unlock();
      if (parts() > 0) faults.add('a part file stays');
      final place = (a.session.fluxPickup?['next'] as int?) ?? 0, more = shares(a) - had;
      final said = facts.where((f) => f.startsWith('place ')).map((f) => int.parse(f.substring(6))).fold(0, max);
      if (more != place) faults.add('$more shares picked up, the place is $place');
      if (place < said) faults.add('the place was $said and is $place');
      await a.open(); // throws when the file is refused
      if (a.ledger.height < height) faults.add('height ${a.ledger.height}');
      if (notes(a, height).join('/') != want) faults.add('the notes');
      if (a.ledger.claimableShares.length < credited) faults.add('${a.ledger.claimableShares.length} claimable shares of $credited');
      final known = {for (final t in a.c.handedTxs) _hex(t.digest)}, given = {for (final f in facts) if (f.startsWith('given ')) f.substring(6)};
      if (given.difference(known).isNotEmpty) faults.add('a claim the node has is not known');
      final held = [for (final t in a.c.handedTxs) ...t.shares];
      if (held.toSet().length != held.length) faults.add('a share in two claims');
      a.tip = height + 40;
      for (var i = 0; i < 20 && a.ledger.height < a.tip; i++) {
        await a.c.round(timed: false);
      }
      if (a.c.phase != QrWalletPhase.atTip || a.ledger.height != a.tip) faults.add('reads on to ${a.ledger.height}: ${a.c.lastFault}');
      mostClaims = max(mostClaims, given.length);
      mostPlace = max(mostPlace, place);
      a.c.dispose();
      await a.lastSave;
    } catch (e) {
      faults.add('$e');
    }
    opened += 1;
    if (faults.isNotEmpty) {
      wrong += 1;
      _out({'cut': d.path.split('/').last, 'wrong': faults, 'last': facts.last});
    }
    d.deleteSync(recursive: true);
  }
  _out({'phase': 'cut and opened', 'opened': opened, 'wrong': wrong, 'with_part_file': withPart, 'most_claims': mostClaims, 'most_place': mostPlace});
  if (wrong > 0 || opened == 0) exit(1);
}

/// The open wallet for `seconds`, blocks coming by the clock (90 s apart on average, drawn from a fixed seed).
/// `parts`: any of pickup, flux, claims, and answer<seconds>: the node's link takes 0.15 s an ask and a hand-in
/// is answered after so long (without it the node answers at once);
/// why: who asked for each save.
Future<void> _live(String dir, int seconds, Set<String> parts) async {
  final a = _App(dir);
  await a.unlock();
  await a.open();
  final draw = Random(20261229), first = a.tip;
  final due = <double>[];
  for (var t = 20.0; t < seconds && due.length < _extra - 2;) {
    due.add(t);
    t += -90 * log(1 - draw.nextDouble());
  }
  final clock = Stopwatch()..start();
  double now() => clock.elapsedMilliseconds / 1000;
  a.node.tipNow = () => first + due.where((t) => t <= now()).length;

  final readAt = <int, double>{};
  a.c.addListener(() {
    for (var h = a.ledger.height; h > first && !readAt.containsKey(h); h--) {
      readAt[h] = now();
    }
  });
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(a.w.keys.sk));
  final pickup = qrPickupKeys(a.w.keys.seed);
  final box = PickupBox('0123456789abcdef');
  final miner = PickupMiner(claimTag, pickup, 7);
  a.proofTime = const Duration(milliseconds: 13800); // measured 28 Dec, 4 threads

  a.tellWhy = parts.contains('why');
  for (final p in parts) {
    if (!p.startsWith('answer')) continue;
    a.node.link = const Duration(milliseconds: 150);
    a.node.answer = Duration(seconds: int.parse(p.substring(6)));
  }

  await _phase('live ${parts.join('+')}', () async {
    a.c.start();
    final timers = <Timer>[];
    QrAutoClaim? auto;
    if (parts.contains('claims')) {
      auto = QrAutoClaim(controller: a.c, levy: testLevy, claim: () => a.c.claim(fee: testLevy, book: testBook, prove: a.prove))..set(true);
    }
    if (parts.contains('flux')) {
      timers.add(Timer.periodic(const Duration(seconds: 1), (_) {
        auto?.look();
        a.c.claimable;
        a.c.claimableLeft;
      }));
    }
    if (parts.contains('pickup')) {
      QrPickupCursor? at;
      var busy = false;
      timers.add(Timer.periodic(const Duration(seconds: 5), (_) async {
        if (busy) return;
        busy = true;
        await box.take(miner, 1);
        at = (await _read(a, box, pickup, claimTag, at)).cursor;
        busy = false;
      }));
    }
    await Future<void>.delayed(Duration(seconds: seconds) - clock.elapsed);
    for (final t in timers) {
      t.cancel();
    }
    auto?.dispose();
  }, more: (_) {
    // How far behind in each second, from the times the blocks came and were read.
    final behind = <int, int>{};
    for (var s = 0; s < seconds; s++) {
      final chain = due.where((t) => t <= s).length, mine = readAt.values.where((t) => t <= s).length;
      behind[chain - mine] = (behind[chain - mine] ?? 0) + 1;
    }
    final late = [for (var i = 0; i < due.length; i++) ((readAt[first + i + 1] ?? double.infinity) - due[i])];
    return {
      'seconds': seconds,
      'blocks': due.length,
      'seconds_behind_by_blocks': {for (final k in behind.keys.toList()..sort()) '$k': behind[k]},
      'read_after_s': [for (final l in late) l.isFinite ? (l * 10).round() / 10 : null],
      'links_most': _Side.most,
      'saves': a.saves,
      'claims': a.node.taken,
      // The wallet's own merging, after five to ten quiet minutes with more than eight notes.
      'merges': a.c.handedTxs.where((t) => t.kind == 'merge').length,
    };
  });
  a.c.dispose();
  await a.lastSave.catchError((_) {});
  a.clean();
}

Future<void> main(List<String> args) async {
  switch (args) {
    case ['make', final dir, final n, final c, final s]:
      await _make(dir, int.parse(n), int.parse(c), int.parse(s));
    case ['run', final dir]:
      await _run(dir);
    case ['kill', final dir]:
      await _kill(dir);
    case ['after', final dir]:
      await _after(dir);
    case ['cut', final dir, final ms]:
      await _cut(dir, int.parse(ms));
    case ['whole', final dir]:
      await _whole(dir);
    case ['live', final dir, final s, final parts]:
      await _live(dir, int.parse(s), parts.split('+').toSet());
    default:
      stderr.writeln('see README.md');
      exit(64);
  }
  exit(0);
}
