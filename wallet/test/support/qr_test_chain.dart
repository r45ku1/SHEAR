// A chain and a stand-in node for tests of the wallet over the real QrWalletController and
// QrWalletSync: blocks made on ledgers that read every block (they hold the note, claim and lock
// trees the next block's roots come from), and a node on the wallet's own machine that serves them
// and keeps what it is handed. The same chain qr_pending_change_test.dart makes for itself.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_coin_plan.dart' show qrBackgroundIdleRounds;
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_outbox.dart' show qrSealed;
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart' show QrNoteTree;
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';

final BigInt testShe = BigInt.from(100000000000);
final BigInt testLevy = BigInt.from(1000);
final BigInt testStart = BigInt.from(1797574232000);
final QrNetwork testRegtest = QrNetwork.regtest(genesisTimeMs: testStart);
final Uint8List testBook = testRegtest.book;
final BigInt testNow = testStart + BigInt.from(30 * 86400000);

// A claim of a stranger's, as a block holds it: its one note is sealed to the stranger.
final Map<String, Object?> _strangerClaim = () {
  final keys = QrWalletKeys.fromSeed(Uint8List(32)..[31] = 0xd7);
  final file = testShares(keys, 1, 0x7f);
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: testRegtest.reserve, book: testBook)..importMinedShares(file.text);
  final chain = TestChain([maker], testRegtest.genesis, quiet: true)..empty(9);
  chain.add(credits: [
    {'amount': testShe, 'commitment': file.cms.single},
  ]);
  return qrBuildClaim(ledger: maker, fee: testLevy, book: testBook, positions: [0]).wireItem(Uint8List(0));
}();

/// A transaction of somebody else's for block `height`, whose note is a leaf no other block has: it
/// changes the root of the note tree, and is nothing of any wallet of a test.
Map<String, Object?> testStrangerItem(int height) {
  final core = Uint8List.fromList(_strangerClaim['core'] as Uint8List);
  // Every part after the anchor: the claim nullifiers and the note's commitment.
  for (var at = 4 + qrDigestLen; at + qrDigestLen <= core.length; at += qrDigestLen) {
    core[at] ^= height & 0xff;
    core[at + 1] ^= height >> 8;
    core[at + 2] ^= 0x5a;
  }
  return {'kind': _strangerClaim['kind'], 'core': core, 'cts': _strangerClaim['cts']};
}

/// `file` with the records of what is on its way as a wallet would have written them: for a test that changes one.
Map<String, Object?> testSealed(Map<String, Object?> file) => {
      ...file,
      'handed': [
        for (final h in file['handed']! as List) qrSealed((h as Map).cast<String, Object?>()..remove('sum')),
      ],
    };

/// What a transaction spends, as a chain keeps it: the nullifiers of its coins, its shares and its lock.
List<String> testTags(Object? item) {
  final m = item! as Map, core = m['core'] as Uint8List;
  final body = <Object?>[
    {'kind': m['kind'], 'core': core, 'cts': m['cts']},
  ];
  return [
    for (final nf in qrPrunedTxSpends(body).single.spent) 'coin ${_hex(nf)}',
    for (final nf in qrPrunedClaimNullifiers(body)) 'share ${_hex(nf)}',
    if (m['kind'] == qrKindReserve) 'lock ${_hex(core.sublist(4 + 2 * qrDigestLen, 4 + 3 * qrDigestLen))}',
  ];
}

class TestChain {
  TestChain(this.ledgers, this.genesis, {this.quiet = false});

  /// Whether nobody else uses the chain. When false, a block at an anchor height that holds nothing
  /// else has a stranger's transaction, so the root changes from one anchor to the next, as on a chain
  /// in use: a transaction can then be mined up to 73 blocks past its own anchor. While no note is
  /// added the root stays, and with it the transaction (crypto/qr/ledger.js anchorKnown).
  bool quiet;

  /// Whether a block takes only what no block before it has spent, as every node of the chain has it
  /// (crypto/qr/ledger.js). Off for a test of what a wallet does with a block no such node gives.
  bool ruled = true;

