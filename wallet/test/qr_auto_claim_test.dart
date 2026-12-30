// Mined credit lands by itself (Owner ruling C-1205): a wallet whose user said it has mined
// picks its shares up from the pool and claims them with no Claim pressed, by the wallet's claim
// rule (qr_claim_rule.dart): a full set of 26 at once, a smaller set once its oldest share has
// waited 1,120 blocks. A wallet whose user did not say so asks no pool and claims nothing. Over
// the shared vector chain (crypto/vectors/qr_wallet_claim.json), with a stand-in node, pool and
// prover, and over blocks the test makes (the claim rule group), with the real ledger.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_claim_panel.dart' show qrClaimFaultLine, kQrClaimTooSmall;
import 'package:shear_wallet/qr/qr_claim_rule.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_share_pickup_box.dart';
import 'package:shear_wallet/qr/qr_share_pickup_flux.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_tree.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

import 'qr_pickup_fakes.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.blocks, this.tip, this.start);
  final List<Map<String, dynamic>> blocks;
  int tip;
  final BigInt start;
  final List<Uint8List> handed = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);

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
    handed.add(qrWireEncode(item));
    return answer;
  }

  @override
  void close([String reason = 'done']) {}
}

/// A wallet at the tip for the claim rule tests: the real ledger, read from blocks the test
/// makes, and the shares of claims on their way kept as QrWalletController keeps them
/// (QrWalletController.handedTxs: held until dropped once the chain collects them, or once no block
/// can hold the claim: [qrLastMinable] of the block it was built on).
class _RuleCtl extends ChangeNotifier implements QrWalletController {
  _RuleCtl(this.sync);
  @override
  final QrWalletSync sync;
  final Map<int, int> onTheWay = {};
  @override
  bool claimsHeld = false;

  void _drop() {
    final held = {for (final s in sync.ledger.claimableShares) s.position};
    onTheWay.removeWhere((p, at) => !held.contains(p) || sync.ledger.height > qrLastMinable(at));
  }

  @override
  BigInt? get claimableLeft {
    _drop();
    var sum = BigInt.zero;
    for (final s in sync.ledger.claimableShares) {
      if (!onTheWay.containsKey(s.position)) sum += s.amount;
    }
    return sum;
  }

  @override
  List<int> get claimNext {
    _drop();
    return [
      for (final s in sync.ledger.claimableShares)
        if (!onTheWay.containsKey(s.position)) s.position,
    ].take(qrClaimSlots).toList();
  }

