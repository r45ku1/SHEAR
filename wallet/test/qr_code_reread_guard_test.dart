// The wallet reads its chain again (qr_code_reread_test.dart). What must hold while it does, each
// found by reading the first form of that change: a node that is behind is not the tip; no key is
// tried on a block that is not the chain's; a fault of the helper isolate is not the node's; a
// result tried with other keys is not used; and a wallet whose own node lacks the old blocks asks the
// user before any public node is dialled for them (Owner ruling H-2), then goes back to its own.
// And when it does not: a private code made or entered at the tip, for every key was tried already.
// Against crypto/vectors/qr_wallet_notes.json and the wallet files of v11.3.0 beside it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart' show qrDecodeHeader;
import 'package:shear_wallet/qr/qr_header_check.dart' show qrBlockWork;
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_open_off_ui.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_outbox.dart' show qrStateForBackup;
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_state_lean.dart';
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

import 'support/qr_old_wallet_file.dart';
import 'support/qr_test_chain.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

Map<String, Object?> _note(QrOwnNote n) => {
      'height': n.height,
      'position': n.position,
      'value': n.value.toString(),
      'asset': _h(n.asset),
      'd': _h(n.d),
      'rho': _h(n.rho),
      'nf': _h(n.nf),
      'slot': n.slot,
      'spentAt': n.spentAt,
    };


/// A link to a node that serves `blocks`: it says what it was asked and whether it was hung up.
class _Link implements QrWalletSource, QrWaitingSource {
  _Link(this.blocks, this.start, {this.log, this.lacks = 0});
  List<Map<String, dynamic>> blocks;
  final BigInt start;

  /// Shared by the links of one test: what was asked or done, in order.
  final List<String>? log;

  /// The node does not serve the blocks up to here (one that joined later): it names the reason.
  final int lacks;
  final List<int> scans = [];

  /// How often the node was asked what waits for a block: an ask that is not part of the reading.
  int asks = 0;
  int? dropAt;

  /// When true, the node answers the dial and then nothing more: the follow on it fails.
  bool Function()? fails;
  bool Function()? otherChain;
  bool Function()? mute;
  int _hellos = 0;
  bool closed = false;
  void Function(int from)? onScan;

  /// From this ask of its tip on (1 is the first) the node has the blocks of [grown]: a block landed between two asks.
  int? growAt;
  List<Map<String, dynamic>>? grown;
  int get tip => blocks.length;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async {
    // Something took the connection and does not answer as a node (one that is still starting).
    if (mute?.call() == true) throw const SocketException('no answer');
    if (growAt != null && _hellos + 1 >= growAt!) blocks = grown!;
    if (++_hellos > 1 && fails?.call() == true) throw const SocketException('gone');
    // A fault that is not a dropped link: the node says it is on another chain.
    if (_hellos > 1 && otherChain?.call() == true) return QrWalletStatus(tip, qrWalletRange, start + BigInt.one);
    return QrWalletStatus(tip, qrWalletRange, start);
  }
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    scans.add(from);
    log?.add('scan $from');
    onScan?.call(from);
    if (dropAt == from) throw const SocketException('gone');
    return [
      for (var h = from; h <= _end(from); h++)
        h <= lacks ? QrWalletBlock(h, null, 'scan_unchecked') : QrWalletBlock(h, qrWireDecode(_b(blocks[h - 1]['served'])), null),
    ];
  }

  @override
  Future<QrWaitingAnswer> waiting() async {
    asks += 1;
    return QrWaitingAnswer(tip, const []);
  }

  @override
  void close([String reason = 'done']) {
    if (!closed) log?.add('close');
    closed = true;
  }
}

/// A node whose link drops when blocks from `dropFrom` on are asked for.
class _Drops extends TestNode {
  _Drops(super.chain);
  int? dropFrom;

  /// While true the node takes the connection and does not answer as a node.
  bool mute = false;
  @override
  Future<QrWalletStatus> hello() async {
    if (mute) throw const SocketException('no answer');
    return super.hello();
  }

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (dropFrom != null && from >= dropFrom!) throw const SocketException('gone');
    return super.scan(from);
  }
}

/// A node that says its chain has no end: above its real blocks it serves its last header over and over.
class _Endless extends TestNode {
  _Endless(super.chain);
  int asks = 0;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(1 << 40, qrWalletRange, chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async {
    asks += 1;
    return [for (var h = from; h < from + qrWalletRange; h++) chain.blocks[(h <= chain.height ? h : chain.height) - 1].header];
  }
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final timeMs = BigInt.parse((v['genesis'] as Map)['timeMs'] as String);
  final alice = (v['wallets'] as Map)['alice'] as Map<String, dynamic>;
  final seed = _b(alice['seed']);
  final view = alice['view'] as Map<String, dynamic>;
  final net = QrNetwork.regtest(genesisTimeMs: timeMs);
  final own = QrNodeAddress('127.0.0.1', net.walletPort, ownMachine: true);
  final public = QrNodeAddress('node.example', net.walletPort);
  // The block that pays Alice on her first private code.
  final paidAt = ((view['notes'] as List).cast<Map<String, dynamic>>().firstWhere((n) => n['slot'] == 1))['height'] as int;
  Map<String, dynamic> hitFile() => jsonDecode(File('test/fixtures/qr_wallet_file_11_3_0_entered.json').readAsStringSync()) as Map<String, dynamic>;

  Map<String, dynamic>? kept;
  var failSave = false;
  setUp(() {
    kept = null;
    failSave = false;
  });
  QrOpenWallet open(
    Map<String, dynamic>? saved,
    Future<QrWalletSource> Function(QrNodeAddress a) connect, {
    List<QrNodeAddress>? nodes,
    bool restored = false,
    bool hold = false,
    Duration? pickTimeout,
    Future<QrBlockOpened> Function(QrOpenJob job)? openOff,
  }) =>
      qrOpenWallet(
        hold: hold,
        pickTimeout: pickTimeout,
        seed: seed,
        network: net,
        saved: saved,
        nodes: () => nodes ?? [public],
        save: (s) async {
          if (failSave) throw const FileSystemException('disk full');
          kept = jsonDecode(jsonEncode(s)) as Map<String, dynamic>;
        },
        connect: connect,
        hash: _sha,
        nowMs: () => BigInt.parse('9000000000000'),
        openOff: openOff,
        restored: restored,
      );

  void expectView(QrOpenWallet w, Map<String, dynamic> want, String why) {
    expect(w.controller.phase, QrWalletPhase.atTip, reason: why);
    expect(w.controller.sync.ledger.notes.map(_note).toList(), (want['notes'] as List).cast<Map<String, dynamic>>(), reason: why);
    expect(w.controller.spendable.toString(), (want['spendable'] as List).last, reason: why);
  }

  Future<void> rounds(QrOpenWallet w, [int n = 3]) async {
    for (var i = 0; i < n; i++) {
      await w.controller.round();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('a node that is behind the chain the wallet had read is not the tip: no figure, also after a close, until a node has that chain', () async {
    // The file stands at block 115. The only node that answers is at block 64.
    final behind = _Link(main.sublist(0, 64), timeMs);
    final w = open(hitFile(), (_) async => behind);
    await rounds(w);
    expect(w.controller.sync.ledger.height, 64, reason: 'control: it read what the node has');
    expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: 'block 64 is not the tip of a wallet that stood at 115');
    expect(w.controller.spendable, isNull, reason: 'no sum of a lower block');
    await w.controller.saveState();

    // Closed and opened again on the same node: the file still knows how far the wallet had read.
    final w2 = open(kept, (_) async => _Link(main.sublist(0, 64), timeMs));
    await rounds(w2);
    expect(w2.controller.phase, isNot(QrWalletPhase.atTip));
    expect(w2.controller.spendable, isNull);
    await w2.controller.saveState();

    // A node with the chain: read on, whole.
    final w3 = open(kept, (_) async => _Link(main, timeMs));
    await rounds(w3);
    expectView(w3, view, 'at the tip of the chain it had');
    await w3.controller.saveState();
    final w4 = open(kept, (_) async => _Link(main.sublist(0, 64), timeMs));
    expect(w4.controller.sync.ledger.height, main.length, reason: 'the file is whole again');
  }, skip: skip);

  test('two public nodes, the one that answers first is behind: it is left, and the chain is read to the tip from the other in the same round', () async {
    const low = QrNodeAddress('behind.example', 30604);
    final behind = <_Link>[], whole = <_Link>[];
    final w = open(hitFile(), (a) async {
      if (a == low) {
        final l = _Link(main.sublist(0, 64), timeMs);
        behind.add(l);
        return l;
      }
      // It answers later, so the one behind is picked.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final l = _Link(main, timeMs);
      whole.add(l);
      return l;
    }, nodes: [low, public]);
    final faults = <String?>{};
    w.controller.addListener(() => faults.add(w.controller.lastFault));
    await w.controller.round();
    expect(behind.expand((l) => l.scans), isNotEmpty, reason: 'control: the node behind was read from first');
    expect(faults, contains('node_behind'));
    expectView(w, view, 'the chain the wallet had, from the other node');
    expect(whole.expand((l) => l.scans), contains(113), reason: 'the last blocks came from the other node');
    expect(w.controller.node, public);
    expect(behind.every((l) => l.closed), isTrue);
    await rounds(w);
    expectView(w, view, 'and it stays so');
    expect(w.controller.node, public);
  }, skip: skip);

  // The vector's heavier branch is also its longer one, so these chains are made here: blocks that come
  // fast have more work each, and fewer of them outweigh a longer chain of slow ones.
  test('a node on a chain with more blocks and less work than the one the wallet had is not at the tip: no figure', () async {
    final seed = Uint8List(32)..[0] = 0x6b;
    TestChain chain() => TestChain([testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[31] = 0x99))], testRegtest.genesis, quiet: true)..empty(20);
    final heavy = chain(), light = chain();
    for (var i = 0; i < 60; i++) {
      heavy.add(stepMs: 1000);
    }
    light.empty(90);
    BigInt work(TestChain c) => c.blocks.fold(BigInt.zero, (n, b) => n + qrBlockWork(qrDecodeHeader(b.header).bits));
    expect(light.height, greaterThan(heavy.height), reason: 'control');
    expect(work(light), lessThan(work(heavy)), reason: 'control');

    Map<String, dynamic>? file;
    QrOpenWallet at(TestChain c, Map<String, dynamic>? saved) => qrOpenWallet(
          seed: seed,
          network: testRegtest,
          saved: saved,
          nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
          save: (s) async => file = jsonDecode(jsonEncode(s)) as Map<String, dynamic>,
          connect: (_) async => TestNode(c),
          hash: (_) => null,
          nowMs: () => testNow,
        );
    final first = at(heavy, null);
    await rounds(first);
    expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 80], reason: 'control');
    await first.controller.saveState();
    final old = testUntriedFile(file!);

