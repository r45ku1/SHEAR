import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';

import 'support/she.dart';

/// W14 (Supply P2-3, WH P3-3, CA P3-7): consensus refuses a non-coinbase
/// pool-withdraw (custodial_pull), so a pool pull can never land. The wallet
/// posts none, the CLI offers none, and a height-less pull row an older
/// session file carries counts toward no figure (Unconfirmed, owed toward
/// pi, Pending, Shearview).

Future<({String store, String pw})> _wallet() async {
  final dir = await Directory.systemTemp.createTemp('shear-w14-');
  addTearDown(() => dir.delete(recursive: true));
  final store = '${dir.path}/w.shewall';
  final pw = File('${dir.path}/pw')..writeAsStringSync('w14-cli-password');
  final err = StringBuffer();
  expect(
    await runShearCli(['create', '--store', store, '--password-file', pw.path],
        stdout: StringBuffer(), stderr: err, env: const {}),
    0,
    reason: '$err',
  );
  return (store: store, pw: pw.path);
}

void main() {
  test('W14: a height-less pool pull row from an old session counts toward no figure', () {
    final id = createIdentity();
    final ledger = ShearLedger()..bindIdentity(id);
    final dest = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.settleTo(20);
    ledger.replaceFromBackup(
      address: dest,
      pendingNanos: BigInt.zero,
      txs: [
        ShearTx(id: 'pull-1', from: 'pool', to: dest, units: she('5'), kind: 'pool-withdraw', confirmed: false),
      ],
    );
    ledger.mergeChainTx(
      ShearTx(id: 'pull-2', from: 'pool', to: dest, units: she('3'), kind: 'pool-withdraw', confirmed: false),
    );
    expect(ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.owedTowardPiNanos(id.address, paymentCode: id.paymentCode), BigInt.zero);
    expect(ledger.pendingTxs(id.address).where((t) => t.kind == 'pool-withdraw'), isEmpty);
    expect(ledger.shearviewTxs(id.address).where((t) => t.kind == 'pool-withdraw'), isEmpty);
    expect(ledger.transactions.where((t) => t.kind == 'pool-withdraw'), isEmpty);
  });

  test('W14: the CLI offers no pool pull: sign pull is refused in plain words, dry run included, and help does not name it', () async {
    final w = await _wallet();
    for (final dry in [true, false]) {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runShearCli(
        ['sign', 'pull', '--dest', 'ssa1x', '--amount', '1', '--store', w.store, '--password-file', w.pw,
          if (dry) '--dry-run'],
        stdout: out,
        stderr: err,
        env: const {},
      );
      expect(code, isNot(0), reason: 'dry: $dry');
      expect(out.toString(), isNot(contains('sig')), reason: 'no signature is made');
      expect(out.toString(), isNot(contains('pool-withdraw')));
    }
    final help = StringBuffer();
    await runShearCli(['sign', '--help'], stdout: help, stderr: StringBuffer(), env: const {});
    expect(help.toString(), isNot(contains('pull')));
    expect(help.toString(), isNot(contains('pool-withdraw')));
  });

  test('W14: no wallet code builds or posts a pool pull', () {
    final lib = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .map((f) => f.readAsStringSync())
        .join('\n');
    for (final gone in ['pullPool(', 'signPendingPull(', 'poolWithdraw(', "_post('/api/pool/withdraw'", '_pullFailReason', '_showPoolWithdrawError', 'fetchPendingPull(']) {
      expect(lib.contains(gone), isFalse, reason: gone);
    }
  });

  test('W43: the root help and the CLI-to-tab map offer no pool pull', () async {
    final help = StringBuffer();
    expect(await runShearCli(['help'], stdout: help, stderr: StringBuffer(), env: const {}), 0);
    final signLine = help.toString().split('\n').firstWhere((l) => l.trimLeft().startsWith('sign '));
    expect(signLine, isNot(contains('pull')));
    expect(help.toString(), isNot(contains('pool-pull')));
    expect(kCliGuiCoverage['sign'], isNot(contains('pull')));
    // X12 (FUX P3-5): the Examples block and the sign error offer no pull.
    expect(help.toString(), isNot(contains('sign pull')));
    final err = StringBuffer();
    expect(await runShearCli(['sign', 'bogus'], stdout: StringBuffer(), stderr: err, env: const {}), 2);
    expect(err.toString(), contains('sign subcommand: flow | vote | lock'));
    expect(err.toString(), isNot(contains('pull')));
  });
}