  /// Everything the blocks have spent ([testTags]).
  Set<String> get spent => {
        for (final b in blocks)
          for (final item in ((b.served! as Map)['body'] as Map)['items'] as List) ...testTags(item),
      };

  // Whether the root part `at` of `core` names is one of the tree `name` that the next block may use: of a
  // block `least` to 73 back, at every `step`th height.
  bool _anchored(Uint8List core, int at, String name, {int least = qrAnchorMinDepth, int step = qrAnchorStep}) {
    final root = core.sublist(4 + at * qrDigestLen, 4 + (at + 1) * qrDigestLen);
    for (var h = height + 1 - least; h >= 0 && height + 1 - h <= qrAnchorMaxDepth; h--) {
      if (h % step != 0) continue;
      if (qrSameBytes(root, h == 0 ? QrNoteTree().root() : ((blocks[h - 1].served! as Map)['template'] as Map)[name] as Uint8List)) return true;
    }
    return false;
  }

  /// Why a node of the chain refuses `item` for the next block, by the rules that need no proof
  /// (crypto/qr/ledger.js check): its levy, what the blocks have spent, the roots it was built under, and the
  /// epoch a vote or a withdrawal names. Null when none does.
  String? refuses(Object? item) {
    final m = item! as Map, kind = m['kind'], core = m['core'] as Uint8List;
    final fee = qrItemFee(item);
    if (fee < BigInt.one) return 'levy_floor';
    if (kind != qrKindBatch && fee > testShe ~/ BigInt.from(1000)) return 'levy_cap';
    final again = testTags(item).toSet().intersection(spent);
    if (again.any((t) => t.startsWith('lock'))) return 'lock_spent';
    if (again.any((t) => t.startsWith('coin'))) return 'double_spend';
    if (again.isNotEmpty) return 'double_claim';
    if (kind == qrKindClaim) return _anchored(core, 0, 'claimRoot', least: 1, step: 1) ? null : 'anchor_unknown';
    if (kind != qrKindReserve) return _anchored(core, 0, 'noteRoot') ? null : 'anchor_unknown';
    if (!_anchored(core, 1, 'noteRoot')) return 'anchor_unknown';
    if (!_anchored(core, 0, 'lockRoot')) return 'lock_anchor_unknown';
    const tail = 4 + 7 * qrDigestLen;
    final named = ByteData.sublistView(core).getUint64(tail + 8, Endian.little), mode = core[tail + 16], locks = maker.locks;
    if (mode == 1 && named != locks.nextEpoch) return 'reserve_epoch';
    if (mode == 3 && named != (locks.voteEpoch ?? locks.nextEpoch) + 1) return 'reserve_epoch';
    if (mode == 3 && locks.epoch.waiting) return 'reserve_waiting';
    return null;
  }

  final List<QrWalletLedger> ledgers;
  final QrChainPoint genesis;
  final List<({Uint8List header, Object? served})> blocks = [];

  QrWalletLedger get maker => ledgers.first;
  int get height => blocks.length;
  BigInt get tipTime => _tip.timeMs;

  QrChainPoint get _tip {
    if (blocks.isEmpty) return genesis;
    final h = qrDecodeHeader(blocks.last.header);
    return QrChainPoint(id: qrHeaderId(blocks.last.header), height: blocks.length, bits: h.bits, timeMs: h.timeMs);
  }

