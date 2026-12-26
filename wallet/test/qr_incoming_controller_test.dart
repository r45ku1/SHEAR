// C-1275 hook test: add as wallet/test/qr_incoming_controller_test.dart once hooks.py (and main_insert.py) are applied.
// The controller's own round asks the node once, shows the payment, and the block takes its place.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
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

/// The frames a node sends for one getWaiting on a link that was sent `sent` (the digests, in the
/// order sent), as sentinel/src/wallet_service.js waitingFrames makes them: pages of what that
/// link was not sent yet, then the end with their count and the digests of what it was sent that
/// is listed no more. `sent` is brought up to date.
List<Uint8List> _framesFor(List<Map<String, Object?>> open, int tip, Set<String> sent, Uint8List book, {int pageItems = 2}) {
  final listed = [for (final it in open) (id: qrHexOf(qrItemDigest(it, book)), item: it)];
  final now = {for (final e in listed) e.id};
  final gone = [for (final id in sent) if (!now.contains(id)) id];
  sent.removeAll(gone);
  final fresh = [for (final e in listed) if (!sent.contains(e.id)) e];
  sent.addAll([for (final e in fresh) e.id]);
  return [
    for (var i = 0; i < fresh.length; i += pageItems)
      qrWireEncode({'t': QrWaitingMsg.waiting, 'tip': tip, 'items': [for (final e in fresh.skip(i).take(pageItems)) _waitingForm(e.item)]}),
    qrWireEncode({'t': QrWaitingMsg.waitingEnd, 'tip': tip, 'count': fresh.length, 'gone': [for (final id in gone) qrHexBytes(id, 48)]}),
  ];
}

QrWaitingAnswer _read(List<Uint8List> frames) {
  final reader = QrWaitingReader();
  QrWaitingAnswer? got;
  for (final f in frames) {
    got = reader.take(f);
  }
  return got!;
}

/// The stand-in node: the chain, the hand-ins it took, and what its open mempool holds. The
/// wallet dials it ([dial]) for each link it opens.
class _Node {
  _Node(this.chain);
  final _Chain chain;
  final List<Map<String, Object?>> handed = [];

  /// What the node's open mempool holds, best rate first.
  List<Map<String, Object?>> open = [];

  /// How many items go in one page.
  int pageItems = 2;
  int asked = 0;

  /// getWaiting fails (`fail`), or never ends (`stall`).
  bool fail = false;
  bool stall = false;

  /// How each link the wallet closed was closed, in order.
  final List<String> closed = [];

  int get tip => chain.height;

  _Link dial() => _Link(this);
}

/// One link to a [_Node].
class _Link implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  _Link(this.node);
  final _Node node;
  final Set<String> sent = <String>{};
  bool _closed = false;

  int get tip => node.tip;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, node.chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) node.chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async => [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, node.chain.blocks[h - 1].served, null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    node.handed.add(item);
    return const QrSubmitAnswer(true, null);
  }

  @override
  Future<QrWaitingAnswer> waiting() async {
    if (_closed) throw QrError('qr_wallet_closed');
    node.asked += 1;
    if (node.stall) return Completer<QrWaitingAnswer>().future;
    if (node.fail) throw QrError('qr_wallet_answer');
    return _read(_framesFor(node.open, tip, sent, _book, pageItems: node.pageItems));
  }

  @override
  void close([String reason = 'done']) {
    if (_closed) return;
    _closed = true;
    node.closed.add(reason);
  }
}

/// A wire a real QrWalletSession reads: each getWaiting is answered with what the node's open
/// mempool holds that this link was not sent (as [_framesFor]), at once, or held back for the
/// test to send when `hold` is set.
class _Wire implements QrWalletTransport {
  _Wire(this.node);
  final _Node node;
  final StreamController<Uint8List> _in = StreamController<Uint8List>();
  final Set<String> sent = <String>{};
  final List<Uint8List> held = [];
  bool hold = false;
  int asks = 0;
  String? closedWith;

  void push(Uint8List frame) => _in.add(frame);

