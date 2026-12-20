// C-1275 hook test: add as wallet/test/qr_incoming_controller_test.dart once hooks.py (and main_insert.py) are applied.
// The controller's own round asks the node once, shows the payment, and the block takes its place.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart';
import 'package:shear_wallet/qr/qr_incoming_waiting.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_pending_change.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';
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

/// The stand-in node: the chain, the hand-ins it took, and what its open mempool holds, answered
/// to getWaiting in the node's wire form (pages, then the end), read by the real reader.
class _Node implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  _Node(this.chain);
  final _Chain chain;
  final List<Map<String, Object?>> handed = [];

  /// What the node's open mempool holds, best rate first.
  List<Map<String, Object?>> open = [];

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



// ---------------------------------------------------------------------------------------------
// With hooks.py applied (QrWalletController asks once a round; QrWalletSession answers
// getWaiting): the controller's own round shows the payment, and the block takes its place.
class _FailingNode extends _Node {
  _FailingNode(super.chain);
  bool fail = false;
  @override
  Future<QrWaitingAnswer> waiting() {
    if (!fail) return super.waiting();
    asked += 1;
    return Future.error(QrError('qr_wallet_answer'));
  }
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  test('hook: one ask a round after the follow; incomingWaiting shows the payment at once, then the block takes its place in the same notification', () async {
    final senderKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x41);
    final myKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x42);
    final chain = _chainWith(senderKeys, [BigInt.from(144000) * _she, BigInt.from(15) * _she, BigInt.from(10) * _she]);
    final node = _FailingNode(chain);
    final sender = _controller(_freshSync(senderKeys), node);
    final me = _controller(_freshSync(myKeys), node);
    await sender.round();
    await me.round();
    expect(node.asked, 2, reason: 'one ask a round, each wallet');
    final amount = BigInt.from(20) * _she;
    final made = await sender.send(to: qrMainPayCode(myKeys, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    node.open = [node.handed.single];
    final before = _figures(me);
    await me.round();
    expect(node.asked, 3);
    expect(qrIncomingWaitingLineOf(me.incomingWaiting), 'Incoming: ${sheText(amount)} SHE · waiting for block');
    expect(_figures(me), before);
    final bad = <String>[];
    void look() {
      final line = qrIncomingWaitingLineOf(me.incomingWaiting);
      final landed = _holds(me, made.cms[0]);
      if (landed == (line != null)) bad.add('landed $landed line $line pending ${me.pending}');
      if (landed && me.pending != amount) bad.add('pending ${me.pending}');
    }

    me.addListener(look);
    chain.add(items: [node.handed.single]);
    node.open = [];
    await me.round();
    me.removeListener(look);
    expect(bad, isEmpty);
    expect(me.incomingWaiting, isEmpty);
    expect(me.pending, amount);
    // A node whose answer fails: nothing shown, the link dialled again, and the next round reads.
    node.open = [node.handed.single];
    node.fail = true;
    await me.round();
    expect(me.incomingWaiting, isEmpty);
    expect(me.phase, QrWalletPhase.atTip, reason: 'the follow is not at fault');
    node.fail = false;
    await me.round();
    expect(me.lastFault, isNull, reason: 'nothing held against the node');
    sender.dispose();
    me.dispose();
  }, skip: skip);
}
