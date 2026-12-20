// C-782: a reward-claim quote is the built body's weight fee, raised by
// mempool fullness. A peer's fee rate does not set it. Floor and cap stay rails.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_levy.dart';

void main() {
  Map<String, dynamic> claimBody() => <String, dynamic>{
        'kind': 'reward-claim',
        'programId': 'shear-reserve-v1',
        'nanos': 5,
        'nullifier': '00',
        'vout': <Map<String, dynamic>>[
          <String, dynamic>{'kind': 'reward-claim'},
        ],
      };

  int rowFee(Map<String, dynamic> quote, String id) {
    final rows = (quote['presets'] as List).cast<Map<String, dynamic>>();
    return rows.firstWhere((row) => row['id'] == id)['fee'] as int;
  }

  test('a claim quote follows the built body and mempool fullness', () {
    final body = claimBody();
    final empty = rewardClaimFeePresets(body: body);
    final emptyFee = rowFee(empty, 'low');
    expect(emptyFee, bindStableWeightFee(Map<String, dynamic>.from(body)));
    expect(rowFee(empty, 'medium'), emptyFee);
    expect(rowFee(empty, 'high'), emptyFee);
    expect(emptyFee, lessThan(kLevyCapNanos));

    final peer = <String, dynamic>{
      'kind': 'send',
      'fee': 80000000,
      'pad': 'x' * 4000,
    };
    final depth = utf8.encode(jsonEncode(peer)).length;
    final full = rewardClaimFeePresets(body: body, mempool: <Map<String, dynamic>>[peer]);
    final priced = bindStableWeightFee(Map<String, dynamic>.from(body), depth: depth);
    expect(priced, greaterThan(emptyFee));
    expect(priced, lessThan(kLevyCapNanos));
    expect(rowFee(full, 'low'), priced);
    expect(rowFee(full, 'medium'), priced);
    expect(rowFee(full, 'high'), priced);
    final peerWeight = utf8.encode(jsonEncode(peer)).length;
    final claimWeight = utf8.encode(jsonEncode(body)).length;
    final peerRate = (80000000 * claimWeight + peerWeight - 1) ~/ peerWeight;
    expect(rowFee(full, 'high'), isNot(peerRate));
    final sent = rewardClaimSendBody(
      to: 'ssa1peer',
      nanos: 5,
      nullifier: '00',
      proof: const <dynamic>[],
      vout: const <dynamic>[],
      mempool: <Map<String, dynamic>>[peer],
    );
    expect((sent['tx'] as Map)['fee'], priced);
  });
}