  @override
  Stream<Uint8List> get frames => _in.stream;
  @override
  void send(Uint8List frame) {
    asks += 1;
    final answer = _framesFor(node.open, node.tip, sent, _book, pageItems: node.pageItems);
    if (hold) {
      held.addAll(answer);
    } else {
      answer.forEach(push);
    }
  }

  @override
  void close(String reason) => closedWith ??= reason;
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
      connect: (_) async => node.dial(),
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

/// A node reached some other way, as a source of what waits.
class _Asks implements QrWaitingSource {
  _Asks(this.ask);
  final Future<QrWaitingAnswer> Function() ask;
  @override
  Future<QrWaitingAnswer> waiting() => ask();
}

/// A chain on which the wallet of `keys` was credited `n` mined shares of 5 SHE each in block 10,
/// none claimed, at block 12; and the shares file that names them.
({_Chain chain, String file}) _creditChain(QrWalletKeys keys, int n) {
  final file = _shares(keys, n, 0x52);
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: _regtest.reserve, book: _book)..importMinedShares(file.text);
  final chain = _Chain(maker, _regtest.genesis);
  chain.empty(9);
  chain.add(credits: [
    for (var i = 0; i < n; i++) {'amount': BigInt.from(5) * _she, 'commitment': file.cms[i]},
  ]);
  chain.empty(12);
  return (chain: chain, file: file.text);
}

/// The chain of crypto/vectors/qr_wallet_lock.json (as test/qr_pending_change_test.dart reads
/// it): a wallet with live locks, served to its tip, and what its open mempool holds.
class _VectorNode implements QrWalletSource, QrWalletSubmitter, QrWaitingSource {
  _VectorNode(this.blocks, this.tip, this.start, this.book, this.handed, this.mempool);
  final List<Map<String, dynamic>> blocks;
  final int tip;
  final BigInt start;
  final Uint8List book;
  final List<Map<String, Object?>> handed;

