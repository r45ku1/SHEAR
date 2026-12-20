// PE-87 / PE-72 (owner ruling 21 Nov): in the Reserve, "interest" is the
// locked return, an interest claim is a stake claim, and a Reserve reward is
// the locked return. No interest, earn(ings), yield, APR, annual rate,
// staking rate, savings or investment. The text never says how the Reserve
// rate is set beyond: set automatically by the protocol inside every node
// before each epoch; no operator, developer or vote can enter, set or change
// it; fixed for the epoch. PE-72: nothing is paid at epoch end; the locked
// return is claimed per period with a stake claim.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_eip712.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show consensusUnlockPeriod, vaultLockBlindBytes, vaultLockLeafBytes, vaultLockOwnerBytes;

import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

/// Words the ruling keeps out of Reserve text. Mining keeps "reward".
final _forbidden = <RegExp>[
  RegExp(r'\binterest\b', caseSensitive: false),
  RegExp(r'\bearn(s|ed|ing|ings)?\b', caseSensitive: false),
  RegExp(r'\byield\b', caseSensitive: false),
  RegExp(r'\bAPR\b', caseSensitive: false),
  RegExp(r'annual rate', caseSensitive: false),
  RegExp(r'staking rate', caseSensitive: false),
  RegExp(r'\bsavings\b', caseSensitive: false),
  RegExp(r'\binvestment\b', caseSensitive: false),
  RegExp(r'\bpays?\b[^.]*\bon locked SHE', caseSensitive: false),
  RegExp(r'\brewards?\b', caseSensitive: false),
  RegExp(r'issuance rate', caseSensitive: false),
  RegExp(r'paid at epoch end', caseSensitive: false),
];

