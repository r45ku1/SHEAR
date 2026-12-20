// r46b FUX N-4 (VS46-3 sibling): `shear reserve claim` says "stake claim" in
// its text line, but its --json said only 'kind': 'reward-claim'. That value
// is the chain's tx kind (the body the node takes names it), so it stays as
// is; the JSON also carries the words the text says, in 'label', so one CLI
// command has one name for a reader.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';
import 'support/w23_cli_support.dart';

void main() {
  test('the claim --json keeps the chain tx kind and names the stake claim in label, dry run and posted', () async {
    // A matured stake with no reward to prove (the vault rate is 0). The
    // claim's proof needs a full vault period of verified chain, so the CLI's
    // claim post is stood in for, as in w23_cli_reserve_b_test (V4); the CLI's
    // own output after it is what this pins.
    final f = await w23FundedDryBook(matured: true, epochBps: 0);
    debugCliVaultClaim = ({required bool local}) async => (
          tx: ShearTx(id: 'vault-claim-n4', from: '', to: '', units: she('0.001'), kind: 'reward-claim', confirmed: false),
          settled: const <String, int>{},
        );
    addTearDown(() => debugCliVaultClaim = null);
    for (final extra in [
      ['--dry-run'],
      <String>[],
    ]) {
      final r = await f.cli(['reserve', 'claim', '--json', ...extra]);
      final what = 'reserve claim --json ${extra.join(' ')}: code ${r.code}, out ${r.out.trim()}, err ${r.err.trim()}';
      expect(r.code, 0, reason: what);
      final body = jsonDecode(r.out.trim().split('\n').last) as Map<String, dynamic>;
      expect(body['kind'], 'reward-claim', reason: '$what: the chain tx kind stays');
      expect(body['label'], 'stake claim', reason: '$what: the JSON names the claim as the text line does');
    }
  }, timeout: const Timeout(Duration(minutes: 12)));
}
