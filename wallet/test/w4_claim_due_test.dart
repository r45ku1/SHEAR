// W4 (owner card 23 Nov, combined-1120 round 11): the `shear rewards` JSON
// and the saved portal snapshots name the stake claim the chain plan has due
// (vaultClaimPlan, the plan `reserve claim` and the GUI post from) as
// `claimDue`: its period, or null when none is due. The old `claimable`
// figure came from a key no node sends and is gone. No amount or balance is
// in the field.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_eip712.dart' show hexToBytes;
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_session.dart';
import 'package:shear_wallet/shear_vault_reward.dart'
    show consensusUnlockPeriod, vaultLockBlindBytes, vaultLockLeafBytes, vaultLockOwnerBytes;

String _hex(List<int> b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

/// One mined pi lock (the claim_mark shape): the real leaf at height 38,
/// period 1 started at 240, the chain sealed 40 blocks past it.
void _lockDue(ShearLedger ledger, Uint8List seed) {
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
    'epochs': <int>[0],
    // A lock row the wallet keeps is verified (the session saves only those).
    'verified': true,
  });
}

Future<Map<String, dynamic>> _cliRewards({required bool due}) async =>
    Map<String, dynamic>.from(jsonDecode((await _cliRewardsOut(due: due, json: true)).trim().split('\n').last) as Map);

