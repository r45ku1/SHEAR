// A payment in waiting for its block (Owner order C-1275). A sender's wallet sends to this wallet;
// the node's open mempool holds the transaction; this wallet asks the node once a tick what waits
// (getWaiting, sentinel/src/wallet_service.js) and finds the payment by trial decryption on its
// own side, off the UI isolate (lib/qr/qr_incoming_poll.dart). It shows at once as its own line
// under the Pending figure, "Incoming: <amount> SHE · waiting for block", and as a waiting
// "Received" row in Shearview History (lib/qr/qr_incoming_waiting.dart), while Spendable, Pending,
// Anchoring and every other figure stay the chain's (C-519). When the block that holds it is read
// the line goes and the note is in Pending in the same notification; when the node drops it the
// line goes at the next tick. A payment to someone else shows nothing, the wallet's own send
// shows nothing (its change is the pending-change line), and a wallet restored from its seed
// shows no line: the record is wallet memory, not the wallet file.
//
// Over the real QrWalletController and QrWalletSync of two wallets (the sender and this one) on
// one chain the test makes (as test/qr_pending_change_test.dart), and a stand-in node on the
// wallet's own machine that answers getWaiting in the node's wire form, read by the real
// QrWaitingReader. The sender's transactions are real: built, sealed to this wallet's pay code
// and handed in by the sender's controller.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_history.dart' show kQrHistoryReceived;
import 'package:shear_wallet/qr/qr_incoming_poll.dart';
import 'package:shear_wallet/qr/qr_incoming_waiting.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_pending_change.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
import 'package:shear_wallet/she_figure.dart';
import 'package:shear_wallet/shear_theme.dart';
import 'package:shear_wallet/shear_units.dart';

final BigInt _she = BigInt.from(100000000000);
final BigInt _levy = BigInt.from(1000);
final BigInt _start = BigInt.from(1797574232000);
final QrNetwork _regtest = QrNetwork.regtest(genesisTimeMs: _start);
final Uint8List _book = _regtest.book;
final BigInt _now = _start + BigInt.from(30 * 86400000);

/// The chain the stand-in node serves: blocks made on a ledger that reads every block.
class _Chain {
  _Chain(this.maker, this.genesis);

  final QrWalletLedger maker;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];

  int get height => blocks.length;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  void add({List<Map<String, Object>> credits = const [], List<Map<String, Object?>> items = const []}) {
    final height = blocks.length + 1;
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final body = <Object?>[for (final w in items) _waitingForm(w)];
    final roots = qrTierRoots(body, null, empty);
    final notes = [for (final t in qrPrunedTxNotes(body)) for (final n in t) n.cm];
    final leaves = <Uint8List>[for (final c in credits) qrClaimLeaf(c['commitment'] as Uint8List, c['amount'] as BigInt)];
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': maker.tree.rootWith(notes),
      'claimRoot': maker.claimTree.rootWith(leaves),
      'lockRoot': maker.locks.rootWith(maker.locks.plan(height, body, maker.keys)),
      'dagRoot': empty,
      'nextRoot': empty,
      'seatRoot': empty,
      'items': BigInt.from(body.length),
      'nullifiers': BigInt.zero,
      'claimNullifiers': BigInt.zero,
      'bytes': BigInt.zero,
    };
    final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
    final served = <String, Object>{
      'coinbase': coinbase,
      'template': template,
      'body': <String, Object>{'items': body, 'proofRoot': empty},
      'credits': credits,
    };
    final parent = _tip;
    final header = Uint8List(qrHeaderLen);
    final d = ByteData.sublistView(header);
    d.setUint32(0, qrHeaderVersion, Endian.little);
    header.setRange(4, 52, parent.id);
    header.setRange(52, 100, qrBodyRootFrom(template, qrCoinbaseDigest(coinbase)));
    d.setUint64(100, (parent.timeMs + BigInt.from(90000)).toInt(), Endian.little);
    d.setUint32(108, qrBitsAfter(genesis, parent), Endian.little);
    final got = maker.addBlock(height, header, served);
    expect(got.ok, isTrue, reason: 'block $height ${got.reason}');
    blocks.add((header: header, served: served));
  }

  void empty(int upTo) {
    while (height < upTo) {
      add();
    }
  }
}

/// A transaction as a block body carries it, and as the node lists it waiting: its proof dropped.
Map<String, Object?> _waitingForm(Map<String, Object?> item) => <String, Object?>{'kind': item['kind'], 'core': item['core'], 'cts': item['cts']};