  /// The next block: these credits and these transaction items (their public halves) in it, `stepMs` after
  /// the one before it.
  void add({List<Map<String, Object>> credits = const [], List<Map<String, Object?>> items = const [], int stepMs = 90000}) {
    final height = blocks.length + 1;
    if (!quiet && items.isEmpty && credits.isEmpty && height >= 24 && height % qrAnchorStep == 0) items = [testStrangerItem(height)];
    if (ruled && items.isNotEmpty) {
      final had = spent;
      for (final item in items) {
        for (final tag in testTags(item)) {
          expect(had.add(tag), isTrue, reason: 'block $height: the chain has spent this $tag');
        }
      }
    }
    final empty = qrH('emptyLeaf', const <Uint8List>[]);
    final body = <Object?>[
      for (final w in items) <String, Object?>{'kind': w['kind'], 'core': w['core'], 'cts': w['cts']},
    ];
    final roots = qrTierRoots(body, null, empty);
    final notes = [for (final t in qrPrunedTxNotes(body)) for (final n in t) n.cm];
    final leaves = <Uint8List>[
      for (final c in credits) qrClaimLeaf(c['commitment'] as Uint8List, c['amount'] as BigInt),
    ];
    final template = <String, Object>{
      'coreRoot': roots.core,
      'deliveryRoot': roots.delivery,
      'proofRoot': roots.proof,
      'noteRoot': maker.tree.rootWith(notes),
      'claimRoot': maker.claimTree.rootWith(leaves),
      'lockRoot': _lockRoot(height, body),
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
    d.setUint64(100, (parent.timeMs + BigInt.from(stepMs)).toInt(), Endian.little);
    d.setUint32(108, qrBitsAfter(genesis, parent), Endian.little);
    for (final l in ledgers) {
      final got = l.addBlock(height, header, served);
      expect(got.ok || !ruled, isTrue, reason: 'block $height ${got.reason}');
    }
    blocks.add((header: header, served: served));
  }

  // The lock root after `body`. A block no node gives ([ruled] off) may have none: it gets the root of before.
  Uint8List _lockRoot(int height, List<Object?> body) {
    try {
      return maker.locks.rootWith(maker.locks.plan(height, body, maker.keys));
    } on QrError {
      if (ruled) rethrow;
      return maker.locks.rootWith(maker.locks.plan(height, const [], maker.keys));
    }
  }

  void empty(int upTo) {
    while (height < upTo) {
      add();
    }
  }
}

class TestNode implements QrWalletSource, QrWalletSubmitter {
  TestNode(this.chain);
  final TestChain chain;

  /// What the node took and no block holds yet: [mine] puts it in the next block.
  final List<Map<String, Object?>> handed = [];

  /// Everything the node was ever handed, refused or not, in order.
  final List<Map<String, Object?>> asked = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);

  /// When set, the answer to the n-th hand-in (from 0); [answer] for the others.
  QrSubmitAnswer? Function(int n)? answerOf;

  /// When set, the node takes this many hand-ins in a row and from then on asks the wallet to
  /// wait (wallet_submit_rate) [waits] times before each one more it takes, as a node does once
  /// a link's burst is used (sentinel/src/wallet_service.js WALLET_SUBMIT).
  int? burst;
  int waits = 1;
  int _taken = 0, _waited = 0;

  /// When true, a send that spends a note a send the node already holds spends is refused
  /// (mempool_conflict), as a node's mempool refuses it.
  bool conflicts = false;

  /// When set, a read of blocks waits for it: the wallet's link stays busy with that read, as on
  /// a slow link.
  Future<void>? scanGate;

  // The two nullifiers a send's core names, after its magic and its anchor.
  static List<String> _spent(Map<String, Object?> item) {
    final core = item['core'];
    if (item['kind'] != 0 || core is! Uint8List || core.length < 4 + 3 * qrDigestLen) return const [];
    return [_hex(core.sublist(4 + qrDigestLen, 4 + 2 * qrDigestLen)), _hex(core.sublist(4 + 2 * qrDigestLen, 4 + 3 * qrDigestLen))];
  }

