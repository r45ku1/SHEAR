// R98: what a scan pays, in scalar multiplications, to find (or not find)
// this wallet's admit key on a sealed output. Counted through the real scan
// entry point with debugScalarMults (mulBytes and mulGBytes, with or
// without libsodium), so a change that quietly multiplies the restore cost
// goes red.
//
// Default bases: legacy (mining), receive code 0, change role, lock payout
// role. Kind bytes tried on an unknown output: 3 (send/pool-fee/coinbase,
// pot, hash).
//   per scan:            one admitPub per base                   = 4
//   per foreign vout:    v1 on the 2 public-delta bases x 3 kinds = 6
//                        v2 on all 4 bases x (1 shared + 3 kinds) = 16
//                                                                 = 22
//   one more receive code adds 1 per scan and 3 + 4 = 7 per foreign vout.
// Before R98 the trial was v1 under one base, one admitPub per distinct
// kind label tried (5), with no per-scan cost.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

Uint8List _seed(int b) => Uint8List.fromList(List.filled(32, b));

Map<String, dynamic> _sendTo(String dest, int nanos) {
  final built = sealFlowSpendVouts({
    'spendSeed': _seed(7),
    'destTo': dest,
    'src': encodeDestAddress(Uint8List.fromList(List.filled(20, 1))),
    'vouts': [
      {'address': dest, 'nanos': '$nanos', 'kind': 'send'},
    ],
  });
  // The payment by its dest: the hidden outputs leave in a random order (PA46-3).
  return compactSealedVout(Map<String, dynamic>.from((built['vouts'] as List).firstWhere((o) => (o as Map)['address'] == dest) as Map));
}

String _to(Uint8List base, int tag) => encodeDestAddress(Uint8List.fromList(List.filled(20, tag)), base);

void main() {
  setUp(() {
    debugNativeSealNote = (v, {dest20, kind = 'send'}) => sealCoinbaseNote(v, dest20: dest20, kind: kind);
  });
  tearDown(() => debugNativeSealNote = null);

  final id = createIdentity();
  final seed = hexToBytes(id.seedHex);
  final home = (ShearLedger()..bindIdentity(id)).homeDest(id.address, paymentCode: id.paymentCode);

  /// A fresh-seed restore scan: no saved dests, so every output goes through
  /// the admit trial. Returns the multiplications and the notes found.
  ({int mults, int found}) scan(List<Map<String, dynamic>> vouts, {int? receiveEnd}) {
    debugScalarMults = 0;
    final out = scanSealedVouts({
      'vouts': vouts,
      'dests': <String>[],
      'dest': home,
      'spendSeed': seed,
      if (receiveEnd != null) 'receiveEnd': receiveEnd,
    });
    return (mults: debugScalarMults, found: (out['notes'] as List).length);
  }

  List<Map<String, dynamic>> foreignVouts() =>
      [for (var i = 0; i < 3; i++) _sendTo(_to(admitBaseBytes(_seed(3)), 10 + i), 100 + i)];

  test('a foreign sealed vout costs the scan exactly 22 scalar multiplications, plus 4 per scan', () {
    final foreign = foreignVouts();
    expect(scan(const []).mults, 4);
    final one = scan([foreign[0]]);
    expect(one.found, 0);
    expect(one.mults, 4 + 22);
    final three = scan(foreign);
    expect(three.found, 0);
    expect(three.mults, 4 + 3 * 22);
  });

  test('a receive window of 2 adds exactly one base: 7 per foreign vout and 1 per scan', () {
    final foreign = foreignVouts();
    final one = scan([foreign[0]], receiveEnd: 2);
    expect(one.found, 0);
    expect(one.mults, 5 + 29);
    final three = scan(foreign, receiveEnd: 2);
    expect(three.mults - scan(foreign).mults, 1 + 3 * 7);
  });

  // Found under base k (search order legacy, receive 0, change, lock payout):
  // the v1 phase (6), then 4 per base passed, then 1 shared + 1 kind at the
  // base, then 5 to open the note. The trial's key is used once found.
  test('an owned vout found under each base costs the trial up to that base and one opening, no second trial', () {
    final owned = <String, (Map<String, dynamic>, int)>{
      'legacy': (_sendTo(_to(admitBaseBytes(seed), 20), 500), 4 + 6 + 2 + 5),
      'receive code 0': (_sendTo(silentPay(id.paymentCodeFullAt(0))!.dest, 501), 4 + 6 + 4 + 2 + 5),
      'change role': (_sendTo(_to(admitBaseBytesAt(seed, kAdmitIndexChange), 21), 502), 4 + 6 + 8 + 2 + 5),
      'lock payout role': (_sendTo(_to(admitBaseBytesAt(seed, kAdmitIndexLockPayout), 22), 503), 4 + 6 + 12 + 2 + 5),
    };
    for (final e in owned.entries) {
      final got = scan([e.value.$1]);
      expect(got.found, 1, reason: e.key);
      expect(got.mults, e.value.$2, reason: e.key);
    }
    // Receive code 1 is found only inside a window of 2 (bases legacy,
    // receive 0, receive 1, change, lock payout).
    final r1 = _sendTo(silentPay(id.paymentCodeFullAt(1))!.dest, 504);
    expect(scan([r1]).found, 0);
    final wide = scan([r1], receiveEnd: 2);
    expect(wide.found, 1);
    expect(wide.mults, 5 + 9 + 8 + 2 + 5);
    // A chain-built coinbase row under the legacy base: found by v1 at the
    // first kind, then opened.
    final coin = compactSealedVout(attachAdmitPub(
      sealCoinbaseNote(700, dest20: Uint8List.fromList(List.filled(20, 30)), kind: 'pot'),
      admitBase: pointFrom(admitBaseBytes(seed)),
    ));
    final c = scan([coin]);
    expect(c.found, 1);
    expect(c.mults, 4 + 1 + 4);
  });
}
