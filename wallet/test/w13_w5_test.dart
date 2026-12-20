import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/main.dart' show flowPhaseLabel, consolidateFailText;
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/sealed_book.dart';

/// W13 (FUX P3-1, P3-2) and W5 (FUX P3-3, CA P2-2): the 90-180 s gap label
/// counts down and the screen is told during the wait; Cancel in a merge gap
/// names the merged rounds; the CLI send prints the gap, reads the chain
/// before it plans, and binds the session's notes, merges and lock debits as
/// the GUI does (main.dart login restore).

void main() {
  test('W13 P3-1: the gap label counts down while the wait runs', () {
    const t0 = 1000000;
    final p = SendProgress()
      ..phase = 'wait'
      ..done = 1
      ..total = 2
      ..waitMs = 179000
      ..waitEndsAtMs = t0 + 179000;
    expect(flowPhaseLabel(p, nowMs: t0), contains('Next batch in about 3 min'));
    expect(flowPhaseLabel(p, nowMs: t0 + 179000 - 61000), contains('Next batch in about 2 min'));
    expect(flowPhaseLabel(p, nowMs: t0 + 170000), contains('Next batch in under a minute'));
    expect(flowPhaseLabel(p, nowMs: t0 + 170000), contains('Sent batch 1 of 2'));
  });

  test('W13 P3-1: the screen is told again during the wait, not once per gap', () async {
    addTearDown(resetMultiBatchGapProbe);
    debugMultiBatchGapRealWait = true;
    debugMultiBatchGapMsOverride = 400;
    debugGapTickMs = 50;
    final p = SendProgress();
    var changes = 0;
    p.onChange = () => changes++;
    await waitForNextBatchInSend(batchCount: 2, batchesSent: 1, progress: p);
    expect(changes, greaterThanOrEqualTo(4), reason: 'one bump at the start, then a tick every 50 ms of 400');
  });

  test('W13 P3-2: Cancel in a merge gap after merged rounds names the merge and the rounds, not a send', () {
    // W44: the consolidate counts its merged rounds on the progress.
    final one = SendProgress()
      ..mergedRounds = 1
      ..phase = 'merge-wait'
      ..done = 1;
    final text = consolidateFailText(StateError('send_cancelled'), one);
    expect(text, isNot(kErrSendCancelled));
    expect(text, contains('Consolidate cancelled after 1 merged round'));
    final two = SendProgress()
      ..mergedRounds = 2
      ..phase = 'merge-wait'
      ..done = 2;
    expect(consolidateFailText(StateError('send_cancelled'), two), contains('after 2 merged rounds'));
    expect(consolidateFailText(StateError('send_cancelled'), SendProgress()), kErrSendCancelled);
  });

  test('W5: the CLI prints the batch and the wait through a gap', () {
    final err = StringBuffer();
    final p = cliSendProgress(err);
    p.waitMs = 120000;
    p.waitEndsAtMs = DateTime.now().millisecondsSinceEpoch + 120000;
    p.bump(phase: 'wait', done: 1, total: 2);
    expect(err.toString(), contains('Sent batch 1 of 2. Next batch in about 2 min'));
  });

  test('W5: the CLI send reads the chain before it plans and passes its progress', () {
    final cli = File('lib/shear_cli.dart').readAsStringSync();
    final send = cli.substring(cli.indexOf('Future<int> _send('), cli.indexOf('Future<int> _history('));
    final read = send.indexOf('syncCreditsNanos(');
    expect(read, greaterThan(0), reason: 'a real read before planning (W6 refuses a send without one)');
    expect(read, lessThan(send.indexOf('sendSpendableSum(')));
    expect(send, contains('progress: progress'));
  });

  test('W5: the CLI binds the session notes, merges and lock debits as the GUI login does', () async {
    final dir = await Directory.systemTemp.createTemp('shear-w5-');
    addTearDown(() => dir.delete(recursive: true));
    final store = '${dir.path}/w.shewall';
    final pw = File('${dir.path}/pw')..writeAsStringSync('w5-cli-password');
    expect(
      await runShearCli(['create', '--store', store, '--password-file', pw.path],
          stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
      0,
    );
    final session = ShearSession(store: File(store));
    await session.loadOrCreate();
    await session.unlock('w5-cli-password');
    final id = session.identity!;
    final gui = ShearLedger()..bindIdentity(id);
    final seed = seedOf(id);
    final dest = gui.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    for (var i = 0; i < 3; i++) {
      gui.rememberNote(sealedNoteOn(dest, seed, 200000000, height: 8)..['bodyProven'] = true);
    }
    // W34 (CA P2-1): a real merge row holding the first note and a real lock
    // debit row over the second, as the GUI saves them (not a bare mark the
    // restore would drop, which compared empty with empty).
    String hexOf(Object? b) => (b as List<int>).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    final c0 = hexOf(gui.notes[0]['commit']);
    final c1 = hexOf(gui.notes[1]['commit']);
    gui.notes[0]['reservedBy'] = 'merge-held';
    session.rememberedDests = gui.exportedDests();
    session.rememberedNotes = gui.exportNotesForSession();
    session.rememberedMerges = [
      {'key': 'merge-held', 'state': 'posted', 'inputCommits': [c0]},
    ];
    session.rememberedLockDebitRows = [
      {'pk': 'lock-held', 'nanos': '100000000000', 'tags': const <String>[], 'commits': [c1]},
    ];
    await session.persist();

    final again = ShearSession(store: File(store));
    await again.loadOrCreate();
    await again.unlock('w5-cli-password');
    final cli = ShearLedger();
    bindCliLedger(cli, id, again);
    expect(cli.notes, hasLength(3), reason: 'the CLI plans over the notes the GUI holds');
    expect(cli.notes.where((n) => n['reservedBy'] == 'merge-held'), hasLength(1),
        reason: 'the merge the GUI posted still holds its input');
    expect(cli.exportMergesForSession(), hasLength(1));
    expect(cli.exportMergesForSession().single['key'], 'merge-held');
    expect(cli.exportLockDebitRows(), hasLength(1), reason: 'the lock debit the GUI saved is restored');
    expect(cli.exportLockDebitRows().single['pk'], 'lock-held');
    expect(cli.exportLockDebitRows().single['nanos'], '100000000000');
    expect(cli.exportLockDebitRows().single.containsKey('she'), isFalse);
  });

  test('W44 (FUX P3-1): Cancel while a later merge round proves still names the merged rounds', () {
    // Round 2 is proving (phase prove, done 0) after one merged round.
    final p = SendProgress()
      ..mergedRounds = 1
      ..phase = 'prove'
      ..done = 0;
    expect(consolidateFailText(StateError('send_cancelled'), p), contains('Consolidate cancelled after 1 merged round'));
    final waiting = SendProgress()
      ..mergedRounds = 2
      ..phase = 'merge-wait'
      ..done = 2;
    expect(consolidateFailText(StateError('send_cancelled'), waiting), contains('after 2 merged rounds'));
    // A cancel before any round merged is a plain cancel.
    final none = SendProgress()
      ..phase = 'merge-wait'
      ..done = 1;
    expect(consolidateFailText(StateError('send_cancelled'), none), kErrSendCancelled);
  });

  test('W44: the consolidate loop counts each merged round on the progress, and the button reads it', () {
    final ledger = File('lib/shear_ledger.dart').readAsStringSync();
    final loop = ledger.indexOf('progress?.bump(phase: \'prove\', done: 0, total: take.length);');
    expect(loop, greaterThan(0));
    final tail = ledger.substring(loop, ledger.indexOf('return rounds;', loop));
    expect(tail, contains('rounds++;'));
    expect(tail, contains('progress?.mergedRounds = rounds;'), reason: 'each merged round is counted where it lands');
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('_flowSendAdvisory = consolidateFailText(e, progress);'),
        reason: 'the Consolidate button shows the merge-aware text');
  });
}
