// C-856 item 1: where a restore's coverage starts, across a save, a reload
// and a full re-read, and how the wallet says so.
//
// Owner ruling (option A): "Read my coins again from the chain" verifies the
// tip and every block below it, so a restore that began at a birth height
// covers the chain from height 1 again.
//
// Loopback only. No node is started and nothing is mined or hashed. The CLI
// commands are given a loopback address nothing listens on.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_light_sync.dart';
import 'package:shear_wallet/shear_session.dart';

const _pw = 'c856-cli-password';

/// A loopback port nothing listens on: the read fails, the book is still bound.
const _deadRpc = 'http://127.0.0.1:9';

/// Always draws the top of 0..max-1, so a known birth b starts at b-1.
class _HighestDraw implements Random {
  @override
  int nextInt(int max) => max <= 1 ? 0 : max - 1;

  @override
  double nextDouble() => 0;

  @override
  bool nextBool() => false;
}

/// A stored CLI wallet inside the package (no system temp on a test host).
Future<({String store, File pw})> _cliWallet() async {
  final base = Directory('${Directory.current.path}/.dart_tool/c856')..createSync(recursive: true);
  final dir = await base.createTemp('run-');
  addTearDown(() => dir.delete(recursive: true));
  final store = '${dir.path}/w.shewall';
  final pw = File('${dir.path}/pw')..writeAsStringSync(_pw);
  expect(
    await runShearCli(['create', '--store', store, '--password-file', pw.path],
        stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
    0,
  );
  return (store: store, pw: pw);
}

Future<ShearSession> _open(String store) async {
  final session = ShearSession(store: File(store));
  await session.loadOrCreate();
  await session.unlock(_pw);
  return session;
}

/// What `shear restore --birth-height 100` saves (shear_cli.dart `_restore`),
/// with the start drawn at 99.
Future<void> _saveBirthRestore(String store) async {
  final session = await _open(store);
  final first = ShearLedger()
    ..bindIdentity(session.identity!)
    ..beginRestore(const RestoreAnswers(birthHeight: 100, hasMined: true), random: _HighestDraw());
  expect(first.restoreScanStart, 99);
  session
    ..rememberedBodyScanTo = first.bodyScanTo
    ..rememberedRestore = true
    ..rememberedBirthHeight = 100
    ..rememberedHasMined = true
    ..rememberedRestoreScanStart = first.restoreScanStart;
  await session.persist();
}

void main() {
  test('a saved birth-height restore reloads its coverage start in the CLI ledger', () async {
    final w = await _cliWallet();
    await _saveBirthRestore(w.store);
    final again = await _open(w.store);
    final cli = ShearLedger();
    bindCliLedger(cli, again.identity!, again);
    expect(cli.bodyScanTo, 98, reason: 'the scan asks from the saved start');
    expect(cli.restoreScanStart, 99);
    expect(cli.scanCoversFrom, 99);
    expect(cli.provenFrom, 99, reason: 'heights below the start were not read: a Reserve set from them is partial');
    expect(cli.restoreAnswers?.birthHeight, 100);
    expect(cli.restoreAnswers?.hasMined, isTrue);
  });

  test('a restore start is not a chain book: the first open does not re-read it away', () async {
    final w = await _cliWallet();
    await _saveBirthRestore(w.store);
    final again = await _open(w.store);
    expect(again.heldChainBook, isFalse, reason: 'the cursor sits at the start; no block was read');
    final cli = ShearLedger();
    bindCliLedger(cli, again.identity!, again);
    cli.noteFileHeldChainBook(again.heldChainBook);
    expect(cli.savedBookNeedsReread, isFalse);
    // A cursor past the start is a book.
    again.rememberedBodyScanTo = 99;
    expect(again.heldChainBook, isTrue);
    // A wallet that never restored: any cursor is a book.
    final plain = ShearSession(store: File('${File(w.store).parent.path}/absent.shewall'))..rememberedBodyScanTo = 1;
    expect(plain.heldChainBook, isTrue);
  });

  test('the CLI names the coverage start of a birth-height restore', () async {
    final w = await _cliWallet();
    await _saveBirthRestore(w.store);
    final err = StringBuffer();
    final code = await runShearCli(
      ['balance', '--store', w.store, '--password-file', w.pw.path, '--rpc', _deadRpc],
      stdout: StringBuffer(),
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    expect('$err', contains('scan coverage starts at 99'));
    expect('$err', isNot(contains(kChainRereadLine)), reason: 'nothing was read yet: there is no book to read again');
    final after = await _open(w.store);
    expect(after.rememberedRestoreScanStart, 99, reason: 'a plain read keeps the drawn start');
  });

  test('a CLI reread saves coverage from height 1, and a reload keeps it', () async {
    final w = await _cliWallet();
    await _saveBirthRestore(w.store);
    final err = StringBuffer();
    final code = await runShearCli(
      ['reread', '--store', w.store, '--password-file', w.pw.path, '--rpc', _deadRpc],
      stdout: StringBuffer(),
      stderr: err,
      env: const {},
    );
    expect(code, 0, reason: '$err');
    expect('$err', contains(kChainRereadLine));
    expect('$err', isNot(contains('scan coverage starts at')), reason: 'the re-read covers the chain from height 1');
    final after = await _open(w.store);
    expect(after.rememberedRestore, isTrue);
    expect(after.rememberedBirthHeight, 100, reason: 'the answers stay');
    expect(after.rememberedRestoreScanStart, kChainStartHeight);
    expect(after.rememberedBodyScanTo, 0);
    final cli = ShearLedger();
    bindCliLedger(cli, after.identity!, after);
    expect(cli.provenFrom, kChainStartHeight);
    expect(cli.scanCoversFrom, kChainStartHeight);
    expect(cli.restoreScanStart, kChainStartHeight);
  });

  // C-856 item 2: the book tip here is the pin, a saved tip or a header walk
  // in progress. A valid birth above it is not thrown away, and reading the
  // Spendable gate changes nothing.
  test('a birth above a partial book tip keeps its drawn start, and the gate is a pure read', () {
    final ledger = ShearLedger()..noteNodeCheckedTip(40);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _HighestDraw());
    expect(ledger.restoreScanStart, 499);
    expect(ledger.bodyScanTo, 498);
    ledger.markSpendableReadForTest();
    expect(ledger.spendableFigureReady(''), isFalse, reason: 'no block of this book was read');
    expect(ledger.chainRereadActive, isFalse);
    expect(ledger.restoreScanStart, 499, reason: 'a getter does not move the restore');
    expect(ledger.scanCoversFrom, 499);
    expect(ledger.provenFrom, 499);
    expect(ledger.bodyScanTo, 498);
    // The walk moving on does not place it either: only a scan boundary does.
    ledger.noteNodeCheckedTip(60);
    ledger.settleTo(0);
    expect(ledger.restoreScanStart, 499);
  });

  // C-857 (CA P2-1): a sealed height is not always a node's answer. A failed
  // tip read settles to the book tip, and a reload fills the sealed height
  // from the saved tip. Neither may place a restore: the placement cannot be
  // undone, and the birth may be valid on the chain the node would have named.
  test('a failed tip read does not collapse a valid birth above the checkpoint pin', () {
    // The book tip is the pin (40). The tip read fails: no header, height 0.
    final ledger = ShearLedger()..noteNodeCheckedTip(40);
    ledger.applyTipHex('', sealedHeight: 0);
    expect(ledger.sealedHeight, 40, reason: 'control: the failed read settled to the book tip');
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _HighestDraw());
    expect(ledger.restoreScanStart, 499, reason: 'the start is drawn; no node said the chain ends at 40');
    expect(ledger.scanCoversFrom, 499);
    // A scan boundary with no node answer (host tip 0) places nothing.
    expect(ledger.placeRestoreAgainstLiveTip(), isFalse);
    expect(ledger.placeRestoreAgainstLiveTip(hostTip: 0), isFalse);
    expect(ledger.restoreScanStart, 499);
    expect(ledger.provenFrom, 499);
    expect(ledger.bodyScanTo, 498);
    expect(ledger.coverageNotice, 'scan coverage starts at 499');
  });

  test('a tip read that fails after the restore began does not collapse it either', () {
    final ledger = ShearLedger()..noteNodeCheckedTip(40);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _HighestDraw());
    ledger.applyTipHex('', sealedHeight: 0);
    ledger.settleTo(ledger.bookTip);
    expect(ledger.sealedHeight, 40);
    expect(ledger.placeRestoreAgainstLiveTip(), isFalse);
    expect(ledger.restoreScanStart, 499);
    expect(ledger.bodyScanTo, 498);
  });

  test('a sealed tip from a saved file does not collapse a valid birth', () {
    final ledger = ShearLedger()
      ..restoreSealedTip(40)
      ..noteNodeCheckedTip(40);
    expect(ledger.sealedHeight, 40);
    ledger.beginRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), random: _HighestDraw());
    expect(ledger.restoreScanStart, 499);
    expect(ledger.placeRestoreAgainstLiveTip(), isFalse);
    expect(ledger.restoreScanStart, 499);
  });

  test('saved follow state that names a host tip places nothing when it is only installed', () {
    final id = createIdentity();
    final worker = ShearLedger()
      ..bindIdentity(id)
      ..followWorker = true
      ..noteNodeCheckedTip(300)
      ..resumeRestore(const RestoreAnswers(birthHeight: null, hasMined: false), scanStart: 120);
    final saved = jsonDecode(jsonEncode(worker.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)))
        as Map<String, dynamic>;
    final ui = ShearLedger()
      ..bindIdentity(id)
      ..resumeRestore(const RestoreAnswers(birthHeight: 500, hasMined: false), scanStart: 120);
    ui.installCreditFollow({...saved, 'sealed': 300, 'hostTip': 300});
    expect(ui.bookTip, 300);
    expect(ui.sealedHeight, 300);
    expect(ui.scanCoversFrom, 120, reason: 'a saved tip is not this process\'s node answer');
    expect(ui.placeRestoreAgainstLiveTip(), isFalse);
    expect(ui.scanCoversFrom, 120);
  });

  test('the Spendable pane shows the coverage notice', () {
    final gui = File('lib/main.dart').readAsStringSync();
    final pane = gui.substring(gui.indexOf("key: const Key('continuum-spendable-error')") - 600);
    final at = pane.indexOf("Key('continuum-coverage-notice')");
    expect(at, greaterThan(0), reason: 'the notice has its own line beside the Spendable error');
    expect(at, lessThan(2400));
    expect(pane.substring(0, 2400), contains('ledger.coverageNotice'));
  });

  test('the mined-answer copy says where the answer is kept', () {
    final src = File('lib/shear_light_sync.dart').readAsStringSync();
    final doc = src.substring(src.indexOf('/// Mined-credit question.'), src.indexOf('const String kRestoreMinedPrompt'));
    expect(doc, contains('session file'), reason: 'the session saves the answer');
    expect(doc, contains('follow state does not carry it'), reason: 'the ledger export does not');
    expect(doc, contains('skips mining credit'));
    // The reality the copy names: the session round-trips the answer, the follow state does not.
    final id = createIdentity();
    final ledger = ShearLedger()
      ..bindIdentity(id)
      ..beginRestore(const RestoreAnswers(birthHeight: 200, hasMined: true), random: _HighestDraw());
    final follow = jsonEncode(ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: true)).toLowerCase();
    expect(follow, isNot(contains('hasmined')));
    expect(follow, isNot(contains('birthheight')));
    final spec = jsonEncode(ledger.creditFollowSpec(restFrame: id.address, paymentCode: id.paymentCode, full: true)).toLowerCase();
    expect(spec, isNot(contains('hasmined')));
    expect(spec, isNot(contains('birthheight')));
  });
}
