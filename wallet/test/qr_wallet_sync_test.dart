// The wallet follows a node (PL-7 B): headers checked onto the chain it holds, then blocks read
// into its ledger, range by range, to the node's tip; over to a heavier branch when the node has
// one, never to a lighter one, never deeper than a node goes; and a node that lies or fails leaves
// it as it was. The node it reads from is the best placed: one on its own machine first, else the
// one that answers soonest. Against crypto/vectors/qr_wallet_notes.json (its main chain, and the
// heavier branch from block fork).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) {
  final s = h as String;
  return Uint8List.fromList(List<int>.generate(s.length ~/ 2, (i) => int.parse(s.substring(2 * i, 2 * i + 2), radix: 16)));
}

String _h(Uint8List b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

// The dev chain's share hash (dev_kit.js devShareHash).
Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

/// A node that serves `blocks` (1 to tip) as the wallet service does: ranges of 16 from 1 + 16k.
class _Node implements QrWalletSource {
  /// The chain's start the node says (PL-11 B); the vector's unless a test gives another.
  BigInt? start;
  _Node(this.blocks, {int? tip, this.unservable = const {}, this.swapped = const {}, this.dropAt, this.delay = Duration.zero}) : tip = tip ?? blocks.length;
  final List<Map<String, dynamic>> blocks;
  int tip;
  final Map<int, String> unservable;
  final Set<int> swapped;

  /// The node goes away when asked for the blocks of the range that holds this height.
  final int? dropAt;
  final Duration delay;
  bool closed = false;
  int asked = 0;

  int _end(int from) {
    if (from < 1 || (from - 1) % qrWalletRange != 0) throw QrError('qr_wallet_range');
    final end = from + qrWalletRange - 1;
    return end < tip ? end : tip;
  }

  @override
  Future<QrWalletStatus> hello() async {
    await Future<void>.delayed(delay);
    return QrWalletStatus(tip, qrWalletRange, start ?? _start);
  }

  @override
  Future<List<Uint8List>> headers(int from) async {
    asked++;
    return [for (var h = from; h <= _end(from); h++) _b(blocks[h - 1]['header'])];
  }

  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    asked++;
    final drop = dropAt;
    if (drop != null && drop >= from && drop < from + qrWalletRange) throw const SocketException('gone');
    return [
      for (var h = from; h <= _end(from); h++)
        if (unservable.containsKey(h))
          QrWalletBlock(h, null, unservable[h])
        else
          QrWalletBlock(h, qrWireDecode(_b(blocks[(swapped.contains(h) ? h : h - 1)]['served'])), null),
    ];
  }

  @override
  void close([String reason = 'done']) => closed = true;
}

