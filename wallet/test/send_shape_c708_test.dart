// C-708 (owner design GO, 7 Dec 2026): every Flow send has 3 hidden outputs
// plus the one public-zero decoy (consensus: node send_shape). The wallet's
// one sealer, sealFlowSpendVouts, fills the hidden outputs a send does not use
// with hidden zeros to a throwaway one-time dest: the same fields as any hidden
// output, never this wallet's coin, never the recipient's.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_ristretto.dart' show pointBytes, pointFrom;

Uint8List _seed(int b) => Uint8List.fromList(List.filled(32, b));

void main() {
  final sender = _seed(7);
  final receiver = _seed(9);
  final src = encodeDestAddress(Uint8List.fromList(List.filled(20, 1)), admitBaseBytes(sender));
  final change = encodeDestAddress(Uint8List.fromList(List.filled(20, 4)), admitBaseBytes(sender));
  final to = encodeDestAddress(Uint8List.fromList(List.filled(20, 2)), admitBaseBytes(receiver));

  setUp(() {
    debugNativeSealNote = (v, {dest20, kind = 'send'}) => sealCoinbaseNote(v, dest20: dest20, kind: kind);
  });
  tearDown(() => debugNativeSealNote = null);

  Map<String, dynamic> seal(List<Map<String, dynamic>> vouts) => sealFlowSpendVouts({
        'spendSeed': sender,
        'destTo': to,
        'src': src,
        'changeDest': change,
        'vouts': vouts,
      });

  test('the send shape is named: 3 hidden outputs plus the decoy', () {
    expect(kFlowSendHiddenOutputs, 3);
    expect(kFlowSendOutputs, 4);
  });

  for (final shape in [
    'pay only',
    'pay and change',
  ]) {
    test('$shape: sealed as 3 hidden outputs, then the decoy', () {
      final spec = <Map<String, dynamic>>[
        {'address': to, 'nanos': '1500', 'kind': 'send'},
        if (shape == 'pay and change') {'address': change, 'nanos': '250', 'kind': 'send'},
        {'kind': 'dummy', 'nanos': 0},
      ];
      final built = seal(spec);
      final vouts = [for (final o in built['vouts'] as List) Map<String, dynamic>.from(o as Map)];
      expect(vouts.length, kFlowSendOutputs);
      expect(vouts.last['kind'], 'dummy');
      expect(vouts.where((o) => o['kind'] == 'dummy').length, 1);
      final hidden = vouts.where((o) => o['kind'] != 'dummy').toList();
      expect(hidden.length, kFlowSendHiddenOutputs);
      final used = spec.length - 1;
      final posted = [for (final o in hidden) compactSealedVout(o)];
      final keys = posted.first.keys.toSet();
      for (final o in posted) {
        expect(o.keys.toSet(), keys, reason: 'a filler has the fields of any hidden output');
        expect(o['kind'], 'send');
        expect(o['amtCt'], isA<Uint8List>());
        expect(o.containsKey('nanos'), isFalse);
      }
      // Found by address: the hidden outputs leave in a random order (PA46-3).
      final pay = hidden.singleWhere((o) => o['address'] == to);
      final own = hidden.where((o) => o['address'] == change).toList();
      expect(own.length, shape == 'pay and change' ? 1 : 0);
      final fillers = hidden.where((o) => o['address'] != to && o['address'] != change).toList();
      expect(fillers.length, kFlowSendHiddenOutputs - used);
      for (final o in fillers) {
        final addr = o['address'] as String;
        expect(addr, isNot(anyOf(to, src, change)));
        expect(openNoteAmount(compactSealedVout(o), admitBaseScalar(sender)), isNull,
            reason: 'a filler is never this wallet\'s coin');
        expect(openNoteAmount(compactSealedVout(o), admitBaseScalar(receiver)), isNull,
            reason: 'nor the recipient\'s');
      }
      // The recipient still opens the payment, the wallet its change.
      expect(openNoteAmount(compactSealedVout(pay), admitBaseScalar(receiver))?['v'], BigInt.from(1500));
      if (shape == 'pay and change') {
        expect(openNoteAmount(compactSealedVout(own.single), admitBaseScalar(sender))?['v'], BigInt.from(250));
      }
      final leaves = built['fs1Leaf'] as List;
      expect(leaves.length, vouts.length);
      // Round 46 (PA46-1, PA46-2; R98): no hidden output, filler included, is
      // keyed under the public delta. An observer who guesses a base (the
      // sender's, the recipient's, any output's own dest) and takes
      // P - delta·G must never confirm it, or a filler is told from a payment
      // and change is tied to the sender.
      final bases = <String, Uint8List>{
        'sender': admitBaseBytes(sender),
        'recipient': admitBaseBytes(receiver),
        for (final o in hidden) 'own dest of ${o['address']}': admitBaseFromAddress(o['address'] as String)!,
      };
      for (final (i, o) in hidden.indexed) {
        for (final b in bases.entries) {
          expect(o['admitPub'], isNot(pointBytes(admitPubFromBase(pointFrom(b.value), o))),
              reason: 'hidden output $i (${fillers.contains(o) ? 'filler' : 'used'}) is keyed to the ${b.key} base under the public delta');
        }
      }
    });
  }

  // Round 46 (PA46-3): the payment always left first, then the change, then
  // the fillers, so an observer read which output is the payment from its
  // place alone. The hidden outputs now leave in a random order; the decoy
  // stays last. Over 40 seals a fixed place happens with chance 3·(1/3)^40.
  test('the payment\'s place among the hidden outputs is not fixed', () {
    final places = <int>{};
    final changePlaces = <int>{};
    for (var k = 0; k < 40; k++) {
      final built = seal([
        {'address': to, 'nanos': '1500', 'kind': 'send'},
        {'address': change, 'nanos': '250', 'kind': 'send'},
        {'kind': 'dummy', 'nanos': 0},
      ]);
      final vouts = [for (final o in built['vouts'] as List) Map<String, dynamic>.from(o as Map)];
      expect(vouts.last['kind'], 'dummy', reason: 'the decoy stays last');
      places.add(vouts.indexWhere((o) => o['address'] == to));
      changePlaces.add(vouts.indexWhere((o) => o['address'] == change));
      final leaves = built['fs1Leaf'] as List;
      for (final (i, o) in vouts.indexed) {
        final filler = o['kind'] != 'dummy' && o['address'] != to && o['address'] != change;
        expect(leaves[i] == null, o['kind'] == 'dummy' || filler,
            reason: 'the leaf answers move with their outputs: only the decoy and fillers have none');
      }
    }
    expect(places.length, greaterThan(1), reason: 'the payment always left at place ${places.first}');
    expect(changePlaces.length, greaterThan(1), reason: 'the change always left at place ${changePlaces.first}');
  });

  test('the levy estimate prices the 4-output send as the chain weighs it', () {
    expect(estimateSendLevyUnits(inputs: 1), estimateSendLevyUnits(inputs: 1, outputs: kFlowSendOutputs));
    // The node weighs each output's revived bytes (about 52 KB each), so a
    // 3+1 send is above the floor at any input count. crypto/send_levy_quote
    // .test.js checks these quotes against the node's own levyNeed. Every
    // send carries the memo slot, so the quotes count it.
    const quoted = {1: 143, 2: 144, 4: 148, 8: 154};
    for (final e in quoted.entries) {
      expect(estimateSendLevyUnits(inputs: e.key), e.value, reason: '${e.key} inputs');
      expect(estimateSendLevyUnits(inputs: e.key) > kLevyFloorUnits, isTrue);
    }
    // The posted-body hex budget counts all 4 outputs.
    expect(measuredInputCap(), measuredInputCap(outputs: kFlowSendOutputs));
  });
}
