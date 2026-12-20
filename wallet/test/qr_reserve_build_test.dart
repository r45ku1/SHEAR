// A lock transaction and the three things a lock can do (vote, claim, withdraw) as the wallet
// builds them (order C-1141), against the shared vector made with the chain's builder kit
// (crypto/vectors/qr_wallet_lock.mjs). The wallet reads the vector's chain to each stage and,
// with the vector's fixed random values, its builders must make the same core, ciphertexts,
// digest, prover input file and wire item, byte for byte.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_note_seal.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

Uint8List _b(Object? h) => qrHexBytes(h);

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
  final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
  final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
  final book = _b(v['book']);

  QrWalletLedger readTo(int height, {QrWalletLedger? onto}) {
    final ledger = onto ?? QrWalletLedger(keys: QrWalletKeys.fromSeed(_b(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    for (var h = ledger.height + 1; h <= height; h++) {
      expect(ledger.addBlock(h, _b(blocks[h - 1]['header']), qrWireDecode(_b(blocks[h - 1]['served']))).reason, isNull, reason: 'block $h');
    }
    return ledger;
  }

  QrSealRandom seal(Map<String, dynamic> b) {
    final x = b['seal'] as Map<String, dynamic>;
    return QrSealRandom(_b(x['eph']), _b(x['m']), _b(x['salt']));
  }

  QrBuiltLock lock(QrWalletLedger ledger, Map<String, dynamic> b, {int? locks, int? unit, List<int>? positions}) => qrBuildLock(
        ledger: ledger,
        locks: locks ?? b['locks'] as int,
        unit: unit ?? b['unit'] as int,
        fee: BigInt.parse(b['fee'] as String),
        book: book,
        positions: positions ?? (b['positions'] as List).cast<int>(),
        random: QrLockRandom(changeBlind: _b(b['changeBlind']), seal: seal(b), filler: _b(b['filler'])),
      );

  QrBuiltReserve act(QrWalletLedger ledger, Map<String, dynamic> b, {String? mode, bool? second, Object? input = #vector, BigInt? fee}) => qrBuildReserve(
        ledger: ledger,
        mode: mode ?? b['mode'] as String,
        lock: b['lock'] as int,
        input: input == #vector ? b['input'] as int? : input as int?,
        choice: b['choice'] as String?,
        second: second ?? b['second'] as bool,
        fee: fee ?? BigInt.parse(b['fee'] as String),
        book: book,
        random: QrReserveRandom(outBlind: _b(b['outBlind']), seal: seal(b)),
      );

  String refusal(void Function() f) {
    try {
      f();
    } on QrError catch (e) {
      return e.reason;
    }
    return 'built';
  }

  for (var i = 0; i < stages.length; i++) {
    for (final b in (stages[i]['builds'] as List).cast<Map<String, dynamic>>()) {
      test('${b['name']}: the wallet builds the bytes the chain\'s builder builds', () {
        final ledger = readTo(stages[i]['height'] as int);
        if (b['kind'] == 'lock') {
          final made = lock(ledger, b);
          expect(qrHexOf(made.core), b['core']);
          expect([for (final c in made.cts) qrHexOf(c)], b['cts']);
          expect(qrHexOf(made.digest), b['digest']);
          expect(made.change, BigInt.parse(b['change'] as String));
          expect(jsonDecode(jsonEncode(made.circuit)), b['circuit']);
          expect(qrHexOf(made.item(_b(b['fakeProof']))), b['item']);
          expect(made.spent.map((n) => n.position), b['positions']);
        } else {
          final made = act(ledger, b);
          expect(qrHexOf(made.core), b['core']);
          expect(qrHexOf(made.ct), b['ct']);
          expect(qrHexOf(made.digest), b['digest']);
          expect(made.mint, BigInt.parse(b['mint'] as String));
          expect(made.value, BigInt.parse(b['value'] as String));
          expect(jsonDecode(jsonEncode(made.circuit)), b['circuit']);
          expect(qrHexOf(made.item(_b(b['fakeProof']))), b['item']);
          expect(made.lock.position, b['lock']);
        }
      }, skip: skip);
    }
  }

  test('a lock transaction that cannot be made is refused before anything is built', () {
    final ledger = readTo(stages[0]['height'] as int);
    final b = (stages[0]['builds'] as List).cast<Map<String, dynamic>>()[0];
    expect(refusal(() => lock(ledger, b, locks: 0)), 'qr_lock_count');
    expect(refusal(() => lock(ledger, b, locks: 17)), 'qr_lock_count');
    expect(refusal(() => lock(ledger, b, unit: 2)), 'qr_lock_unit');
    // Four locks of pi SHE and the levy are more than the first coin.
    expect(refusal(() => lock(ledger, b, locks: 4)), 'qr_lock_funds');
    expect(refusal(() => lock(ledger, b, positions: [999])), 'qr_lock_note');
    // The wallet picks the coins itself when none is named, and draws its own random values.
    final own = qrBuildLock(ledger: ledger, locks: 1, unit: 1, fee: BigInt.from(100), book: book);
    expect(own.spent.length, 1);
    expect(own.cts.every((c) => c.length == qrDeliveryCtBytes), isTrue);
    expect(qrHexOf(own.cts[1]), isNot(b['filler']));
  }, skip: skip);

  test('an action its lock cannot take yet, or cannot pay for, is refused with its reason', () {
    final votes = (stages[1]['builds'] as List).cast<Map<String, dynamic>>();
    final voteA = votes[0], voteB = votes[1], claimC = votes[2];
    // The locks are under an anchor, and the first period they are held for has not ended.
    final early = readTo(80);
    expect(early.locks.live.length, 3);
    expect(refusal(() => act(early, claimC)), 'qr_reserve_early');
    expect(refusal(() => act(early, claimC, mode: 'withdraw')), 'qr_reserve_locked');
    final ledger = readTo(stages[1]['height'] as int, onto: early);
    // A lock of pi SHE has one tag on a ballot; the second is the larger lock's alone.
    expect(refusal(() => act(ledger, voteA, second: true)), 'qr_reserve_tag');
    // A vote mints nothing: with no note in, nothing pays its levy.
    expect(refusal(() => act(ledger, voteA, input: null)), 'qr_reserve_funds');
    expect(refusal(() => act(ledger, voteB, input: 999)), 'qr_reserve_note');
    expect(refusal(() => act(ledger, {...voteA, 'lock': 999})), 'qr_reserve_lock');
    expect(refusal(() => act(ledger, {...voteA, 'choice': 'maybe'})), 'qr_reserve_choice');
    expect(refusal(() => act(ledger, claimC, mode: 'unlock')), 'qr_reserve_mode');
    // The levy of a claim is paid from what it mints: one period's return is not 1 SHE.
    expect(refusal(() => act(ledger, claimC, fee: BigInt.parse('100000000000'))), 'qr_reserve_funds');
    // Once the epoch has ended and the next waits, no vote is taken.
    final late = readTo(stages[2]['height'] as int, onto: ledger);
    final any = late.locks.live.first;
    expect(refusal(() => act(late, {...voteA, 'lock': any.position, 'input': null})), 'qr_reserve_waiting');
  }, skip: skip);

  test('a lock made before the last anchor is not acted on until an anchor holds it', () {
    // The block that holds the lock transactions, and no anchor after it yet.
    final ledger = readTo(stages[0]['height'] as int);
    while (ledger.locks.size == 0) {
      readTo(ledger.height + 1, onto: ledger);
    }
    final mine = ledger.locks.live.first;
    final claimC = (stages[1]['builds'] as List).cast<Map<String, dynamic>>()[2];
    expect(refusal(() => act(ledger, {...claimC, 'lock': mine.position})), 'qr_reserve_unanchored');
  }, skip: skip);
}
