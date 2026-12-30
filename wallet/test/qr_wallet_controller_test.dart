// What the open wallet shows for Spendable on the new chain (the Owner's rule: the first thing a
// wallet shows, what a send can actually use, never painted; C-519; an open wallet is never left
// behind the tip). The figure is a number only once a follow of the best placed node has reached
// its tip; until then, when a follow fails, or when the wallet is more than a range behind, it
// is "Syncing…", and with no node answering it says so. A node that lies is left for the next
// one in the same round and not asked again. Each round that moves the wallet saves it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/shear_units.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource {
  /// The chain's start the node says (PL-11 B); the vector's unless a test gives another.
  BigInt? start;
  _Node(this.blocks, this.tip, {this.delay = Duration.zero});
  final List<Map<String, dynamic>> blocks;
  int tip;
  final Duration delay;
  Set<int> swapped = {};
  Completer<void>? gate;
  bool closed = false;
  int asked = 0;

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async {
    asked++;
    await Future<void>.delayed(delay);
    return QrWalletStatus(tip, qrWalletRange, start ?? _start);
  }

  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    asked++;
    await gate?.future;
    return [
      for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[swapped.contains(h) ? h : h - 1]['served'])), null),
    ];
  }

  @override
  void close([String reason = 'done']) => closed = true;
}

late BigInt _start;

