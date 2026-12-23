// A claim names the claim tree as the last block left it (crypto/qr/ledger.js freshHeights and
// claimAnchorKnown; qr_claim_one_confirmation_test.dart). When that block is replaced by another
// branch after the node took the claim, and no block of that branch leaves the same root, the node drops
// the claim (its anchor is no root of the new chain) and nothing tells the wallet. So when the wallet's
// own follow goes over to such a branch (qr_wallet_sync.dart), the shares of the claim are free at once
// (QrWalletLedger.claimRootStands), to be claimed again on the new tip, by the automatic path at its rule
// or by hand, and no Claimable waits out the 73 blocks its claim could be mined in (qrLastMinable). A
// claim whose root the new branch has too is kept (also qr_hold_r12_test.dart), a claim that landed below
// the fork is not made again, and the hold of an ordinary send (its anchor 9 or more blocks deep) is not
// touched. Over the real
// QrWalletController and QrWalletSync, with blocks the test makes and a stand-in node on the
// wallet's own machine (whose headers' work the wallet does not hash again).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

/// The chain the stand-in node serves: blocks made on a ledger of the same wallet (it holds the
/// note, claim and lock trees the next block's roots come from), and a way back to any height.
class _Chain {
  _Chain(this.maker, this.genesis) {
    _snaps[0] = maker.snapshot(light: true);
  }

  final QrWalletLedger maker;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];
  final Map<int, QrLedgerSnapshot> _snaps = {};

  int get height => blocks.length;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  void _put(Uint8List header, Object? served) {
    final got = maker.addBlock(blocks.length + 1, header, served);
    expect(got.ok, isTrue, reason: 'block ${blocks.length + 1} ${got.reason}');
    blocks.add((header: header, served: served));
    _snaps[blocks.length] = maker.snapshot(light: true);
  }

  /// A block of a vector chain, as it is.
  void take(Map<String, dynamic> b) => _put(qrHexBytes(b['header']), qrWireDecode(qrHexBytes(b['served'])));

  /// The next block: these credits, these claims landing in it, on the schedule (so its bits are
  /// the chain's), its header linked to the tip. `mark` (its nonce) tells two branches apart.
  void add({List<Map<String, Object>> credits = const [], List<QrBuiltClaim> landing = const [], int mark = 0}) {
    final height = blocks.length + 1;
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final items = <Object?>[
      for (final m in landing) <String, Object?>{'kind': m.wireItem(Uint8List(0))['kind'], 'core': m.core, 'cts': <Uint8List>[m.ct]},
    ];
    final roots = qrTierRoots(items, null, empty);
    final leaves = <Uint8List>[
      for (final credit in credits) qrClaimLeaf(credit['commitment'] as Uint8List, BigInt.from(credit['amount'] as int)),
    ];
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': maker.tree.rootWith([for (final m in landing) m.cm]),
      'claimRoot': maker.claimTree.rootWith(leaves),
      'lockRoot': maker.locks.rootWith(maker.locks.plan(height, items, maker.keys)),
      'dagRoot': empty,
      'nextRoot': empty,
      'seatRoot': empty,
      'items': BigInt.from(items.length),
      'nullifiers': BigInt.zero,
      'claimNullifiers': BigInt.from(landing.length * qrClaimSlots),
      'bytes': BigInt.zero,
    };
    final coinbase = <String, Object>{'commitment': Uint8List(qrDigestLen), 'tier': 0, 'feeBps': 0};
    final served = <String, Object>{
      'coinbase': coinbase,
      'template': template,
      'body': <String, Object>{'items': items, 'proofRoot': empty},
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
    d.setUint64(112, mark, Endian.little);
    _put(header, served);
  }

  /// The chain from here on is another branch: back to `height`.
  void back(int height) {
    maker.restore(_snaps[height]!);
    blocks.removeRange(height, blocks.length);
    _snaps.removeWhere((h, _) => h > height);
  }
}

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.chain, this.start);
  final _Chain chain;
  final BigInt start;
  final List<Map<String, Object?>> handed = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);

  /// The node goes away when asked for the blocks of a range from this height on.
  int? dropFrom;

  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    final drop = dropFrom;
    if (drop != null && from >= drop) throw const SocketException('gone');
    return [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  }
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    handed.add(item);
    return answer;
  }

  @override
  void close([String reason = 'done']) {}
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