  /// What the open mempool holds (shared by the links of a test): its first entry.
  final List<List<Map<String, Object?>>> mempool;
  final Set<String> sent = <String>{};

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async =>
      [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[h - 1]['served'])), null)];
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(item);
    return const QrSubmitAnswer(true, null);
  }

  @override
  Future<QrWaitingAnswer> waiting() async => _read(_framesFor(mempool.first, tip, sent, book));

  @override
  void close([String reason = 'done']) {}
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  // WH P2-1, PROT P3-2, FUX P2-1: the ask of what waits is no part of the follow's busy section.
  test('a node that never ends getWaiting holds neither the follow nor a send: the next round reads the new block, the send is handed in', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x43);
    final chain = _chainWith(keys, [BigInt.from(144000) * _she, BigInt.from(15) * _she]);
    final node = _Node(chain);
    final me = _controller(_freshSync(keys), node);
    await me.round();
    expect(me.phase, QrWalletPhase.atTip, reason: 'control');
    node.stall = true;
    unawaited(me.round());
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(node.asked, 2, reason: 'control: the second ask is out and will never end');
    chain.add();
    await me.round().timeout(const Duration(seconds: 10));
    expect(me.sync.ledger.height, 26, reason: 'the round read the new block');
    expect(me.phase, QrWalletPhase.atTip);
    final other = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x44), addressIndex: 0);
    await me.send(to: other, amount: _she, fee: _levy, book: _book, prove: _prove).timeout(const Duration(seconds: 10));
    expect(node.handed.length, 1, reason: 'the send went to the node');
    me.dispose();
  }, skip: skip);

  // The ask is bounded by the wallet's own session (qr_wallet_client.dart): no bytes for its idle
  // bound cut it; an answer that keeps coming is read to the end however long it takes in all
  // (PROT P3-2, CA P3-2, FUX P3-1, round 2). The follow is the stand-in link; the waiting link is
  // a real session over a stand-in wire, in fake time.
  ({QrWalletController me, List<_Wire> wires, int Function() dials}) sessionWaits(QrWalletKeys keys, _Node node) {
    final wires = <_Wire>[];
    var dials = 0;
    final me = QrWalletController(
      sync: _freshSync(keys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async {
        dials += 1;
        if (dials == 1) return node.dial();
        final w = _Wire(node);
        wires.add(w);
        return QrWalletSession(w);
      },
      save: (_) async {},
    );
    return (me: me, wires: wires, dials: () => dials);
  }

  testWidgets('a waiting link that sends nothing for the idle bound is cut: its link is closed, and the next round dials again and asks', (tester) async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x45);
    final node = _Node(_chainWith(keys, [BigInt.from(15) * _she]));
    final (:me, :wires, :dials) = sessionWaits(keys, node);
    await me.round();
    expect(me.phase, QrWalletPhase.atTip, reason: 'control');
    expect([wires.length, wires.single.asks, me.incoming.fault], [1, 1, null], reason: 'control: the waiting link was asked and answered');
    final w = wires.single..hold = true;
    var ended = false;
    unawaited(me.round().then((_) => ended = true));
    await tester.pump(const Duration(seconds: 59));
    expect([w.asks, w.closedWith], [2, null], reason: 'within the bound: still asking');
    await tester.pump(const Duration(seconds: 2));
    expect(w.closedWith, isNotNull, reason: 'no bytes for the bound: the link it was asked on is closed');
    expect(me.incoming.fault, isNotNull);
    await tester.pump();
    expect(ended, isTrue, reason: 'the round that asked has ended');
    await me.round();
    expect([dials(), wires.length, wires.last.asks], [3, 2, 1], reason: 'dialled again, and asked again');
    expect(me.incoming.fault, isNull);
    expect(me.lastFault, isNull, reason: 'nothing held against the node');
    expect(me.phase, QrWalletPhase.atTip);
    me.dispose();
  }, skip: skip != null);

  testWidgets('a waiting answer that keeps coming within the idle bound is read to the end and shown, past 60 s in all; its link is kept, not dialled again', (tester) async {
    final senderKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x47);
    final myKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x48);
    final node = _Node(_chainWith(senderKeys, [BigInt.from(144000) * _she, BigInt.from(15) * _she]));
    final sender = _controller(_freshSync(senderKeys), node);
    final (:me, :wires, :dials) = sessionWaits(myKeys, node);
    await me.round();
    expect([me.phase, wires.length, me.incoming.fault], [QrWalletPhase.atTip, 1, null], reason: 'control');
    final amount = BigInt.from(20) * _she;
    await tester.runAsync(() async {
      await sender.round();
      await sender.send(to: qrMainPayCode(myKeys, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    });
    node.open = [node.handed.single];
    final w = wires.single..hold = true;
    var ended = false;
    unawaited(me.round().then((_) => ended = true));
    await tester.pump();
    expect([w.asks, w.held.length], [2, 2], reason: 'asked: one page and the end, held back by the test');
    await tester.pump(const Duration(seconds: 40));
    w.push(w.held.removeAt(0));
    await tester.pump(const Duration(seconds: 40));
    w.push(w.held.removeAt(0));
    await tester.pump();
    for (var i = 0; i < 100 && !ended; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(ended, isTrue);
    expect([me.incoming.fault, w.closedWith, dials()], [null, null, 2], reason: 'read to the end after 80 s, the link kept');
    expect(qrIncomingWaitingLineOf(me.incomingWaiting), 'Incoming: ${sheText(amount)} SHE · waiting for block');
    w.hold = false;
    await me.round();
    expect([dials(), w.asks, w.closedWith, me.incoming.fault], [2, 3, null, null], reason: 'the next round asks the same link');
    expect(qrIncomingWaitingLineOf(me.incomingWaiting), 'Incoming: ${sheText(amount)} SHE · waiting for block');
    sender.dispose();
    me.dispose();
  }, skip: skip != null);

  // PA P2-1 (round 2): a change of the scan slots is no network event. The wait link is kept and
  // asked at its time; nothing is closed or dialled for it.
  test('a private code made while the wait link lists things keeps that link: the next round asks it as before, and nothing is dialled', () async {
    final senderKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x49);
    final myKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x4a);
    final chain = _chainWith(senderKeys, [BigInt.from(144000) * _she, BigInt.from(15) * _she]);
    final node = _Node(chain);
    final sender = _controller(_freshSync(senderKeys), node);
    var dials = 0;
    final me = QrWalletController(
      sync: _freshSync(myKeys),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async {
        dials += 1;
        return node.dial();
      },
      save: (_) async {},
    );
    await sender.round();
    await me.round();
    final amount = BigInt.from(20) * _she;
    await sender.send(to: qrMainPayCode(myKeys, addressIndex: 0), amount: amount, fee: _levy, book: _book, prove: _prove);
    node.open = [node.handed.single];
    await me.round();
    expect(qrIncomingWaitingLineOf(me.incomingWaiting), 'Incoming: ${sheText(amount)} SHE · waiting for block', reason: 'control');
    final dialled = dials, asked = node.asked;
    final ledger = me.sync.ledger;
    final slots = ledger.codes.scanSlots(ledger.height + 1).length;
    ledger.codes.make(ledger.keys, height: ledger.height);
    // Every key of the seed is tried from the start (qr_private_codes.dart): a code made changes
    // nothing a node could see, not even which blocks the wallet reads.
    expect(ledger.codes.scanSlots(ledger.height + 1).length, slots, reason: 'control: the key of the new code was tried already');
    expect(ledger.codesWhole, isTrue);
    await me.round();
    expect([node.closed, dials, node.asked, me.incoming.fault], [isEmpty, dialled, asked + 1, null], reason: 'the same link asked as before; nothing closed, nothing dialled');
    expect(qrIncomingWaitingLineOf(me.incomingWaiting), 'Incoming: ${sheText(amount)} SHE · waiting for block');
    sender.dispose();
    me.dispose();
  }, skip: skip);

  // CA P3-1, PA P3-2: the wallet's own mined claim, while its block has not come.
  test('the wallet\'s own mined claim waiting in the mempool is no payment in: it is a hand-in of its own (kind mined), dropped when its block is read', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x46);
    final c = _creditChain(keys, 3);
    final node = _Node(c.chain);
    final me = _controller(_freshSync(keys), node);
    await me.importMinedShares(c.file);
    await me.round();
    expect(me.claimable, BigInt.from(15) * _she, reason: 'control');
    final made = await me.claim(fee: _levy, book: _book, prove: _prove);
    final item = node.handed.single;
    node.open = [item];
    await me.round();
    expect(me.incoming.opened, 1, reason: 'control: opened');
    expect(me.incoming.all, isEmpty, reason: 'its own claim is no payment in');
    expect(qrIncomingWaitingLineOf(me.incomingWaiting), isNull);
    final t = me.waitingTxs.single;
    expect([t.kind, t.amount, t.fee, t.change, t.mint, t.spent, t.lock, t.state], ['mined', made.value, _levy, BigInt.zero, BigInt.zero, <int>[], null, QrHandedState.waiting]);
    expect(qrHexOf(t.notes.single), qrHexOf(made.cm));
    expect(qrHexOf(t.digest), qrHexOf(qrItemDigest(item, _book)));
    expect(me.pendingChange, BigInt.zero, reason: 'a mined claim brings no change back');
    // Its block: the record goes in the read that holds its note.
    c.chain.add(items: [item]);
    node.open = [];
    await me.round();
    expect(me.waitingTxs, isEmpty);
    expect(me.sync.ledger.notes.any((n) => qrSameBytes(n.cm, made.cm)), isTrue, reason: 'control: landed');
    me.dispose();
  }, skip: skip);

  // PA P3-2: the poll's own rule, alone: a transaction the wallet handed in is no payment in,
  // even where nothing in it ties it to the keys the ledger holds.
  test('a non-send hand-in named in `own` is no incoming line, even to a ledger that cannot tie it to itself', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x47);
    final c = _creditChain(keys, 2);
    final node = _Node(c.chain);
    final me = _controller(_freshSync(keys), node);
    await me.importMinedShares(c.file);
    await me.round();
    await me.claim(fee: _levy, book: _book, prove: _prove);
    final item = node.handed.single;
    final digest = qrItemDigest(item, _book);
    // A ledger of the same keys that never read the shares file: the claim's note opens to it,
    // and nothing in the claim says whose credit it collects.
    QrWalletLedger bare() => QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: _book);
    final answer = QrWaitingAnswer(c.chain.height, [_waitingForm(item)]);
    final shown = QrIncomingPoll();
    final l1 = bare();
    await shown.tick(l1, _Asks(() async => answer));
    expect(shown.visible(l1).length, 1, reason: 'control: the claim makes a note for these keys');
    final own = QrIncomingPoll();
    final l2 = bare();
    await own.tick(l2, _Asks(() async => answer), own: [digest]);
    expect(own.all, isEmpty, reason: 'handed in by the wallet: its own');
    expect(own.visible(l2), isEmpty);
    me.dispose();
  }, skip: skip);

  // CA P3-1 (c): another device of the same seed, with no record of the hand-in.
  test('another device of the seed that holds the shares: the mined claim of their credit is the wallet\'s own, no payment in', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x48);
    final c = _creditChain(keys, 2);
    final node = _Node(c.chain);
    final me = _controller(_freshSync(keys), node);
    await me.importMinedShares(c.file);
    await me.round();
    await me.claim(fee: _levy, book: _book, prove: _prove);
    final twin = _controller(_freshSync(keys), _Node(c.chain)..open = [node.handed.single]);
    await twin.importMinedShares(c.file);
    await twin.round();
    expect(twin.handedTxs, isEmpty, reason: 'control: no record of it');
    expect(twin.incoming.opened, 1, reason: 'control: opened');
    expect(twin.incoming.all, isEmpty, reason: 'its own credit, claimed by its own seed');
    expect(qrIncomingWaitingLineOf(twin.incomingWaiting), isNull);
    me.dispose();
    twin.dispose();
  }, skip: skip);

  group('Reserve actions of another device of the seed (crypto/vectors/qr_wallet_lock.json)', () {
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
    final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
    final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
    final g = v['genesis'] as Map<String, dynamic>;
    final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
    final book = qrHexBytes(v['book']);
    final fee = BigInt.from(1000);
    QrWalletController device(_VectorNode Function() dial) => QrWalletController(
          sync: QrWalletSync(
            ledger: QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0), book: book),
            genesis: genesis,
            hash: (h) => Uint8List.fromList(crypto.sha256.convert(h).bytes),
            nowMs: () => BigInt.parse('9000000000000'),
          ),
          nodes: () => [const QrNodeAddress('seed-a', 30604)],
          connect: (_) async => dial(),
          save: (_) async {},
        );

    test('a stake claim of the seed\'s own lock, waiting: no payment in to the device that sent it, nor to another device of the seed', () async {
      final tip = stages[1]['height'] as int;
      final handed = <Map<String, Object?>>[];
      final mempool = [<Map<String, Object?>>[]];
      _VectorNode dial() => _VectorNode(blocks, tip, genesis.timeMs, book, handed, mempool);
      final a = device(dial);
      final b = device(dial);
      for (final c in [a, b]) {
        for (var i = 0; i < 40 && c.phase != QrWalletPhase.atTip; i++) {
          await c.round();
        }
        expect(c.phase, QrWalletPhase.atTip);
      }
      final locks = [for (final l in a.sync.ledger.locks.live) l.position];
      final claim = await a.reserve(mode: 'claim', lock: locks[2], fee: fee, book: book, prove: _prove);
      expect(claim.mint, greaterThan(BigInt.zero), reason: 'control: a stake claim mints into a note of the seed');
      mempool.first = [...handed];
      for (final (name, c) in [('the device that sent it', a), ('another device of the seed', b)]) {
        await c.round();
        expect(c.incoming.opened, 1, reason: '$name, control: opened');
        expect(c.incoming.all, isEmpty, reason: '$name: its own lock\'s claim');
      }
      expect(b.handedTxs, isEmpty, reason: 'control: the other device has no record of it');
      a.dispose();
      b.dispose();
    }, skip: skip);
  });

  test('hook: one ask a round after the follow; incomingWaiting shows the payment at once, then the block takes its place in the same notification', () async {
    final senderKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x41);
    final myKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x42);
    final chain = _chainWith(senderKeys, [BigInt.from(144000) * _she, BigInt.from(15) * _she, BigInt.from(10) * _she]);
    final node = _Node(chain);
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
