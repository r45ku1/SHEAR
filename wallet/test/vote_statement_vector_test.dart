// The leaf-vote statement is one byte string on the node and in the wallet
// (crypto/vault_reward_fs1.js voteStatement). 415791ab0 bound the posting
// party (from, payer) and the root epoch into the node's statement, an absent
// field as one zero byte; the wallet's prover kept the older bytes, so the
// node refused every wallet leaf vote as unsigned (r46f WH46f-1). The node
// pins its bytes in crypto/vote_statement.vector
// (crypto/vote_statement_vector.test.js); the wallet must build the same.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_vault_reward.dart';

String _hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('the wallet leaf-vote statement is the node vector', () {
    final vector = File('../crypto/vote_statement.vector').readAsStringSync().trim();
    final got = leafVoteStatement(
      root: Uint8List(32)..fillRange(0, 32, 0x11),
      epoch: 3,
      proposalId: Uint8List(32)..fillRange(0, 32, 0x22),
      choice: 1,
      seq: 2,
      magic: 'shear-regtest',
      dest: Uint8List(20)..fillRange(0, 20, 0x33),
    );
    expect(_hex(got), vector);
  });

  test('absent party and root epoch are one zero byte each; posted ones are framed', () {
    expect(votePartyBytes(null), [0]);
    expect(votePartyBytes(''), [0]);
    expect(votePartyBytes('ab'), [1, 2, 0, 0x61, 0x62]);
    expect(voteRootEpochBytes(null), [0]);
    expect(voteRootEpochBytes(1), [1, 1, 0, 0, 0, 0, 0, 0, 0]);
  });
}