List<String> _hits(String text) => [
      for (final re in _forbidden)
        if (re.hasMatch(text)) re.pattern,
    ];

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Future<void> _until(WidgetTester tester, bool Function() ok, String why, {int tries = 160}) async {
  for (var i = 0; i < tries && !ok(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
  expect(ok(), isTrue, reason: why);
}

/// The wallet open on the Vortex tab with one mined pi lock and a stake
/// claim due (the claim_mark shape), epoch read and open.
Future<ShearLedger> _openReserve(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final dir = Directory.systemTemp.createTempSync('pe87-words-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final session = ShearSession(store: File('${dir.path}/session.json'));
  await tester.runAsync(() async {
    await session.loadOrCreate();
    await session.setPassword('test-pass-1');
    session.answerPublicNode();
    await session.persist();
  });
  final id = session.identity!;
  final seed = hexToBytes(id.seedHex);
  final pool = SealedNotePool();
  final ledger = ShearLedger(pool: pool)..bindIdentity(id);
  pool.follow = ledger;
  ledger.spendSeed = seed;
  final owner = vaultLockOwnerBytes(seed, 0);
  final blind = vaultLockBlindBytes(seed, 0, kPiSheNanos, kReserveEpochMs);
  final unlock = consensusUnlockPeriod(0);
  final leaf = vaultLockLeafBytes(kPiSheNanos, owner, blind, unlock);
  ledger.rememberNodeChain(bodies: [
    {'height': 38, 'txs': [{'kind': 'lock', 'vaultLockNote': _hex(leaf)}]},
  ]);
  ledger.rememberNote(<String, dynamic>{
    'kind': 'lock',
    'note': leaf,
    'scalar': owner,
    'blind': blind,
    'commit': Uint8List.fromList(List<int>.generate(32, (i) => 150 - i)),
    'height': 38,
    'unlock': unlock,
    'amount': kPiSheNanos,
    // The portal figures count it, so the rate and projection lines show.
    'nanos': kPiSheNanos,
    'epochs': <int>[1],
  });
  const tip = kVaultPeriodBlocks + 40;
  ledger.noteLiveHeight(tip);
  ledger.settleTo(tip);
  final dest = vaultDest(id.address, viewKey: id.viewKey)!;
  final now = DateTime.now().millisecondsSinceEpoch;
  final reserve = ShearReserve();
  reserve.applyRemotePortal(dest, {
    'chainEpoch': 1,
    'chainEpochStartMs': now - 60000,
    'accrued': 0,
    'projected': 0,
    'staked': 0,
    'idle': 0,
    'elapsedMs': 60000,
  });
  ownPortalFigures(reserve, ledger, dest);
  await tester.pumpWidget(ShearWalletApp(
    session: session,
    ledger: ledger,
    reserve: reserve,
    startUnlocked: true,
    skipPoolSync: false,
  ));
  await tester.pump();
  await _until(tester, () => find.byType(NavigationBar).evaluate().isNotEmpty, 'no wallet');
  await tester.tap(find.text('Vortex'));
  await tester.pump();
  await tester.pump();
  return ledger;
}

/// Every text on the Reserve view (the Vortex tab's Reserve panels).
List<String> _reserveTexts(WidgetTester tester) {
  final root = find.byKey(const Key('reserve-how'));
  expect(root, findsOneWidget, reason: 'control: the Reserve view is open');
  final out = <String>[];
  for (final t in tester.widgetList<Text>(find.bySubtype<Text>())) {
    final s = t.data ?? t.textSpan?.toPlainText() ?? '';
    if (s.isNotEmpty) out.add(s);
  }
  return out;
}

void main() {
  testWidgets('PE-72/PE-87: the Reserve card says the locked return is claimed per period with a stake claim, and uses no ruled-out word', (tester) async {
    final ledger = await _openReserve(tester);
    await tester.pump();
    final texts = _reserveTexts(tester);
    // Mining text on the same screen keeps "reward"; only Reserve lines are checked.
    final reserveLines = texts.where((s) => !RegExp(r'block reward|hash bonus|vortice', caseSensitive: false).hasMatch(s)).toList();
    final bad = <String>[
      for (final s in reserveLines)
        if (_hits(s).isNotEmpty) '$s  <- ${_hits(s).join(', ')}',
    ];
    expect(bad, isEmpty, reason: 'ruled-out Reserve words:\n${bad.join('\n')}');
    final line = texts.where((s) => s.startsWith('Locked return this epoch  ')).toList();
    expect(line, hasLength(1), reason: 'the card names the locked return: ${texts.join('\n')}');
    expect(line.single, matches(RegExp(r'^Locked return this epoch  [0-9.]+ SHE  ·  claimed per period with a stake claim; the first part-period with the withdraw$')));
    expect(texts.where((s) => s.toLowerCase().contains('epoch end') && s.contains('SHE')), isEmpty,
        reason: 'no figure is named as paid at epoch end');
    // The rate is automatic: no line puts it on a ballot.
    final ballot = RegExp(r'ballots?[^.]*reserve rate|votes?[^.]*(set|change|move)s? the reserve rate', caseSensitive: false);
    expect(texts.where(ballot.hasMatch), isEmpty, reason: 'no vote sets the Reserve rate');
    ledger.pool?.close();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 9));
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('PE-87: Reserve copy and refusals use the ruled words, and no ballot sets the Reserve rate', () {
    final copies = <String, String>{
      'kReserveAccruedLabel': kReserveAccruedLabel,
      'kReserveClaimNotReady': kReserveClaimNotReady,
      'reservePeriodCopy': reservePeriodCopy(),
      'reserveVoteWindowCopy': reserveVoteWindowCopy(),
      'reserveWithdrawDialogCopy': reserveWithdrawDialogCopy(),
      'kReserveClaimAction': kReserveClaimAction,
      'kReserveClaimDialogCopy': kReserveClaimDialogCopy,
      'kReserveWithdrawAction': kReserveWithdrawAction,
      'double_mint': reserveReasonCopy('double_mint'),
    };
    final bad = <String>[
      for (final e in copies.entries)
        if (_hits(e.value).isNotEmpty) '${e.key}: ${e.value}  <- ${_hits(e.value).join(', ')}',
    ];
    expect(bad, isEmpty, reason: bad.join('\n'));
    expect(reserveVoteWindowCopy().toLowerCase(), isNot(contains('reserve rate')), reason: 'no vote sets the Reserve rate');
  });

  test('PE-87: `shear rewards --help` uses the ruled words and states the rate as ruled', () async {
    final out = StringBuffer();
    final code = await runShearCli(['rewards', '--help'], stdout: out, stderr: StringBuffer(), env: const {});
    expect(code, 0);
    // The command is still named `rewards`; its own name is not prose.
    final prose = out.toString().replaceAll(RegExp(r'shear rewards'), 'shear CMD');
    final bad = [
      for (final line in prose.split('\n'))
        if (_hits(line).isNotEmpty) '$line  <- ${_hits(line).join(', ')}',
    ];
    expect(bad, isEmpty, reason: bad.join('\n'));
    expect(prose, contains('set automatically by the protocol inside every node before each epoch'));
    expect(prose, contains('No operator, developer or vote can enter, set or change it'));
  });
}