late BigInt _start;

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_notes.json').readAsStringSync()) as Map<String, dynamic>;
  final main = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final fork = v['fork'] as int;
  final branch = [...main.take(fork), ...(v['branch'] as List).cast<Map<String, dynamic>>()];
  final wallets = (v['wallets'] as Map).cast<String, Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  _start = BigInt.parse(g['timeMs'] as String);
  final genesis = QrChainPoint(id: _b(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  // Later than every block: no header is from the future.
  final now = BigInt.parse('9000000000000');

  QrWalletLedger ledgerOf(String name) {
    final keys = QrWalletKeys.fromSeed(_b(wallets[name]!['seed']));
    final codes = name == 'aliceNeverMade' ? (QrPrivateCodes.restored(birth: 0)..neverMade = true) : QrPrivateCodes.restored(birth: 0);
    return QrWalletLedger(keys: keys, codes: codes);
  }

  QrWalletSync syncOf(QrWalletLedger ledger, {Uint8List? Function(Uint8List)? hash, int reorgMaxDepth = qrReorgMaxDepth, QrCheckpoint? checkpoint}) =>
      QrWalletSync(ledger: ledger, genesis: genesis, hash: hash ?? _sha, nowMs: () => now, reorgMaxDepth: reorgMaxDepth, checkpoint: checkpoint);

  List<Map<String, Object?>> notesOf(QrWalletLedger l) => [
        for (final n in l.notes) {'height': n.height, 'position': n.position, 'nf': _h(n.nf), 'value': n.value.toString(), 'slot': n.slot, 'spentAt': n.spentAt},
      ];
  List<Map<String, Object?>> want(Map<String, dynamic> view) => [
        for (final n in (view['notes'] as List).cast<Map<String, dynamic>>())
          {'height': n['height'], 'position': n['position'], 'nf': n['nf'], 'value': n['value'], 'slot': n['slot'], 'spentAt': n['spentAt']},
      ];
  void holdsPaths(QrWalletLedger l) {
    for (final n in l.notes.where((n) => n.spentAt == null)) {
      expect(_h(qrPathRoot(n.cm, n.position, l.tree.path(n.position))), _h(l.tree.root()));
    }
  }

  test('a new wallet follows a node from block 1 to its tip', () async {
    for (final name in ['aliceRestored', 'aliceNeverMade', 'bob', 'carol']) {
      final ledger = ledgerOf(name);
      final r = await syncOf(ledger).follow(_Node(main), work: QrWorkPolicy.every());
      expect(r.ok, isTrue, reason: '$name ${r.reason}');
      expect(r.height, main.length);
      expect(ledger.height, main.length);
      expect(notesOf(ledger), want(wallets[name]!['view'] as Map<String, dynamic>), reason: name);
      expect(ledger.spendable.toString(), ((wallets[name]!['view'] as Map)['spendable'] as List).last, reason: name);
      holdsPaths(ledger);
    }
  }, skip: skip);

  test('it follows in steps as the chain grows, and a node behind it changes nothing', () async {
    final ledger = ledgerOf('aliceRestored');
    final sync = syncOf(ledger);
    final node = _Node(main);
    final spendable = ((wallets['aliceRestored']!['view'] as Map)['spendable'] as List).cast<String>();
    for (final tip in [1, 17, 40, 41, 100, main.length]) {
      node.tip = tip;
      final r = await sync.follow(node, work: QrWorkPolicy.every());
      expect(r.ok, isTrue, reason: '$tip ${r.reason}');
      expect(ledger.height, tip);
      expect(ledger.spendable.toString(), spendable[tip - 1], reason: '$tip');
    }
    final r = await sync.follow(_Node(main, tip: 60), work: QrWorkPolicy.every());
    expect(r.ok, isTrue);
    expect(ledger.height, main.length);
    expect(notesOf(ledger), want(wallets['aliceRestored']!['view'] as Map<String, dynamic>));
  }, skip: skip);

  test('it goes over to a heavier branch: notes above the fork go, what they spent is back', () async {
    for (final name in ['aliceRestored', 'bob']) {
      final ledger = ledgerOf(name);
      final sync = syncOf(ledger);
      expect((await sync.follow(_Node(main), work: QrWorkPolicy.every())).ok, isTrue);
      final r = await sync.follow(_Node(branch), work: QrWorkPolicy.every());
      expect(r.ok, isTrue, reason: '$name ${r.reason}');
      expect(r.fork, fork);
      expect(ledger.height, branch.length);
      expect(notesOf(ledger), want(wallets[name]!['branchView'] as Map<String, dynamic>), reason: name);
      expect(ledger.spendable.toString(), ((wallets[name]!['branchView'] as Map)['spendable'] as List).last, reason: name);
      holdsPaths(ledger);
    }
    // Its tip the last block of a range (112 = 7 x 16): the node's chain still leaves it at 96.
    final ledger = ledgerOf('aliceRestored');
    final sync = syncOf(ledger);
    expect((await sync.follow(_Node(main, tip: 112), work: QrWorkPolicy.every())).ok, isTrue);
    final r = await sync.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    expect(r.fork, fork);
    expect(notesOf(ledger), want(wallets['aliceRestored']!['branchView'] as Map<String, dynamic>));
  }, skip: skip);

  test('it stays on its chain when a node offers one that is not heavier, or too deep', () async {
    final ledger = ledgerOf('aliceRestored');
    final sync = syncOf(ledger);
    expect((await sync.follow(_Node(branch), work: QrWorkPolicy.every())).ok, isTrue);
    final before = notesOf(ledger);
    final lighter = await sync.follow(_Node(main), work: QrWorkPolicy.every());
    expect(lighter.ok, isFalse);
    expect(lighter.reason, 'sync_not_heavier');
    expect(ledger.height, branch.length);
    expect(notesOf(ledger), before);

    final shallow = ledgerOf('aliceRestored');
    final near = syncOf(shallow, reorgMaxDepth: 10);
    expect((await near.follow(_Node(main), work: QrWorkPolicy.every())).ok, isTrue);
    final deep = await near.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(deep.reason, 'reorg_too_deep');
    expect(shallow.height, main.length);
    expect(notesOf(shallow), want(wallets['aliceRestored']!['view'] as Map<String, dynamic>));
  }, skip: skip);

  test('a node that lies or fails leaves the wallet as it was', () async {
    final view = wallets['aliceRestored']!['view'] as Map<String, dynamic>;
    List<Map<String, Object?>> upTo(int h) => [
          for (final n in want(view))
            if ((n['height'] as int) <= h) {...n, 'spentAt': (n['spentAt'] as int?) != null && (n['spentAt'] as int) > h ? null : n['spentAt']},
        ];

    // A body that is not its header's.
    var ledger = ledgerOf('aliceRestored');
    var r = await syncOf(ledger).follow(_Node(main, swapped: {70}), work: QrWorkPolicy.every());
    expect(r.ok, isFalse);
    expect(r.reason, startsWith('scan_'));
    expect(ledger.height, 69);
    expect(notesOf(ledger), upTo(69));

    // A block it cannot serve.
    ledger = ledgerOf('aliceRestored');
    r = await syncOf(ledger).follow(_Node(main, unservable: {30: 'body_pruned'}), work: QrWorkPolicy.every());
    expect(r.reason, 'scan_unserved:body_pruned');
    expect(ledger.height, 29);

    // A header without its work: nothing of its range is read.
    final bad = _b(main[49]['header']);
    Uint8List? lying(Uint8List h) => _h(h) == _h(bad) ? Uint8List.fromList(List.filled(32, 0xff)) : _sha(h);
    ledger = ledgerOf('aliceRestored');
    r = await syncOf(ledger, hash: lying).follow(_Node(main), work: QrWorkPolicy.every());
    expect(r.reason, 'block_work');
    expect(ledger.height, 48);
    expect(notesOf(ledger), upTo(48));

    // A heavier branch whose headers fail: the wallet does not go back at all.
    ledger = ledgerOf('aliceRestored');
    final sync = syncOf(ledger, hash: (h) => _h(h) == _h(_b(branch[fork + 3]['header'])) ? null : _sha(h));
    expect((await sync.follow(_Node(main), work: QrWorkPolicy.every())).ok, isTrue);
    r = await sync.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.reason, 'pow_error');
    expect(ledger.height, main.length);
    expect(notesOf(ledger), want(view));
    holdsPaths(ledger);

    // A heavier branch whose block fails, or whose node goes away, once the wallet has gone back
    // for it: back exactly as it was, and it can still go over from a node that serves it.
    final branchView = wallets['aliceRestored']!['branchView'] as Map<String, dynamic>;
    for (final node in [_Node(branch, swapped: {fork + 4}), _Node(branch, dropAt: fork + 4)]) {
      ledger = ledgerOf('aliceRestored');
      final s = syncOf(ledger);
      expect((await s.follow(_Node(main), work: QrWorkPolicy.every())).ok, isTrue);
      r = await s.follow(node, work: QrWorkPolicy.every());
      expect(r.ok, isFalse);
      expect(r.reason, node.dropAt == null ? startsWith('scan_') : 'sync_node');
      expect(r.fork, isNull);
      expect(ledger.height, main.length);
      expect(notesOf(ledger), want(view));
      expect(ledger.spendable.toString(), (view['spendable'] as List).last);
      holdsPaths(ledger);
      r = await s.follow(_Node(main), work: QrWorkPolicy.every());
      expect(r.ok, isTrue);
      expect(ledger.height, main.length);
      r = await s.follow(_Node(branch), work: QrWorkPolicy.every());
      expect(r.ok, isTrue);
      expect(notesOf(ledger), want(branchView));
      expect(ledger.spendable.toString(), (branchView['spendable'] as List).last);
      holdsPaths(ledger);
    }
  }, skip: skip);

  test('the best placed node: one on the wallet\'s own machine, else the one that answers soonest', () async {
    final far = _Node(main, delay: const Duration(milliseconds: 300));
    final near = _Node(main, delay: const Duration(milliseconds: 5));
    final own = _Node(main, delay: const Duration(milliseconds: 150));
    final down = QrNodeAddress('seed-c', 30404);
    final nodes = {
      QrNodeAddress('seed-a', 30404): far,
      QrNodeAddress('seed-b', 30404): near,
      QrNodeAddress('127.0.0.1', 30404, ownMachine: true): own,
    };
    Future<QrWalletSource> connect(QrNodeAddress a) async {
      if (a == down) throw const SocketException('refused');
      return nodes[a]!;
    }

    var picked = await qrPickWalletNode([down, ...nodes.keys], connect);
    expect(picked!.address.host, '127.0.0.1');
    expect(picked.trusted, isTrue);
    expect(picked.status.height, main.length);

    picked = await qrPickWalletNode([down, ...nodes.keys.where((a) => !a.ownMachine)], connect);
    expect(picked!.address.host, 'seed-b');
    expect(picked.trusted, isFalse);
    expect(far.closed, isTrue);
    expect(near.closed, isFalse);

    // A node on its own machine that does not answer: the others.
    picked = await qrPickWalletNode([QrNodeAddress('127.0.0.1', 30404, ownMachine: true), down, QrNodeAddress('seed-a', 30404)],
        (a) async => a.ownMachine ? throw const SocketException('refused') : await connect(a));
    expect(picked!.address.host, 'seed-a');
    expect(await qrPickWalletNode([down], connect), isNull);

    // A node on another chain of the same genesis id (another start time, PL-11 B) is passed
    // over, even on the wallet's own machine, and closed.
    final other = _Node(main, delay: const Duration(milliseconds: 5))..start = genesis.timeMs + BigInt.one;
    final mine = _Node(main, delay: const Duration(milliseconds: 50));
    final at = {QrNodeAddress('127.0.0.1', 30404, ownMachine: true): other, QrNodeAddress('seed-a', 30404): mine};
    picked = await qrPickWalletNode(at.keys.toList(), (a) async => at[a]!, start: genesis.timeMs);
    expect(picked!.address.host, 'seed-a');
    expect(other.closed, isTrue);
    final both = {QrNodeAddress('seed-b', 30404): other, QrNodeAddress('seed-a', 30404): mine};
    picked = await qrPickWalletNode(both.keys.toList(), (a) async => both[a]!, start: genesis.timeMs);
    expect(picked!.address.host, 'seed-a');
  }, skip: skip);

  test('a node of another chain of the same genesis id is not followed', () async {
    final sync = syncOf(ledgerOf('alice'));
    final r = await sync.follow(_Node(main)..start = genesis.timeMs + BigInt.one, work: QrWorkPolicy.every());
    expect(r.ok, isFalse);
    expect(r.reason, 'qr_wallet_chain');
    expect(sync.ledger.height, 0);
  }, skip: skip);

  // The release checkpoint (C-1225 V2): block 11 of the chain a wallet follows is the pinned one.
  Uint8List idAt(List<Map<String, dynamic>> chain, int h) => qrHeaderId(_b(chain[h - 1]['header']));

  test('a wallet with a checkpoint follows the chain whose block 11 is the pinned one', () async {
    final ledger = ledgerOf('aliceRestored');
    final sync = syncOf(ledger, checkpoint: (height: 11, id: idAt(main, 11)));
    final r = await sync.follow(_Node(main), work: QrWorkPolicy.every());
    expect(r.ok, isTrue, reason: r.reason);
    expect(ledger.height, main.length);
    expect(notesOf(ledger), want(wallets['aliceRestored']!['view'] as Map<String, dynamic>));
  }, skip: skip);

  test('it refuses a chain whose block 11 is not the pinned id, and reads no block of it', () async {
    final ledger = ledgerOf('aliceRestored');
    final wrong = Uint8List.fromList(idAt(main, 11))..[0] ^= 1;
    final sync = syncOf(ledger, checkpoint: (height: 11, id: wrong));
    final node = _Node(main);
    final r = await sync.follow(node, work: QrWorkPolicy.every());
    expect(r.ok, isFalse);
    expect(r.reason, 'qr_wallet_checkpoint');
    expect(ledger.height, 0);
    expect(ledger.notes, isEmpty);
    // The same node, tip below the checkpoint: nothing to refuse yet, and it reads on.
    final low = syncOf(ledgerOf('aliceRestored'), checkpoint: (height: 11, id: wrong));
    final short = await low.follow(_Node(main, tip: 10), work: QrWorkPolicy.every());
    expect(short.ok, isTrue, reason: short.reason);
    expect(short.height, 10);
    // And the moment the node shows block 11, the follow ends there: the wallet stays at 10.
    final then = await low.follow(_Node(main, tip: 12), work: QrWorkPolicy.every());
    expect(then.ok, isFalse);
    expect(then.reason, 'qr_wallet_checkpoint');
    expect(low.ledger.height, 10);
  }, skip: skip);

  test('a heavier branch that replaces the checkpoint block is refused; the wallet stays as it was', () async {
    // The vector's branch leaves the main chain at `fork`; a checkpoint above the fork is main's.
    final at = fork + 1;
    expect(_h(idAt(main, at)), isNot(_h(idAt(branch, at))));
    final ledger = ledgerOf('aliceRestored');
    final sync = syncOf(ledger, checkpoint: (height: at, id: idAt(main, at)));
    expect((await sync.follow(_Node(main), work: QrWorkPolicy.every())).ok, isTrue);
    final before = notesOf(ledger);
    final r = await sync.follow(_Node(branch), work: QrWorkPolicy.every());
    expect(r.ok, isFalse);
    expect(r.reason, 'qr_wallet_checkpoint');
    expect(ledger.height, main.length);
    expect(notesOf(ledger), before);
  }, skip: skip);

  test('a saved wallet that holds another block at the checkpoint height is not resumed', () async {
    final keys = QrWalletKeys.fromSeed(_b(wallets['aliceRestored']!['seed']));
    final sync = syncOf(ledgerOf('aliceRestored'));
    expect((await sync.follow(_Node(main, tip: 40), work: QrWorkPolicy.every())).ok, isTrue);
    final saved = jsonDecode(jsonEncode(sync.toJson())) as Map<String, dynamic>;
    final right = (height: 11, id: idAt(main, 11));
    final back = QrWalletSync.resume(saved, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now, checkpoint: right);
    expect(back.ledger.height, 40);
    final wrong = (height: 11, id: Uint8List.fromList(idAt(main, 11))..[47] ^= 0x80);
    expect(
      () => QrWalletSync.resume(saved, keys: keys, genesis: genesis, hash: _sha, nowMs: () => now, checkpoint: wrong),
      throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_state_chain')),
    );
  }, skip: skip);
}