  /// What QrWalletController.claim does with no shares named, up to the hand-in.
  QrBuiltClaim claimNow(BigInt fee, Uint8List book) {
    _drop();
    final made = qrBuildClaim(ledger: sync.ledger, fee: fee, book: book, exclude: onTheWay.keys.toSet());
    for (final s in made.claimed) {
      onTheWay[s.position] = sync.ledger.height;
    }
    notifyListeners();
    return made;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _ruleHeader(Uint8List bodyRoot) {
  final header = Uint8List(qrHeaderLen);
  ByteData.sublistView(header).setUint32(0, qrHeaderVersion, Endian.little);
  header.setRange(52, 100, bodyRoot);
  return header;
}

// One block with these credits, and these claims landing in it.
void _ruleAdd(QrWalletLedger ledger, {List<Map<String, Object>> credits = const [], List<QrBuiltClaim> landing = const []}) {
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
    'noteRoot': ledger.tree.rootWith([for (final m in landing) m.cm]),
    'claimRoot': ledger.claimTree.rootWith(leaves),
    'lockRoot': QrNoteTree().root(),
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
  final got = ledger.addBlock(ledger.height + 1, _ruleHeader(qrBodyRootFrom(template, qrCoinbaseDigest(coinbase))), served);
  expect(got.ok, isTrue, reason: 'block ${ledger.height + 1} ${got.reason}');
}

String _ruleHex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

// The shares file of `n` shares, read by the wallet: their commitments, oldest first.
List<Uint8List> _ruleShares(QrWalletLedger ledger, int n) {
  final tag = qrClaimKeyTag(qrClaimKeySecret(ledger.keys.sk));
  final out = <Uint8List>[];
  final lines = StringBuffer();
  for (var i = 0; i < n; i++) {
    final secret = Uint8List(32)
      ..[0] = i + 1
      ..[1] = 0x77;
    out.add(qrShareCommit(tag, secret));
    lines.writeln(jsonEncode({'s': _ruleHex(secret), 'commitment': _ruleHex(out.last)}));
  }
  ledger.importMinedShares(lines.toString());
  return out;
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_claim.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = [...(v['blocks'] as List).cast<Map<String, dynamic>>(), ...(v['after'] as List).cast<Map<String, dynamic>>()];
  final before = (v['blocks'] as List).length;
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final book = qrHexBytes(v['book']);
  final one = (v['claims'] as List).cast<Map<String, dynamic>>()[0];
  final fake = qrHexBytes(one['fakeProof']);
  final seed = qrHexBytes(v['seed']);

  Future<Uint8List> prove(Map<String, Object?> inputs) async => fake;

  ({QrWalletController c, _Node node, QrWalletKeys keys}) open({required bool shares}) {
    final node = _Node(blocks, before, genesis.timeMs);
    final keys = QrWalletKeys.fromSeed(seed);
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0));
    if (shares) ledger.importMinedShares(v['sharesText'] as String);
    final ctl = QrWalletController(
      sync: QrWalletSync(ledger: ledger, genesis: genesis, hash: _sha, nowMs: () => BigInt.parse('9000000000000')),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
    );
    return (c: ctl, node: node, keys: keys);
  }

