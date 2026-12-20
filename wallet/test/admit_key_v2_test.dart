// R98 (PE-17): an output's admit key must not reveal the wallet's admit base.
// A wallet-built output is keyed P = B + delta2·G, delta2 from the blind
// wrap's shared point, and each receive code, the change role and the lock
// payout role has its own base. Chain-built outputs keep the public delta.
// JS: crypto/admit_key_v2.test.js.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_vault_reward.dart';

Uint8List _seed(int b) => Uint8List.fromList(List.filled(32, b));

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// The base a chain reader recovers with the public delta: P - delta1·G.
String _publicBase(Map<String, dynamic> note) =>
    _hex(pointBytes(subEl(pointFrom(note['admitPub'] as Uint8List), mulG(admitDelta(note)))));

Map<String, dynamic> _sendTo(String dest, int nanos, {String? src}) {
  final from = src ?? encodeDestAddress(Uint8List.fromList(List.filled(20, 1)));
  final built = sealFlowSpendVouts({
    'spendSeed': _seed(7),
    'destTo': dest,
    'src': from,
    'vouts': [
      {'address': dest, 'nanos': '$nanos', 'kind': 'send'},
    ],
  });
  // The payment by its dest: the hidden outputs leave in a random order (PA46-3).
  return compactSealedVout(Map<String, dynamic>.from((built['vouts'] as List).firstWhere((o) => (o as Map)['address'] == dest) as Map));
}

