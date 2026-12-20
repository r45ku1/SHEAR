// A real builder's post is what the guard sees. The sealed send states
// maxLevy as its fee, same value and same runtime type, and the guard
// accepts that post. Lock and withdraw do not state maxLevy: the node
// refuses that key on a lock (body_key_kind).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart';
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_request_guard.dart';

Uint8List _seed(int b) => Uint8List.fromList(List.filled(32, b));

String? _posted(Map<String, dynamic> body) {
  return requestRefusal(
    method: 'POST',
    uri: Uri.parse('http://127.0.0.1:8088/api/wallet/send'),
    host: HostClass.ownLocal,
    identifiers: const [],
    remoteWarningSeen: true,
    body: jsonEncode(body),
  );
}

void main() {
  final sender = _seed(7);
  final receiver = _seed(9);
  final src = encodeDestAddress(Uint8List.fromList(List.filled(20, 1)));
  final to = encodeDestAddress(Uint8List.fromList(List.filled(20, 2)), admitBaseBytes(receiver));

  setUp(() {
    debugNativeSealNote = (v, {dest20, kind = 'send'}) => sealCoinbaseNote(v, dest20: dest20, kind: kind);
  });
  tearDown(() => debugNativeSealNote = null);

  List<Map<String, dynamic>> seal() {
    final built = sealFlowSpendVouts({
      'spendSeed': sender,
      'destTo': to,
      'src': src,
      'vouts': [
        {'address': to, 'nanos': '1500000000', 'kind': 'send'},
        {'address': src, 'nanos': '250', 'kind': 'change'},
      ],
    });
    return [for (final o in built['vouts'] as List) compactSealedVout(Map<String, dynamic>.from(o as Map))];
  }

  test('a sealed send the wallet builds is posted, and its levy ceiling is its fee', () {
    const fee = 1;
    final body = walletSendBody(
      from: src,
      to: to,
      nanosWire: '1500000000',
      change: src,
      open: 'deadbeef',
      paintedOwedNanos: 3,
      sig: 'aa',
      spendPub: 'bb',
      vin: const [{'commit': 'cc'}],
      vout: seal(),
      admitProof: const {'p': 1},
      fee: fee,
    );
    expect(body['fee'], fee);
    expect(body['maxLevy'], fee);
    expect(body['maxLevy'].runtimeType, body['fee'].runtimeType);
    expect(_posted(body), isNull);
  });
}