  /// The claims the wallet makes by itself: what the Claim control makes, with no shares named
  /// (the oldest not on their way, up to 26: the set the claim rule has due).
  QrAutoClaim auto(QrWalletController ctl, {int retryBlocks = kQrAutoClaimRetryBlocks, BigInt? levy}) => QrAutoClaim(
        controller: ctl,
        levy: levy ?? BigInt.from(10),
        retryBlocks: retryBlocks,
        claim: () => ctl.claim(fee: BigInt.from(10), book: book, prove: prove),
      );

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'waited 5 s');
  }

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 120));

  /// The node's tip moves on one block at a time, a round of the wallet at each, until the
  /// wallet's Claimable holds a full set of shares (the claim rule has it due): that height.
  /// `each` is told every height before it.
  Future<int> toFullSet(_Node node, QrWalletController ctl, {void Function(int height)? each}) async {
    while (node.tip < blocks.length) {
      node.tip += 1;
      await ctl.round();
      await quiet();
      if (ctl.sync.ledger.claimableShares.length >= qrClaimSlots) return node.tip;
      each?.call(node.tip);
    }
    fail('the vector chain never holds a full set');
  }

  BigInt worth(Iterable<dynamic> shares) => shares.fold(BigInt.zero, (sum, s) => sum + (s.amount as BigInt));

  test('the question, as the first screen, Flux and Closure ask it', () {
    expect(kQrMinedPrompt, 'Has this wallet mined?');
    expect(kQrMinedAbout, contains('asks no pool for shares and claims nothing by itself'));
  });

  test('not said: no claim is made by the wallet itself, even with a full set due', () async {
    final w = open(shares: true);
    final a = auto(w.c);
    await w.c.round();
    expect(w.c.claimable! > BigInt.zero, isTrue, reason: 'control: the vector wallet has Claimable');
    await toFullSet(w.node, w.c);
    expect(w.c.sync.ledger.claimDue(), isNotNull, reason: 'control: by the claim rule a full set is due');
    await w.c.round();
    await quiet();
    expect(w.node.handed, isEmpty);
    expect(a.claims, 0);
    expect(w.c.claimableLeft, w.c.claimable, reason: 'nothing on its way');
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('said: nothing is claimed while the rule waits, the full set is claimed by itself in the block that fills it, and no other', () async {
    final w = open(shares: true);
    final a = auto(w.c)..set(true);
    expect(w.node.handed, isEmpty, reason: 'nothing before the wallet is at the tip');
    await w.c.round();
    await quiet();
    expect(w.c.sync.ledger.claimableShares.length < qrClaimSlots, isTrue, reason: 'control: fewer than a full set at the vector tip');
    expect(w.c.sync.ledger.claimDue(), isNull, reason: 'control: none of them 1,120 blocks old');
    expect(w.node.handed, isEmpty, reason: 'fewer than 26 shares, none old: the rule waits');
    final spendableBefore = w.c.sync.ledger.spendable;
    final at = await toFullSet(w.node, w.c, each: (h) => expect(w.node.handed, isEmpty, reason: 'block $h: no full set yet'));
    expect(w.node.handed.length, 1, reason: 'the full set is claimed in block $at, the block that fills it');
    expect(a.claims, 1);
    // The 26 oldest are on their way. The chain's figures do not move until the chain says so (C-519).
    final oldest = w.c.sync.ledger.claimableShares.take(qrClaimSlots);
    expect(w.c.claimableLeft, w.c.claimable! - worth(oldest));
    expect(w.c.claimable, w.c.sync.ledger.claimable);
    // The rest of the vector chain: the shares left are fewer than 26 and young: no other claim.
    w.node.tip = blocks.length;
    await w.c.round();
    await quiet();
    expect(w.node.handed.length, 1);
    expect(a.claims, 1);
    // The vector chain carries its own claim of the first share (built as the Claim control builds
    // it, qr_claim_build_test.dart): its note is Spendable once the note anchor holds it.
    expect(w.c.sync.ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
    expect(w.c.sync.ledger.spendable > spendableBefore, isTrue);
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('switched off again, nothing more is claimed', () async {
    final w = open(shares: true);
    final a = auto(w.c)
      ..set(true)
      ..set(false);
    await w.c.round();
    await toFullSet(w.node, w.c);
    await quiet();
    expect(w.node.handed, isEmpty);
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('a due set the node refused is not proved again at every change, and while it may land its shares are held', () async {
    final w = open(shares: true);
    w.node.answer = const QrSubmitAnswer(false, 'claim_proof:binding');
    final a = auto(w.c)..set(true);
    await w.c.round();
    final at = await toFullSet(w.node, w.c);
    await until(() => w.node.handed.length == 1);
    for (var i = 0; i < 3; i++) {
      await w.c.round();
      await quiet();
    }
    expect(w.node.handed.length, 1, reason: 'the same claim is not proved again and again');
    expect(a.claims, 0);
    expect(w.c.claimableLeft, BigInt.zero, reason: 'it has left the wallet: its shares are held');
    expect(at + kQrAutoClaimRetryBlocks <= blocks.length, isTrue, reason: 'control: the vector chain is long enough');
    while (w.node.tip < at + kQrAutoClaimRetryBlocks - 1) {
      w.node.tip += 1;
      await w.c.round();
      await quiet();
    }
    expect(w.node.handed.length, 1, reason: 'block ${w.node.tip}');
    w.node.tip += 1;
    await w.c.round();
    await quiet();
    expect(w.node.handed.length, 1, reason: 'it may still land');
    expect(w.c.handedTxs, hasLength(1));
    expect(w.c.claimableLeft, lessThan(w.c.claimable!));
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('a due set that does not exceed the levy of a claim is left where it is', () async {
    final w = open(shares: true);
    await w.c.round();
    await toFullSet(w.node, w.c);
    final set = worth(w.c.sync.ledger.claimDue()!);
    expect(w.c.claimableLeft, set, reason: 'control: the full set is all there is');
    final a = auto(w.c, levy: set)..set(true);
    await w.c.round();
    await quiet();
    expect(w.node.handed, isEmpty, reason: 'a claim worth no more than its levy was made');
    a.dispose();
    final b = auto(w.c, levy: set - BigInt.one)..set(true);
    await until(() => w.node.handed.isNotEmpty);
    b.dispose();
    w.c.dispose();
  }, skip: skip);

  test('a share that comes in after a refused claim does not have the same shares claimed again before the wait is over', () async {
    final lines = [
      for (final line in const LineSplitter().convert(v['sharesText'] as String))
        if (line.trim().isNotEmpty) line,
    ];
    // All but the share at place 27 first: on the vector chain it is credited in the block after
    // the full set of places 1 to 26 (the first share is collected by the vector's own claim).
    const late = 27;
    final w = open(shares: false);
    w.c.sync.ledger.importMinedShares([for (var i = 0; i < lines.length; i++) if (i != late) lines[i]].join('\n'));
    w.node.answer = const QrSubmitAnswer(false, 'claim_proof:binding');
    final a = auto(w.c)..set(true);
    await w.c.round();
    final at = await toFullSet(w.node, w.c);
    await until(() => w.node.handed.length == 1);
    w.node.tip += 1;
    await w.c.round();
    await quiet();
    final before = w.c.claimableLeft!;
    // The late share comes in: Claimable is more than it was, the stuck shares are the same.
    await w.c.importMinedShares(lines.join('\n'));
    await quiet();
    final came = w.c.sync.ledger.claimableShares.where((s) => s.position == late).single;
    expect(came.height, at + 1, reason: 'control: the late share is younger than the stuck set');
    expect(w.c.claimableLeft! > before, isTrue);
    await w.c.round();
    await quiet();
    expect(w.node.handed.length, 1, reason: 'the refused shares were claimed again at once');
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  group('from the pool to Spendable', () {
    const pool = 'https://pool.example';
    const tag = 'rig-01';

    /// The pool's box, holding the vector wallet's shares sealed to its pickup key.
    Future<PickupBox> boxOf(QrWalletKeys keys) async {
      final secrets = [
        for (final line in const LineSplitter().convert(v['sharesText'] as String))
          if (line.trim().isNotEmpty) qrHexBytes((jsonDecode(line) as Map)['s'], 32),
      ];
      final box = PickupBox('00000000000000f0');
      final miner = PickupMiner(qrClaimKeyTag(qrClaimKeySecret(keys.sk)), qrPickupKeys(seed), 1, given: secrets);
      await box.take(miner, secrets.length);
      return box;
    }

    QrSharePickup pickup(QrWalletController ctl, QrWalletKeys keys, PickupBox box) {
      QrPickupCursor? cursor;
      return QrSharePickup(
        keys: keys,
        import: ctl.importMinedShares,
        loadCursor: (_) => cursor,
        saveCursor: (_, at) async => cursor = at,
        fetch: box.fetch,
        every: const Duration(hours: 1),
      );
    }

    test('not said: the pool is never asked, no share comes in and nothing is claimed', () async {
      final w = open(shares: false);
      final box = await boxOf(w.keys);
      final p = pickup(w.c, w.keys, box);
      final a = auto(w.c);
      // The worker tag and the pool are set; the user's yes is not given.
      p.aim(workerTag: tag, poolAddress: pool, consent: false);
      a.set(false);
      await w.c.round();
      await quiet();
      await p.read();
      await w.c.round();
      await quiet();
      expect(box.asked, isEmpty);
      expect(w.c.claimable, BigInt.zero);
      expect(w.node.handed, isEmpty);
      p.dispose();
      a.dispose();
      w.c.dispose();
    }, skip: skip);

    // J3 of the 11.3.3 report: each save writes the whole wallet, and a page of the box took two.
    test('one page of the box is one save, which holds its shares and the place after them', () async {
      final keys = QrWalletKeys.fromSeed(seed);
      Map<String, dynamic>? place;
      final saves = <(int, int?)>[]; // what each save holds: shares, and the place
      final started = Completer<void>(), go = Completer<void>();
      final ctl = QrWalletController(
        sync: QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)),
          genesis: genesis,
          hash: _sha,
          nowMs: () => BigInt.parse('9000000000000'),
        ),
        nodes: () => const [],
        connect: (_) async => throw StateError('not dialled'),
        save: (_) async {},
        saveText: (text) async {
          final state = text.decode();
          saves.add((((state['ledger'] as Map)['shares'] as List).length, place?['next'] as int?));
          if (!started.isCompleted) started.complete();
          await go.future;
        },
      );
      final box = await boxOf(keys);
      final p = QrSharePickup(
        keys: keys,
        import: ctl.importMinedShares,
        importPage: (text, name, at) => ctl.importMinedShares(text, withSave: () => place = {'name': name, ...at.toJson()}),
        loadCursor: (_) => QrPickupCursor.fromJson(place),
        saveCursor: (name, at) async {
          place = {'name': name, ...at.toJson()};
          await ctl.saveState();
        },
        fetch: box.fetch,
        every: const Duration(hours: 1),
      );
      p.aim(workerTag: tag, poolAddress: pool, consent: true);
      await started.future;
      expect(p.picked, 0, reason: 'not said to be picked up before the save has them');
      go.complete();
      await until(() => p.picked > 0);
      await ctl.savesLanded();
      expect(saves, [(p.picked, p.picked)], reason: 'one save, with both');
      // Nothing new: the place does not move and nothing is saved.
      await p.read();
      await ctl.savesLanded();
      expect(saves, hasLength(1));
      p.dispose();
      ctl.dispose();
    }, skip: skip);

    test('the place does not go into a save that was begun before the shares came', () async {
      final keys = QrWalletKeys.fromSeed(seed);
      var placed = false;
      final saves = <(int, bool)>[];
      final gates = <Completer<void>>[];
      final ctl = QrWalletController(
        sync: QrWalletSync(
          ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)),
          genesis: genesis,
          hash: _sha,
          nowMs: () => BigInt.parse('9000000000000'),
        ),
        nodes: () => const [],
        connect: (_) async => throw StateError('not dialled'),
        save: (_) async {},
        saveText: (text) async {
          final before = placed;
          final state = text.decode();
          saves.add((((state['ledger'] as Map)['shares'] as List).length, before));
          await (gates..add(Completer<void>())).last.future;
        },
      );
      unawaited(ctl.saveState());
      final came = ctl.importMinedShares(v['sharesText'] as String, withSave: () => placed = true);
      await until(() => gates.length == 1);
      expect(saves, [(0, false)]);
      expect(placed, isFalse);
      gates.first.complete();
      await until(() => gates.length == 2);
      expect(saves.last.$1, greaterThan(0));
      expect(saves.last.$2, isTrue);
      gates.last.complete();
      await came;
      ctl.dispose();
    }, skip: skip);

    test('said: the shares are picked up, and the full set is claimed by itself in the block that fills it, with no file brought in and no Claim pressed', () async {
      final w = open(shares: false);
      final box = await boxOf(w.keys);
      final p = pickup(w.c, w.keys, box);
      final a = auto(w.c);
      await w.c.round();
      expect(w.c.claimable, BigInt.zero, reason: 'the wallet holds no share yet');
      p.aim(workerTag: tag, poolAddress: pool, consent: true);
      a.set(true);
      await until(() => (w.c.claimable ?? BigInt.zero) > BigInt.zero);
      expect(box.asked.first.toString(), '$pool/api/miner/$tag/receipts?after=0');
      await quiet();
      expect(w.node.handed, isEmpty, reason: 'fewer than 26 shares, none old: the rule waits');
      await toFullSet(w.node, w.c);
      await until(() => w.node.handed.length == 1);
      w.node.tip = blocks.length;
      await w.c.round();
      await quiet();
      expect(w.node.handed.length, 1);
      expect(w.c.sync.ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
      p.dispose();
      a.dispose();
      w.c.dispose();
    }, skip: skip);
  });

  group('the claim rule: what the wallet claims by itself', () {
    final fee = BigInt.from(10);

    ({_RuleCtl c, List<Uint8List> cms, List<QrBuiltClaim> made, QrAutoClaim a}) wallet(int n, {BigInt? levy, int seed = 31, bool Function(int)? refuse}) {
      final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = seed);
      final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 1));
      final ctl = _RuleCtl(QrWalletSync(ledger: ledger, genesis: genesis, hash: _sha, nowMs: () => BigInt.parse('9000000000000')));
      final cms = _ruleShares(ledger, n);
      final made = <QrBuiltClaim>[];
      var asked = 0;
      final a = QrAutoClaim(
        controller: ctl,
        levy: levy ?? fee,
        claim: () async {
          asked += 1;
          final built = ctl.claimNow(fee, book);
          if (refuse != null && refuse(asked)) {
            // The node refused it: its shares are free again (QrWalletController.claim).
            for (final s in built.claimed) {
              ctl.onTheWay.remove(s.position);
            }
            throw QrError('qr_claim_refused:anchor_unknown');
          }
          made.add(built);
        },
      )..set(true);
      return (c: ctl, cms: cms, made: made, a: a);
    }

    // Let the wallet's own work run to its end.
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    // A block, then the wallet's change as a round of the controller makes it.
    Future<void> block(_RuleCtl c, {List<Map<String, Object>> credits = const [], List<QrBuiltClaim> landing = const []}) async {
      _ruleAdd(c.sync.ledger, credits: credits, landing: landing);
      c.notifyListeners();
      await settle();
    }

    // Empty blocks up to `height`.
    Future<void> upTo(_RuleCtl c, int height) async {
      while (c.sync.ledger.height < height) {
        _ruleAdd(c.sync.ledger);
        c.notifyListeners();
      }
      await settle();
    }

    List<int> positions(QrBuiltClaim m) => [for (final s in m.claimed) s.position];

    test('25 shares, the oldest younger than the cap: nothing is claimed by itself', () async {
      final w = wallet(25);
      for (var i = 0; i < 25; i++) {
        await block(w.c, credits: [
          {'amount': 100, 'commitment': w.cms[i]},
        ]);
      }
      expect(w.c.claimableLeft, BigInt.from(2500), reason: 'control: every share is Claimable');
      expect(w.made, isEmpty, reason: 'a set of fewer than 26 is claimed once its oldest has waited the cap');
      // The oldest was credited in block 1: one block short of the cap.
      await upTo(w.c, 1 + qrClaimAgeCapBlocks - 1);
      expect(w.made, isEmpty);
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

    test('25 shares whose oldest has waited 1,120 blocks are claimed by themselves, all of them, once', () async {
      final w = wallet(25);
      for (var i = 0; i < 25; i++) {
        await block(w.c, credits: [
          {'amount': 100, 'commitment': w.cms[i]},
        ]);
      }
      await upTo(w.c, 1 + qrClaimAgeCapBlocks);
      expect(w.made.length, 1);
      expect(positions(w.made.single), [for (var i = 0; i < 25; i++) i]);
      expect(w.made.single.value, BigInt.from(2500) - fee);
      await block(w.c);
      expect(w.made.length, 1, reason: 'shares on their way are not claimed twice');
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

    test('26 shares: one claim at once, in the block that credits the 26th, of the 26 oldest', () async {
      final w = wallet(26);
      for (var i = 0; i < 13; i++) {
        await block(w.c, credits: [
          {'amount': 100 + 2 * i, 'commitment': w.cms[2 * i]},
          {'amount': 7, 'commitment': Uint8List(48)..[0] = 0xee..[1] = i},
          {'amount': 101 + 2 * i, 'commitment': w.cms[2 * i + 1]},
        ]);
        if (i < 12) expect(w.made, isEmpty, reason: '${2 * i + 2} shares');
      }
      expect(w.made.length, 1);
      expect(positions(w.made.single), [for (var i = 0; i < 13; i++) ...[3 * i, 3 * i + 2]]);
      expect(qrHexOf(w.made.single.anchor), qrHexOf(w.c.sync.ledger.claimTree.root()), reason: 'under the root the crediting block left');
      await block(w.c);
      expect(w.made.length, 1);
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

    test('60 shares: 26 and 26 are claimed at once, one claim after the other, and the last 8 wait for their cap', () async {
      final w = wallet(60);
      for (var b = 0; b < 3; b++) {
        await block(w.c, credits: [
          for (var i = 20 * b; i < 20 * b + 20; i++) {'amount': 100, 'commitment': w.cms[i]},
        ]);
        if (b < 1) expect(w.made, isEmpty);
      }
      expect(w.made.length, 2, reason: 'two full sets, one after the other');
      expect(positions(w.made[0]), [for (var i = 0; i < 26; i++) i], reason: 'the 26 oldest first');
      expect(positions(w.made[1]), [for (var i = 26; i < 52; i++) i]);
      expect(w.c.claimableLeft, BigInt.from(800), reason: 'the 8 left, the 52 on their way not counted');
      // Both claims land in block 4: their shares are collected.
      await block(w.c, landing: List.of(w.made));
      expect(w.c.sync.ledger.claimable, BigInt.from(800));
      expect(w.made.length, 2);
      // The 8 were credited in block 3.
      await upTo(w.c, 3 + qrClaimAgeCapBlocks - 1);
      expect(w.made.length, 2, reason: 'fewer than 26 wait for the cap');
      await upTo(w.c, 3 + qrClaimAgeCapBlocks);
      expect(w.made.length, 3);
      expect(positions(w.made[2]), [for (var i = 52; i < 60; i++) i]);
      final all = [for (final m in w.made) ...positions(m)];
      expect(all.toSet().length, all.length, reason: 'no share is claimed twice');
      expect(all.length, 60);
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

    test('a due set the node refuses is claimed again after the wait, so nothing stays Claimable', () async {
      final w = wallet(26, refuse: (n) => n == 1);
      await block(w.c, credits: [
        for (var i = 0; i < 26; i++) {'amount': 100, 'commitment': w.cms[i]},
      ]);
      expect(w.made, isEmpty, reason: 'the first was refused');
      expect(w.c.claimableLeft, BigInt.from(2600), reason: 'its shares are free again');
      await upTo(w.c, 1 + kQrAutoClaimRetryBlocks - 1);
      expect(w.made, isEmpty, reason: 'the same claim is not proved again at once');
      await upTo(w.c, 1 + kQrAutoClaimRetryBlocks);
      expect(w.made.length, 1);
      expect(positions(w.made.single), [for (var i = 0; i < 26; i++) i]);
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

    test('a due set worth no more than the levy is not claimed by itself; the Claim control says the credit is smaller than the levy', () async {
      // Five shares of 2 units: 10 units, the levy.
      final w = wallet(5, levy: fee);
      await block(w.c, credits: [
        for (var i = 0; i < 5; i++) {'amount': 2, 'commitment': w.cms[i]},
      ]);
      await upTo(w.c, 1 + qrClaimAgeCapBlocks + 5);
      expect(w.c.sync.ledger.claimDue(), isNotNull, reason: 'control: by the claim rule it is due');
      expect(w.made, isEmpty, reason: 'a claim the levy takes all of is not made');
      expect(w.c.claimableLeft, BigInt.from(10), reason: 'it stays Claimable, shown as it is');
      String? reason;
      try {
        w.c.claimNow(fee, book);
      } on QrError catch (e) {
        reason = e.reason;
      }
      expect(reason, 'qr_claim_funds');
      expect(qrClaimFaultLine(reason!), kQrClaimTooSmall);
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

    test('the Claim control still claims 3 fresh shares at once, while the rule would wait', () async {
      final w = wallet(3);
      await upTo(w.c, 12);
      await block(w.c, credits: [
        for (var i = 0; i < 3; i++) {'amount': 100, 'commitment': w.cms[i]},
      ]);
      expect(w.made, isEmpty, reason: 'nothing is due by the rule');
      // The Claim control: QrWalletController.claim, no rule asked.
      final m = w.c.claimNow(fee, book);
      expect(positions(m), [0, 1, 2]);
      expect(qrHexOf(m.anchor), qrHexOf(w.c.sync.ledger.claimTree.root()));
      await block(w.c);
      expect(w.made, isEmpty, reason: 'shares on their way are not claimed by itself');
      w.a.dispose();
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
  });
}