    final w = at(light, old);
    await rounds(w);
    expect(w.startedAgain, isNull, reason: 'control');
    expect(w.controller.sync.ledger.height, 90, reason: 'control: the longer chain was read');
    expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: 'it has less work than the chain the wallet had');
    expect(w.controller.spendable, isNull);

    // Control: on the chain it had the same file ends at the tip.
    final w2 = at(heavy, old);
    await rounds(w2);
    expect([w2.controller.phase, w2.controller.sync.ledger.height], [QrWalletPhase.atTip, 80]);
    expect(w2.controller.spendable, BigInt.zero);
  }, skip: skip);

  // While the older blocks are still to be checked, a node on this machine that is behind is the one they
  // are checked on (card H-4 (a)): it tells nobody anything. Its tip is never shown as the tip.
  test('closed in the middle of the reading: the node on this machine, still behind the chain the wallet had, is read from as far as it has blocks, and shows no figure', () async {
    final w = open(hitFile(), (_) async => _Link(main, timeMs)..dropAt = 49, nodes: [own]);
    await w.controller.round();
    await w.controller.saveState();
    expect((kept!['ledger'] as Map)['height'], 48);
    final behind = _Link(main.sublist(0, 80), timeMs);
    final w2 = open(kept, (_) async => behind, nodes: [own]);
    await rounds(w2);
    expect(behind.scans, [49, 65], reason: 'the blocks the check has not read are read from it, and none below');
    expect(w2.controller.sync.ledger.height, 80, reason: 'control: all it has');
    expect(w2.controller.phase, isNot(QrWalletPhase.atTip), reason: 'block 80 is not the tip of a wallet that stood at 115');
    expect(w2.controller.spendable, isNull);
    // It has nothing more to give: it is not read from again and again.
    await rounds(w2);
    expect(behind.scans, [49, 65]);
    expect(w2.controller.phase, isNot(QrWalletPhase.atTip));
    expect(w2.controller.spendable, isNull);
  }, skip: skip);

  // Note G12b: wallet 11.3.2 reads its blocks again after an update from 11.3.0. Closed in the middle of that and
  // updated to this wallet, its file must not pass for one that stands at a tip.
  test('a file wallet 11.3.2 saved half way through its check, opened by this wallet: no sum until the check is done, and then the whole sum', () async {
    final w = open(hitFile(), (_) async => _Link(main, timeMs)..dropAt = 65);
    await w.controller.round();
    await w.controller.saveState();
    final file = testOldForm(kept!);
    expect((file['ledger'] as Map)['height'], 64, reason: 'control');
    expect(file['left'], isNotNull, reason: 'control: the file says how far the wallet had read before');
    expect(file['tried'], isNotNull, reason: 'control: and which keys the blocks read so far were tried with');
    final snaps = (file['snaps'] as Map).values.cast<Map>();
    expect(snaps.every((s) => s.containsKey('notes')), isTrue, reason: 'control: the form 11.3.2 wrote');
    for (final read in [file, qrLeanState(file)]) {
      final behind = open(read, (_) async => _Link(main.sublist(0, 80), timeMs));
      expect(behind.startedAgain, isNull);
      expect(behind.controller.sync.shortOfLeft, isTrue);
      expect(behind.controller.spendable, isNull, reason: 'before the first round');
      await rounds(behind);
      expect(behind.controller.sync.ledger.height, 80, reason: 'control');
      expect(behind.controller.phase, isNot(QrWalletPhase.atTip));
      expect(behind.controller.spendable, isNull, reason: 'at the tip of a node that is behind');
      final whole = _Link(main, timeMs);
      final on = open(read, (_) async => whole);
      await rounds(on);
      expectView(on, view, 'the check is done');
      expect(whole.scans.first, 65, reason: 'it went on where it was');
      await on.controller.saveState();
      expect(kept!.containsKey('left'), isFalse);
    }
  }, skip: skip);

  test('no key is tried on a block that is not the one its header names', () async {
    // The node serves, as block 1, the body of a later block that holds notes.
    final forged = [
      {...main[0], 'served': main[paidAt - 1]['served']},
      ...main.skip(1),
    ];
    var jobs = 0;
    final w = open(null, (_) async => _Link(forged, timeMs), openOff: (job) async {
      jobs += 1;
      return qrOpenNotes(job);
    });
    await w.controller.round();
    expect(w.controller.sync.ledger.height, 0, reason: 'control: the block is refused');
    expect(jobs, 0, reason: 'the block is held against its header before any key is tried on it');

    // Control: on the true chain the keys are tried ahead, block by block.
    final w2 = open(null, (_) async => _Link(main, timeMs), openOff: (job) async {
      jobs += 1;
      return qrOpenNotes(job);
    });
    await rounds(w2);
    expectView(w2, view, 'the true chain');
    expect(jobs, greaterThan(0));
  }, skip: skip);

  test('the helper that tries the keys fails: the keys are tried in place, and the node is not left for it', () async {
    final node = _Link(main, timeMs);
    final w = open(hitFile(), (_) async => node, openOff: (job) async => throw StateError('no isolate'));
    await w.controller.round();
    expectView(w, view, 'tried in place');
    expect(w.controller.lastFault, isNull, reason: 'the node did nothing wrong');
  }, skip: skip);

  test('no key comes back from the helper: what it found is held to the very job it was given', () async {
    final ledger = open(null, (_) async => _Link(main, timeMs)).controller.sync.ledger;
    for (var h = 1; h < paidAt; h++) {
      expect(ledger.addBlock(h, _b(main[h - 1]['header']), qrWireDecode(_b(main[h - 1]['served']))).ok, isTrue);
    }
    final job = ledger.openJob(paidAt, _b(main[paidAt - 1]['header']), qrWireDecode(_b(main[paidAt - 1]['served'])))!;
    final o = await qrOpenNotesOffUi(job);
    expect(identical(o.job, job), isTrue, reason: 'not a copy of it, with a copy of the keys');
    expect(o.got.expand((n) => n).map((g) => g.$1), contains(1), reason: 'control: the note of the private code was opened');
  }, skip: skip);

  test('a block tried ahead with fewer keys than the wallet tries: that result is not used, every key is tried', () async {
    final ledger = open(null, (_) async => _Link(main, timeMs), restored: true).controller.sync.ledger;
    for (var h = 1; h < paidAt; h++) {
      expect(ledger.addBlock(h, _b(main[h - 1]['header']), qrWireDecode(_b(main[h - 1]['served']))).ok, isTrue);
    }
    final header = _b(main[paidAt - 1]['header']);
    final served = qrWireDecode(_b(main[paidAt - 1]['served']));
    final job = ledger.openJob(paidAt, header, served)!;
    expect(job.slots, [0, 1, 2, 3, 4, 5, 6, 7, 8], reason: 'control');
    final opened = qrOpenNotes(QrOpenJob(job.height, const [0], [job.keys.first], job.cts));
    expect(ledger.addBlock(paidAt, header, served, opened: opened).ok, isTrue);
    expect(ledger.notes.where((n) => n.slot == 1 && n.height == paidAt), isNotEmpty);
  }, skip: skip);

  // A reading again after a private code is entered would show the node that this wallet has one.
  test('a private code entered, and one made, at the tip: no block is read again, no link is hung up, the sum stays, the file is saved', () async {
    for (final restored in [false, true]) {
      final links = <_Link>[];
      final log = <String>[];
      final w = open(null, (_) async {
        final l = _Link(main, timeMs, log: log);
        links.add(l);
        return l;
      }, restored: restored);
      await rounds(w);
      expectView(w, view, 'every key was tried on the first read');
      final codes = w.controller.sync.ledger.codes;
      expect(codes.list(w.keys).map((c) => c.slot), [1], reason: 'the code that was paid is listed');
      expect(links.where((l) => !l.closed).length, 2, reason: 'control: the link it follows on and the one it asks on');
      final dialled = links.length;
      log.clear();
      final phases = <QrWalletPhase>{};
      w.controller.addListener(() => phases.add(w.controller.phase));
      for (final change in [
        () => codes.enter(w.keys, qrEncodePayCode(qrPrivatePayCode(w.keys, 3))),
        () => codes.make(w.keys, height: w.controller.sync.ledger.height),
      ]) {
        final before = kept!['codes'];
        change();
        final changed = w.controller.codesChanged();
        expectView(w, view, 'while the file is being saved');
        expect(w.controller.readingAgain, isFalse);
        await changed;
        expect(kept!['codes'], isNot(before), reason: 'the file has the code');
        await rounds(w);
        expectView(w, view, 'nothing changed');
      }
      expect(codes.list(w.keys).map((c) => c.slot), [1, 2, 3], reason: 'control: 3 entered, then 2 made');
      expect(log, isEmpty, reason: 'no block asked for, no link hung up');
      expect(links.length, dialled, reason: 'no link dialled');
      expect(phases.difference({QrWalletPhase.atTip}), isEmpty);
      // And opened again from that file: still nothing.
      final again = _Link(main, timeMs);
      final w2 = open(kept, (_) async => again);
      await rounds(w2);
      expect(again.scans, isEmpty);
      expectView(w2, view, 'opened again');
      expect(w2.controller.sync.ledger.codes.list(w2.keys).map((c) => c.slot), [1, 2, 3]);
    }
  }, skip: skip);

  // Owner ruling H-2, 25 Dec 2026: the node on this machine does not hold the old blocks. Nothing is read
  // from a public node, nor is one dialled, before the user says so.
  group('the own node lacks the old blocks', () {
    late List<_Link> mine, theirs;
    // How often each address was dialled, answered or not.
    late int ownDials, publicDials;
    late bool ownGone;
    late int lacks;
    int? publicDrop;
    // The own node has only this many blocks (it is behind); null: all.
    int? ownTip;
    var ownFails = false;
    var ownOtherChain = false;
    var ownMute = false;
    int? ownDrop;
    // What a dial of the own address ends with, in place of a link; and one that never ends.
    Object? ownDialFault;
    var ownDialHangs = false;
    // The own node has all the blocks from this ask of its tip on (see _Link.growAt); null: as [ownTip] says.
    int? ownGrowAt;
    // The public node has only this many blocks; null: all.
    int? publicTip;
    void Function(int from)? publicOnScan;
    void Function(int from)? ownOnScan;
    void counters() {
      mine = [];
      theirs = [];
      ownDials = publicDials = 0;
    }

    setUp(() {
      counters();
      ownGone = false;
      lacks = 60;
      publicDrop = null;
      ownTip = null;
      ownFails = false;
      ownOtherChain = false;
      ownMute = false;
      ownDrop = null;
      ownDialFault = null;
      ownDialHangs = false;
      ownGrowAt = null;
      publicTip = null;
      publicOnScan = null;
      ownOnScan = null;
    });
    Future<QrWalletSource> connect(QrNodeAddress a) async {
      a.ownMachine ? ownDials += 1 : publicDials += 1;
      if (a.ownMachine && ownGone) throw const SocketException('refused');
      if (a.ownMachine && ownDialHangs) return Completer<QrWalletSource>().future;
      if (a.ownMachine && ownDialFault != null) throw ownDialFault!;
      final l = a.ownMachine
          ? (_Link(ownTip == null ? main : main.sublist(0, ownTip), timeMs, lacks: lacks)
            ..fails = (() => ownFails)
            ..otherChain = (() => ownOtherChain)
            ..mute = (() => ownMute)
            ..dropAt = ownDrop
            ..growAt = ownGrowAt
            ..grown = main
            ..onScan = ownOnScan)
          : (_Link(publicTip == null ? main : main.sublist(0, publicTip), timeMs)
            ..dropAt = publicDrop
            ..onScan = publicOnScan);
      (a.ownMachine ? mine : theirs).add(l);
      return l;
    }

    void expectAsked(QrOpenWallet w, String why) {
      expect(publicDials, 0, reason: why);
      expect(w.controller.askPublicCheck, isTrue, reason: why);
      expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: why);
      expect(w.controller.spendable, isNull, reason: why);
    }

    // Read whole, back on the own node, no public link open, nothing asked any more.
    void expectBack(QrOpenWallet w) {
      expectView(w, view, 'read again, the old blocks from the public node');
      expect(theirs.expand((l) => l.scans), isNotEmpty, reason: 'control: the public node was read from');
      expect(w.controller.node?.ownMachine, isTrue, reason: 'back on the node of this machine');
      expect(mine.any((l) => !l.closed), isTrue, reason: 'the link to it is open: a send can go');
      expect(theirs.every((l) => l.closed), isTrue, reason: 'no link to the public node is left open');
      expect(w.controller.askPublicCheck, isFalse);
      expect(kept!.containsKey('publicAsk'), isFalse);
      expect(kept!.containsKey('left'), isFalse);
      expect((kept!['ledger'] as Map)['height'], main.length);
    }

    Future<QrOpenWallet> asked() async {
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 5);
      expect(mine.expand((l) => l.scans), contains(1), reason: 'control: the own node was asked for the old blocks');
      expectAsked(w, 'before the press');
      expect(kept!['publicAsk'], 1, reason: 'the file keeps the question');
      return w;
    }

    test('before the press no public node is dialled at all; the wallet asks, shows no figure, and the file keeps the question', () async {
      await asked();
    }, skip: skip);

    // A node of the user's runs on this machine and can not serve the check just now: nothing of the
    // check goes to a public node; the wallet waits for its own node and offers the public one.
    void expectWaits(QrOpenWallet w, String words, String why) {
      expectAsked(w, why);
      expect(w.controller.publicCheckQuestion, words, reason: why);
      expect(qrSyncingLine(w.controller), words, reason: why);
      expect(w.controller.sync.publicAsk, 0, reason: '$why: nothing is kept of an offer');
    }

    // Fails when a node of this machine that is behind is passed over while the old blocks are still to be
    // checked (the old blocks are then read from a public node, nothing asked), and when the public node is
    // taken for the blocks the own node does not have yet.
    test('the own node holds the old blocks and is a block behind the wallet: the old blocks are read from it, no public node is dialled, the wallet waits and offers; it goes on by itself when the node has caught up', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      final newest = (stood - 1) ~/ 16 * 16 + 1;
      expect(newest, greaterThan(16), reason: 'control: there are older ranges');
      lacks = 0;
      ownTip = stood - 1;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 3);
      expect(mine.expand((l) => l.scans), containsAll([for (var from = 1; from <= newest; from += 16) from]), reason: 'every range was read from the own node');
      expect(w.controller.sync.ledger.height, stood - 1, reason: 'control: all it has');
      expectWaits(w, kQrOfferPublicBehind, 'the own node is behind');
      // Closed and opened: nothing was kept, and it is as before.
      await w.controller.saveState();
      expect(kept!.containsKey('publicAsk'), isFalse);
      w.controller.dispose();
      counters();
      final w2 = open(kept, connect, nodes: [own, public]);
      await rounds(w2, 3);
      expect(ownDials, greaterThan(0), reason: 'control: rounds were run');
      expectWaits(w2, kQrOfferPublicBehind, 'after a restart');
      // The node has caught up: nothing is pressed.
      ownTip = null;
      await rounds(w2, 4);
      expect(publicDials, 0);
      expect(w2.controller.askPublicCheck, isFalse);
      expect(w2.controller.node?.ownMachine, isTrue);
      expectView(w2, view, 'read again, all from the own node');
    }, skip: skip);

    test('the own node is behind and the user takes the offer: the rest is read from the public node, and the wallet is on its own node once that has caught up', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      final newest = (stood - 1) ~/ 16 * 16 + 1;
      lacks = 0;
      ownTip = stood - 1;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 3);
      expectWaits(w, kQrOfferPublicBehind, 'before the press');
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expect(theirs.expand((l) => l.scans), [newest], reason: 'the public node was asked for the newest range alone');
      expect(w.controller.sync.ledger.height, stood, reason: 'control: read whole');
      expect(w.controller.askPublicCheck, isFalse);
      // As after any yes: the wallet is on its way back to its own node, and no public link stays open.
      expect(theirs.every((l) => l.closed), isTrue);
      expect(w.controller.node, isNull);
      expect(qrSyncingLine(w.controller), contains('Waiting for your own node'));
      ownTip = null;
      w.controller.forgetFaults();
      await rounds(w, 4);
      expectBack(w);
    }, skip: skip);

    // Fails when only a node that answers as one counts as a node of the user's that runs.
    test('something on this machine takes the connection and does not answer as a node yet: no public node is dialled for the check, the wallet waits and offers', () async {
      lacks = 0;
      ownMute = true;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 3);
      expect(ownDials, greaterThan(0), reason: 'control');
      expectWaits(w, kQrOfferPublicNotReady, 'the own node is starting');
      // It is up: nothing is pressed.
      ownMute = false;
      await rounds(w, 4);
      expect(publicDials, 0);
      expectView(w, view, 'read again, all from the own node');
    }, skip: skip);

    // Lanes round 9 (all seven): the app's dial ends only when the link's whole handshake is done. A node
    // that takes the connection and is busy, full or hung is still a node that runs.
    for (final fault in ['peer_closed', 'handshake_timeout']) {
      test('something on this machine takes the connection and the link does not open ($fault): no public node is dialled for the check, the wallet waits and offers', () async {
        lacks = 0;
        ownDialFault = QrError(fault);
        final w = open(hitFile(), connect, nodes: [own, public]);
        await rounds(w, 3);
        expect(ownDials, greaterThan(0), reason: 'control');
        expect(mine, isEmpty, reason: 'control: no link came of it');
        expectWaits(w, kQrOfferPublicNotReady, 'the own node takes the connection and no link opens');
        // It serves: the offer goes with the first blocks read, and the line says where the reading stands.
        final stood = (hitFile()['ledger'] as Map)['height'] as int;
        final offeredBelow = <bool>{};
        w.controller.addListener(() {
          if (w.controller.sync.ledger.height > 0 && w.controller.sync.ledger.height < stood) offeredBelow.add(w.controller.askPublicCheck);
        });
        ownDialFault = null;
        await rounds(w, 4);
        expect(publicDials, 0);
        expect(offeredBelow, {false}, reason: 'no offer while the own node serves the check');
        expectView(w, view, 'read again, all from the own node');
      }, skip: skip);
    }

    // A port on this machine that neither refuses nor opens within the wait is held by something.
    test('a dial of the own node that does not end within the wait: no public node is dialled for the check, the wallet waits and offers', () async {
      lacks = 0;
      ownDialHangs = true;
      final w = open(hitFile(), connect, nodes: [own, public], pickTimeout: const Duration(milliseconds: 200));
      await rounds(w, 2);
      expect(ownDials, greaterThan(0), reason: 'control');
      expectWaits(w, kQrOfferPublicNotReady, 'the dial of the own node does not end');
    }, skip: skip);

    // The other side (card H-4 (b), withdrawn): the connection is refused, as the app's dial says it.
    test('the connection to this machine is refused (qr_link_connect): no node runs here, never asked, read again from the public node', () async {
      lacks = 0;
      ownDialFault = QrError('qr_link_connect');
      final w = open(hitFile(), connect, nodes: [own, public]);
      final questions = <bool>{w.controller.askPublicCheck};
      w.controller.addListener(() => questions.add(w.controller.askPublicCheck));
      await rounds(w, 3);
      expect(ownDials, greaterThan(0), reason: 'control');
      expectView(w, view, 'read again');
      expect(w.controller.node, public);
      expect(questions, {false});
    }, skip: skip);

    // Lanes round 9 (WH, FUX): the app holds its node (hold), so a link that drops is dialled again and the
    // node is never left. Fails when such a node, dropping at the same blocks every time, is dialled round
    // after round with no offer: no sum, no send and no way on for as long as that lasts.
    test('the app holds its node, and the own node drops the link at the same blocks every time: the wallet offers the public node, steadily; taken, the rest is read from it and the wallet ends on its own node', () async {
      lacks = 0;
      ownDrop = 33;
      final w = open(hitFile(), connect, nodes: [own, public], hold: true);
      await rounds(w, 2);
      expect(mine.expand((l) => l.scans), contains(1), reason: 'control: it was read from');
      expect(w.controller.sync.ledger.height, 32, reason: 'control: as far as it serves');
      expectWaits(w, kQrOfferPublicNotReady, 'the own node drops the link every time');
      // The offer stays while the node is dialled again and drops again.
      final offered = <bool>{};
      w.controller.addListener(() => offered.add(w.controller.askPublicCheck));
      await rounds(w, 3);
      expect(ownDials, greaterThan(1), reason: 'control: it was dialled again');
      expect(offered, {true}, reason: 'the offer does not go and come back');
      expectWaits(w, kQrOfferPublicNotReady, 'rounds later');
      // The yes goes straight to the public node: the own node, put aside when the offer was made, is not
      // dialled once more to drop its link once more first.
      final dialsAtYes = ownDials;
      int? dialsAtFirstPublicRead;
      publicOnScan = (_) => dialsAtFirstPublicRead ??= ownDials;
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expect(dialsAtFirstPublicRead, dialsAtYes, reason: 'no dial of the own node between the yes and the public node');
      expect(theirs.expand((l) => l.scans), isNot(contains(1)), reason: 'it goes on from where the own node stopped');
      expectBack(w);
    }, skip: skip);

    // Lanes round 10 (CA, WH, VS, FUX, AC, PROT). Fails when the user's yes holds only as long as the mark that
    // put the dropping node aside: that mark is in memory, the yes is in the file.
    test('the user said yes, the own node still drops the link at the same blocks, and the wallet is opened again: the rest is read from the public node', () async {
      lacks = 0;
      ownDrop = 33;
      publicDrop = 33;
      final w = open(hitFile(), connect, nodes: [own, public], hold: true);
      await rounds(w, 2);
      expectWaits(w, kQrOfferPublicNotReady, 'control: the offer');
      await w.controller.allowPublicCheck();
      await rounds(w, 1);
      await w.controller.saveState();
      expect(kept!['publicAsk'], 2, reason: 'control: the yes is kept');
      expect(w.controller.sync.ledger.height, 32, reason: 'control: the check is not done');
      w.controller.dispose();
      counters();
      publicDrop = null;
      final w2 = open(kept, connect, nodes: [own, public], hold: true);
      // The question was answered: at no moment is the own node named as one at fault, or anything offered.
      final said = <String?>{};
      final offered = <bool>{};
      w2.controller.addListener(() {
        said.add(w2.controller.lastFault);
        offered.add(w2.controller.askPublicCheck);
      });
      await rounds(w2, 4);
      expect(theirs.expand((l) => l.scans), contains(33), reason: 'the public node was asked, as the user said');
      expect(said, isNot(contains('sync_node')));
      expect(offered, {false});
      expect(w2.controller.askPublicCheck, isFalse);
      expectBack(w2);
    }, skip: skip);

    // The same within one session: coming back to the front forgets the nodes put aside (resume).
    test('the user said yes, the own node still drops the link, and the wallet comes back to the front: the rest is read from the public node', () async {
      lacks = 0;
      ownDrop = 33;
      publicDrop = 33;
      final w = open(hitFile(), connect, nodes: [own, public], hold: true);
      await rounds(w, 2);
      await w.controller.allowPublicCheck();
      await rounds(w, 1);
      expect([w.controller.sync.publicAsk, w.controller.sync.ledger.height], [2, 32], reason: 'control: yes, and not done');
      counters();
      publicDrop = null;
      await w.controller.resume();
      await rounds(w, 4);
      expect(theirs.expand((l) => l.scans), contains(33), reason: 'the public node was asked, as the user said');
      expectBack(w);
    }, skip: skip);

    // Lanes round 11 (CA, AC, PROT). The yes lasts until the public node's tip, and the check of the older blocks
    // is done as soon as the reading is past the height the wallet had. Fails when the dropping own node is put
    // aside only while that check is open: in the stretch above that height the wallet, opened again or back at
    // the front, took the own node first for ever, with no public dial, no sum and no button.
    // A wallet that stood at block 64 and reads again; the chain goes to 115.
    Future<Map<String, dynamic>> stoodAt64() async {
      publicTip = 64;
      final first = open(null, connect, nodes: [public]);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 64], reason: 'control');
      await first.controller.saveState();
      final file = {...kept!}..remove('tried');
      first.controller.dispose();
      counters();
      publicTip = null;
      return file;
    }

    // Yes said, the public node read to block 80 (past 64: the check is done) and dropped there.
    Future<QrOpenWallet> yesPastTheHeightItHad() async {
      final file = await stoodAt64();
      lacks = 0;
      ownDrop = 33;
      publicDrop = 81;
      final w = open(file, connect, nodes: [own, public], hold: true);
      await rounds(w, 2);
      expectWaits(w, kQrOfferPublicNotReady, 'control: the offer');
      await w.controller.allowPublicCheck();
      await rounds(w, 1);
      expect([w.controller.sync.publicAsk, w.controller.sync.ledger.height], [2, 80], reason: 'control: yes, past the height it had, not at the tip');
      return w;
    }

    test('the user said yes, the reading is past the height the wallet had, the own node still drops the link, and the wallet is opened again: the rest is read from the public node', () async {
      final w = await yesPastTheHeightItHad();
      await w.controller.saveState();
      expect(kept!['publicAsk'], 2, reason: 'control: the yes is kept');
      expect(kept!.containsKey('left'), isFalse, reason: 'control: nothing is left to check');
      w.controller.dispose();
      counters();
      publicDrop = null;
      ownDrop = 81;
      final w2 = open(kept, connect, nodes: [own, public], hold: true);
      await rounds(w2, 4);
      expect(theirs.expand((l) => l.scans), contains(81), reason: 'the public node was asked, as the user said');
      expectBack(w2);
    }, skip: skip);

    test('the same when the wallet comes back to the front', () async {
      final w = await yesPastTheHeightItHad();
      counters();
      publicDrop = null;
      ownDrop = 81;
      await w.controller.resume();
      await rounds(w, 4);
      expect(theirs.expand((l) => l.scans), contains(81), reason: 'the public node was asked, as the user said');
      expectBack(w);
    }, skip: skip);

    // Fails when a link of the own node that dropped earlier in the round puts that node aside as one that is
    // not ready, although the round ended with the node's own answer: it does not hold the old blocks, and the
    // question of ruling H-2 is asked.
    test('the own node drops the link once and then says that it does not hold the old blocks: the question is asked, and the node is not marked as one at fault', () async {
      lacks = 0;
      ownDrop = 33;
      // From the dropped ask on, every new link is to a node that does not hold the old blocks.
      ownOnScan = (from) {
        if (from == 33) {
          lacks = 60;
          ownDrop = null;
        }
      };
      final w = open(hitFile(), connect, nodes: [own, public], hold: true);
      await rounds(w, 2);
      expect(mine.length, greaterThan(1), reason: 'control: the link dropped and the node was dialled again');
      expect(w.controller.sync.publicAsk, 1, reason: 'the question');
      expect(w.controller.publicCheckQuestion, kQrAskPublicCheck);
      expect(w.controller.lastFault, isNot('sync_node'), reason: 'the node answered: it is not one at fault');
      expect(publicDials, 0);
    }, skip: skip);

    // Fails when a link that dropped once marks the own node as one at fault although the node, dialled again in
    // the same round, served the rest and the check is done.
    test('the own node drops the link once and serves the rest when it is dialled again: the check is done on it, and it is not marked as one at fault', () async {
      lacks = 0;
      ownDrop = 33;
      ownOnScan = (from) {
        if (from == 33) ownDrop = null;
      };
      final w = open(hitFile(), connect, nodes: [own, public], hold: true);
      final offered = <bool>{};
      w.controller.addListener(() => offered.add(w.controller.askPublicCheck));
      await rounds(w, 3);
      expect(mine.length, greaterThan(1), reason: 'control: the link dropped and the node was dialled again');
      expect(publicDials, 0);
      expectView(w, view, 'read again, all from the own node');
      expect(w.controller.lastFault, isNot('sync_node'));
      expect(offered, isNot(contains(true)), reason: 'nothing was offered: the node served');
      // It is still the node the wallet dials first.
      w.controller.forgetFaults();
      expect(w.controller.node?.ownMachine, isTrue);
    }, skip: skip);

    // Lanes round 10 (WH, PROT): an order in which the wallet still holds its wait for the own node when the
    // check is done. The tip the dial heard is one block below the tip the reading heard a moment later, so the
    // reading ends at the height the wallet stood at with the mark still set, and the node is held: no dial
    // comes after to take the mark away. Fails when the offer is shown for as long as the mark is set.
    test('a block lands on the own node between the dial and the reading: the check is done at the tip and nothing is offered', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      lacks = 0;
      ownTip = stood - 20;
      final w = open(hitFile(), connect, nodes: [own, public], hold: true);
      await rounds(w, 2);
      expectWaits(w, kQrOfferPublicBehind, 'control: waiting for the own node');
      ownTip = stood - 1;
      ownGrowAt = 3;
      w.controller.forgetFaults();
      await rounds(w, 2);
      expect(publicDials, 0);
      expect([w.controller.phase, w.controller.sync.ledger.height], [QrWalletPhase.atTip, stood], reason: 'control: read to the tip on the own node');
      expect(w.controller.askPublicCheck, isFalse, reason: 'the check is done');
    }, skip: skip);

    // Lanes round 9 (CA, VS, FUX, AC, PROT): fails when "behind" is said only of a node that was passed over
    // in the dial. One that is still reading the chain has a new block every round: it is taken, read, and
    // left as behind, and the words were those of a node that is not ready.
    test('the own node is still reading the chain and has more blocks every round: the words say it is behind, steadily, and nothing goes to the public node', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      lacks = 0;
      ownTip = 32;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await w.controller.round();
      expectWaits(w, kQrOfferPublicBehind, 'the first round');
      final said = <String>{};
      w.controller.addListener(() => said.add(w.controller.askPublicCheck ? w.controller.publicCheckQuestion : 'none'));
      for (var tip = 48; tip < stood; tip += 16) {
        ownTip = tip;
        w.controller.forgetFaults();
        await w.controller.round();
        expect(w.controller.sync.ledger.height, tip, reason: 'control: read on from the own node');
        expectWaits(w, kQrOfferPublicBehind, 'the own node at block $tip');
      }
      expect(said, {kQrOfferPublicBehind}, reason: 'the words do not change and do not go away');
      // It stops answering as a node: the words are those of a node that is not ready, in that round.
      ownMute = true;
      w.controller.forgetFaults();
      await w.controller.round();
      expectWaits(w, kQrOfferPublicNotReady, 'the own node went mute');
      ownMute = false;
      ownTip = null;
      w.controller.forgetFaults();
      await rounds(w, 3);
      expect(publicDials, 0);
      expectView(w, view, 'read again, all from the own node');
    }, skip: skip);

    // Fails when an own node that has no block the check has not read is taken all the same: every round
    // would then show it as the wallet's node and read nothing from it.
    test('the own node has given all it has and is still behind: it is asked how far it is, and not taken as the wallet\'s node again', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      lacks = 0;
      ownTip = stood - 1;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 3);
      expect(w.controller.sync.ledger.height, stood - 1, reason: 'control: all it has');
      expectWaits(w, kQrOfferPublicBehind, 'control: waiting');
      final before = ownDials;
      var taken = 0;
      void seen() {
        if (w.controller.node == own) taken++;
      }

      w.controller.addListener(seen);
      await rounds(w, 3);
      w.controller.removeListener(seen);
      expect(ownDials, greaterThan(before), reason: 'control: it was asked');
      expect(taken, 0, reason: 'a node with nothing more to give is not the wallet\'s node');
      expectWaits(w, kQrOfferPublicBehind, 'still waiting');
    }, skip: skip);

    // Lanes round 9 (PA, a note for the record): the screen says "Your wallet waits for it", and it does,
    // also while the node is stopped or started again.
    test('the wallet waits for its own node, and that node is gone for a moment: it is still waited for, the offer stays, and nothing goes to the public node', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      lacks = 0;
      ownTip = stood - 1;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 3);
      expectWaits(w, kQrOfferPublicBehind, 'control: waiting');
      ownGone = true;
      w.controller.forgetFaults();
      await rounds(w, 3);
      expect(mine.every((l) => l.closed), isTrue, reason: 'control: no link to the own node');
      expectWaits(w, kQrOfferPublicNotReady, 'the own node is gone for a moment');
      // Back, and caught up: nothing is pressed.
      ownGone = false;
      ownTip = null;
      w.controller.forgetFaults();
      await rounds(w, 4);
      expect(publicDials, 0);
      expectView(w, view, 'read again, all from the own node');
    }, skip: skip);

    // Fails when a node of this machine left for a fault in a round is forgotten by the next dial of it.
    test('the own node answers and its link drops as the old blocks are read: no public node is dialled, the wallet waits and offers', () async {
      lacks = 0;
      ownDrop = 33;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await rounds(w, 3);
      expect(mine.expand((l) => l.scans), contains(1), reason: 'control: it was read from');
      expectWaits(w, kQrOfferPublicNotReady, 'the own node was left for a fault');
      ownDrop = null;
      await rounds(w, 4);
      expect(publicDials, 0);
      expectView(w, view, 'read again, all from the own node');
    }, skip: skip);

    // Lanes round 8 (CA): fails when the own node is taken only while the check has not begun. Once it has
    // begun the file says every key is tried from block 1, and what tells that the check is open is that
    // the wallet is below the chain it had read.
    test('the own node is a block behind the wallet and the check is closed in the middle: opened again, the older blocks are still read from it, and none from the public node', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      final newest = (stood - 1) ~/ 16 * 16 + 1;
      lacks = 0;
      ownTip = stood - 1;
      ownDrop = 33;
      final w = open(hitFile(), connect, nodes: [own]);
      await w.controller.round();
      expect(w.controller.sync.ledger.height, 32, reason: 'control: read in part');
      await w.controller.saveState();
      w.controller.dispose();
      counters();
      ownDrop = null;
      final w2 = open(kept, connect, nodes: [own, public]);
      await rounds(w2, 3);
      expect(mine.expand((l) => l.scans), containsAll([for (var from = 33; from <= newest; from += 16) from]), reason: 'the rest was read from the own node');
      expect(theirs.expand((l) => l.scans), isEmpty, reason: 'no range went to the public node');
      expectWaits(w2, kQrOfferPublicBehind, 'the own node is behind, after a restart in the middle');
    }, skip: skip);

    // The same within one session: the link drops, the round dials again.
    test('the own node is a block behind and its link drops in the middle of the check: the same session reads on from it, and nothing goes to the public node', () async {
      final stood = (hitFile()['ledger'] as Map)['height'] as int;
      final newest = (stood - 1) ~/ 16 * 16 + 1;
      lacks = 0;
      ownTip = stood - 1;
      ownDrop = 33;
      final w = open(hitFile(), connect, nodes: [own, public]);
      await w.controller.round();
      expect(mine.expand((l) => l.scans), contains(1), reason: 'control: the check began on the own node');
      expect(publicDials, 0, reason: 'the round of the drop');
      ownDrop = null;
      w.controller.forgetFaults();
      await rounds(w, 3);
      expect(mine.expand((l) => l.scans), containsAll([for (var from = 33; from <= newest; from += 16) from]));
      expect(w.controller.sync.ledger.height, stood - 1, reason: 'control: all it has');
      expectWaits(w, kQrOfferPublicBehind, 'the own node is behind, after a drop in the middle');
    }, skip: skip);

    // The other side: a wallet with nothing to check again goes on as 11.3.0 does.
    test('a wallet whose blocks are all checked, its own node a block behind: the public node is taken as before, nothing is offered', () async {
      publicTip = 100;
      final first = open(null, connect, nodes: [public]);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 100], reason: 'control');
      await first.controller.saveState();
      final whole = {...kept!};
      first.controller.dispose();
      counters();
      lacks = 0;
      ownTip = 99;
      final w = open(whole, connect, nodes: [own, public]);
      await rounds(w, 3);
      expect(ownDials, greaterThan(0), reason: 'control');
      expect(publicDials, greaterThan(0));
      expect(w.controller.askPublicCheck, isFalse);
      expect(w.controller.phase, QrWalletPhase.atTip);
    }, skip: skip);

    // Fails when a dropping link puts the own node aside, or offers anything, where there is nothing to check:
    // the app holds its node, and a held node whose link drops is dialled again, as in 11.3.0.
    test('a wallet whose blocks are all checked, its own node dropping the link at the next block every time: the node is held as before, nothing public, nothing offered', () async {
      publicTip = 64;
      final first = open(null, connect, nodes: [public]);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 64], reason: 'control');
      await first.controller.saveState();
      final whole = {...kept!};
      first.controller.dispose();
      counters();
      lacks = 0;
      ownDrop = 65;
      final w = open(whole, connect, nodes: [own, public], hold: true);
      final offered = <bool>{};
      w.controller.addListener(() => offered.add(w.controller.askPublicCheck));
      await rounds(w, 4);
      expect(ownDials, greaterThan(4), reason: 'control: the link dropped and was dialled again, round after round');
      expect(mine.expand((l) => l.scans), contains(65), reason: 'control: the drop was at the block after the wallet\'s');
      expect(publicDials, 0, reason: 'the held node is not left');
      expect(offered, isNot(contains(true)));
      expect(w.controller.lastFault, isNot('sync_node'));
      w.controller.forgetFaults();
      expect(w.controller.node?.ownMachine ?? true, isTrue);
    }, skip: skip);

    test('nor after a restart', () async {
      final w = await asked();
      await w.controller.saveState();
      w.controller.dispose();
      counters();
      final w2 = open(kept, connect, nodes: [own, public]);
      expect(w2.controller.askPublicCheck, isTrue);
      await rounds(w2, 5);
      expect(ownDials, greaterThan(0), reason: 'control: rounds were run');
      expectAsked(w2, 'after a restart');
      expect(kept!['publicAsk'], 1);
    }, skip: skip);

    test('nor while the own node is gone for a moment, in the same session or after a restart', () async {
      final w = await asked();
      ownGone = true;
      await rounds(w, 5);
      expectAsked(w, 'the own node gone, the same session');
      w.controller.forgetFaults();
      await rounds(w, 5);
      expectAsked(w, 'the own node gone, dialled again');
      await w.controller.saveState();
      w.controller.dispose();
      counters();
      final w2 = open(kept, connect, nodes: [own, public]);
      await rounds(w2, 5);
      expect(ownDials, greaterThan(0), reason: 'control: it was dialled, in vain');
      expect(mine, isEmpty, reason: 'control');
      expectAsked(w2, 'the own node gone, after a restart');
      ownGone = false;
      await rounds(w2, 5);
      expect(mine, isNotEmpty, reason: 'control: it is back');
      expectAsked(w2, 'the own node back');
      expect(kept!['publicAsk'], 1);
    }, skip: skip);

    test('after the press the old blocks are read from the public node, and the wallet goes back to its own', () async {
      final w = await asked();
      await w.controller.allowPublicCheck();
      expect(w.controller.askPublicCheck, isFalse, reason: 'answered');
      await rounds(w, 4);
      expectBack(w);
      final dials = publicDials;
      await rounds(w, 4);
      expectBack(w);
      expect(publicDials, dials, reason: 'the public node is not dialled again');
    }, skip: skip);

    // Fails when the round that read the old blocks from the public node ends there: the wallet would stay
    // with no node until the next round, though its own node serves the tip.
    test('the round that reads the old blocks from the public node dials the own node again itself: no further round is needed', () async {
      final w = await asked();
      // The press starts a round of its own; none is started here.
      await w.controller.allowPublicCheck();
      for (var i = 0; i < 200 && w.controller.node?.ownMachine != true; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(w.controller.node?.ownMachine, isTrue, reason: 'on the own node at the end of that one round');
      for (var i = 0; i < 50 && kept?['publicAsk'] != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expectBack(w);
    }, skip: skip);

    test('closed after the press and before the end: the reading goes on from the public node with no second question, and ends on the own node', () async {
      final w = await asked();
      publicDrop = 33;
      await w.controller.allowPublicCheck();
      await rounds(w, 2);
      expect(w.controller.sync.ledger.height, 32, reason: 'control: read in part');
      await w.controller.saveState();
      expect(kept!['publicAsk'], 2, reason: 'the file keeps the answer');
      w.controller.dispose();
      counters();
      publicDrop = null;
      final w2 = open(kept, connect, nodes: [own, public]);
      final questions = <bool>{w2.controller.askPublicCheck};
      w2.controller.addListener(() => questions.add(w2.controller.askPublicCheck));
      await rounds(w2, 4);
      expectBack(w2);
      expect(theirs.expand((l) => l.scans), isNot(contains(1)), reason: 'it goes on from where it stopped');
      expect(questions, {false}, reason: 'the user is not asked a second time');
    }, skip: skip);

    test('an own node that holds the blocks: never asked, no public node dialled', () async {
      lacks = 0;
      final w = open(hitFile(), connect, nodes: [own, public]);
      final questions = <bool>{w.controller.askPublicCheck};
      w.controller.addListener(() => questions.add(w.controller.askPublicCheck));
      await rounds(w, 4);
      expectView(w, view, 'read again from the own node');
      expect(w.controller.node?.ownMachine, isTrue);
      expect(publicDials, 0);
      expect(questions, {false});
      expect(kept!.containsKey('publicAsk'), isFalse);
    }, skip: skip);

    test('a wallet with a public node only (a phone): never asked, read again from it', () async {
      final w = open(hitFile(), connect, nodes: [public]);
      final questions = <bool>{w.controller.askPublicCheck};
      w.controller.addListener(() => questions.add(w.controller.askPublicCheck));
      await rounds(w, 4);
      expectView(w, view, 'read again');
      expect(theirs.expand((l) => l.scans), contains(1), reason: 'control');
      expect(w.controller.node, public);
      expect(questions, {false});
      expect(kept!.containsKey('publicAsk'), isFalse);
    }, skip: skip);

    test('no node runs on this machine: never asked, read again from the public node, and the link to it is kept', () async {
      ownGone = true;
      final w = open(hitFile(), connect, nodes: [own, public]);
      final questions = <bool>{w.controller.askPublicCheck};
      w.controller.addListener(() => questions.add(w.controller.askPublicCheck));
      await w.controller.round();
      expectView(w, view, 'read again');
      expect(w.controller.node, public);
      final read = theirs.where((l) => l.scans.isNotEmpty).toList();
      expect(read, hasLength(1), reason: 'control: read over one link');
      expect(read.single.closed, isFalse, reason: 'it is not hung up at the end');
      await rounds(w);
      expectView(w, view, 'and it stays so');
      expect(read.single.closed, isFalse);
      expect(w.controller.node, public);
      expect(questions, {false});
    }, skip: skip);

    // Fails when the way back is tried once and then given up (the public node is dialled again and kept),
    // and when the file does not keep that the wallet is on its way back.
    test('the own node is a block behind when the old blocks are read: nothing more goes to the public node, also after a restart, and the wallet is on its own node once that has caught up', () async {
      final w = await asked();
      ownTip = main.length - 1;
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expect(w.controller.sync.ledger.height, main.length, reason: 'control: read whole');
      expect(theirs.expand((l) => l.scans), isNotEmpty, reason: 'control: from the public node');
      expect(theirs.every((l) => l.closed), isTrue, reason: 'no link to the public node is kept');
      expect(theirs.fold<int>(0, (n, l) => n + l.asks), 0, reason: 'nothing but the reading was asked of it');
      expect(w.controller.node, isNull);
      expect(qrSyncingLine(w.controller), contains('Waiting for your own node'));
      final dials = publicDials;
      await rounds(w, 4);
      expect(publicDials, dials, reason: 'the public node is not dialled again');
      await w.controller.saveState();
      expect(kept!['publicAsk'], 3, reason: 'the file keeps that the wallet is on its way back');
      w.controller.dispose();
      counters();
      final w2 = open(kept, connect, nodes: [own, public]);
      await rounds(w2, 4);
      expect(ownDials, greaterThan(0), reason: 'control');
      expect(publicDials, 0, reason: 'after a restart');
      expect(w2.controller.askPublicCheck, isFalse, reason: 'and nothing is asked a second time');
      ownTip = null;
      await rounds(w2, 4);
      expectView(w2, view, 'on its own node');
      expect(w2.controller.node?.ownMachine, isTrue);
      expect(publicDials, 0);
      expect(kept!.containsKey('publicAsk'), isFalse);
    }, skip: skip);

    // Fails when the way back is known in memory only: the wallet opened again does not know of it.
    test('closed after the press, opened again while the own node is not up, which comes up during the reading: the wallet ends on its own node', () async {
      final w = await asked();
      publicDrop = 33;
      await w.controller.allowPublicCheck();
      await rounds(w, 2);
      expect(w.controller.sync.ledger.height, 32, reason: 'control: read in part');
      await w.controller.saveState();
      w.controller.dispose();
      counters();
      publicDrop = null;
      ownGone = true;
      publicOnScan = (_) => ownGone = false;
      final w2 = open(kept, connect, nodes: [own, public]);
      await rounds(w2, 4);
      expect(theirs.expand((l) => l.scans), isNotEmpty, reason: 'control: read on from the public node');
      expectView(w2, view, 'read again');
      expect(w2.controller.node?.ownMachine, isTrue, reason: 'back on the node of this machine');
      expect(theirs.every((l) => l.closed), isTrue, reason: 'no link to the public node is left open');
      expect(theirs.fold<int>(0, (n, l) => n + l.asks), 0, reason: 'nothing but the reading was asked of it');
      expect(kept!.containsKey('publicAsk'), isFalse);
    }, skip: skip);

    // Fails when "no own node is behind" is read as "no node answers on this machine".
    test('on its way back, the own node answers and the follow on it fails: it is waited for, and the public node is not dialled', () async {
      final w = await asked();
      ownTip = main.length - 1;
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expect(w.controller.sync.ledger.height, main.length, reason: 'control: read whole');
      expect(w.controller.node, isNull, reason: 'control: waiting for the own node');
      ownTip = null;
      ownFails = true;
      final dials = publicDials, own = ownDials;
      for (var i = 0; i < 3; i++) {
        w.controller.forgetFaults();
        await rounds(w, 2);
      }
      expect(ownDials, greaterThan(own), reason: 'control: it was dialled and answered');
      expect(publicDials, dials, reason: 'the public node is not dialled while a node answers on this machine');
      expect(theirs.fold<int>(0, (n, l) => n + l.asks), 0);
      expect(qrSyncingLine(w.controller), contains('Waiting for your own node'));
      await w.controller.saveState();
      expect(kept!['publicAsk'], 3);
      ownFails = false;
      w.controller.forgetFaults();
      await rounds(w, 4);
      expectView(w, view, 'on its own node');
      expect(w.controller.node?.ownMachine, isTrue);
      expect(publicDials, dials);
    }, skip: skip);

    // A link to the own node held from the round before is an answer of that node as a dial is.
    test('on its way back, the link to the own node is held from the round before and its follow ends in a fault: the public node is not dialled', () async {
      publicTip = 100;
      final first = open(null, connect, nodes: [public]);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 100], reason: 'control');
      await first.controller.saveState();
      final old = {...kept!}..remove('tried');
      first.controller.dispose();
      counters();

      ownTip = 100;
      final w = open(old, connect, nodes: [own, public]);
      await rounds(w, 5);
      expectAsked(w, 'control: asked');
      ownTip = 99;
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expect(w.controller.sync.ledger.height, 100, reason: 'control: read whole from the public node');
      expect(w.controller.node, isNull, reason: 'control: waiting for the own node');
      // The own node has 112 blocks and serves them; its link drops as the blocks are read. Its headers
      // were checked first: block 112 is a tip the wallet knows of.
      lacks = 0;
      ownTip = 112;
      ownDrop = 97;
      w.controller.forgetFaults();
      await w.controller.round();
      expect(w.controller.sync.ledger.height, 100, reason: 'control: nothing was read');
      // Dialled again it stands at block 100: nothing to read, not the tip the wallet knows of. The link is held.
      ownTip = 100;
      ownDrop = null;
      w.controller.forgetFaults();
      await w.controller.round();
      expect(w.controller.node?.ownMachine, isTrue, reason: 'control: the link to the own node is held');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: 'control: below a tip known by its work');
      // Fails when the waiting line shows whenever the wallet is on its way back, a node held or not.
      expect(qrSyncingLine(w.controller), isNot(contains('Waiting for your own node')), reason: 'it is on that node');
      await w.controller.saveState();
      expect(kept!['publicAsk'], 3, reason: 'control: still on its way back');
      // The round starts on that link, and the follow on it ends in a fault that is no dropped link.
      final dials = publicDials, ownBefore = ownDials;
      ownOtherChain = true;
      await w.controller.round();
      expect(w.controller.lastFault, 'qr_wallet_chain', reason: 'control: left for the fault');
      expect(ownDials, ownBefore, reason: 'control: it was not dialled in this round');
      expect(publicDials, dials, reason: 'a node on this machine answered: the public node is not dialled');
      expect(w.controller.sync.publicAsk, 3);
    }, skip: skip);

    // Fails when the press saves with no care for a save that does not land.
    test('the wallet file can not be written at the press: the yes stands, nothing is thrown, and the reading goes on', () async {
      final w = await asked();
      failSave = true;
      await w.controller.allowPublicCheck();
      expect(w.controller.askPublicCheck, isFalse);
      failSave = false;
      await rounds(w, 4);
      expectBack(w);
    }, skip: skip);

    // Fails when an own node that answers is waited for whatever it serves: the wallet then waits for ever.
    test('on its way back, the own node is at the tip and does not serve the blocks the wallet needs next: the user is asked again, and no public node is dialled before the press', () async {
      // A wallet file of the old kind that stood at block 100.
      publicTip = 100;
      final first = open(null, connect, nodes: [public]);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 100], reason: 'control');
      await first.controller.saveState();
      final old = {...kept!}..remove('tried');
      first.controller.dispose();
      counters();

      ownTip = 100;
      final w = open(old, connect, nodes: [own, public]);
      await rounds(w, 5);
      expectAsked(w, 'control: asked the first time');
      ownTip = 99;
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expect(w.controller.sync.ledger.height, 100, reason: 'control: read whole from the public node');
      expect(w.controller.node, isNull, reason: 'control: waiting for the own node, which is a block behind');
      // The machine was off for a while: the own node is at the tip again, and holds none of the blocks between.
      ownTip = null;
      publicTip = null;
      lacks = main.length;
      final dials = publicDials;
      w.controller.forgetFaults();
      await rounds(w, 4);
      expect(mine.expand((l) => l.scans), contains(97), reason: 'control: the own node was asked for the range of the next blocks');
      expect(w.controller.askPublicCheck, isTrue, reason: 'asked, not left waiting');
      expect(publicDials, dials, reason: 'no public node before the press');
      expect(w.controller.spendable, isNull);
      await w.controller.allowPublicCheck();
      await rounds(w, 4);
      expectBack(w);
    }, skip: skip);

    // Fails when the line of a wallet that waits for no node is shown before any node was asked.
    test('right after the press the line does not say that no node serves the old blocks', () async {
      final w = await asked();
      expect(qrSyncingLine(w.controller), kQrAskPublicCheck, reason: 'control');
      publicOnScan = (_) => expect(qrSyncingLine(w.controller), startsWith('Checking older blocks again'));
      final pressed = w.controller.allowPublicCheck();
      expect(qrSyncingLine(w.controller), startsWith('Checking older blocks again'));
      await pressed;
      await rounds(w, 4);
      expectBack(w);
    }, skip: skip);

    // Fails without the removal in qrStateForBackup.
    test('a backup holds neither the question nor the yes: they are about this device and its node', () async {
      final w = await asked();
      await w.controller.saveState();
      expect(kept!['publicAsk'], 1, reason: 'control');
      expect(qrStateForBackup(kept!).containsKey('publicAsk'), isFalse, reason: 'asked');
      publicDrop = 33;
      await w.controller.allowPublicCheck();
      await rounds(w, 2);
      await w.controller.saveState();
      expect(kept!['publicAsk'], 2, reason: 'control');
      expect(kept!.containsKey('left'), isTrue, reason: 'control');
      final backup = qrStateForBackup(kept!);
      expect(backup.containsKey('publicAsk'), isFalse, reason: 'answered');
      expect(backup['left'], kept!['left'], reason: 'the chain the wallet had read is kept');
      // On a phone, which has no node of its own: read on with no question.
      w.controller.dispose();
      counters();
      publicDrop = null;
      final phone = open(jsonDecode(jsonEncode(backup)) as Map<String, dynamic>, connect, nodes: [public]);
      expect(phone.controller.askPublicCheck, isFalse);
      await rounds(phone, 4);
      expectView(phone, view, 'restored on a phone');
    }, skip: skip);

    // Fails when the question stays up while the own node serves the old blocks after all.
    test('asked, and then the own node serves the old blocks after all: the question goes as soon as it does, and no public node is dialled', () async {
      final w = await asked();
      var askedWhileRead = 0;
      // Fails when a line of a wallet with no node stays up while a node is read from.
      final lines = <String>{};
      w.controller.addListener(() {
        if (w.controller.askPublicCheck && w.controller.sync.ledger.height > 0) askedWhileRead += 1;
        if (w.controller.phase != QrWalletPhase.atTip && w.controller.sync.ledger.height > 16) lines.add(qrSyncingLine(w.controller).split(':').first);
      });
      lacks = 0;
      await rounds(w, 4);
      expectView(w, view, 'read again from the own node');
      expect(askedWhileRead, 0);
      expect(lines, {'Checking older blocks again'}, reason: 'the line while the blocks are read');
      expect(publicDials, 0);
      expect(kept!.containsKey('publicAsk'), isFalse);
    }, skip: skip);
  });

  // Fails without `|| again` in the follow's `save`: the reading ends at the height it began at, and the
  // save on its way took the mark that says there is something to save.
  test('a reading again in the middle of which the file was saved for another reason is saved when it ends', () async {
    late QrOpenWallet w;
    Future<void>? dismissed;
    Map<String, dynamic>? half;
    final node = _Link(main, timeMs)
      ..onScan = (from) {
        // "Not finished" is read and dismissed while the blocks from 49 are waited for.
        if (from == 49) dismissed ??= w.controller.dismissUnfinished().then((_) => half = kept);
      };
    w = open({
      ...hitFile(),
      'unfinished': [
        {'kind': 'send', 'amount': '5', 'at': 1},
      ],
    }, (_) async => node);
    expect(w.controller.unfinished, hasLength(1), reason: 'control');
    await w.controller.round();
    await dismissed;
    expect((half!['ledger'] as Map)['height'], 48, reason: 'control: saved in the middle of the reading');
    expect(half!.containsKey('left'), isTrue, reason: 'control');
    expectView(w, view, 'read again');
    expect((kept!['ledger'] as Map)['height'], main.length, reason: 'the file holds the end of the reading');
    expect(kept!['tried'], [1, 2, 3, 4, 5, 6, 7, 8]);
    expect(kept!.containsKey('left'), isFalse);
  }, skip: skip);

  test('a long reading that was saved on its way is saved when it ends, also at the height it began at', () async {
    // The same wallet with a controller that saves after every range read on the way, as the
    // save of a long reading does.
    final sync = open(hitFile(), (_) async => _Link(main, timeMs)).controller.sync;
    var saves = 0;
    final c = QrWalletController(
      sync: sync,
      nodes: () => [public],
      connect: (_) async => _Link(main, timeMs),
      save: (s) async {
        saves += 1;
        kept = jsonDecode(jsonEncode(s)) as Map<String, dynamic>;
      },
      progressSave: Duration.zero,
    );
    await c.round();
    expect(c.phase, QrWalletPhase.atTip);
    expect(saves, greaterThan(1), reason: 'control: it was saved on its way');
    expect((kept!['ledger'] as Map)['height'], main.length, reason: 'the file holds the end of the reading');
    expect(kept!.containsKey('left'), isFalse);
    c.dispose();
  }, skip: skip);

  group('the reading again meets another chain, on chains made here', () {
    final payer = Uint8List(32)..[0] = 0x6c;
    final keys = QrWalletKeys.fromSeed(payer);
    const a = QrNodeAddress('a.example', 30604), b = QrNodeAddress('b.example', 30604);
    Map<String, dynamic>? file;
    var saves = 0;

    // The blocks of `of` up to `height`, on a ledger of somebody else's: a branch can go on from there.
    TestChain copyOf(TestChain of, int height, {bool quiet = true}) {
      final reader = testLedger(QrWalletKeys.fromSeed(Uint8List(32)..[31] = 0x99));
      final copy = TestChain([reader], of.genesis, quiet: quiet);
      for (final block in of.blocks.take(height)) {
        expect(reader.addBlock(copy.height + 1, block.header, block.served).ok, isTrue, reason: 'control');
        copy.blocks.add(block);
      }
      return copy;
    }

    BigInt work(TestChain c) => c.blocks.fold(BigInt.zero, (n, x) => n + qrBlockWork(qrDecodeHeader(x.header).bits));

    // The wallet of `payer` on the public nodes `at`. A hash that meets any work: no real work was made.
    QrOpenWallet on(Map<QrNodeAddress, TestNode> at, Map<String, dynamic>? saved, {Uint8List? Function(Uint8List header)? hash, bool hold = false}) {
      final w = qrOpenWallet(
        seed: payer,
        network: testRegtest,
        saved: saved,
        hold: hold,
        nodes: () => at.keys.toList(),
        save: (s) async {
          saves += 1;
          file = jsonDecode(jsonEncode(s)) as Map<String, dynamic>;
        },
        connect: (n) async {
          // The first of the list answers first.
          if (n != at.keys.first) await Future<void>.delayed(const Duration(milliseconds: 100));
          return at[n]!;
        },
        hash: hash ?? (_) => Uint8List(32)..[31] = 1,
        nowMs: () => testNow,
      );
      expect(w.startedAgain, isNull, reason: 'control: the file was taken');
      return w;
    }

    // Fails without the `reorg_start_again` case of the follow (sync.startAgain): the wallet then stands on the
    // light branch, and every node of its own chain is left for that reason, round after round.
    test('read again onto a lighter branch deeper than the wallet can go back from: on a node of its own chain the reading starts once more, and ends at that chain\'s tip', () async {
      final shared = testChainWith(keys, [testShe * BigInt.from(8), testShe * BigInt.two], quiet: true);
      final light = copyOf(shared, 25)..empty(25 + qrReorgMaxDepth + 20);
      final heavy = copyOf(shared, 25);
      for (var i = 0; i < 300; i++) {
        heavy.add(stepMs: 1000);
      }
      expect(work(heavy), greaterThan(work(light)), reason: 'control');

      final first = on({a: TestNode(heavy)}, null);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 325], reason: 'control');
      await first.controller.saveState();
      final notes = first.controller.sync.ledger.notes.map(_note).toList(), sum = first.controller.spendable;
      expect(sum, testShe * BigInt.from(10), reason: 'control');
      final old = {...file!}..remove('tried');

      void expectHeavy(QrOpenWallet w, String why) {
        expect(w.controller.phase, QrWalletPhase.atTip, reason: '$why: ${w.controller.lastFault}');
        expect(w.controller.sync.ledger.height, 325, reason: why);
        expect(w.controller.sync.ledger.notes.map(_note).toList(), notes, reason: why);
        expect(w.controller.spendable, sum, reason: why);
      }

      // In one session: the light branch from the first node, then the other node.
      final both = on({a: TestNode(light), b: TestNode(heavy)}, old);
      var highest = 0;
      both.controller.addListener(() {
        if (both.controller.sync.ledger.height > highest) highest = both.controller.sync.ledger.height;
      });
      await rounds(both);
      expect(highest, light.height, reason: 'control: the light branch was read to its tip');
      expectHeavy(both, 'one session');

      // Closed on the light branch; opened again where only a node of the heavy chain answers.
      final w = on({a: TestNode(light)}, old);
      await rounds(w);
      expect(w.controller.sync.ledger.height, light.height, reason: 'control');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: 'control');
      expect(w.controller.spendable, isNull);
      await w.controller.saveState();
      expect((file!['ledger'] as Map)['height'], light.height, reason: 'control');
      expect(file!.containsKey('left'), isTrue, reason: 'control');
      final w2 = on({b: TestNode(heavy)}, file);
      await rounds(w2);
      expectHeavy(w2, 'after a restart');
      await w2.controller.saveState();
      expect(file!.containsKey('left'), isFalse);
      expect((file!['ledger'] as Map)['height'], 325);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

    // Fails when a tip known by its work on a branch read before is kept over the restart of the reading:
    // the chain the wallet then reads is lower than that tip, and would not count as read to the tip.
    test('a branch whose checked headers stand above the wallet\'s own chain, then the reading starts once more on that chain: it ends at its tip in the same session', () async {
      const c = QrNodeAddress('c.example', 30604);
      final shared = testChainWith(keys, [testShe * BigInt.from(8), testShe * BigInt.two], quiet: true);
      final heavy = copyOf(shared, 25);
      for (var i = 0; i < qrReorgMaxDepth + 40; i++) {
        heavy.add(stepMs: 1000);
      }
      // A short light branch, and a long one that parts from it at block 50 and goes above the heavy chain.
      final short = copyOf(shared, 25)..empty(60);
      final long = copyOf(short, 50)..add(stepMs: 1000);
      long.empty(heavy.height + 100);
      expect(work(heavy), greaterThan(work(long)), reason: 'control');
      expect(work(long), greaterThan(work(short)), reason: 'control');

      final first = on({a: TestNode(heavy)}, null);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, heavy.height], reason: 'control');
      await first.controller.saveState();
      final sum = first.controller.spendable;
      final old = {...file!}..remove('tried');

      final at = <QrNodeAddress, TestNode>{a: TestNode(short)};
      final w = on(at, old);
      await rounds(w);
      expect(w.controller.sync.ledger.height, short.height, reason: 'control: read again on the short branch');
      // The long branch: its headers are checked, its blocks read, and the link drops above the heavy chain's height.
      final drops = _Drops(long)..dropFrom = qrWalletRangeStart(heavy.height + 40);
      at
        ..clear()
        ..[b] = drops;
      w.controller.forgetFaults();
      await rounds(w);
      expect(w.controller.sync.ledger.height, greaterThan(heavy.height), reason: 'control: on the long branch, above the heavy chain');
      expect(w.controller.sync.ledger.height, lessThan(long.height), reason: 'control: not at its tip');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: 'control');
      // The wallet's own chain: deeper than it can go back, so the reading starts once more.
      at
        ..clear()
        ..[c] = TestNode(heavy);
      w.controller.forgetFaults();
      await rounds(w);
      expect(w.controller.sync.ledger.height, heavy.height, reason: 'control: read again on the heavy chain: ${w.controller.lastFault}');
      expect(w.controller.phase, QrWalletPhase.atTip, reason: 'a tip of the branch left is not waited for');
      expect(w.controller.spendable, sum);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

    // The wallet of `payer` read to the tip of a chain of 25 shared blocks and many more, then, from a file of
    // 11.3.0's kind, read again on a node that is 10 blocks behind: short of the chain it had, and closed.
    Future<({TestChain shared, TestChain whole, TestChain part, Map<String, dynamic> saved})> readInPart({bool written = false}) async {
      final shared = testChainWith(keys, [testShe * BigInt.from(8), testShe * BigInt.two], quiet: true);
      final whole = copyOf(shared, 25);
      for (var i = 0; i < qrReorgMaxDepth + 100; i++) {
        whole.add(stepMs: 1000);
      }
      final part = copyOf(whole, whole.height - 10);
      final first = on({a: TestNode(whole)}, null);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, whole.height], reason: 'control');
      await first.controller.saveState();
      final old = {...file!}..remove('tried');
      file = null;
      final w = on({a: TestNode(part)}, old);
      await rounds(w);
      expect(w.controller.sync.ledger.height, part.height, reason: 'control: read in part, the node is behind');
      expect(w.controller.spendable, isNull);
      if (written) {
        expect((file?['ledger'] as Map?)?['height'], part.height, reason: 'what was read from a node that was left is written');
        expect(qrSyncingLine(w.controller), contains('fewer blocks'), reason: 'no check is said to be on its way');
        // Fails when every round on a node that stays behind writes the whole wallet file again.
        final before = saves;
        await rounds(w, 4);
        expect(w.controller.sync.ledger.height, part.height, reason: 'control: nothing more was read');
        expect(saves, before, reason: 'nothing was read: the file is not written again');
      }
      await w.controller.saveState();
      w.controller.dispose();
      return (shared: shared, whole: whole, part: part, saved: file!);
    }

    Future<void> expectNothingDropped(QrOpenWallet w, int height, String fault) async {
      var lowest = height;
      w.controller.addListener(() {
        if (w.controller.sync.ledger.height < lowest) lowest = w.controller.sync.ledger.height;
      });
      await rounds(w);
      expect(lowest, height, reason: 'nothing read is dropped');
      expect(w.controller.sync.ledger.height, height);
      expect(w.controller.phase, isNot(QrWalletPhase.atTip));
      expect(w.controller.lastFault, fault);
    }

    // Fails when a round that left its node says there is nothing to save.
    test('read in part from a node that is behind and was left: what was read is in the file, and no check is said to be on its way', () async {
      await readInPart(written: true);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

    // Fails when a chain of less work makes the wallet drop what it has read (the branch parts deeper than the
    // wallet can go back, and its tip lies among the blocks the wallet still holds).
    test('in the middle of the reading, a node on a short branch of less work that parts far below: nothing read is dropped, and the node is left', () async {
      final r = await readInPart();
      // Its tip among the blocks the wallet still holds, and far below them.
      for (final tip in [140, 40]) {
        final short = copyOf(r.shared, 25)..empty(tip);
        expect(work(short), lessThan(work(r.part)), reason: 'control');
        await expectNothingDropped(on({b: TestNode(short)}, r.saved), r.part.height, 'node_behind');
      }

      final w3 = on({b: TestNode(r.whole)}, r.saved);
      await rounds(w3);
      expect([w3.controller.phase, w3.controller.sync.ledger.height], [QrWalletPhase.atTip, r.whole.height]);
      expect(w3.controller.spendable, testShe * BigInt.from(10));
    }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

    // Fails when the work a node's headers claim is believed: the headers hold together and claim more work than
    // the part read, and their hashes do not meet it.
    test('a node on a deep branch whose headers claim more work and have none: nothing read is dropped, and the node is left for its headers', () async {
      final r = await readInPart();
      final claims = copyOf(r.shared, 25);
      for (var i = 0; i < qrReorgMaxDepth + 300; i++) {
        claims.add(stepMs: 500);
      }
      expect(work(claims), greaterThan(work(r.part)), reason: 'control: it claims more');
      final theirs = {for (final x in claims.blocks.skip(25)) _h(x.header)};
      Uint8List? hash(Uint8List header) => theirs.contains(_h(header)) ? Uint8List.fromList(List.filled(32, 0xff)) : (Uint8List(32)..[31] = 1);
      final w = on({b: TestNode(claims)}, r.saved, hash: hash);
      var lowest = r.part.height;
      w.controller.addListener(() {
        if (w.controller.sync.ledger.height < lowest) lowest = w.controller.sync.ledger.height;
      });
      await rounds(w);
      expect(lowest, r.part.height, reason: 'nothing read is dropped for work that is only claimed');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip));
      expect(w.controller.lastFault, isNot('node_behind'), reason: 'it is left for its headers');
      expect(w.controller.spendable, isNull);

      // Control: the same headers with their work done are a heavier chain, and the reading starts again on it.
      final w2 = on({b: TestNode(claims)}, r.saved);
      await rounds(w2);
      expect([w2.controller.phase, w2.controller.sync.ledger.height], [QrWalletPhase.atTip, claims.height]);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

    // Fails when the work a node's headers claim is summed with no look at the headers: the pass then runs for
    // as long as the node serves any.
    test('a node that names a tip without end and serves headers that do not hold together: asked a few times and left, nothing read is dropped', () async {
      final r = await readInPart();
      final lying = _Endless(copyOf(r.shared, 25)..empty(40));
      final w = on({b: lying}, r.saved);
      var lowest = r.part.height;
      w.controller.addListener(() {
        if (w.controller.sync.ledger.height < lowest) lowest = w.controller.sync.ledger.height;
      });
      await w.controller.round();
      expect(lying.asks, greaterThan(0), reason: 'control');
      expect(lying.asks, lessThan(2 * qrReorgMaxDepth ~/ qrWalletRange), reason: 'the pass ends at the first header that does not hold');
      expect(lowest, r.part.height);
      expect(w.controller.phase, isNot(QrWalletPhase.atTip));
    }, skip: skip, timeout: const Timeout(Duration(minutes: 5)));

    // A send in block 26 whose record the file still has, and the tip at block 60.
    Future<({TestChain chain, Map<String, dynamic> old, String digest})> landed() async {
      final chain = testChainWith(keys, [testShe * BigInt.from(8), testShe * BigInt.two], quiet: true);
      final node = TestNode(chain), w = on({a: node}, null);
      await rounds(w);
      final to = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x6d), addressIndex: 0);
      await w.controller.send(to: to, amount: testShe, fee: testLevy, book: testBook, prove: testProve);
      final digest = _h(w.controller.waitingTxs.single.digest);
      node.mine();
      chain.empty(60);
      await rounds(w);
      expect(w.controller.handedTxs, isEmpty, reason: 'control: it landed');
      await w.controller.saveState();
      expect(file!['handed'], hasLength(1), reason: 'control: the file still has its record');
      return (chain: chain, old: {...file!}..remove('tried'), digest: digest);
    }

    void expectQuiet(QrOpenWallet w, String why) {
      expect(w.controller.waitingTxs, isEmpty, reason: '$why: it is not on its way again');
      expect(w.controller.handedTxs, isEmpty, reason: why);
      expect(w.controller.lapsedTxs, isEmpty, reason: '$why: nor did it fail');
    }

    Future<void> expectKept(QrOpenWallet w, String digest, String why) async {
      await w.controller.saveState();
      expect(((file!['handed'] as List?) ?? const []).map((h) => (h as Map)['digest']), [digest], reason: '$why: its record is in the file');
    }

    Future<void> expectEnds(TestChain chain) async {
      final w = on({b: TestNode(chain)}, file);
      await rounds(w);
      expect([w.controller.phase, w.controller.sync.ledger.height], [QrWalletPhase.atTip, chain.height]);
      expectQuiet(w, 'landed');
      expect(testHeld(w.controller.sync.ledger), testShe * BigInt.from(9) - testLevy);
    }

    // Fails when _followEnded clears _branchUnread while the reading is short of the chain the wallet had.
    test('a send that landed before the update, read again on a node behind its block: it is not said to be on its way again, its record stays, and on a whole node it has landed', () async {
      final l = await landed();
      final w = on({a: TestNode(copyOf(l.chain, 25))}, l.old);
      expectQuiet(w, 'as the file says');
      w.controller.addListener(() => expectQuiet(w, 'while it is read again'));
      await rounds(w);
      expect(w.controller.sync.ledger.height, 25, reason: 'control: the node is behind the block that has it');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip));
      expectQuiet(w, 'on the node behind');
      await expectKept(w, l.digest, 'on the node behind');
      await expectEnds(l.chain);
    }, skip: skip);

    // Fails when a wallet opened in the middle of the reading judges its records by the part read so far.
    // Opened below the block that has the send, the wallet can not know yet that it landed (the file
    // keeps the record, not what became of it): it is held as on its way, on the safe side, with no
    // figure shown, and is never said to have failed.
    test('the same, closed and opened again on the node behind: the send is held, not said to have failed, and its record stays', () async {
      final l = await landed();
      final w = on({a: TestNode(copyOf(l.chain, 25))}, l.old);
      await rounds(w);
      await w.controller.saveState();
      expect(file!.containsKey('left'), isTrue, reason: 'control: closed in the middle of the reading');
      final w2 = on({a: TestNode(copyOf(l.chain, 25))}, file);
      void expectHeld(String why) {
        expect(w2.controller.lapsedTxs, isEmpty, reason: '$why: it did not fail');
        expect(qrHoldLine(w2.controller), isNull, reason: why);
        expect(w2.controller.waitingTxs.map((t) => _h(t.digest)), everyElement(l.digest), reason: '$why: nothing else is on its way');
        expect(w2.controller.spendable, isNull, reason: '$why: no figure of a chain read in part');
      }

      expectHeld('opened again');
      w2.controller.addListener(() => expectHeld('opened again, while it follows'));
      await rounds(w2);
      expect(w2.controller.sync.ledger.height, 25, reason: 'control');
      expect(w2.controller.phase, isNot(QrWalletPhase.atTip));
      expectHeld('opened again, on the node behind');
      await expectKept(w2, l.digest, 'opened again');
      await expectEnds(l.chain);
    }, skip: skip);

    test('a send that landed, read again on a lighter branch that does not have it and is past its last block, closed and opened again there: it is not said that it was not sent, and its coins are not free', () async {
      final l = await landed();
      // The wallet's chain goes on fast from the block 60 of the file: it has more work than the branch.
      final heavy = copyOf(l.chain, 25);
      for (final block in l.chain.blocks.skip(25)) {
        expect(heavy.maker.addBlock(heavy.height + 1, block.header, block.served).ok, isTrue, reason: 'control');
        heavy.blocks.add(block);
      }
      for (var i = 0; i < 200; i++) {
        heavy.add(stepMs: 1000);
      }
      final light = copyOf(l.chain, 25, quiet: false)..empty(180);
      expect(work(heavy), greaterThan(work(light)), reason: 'control');
      final at = on({a: TestNode(heavy)}, {...l.old, 'tried': [1, 2, 3, 4, 5, 6, 7, 8]});
      await rounds(at);
      expect([at.controller.phase, at.controller.sync.ledger.height], [QrWalletPhase.atTip, 260], reason: 'control');
      await at.controller.saveState();
      final old = {...file!, 'handed': l.old['handed']}..remove('tried');

      void expectNotFailed(QrOpenWallet w, String why) {
        expect(w.controller.lapsedTxs, isEmpty, reason: why);
        expect(qrHoldLine(w.controller), isNull, reason: why);
        expect(w.controller.spendable, isNull, reason: '$why: no coin is free');
      }

      final w = on({a: TestNode(light)}, old);
      await rounds(w);
      expect(w.controller.sync.ledger.height, 180, reason: 'control');
      expectNotFailed(w, 'on the branch');
      await expectKept(w, l.digest, 'on the branch');

      final w2 = on({a: TestNode(light)}, file);
      expectNotFailed(w2, 'opened again');
      w2.controller.addListener(() => expectNotFailed(w2, 'opened again, while it follows'));
      await rounds(w2);
      expect(w2.controller.sync.ledger.height, 180, reason: 'control');
      expectNotFailed(w2, 'opened again, on the branch');
      await expectKept(w2, l.digest, 'opened again');
      await expectEnds(heavy);
    }, skip: skip);

    // Fails when the offer is shown for as long as its mark is set: an own node on a chain of more work and
    // fewer blocks than the one the wallet had ends the check below the height the wallet stood at. The app
    // holds its node, so no dial comes after to take the mark away.
    test('waited for, the own node comes up on a heavier chain that is lower than the one the wallet had: read to its tip, and nothing is offered any more', () async {
      const mine = QrNodeAddress('own', 30604, ownMachine: true);
      final shared = testChainWith(keys, [testShe], quiet: true);
      final light = copyOf(shared, 25)..empty(100);
      final heavy = copyOf(shared, 25);
      for (var i = 0; i < 65; i++) {
        heavy.add(stepMs: 1000);
      }
      expect(work(heavy), greaterThan(work(light)), reason: 'control');
      final first = on({mine: TestNode(light)}, null);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 100], reason: 'control');
      await first.controller.saveState();

      final node = _Drops(heavy)..mute = true;
      final w = on({mine: node}, {...file!}..remove('tried'), hold: true);
      await rounds(w, 2);
      expect(w.controller.askPublicCheck, isTrue, reason: 'control: the own node is waited for');
      expect(w.controller.publicCheckQuestion, kQrOfferPublicNotReady, reason: 'control');
      node.mute = false;
      // At no moment is the public node offered for a check that is done.
      var offeredDone = 0;
      void seen() {
        final c = w.controller;
        if (c.askPublicCheck && c.sync.ledger.codesWhole && !c.sync.shortOfLeft) offeredDone++;
      }

      w.controller.addListener(seen);
      await rounds(w);
      w.controller.removeListener(seen);
      expect([w.controller.phase, w.controller.sync.ledger.height], [QrWalletPhase.atTip, 90], reason: '${w.controller.lastFault}');
      expect(w.controller.askPublicCheck, isFalse, reason: 'the check is done');
      expect(offeredDone, 0, reason: 'offered while nothing was left to check');
    }, skip: skip);

    test('closed on a lighter branch of 100 blocks, with the node on this machine alone, back on the heavier chain of 90: it is read from, to the tip', () async {
      const mine = QrNodeAddress('own', 30604, ownMachine: true);
      final shared = testChainWith(keys, [testShe], quiet: true);
      final light = copyOf(shared, 25)..empty(100);
      final heavy = copyOf(shared, 25);
      for (var i = 0; i < 65; i++) {
        heavy.add(stepMs: 1000);
      }
      expect(work(heavy), greaterThan(work(light)), reason: 'control');
      final first = on({mine: TestNode(heavy)}, null);
      await rounds(first);
      expect([first.controller.phase, first.controller.sync.ledger.height], [QrWalletPhase.atTip, 90], reason: 'control');
      await first.controller.saveState();
      final notes = first.controller.sync.ledger.notes.map(_note).toList(), sum = first.controller.spendable;
      expect(sum, testShe, reason: 'control');

      final w = on({mine: TestNode(light)}, {...file!}..remove('tried'));
      await rounds(w);
      expect(w.controller.sync.ledger.height, 100, reason: 'control');
      expect(w.controller.phase, isNot(QrWalletPhase.atTip), reason: 'control');
      await w.controller.saveState();

      final w2 = on({mine: TestNode(heavy)}, file);
      await rounds(w2);
      expect([w2.controller.phase, w2.controller.sync.ledger.height], [QrWalletPhase.atTip, 90], reason: '${w2.controller.lastFault}');
      expect(w2.controller.sync.ledger.notes.map(_note).toList(), notes);
      expect(w2.controller.spendable, sum);
      await w2.controller.saveState();
      expect(file!.containsKey('left'), isFalse);
    }, skip: skip);
  });
}