/// `shear rewards` on a CLI book with one due claim ([due]) or none; its
/// stdout, in JSON or text form.
Future<String> _cliRewardsOut({required bool due, required bool json, bool unread = false}) async {
  final dir = await Directory.systemTemp.createTemp('shear-w4-');
  addTearDown(() => dir.delete(recursive: true));
  final store = '${dir.path}/w.shewall';
  final pw = File('${dir.path}/pw')..writeAsStringSync('w4-cli-password');
  expect(
    await runShearCli(['create', '--store', store, '--password-file', pw.path],
        stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
    0,
  );
  final session = ShearSession(store: File(store));
  await session.loadOrCreate();
  final id = await session.unlock('w4-cli-password');
  final book = ShearLedger();
  bindCliLedger(book, id, session);
  if (due) _lockDue(book, hexToBytes(id.seedHex));
  const tip = kVaultPeriodBlocks + 40;
  book.noteLiveHeight(tip);
  book.settleTo(tip);
  final dest = book.currentDest(id.address, paymentCode: id.paymentCode);
  // control: the chain plan the CLI claim posts from.
  final plan = vaultClaimPlan(book, seed: hexToBytes(id.seedHex), dest: dest);
  expect(plan?.period, due ? 1 : null, reason: 'control: the chain plan');
  session.rememberedDests = book.exportedDests();
  // A real book saves its verified tip (savedRestoreTip); this one has no
  // header chain, so the sealed tip it read is saved as is.
  session.rememberedSealedHeight = tip;
  // Y8: the body scan stops one block short of the period start: the frozen
  // set is not read, so whether a claim is due is unknown.
  if (unread) session.rememberedBodyScanTo = kVaultPeriodBlocks - 1;
  session.rememberedNotes = book.exportNotesForSession();
  session.rememberedReserve = {
    'dest': dest,
    'staked': due ? kPiSheNanos : 0,
    'idle': 0,
    'joined': due,
    'epochStartMs': DateTime.now().millisecondsSinceEpoch - 60000,
    'currentEpoch': 1,
  };
  await session.persist();
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await runShearCli(
    ['rewards', if (json) '--json', '--store', store, '--password-file', pw.path],
    stdout: out,
    stderr: err,
    env: const {},
  );
  expect(code, 0, reason: '$out $err');
  return out.toString();
}

void main() {
  test('W4: shear rewards --json names the due claim period as claimDue, and has no claimable', () async {
    final body = await _cliRewards(due: true);
    // ignore: avoid_print
    print('W4 due body=$body');
    expect(body.containsKey('claimable'), isFalse, reason: 'the claimable key is gone: $body');
    expect(body['claimDue'], 1, reason: 'the period the chain plan has due: $body');
  });

  test('W4: shear rewards --json says claimDue null when no claim is due', () async {
    final body = await _cliRewards(due: false);
    // ignore: avoid_print
    print('W4 none body=$body');
    expect(body.containsKey('claimable'), isFalse, reason: 'the claimable key is gone: $body');
    expect(body.containsKey('claimDue'), isTrue, reason: 'the key is there: $body');
    expect(body['claimDue'], isNull, reason: 'no claim due: $body');
  });

  // Y7 (FUX P3-3): the text form's claimDue line.
  test('Y7: shear rewards text names the due claim period on its claimDue line', () async {
    final out = await _cliRewardsOut(due: true, json: false);
    final lines = out.split('\n').map((l) => l.trimRight()).toList();
    expect(lines, contains('claimDue   period 1'), reason: out);
    expect(lines.where((l) => l.startsWith('claimDue')), hasLength(1), reason: out);
  });

  test('Y7: shear rewards text says claimDue none when no claim is due', () async {
    final out = await _cliRewardsOut(due: false, json: false);
    final lines = out.split('\n').map((l) => l.trimRight()).toList();
    expect(lines, contains('claimDue   none'), reason: out);
    expect(lines.where((l) => l.startsWith('claimDue')), hasLength(1), reason: out);
  });

  // Y8 texts (owner card 24 Nov): while the chain is unread the CLI says so,
  // and the JSON leaves claimDue out (null keeps meaning none due).
  test('Y8 texts: shear rewards text says claimDue Waiting for sync. while the chain is unread', () async {
    final out = await _cliRewardsOut(due: true, json: false, unread: true);
    final lines = [for (final l in LineSplitter.split(out)) l.trimRight()];
    expect(lines, contains('claimDue   Waiting for sync.'), reason: out);
    expect(lines.where((l) => l.startsWith('claimDue')), hasLength(1), reason: out);
  });

  test('Y8 texts: shear rewards --json leaves claimDue out while the chain is unread', () async {
    final out = await _cliRewardsOut(due: true, json: true, unread: true);
    final body = Map<String, dynamic>.from(jsonDecode(LineSplitter.split(out.trim()).last) as Map);
    expect(body.containsKey('claimDue'), isFalse, reason: 'unread is not none due: $body');
  });

  testWidgets('W4: the GUI portal snapshot names the due claim period as claimDue, and has no claimable', (tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('w4-gui-snap-');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final session = ShearSession(store: File('${dir.path}/session.json'));
    await tester.runAsync(() async {
      await session.loadOrCreate();
      await session.setPassword('test-pass-1');
    });
    final id = session.identity!;
    final seed = hexToBytes(id.seedHex);
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.spendSeed = seed;
    _lockDue(ledger, seed);
    const tip = kVaultPeriodBlocks + 40;
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    final dest = vaultDest(id.address, viewKey: id.viewKey)!;
    expect(vaultClaimPlan(ledger, seed: seed, dest: dest)?.period, 1, reason: 'control: the chain plan');
    final reserve = ShearReserve();
    reserve.portal(dest)
      ..staked = kPiSheNanos
      ..joined = true;
    await tester.pumpWidget(ShearWalletApp(
      session: session,
      ledger: ledger,
      reserve: reserve,
      startUnlocked: true,
      skipPoolSync: true,
    ));
    await tester.pump();
    await tester.pump();
    // The GUI's durable save (main.dart wireMergePersist: _rememberLedger,
    // then the session write), as a merge record or an export runs it.
    expect(ledger.durablePersist, isNotNull, reason: 'control: the GUI wired its save');
    await tester.runAsync(() => ledger.durablePersist!());
    final snap = session.rememberedReserve;
    // ignore: avoid_print
    print('W4 gui snap=$snap');
    expect(snap, isNotNull, reason: 'control: the GUI saved its portal snapshot');
    expect(snap!.containsKey('claimable'), isFalse, reason: 'the claimable key is gone: $snap');
    expect(snap['claimDue'], 1, reason: 'the period the chain plan has due: $snap');
  });
}
