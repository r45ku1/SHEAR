// X1 (Supply round-4 P2-1): the saved Reserve snapshot names the stake
// (this wallet's vault lock notes) and the idle (its withdraw and roll
// notes). Vault lock notes are already out of the send pool, and withdraw
// notes are ordinary Spendable coins, so a restore holds nothing of that
// snapshot against the free notes. The first figure after a restore, the
// figure after the vault read, the GUI and the CLI reserve commands all
// plan from the same pool.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_cli.dart';
import 'package:shear_wallet/shear_ctf.dart' show vaultDest;
import 'package:shear_wallet/shear_fs1.dart' show fs1ReadyHeight, fs1WalletAnchor;
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_native_prove.dart' show nativeSealNote;
import 'package:shear_wallet/shear_note.dart';
import 'package:shear_wallet/shear_reserve.dart';
import 'package:shear_wallet/shear_ristretto.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/flux_root.dart';
import 'support/scanned_book.dart';
import 'support/sealed_book.dart';

void main() {
  test('X1: a restored stake snapshot peels nothing a send can use; the first figure is the figure after the vault read', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    // 4 SHE of free notes, a 1 SHE withdraw note (the snapshot's idle) and
    // this wallet's vault lock note of pi (the snapshot's stake).
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    final idle = sealedNoteOn(from, seed, kUnitsPerShe, height: height)..['kind'] = 'withdraw';
    final stake = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    for (final n in [free, idle, stake]) {
      ledger.rememberNote(n);
      pool.addLive(n, height);
    }
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final opened = BigInt.from(5 * kUnitsPerShe);
    expect(ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode), opened,
        reason: 'the free notes and the withdraw note are Spendable; the vault lock note is not');

    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    final reserve = ShearReserve();
    reserve.installRemembered(ledger, {'dest': vault, 'staked': kPiSheNanos, 'idle': kUnitsPerShe, 'joined': true});
    expect(reserve.portal(vault).nanos, kPiSheNanos + kUnitsPerShe, reason: 'the pane still names the saved stake');
    final first = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final firstPlan = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print('X1 case=restore first=$first plan=$firstPlan opened=$opened');
    expect(first, opened, reason: 'the snapshot holds nothing the pool still counts');
    expect(firstPlan, first, reason: 'what a send can use is the figure');

    // The GUI vault read (main.dart _syncVaults): the public view, the
    // stake from this wallet's lock notes, then the snapshot hold cleared.
    reserve.applyRemotePortal(vault, {'chainEpoch': 1, 'chainEpochStartMs': 1700000000000});
    ownPortalFigures(reserve, ledger, vault);
    ledger.clearSnapshotStakeHold(vault);
    expect(ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode), first,
        reason: 'the figure does not jump at the vault read');
    expect(ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode), first);
  });

  test('X1/X7: a staked wallet: a CLI reserve lock can use exactly the Spendable `shear balance` prints, and it posts',
      () async {
    final dir = await Directory.systemTemp.createTemp('shear-x1-');
    addTearDown(() => dir.delete(recursive: true));
    final store = '${dir.path}/w.shewall';
    final pw = File('${dir.path}/pw')..writeAsStringSync('x1-cli-password');
    expect(
      await runShearCli(['create', '--store', store, '--password-file', pw.path],
          stdout: StringBuffer(), stderr: StringBuffer(), env: const {}),
      0,
    );
    final session = ShearSession(store: File(store));
    await session.loadOrCreate();
    final id = await session.unlock('x1-cli-password');
    final book = ShearLedger();
    bindCliLedger(book, id, session);
    final dest = book.syncDests(id.address, paymentCode: id.paymentCode).first;
    final seed = book.spendSeed!;
    // One 4 SHE block reward (a sealed coinbase output this seed admits),
    // proven above the pin, at spend depth and anchor-ready.
    final v = 4 * kUnitsPerShe;
    var pot = nativeSealNote(v, dest20: hash20FromAddress(dest)!, kind: 'pot');
    pot = attachAdmitPub(pot, admitBase: pointFrom(admitBaseBytes(seed)));
    final row = compactSealedVout(pot)..remove('address');
    final minedAt = kTestBookPinHeight + 1;
    final deep = minedAt + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(minedAt)! - 1;
    final chain = BodyChain.fromGenesis(pinHeight: kTestBookPinHeight, tip: deep > ready ? deep : ready);
    chain.addRow(minedAt, {
      'coinbase': true,
      'vout': [row],
    });
    // The saved snapshot of a wallet that staked pi earlier, and the vault
    // lock note it saved with it: that note is out of the pool already.
    final reserveDest = book.currentDest(id.address, paymentCode: id.paymentCode);
    final stake = sealedNoteOn(dest, seed, kPiSheNanos, height: kTestBookPinHeight)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true
      ..remove('spendSeed');
    session.rememberedNotes = [...session.rememberedNotes, stake];
    session.rememberedReserve = {'dest': reserveDest, 'staked': kPiSheNanos, 'idle': 0, 'joined': true};
    await session.persist();

    final now = DateTime.now().millisecondsSinceEpoch;
    final posts = <Map<String, dynamic>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      try {
        final body = await utf8.decodeStream(req);
        if (await answerChainRead(chain, req)) return;
        req.response.headers.contentType = ContentType.json;
        final path = req.uri.path;
        if (path.endsWith('/history')) {
          req.response.write(jsonEncode({'ok': true, 'txs': const []}));
        } else if (path == '/api/vault/reserve') {
          req.response.write(jsonEncode({
            'ok': true,
            'vault': {'chainEpoch': 2, 'chainEpochStartMs': now - 1000, 'epochBps': 500},
          }));
        } else if (path == '/fluxset' || path == '/api/wallet/fluxset') {
          final want = fs1WalletAnchor(chain.tip + 1);
          // r46c CA P3-6: the row names the root of the leaf served.
          req.response.write(jsonEncode(fluxWithRoots(<String, dynamic>{
            'pubs': [pot['admitPub']],
            'commits': [pot['commit']],
            'height': chain.tip,
            'anchors': [
              {'height': want, 'n': 1},
            ],
            'spendTags': const [],
          })));
        } else if (path == '/api/wallet/send') {
          posts.add(Map<String, dynamic>.from(jsonDecode(body) as Map));
          req.response.write(jsonEncode({'ok': true, 'id': 'tx-${posts.length}'}));
        } else {
          req.response.statusCode = 404;
          req.response.write('{"ok":false}');
        }
        await req.response.close();
      } catch (_) {
        try {
          req.response.statusCode = 500;
          await req.response.close();
        } catch (_) {}
      }
    });
    debugCliCheckpoint = chain.pin;
    addTearDown(() => debugCliCheckpoint = null);
    final base = 'http://127.0.0.1:${server.port}';

    Future<({int code, String out, String err})> cli(List<String> args) async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runShearCli(
        [...args, '--store', store, '--password-file', pw.path, '--rpc', base],
        stdout: out,
        stderr: err,
        env: const {},
      );
      return (code: code, out: out.toString(), err: err.toString());
    }

    final bal = await cli(['balance', '--json']);
    expect(bal.code, 0, reason: bal.err);
    final shown = jsonDecode(bal.out.trim().split('\n').last) as Map<String, dynamic>;
    expect(shown['spendable'], sheText(BigInt.from(v)), reason: 'balance prints the free notes');

    final lock = await cli(['reserve', 'lock', '--amount', '3.14159265358']);
    // ignore: avoid_print
    print('X1 case=cli-lock code=${lock.code} posts=${posts.length} err=${lock.err.trim()}');
    expect(lock.err, isNot(contains('insufficient')), reason: 'the lock plans from the figure balance printed');
    expect(lock.code, 0, reason: lock.err);
    expect(lock.out, startsWith('lock  id='));
    expect(posts, hasLength(1), reason: 'the funded lock posted its one body to the node');
    expect('${posts.single['kind']}', 'lock');
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('Z10 (CA P3-1, X20): a non-vault lock leaf with no unlock stays out of Spendable and the vault read holds nothing twice', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    // 4 SHE of free notes and a posted lock leaf of pi that is not a vault
    // lock and has no unlock: it is locked (lockNoteIsLocked), so it is out
    // of the send pool before the vault read, and the read holds nothing
    // twice. A usable lock note is an opened one, which the rule skips: the
    // hold is 0 by construction (CA r5 P3-1: the leaf is not counted).
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    final locked = sealedNoteOn(from, seed, kPiSheNanos, height: height)..['kind'] = 'lock';
    for (final n in [free, locked]) {
      ledger.rememberNote(n);
      pool.addLive(n, height);
    }
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final before = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    // The GUI vault read (main.dart _syncVaults) clears the snapshot hold.
    ledger.clearSnapshotStakeHold(vault);
    final held = _heldNanos(ledger, id);
    final after = ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    final plan = ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    // ignore: avoid_print
    print('Z10 before=$before held=$held after=$after plan=$plan');
    expect(before, BigInt.from(4 * kUnitsPerShe), reason: 'the free notes; the locked leaf is out');
    expect(held, BigInt.zero, reason: 'no lock note a send cannot draw is held twice');
    expect(after, before, reason: 'the vault read takes nothing a send can use off Spendable');
    expect(plan, after, reason: 'what a send can use is the figure');
  });

  // Z13 (X20, CA r5): the vault read clears the restored snapshot stake
  // hold. A snapshot naming more stake than this book's lock notes cover
  // holds the uncovered part before the read; after the read the stake is
  // the lock notes (already out of the send pool) and nothing is held.
  test('Z13: the vault read clears the restored snapshot hold: held before the read, 0 after, the figure equal to the planner both times', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    // 4 SHE of free notes and one vault lock note of pi; the saved snapshot
    // names 2 pi of stake, so pi of it has no lock note in this book.
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    final stake = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    for (final n in [free, stake]) {
      ledger.rememberNote(n);
      pool.addLive(n, height);
    }
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final opened = BigInt.from(4 * kUnitsPerShe);
    BigInt shown() => ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    BigInt plan() => ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);
    expect(shown(), opened, reason: 'control: the free notes; the vault lock note is out');
    expect(_heldNanos(ledger, id), BigInt.zero, reason: 'control: nothing held before the restore');

    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    final reserve = ShearReserve();
    reserve.installRemembered(ledger, {'dest': vault, 'staked': 2 * kPiSheNanos, 'idle': 0, 'joined': true});
    final heldBefore = _heldNanos(ledger, id);
    final shownBefore = shown();
    final planBefore = plan();
    // ignore: avoid_print
    print('Z13 held-before=$heldBefore shown-before=$shownBefore plan-before=$planBefore');
    expect(heldBefore, BigInt.from(kPiSheNanos), reason: 'the restored hold is the stake no lock note covers');
    expect(shownBefore, opened - BigInt.from(kPiSheNanos), reason: 'the hold is off the figure');
    expect(planBefore, shownBefore, reason: 'what a send can use is the figure');

    // The GUI vault read (main.dart _syncVaults): the public view, the stake
    // from this wallet's lock notes, then the clear.
    reserve.applyRemotePortal(vault, {'chainEpoch': 1, 'chainEpochStartMs': 1700000000000});
    ownPortalFigures(reserve, ledger, vault);
    ledger.clearSnapshotStakeHold(vault);
    final heldAfter = _heldNanos(ledger, id);
    // ignore: avoid_print
    print('Z13 held-after=$heldAfter shown-after=${shown()} plan-after=${plan()}');
    expect(heldAfter, BigInt.zero, reason: 'the vault read clears the restored hold');
    expect(shown(), opened, reason: 'the figure after the read');
    expect(plan(), shown(), reason: 'what a send can use is the figure');
  });

  // W2 (VS r9 P3-1, combined-1120 round 11): the restored hold only falls.
  // A lock note this book counted as stake is reorged out: its lock is not in
  // the chain the wallet follows, so that pi is not locked on chain now. The
  // saved snapshot was taken before the reorg and still names it, so it
  // cannot raise the hold back. The part no lock note covered stays held
  // (that stake is still locked on chain), and nothing more.
  test('W2: the restored hold only falls: a lock note reorged after the bind does not raise it', () {
    final id = createIdentity();
    final seed = seedOf(id);
    final pool = SealedNotePool();
    final ledger = ShearLedger(pool: pool)..bindIdentity(id);
    pool.follow = ledger;
    ledger.spendSeed = seed;
    final from = ledger.allocateReceiveDest(id.address, paymentCode: id.paymentCode);
    const height = 1;
    final free = sealedNoteOn(from, seed, 4 * kUnitsPerShe, height: height);
    final stake = sealedNoteOn(from, seed, kPiSheNanos, height: height)
      ..['kind'] = 'lock'
      ..['vaultLock'] = true;
    for (final n in [free, stake]) {
      ledger.rememberNote(n);
      pool.addLive(n, height);
    }
    final deep = height + ShearLedger.spendableConfirmations;
    final ready = fs1ReadyHeight(height)! - 1;
    final at = deep > ready ? deep : ready;
    ledger.noteLiveHeight(at);
    ledger.settleTo(at);
    ledger.scanToTip();
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    final opened = BigInt.from(4 * kUnitsPerShe);
    final pi = BigInt.from(kPiSheNanos);
    BigInt shown() => ledger.displayedSpendableNanos(id.address, paymentCode: id.paymentCode);
    BigInt plan() => ledger.plannerSelectableNanos(id.address, paymentCode: id.paymentCode);

    final vault = vaultDest(id.address, viewKey: id.viewKey)!;
    final reserve = ShearReserve();
    reserve.installRemembered(ledger, {'dest': vault, 'staked': 2 * kPiSheNanos, 'idle': 0, 'joined': true});
    expect(_heldNanos(ledger, id), pi, reason: 'control: the restored hold is the stake no lock note covers');
    expect(shown(), opened - pi, reason: 'control: the hold is off the figure');

    // The book's lock note is reorged out.
    final row = ledger.notes.firstWhere((n) => '${n['kind']}' == 'lock');
    row['reorged'] = true;
    final planAfter = plan();
    final shownAfter = shown();
    final heldAfter = _heldNanos(ledger, id);
    // ignore: avoid_print
    print('W2 held-after=$heldAfter shown-after=$shownAfter plan-after=$planAfter');
    expect(heldAfter, pi, reason: 'the hold does not rise: only the stake no lock note covered is held');
    expect(shownAfter, opened - pi, reason: 'the figure drops nothing more');
    expect(planAfter, shownAfter, reason: 'what a send can use is the figure');
  });
}

/// Z13: the reserve hold this ledger carries (every dest), as its follow
/// export names it.
BigInt _heldNanos(ShearLedger ledger, ShearIdentity id) {
  final raw = ledger.exportCreditFollow(restFrame: id.address, paymentCode: id.paymentCode, full: false)['reserveHeld'];
  var sum = BigInt.zero;
  for (final v in (raw as Map).values) {
    sum += BigInt.parse('$v');
  }
  return sum;
}
