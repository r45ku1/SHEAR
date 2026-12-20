// Sending from the open wallet (order C-1141): the wallet builds the send from its own notes, has
// it proved, and hands it to the node it follows. Over the shared vector chain
// (crypto/vectors/qr_wallet_spend.json), with a stand-in node and a stand-in prover: what reaches
// the node is the vector's wire item, byte for byte.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_header_check.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_privacy_vpn_billing.dart' show QrVpnOpening, qrVpnOpeningOf;
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart';
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _sha(Uint8List header) => Uint8List.fromList(c.sha256.convert(header).bytes);

class _Node implements QrWalletSource, QrWalletSubmitter {
  _Node(this.blocks, this.tip, this.start);
  final List<Map<String, dynamic>> blocks;
  int tip;
  final BigInt start;
  final List<Uint8List> handed = [];
  QrSubmitAnswer answer = const QrSubmitAnswer(true, null);
  bool reading = false;
  bool overlapped = false;

  int _end(int from) => from + qrWalletRange - 1 < tip ? from + qrWalletRange - 1 : tip;
  @override
  Future<QrWalletStatus> hello() async => QrWalletStatus(tip, qrWalletRange, start);
  @override
  Future<List<Uint8List>> headers(int from) async => [for (var h = from; h <= _end(from); h++) qrHexBytes(blocks[h - 1]['header'])];
  @override
  Future<List<QrWalletBlock>> scan(int from) async {
    reading = true;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    reading = false;
    return [for (var h = from; h <= _end(from); h++) QrWalletBlock(h, qrWireDecode(qrHexBytes(blocks[h - 1]['served'])), null)];
  }

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (reading) overlapped = true;
    handed.add(qrWireEncode(item));
    return answer;
  }

  @override
  void close([String reason = 'done']) {}
}

class _Wire implements QrWalletTransport {
  final _in = StreamController<Uint8List>();
  final List<Uint8List> sent = [];
  @override
  Stream<Uint8List> get frames => _in.stream;
  @override
  void send(Uint8List frame) => sent.add(frame);
  @override
  void close(String reason) => _in.close();
  void say(Object? v) => _in.add(qrWireEncode(v));
}

