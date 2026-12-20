import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_admit_ffi.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart';

// A solo mining pot is public, but the scan still drops it unless the range
// proof verifies. The node seals that proof with the admit addon. The wallet
// has to keep the opened pot once its own verifier accepts the same proof.
void main() {
  test('a compact mining pot stays spendable after the range gate', () {
    final seed = Uint8List(32)..[31] = 7;
    final id = createIdentity(seed);
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.miningDest(id.address, paymentCode: id.paymentCode);
    expect(dest, isNotNull);
    expect(AdmitNative.tryLoad(), isNotNull, reason: 'range verifier library');
    final d20 = hash20FromAddress(dest!)!;
    final base = pointFrom(admitBaseFromAddress(dest)!);
    const pot = 100000000000;
    var row = nativeSealNote(pot, dest20: d20, kind: 'pot');
    row = attachAdmitPub(row, admitBase: base);
    row.remove('r');
    row['height'] = 1;
    final proof = row['rangeProof'];
    expect(proof, isA<Uint8List>());
    expect((proof as Uint8List).isNotEmpty, isTrue);
    final scanned = scanSealedVouts({
      'vouts': [row],
      'dests': [dest],
      'dest': dest,
      'spendSeed': ledger.spendSeed,
    });
    final notes = (scanned['notes'] as List).cast<Map>();
    expect(notes, hasLength(1), reason: 'the mining dest pot is this wallet note');
    expect(scanned['unopenedProofs'], 0);
    expect(notes.single['verified'], isTrue);
    expect('${notes.single['verifiedNanos']}', '$pot');
    expect(
      spendableNote(
        {
          ...notes.single,
          'bodyProven': true,
        },
        tip: 40,
        requireBodyProof: true,
      ),
      isTrue,
    );
  });
}