// The shares file of `n` shares of the wallet of `keys`: the text, and their commitments.
({String text, List<Uint8List> cms}) _shares(QrWalletKeys keys, int n) {
  final tag = qrClaimKeyTag(qrClaimKeySecret(keys.sk));
  final cms = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = 0x6b;
    cms.add(qrShareCommit(tag, secret));
    lines.writeln(jsonEncode({'s': _hex(secret), 'commitment': _hex(cms.last)}));
  }
  return (text: lines.toString(), cms: cms);
}

Uint8List _other(int i) => Uint8List(48)
  ..[0] = 0xee
  ..[1] = i;

final BigInt _now = BigInt.parse('9000000000000');

QrWalletController _controller(QrWalletLedger ledger, QrChainPoint genesis, _Node node, {bool hold = false}) => QrWalletController(
      sync: QrWalletSync(ledger: ledger, genesis: genesis, hash: (_) => null, nowMs: () => _now),
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: (_) async {},
      hold: hold,
    );

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final start = BigInt.from(1797574232000);
  final genesis = QrChainPoint(id: Uint8List(48)..[0] = 0x47, height: 0, bits: qrMinBits, timeMs: start);
  final book = QrNetwork.regtest(genesisTimeMs: start).book;
  final fee = BigInt.from(10);
  Future<Uint8List> prove(Map<String, Object?> inputs) async => Uint8List(0);

  ({QrWalletController c, _Node node, _Chain chain, List<Uint8List> cms}) open(int seed, int shares, {bool hold = false}) {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
    final file = _shares(keys, shares);
    final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0))..importMinedShares(file.text);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0))..importMinedShares(file.text);
    final chain = _Chain(maker, genesis);
    final node = _Node(chain, start);
    return (c: _controller(ledger, genesis, node, hold: hold), node: node, chain: chain, cms: file.cms);
  }

  Future<void> until(bool Function() done, String what) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'waited 5 s for $what');
  }

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 120));

  List<Map<String, Object>> credit(List<Uint8List> cms, {int from = 0, int count = qrClaimSlots}) => [
        for (var i = from; i < from + count; i++) {'amount': 100, 'commitment': cms[i]},
      ];

  String root(QrWalletController c) => qrHexOf(c.sync.ledger.claimTree.root());

  test('the tip a claim named is replaced: its shares are let go at once and the wallet claims them again by itself on the new tip', () async {
    final w = open(41, qrClaimSlots);
    for (var i = 0; i < 9; i++) {
      w.chain.add();
    }
    // Block 10 credits a full set of the wallet's shares.
    w.chain.add(credits: credit(w.cms));
    final built = <QrBuiltClaim>[];
    final a = QrAutoClaim(controller: w.c, levy: fee, claim: () async => built.add(await w.c.claim(fee: fee, book: book, prove: prove)))..set(true);
    await w.c.round();
    await until(() => built.length == 1, 'the first claim');
    expect(w.c.sync.ledger.height, 10);
    final first = built.single;
    expect(qrHexOf(first.anchor), root(w.c), reason: 'control: the claim names the root block 10 left');
    expect([for (final s in first.claimed) s.position], List.generate(qrClaimSlots, (i) => i));
    expect(w.c.claimNext, isEmpty, reason: 'control: the 26 are on their way');
    expect(w.c.claimableLeft, BigInt.zero);
    // The node took the claim. Then block 10 is replaced: a heavier branch from block 9, whose
    // block 10 credits another miner first and the same 26 shares after, and a block 11.
    w.chain.back(9);
    w.chain.add(credits: [
      {'amount': 7, 'commitment': _other(1)},
      ...credit(w.cms),
    ], mark: 1);
    w.chain.add(mark: 1);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 11, reason: 'the wallet follows the new branch');
    expect(w.c.claimable, BigInt.from(100 * qrClaimSlots), reason: 'Claimable is the chain\'s: what the new branch credits the wallet');
    await until(() => built.length == 2, 'the claim on the new tip');
    final again = built[1];
    expect(w.node.handed.length, 2);
    expect(a.claims, 2);
    expect([for (final s in again.claimed) s.position], List.generate(qrClaimSlots, (i) => i + 1), reason: 'the same shares, at their places on the new branch');
    expect(qrHexOf(again.anchor), root(w.c), reason: 'the new claim names the claim tree of the new tip');
    expect(qrHexOf(again.anchor), isNot(qrHexOf(first.anchor)));
    expect(w.c.sync.ledger.height, 11, reason: 'claimed again at the block the wallet went over at: no 10 or 40 block wait');
    expect(w.c.claimNext, isEmpty, reason: 'the new claim is on its way');
    expect(w.c.claimable, BigInt.from(100 * qrClaimSlots), reason: 'the chain has not collected it yet');
    // No note of the wallet's: Spendable, Pending and Anchoring are the chain's and do not move.
    expect(w.c.spendable, BigInt.zero);
    expect(w.c.pending, BigInt.zero);
    expect(w.c.anchoring, BigInt.zero);
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('the tip a claim named is replaced: by hand, the shares are free to claim again on the new tip at once', () async {
    final w = open(42, 3);
    for (var i = 0; i < 9; i++) {
      w.chain.add();
    }
    w.chain.add(credits: credit(w.cms, count: 3));
    await w.c.round();
    final first = await w.c.claim(fee: fee, book: book, prove: prove);
    expect(qrHexOf(first.anchor), root(w.c));
    expect(w.c.claimNext, isEmpty, reason: 'control: the three are on their way');
    expect(w.c.claimableLeft, BigInt.zero);
    // Block 10 is replaced by a branch that credits the shares in another order, under another root.
    w.chain.back(9);
    w.chain.add(credits: [
      {'amount': 7, 'commitment': _other(2)},
      ...credit(w.cms, count: 3).reversed,
    ], mark: 2);
    w.chain.add(mark: 2);
    await w.c.round();
    expect(w.c.sync.ledger.height, 11);
    expect(w.c.claimable, BigInt.from(300));
    expect(w.c.claimNext, [1, 2, 3], reason: 'none of them is on its way any more');
    expect(w.c.claimableLeft, BigInt.from(300));
    final again = await w.c.claim(fee: fee, book: book, prove: prove);
    expect([for (final s in again.claimed) s.position], [1, 2, 3]);
    expect(qrHexOf(again.anchor), root(w.c));
    expect(qrHexOf(again.anchor), isNot(qrHexOf(first.anchor)));
    expect(w.node.handed.length, 2);
    expect(w.c.claimableLeft, BigInt.zero);
    w.c.dispose();
  }, skip: skip);

  test('a claim that landed below the fork is not made again, and one built on a block both branches hold stays on its way', () async {
    final w = open(43, 2 * qrClaimSlots);
    for (var i = 0; i < 9; i++) {
      w.chain.add();
    }
    // Block 10 credits two full sets: the wallet claims both by itself at block 10.
    w.chain.add(credits: credit(w.cms, count: 2 * qrClaimSlots));
    final built = <QrBuiltClaim>[];
    final a = QrAutoClaim(controller: w.c, levy: fee, claim: () async => built.add(await w.c.claim(fee: fee, book: book, prove: prove)))..set(true);
    await w.c.round();
    await until(() => built.length == 2, 'both claims');
    await quiet();
    expect(built.length, 2);
    // Block 11 collects the first claim; block 12 is the tip.
    w.chain.add(landing: [built[0]]);
    w.chain.add();
    await w.c.round();
    await quiet();
    expect(w.c.sync.ledger.height, 12);
    expect([for (final s in w.c.sync.ledger.claimableShares) s.position], List.generate(qrClaimSlots, (i) => qrClaimSlots + i), reason: 'control: the first set is collected');
    expect(w.c.claimNext, isEmpty, reason: 'control: the second claim is on its way');
    // Block 12 is replaced by a heavier branch from block 11.
    w.chain.back(11);
    w.chain.add(mark: 3);
    w.chain.add(mark: 3);
    await w.c.round();
    await quiet();
    expect(w.c.sync.ledger.height, 13, reason: 'the wallet follows the new branch');
    expect(built.length, 2, reason: 'nothing is claimed twice');
    expect(w.node.handed.length, 2);
    expect(w.c.claimNext, isEmpty, reason: 'the second claim named the root block 10 left, which the new branch holds: it stays on its way');
    expect(w.c.claimableLeft, BigInt.zero);
    expect(w.c.claimable, BigInt.from(100 * qrClaimSlots), reason: 'Claimable is the chain\'s: the second set');
    // The second claim lands on the new branch: nothing is left to claim, and nothing is claimed.
    w.chain.add(landing: [built[1]]);
    await w.c.round();
    await quiet();
    expect(w.c.claimable, BigInt.zero);
    expect(w.c.claimNext, isEmpty);
    expect(w.node.handed.length, 2);
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  // A guard: it fails when a claim that ends lets go of its shares whoever holds them now
  // (QrWalletController.claim, its record looked up by anything but the claim itself: _indexOf).
  test('CA-R6-F3: a claim let go by a change of branch while it was proved, and refused later, does not free the shares of the claim made since', () async {
    final w = open(45, 3);
    for (var i = 0; i < 9; i++) {
      w.chain.add();
    }
    w.chain.add(credits: credit(w.cms, count: 3));
    await w.c.round();
    final gate = Completer<void>();
    final first = expectLater(
        w.c.claim(
            fee: fee,
            book: book,
            prove: (_) async {
              await gate.future;
              return Uint8List(0);
            }),
        throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_refused_held')));
    expect(w.c.claimNext, isEmpty, reason: 'control: the three are held for it');
    // Block 10 is replaced by one that credits the same shares one place on: another claim tree.
    w.chain.back(9);
    w.chain.add(credits: [
      {'amount': 7, 'commitment': _other(6)},
      ...credit(w.cms, count: 3),
    ], mark: 6);
    w.chain.add(mark: 6);
    await w.c.round();
    expect(w.c.claimNext, [1, 2, 3], reason: 'control: the change of branch let them go');
    await w.c.claim(fee: fee, book: book, prove: prove);
    expect(w.node.handed, hasLength(1), reason: 'control: the node has the second claim');
    w.node.answer = const QrSubmitAnswer(false, 'claim_anchor');
    gate.complete();
    await first;
    expect(w.node.handed, hasLength(2), reason: 'control: the first was handed in, and refused');
    expect(w.c.claimNext, isEmpty, reason: 'the second claim is still on its way');
    expect(w.c.claimableLeft, BigInt.zero);
    w.c.dispose();
  }, skip: skip);

  test('the node goes away once the wallet has gone over to the heavier branch: the claim built above the fork is let go all the same', () async {
    final w = open(44, qrClaimSlots);
    for (var i = 0; i < 9; i++) {
      w.chain.add();
    }
    w.chain.add(credits: credit(w.cms));
    final built = <QrBuiltClaim>[];
    final a = QrAutoClaim(controller: w.c, levy: fee, claim: () async => built.add(await w.c.claim(fee: fee, book: book, prove: prove)))..set(true);
    await w.c.round();
    await until(() => built.length == 1, 'the first claim');
    // Block 10 is replaced by a branch of eleven blocks from block 9. The node serves the range
    // of blocks 1 to 16 and goes away when asked for the next one.
    w.chain.back(9);
    w.chain.add(credits: [
      {'amount': 7, 'commitment': _other(5)},
      ...credit(w.cms),
    ], mark: 5);
    while (w.chain.height < 20) {
      w.chain.add(mark: 5);
    }
    w.node.dropFrom = 17;
    await w.c.round();
    await quiet();
    expect(w.c.sync.ledger.height, 16, reason: 'control: the wallet stands on the new branch, read up to the range the node did not serve');
    expect(w.c.phase, isNot(QrWalletPhase.atTip));
    expect(built.length, 1, reason: 'control: no claim while the wallet is not at the tip');
    // The node is back: the wallet reads on to the tip of the branch it now follows, which shares
    // the chain it holds (no other move), and claims the shares again at once.
    w.node.dropFrom = null;
    w.c.forgetFaults();
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(w.c.sync.ledger.height, 20);
    await until(() => built.length == 2, 'the claim on the new tip');
    expect([for (final s in built[1].claimed) s.position], List.generate(qrClaimSlots, (i) => i + 1));
    expect(qrHexOf(built[1].anchor), root(w.c));
    expect(w.c.claimable, BigInt.from(100 * qrClaimSlots));
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  // The app holds its node (hold: true): a dropped link is then a hiccup, and the node is dialled again.
  test('CA-R7-F1: the same with the node held, as in the app: the wallet is not at the tip on the part of the branch it has read', () async {
    final w = open(46, 3, hold: true);
    for (var i = 0; i < 9; i++) {
      w.chain.add();
    }
    w.chain.add(credits: credit(w.cms, count: 3));
    QrWalletPhase? told;
    w.c.addListener(() => told = w.c.phase);
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip, reason: 'control');
    w.chain.back(9);
    w.chain.add(credits: credit(w.cms, count: 3), mark: 7);
    while (w.chain.height < 20) {
      w.chain.add(mark: 7);
    }
    w.node.dropFrom = 17;
    await w.c.round();
    expect(w.c.sync.ledger.height, 16, reason: 'control: the wallet stands on the new branch, read in part');
    expect(w.c.phase, QrWalletPhase.syncing);
    expect(w.c.spendable, isNull);
    expect(w.c.claimable, isNull);
    expect(told, w.c.phase, reason: 'the screen was told what the wallet says');
    w.node.dropFrom = null;
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    expect(told, w.c.phase);
    expect(w.c.sync.ledger.height, 20);
    expect(w.c.claimable, BigInt.from(300));
    w.c.dispose();
  }, skip: skip);

  test('a move to another branch with an ordinary send on its way leaves the hold of the send as it was', () async {
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_spend.json').readAsStringSync()) as Map<String, dynamic>;
    final g = v['genesis'] as Map<String, dynamic>;
    final sg = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
    final keys = QrWalletKeys.fromSeed(qrHexBytes(v['seed']));
    final coins = (v['coins'] as List).cast<Map<String, dynamic>>();
    final one = (v['spends'] as List).cast<Map<String, dynamic>>()[0];
    final t = v['to'] as Map<String, dynamic>;
    final to = QrPayCode(addr: qrHexBytes(t['addr']), d: qrHexBytes(t['d']), xPublic: qrHexBytes(t['xPublic']), hqcPublic: qrHexBytes(t['hqcPublic']));
    final chain = _Chain(QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), sg);
    for (final b in (v['blocks'] as List).cast<Map<String, dynamic>>()) {
      chain.take(b);
    }
    final tip = chain.height;
    chain.add();
    final node = _Node(chain, sg.timeMs);
    final c = _controller(QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), sg, node);
    await c.round();
    expect(c.sync.ledger.height, tip + 1);
    final both = BigInt.parse(coins[0]['value'] as String) + BigInt.parse(coins[1]['value'] as String);
    final made = await c.send(
      to: to,
      amount: BigInt.parse(one['amount'] as String),
      fee: BigInt.parse(one['fee'] as String),
      book: qrHexBytes(v['book']),
      prove: (_) async => qrHexBytes(one['fakeProof']),
    );
    final held = made.spent.single.position;
    final rest = both - made.spent.single.value;
    expect(c.spendable, rest, reason: 'control: the coin of the send on its way is out of Spendable');
    // The block the send was built on is replaced by a heavier branch from the vector tip.
    chain.back(tip);
    chain.add(mark: 4);
    chain.add(mark: 4);
    await c.round();
    expect(c.sync.ledger.height, tip + 2, reason: 'the wallet follows the new branch');
    expect(c.sync.ledger.spendable, both, reason: 'the chain has not spent the coin');
    expect(c.spendable, rest, reason: 'the send is still on its way: its coin stays held (its anchor is 9 or more blocks deep, in both branches)');
    expect(c.sync.ledger.notes.firstWhere((n) => n.position == held).spentAt, isNull);
    c.dispose();
  }, skip: skip);
}