/// The lock payout base the wallet hands its claim prover.
Uint8List _lockPayoutBase(ShearIdentity id) {
  final seed = hexToBytes(id.seedHex);
  final leaf = Uint8List.fromList(List<int>.generate(64, (i) => (i * 7 + 3) & 0xff));
  final ledger = ShearLedger()..bindIdentity(id);
  final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
  ledger.rememberNodeChain(bodies: [
    {'height': kVaultPeriodBlocks, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
  ]);
  ledger.rememberNote(<String, dynamic>{
    'kind': 'lock',
    'note': leaf,
    'scalar': vaultLockOwnerBytes(seed, 0),
    'blind': vaultLockBlindBytes(seed, 0, 314159265358, kReserveEpochMs),
    'commit': Uint8List.fromList(List<int>.generate(32, (i) => 200 - i)),
    'height': kVaultPeriodBlocks,
    'unlock': consensusUnlockPeriod(0),
    'amount': 314159265358,
    'epochs': <int>[0],
  });
  ledger.noteLiveHeight(kVaultPeriodBlocks + 40);
  ledger.settleTo(kVaultPeriodBlocks + 40);
  final plan = vaultClaimPlan(ledger, seed: seed, dest: dest)!;
  final input = vaultClaimProveInput(ledger, plan, seed: seed, bps: ShearReserve().epochBps, magic: ledger.bookMagic);
  return input['admitBase'] as Uint8List;
}

void main() {
  setUp(() {
    debugNativeSealNote = (v, {dest20, kind = 'send'}) => sealCoinbaseNote(v, dest20: dest20, kind: kind);
  });
  tearDown(() => debugNativeSealNote = null);

  test('a send output sealed by sealFlowSpendVouts does not reveal its dest base under the public delta', () {
    final receiver = _seed(9);
    final base = admitBaseBytes(receiver);
    final to = encodeDestAddress(Uint8List.fromList(List.filled(20, 2)), base);
    final out = _sendTo(to, 1500000000);
    expect(_publicBase(out), isNot(_hex(base)), reason: 'P - delta1·G is the dest base');
    expect(openNoteAmount(out, admitBaseScalar(receiver))?['v'], BigInt.from(1500000000));
  });

  test('receive codes 0 and 1, the change dest and the lock payout carry pairwise different bases', () {
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final ledger = ShearLedger()..bindIdentity(id);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final receive = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    final change = ledger.allocateChangeDest(id.address, from: home, paymentCode: id.paymentCode);
    final bases = <String, String>{
      'receive code 0': _hex(decodePaymentCode(id.paymentCodeFullAt(0))!['admitBase']!),
      'receive code 1': _hex(decodePaymentCode(id.paymentCodeFullAt(1))!['admitBase']!),
      'change dest': _hex(admitBaseFromAddress(change)!),
      'lock payout': _hex(_lockPayoutBase(id)),
      'mining base': _hex(admitBaseBytes(seed)),
    };
    expect(bases.values.toSet().length, bases.length, reason: '$bases');
    expect(id.paymentCodeFull, id.paymentCodeFullAt(0), reason: 'the published receive code is code 0');
    expect(_hex(admitBaseFromAddress(receive)!), bases['receive code 0'], reason: 'the receive dest is paid under code 0');
    for (final j in [0, 1]) {
      expect(_hex(admitBaseBytesAt(seed, j)), bases['receive code $j']);
    }
    expect(_hex(admitBaseBytesAt(seed, kAdmitIndexChange)), bases['change dest']);
    expect(_hex(admitBaseBytesAt(seed, kAdmitIndexLockPayout)), bases['lock payout']);
  });

  test('a send to receive code 0 is found by a fresh-seed restore and by the live scan, and spends under the x it derives', () {
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final pay = silentPay(id.paymentCodeFull)!;
    final base = admitBaseFromAddress(pay.dest)!;
    final posted = _sendTo(pay.dest, 2500);
    expect(_publicBase(posted), isNot(_hex(base)), reason: 'the output is keyed with the secret delta');
    // A fresh-seed restore knows only what the seed derives (its home dest);
    // the live scan also holds the receive dest.
    final home = (ShearLedger()..bindIdentity(id)).homeDest(id.address, paymentCode: id.paymentCode);
    for (final dests in [<String>[], <String>[pay.dest]]) {
      final scan = scanSealedVouts({'vouts': [posted], 'dests': dests, 'dest': home, 'spendSeed': seed});
      final notes = (scan['notes'] as List).cast<Map<String, dynamic>>();
      expect(notes, hasLength(1), reason: dests.isEmpty ? 'fresh-seed restore' : 'live scan');
      final note = notes.single;
      expect(note['verifiedNanos'], '2500');
      final x = ownAdmitScalar(seed, note);
      expect(x, isNotNull);
      expect(_hex(admitPubBytes(x!)), _hex(posted['admitPub'] as Uint8List));
      expect(noteIsFs1Leaf(note['admitPub'] as Uint8List, note['commit'] as Uint8List), isTrue);
      final other = pointBytes(mulG(scalarFromInt(7)));
      expect(fluxsetIndexOf([other, posted['admitPub'] as Uint8List], seed, note), 1);
      expect(spendTagHexOf(seed, note), _hex(spendTagBytes(x)));
    }
    // Another wallet's seed finds nothing.
    final stranger = scanSealedVouts({'vouts': [posted], 'dests': <String>[], 'dest': home, 'spendSeed': _seed(3)});
    expect(stranger['notes'], isEmpty);
  });

  test('a send to receive code 1 reproduces under the x the payee derives with the index window past 1', () {
    final id = createIdentity();
    final seed = hexToBytes(id.seedHex);
    final pay = silentPay(id.paymentCodeFullAt(1))!;
    final posted = _sendTo(pay.dest, 700);
    expect(_publicBase(posted), isNot(_hex(admitBaseFromAddress(pay.dest)!)), reason: 'secret delta');
    final x = ownAdmitScalar(seed, posted, receiveEnd: 2);
    expect(x, isNotNull);
    expect(_hex(admitPubBytes(x!)), _hex(posted['admitPub'] as Uint8List));
    expect(ownAdmitScalar(seed, posted, receiveEnd: 1), isNull, reason: 'index 1 is outside a window of one');
  });

  test('a coinbase row keyed to a mine base keeps the public delta', () {
    final seed = _seed(4);
    final base = admitBaseBytes(seed);
    final row = attachAdmitPub(sealCoinbaseNote(1000, dest20: Uint8List.fromList(List.filled(20, 3)), kind: 'hash'),
        admitBase: pointFrom(base));
    expect(_publicBase(row), _hex(base));
    expect(_hex(admitPubBytes(admitScalarFromSeed(seed, row))), _hex(row['admitPub'] as Uint8List));
    expect(_hex(admitPubBytes(ownAdmitScalar(seed, row)!)), _hex(row['admitPub'] as Uint8List));
  });
}
