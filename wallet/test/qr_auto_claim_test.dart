// Mined credit lands by itself (Owner ruling C-1205): a wallet whose user said it has mined
// picks its shares up from the pool and claims them with no Claim pressed, and the credit is in
// Spendable once the chain confirms the claim. A wallet whose user did not say so asks no pool
// and claims nothing. Over the shared vector chain (crypto/vectors/qr_wallet_claim.json), with a
// stand-in node, pool and prover: what reaches the node is the vector's wire item, byte for byte.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_auto_claim.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_share_pickup.dart';
import 'package:shear_wallet/qr/qr_share_pickup_box.dart';
import 'package:shear_wallet/qr/qr_share_pickup_flux.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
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
  final seal = one['seal'] as Map<String, dynamic>;
  final random = QrClaimRandom(blind: qrHexBytes(one['blind']), seal: QrSealRandom(qrHexBytes(seal['eph']), qrHexBytes(seal['m']), qrHexBytes(seal['salt'])));
  final seed = qrHexBytes(v['seed']);
  final claimableAtFirst = BigInt.parse(v['claimable'] as String);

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

  /// The claims the wallet makes by itself: the first is the vector's own (its share, levy and
  /// random values), so the block that follows on the vector chain carries it.
  QrAutoClaim auto(QrWalletController ctl, {int retryBlocks = kQrAutoClaimRetryBlocks, BigInt? levy}) {
    var n = 0;
    return QrAutoClaim(
      controller: ctl,
      levy: levy ?? BigInt.from(10),
      retryBlocks: retryBlocks,
      claim: () async {
        n += 1;
        if (n == 1) {
          await ctl.claim(fee: BigInt.parse(one['fee'] as String), book: book, prove: prove, positions: (one['positions'] as List).cast<int>(), random: random);
        } else {
          await ctl.claim(fee: BigInt.from(10), book: book, prove: prove);
        }
      },
    );
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'waited 5 s');
  }

  Future<void> quiet() => Future<void>.delayed(const Duration(milliseconds: 120));

  test('the question, as the first screen, Flux and Closure ask it', () {
    expect(kQrMinedPrompt, 'Has this wallet mined?');
    expect(kQrMinedAbout, contains('asks no pool for shares and claims nothing by itself'));
  });

  test('not said: Claimable stays where it is and no claim is made by the wallet itself', () async {
    final w = open(shares: true);
    final a = auto(w.c);
    await w.c.round();
    expect(w.c.claimable, claimableAtFirst);
    await quiet();
    await w.c.round();
    await quiet();
    expect(w.node.handed, isEmpty);
    expect(a.claims, 0);
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('said: what is Claimable is claimed with no Claim pressed, and it is in Spendable once the chain has the claim', () async {
    final w = open(shares: true);
    final a = auto(w.c)..set(true);
    expect(w.node.handed, isEmpty, reason: 'nothing before the wallet is at the tip');
    await w.c.round();
    // The vector's own claim first, then the rest of the shares in a second claim, and no third.
    await until(() => w.node.handed.length == 2);
    expect(qrHexOf(w.node.handed.first), one['item']);
    await quiet();
    expect(w.node.handed.length, 2);
    expect(a.claims, 2);
    // The chain's figures do not move until the chain says so (C-519).
    expect(w.c.claimable, claimableAtFirst);
    expect(w.c.claimableLeft, BigInt.zero);
    final spendableBefore = w.c.sync.ledger.spendable;
    // The block with the first claim comes: its credit is the wallet's coin.
    w.node.tip = blocks.length;
    await w.c.round();
    expect(w.c.sync.ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
    expect(w.c.sync.ledger.spendable > spendableBefore, isTrue);
    expect(w.c.claimable, BigInt.parse(v['afterClaimable'] as String));
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('switched off again, nothing more is claimed', () async {
    final w = open(shares: true);
    final a = auto(w.c)
      ..set(true)
      ..set(false);
    await w.c.round();
    await quiet();
    expect(w.node.handed, isEmpty);
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('a claim the node refused is not made again at every change, only once Claimable has changed', () async {
    final w = open(shares: true);
    w.node.answer = const QrSubmitAnswer(false, 'claim_proof:binding');
    final a = auto(w.c)..set(true);
    await w.c.round();
    await until(() => w.node.handed.length == 1);
    for (var i = 0; i < 3; i++) {
      await w.c.round();
      await quiet();
    }
    expect(w.node.handed.length, 1, reason: 'the same claim is not proved again and again');
    expect(a.claims, 0);
    expect(w.c.claimableLeft, claimableAtFirst, reason: 'the shares of a refused claim are free again');
    // With no wait between tries it is asked again at the next change.
    final b = auto(w.c, retryBlocks: 0)..set(true);
    await until(() => w.node.handed.length >= 2);
    b.dispose();
    a.dispose();
    w.c.dispose();
  }, skip: skip);

  test('Claimable that does not exceed the levy of a claim is left where it is', () async {
    final w = open(shares: true);
    final a = auto(w.c, levy: claimableAtFirst)..set(true);
    await w.c.round();
    await quiet();
    expect(w.node.handed, isEmpty, reason: 'a claim worth no more than its levy was made');
    a.dispose();
    final b = auto(w.c, levy: claimableAtFirst - BigInt.one)..set(true);
    await until(() => w.node.handed.isNotEmpty);
    b.dispose();
    w.c.dispose();
  }, skip: skip);

  test('a share that comes in after a refused claim does not have the same shares claimed again before the wait is over', () async {
    final lines = [
      for (final line in const LineSplitter().convert(v['sharesText'] as String))
        if (line.trim().isNotEmpty) line,
    ];
    final w = open(shares: false);
    // All but the first share first.
    w.c.sync.ledger.importMinedShares(lines.sublist(1).join('\n'));
    w.node.answer = const QrSubmitAnswer(false, 'claim_proof:binding');
    var made = 0;
    final a = QrAutoClaim(
      controller: w.c,
      levy: BigInt.from(10),
      claim: () async {
        made += 1;
        await w.c.claim(fee: BigInt.from(10), book: book, prove: prove);
      },
    )..set(true);
    await w.c.round();
    await until(() => made == 1);
    await quiet();
    final before = w.c.claimableLeft!;
    // The first share comes in: Claimable is more than it was, the stuck shares are the same.
    await w.c.importMinedShares(lines.join('\n'));
    await quiet();
    expect(w.c.claimableLeft! > before, isTrue);
    await w.c.round();
    await quiet();
    expect(made, 1, reason: 'the refused shares were claimed again at once');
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

    test('said: the shares are picked up, claimed and in Spendable, with no file brought in and no Claim pressed', () async {
      final w = open(shares: false);
      final box = await boxOf(w.keys);
      final p = pickup(w.c, w.keys, box);
      final a = auto(w.c);
      await w.c.round();
      expect(w.c.claimable, BigInt.zero, reason: 'the wallet holds no share yet');
      p.aim(workerTag: tag, poolAddress: pool, consent: true);
      a.set(true);
      await until(() => w.node.handed.length == 2);
      expect(box.asked.first.toString(), '$pool/api/miner/$tag/receipts?after=0');
      expect(qrHexOf(w.node.handed.first), one['item']);
      expect(w.c.claimable, claimableAtFirst);
      w.node.tip = blocks.length;
      await w.c.round();
      expect(w.c.sync.ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
      p.dispose();
      a.dispose();
      w.c.dispose();
    }, skip: skip);
  });
}
