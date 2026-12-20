// The wallet's prover runner against the real Binius64 program (order C-1141). Needs the program
// built for this machine, named with SHEAR_QR_PROVER; a run without it fails, it does not skip.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_claim_build.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_reserve_build.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_prover.dart';
import 'package:shear_wallet/qr/qr_spend.dart';
import 'package:shear_wallet/qr/qr_suite.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

void main() {
  final bin = Platform.environment['SHEAR_QR_PROVER'] ?? '';
  final spend = File('../crypto/vectors/qr_prover_spend.json');

  test('where the program sits on each system', () {
    expect(qrProverBundledPath(operatingSystem: 'android', exeDir: '/x', libDir: '/data/app/a/lib/arm64'), '/data/app/a/lib/arm64/libshear_qr_prover.so');
    expect(qrProverBundledPath(operatingSystem: 'windows', exeDir: r'C:\w'), r'C:\w\shear-qr-binius-spend.exe');
    expect(qrProverBundledPath(operatingSystem: 'linux', exeDir: '/opt/w'), '/opt/w/lib/shear-qr-binius-spend');
  });

  test('an honest spend is proved, and the node\'s verifier accepts the proof', () async {
    expect(bin, isNotEmpty, reason: 'SHEAR_QR_PROVER must name the built program');
    final inputs = jsonDecode(spend.readAsStringSync()) as Map<String, Object?>;
    final work = Directory.systemTemp.createTempSync('qr-prover-test');
    addTearDown(() => work.deleteSync(recursive: true));
    final proof = await qrProve(inputs, program: bin, work: work);
    expect(proof.length, greaterThan(100000));
    expect(work.listSync(), isEmpty, reason: 'nothing is left in the work folder');
    // The verifier is handed the public half alone and the proof.
    final public = Map<String, Object?>.of(inputs)..remove('inputs')..remove('outputs');
    final pub = File('${work.path}/pub.json')..writeAsStringSync(jsonEncode(public));
    final pf = File('${work.path}/p.bin')..writeAsBytesSync(proof);
    final v = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
    expect('${v.stdout}', contains('VERIFY_OK'));
    pub.deleteSync();
    pf.deleteSync();
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a send the wallet built itself, with its own random values, is proved and the verifier accepts it', () async {
    expect(bin, isNotEmpty, reason: 'SHEAR_QR_PROVER must name the built program');
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_spend.json').readAsStringSync()) as Map<String, dynamic>;
    final keys = QrWalletKeys.fromSeed(qrHexBytes(v['seed']));
    final ledger = QrWalletLedger(keys: keys, codes: QrPrivateCodes.fresh(birth: 0));
    for (final b in (v['blocks'] as List).cast<Map<String, dynamic>>()) {
      expect(ledger.addBlock(b['height'] as int, qrHexBytes(b['header']), qrWireDecode(qrHexBytes(b['served']))).ok, isTrue);
    }
    final t = v['to'] as Map<String, dynamic>;
    final to = QrPayCode(addr: qrHexBytes(t['addr']), d: qrHexBytes(t['d']), xPublic: qrHexBytes(t['xPublic']), hqcPublic: qrHexBytes(t['hqcPublic']));
    // No notes named and no random values given: the wallet picks and draws its own.
    final made = qrBuildSpend(ledger: ledger, to: to, amount: BigInt.from(1234567), fee: BigInt.from(100), book: qrHexBytes(v['book']));
    final work = Directory.systemTemp.createTempSync('qr-prover-send');
    addTearDown(() => work.deleteSync(recursive: true));
    final proof = await qrProve(made.circuit, program: bin, work: work);
    final public = Map<String, Object?>.of(made.circuit)..remove('inputs')..remove('outputs');
    final pub = File('${work.path}/pub.json')..writeAsStringSync(jsonEncode(public));
    final pf = File('${work.path}/p.bin')..writeAsBytesSync(proof);
    final ok = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
    expect('${ok.stdout}', contains('VERIFY_OK'));
    // Attack: the same proof under a lower levy is refused.
    final lower = Map<String, Object?>.of(public)..['fee'] = '99';
    pub.writeAsStringSync(jsonEncode(lower));
    final bad = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
    expect('${bad.stdout}', contains('VERIFY_REFUSED'));
    expect(made.item(proof).length, greaterThan(proof.length + 2 * 4873));
    pub.deleteSync();
    pf.deleteSync();
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a claim the wallet built itself, with its own random values, is proved and the verifier accepts it', () async {
    expect(bin, isNotEmpty, reason: 'SHEAR_QR_PROVER must name the built program');
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_claim.json').readAsStringSync()) as Map<String, dynamic>;
    final ledger = QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    for (final b in (v['blocks'] as List).cast<Map<String, dynamic>>()) {
      expect(ledger.addBlock(b['height'] as int, qrHexBytes(b['header']), qrWireDecode(qrHexBytes(b['served']))).ok, isTrue);
    }
    ledger.importMinedShares(v['sharesText'] as String);
    // No shares named and no random values given: the wallet takes its oldest and draws its own.
    final made = qrBuildClaim(ledger: ledger, fee: BigInt.from(1000), book: qrHexBytes(v['book']));
    expect(made.claimed.length, greaterThan(1));
    final work = Directory.systemTemp.createTempSync('qr-prover-claim');
    addTearDown(() => work.deleteSync(recursive: true));
    final proof = await qrProve(made.circuit, program: bin, work: work);
    final public = Map<String, Object?>.of(made.circuit)..remove('slots')..remove('output');
    final pub = File('${work.path}/pub.json')..writeAsStringSync(jsonEncode(public));
    final pf = File('${work.path}/p.bin')..writeAsBytesSync(proof);
    final ok = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
    expect('${ok.stdout}', contains('VERIFY_OK'));
    // Attack: the same proof under a lower levy (a larger note for the same credit) is refused.
    final lower = Map<String, Object?>.of(public)..['fee'] = '999';
    pub.writeAsStringSync(jsonEncode(lower));
    final bad = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
    expect('${bad.stdout}', contains('VERIFY_REFUSED'));
    pub.deleteSync();
    pf.deleteSync();
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('a lock transaction, a vote, a claim and a withdrawal the wallet built itself are proved and the verifier accepts each', () async {
    expect(bin, isNotEmpty, reason: 'SHEAR_QR_PROVER must name the built program');
    final v = jsonDecode(File('../crypto/vectors/qr_wallet_lock.json').readAsStringSync()) as Map<String, dynamic>;
    final blocks = (v['blocks'] as List).cast<Map<String, dynamic>>();
    final stages = (v['stages'] as List).cast<Map<String, dynamic>>();
    final book = qrHexBytes(v['book']);
    final ledger = QrWalletLedger(keys: QrWalletKeys.fromSeed(qrHexBytes(v['seed'])), codes: QrPrivateCodes.fresh(birth: 0));
    void readTo(int height) {
      for (var h = ledger.height + 1; h <= height; h++) {
        expect(ledger.addBlock(h, qrHexBytes(blocks[h - 1]['header']), qrWireDecode(qrHexBytes(blocks[h - 1]['served']))).ok, isTrue);
      }
    }

    final work = Directory.systemTemp.createTempSync('qr-prover-reserve');
    addTearDown(() => work.deleteSync(recursive: true));
    // Prove the file, then verify with its public half alone; the same proof under a levy one
    // unit lower is refused.
    Future<void> holds(Map<String, Object?> circuit, List<String> secret) async {
      final proof = await qrProve(circuit, program: bin, work: work);
      final public = Map<String, Object?>.of(circuit);
      for (final k in secret) {
        public.remove(k);
      }
      final pub = File('${work.path}/pub.json')..writeAsStringSync(jsonEncode(public));
      final pf = File('${work.path}/p.bin')..writeAsBytesSync(proof);
      final ok = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
      expect('${ok.stdout}', contains('VERIFY_OK'), reason: '${circuit['shape']}: ${ok.stdout} ${ok.stderr}');
      pub.writeAsStringSync(jsonEncode(Map<String, Object?>.of(public)..['fee'] = '${BigInt.parse(public['fee'] as String) - BigInt.one}'));
      final bad = Process.runSync(bin, ['verify', pub.path, pf.path, '$qrProverLogInvRate', qrProverSuite]);
      expect('${bad.stdout}', contains('VERIFY_REFUSED'), reason: '${circuit['shape']}');
      pub.deleteSync();
      pf.deleteSync();
    }

    // No coin named and no random values given: the wallet picks and draws its own.
    readTo(stages[0]['height'] as int);
    await holds(qrBuildLock(ledger: ledger, locks: 2, unit: 1, fee: BigInt.from(1000), book: book).circuit, ['inputs', 'slots', 'change']);
    readTo(stages[1]['height'] as int);
    final locks = ledger.locks.live;
    final big = locks.firstWhere((l) => l.value > locks.first.value || l.value > locks.last.value);
    final small = locks.firstWhere((l) => l != big);
    final coin = ledger.notes.firstWhere((n) => n.spentAt == null && n.position < ledger.spendAnchor!.size);
    const secret = ['lock', 'note', 'out', 'leaf'];
    await holds(qrBuildReserve(ledger: ledger, mode: 'vote', lock: big.position, input: coin.position, choice: 'hold', second: true, fee: BigInt.from(1000), book: book).circuit, secret);
    await holds(qrBuildReserve(ledger: ledger, mode: 'claim', lock: small.position, fee: BigInt.from(1000), book: book).circuit, secret);
    readTo(stages[2]['height'] as int);
    await holds(qrBuildReserve(ledger: ledger, mode: 'withdraw', lock: ledger.locks.live.first.position, fee: BigInt.from(1000), book: book).circuit, secret);
  }, timeout: const Timeout(Duration(minutes: 15)));

  test('the inputs go to the program over its standard input under one name on every operating system', () {
    // Windows has no /dev/stdin, and the inputs name the spend secret: no file on any system.
    expect(qrProverStdin, '-');
    expect(qrProverBundledPath(operatingSystem: 'windows', exeDir: r'C:\w'), r'C:\w\shear-qr-binius-spend.exe');
    expect(qrProverBundledPath(operatingSystem: 'linux', exeDir: '/w'), '/w/lib/shear-qr-binius-spend');
    expect(qrProverBundledPath(operatingSystem: 'android', exeDir: '/x', libDir: '/data/app/lib/arm64'), '/data/app/lib/arm64/libshear_qr_prover.so');
  });

  test('a witness that does not hold is refused, and no proof is made', () async {
    expect(bin, isNotEmpty, reason: 'SHEAR_QR_PROVER must name the built program');
    final inputs = jsonDecode(spend.readAsStringSync()) as Map<String, Object?>;
    // Attack: one named field broken, the first output's value raised by one.
    final outs = (inputs['outputs'] as List).cast<Map<String, Object?>>();
    outs[0]['value'] = (BigInt.parse(outs[0]['value'] as String) + BigInt.one).toString();
    await expectLater(qrProve(inputs, program: bin), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_prover_refused')));
  }, timeout: const Timeout(Duration(minutes: 5)));

  // Every case of this file runs in every run (the wallet suite counts a skipped test as a
  // failure): the program named here is not on the disk, whatever SHEAR_QR_PROVER names.
  test('with no program at the path the wallet says so, and makes no proof', () async {
    final gone = '${Directory.systemTemp.createTempSync('shear-no-prover-').path}${Platform.pathSeparator}no-such-program';
    addTearDown(() => File(gone).parent.deleteSync(recursive: true));
    await expectLater(qrProve(const {}, program: gone), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_prover_failed')));
  });
}