  int get tip => chain.height;
  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;

  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, chain.genesis.timeMs);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) chain.blocks[h - 1].header];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    if (scanGate case final gate?) await gate;
    return [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, chain.blocks[h - 1].served, null)];
  }

  // The answer to a hand-in: [answerOf], [conflicts] and [burst] each have their say.
  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    var said = answerOf?.call(asked.length) ?? answer;
    if (said.ok && conflicts) {
      final held = {for (final h in handed) ..._spent(h)};
      if (_spent(item).any(held.contains)) said = const QrSubmitAnswer(false, 'mempool_conflict');
    }
    final most = burst;
    if (said.ok && most != null) {
      if (_taken < most) {
        _taken += 1;
      } else if (_waited < waits) {
        _waited += 1;
        said = const QrSubmitAnswer(false, 'wallet_submit_rate');
      } else {
        _waited = 0;
      }
    }
    // A node takes nothing the next block can not hold.
    if (said.ok) {
      if (chain.refuses(item) case final why?) said = QrSubmitAnswer(false, why);
    }
    asked.add(item);
    if (said.ok) handed.add(item);
    return said;
  }

  /// The next block holds everything the node took, but for what no block can hold any more, or what spends
  /// the same as one taken before it: a node drops that.
  void mine() {
    final had = <String>{};
    final items = <Map<String, Object?>>[];
    for (final item in handed) {
      final tags = testTags(item);
      if (chain.refuses(item) != null || tags.any(had.contains)) continue;
      had.addAll(tags);
      items.add(item);
    }
    chain.add(items: items);
    handed.clear();
  }

  @override
  void close([String reason = 'done']) {}
}

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

({String text, List<Uint8List> cms}) testShares(QrWalletKeys keys, int n, int tag) {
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

/// A chain on which the wallet of `keys` holds one note of each of `notes` (exact units): block
/// 10 credits one share of each (and its claim levy), block 11 lands one claim of each, and the tip
/// is block 25, where an anchor holds them all. `others` read every block too (a payee's ledger).
TestChain testChainWith(QrWalletKeys keys, List<BigInt> notes, {List<QrWalletLedger> others = const [], bool quiet = false}) {
  final file = testShares(keys, notes.length, 0x61);
  final maker = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: testRegtest.reserve, book: testBook)..importMinedShares(file.text);
  final chain = TestChain([maker, ...others], testRegtest.genesis, quiet: quiet);
  chain.empty(9);
  chain.add(credits: [
    for (var i = 0; i < notes.length; i++) {'amount': notes[i] + testLevy, 'commitment': file.cms[i]},
  ]);
  chain.add(items: [
    for (var i = 0; i < notes.length; i++) qrBuildClaim(ledger: maker, fee: testLevy, book: testBook, positions: [i]).wireItem(Uint8List(0)),
  ]);
  chain.empty(25);
  return chain;
}

QrWalletLedger testLedger(QrWalletKeys keys) => QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), reserve: testRegtest.reserve, book: testBook);

QrWalletSync testSync(QrWalletKeys keys) =>
    QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0), book: testBook), genesis: testRegtest.genesis, hash: (_) => null, nowMs: () => testNow);

/// The controller over `sync` and the stand-in node. `saved` is a coin goal as a wallet state
/// holds it; `pick` the wallet's draws; `prove` the prover (testProve when not given).
QrWalletController testController(QrWalletSync sync, TestNode node,
        {Future<void> Function(Map<String, Object?> state)? save,
        Object? saved,
        int Function(int max)? pick,
        int backgroundIdleRounds = qrBackgroundIdleRounds,
        Future<Uint8List> Function(Map<String, Object?> inputs)? prove}) =>
    QrWalletController(
      sync: sync,
      nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
      connect: (_) async => node,
      save: save ?? (_) async {},
      coinGoal: saved,
      pick: pick,
      backgroundIdleRounds: backgroundIdleRounds,
      voteBook: testBook,
      voteProve: prove ?? testProve,
    );

Future<Uint8List> testProve(Map<String, Object?> inputs) async => Uint8List(0);

/// A prover of which the proofs `fails` names (by their number, from 0) can not be built: nothing of those is
/// handed in, so their coins are free at once.
Future<Uint8List> Function(Map<String, Object?> inputs) testProveBut(Set<int> fails) {
  var n = 0;
  return (_) async => fails.contains(n++) ? throw QrError('qr_prover_exit') : Uint8List(0);
}

/// The SHE value of the unspent notes `ledger` holds, anchored or not.
BigInt testHeld(QrWalletLedger ledger) =>
    ledger.notes.where((n) => n.spentAt == null && qrSameBytes(n.asset, qrSheAsset)).fold(BigInt.zero, (s, n) => s + n.value);