void main() {
  test('the client hands in one item and reads ok, or the reason, and nothing else', () async {
    final item = <String, Object?>{'kind': 0, 'core': Uint8List(252), 'cts': [Uint8List(3), Uint8List(3)], 'proof': Uint8List(9)};
    final wire = _Wire();
    final s = QrWalletSession(wire);
    final first = s.submit(item);
    expect(qrHexOf(wire.sent.single), qrHexOf(qrWireEncode({'t': 8, 'item': item})));
    wire.say({'t': 9, 'ok': true});
    expect((await first).ok, isTrue);
    final second = s.submit(item);
    wire.say({'t': 9, 'ok': false, 'reason': Uint8List.fromList('spend_proof:binding'.codeUnits)});
    final r = await second;
    expect([r.ok, r.reason], [false, 'spend_proof:binding']);
    for (final bad in <Object?>[
      {'t': 9, 'ok': false},
      {'t': 9, 'ok': true, 'reason': Uint8List.fromList('x'.codeUnits)},
      {'t': 9, 'ok': false, 'reason': Uint8List(0)},
      {'t': 9, 'ok': false, 'reason': Uint8List.fromList(List.filled(97, 0x61))},
      {'t': 9, 'ok': false, 'reason': Uint8List.fromList([0x61, 0x0a])},
      {'t': 9, 'ok': 1},
      {'t': 2, 'ok': true},
    ]) {
      final w = _Wire();
      final f = QrWalletSession(w).submit(item);
      w.say(bad);
      await expectLater(f, throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_wallet_answer')), reason: '$bad');
    }
  });

  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_spend.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = [...(v['blocks'] as List).cast<Map<String, dynamic>>(), ...(v['after'] as List).cast<Map<String, dynamic>>()];
  final before = (v['blocks'] as List).length;
  final spends = (v['spends'] as List).cast<Map<String, dynamic>>();
  final coins = (v['coins'] as List).cast<Map<String, dynamic>>();
  final g = v['genesis'] as Map<String, dynamic>;
  final genesis = QrChainPoint(id: qrHexBytes(g['id']), height: g['height'] as int, bits: g['bits'] as int, timeMs: BigInt.parse(g['timeMs'] as String));
  final book = qrHexBytes(v['book']);
  final t = v['to'] as Map<String, dynamic>;
  final to = QrPayCode(addr: qrHexBytes(t['addr']), d: qrHexBytes(t['d']), xPublic: qrHexBytes(t['xPublic']), hqcPublic: qrHexBytes(t['hqcPublic']));
  final one = spends[0];
  final fake = qrHexBytes(one['fakeProof']);
  final random = QrSpendRandom(
    blinds: [for (final x in one['blinds'] as List) qrHexBytes(x)],
    seals: [for (final x in (one['seals'] as List).cast<Map<String, dynamic>>()) QrSealRandom(qrHexBytes(x['eph']), qrHexBytes(x['m']), qrHexBytes(x['salt']))],
  );
  final amount = BigInt.parse(one['amount'] as String);
  final fee = BigInt.parse(one['fee'] as String);

  ({QrWalletController c, _Node node}) open() {
    final keys = QrWalletKeys.fromSeed(qrHexBytes(v['seed']));
    final node = _Node(blocks, before, genesis.timeMs);
    final ctl = QrWalletController(
      sync: QrWalletSync(ledger: QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0)), genesis: genesis, hash: _sha, nowMs: () => BigInt.parse('9000000000000')),
      nodes: () => [const QrNodeAddress('seed-a', 30604)],
      connect: (_) async => node,
      save: (_) async {},
    );
    return (c: ctl, node: node);
  }

  var proved = 0;
  Future<Uint8List> prove(Map<String, Object?> inputs) async {
    proved += 1;
    return fake;
  }

  Future<String> refusal(Future<Object?> f) async {
    try {
      await f;
    } on QrError catch (e) {
      return e.reason;
    }
    return 'sent';
  }

  test('a send at the tip is built, proved and handed to the node: the node gets the vector\'s item', () async {
    final w = open();
    await w.c.round();
    expect(w.c.phase, QrWalletPhase.atTip);
    // The screen is told while the send is still being proved: Spendable has already moved.
    var told = 0;
    BigInt? seenWhileProving;
    w.c.addListener(() => told += 1);
    final made = await w.c.send(
      to: to,
      amount: amount,
      fee: fee,
      book: book,
      prove: (inputs) {
        expect(told, 1, reason: 'told once the notes are held, before the proof');
        seenWhileProving = w.c.spendable;
        return prove(inputs);
      },
      random: random,
    );
    expect(seenWhileProving, BigInt.parse(coins[1]['value'] as String));
    expect(qrHexOf(w.node.handed.single), one['item']);
    expect(made.spent.single.position, coins[0]['position']);
    // Spendable is strictly what a send can use now (Technical Paper section 9; Owner ruling
    // C-1223 P8): the coin of a send on its way is out of it at once. The chain's own sum does
    // not move until the chain says so.
    final both = BigInt.parse(coins[0]['value'] as String) + BigInt.parse(coins[1]['value'] as String);
    expect(w.c.sync.ledger.spendable, both);
    expect(w.c.spendable, BigInt.parse(coins[1]['value'] as String));
    // The coin of a send on its way is not used again: the next send takes the other coin, and
    // a third has none left, as Spendable says.
    final next = await w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove);
    expect(next.spent.single.position, coins[1]['position']);
    expect(w.c.spendable, BigInt.zero);
    expect(await refusal(w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove)), 'qr_spend_funds');
    expect(w.node.handed.length, 2);
    expect(w.c.sync.ledger.spendable, both);
    // The block with the first send comes: its coin is spent, its change is the wallet's.
    w.node.tip = blocks.length;
    await w.c.round();
    expect(w.c.sync.ledger.notes.firstWhere((n) => n.position == coins[0]['position']).spentAt, isNotNull);
    expect(w.c.sync.ledger.spendable, BigInt.parse(v['afterSpendable'] as String));
    // The second send is still on its way: its coin stays out of Spendable.
    expect(w.c.spendable, BigInt.parse(v['afterSpendable'] as String) - BigInt.parse(coins[1]['value'] as String));
    w.c.dispose();
  }, skip: skip);

  test('a send the node refuses is told with the node\'s reason, and its coin is free again', () async {
    final w = open();
    await w.c.round();
    final all = w.c.spendable;
    w.node.answer = const QrSubmitAnswer(false, 'spend_proof:binding');
    expect(await refusal(w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove)), 'qr_send_refused:spend_proof:binding');
    expect(w.c.spendable, all, reason: 'a refused send holds nothing back');
    var told = 0;
    w.c.addListener(() => told += 1);
    expect(await refusal(w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove)), 'qr_send_refused:spend_proof:binding');
    expect(told, 2, reason: 'told when the notes are held and again when they are freed');
    w.node.answer = const QrSubmitAnswer(true, null);
    final again = await w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove);
    expect(again.spent.single.position, coins[0]['position']);
    w.c.dispose();
  }, skip: skip);

  test('no send before the wallet is at the tip, and a failed proof hands nothing in', () async {
    final w = open();
    proved = 0;
    expect(await refusal(w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove)), 'qr_send_not_at_tip');
    expect(proved, 0);
    await w.c.round();
    expect(await refusal(w.c.send(to: to, amount: amount, fee: fee, book: book, prove: (_) async => throw QrError('qr_prover_failed'))), 'qr_prover_failed');
    expect(w.node.handed, isEmpty);
    final after = await w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove);
    expect(after.spent.single.position, coins[0]['position'], reason: 'the coin of the failed send is free');
    w.c.dispose();
  }, skip: skip);

  test('beforeHandIn sees the proved send before the node does; if it throws, nothing is handed in', () async {
    final w = open();
    await w.c.round();
    final all = w.c.spendable;
    final seen = <int>[];
    expect(
      await refusal(w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove, beforeHandIn: (made) async {
        seen.add(w.node.handed.length);
        throw QrError('qr_vpn_not_now');
      })),
      'qr_vpn_not_now',
    );
    expect(seen, [0]);
    expect(w.node.handed, isEmpty);
    expect(w.c.spendable, all, reason: 'its coin is free again');
    QrBuiltSpend? before;
    final made = await w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove, beforeHandIn: (m) async {
      before = m;
      expect(w.node.handed, isEmpty);
    });
    expect(before, same(made));
    expect(w.node.handed, hasLength(1));
    w.c.dispose();
  }, skip: skip);

  test('the Privacy VPN opening is read from the send as built, and must recompute its first commitment', () async {
    final w = open();
    await w.c.round();
    QrVpnOpening? got;
    await w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove, beforeHandIn: (made) async {
      got = qrVpnOpeningOf(made, to.addr); // throws unless rho[0], outputs[0].r and its value give cms[0]
      expect(() => qrVpnOpeningOf(made, Uint8List(48)), throwsA(isA<QrError>()), reason: 'not the payee\'s note');
    });
    expect(got!.value, amount);
    expect(got!.rho, matches(RegExp(r'^[0-9a-f]{96}$')));
    expect(got!.r, matches(RegExp(r'^[0-9a-f]{64}$')));
    w.c.dispose();
  }, skip: skip);

  test('a send waits for a read in flight: the node is never asked two things at once', () async {
    final w = open();
    await w.c.round();
    w.node.tip = blocks.length;
    final reading = w.c.round();
    final sending = w.c.send(to: to, amount: amount, fee: fee, book: book, prove: prove);
    await Future.wait([reading, sending]);
    expect(w.node.overlapped, isFalse);
    expect(w.node.handed.length, 1);
    w.c.dispose();
  }, skip: skip);
}