void main() {
  test('the word beside the logo follows the wallet\'s own follow of a node', () {
    expect(qrLinkWord(QrWalletPhase.atTip), 'CONNECTED');
    expect(qrLinkWord(QrWalletPhase.syncing), 'SYNCING');
    expect(qrLinkWord(QrWalletPhase.noNode), 'not connected');
    expect(qrLinkWord(QrWalletPhase.starting), 'not connected');
    expect(qrLinkWord(null), 'not connected');
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  _start = BigInt.parse(g['timeMs'] as String);
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final now = BigInt.parse('9000000000000');
  final keys = QrWalletKeys.fromSeed(qrHexBytes(wallets['aliceRestored']!['seed']));
  final spendable = ((wallets['aliceRestored']!['view'] as Map)['spendable'] as List).cast<String>();
  String figureAt(int h) => '${sheText(BigInt.parse(spendable[h - 1]))} SHE';

  QrWalletSync fresh() =>
      QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.restored(birth: 0)), genesis: genesis, hash: _sha, nowMs: () => now);

  ({QrWalletController c, List<Map<String, Object?>> saved}) controllerOf(Map<QrNodeAddress, _Node> nodes, {Set<QrNodeAddress> down = const {}, bool hold = false}) {
    final saved = <Map<String, Object?>>[];
    final c = QrWalletController(
      sync: fresh(),
      hold: hold,
      nodes: () => nodes.keys.toList(),
      connect: (a) async {
        if (down.contains(a)) throw const SocketException('refused');
        return nodes[a]!;
      },
      save: (state) async => saved.add(jsonDecode(jsonEncode(state)) as Map<String, Object?>),
    );
    return (c: c, saved: saved);
  }

  test('Spendable is a number only at the node\'s tip, and it is the chain\'s figure there', () async {
    final node = _Node(main, 60);
    final w = controllerOf({const QrNodeAddress('seed-a', 30604): node});
    expect(w.c.phase, QrWalletPhase.starting);
    expect(w.c.spendable, isNull);
    expect(qrSpendableFigure(w.c), kQrSpendableSyncing);

    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(qrSpendableFigure(w.c), figureAt(60));
    expect(w.saved.length, 1);
    final back = QrWalletSync.resume(w.saved.last as Map<String, dynamic>, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now);
    expect(back.ledger.height, 60);

    // A round with nothing new saves nothing and keeps the figure.
    await w.c.round();
    expect(w.saved.length, 1);
    expect(qrSpendableFigure(w.c), figureAt(60));

    // A block or a few behind: the figure of the tip it last reached stays while it reads them.
    node.tip = 66;
    node.gate = Completer<void>();
    var pending = w.c.round();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(qrSpendableFigure(w.c), figureAt(60));
    node.gate!.complete();
    await pending;
    expect(qrSpendableFigure(w.c), figureAt(66));

    // More than a range behind: no number until it has caught up.
    node.tip = main.length;
    node.gate = Completer<void>();
    pending = w.c.round();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(w.c.phase, QrWalletPhase.syncing);
    expect(qrSpendableFigure(w.c), kQrSpendableSyncing);
    node.gate!.complete();
    await pending;
    expect(qrSpendableFigure(w.c), figureAt(main.length));
    expect(w.saved.length, 3);
  }, skip: skip);

  test('a node that lies is left for the next one in the same round, and not asked again', () async {
    final liar = _Node(main, main.length, delay: const Duration(milliseconds: 5))..swapped = {30};
    final honest = _Node(main, main.length, delay: const Duration(milliseconds: 120));
    const a = QrNodeAddress('seed-a', 30604), b = QrNodeAddress('seed-b', 30604);
    final w = controllerOf({a: liar, b: honest});
    await w.c.round();
    expect(liar.closed, isTrue);
    expect(w.c.node, b);
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(qrSpendableFigure(w.c), figureAt(main.length));
    expect(w.c.lastFault, startsWith('scan_'));
    final asked = liar.asked;
    await w.c.round();
    expect(liar.asked, asked);
    expect(w.c.node, b);
  }, skip: skip);

  test('with no node answering it says so; a failed follow takes the number away', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 40);
    final down = <QrNodeAddress>{a};
    final w = controllerOf({a: node}, down: down);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.noNode);
    expect(qrSpendableFigure(w.c), kQrSpendableNoNode);
    expect(w.c.spendable, isNull);

    down.clear();
    w.c.forgetFaults();
    await w.c.round();
    expect(qrSpendableFigure(w.c), figureAt(40));

    // The node now serves a body that is not its header's: the number goes, never the old one.
    node
      ..tip = 50
      ..swapped = {45};
    await w.c.round();
    expect(w.c.spendable, isNull);
    expect(qrSpendableFigure(w.c), isNot(figureAt(40)));
    // It did answer: that no node answers is not said of it.
    expect(qrSpendableFigure(w.c), kQrSpendableSyncing);

    node.swapped = {};
    w.c.forgetFaults();
    await w.c.round();
    expect(qrSpendableFigure(w.c), figureAt(50));
  }, skip: skip);

  test('a dropped dial is tried again on the same node and is not held off', () async {
    const a = QrNodeAddress('shear.digital', 443);
    final node = _Node(main, 40);
    var drops = 1;
    var dials = 0;
    final saved = <Map<String, Object?>>[];
    final c = QrWalletController(
      sync: fresh(),
      hold: true,
      nodes: () => [a],
      connect: (address) async {
        dials += 1;
        expect(address, a);
        if (drops > 0) {
          drops -= 1;
          throw QrError('qr_link_connect');
        }
        return node;
      },
      save: (state) async => saved.add(jsonDecode(jsonEncode(state)) as Map<String, Object?>),
    );
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(c.lastFault, isNull);
    expect(c.node, a);
    expect(dials, 2);
    expect(qrSpendableFigure(c), figureAt(40));
  }, skip: skip);

  test('a held node that lies is still left', () async {
    final liar = _Node(main, main.length, delay: const Duration(milliseconds: 5))..swapped = {30};
    final honest = _Node(main, main.length, delay: const Duration(milliseconds: 30));
    const a = QrNodeAddress('shear.digital', 443), b = QrNodeAddress('seed-b', 30604);
    final w = controllerOf({a: liar, b: honest}, hold: true);
    await w.c.round();
    expect(liar.closed, isTrue);
    expect(w.c.node, b);
    expect(w.c.lastFault, startsWith('scan_'));
  }, skip: skip);

  // C-1170, C-1172: the tip is the chain's matter and the wallet file is the wallet's. The wallet
  // is at the tip the moment the tip block is read; a save that is slow does not hold the figure
  // back, and a save that fails does not send the wallet back to "Syncing" or cost it its node.
  QrWalletController withSave(_Node node, QrNodeAddress a, Future<void> Function(Map<String, Object?> state) save, {Duration? progressSave, QrWalletSync? sync}) =>
      progressSave == null
          ? QrWalletController(sync: sync ?? fresh(), nodes: () => [a], connect: (_) async => node, save: save)
          : QrWalletController(sync: sync ?? fresh(), nodes: () => [a], connect: (_) async => node, save: save, progressSave: progressSave);

  test('the wallet is at the tip as soon as the tip block is read; the figure does not wait for the save', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    final gate = Completer<void>();
    var saves = 0;
    final c = withSave(node, a, (state) async {
      saves += 1;
      await gate.future;
    });
    final pending = c.round();
    while (saves == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // The save has started and has not landed: the wallet is at the tip already.
    expect(c.phase, QrWalletPhase.atTip);
    expect(qrSpendableFigure(c), figureAt(60));
    expect(qrLinkWord(c.phase), 'CONNECTED');
    gate.complete();
    await pending;
    expect(c.phase, QrWalletPhase.atTip);
    expect(c.saveFault, isNull);
  }, skip: skip);

  test('another wallet file in the place of this one: said plainly, and gone once a save lands', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    Object? refuse;
    final c = withSave(node, a, (state) async {
      if (refuse case final e?) throw e;
    });
    for (final e in [StateError('session_other_file'), StateError('session_merge_refused'), const FormatException('wrong_password')]) {
      refuse = e;
      await c.round();
      expect(c.saveFault, kQrSaveMetOther, reason: '$e');
      expect(qrSaveFaultNote(c), contains('NOT saved'));
      expect(qrSaveFaultNote(c), contains('make a backup'));
      expect(qrSpendableFigure(c), figureAt(60), reason: 'the wallet stays open with its sum');
    }
    refuse = null;
    await c.round();
    expect(c.saveFault, isNull);
    expect(qrSaveFaultNote(c), isEmpty);
  }, skip: skip);

  test('a save that fails is the wallet file\'s fault: the node is kept, the wallet stays at the tip, the next round saves', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    final saved = <Map<String, Object?>>[];
    var fail = 2;
    final c = withSave(node, a, (state) async {
      if (fail > 0) {
        fail -= 1;
        throw const FileSystemException('no space left');
      }
      saved.add(jsonDecode(jsonEncode(state)) as Map<String, Object?>);
    });
    var phases = <QrWalletPhase>[];
    c.addListener(() => phases.add(c.phase));
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(qrSpendableFigure(c), figureAt(60));
    expect(c.node, a, reason: 'the node is not left for the wallet file\'s fault');
    expect(c.lastFault, isNull);
    expect(node.closed, isFalse);
    expect(c.saveFault, 'wallet_file');
    expect(qrSaveFaultNote(c), kQrSaveFaultNote);
    expect(saved, isEmpty);

    // No new block: the round still saves what did not land, and it fails once more.
    phases = [];
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(c.saveFault, 'wallet_file');
    expect(phases.contains(QrWalletPhase.syncing), isFalse, reason: 'no fall back to Syncing at the tip');
    expect(saved, isEmpty);

    // The file takes the save: the fault is gone, and the state is the tip's.
    await c.round();
    expect(c.saveFault, isNull);
    expect(qrSaveFaultNote(c), isEmpty);
    expect(saved.length, 1);
    expect(QrWalletSync.resume(saved.single as Map<String, dynamic>, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now).ledger.height, 60);
    // And a round with nothing new and nothing unsaved saves nothing.
    await c.round();
    expect(saved.length, 1);

    // A new block whose save fails: still at the tip, with the new figure, on the same node.
    node.tip = 61;
    fail = 1;
    phases = [];
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(qrSpendableFigure(c), figureAt(61));
    expect(phases.contains(QrWalletPhase.syncing), isFalse);
    expect(c.node, a);
    expect(c.saveFault, 'wallet_file');
  }, skip: skip);

  // 11.3.3, J9: a big wallet's save takes longer than a round. Published 11.3.2 then began another at every
  // round, for as long as the wallet was open, with nothing new to save.
  test('a save that takes longer than the rounds, with nothing new: exactly one save', () async {
    const a = QrNodeAddress('seed-a', 30604);
    var saves = 0;
    final c = withSave(_Node(main, 60), a, (state) async {
      saves += 1;
      await Future<void>.delayed(const Duration(milliseconds: 3500));
    });
    addTearDown(c.dispose);
    c.start(every: const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(c.phase, QrWalletPhase.atTip);
    expect(saves, 1);
    expect(c.saveFault, isNull);
  }, skip: skip);

  test('blocks that come while a save is out: one more save when it has landed, with all of them', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    final heights = <int>[];
    final gate = Completer<void>();
    var out = 0, most = 0;
    late QrWalletController c;
    c = withSave(node, a, (state) async {
      heights.add(QrWalletSync.resume(jsonDecode(jsonEncode(state)) as Map<String, dynamic>, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now).ledger.height);
      out += 1;
      most = out > most ? out : most;
      if (heights.length == 1) await gate.future;
      out -= 1;
    });
    addTearDown(c.dispose);
    c.start(every: const Duration(milliseconds: 100));
    while (heights.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final tip in [61, 62, 63]) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      node.tip = tip;
    }
    while (c.sync.ledger.height < 63) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // The wallet read on while the save is out, and asked for the next.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(heights, [60]);
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 3000));
    expect(heights, [60, 63]);
    expect(most, 1, reason: 'never two saves at once');
  }, skip: skip);

  test('a save that never answers holds the one after it up for no longer than a save is waited for, and once', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    final heights = <int>[];
    final c = withSave(node, a, (state) {
      heights.add(((state['ledger'] as Map)['height']) as int);
      return Completer<void>().future;
    });
    addTearDown(c.dispose);
    await c.round();
    node.tip = 61;
    final second = c.round();
    await Future<void>.delayed(QrWalletController.saveWait ~/ 2);
    expect(c.sync.ledger.height, 61, reason: 'control: the block is read');
    expect(heights, [60], reason: 'it waits for the first');
    await second;
    expect(heights, [60, 61], reason: 'begun when its wait was over');
    for (var i = 0; i < 3; i++) {
      await c.round();
    }
    expect(heights, [60, 61], reason: 'and not again with nothing new');
  }, skip: skip);

  test('a state still being written as text when a newer one was handed over is not handed over after it', () async {
    QrWalletController.debugSaveTurn = Duration.zero;
    addTearDown(() => QrWalletController.debugSaveTurn = const Duration(milliseconds: 4));
    final node = _Node(main, 60);
    final sync = fresh();
    final slow = Completer<void>();
    final given = <int>[];
    var writing = 0, placed = 0;
    final places = <int>[];
    final c = QrWalletController(
      sync: sync,
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
      saveText: (text) async {
        given.add((text.decode()['ledger'] as Map)['height'] as int);
        places.add(placed);
      },
    );
    addTearDown(c.dispose);
    // The first save stands still in its first turn; the reads and the later saves go on.
    sync.breath = () {
      if (sync.ledger.height == 60 && writing++ == 0) return slow.future;
      return Future<void>.value();
    };
    await c.round();
    expect(c.sync.ledger.height, 60);
    // Something that belongs to the state which waits for the first one.
    unawaited(c.importMinedShares('', withSave: () => placed = 1));
    expect(writing, greaterThan(0), reason: 'control: the first save stands still');
    expect(given, isEmpty);
    node.tip = 61;
    for (var i = 0; i < 4 && given.isEmpty; i++) {
      await c.round();
    }
    expect(given, [61], reason: 'the newer state is saved without waiting for it');
    slow.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(given, [61], reason: 'and the older one never replaces it');
    expect(places, [1], reason: 'what goes with a state is there with the first that holds it');
    expect(c.saveFault, isNull);
  }, skip: skip);

  test('a wallet that is closed can wait until no save is out and none waits', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    final gates = <Completer<void>>[];
    final c = withSave(node, a, (_) => (gates..add(Completer<void>())).last.future);
    addTearDown(c.dispose);
    await c.savesLanded();
    unawaited(c.saveState());
    unawaited(c.saveState());
    var landed = false;
    final waiting = c.savesLanded().then((_) => landed = true);
    gates.single.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(gates, hasLength(2), reason: 'control: the one that waited is out');
    expect(landed, isFalse);
    gates.last.complete();
    await waiting;
  }, skip: skip);

  test('a save that lands late and failed is made again', () async {
    const a = QrNodeAddress('seed-a', 30604);
    var saves = 0;
    final c = withSave(_Node(main, 60), a, (state) async {
      saves += 1;
      if (saves > 1) return;
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      throw const FileSystemException('no space left');
    });
    addTearDown(c.dispose);
    c.start(every: const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(saves, 2);
    expect(c.saveFault, isNull);
  }, skip: skip);

  test('closed while one save is out and another waits for it: the waiting one is given to the file', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, 60);
    final heights = <int>[];
    final gate = Completer<void>();
    final c = withSave(node, a, (state) async {
      heights.add(QrWalletSync.resume(jsonDecode(jsonEncode(state)) as Map<String, dynamic>, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now).ledger.height);
      await gate.future;
    });
    final first = c.round();
    while (heights.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await first;
    node.tip = 61;
    final second = c.round();
    while (c.sync.ledger.height < 61) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    c.dispose();
    expect(heights, [60, 61]);
    gate.complete();
    await second;
    await expectLater(c.saveState(), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_wallet_file')));
    expect(heights, [60, 61]);
  }, skip: skip);

  test('a long first follow saves the wallet on the way, and a wallet stopped before the tip opens where it had got to', () async {
    const a = QrNodeAddress('seed-a', 30604);
    final node = _Node(main, main.length);
    final saved = <Map<String, Object?>>[];
    final heights = <int>[];
    final shown = <int>[];
    late QrWalletController c;
    c = withSave(node, a, (state) async {
      saved.add(jsonDecode(jsonEncode(state)) as Map<String, Object?>);
      heights.add(c.sync.ledger.height);
    }, progressSave: Duration.zero);
    c.addListener(() => shown.add(c.sync.ledger.height));
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    // One save for each range of blocks read, then the tip's own.
    final ranges = (main.length / qrWalletRange).ceil();
    expect(heights.length, greaterThanOrEqualTo(ranges));
    expect(heights.first, lessThanOrEqualTo(qrWalletRange));
    expect(heights.last, main.length);
    for (var i = 1; i < heights.length; i++) {
      expect(heights[i], greaterThanOrEqualTo(heights[i - 1]));
    }
    // The screen was told of the height as it rose, not only at the end.
    expect(shown.toSet().length, greaterThanOrEqualTo(ranges));

    // The wallet is stopped after its third save, well before the tip. It opens there.
    final early = saved[2] as Map<String, dynamic>;
    final back = QrWalletSync.resume(early, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now);
    expect(back.ledger.height, heights[2]);
    expect(back.ledger.height, inInclusiveRange(qrWalletRange, main.length - qrWalletRange));
    // And it follows on from there to the same figure, asking for no block it already read.
    final again = _Node(main, main.length);
    final c2 = withSave(again, a, (_) async {}, sync: back);
    await c2.round();
    expect(c2.phase, QrWalletPhase.atTip);
    expect(qrSpendableFigure(c2), figureAt(main.length));
    expect(again.asked, lessThan(node.asked));

    // With the usual wait between saves a short follow saves once, at the tip.
    final once = <int>[];
    final c3 = withSave(_Node(main, 60), a, (_) async => once.add(1));
    await c3.round();
    expect(once.length, 1);
  }, skip: skip);
}