/// What the network's open mempools hold, best rate first: one for every node of a test.
class _Pool {
  List<Map<String, Object?>> open = [];
}

/// The stand-in node one wallet follows: the chain, the hand-ins it took, and what the open
/// mempool holds, answered to getWaiting in the node's wire form (pages, then the end), read by
/// the real reader. Each wallet has its own, so each counts only its own wallet's asks.
class _Node implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  _Node(this.chain, this.pool);
  final _Chain chain;
  final _Pool pool;
  final List<Map<String, Object?>> handed = [];

  List<Map<String, Object?>> get open => pool.open;
  set open(List<Map<String, Object?>> items) => pool.open = items;

  /// How many items go in one page.
  int pageItems = 2;
  int asked = 0;

  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(item);
    return const QrSubmitAnswer(true, null);
  }

  /// The frames the node sends for one getWaiting.
  List<Uint8List> frames() => [
        for (var i = 0; i < open.length; i += pageItems)
          qrWireEncode({'t': QrWaitingMsg.waiting, 'tip': tip, 'items': [for (final it in open.skip(i).take(pageItems)) _waitingForm(it)]}),
        qrWireEncode({'t': QrWaitingMsg.waitingEnd, 'tip': tip, 'count': open.length}),
      ];

  @override
  Future<QrWaitingAnswer> waiting() async {
    asked += 1;
    final reader = QrWaitingReader();
    QrWaitingAnswer? got;
    for (final f in frames()) {
      got = reader.take(f);
    }
    return got!;
  }

  @override
  void close([String reason = 'done']) {}
}

/// A node reached some other way, as a source of what waits.
class _Asks implements QrWaitingSource {
  _Asks(this.ask);
  final Future<QrWaitingAnswer> Function() ask;
  @override
  Future<QrWaitingAnswer> waiting() => ask();
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

({String text, List<Uint8List> cms}) _shares(QrWalletKeys keys, int n, int tag) {
  final claimTag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  final cms = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = tag;
    cms.add(qrShareCommit(claimTag, secret));
    lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(cms.last)}));
  }
  return (text: lines.toString(), cms: cms);
}

/// A chain on which the sender of `keys` holds one note of each of `notes`, Spendable at block 25.
_Chain _chainWith(QrWalletKeys keys, List<BigInt> notes) {
  final file = _shares(keys, notes.length, 0x71);
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: _regtest.reserve, book: _book)..importMinedShares(file.text);
  final chain = _Chain(maker, _regtest.genesis);
  chain.empty(9);
  chain.add(credits: [
    for (var i = 0; i < notes.length; i++) {'amount': notes[i] + _levy, 'commitment': file.cms[i]},
  ]);
  chain.add(items: [
    for (var i = 0; i < notes.length; i++) qrBuildClaim(ledger: maker, fee: _levy, book: _book, positions: [i]).wireItem(Uint8List(0)),
  ]);
  chain.empty(25);
  return chain;
}

QrWalletSync _freshSync(QrWalletKeys keys) =>
    QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: _book), genesis: _regtest.genesis, hash: (_) => null, nowMs: () => _now);

QrWalletController _controller(QrWalletSync sync, _Node node, {Future<void> Function(Map<String, Object?> state)? save}) => QrWalletController(
      sync: sync,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: save ?? (_) async {},
    );

Future<Uint8List> _prove(Map<String, Object?> inputs) async => Uint8List(0);

/// Every figure the wallet shows or a send reads.
Map<String, Object?> _figures(QrWalletController c) {
  final l = c.sync.ledger;
  return {
    'phase': c.phase,
    'height': l.height,
    'spendable': c.spendable,
    'pending': c.pending,
    'anchoring': c.anchoring,
    'claimable': c.claimable,
    'locked': c.locked,
    'spendableFigure': qrSpendableFigure(c),
    'anchoringLine': qrAnchoringLine(c),
    'pendingLine': qrPendingLine(c),
    'pendingEntries': qrPendingEntries(c),
    'pendingChange': qrPendingChangeLineOf(c.handedTxs),
    'ledger.spendable': l.spendable,
    'ledger.pending': l.pending,
    'ledger.anchoring': l.anchoring,
    'ledger.pendingByBlock': l.pendingByBlock.toString(),
    'ledger.notes': l.notes.length,
  };
}

bool _holds(QrWalletController c, Uint8List cm) => c.sync.ledger.notes.any((n) => qrSameBytes(n.cm, cm));

Future<String> _refusal(Future<Object?> f) async {
  try {
    await f;
  } on QrError catch (e) {
    return e.reason;
  } catch (e) {
    return '$e';
  }
  return 'done';
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  // The sender (its coins: 144,000 SHE, 15 SHE, 10 SHE) and this wallet (no coin) on one chain at
  // block 25, each following a node of its own over one shared mempool, both at the tip. Each
  // controller asks its node what waits once a round (QrWalletController.incoming).
  Future<({_Chain chain, _Pool pool, _Node node, _Node myNode, QrWalletController sender, QrWalletController me, QrWalletKeys senderKeys, QrWalletKeys myKeys})> world(int seed) async {
    final senderKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final myKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed + 1);
    final chain = _chainWith(senderKeys, [BigInt.from(144000) * _she, BigInt.from(15) * _she, BigInt.from(10) * _she]);
    final pool = _Pool();
    final node = _Node(chain, pool);
    final myNode = _Node(chain, pool);
    final sender = _controller(_freshSync(senderKeys), node);
    final me = _controller(_freshSync(myKeys), myNode);
    for (final c in [sender, me]) {
      await c.round();
      expect(c.phase, QrWalletPhase.atTip);
    }
    expect([node.asked, myNode.asked], [1, 1], reason: 'one ask a round, each wallet');
    return (chain: chain, pool: pool, node: node, myNode: myNode, sender: sender, me: me, senderKeys: senderKeys, myKeys: myKeys);
  }

  String? lineOf(QrWalletController c) => qrIncomingWaitingLineOf(c.incomingWaiting);

  test('(a) the sender hands in a payment to this wallet: the next round shows it, at 0 confirmations, as its own line and a waiting Received row; Spendable, Pending, Anchoring and every figure unchanged', () async {
    final w = await world(0x31);
    final amount = BigInt.from(20) * _she;
    final made = await w.sender.send(to: qrMainPayCode(w.myKeys, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    final item = w.node.handed.single;
    final before = _figures(w.me);
    expect(w.me.incomingWaiting, isEmpty, reason: 'control: nothing before the node has it');
    // The node's open mempool holds it (it has left the stem).
    w.pool.open = [item];
    var told = 0;
    void count() => told += 1;
    w.me.addListener(count);
    await w.me.round();
    w.me.removeListener(count);
    expect(w.myNode.asked, 2, reason: 'one ask a round');
    expect(w.me.incoming.opened, 1, reason: 'one open for the one transaction');
    expect(told, greaterThan(0), reason: 'the screen is told');
    final v = w.me.incomingWaiting;
    expect(v.length, 1);
    final got = v.single;
    expect(got.amount, amount, reason: 'exact units');
    expect(got.isShe, isTrue);
    expect(qrHexOf(got.digest), qrHexOf(qrItemDigest(item, _book)), reason: 'the id its block\'s landing will carry');
    expect(qrHexOf(got.digest), qrHexOf(made.digest));
    expect(qrHexOf(got.cm), qrHexOf(made.cms[0]), reason: 'the payee\'s note, not the sender\'s change');
    expect(got.seenAt, 25);
    expect(lineOf(w.me), 'Incoming: ${sheText(amount)} SHE · waiting for block');
    expect(_figures(w.me), before, reason: 'no figure moves: the line is no figure (C-519)');
    expect(w.me.spendable, BigInt.zero);
    expect(w.me.pending, BigInt.zero);
    expect(_holds(w.me, made.cms[0]), isFalse, reason: 'no note of the ledger');
    // Never a send's input: this wallet still has nothing to send with.
    final other = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x7e), addressIndex: 0);
    expect(await _refusal(w.me.send(to: other, amount: _she, fee: _levy, book: _book, prove: _prove)), isNot('done'));
    expect(w.myNode.handed, isEmpty, reason: 'nothing was handed in');
    // Shearview History: one waiting Received row.
    final rows = incomingWaitingRows(v);
    expect(rows.length, 1);
    final r = rows.single;
    expect([r.kind, r.waiting, r.amount, r.seenAt, r.id], [kQrHistoryReceived, true, amount, 25, 'in.${qrHexOf(made.digest)}']);
    expect(qrIncomingTitle(r), 'waiting for block  Received  ${sheText(amount)} SHE');
    expect(qrIncomingSubtitle(r), 'seen after block 25');
    expect(qrIncomingMatches(r, 'waiting'), isTrue);
    expect(qrIncomingMatches(r, qrHexOf(made.digest).substring(0, 12)), isTrue);
    expect(qrIncomingMatches(r, 'Sent'), isFalse);
    expect(qrIncomingRawHeader(r), contains('cm ${qrHexOf(made.cms[0])}'));
    expect(qrIncomingRawHeader(r), contains('confs       0'));
    w.sender.dispose();
    w.me.dispose();
  }, skip: skip);

  test('(b) the block with it is read: the line goes and Pending rises by exactly the amount in the same notification, never both and never neither; then 1 confirmation, counted once', () async {
    final w = await world(0x33);
    final amount = BigInt.from(20) * _she;
    final made = await w.sender.send(to: qrMainPayCode(w.myKeys, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    w.pool.open = [w.node.handed.single];
    await w.me.round();
    final pending0 = w.me.pending!;
    expect(lineOf(w.me), isNotNull, reason: 'control');
    final bad = <String>[];
    var told = 0, landedSeen = 0;
    void look() {
      told += 1;
      final line = lineOf(w.me);
      final p = w.me.pending;
      if (_holds(w.me, made.cms[0])) {
        landedSeen += 1;
        if (line != null || p != pending0 + amount) bad.add('landed: line $line, pending $p');
      } else if (line == null || p != pending0) {
        bad.add('waiting: line $line, pending $p');
      }
    }

    w.me.addListener(look);
    // The block holds it, and the mempool no longer does.
    w.chain.add(items: [w.node.handed.single]);
    w.pool.open = [];
    await w.me.round();
    look();
    w.me.removeListener(look);
    expect(bad, isEmpty, reason: 'at every notification exactly one of the two shows it');
    expect(told, greaterThan(1));
    expect(landedSeen, told, reason: 'the first notification of the round already has it in Pending');
    expect(w.myNode.asked, 3, reason: 'one ask a round');
    expect(w.me.incoming.all, isEmpty, reason: 'the record goes at the round\'s tick too');
    expect(w.me.pending, pending0 + amount, reason: 'the chain\'s figure, once');
    expect(w.me.sync.ledger.pendingByBlock, [(height: 26, value: amount, confirmations: 1)]);
    expect(w.me.spendable, BigInt.zero, reason: 'not Spendable before nine confirmations and an anchor');
    expect(qrPendingLine(w.me), 'Pending  ${sheText(amount)} SHE');
    // A late node that still lists it after its block: shown nowhere twice.
    w.pool.open = [w.node.handed.single];
    await w.me.round();
    expect(w.me.incoming.all.length, 1, reason: 'control: the node said so');
    expect(w.me.incomingWaiting, isEmpty, reason: 'its note is the ledger\'s: no line');
    expect(incomingWaitingRows(w.me.incomingWaiting), isEmpty);
    expect(w.me.pending, pending0 + amount);
    w.sender.dispose();
    w.me.dispose();
  }, skip: skip);

  test('(c) the node drops it from its mempool: the line goes at the next round, and no figure moved at any point', () async {
    final w = await world(0x35);
    final amount = BigInt.from(7) * _she;
    await w.sender.send(to: qrMainPayCode(w.myKeys, addressIndex: 3), amount: amount, fee: _levy, book: _book, prove: _prove);
    final before = _figures(w.me);
    w.pool.open = [w.node.handed.single];
    await w.me.round();
    expect(lineOf(w.me), 'Incoming: ${sheText(amount)} SHE · waiting for block', reason: 'a pay code of another address index');
    // Evicted.
    w.pool.open = [];
    expect(w.me.incomingWaiting.length, 1, reason: 'until the next round asks');
    w.chain.add();
    await w.me.round();
    expect(w.me.incomingWaiting, isEmpty);
    expect(lineOf(w.me), isNull);
    expect(w.me.incoming.opened, 1);
    final after = _figures(w.me);
    for (final k in ['spendable', 'pending', 'anchoring', 'claimable', 'locked', 'ledger.spendable', 'ledger.pending', 'ledger.anchoring', 'ledger.notes']) {
      expect(after[k], before[k], reason: k);
    }
    w.sender.dispose();
    w.me.dispose();
  }, skip: skip);

  test('(d) a payment to someone else shows nothing; the sender\'s own send shows nothing to the sender, nor to another device of its seed (its change is the pending-change line)', () async {
    final w = await world(0x37);
    final third = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x7f);
    final made = await w.sender.send(to: qrMainPayCode(third, addressIndex: 0), amount: BigInt.from(5) * _she, fee: _levy, book: _book, prove: _prove);
    w.pool.open = [w.node.handed.single];
    await w.me.round();
    expect(w.myNode.asked, 2);
    expect(w.me.incoming.opened, 1, reason: 'asked and opened: nothing for it');
    expect(w.me.incoming.all, isEmpty);
    expect(lineOf(w.me), isNull);
    // The sender's own round: its change opens to it, and is still no incoming line.
    await w.sender.round();
    expect(w.sender.incoming.opened, 1);
    expect(w.sender.incoming.all, isEmpty);
    expect(w.sender.pendingChange, made.change, reason: 'control: the change is pending change');
    // Another device of the same seed, with no record of the hand-in: it spends a note of this
    // seed, so it is a send of its own.
    final twin = _controller(_freshSync(w.senderKeys), _Node(w.chain, w.pool));
    await twin.round();
    expect(twin.handedTxs, isEmpty, reason: 'control');
    expect(twin.incoming.opened, 1);
    expect(twin.incoming.all, isEmpty);
    for (final c in [w.sender, w.me, twin]) {
      c.dispose();
    }
  }, skip: skip);

  test('(e) two payments in: one line with their total and how many, paged; one ask a round and one open a transaction; the block takes one, the line keeps the other', () async {
    final w = await world(0x39);
    final one = BigInt.from(1) * _she, two = BigInt.from(2) * _she;
    final a = await w.sender.send(to: qrMainPayCode(w.myKeys, addressIndex: 0), amount: one, fee: _levy, book: _book, prove: _prove);
    final b = await w.sender.send(to: qrMainPayCode(w.myKeys, addressIndex: 1), amount: two, fee: _levy, book: _book, prove: _prove);
    expect(qrHexOf(a.digest), isNot(qrHexOf(b.digest)));
    w.pool.open = [w.node.handed[1], w.node.handed[0]];
    w.myNode.pageItems = 1;
    await w.me.round();
    final v = w.me.incomingWaiting;
    expect(v.length, 2);
    expect(lineOf(w.me), 'Incoming: ${sheText(one + two)} SHE · 2 transactions waiting for block');
    expect([for (final r in incomingWaitingRows(v)) r.amount]..sort(), [one, two]);
    expect([w.myNode.asked, w.me.incoming.opened], [2, 2]);
    // Another round with nothing new: one more ask, nothing opened twice.
    await w.me.round();
    expect([w.myNode.asked, w.me.incoming.opened], [3, 2], reason: 'each transaction is trial-decrypted once while it waits');
    // The block takes the second only.
    final bad = <String>[];
    void look() {
      if (_holds(w.me, b.cms[0]) && (lineOf(w.me) != 'Incoming: ${sheText(one)} SHE · waiting for block' || w.me.pending != two)) bad.add('${lineOf(w.me)} ${w.me.pending}');
    }

    w.me.addListener(look);
    w.chain.add(items: [w.node.handed[1]]);
    w.pool.open = [w.node.handed[0]];
    await w.me.round();
    w.me.removeListener(look);
    expect(bad, isEmpty, reason: 'in the notification that reads the block');
    expect(lineOf(w.me), 'Incoming: ${sheText(one)} SHE · waiting for block');
    expect(w.me.pending, two);
    expect([w.myNode.asked, w.me.incoming.opened], [4, 2]);
    w.sender.dispose();
    w.me.dispose();
  }, skip: skip);

  test('(f) restored from its seed, or opened again from its file: the wallet file holds nothing of it and no line comes from it; what the node lists shows again, from the node; the block then shows it as Pending in each', () async {
    final w = await world(0x3b);
    final amount = BigInt.from(3) * _she;
    final made = await w.sender.send(to: qrMainPayCode(w.myKeys, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    w.pool.open = [w.node.handed.single];
    Map<String, dynamic>? saved;
    final me = _controller(_freshSync(w.myKeys), _Node(w.chain, w.pool), save: (s) async => saved = jsonDecode(jsonEncode(s)) as Map<String, dynamic>);
    await me.round();
    expect(me.incomingWaiting.length, 1, reason: 'control');
    await me.saveState();
    final file = jsonEncode(saved);
    expect(file.contains(qrHexOf(made.digest)), isFalse, reason: 'not in the wallet file');
    expect(file.contains(qrHexOf(made.cms[0])), isFalse);
    // Opened again, and restored, against a node whose mempool lists nothing: no line at all.
    final quiet = _Pool();
    final reopened = _controller(QrWalletSync.resume(saved!, keys: w.myKeys, genesis: _regtest.genesis, hash: (_) => null, nowMs: () => _now, book: _book), _Node(w.chain, quiet));
    final restored = _controller(_freshSync(w.myKeys), _Node(w.chain, quiet));
    for (final x in [reopened, restored]) {
      await x.round();
      expect(x.incomingWaiting, isEmpty, reason: 'nothing comes back from the file or the seed');
      expect(lineOf(x), isNull);
      expect(_figures(x), _figures(me));
    }
    // The node lists it: the line is the node's news, the same as the first wallet's.
    quiet.open = [w.node.handed.single];
    for (final x in [reopened, restored]) {
      await x.round();
      expect(lineOf(x), lineOf(me));
    }
    w.chain.add(items: [w.node.handed.single]);
    w.pool.open = [];
    quiet.open = [];
    for (final x in [me, reopened, restored]) {
      await x.round();
      expect(x.pending, amount, reason: 'the block shows it as Pending in every one of them');
      expect(lineOf(x), isNull);
    }
    for (final x in [w.sender, w.me, me, reopened, restored]) {
      x.dispose();
    }
  }, skip: skip);

  // Live: a real node's wallet port over the real link (sentinel/tests/wallet_waiting_node.mjs,
  // run with SHEAR_LINK_NODE): a note the chain's own builder sealed to this wallet's pay code is
  // found by this wallet's poll, the same bytes answer every wallet, and the block takes it away.
  final nodeBin = Platform.environment['SHEAR_LINK_NODE'];
  test('live: the node\'s getWaiting over the link; this wallet opens the note sealed to it, another wallet nothing; every wallet the same bytes; gone once mined', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5c);
    final memo = 'for the waiting test';
    final p = await Process.start(nodeBin!, ['../sentinel/tests/wallet_waiting_node.mjs', qrEncodePayCode(qrMainPayCode(keys, addressIndex: 0)), '4242', memo]);
    addTearDown(() async {
      await p.stdin.close();
      p.kill();
    });
    final lines = p.stdout.transform(utf8.decoder).transform(const LineSplitter()).map((l) => jsonDecode(l) as Map<String, dynamic>).asBroadcastStream();
    p.stderr.transform(utf8.decoder).listen((l) => stderr.write('[node] $l'));
    final ready = await lines.firstWhere((e) => e['ready'] == true).timeout(const Duration(seconds: 90));
    final port = ready['port'] as int;
    // One getWaiting on a link of its own: the answer, and the frames as they came.
    Future<({QrWaitingAnswer answer, List<Uint8List> raw})> ask() async {
      final t = await QrWalletLinkTransport.dial('127.0.0.1', port, book: _book);
      final raw = <Uint8List>[];
      final reader = QrWaitingReader();
      final done = Completer<QrWaitingAnswer>();
      final sub = t.frames.listen((f) {
        raw.add(f);
        try {
          final a = reader.take(f);
          if (a != null && !done.isCompleted) done.complete(a);
        } on QrError catch (e) {
          if (!done.isCompleted) done.completeError(e);
        }
      });
      t.send(qrWalletGetWaiting());
      final a = await done.future.timeout(const Duration(seconds: 30));
      t.close('done');
      await sub.cancel();
      return (answer: a, raw: raw);
    }

    final first = await ask();
    expect(first.answer.tip, ready['tip']);
    expect(first.answer.items.length, 1);
    final second = await ask();
    expect(second.raw, first.raw, reason: 'the same bytes to every wallet: nothing in it is the asker\'s');
    final mine = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: _book);
    final poll = QrIncomingPoll();
    final t = await poll.tick(mine, _Asks(() async => (await ask()).answer));
    expect([t.asked, t.failed, t.changed], [true, false, true]);
    final got = poll.visible(mine).single;
    expect(got.amount, BigInt.from(4242));
    expect(qrHexOf(got.digest), ready['digest'], reason: 'the digest the node names it by');
    expect(qrHexOf(got.cm), ready['cm']);
    expect(got.memoText, memo);
    expect(qrIncomingWaitingLineOf(poll.visible(mine)), 'Incoming: ${sheText(BigInt.from(4242))} SHE · waiting for block');
    // Another wallet asks the same node: nothing for it.
    final other = QrWalletLedger(keys: QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x5d), codes: QrPrivateCodes.fresh(birth: 0), book: _book);
    final otherPoll = QrIncomingPoll();
    await otherPoll.tick(other, _Asks(() async => (await ask()).answer));
    expect(otherPoll.all, isEmpty);
    // A block holds it: the node lists nothing, and the next tick clears the line.
    p.stdin.writeln('mine');
    final mined = await lines.firstWhere((e) => e.containsKey('mined')).timeout(const Duration(seconds: 60));
    expect(mined['mined'], 1);
    final after = await ask();
    expect([after.answer.tip, after.answer.items.length], [mined['tip'], 0]);
    final t2 = await poll.tick(mine, _Asks(() async => (await ask()).answer));
    expect(t2.changed, isTrue);
    expect(poll.visible(mine), isEmpty);
  }, skip: skip ?? (nodeBin == null || nodeBin.isEmpty ? 'SHEAR_LINK_NODE (the Node.js binary that runs the node end) is not set' : null), timeout: const Timeout(Duration(minutes: 4)));

  group('the node\'s answer, read strictly (QrWaitingReader)', () {
    final ct = Uint8List(qrDeliveryCtBytes);
    final item = <String, Object?>{'kind': 0, 'core': Uint8List(8), 'cts': [ct, ct]};
    Uint8List page(Object? items, {int tip = 5, Map<String, Object?> more = const {}}) => qrWireEncode({'t': QrWaitingMsg.waiting, 'tip': tip, 'items': items, ...more});
    Uint8List end(int count, {int tip = 5}) => qrWireEncode({'t': QrWaitingMsg.waitingEnd, 'tip': tip, 'count': count});
    String read(List<Uint8List> frames) {
      final r = QrWaitingReader();
      try {
        QrWaitingAnswer? got;
        for (final f in frames) {
          got = r.take(f);
        }
        return got == null ? 'open' : 'ok ${got.tip} ${got.items.length}';
      } on QrError catch (e) {
        return e.reason;
      }
    }

    test('pages of one tip, then the end with the count; nothing waiting is the end alone', () {
      expect(read([page([item]), page([item, item]), end(3)]), 'ok 5 3');
      expect(read([end(0, tip: 9)]), 'ok 9 0');
      expect(read([page([item])]), 'open');
    });

    test('anything else is the node lying: a proof, another key, another tip, an empty page, a count that is not what came, a ciphertext cut short, a frame past the end', () {
      for (final bad in <List<Uint8List>>[
        [page([{...item, 'proof': Uint8List(4)}]), end(1)],
        [page([{...item, 'more': 1}]), end(1)],
        [page([item], more: {'key': Uint8List(48)}), end(1)],
        [page([item]), page([item], tip: 6), end(2)],
        [page([item]), end(1, tip: 6)],
        [page(const <Object?>[]), end(0)],
        [page([item]), end(2)],
        [page([{...item, 'cts': [Uint8List(10), ct]}]), end(1)],
        [page([{...item, 'kind': Uint8List(1)}]), end(1)],
        [page([{...item, 'kind': 256}]), end(1)],
        [end(0), end(0)],
        [qrWireEncode({'t': QrWalletMsg.scanEnd, 'from': 1, 'count': 0})],
        [Uint8List.fromList([0xff, 0, 1])],
      ]) {
        expect(read(bad), 'qr_wallet_answer');
      }
    });

    test('the request names nothing; the kinds and bounds are the node\'s (sentinel/src/wallet_service.js)', () {
      expect(qrWireDecode(qrWalletGetWaiting()), {'t': 10});
      final src = File('../sentinel/src/wallet_service.js').readAsStringSync();
      expect(src.contains('getWaiting: 10, waiting: 11, waitingEnd: 12'), isTrue);
      expect(src.contains('WALLET_WAITING = Object.freeze({ items: MAX_NEXT_ITEMS, bytes: MAX_FRESH_BLOCK_BYTES'), isTrue);
      expect(qrWaitingMaxItems, 10328, reason: 'block.js MAX_NEXT_ITEMS');
      for (final f in ['lib/qr/qr_incoming_poll.dart', 'lib/qr/qr_incoming_waiting.dart']) {
        final text = File(f).readAsStringSync();
        // Spelled in parts, so that this file does not hold the words either.
        for (final word in ['QU' 'ILL', 'D' 'EX', 'test' 'net', 'Test' 'net', 'inter' 'est', 'yie' 'ld']) {
          expect(text.contains(word), isFalse, reason: '$f: $word');
        }
      }
    });
  });

  group('the line alone (lib/qr/qr_incoming_waiting.dart)', () {
    QrIncomingWaiting rec(BigInt amount, int tx, {Uint8List? asset, int note = 0}) => QrIncomingWaiting(
          amount: amount,
          asset: asset ?? qrSheAsset,
          digest: Uint8List(48)..[0] = tx,
          cm: Uint8List(48)
            ..[0] = tx
            ..[1] = note + 1,
          memo: Uint8List(0),
          seenAt: 30 + tx,
        );

    test('the text: exact units, one or several transactions; nothing when none, zero or not known', () {
      expect(qrIncomingWaitingText(BigInt.parse('14397415000000000'), 1), 'Incoming: 143974.15000000000 SHE · waiting for block');
      expect(qrIncomingWaitingText(BigInt.from(5) * _she, 2), 'Incoming: 5 SHE · 2 transactions waiting for block');
      expect(qrIncomingWaitingText(BigInt.zero, 1), isNull);
      expect(qrIncomingWaitingText(null, 1), isNull, reason: 'an amount not known is no line, never 0');
      expect(qrIncomingWaitingText(BigInt.one, 0), isNull);
      expect(qrIncomingWaitingLineOf(const []), isNull);
      // Two notes of one transaction are one transaction.
      expect(qrIncomingWaitingLineOf([rec(BigInt.from(3) * _she, 1), rec(BigInt.from(4) * _she, 1, note: 1)]), 'Incoming: 7 SHE · waiting for block');
      expect(qrIncomingWaitingLineOf([rec(BigInt.from(3) * _she, 1), rec(BigInt.from(4) * _she, 2)]), 'Incoming: 7 SHE · 2 transactions waiting for block');
      // A note of another asset is no SHE.
      expect(qrIncomingWaitingLineOf([rec(BigInt.from(9), 3, asset: Uint8List(48)..[0] = 9)]), isNull);
      final rows = incomingWaitingRows([rec(BigInt.from(3) * _she, 1), rec(BigInt.from(4) * _she, 1, note: 1), rec(BigInt.from(2) * _she, 2)]);
      expect([for (final r in rows) r.amount], [BigInt.from(2) * _she, BigInt.from(7) * _she], reason: 'newest first, one row a transaction');
    });

    testWidgets('the widget: its key, the exact figure with the small last digits, the muted secondary style; nothing at all when there is none', (tester) async {
      Future<void> pump(List<QrIncomingWaiting> list) => tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => QrIncomingWaitingLine(incoming: list)))));
      await pump([rec(BigInt.parse('14397415000000000'), 1)]);
      final f = find.byKey(kQrIncomingWaitingKey);
      expect(f, findsOneWidget);
      expect(kQrIncomingWaitingKey, const Key('continuum-incoming-waiting'));
      final t = tester.widget<SheText>(f);
      expect(t.data, 'Incoming: 143974.15000000000 SHE · waiting for block');
      final context = tester.element(f);
      expect(t.style?.color, shearMutedOf(context));
      expect(t.style?.color, isNot(shearAccentOf(context)), reason: 'no colour that reads as Spendable');
      expect(t.style?.fontSize, 13);
      final rich = tester.widget<RichText>(find.descendant(of: f, matching: find.byType(RichText)));
      final spans = <TextSpan>[];
      rich.text.visitChildren((s) {
        if (s is TextSpan && s.text != null) spans.add(s);
        return true;
      });
      expect(spans.map((s) => s.text).join(), t.data);
      expect(spans.firstWhere((s) => s.text == '00').style?.fontSize, closeTo(13 * kSmallDigitsFontScale, 1e-9), reason: 'the last two decimals in the small font');
      await pump([rec(BigInt.from(3) * _she, 1), rec(BigInt.from(4) * _she, 2)]);
      expect(tester.widget<SheText>(find.byKey(kQrIncomingWaitingKey)).data, 'Incoming: 7 SHE · 2 transactions waiting for block');
      await pump(const []);
      expect(find.byKey(kQrIncomingWaitingKey), findsNothing);
      expect(find.byType(Text), findsNothing, reason: 'nothing at all');
    });
  });
}
