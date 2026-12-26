// A private code and a restore (P0, 25 Dec 2026). What a wallet holds is what the chain says its
// seed holds (C-519): a wallet put back from a backup shows the same sum as the device the
// backup was saved on, whatever that device did after the backup.
//
// The walk: a wallet at the tip saves a backup (shewall.bin, through the real export). After
// that it makes a private code, and is paid on that code. A new device takes the backup in
// (the real import), opens the wallet from what the backup held, and follows the same chain to
// the tip. Its sum must be the old device's sum.
//
// Over the real ShearSession backup form, qrOpenWallet, QrWalletController and QrWalletSync, on
// a chain the test makes and a stand-in node on the wallet's own machine.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_open_wallet.dart';
import 'package:shear_wallet/qr/qr_pay_code.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrWalletBlock;
import 'package:shear_wallet/qr/qr_wallet_controller.dart';
import 'package:shear_wallet/qr/qr_wallet_sync.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_session.dart';

import 'support/qr_old_wallet_file.dart';
import 'support/qr_test_chain.dart';

const _pw = 'correct-horse';

/// The node of a walk, which says the first block of each range of blocks it was asked for, in order.
class _Node extends TestNode {
  _Node(super.chain);
  final List<int> scans = [];
  @override
  Future<List<QrWalletBlock>> scan(int from) {
    scans.add(from);
    return super.scan(from);
  }
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('qr-code-restore-'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  // The wallet of `id` opened from what `session` holds, as the app opens it (main.dart _qrJoin).
  QrOpenWallet open(ShearIdentity id, ShearSession session, TestNode node) => qrOpenWallet(
        seed: id.seedBytes,
        network: testRegtest,
        saved: session.qrState,
        nodes: () => [const QrNodeAddress('own', 30604, ownMachine: true)],
        save: (state) async => session.qrState = jsonDecode(jsonEncode(state)) as Map<String, dynamic>,
        connect: (_) async => node,
        hash: (_) => null,
        nowMs: () => testNow,
        restored: session.rememberedRestore,
        prove: testProve,
      );

  // The backup of `from` saved to a file and taken in by a new device.
  Future<ShearSession> backupAndRestore(ShearSession from, ShearIdentity id, String name) async {
    final file = await exportEncryptedShewall(
      identity: id,
      ledger: ShearLedger()..bindIdentity(id),
      password: _pw,
      dest: File('${dir.path}/$name-shewall.bin'),
      flux: from.fluxBackup(),
    );
    final to = ShearSession(store: File('${dir.path}/$name-new.json'));
    final back = await importEncryptedShewall(src: file, password: _pw, ledger: ShearLedger(), onFlux: to.applyFluxBackup);
    expect(back.seedHex, id.seedHex);
    return to;
  }

  // The walk up to the restore. The old device reaches the tip; `codeFirst` says whether it makes its
  // private code before the backup is saved or after. Then it is paid `amount` on that code, three
  // blocks go by, and it shows the payment. What comes back: the node, the code, and the new
  // device's session as the backup left it.
  Future<({_Node node, TestChain chain, ShearIdentity id, ShearSession restored, String code, BigInt amount, QrOpenWallet old, QrWalletController payer, ShearSession oldSession})>
      walk({required bool codeFirst, int pays = 1, BigInt? each, String? shares}) async {
    final payerKeys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x51);
    final chain = testChainWith(payerKeys, [for (var i = 0; i < 2 * pays; i++) testShe * BigInt.from(3)]);
    final node = _Node(chain);
    final payer = testController(testSync(payerKeys), node);
    await payer.round();
    expect(payer.phase, QrWalletPhase.atTip);

    final id = createIdentity(Uint8List(32)..[0] = 0x77);
    final oldSession = ShearSession(store: File('${dir.path}/old.json'));
    final old = open(id, oldSession, node);
    await old.controller.round();
    expect(old.controller.phase, QrWalletPhase.atTip);
    await old.controller.saveState();
    final ledger = old.controller.sync.ledger;
    ShearSession? restored;
    if (!codeFirst) restored = await backupAndRestore(oldSession, id, 'b');
    // Closure, "Create a private code": the code is made and the wallet file saved.
    final made = ledger.codes.make(old.keys, height: ledger.height);
    await old.controller.codesChanged();
    expect(old.controller.phase, QrWalletPhase.atTip, reason: 'nothing is read again for a code made');
    if (codeFirst) restored = await backupAndRestore(oldSession, id, 'b');
    expect(restored!.qrState, isNotNull, reason: 'the backup holds the wallet state');

    if (shares != null) await old.controller.importMinedShares(shares);
    final one = each ?? testShe;
    final amount = one * BigInt.from(pays);
    for (var i = 0; i < pays; i++) {
      await payer.send(to: qrDecodePayCode(made.text), amount: one, fee: testLevy, book: testBook, prove: testProve);
    }
    node.mine();
    chain.empty(chain.height + 3);
    await old.controller.round();
    await payer.round();
    expect(testHeld(old.controller.sync.ledger), amount, reason: 'the old device holds what was paid to its private code');
    return (node: node, chain: chain, id: id, restored: restored, code: made.text, amount: amount, old: old, payer: payer, oldSession: oldSession);
  }

  // Every note a wallet holds, as the chain placed it and spent it.
  List<String> notesOf(QrOpenWallet w) => [
        for (final n in w.controller.sync.ledger.notes) '${n.height}/${n.position} ${n.value} slot ${n.slot} spent ${n.spentAt}',
      ];

  // The restored device shows what the old device shows: every note, and every figure.
  void expectSame(QrOpenWallet fresh, QrOpenWallet old) {
    expect(notesOf(fresh), notesOf(old), reason: 'the same notes, spent in the same blocks');
    final a = fresh.controller, b = old.controller;
    expect(a.phase, QrWalletPhase.atTip);
    expect(b.phase, QrWalletPhase.atTip);
    expect([a.spendable, a.pending, a.anchoring, a.locked, a.claimable], [b.spendable, b.pending, b.anchoring, b.locked, b.claimable], reason: 'the same figures');
  }

  // Rounds until the wallet stands at the tip (a chain read again takes a round of its own).
  Future<void> atTip(QrOpenWallet w, TestChain chain) async {
    for (var i = 0; i < 100 && (i == 0 || w.controller.phase != QrWalletPhase.atTip); i++) {
      // A round asked for while another runs does nothing: the one that runs is waited for.
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 20));
      await w.controller.round();
    }
    expect(w.controller.phase, QrWalletPhase.atTip);
    expect(w.controller.sync.ledger.height, chain.height);
  }

  const whole = 'the restored wallet holds what the chain says its seed holds';

  List<int> listed(QrOpenWallet w) => [for (final c in w.controller.sync.ledger.codes.list(w.keys)) c.slot];

  // Closure, "Enter" or "Create", on a wallet at the tip: `change` takes the code. Every key was tried
  // on every block already, so the node is asked for no block again and the sum stays.
  Future<void> expectNothingReadAgain(QrOpenWallet w, ShearSession session, _Node node, void Function() change) async {
    final c = w.controller, sum = c.spendable, held = testHeld(c.sync.ledger), saved = session.qrState!['codes'];
    expect(sum, isNotNull, reason: 'control: at the tip');
    node.scans.clear();
    final phases = <QrWalletPhase>{};
    void heard() => phases.add(c.phase);
    c.addListener(heard);
    change();
    final changed = c.codesChanged();
    expect([c.phase, c.spendable, c.readingAgain], [QrWalletPhase.atTip, sum, false], reason: 'while the file is being saved');
    await changed;
    expect(session.qrState!['codes'], isNot(saved), reason: 'the file has the code');
    for (var i = 0; i < 3; i++) {
      await c.round();
      expect([c.phase, c.spendable, testHeld(c.sync.ledger)], [QrWalletPhase.atTip, sum, held]);
    }
    c.removeListener(heard);
    expect(node.scans, isEmpty, reason: 'no block is read again');
    expect(phases.difference({QrWalletPhase.atTip}), isEmpty);
  }

  test('a backup saved before a private code was made: the restored wallet finds what was paid to that code', () async {
    final w = await walk(codeFirst: false);
    final fresh = open(w.id, w.restored, w.node);
    expect(listed(fresh), isEmpty, reason: 'control: the backup knows of no code');
    await atTip(fresh, w.chain);
    expect(testHeld(fresh.controller.sync.ledger), w.amount, reason: whole);
    expect(listed(fresh), [1], reason: 'the code was paid, so it was made: 1 of 8 made');
    // Closure, "Create": the next code, not the one already given out.
    final ledger = fresh.controller.sync.ledger;
    final next = ledger.codes.make(fresh.keys, height: ledger.height);
    expect(next.slot, 2);
    expect(next.text, isNot(w.code));
    // And the wallet file keeps the list.
    await fresh.controller.codesChanged();
    expect(listed(open(w.id, w.restored, w.node)), [1, 2]);
  }, skip: skip);

  test('a backup saved after the code was made holds the code: the restored wallet finds the payment', () async {
    final w = await walk(codeFirst: true);
    final fresh = open(w.id, w.restored, w.node);
    await atTip(fresh, w.chain);
    expect(testHeld(fresh.controller.sync.ledger), w.amount, reason: whole);
  }, skip: skip);

  test('the code entered on the restored wallet before it reads the block of the payment: found', () async {
    final w = await walk(codeFirst: false);
    final fresh = open(w.id, w.restored, w.node);
    fresh.controller.sync.ledger.codes.enter(fresh.keys, w.code);
    await fresh.controller.saveState();
    await atTip(fresh, w.chain);
    expect(testHeld(fresh.controller.sync.ledger), w.amount, reason: whole);
  }, skip: skip);

  test('the code entered on the restored wallet at the tip (Closure, Enter): its payment is there already, and no block is read again', () async {
    final w = await walk(codeFirst: false);
    final fresh = open(w.id, w.restored, w.node);
    await atTip(fresh, w.chain);
    expect(testHeld(fresh.controller.sync.ledger), w.amount, reason: whole);
    final codes = fresh.controller.sync.ledger.codes;
    // The code that was paid is listed already: entered, it is the same one.
    expect(codes.enter(fresh.keys, w.code).fromHeight, 0, reason: 'the screen says: Searched from block 0');
    expect(listed(fresh), [1]);
    // One that was never paid.
    final third = qrEncodePayCode(qrPrivatePayCode(fresh.keys, 3));
    await expectNothingReadAgain(fresh, w.restored, w.node, () => expect(codes.enter(fresh.keys, third).slot, 3));
    expect(listed(fresh), [1, 3]);
  }, skip: skip);

  test('a code made on the restored wallet at the tip (Closure, Create): the next one, and no block is read again', () async {
    final w = await walk(codeFirst: false);
    final fresh = open(w.id, w.restored, w.node);
    await atTip(fresh, w.chain);
    final ledger = fresh.controller.sync.ledger;
    await expectNothingReadAgain(fresh, w.restored, w.node, () => expect(ledger.codes.make(fresh.keys, height: ledger.height).slot, 2));
    expect(listed(fresh), [1, 2]);
    expect(testHeld(ledger), w.amount, reason: whole);
  }, skip: skip);

  test('a code made on the old device and never paid is not listed on the restored wallet, and Create gives that same code', () async {
    final w = await walk(codeFirst: false);
    final second = w.old.controller.sync.ledger.codes.make(w.old.keys, height: w.chain.height);
    expect(second.slot, 2, reason: 'control');
    final fresh = open(w.id, w.restored, w.node);
    await atTip(fresh, w.chain);
    expect(listed(fresh), [1]);
    expect(fresh.controller.sync.ledger.codes.make(fresh.keys, height: w.chain.height).text, second.text, reason: 'the seed makes the same code');
  }, skip: skip);

  test('a wallet already hit: its file says the code is tried from block 0, the blocks were never read with it; opened again it is healed', () async {
    final w = await walk(codeFirst: false);
    final first = open(w.id, w.restored, w.node);
    await atTip(first, w.chain);
    first.controller.sync.ledger.codes.enter(first.keys, w.code);
    await first.controller.saveState();
    // The file as v11.3.0 left it. The wallet is opened again from it, as after an update.
    w.restored.qrState = testUntriedFile(w.restored.qrState!);
    final again = open(w.id, w.restored, w.node);
    expect(testHeld(again.controller.sync.ledger), BigInt.zero, reason: 'control: the payment is not in the file');
    expect(listed(again), [1], reason: 'control: the code is');
    await atTip(again, w.chain);
    expect(testHeld(again.controller.sync.ledger), w.amount, reason: whole);
    // And it can be spent: a send from it is built, taken by the node and lands.
    w.chain.empty(w.chain.height + 16);
    await atTip(again, w.chain);
    expect(again.controller.spendable, w.amount);
    final payerCode = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x51), addressIndex: 0);
    await again.controller.send(to: payerCode, amount: testShe ~/ BigInt.two, fee: testLevy, book: testBook, prove: testProve);
    w.node.mine();
    w.chain.empty(w.chain.height + 3);
    await atTip(again, w.chain);
    expect(testHeld(again.controller.sync.ledger), w.amount - testShe ~/ BigInt.two - testLevy, reason: 'the change of the send');
  }, skip: skip);

  test('a restore from the seed alone tries all 8 codes from the first block, in one read: the code that was paid is listed, and Create gives the next', () async {
    final w = await walk(codeFirst: false);
    final seedOnly = ShearSession(store: File('${dir.path}/seed.json'))..rememberedRestore = true;
    final fresh = open(w.id, seedOnly, w.node);
    expect(fresh.controller.sync.ledger.codes.isRestored, isTrue);
    expect(listed(fresh), isEmpty);
    w.node.scans.clear();
    await atTip(fresh, w.chain);
    expect(testHeld(fresh.controller.sync.ledger), w.amount, reason: whole);
    expect(w.node.scans.toSet().length, w.node.scans.length, reason: 'each range of blocks was asked for once: ${w.node.scans}');
    expect(listed(fresh), [1], reason: '1 of 8 made');
    expect(fresh.controller.sync.ledger.codes.make(fresh.keys, height: w.chain.height).slot, 2);
  }, skip: skip);

  test('paid on the private code and spent again by the old device: the restored wallet has the note, and has it spent', () async {
    final w = await walk(codeFirst: false, pays: 2);
    // The old device pays on from what its private code was paid (two notes in, one out and the change).
    w.chain.empty(w.chain.height + 16);
    await w.old.controller.round();
    final payerCode = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x51), addressIndex: 0);
    await w.old.controller.send(to: payerCode, amount: testShe ~/ BigInt.two, fee: testLevy, book: testBook, prove: testProve);
    w.node.mine();
    w.chain.empty(w.chain.height + 16);
    await w.old.controller.round();
    expect(notesOf(w.old).where((n) => n.contains('slot 1') && !n.endsWith('spent null')), isNotEmpty, reason: 'control: a note of the private code is spent');

    final fresh = open(w.id, w.restored, w.node);
    await atTip(fresh, w.chain);
    expectSame(fresh, w.old);
  }, skip: skip);

  test('a lock made by the old device from what its private code was paid: the restored wallet has the lock and the change', () async {
    final w = await walk(codeFirst: false, pays: 2, each: testShe * BigInt.two);
    w.chain.empty(w.chain.height + 16);
    await w.old.controller.round();
    await w.old.controller.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
    w.node.mine();
    w.chain.empty(w.chain.height + 16);
    await w.old.controller.round();
    expect(w.old.controller.locked, greaterThan(BigInt.zero), reason: 'control: the old device holds a lock');

    final fresh = open(w.id, w.restored, w.node);
    await atTip(fresh, w.chain);
    expectSame(fresh, w.old);
    expect(fresh.controller.sync.ledger.locks.live.length, w.old.controller.sync.ledger.locks.live.length);
  }, skip: skip);

  test('nothing of the wallet file is lost when the chain is read again: the shares brought in by hand, and a send on its way', () async {
    final id0 = createIdentity(Uint8List(32)..[0] = 0x77);
    final mined = testShares(QrWalletKeys.fromSeed(id0.seedBytes), 2, 0x33);
    final w = await walk(codeFirst: false, pays: 2, shares: mined.text);
    // The chain credits the two shares; the old device sends, and the wallet is closed before a block has the send.
    w.chain.add(credits: [
      for (final cm in mined.cms) {'amount': testShe, 'commitment': cm},
    ]);
    w.chain.empty(w.chain.height + 16);
    await w.old.controller.round();
    expect(w.old.controller.claimable, testShe * BigInt.two, reason: 'control');
    final payerCode = qrMainPayCode(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x51), addressIndex: 0);
    await w.old.controller.send(to: payerCode, amount: testShe ~/ BigInt.two, fee: testLevy, book: testBook, prove: testProve);
    await w.old.controller.saveState();
    expect(w.old.controller.handedTxs, hasLength(1), reason: 'control: one send on its way');

    // Its own file as a wallet of v11.3.0 wrote it: no word on which keys its blocks were tried with.
    final file = Map<String, dynamic>.from(w.oldSession.qrState!)..remove('tried');
    final session = ShearSession(store: File('${dir.path}/same.json'))..qrState = file;
    final same = open(w.id, session, w.node);
    expect(same.controller.sync.ledger.codesWhole, isFalse);
    await atTip(same, w.chain);
    expect(same.controller.sync.ledger.codesWhole, isTrue);
    expect(same.controller.claimable, testShe * BigInt.two, reason: 'the shares brought in by hand are still held');
    expect(same.controller.handedTxs, hasLength(1), reason: 'the send on its way is still known');
    expect(same.controller.spendable, w.old.controller.spendable, reason: 'and its notes are still held for it');
    // The block comes: the send has landed for both.
    w.node.mine();
    w.chain.empty(w.chain.height + 3);
    await w.old.controller.round();
    await atTip(same, w.chain);
    expect(same.controller.handedTxs, isEmpty);
    expectSame(same, w.old);
  }, skip: skip);

  // An earlier wallet's tick "I never made a private code" (gone: Owner, 25 Dec 2026). A backup of a
  // wallet that had it, whose blocks were read with the main key only, brings it to the new device.
  test('a backup of an earlier wallet with the tick "I never made a private code": the tick counts for nothing, the restored wallet finds what was paid', () async {
    final w = await walk(codeFirst: false);
    final before = ShearSession(store: File('${dir.path}/ticked.json'))..qrState = testUntriedFile(w.oldSession.qrState!, ticked: true);
    final to = await backupAndRestore(before, w.id, 'ticked');
    final fresh = open(w.id, to, w.node);
    expect(testHeld(fresh.controller.sync.ledger), BigInt.zero, reason: 'control: the payment is not in the backup');
    expect(fresh.controller.sync.ledger.codes.scanSlots(1), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
    await atTip(fresh, w.chain);
    expect(testHeld(fresh.controller.sync.ledger), w.amount, reason: whole);
    expectSame(fresh, w.old);
  }, skip: skip);

  // A vote still to cast is what the old device was asked for and had not finished. A wallet
  // restored from a backup hands nothing in by itself (as the Closure text says): put back
  // later, such a vote would be cast over the choice the old device has made since, for a levy.
  test('a backup carries no vote still to cast, like the send or lock being made by itself', () async {
    final id = createIdentity(Uint8List(32)..[0] = 0x78);
    final from = ShearSession(store: File('${dir.path}/votes.json'))
      ..qrState = {
        'v': 1,
        'chain': 'ab' * 48,
        'votes': [
          {'lock': 'cd' * 48, 'choice': 'up', 'tags': [1], 'ballot': 1, 'epoch': 0, 'fee': '1000'},
          // The record of a vote handed in with no answer: it casts nothing, and says what became of it.
          {'lock': 'cd' * 48, 'choice': 'up', 'ballot': 1, 'second': 0, 'sent': 1, 'was': 0, 'leaf': 3, 'hold': {'at': 7, 'voteIn': 0}},
        ],
        'coinGoal': {'kind': 'coins'},
        'ledger': {'height': 7},
      };
    final told = {'lock': 'cd' * 48, 'choice': 'up', 'ballot': 1, 'second': 0, 'sent': 1, 'was': 0, 'leaf': 3, 'hold': {'at': 7, 'voteIn': 0}};
    expect((from.fluxBackup()['qrState'] as Map)['votes'], [told]);
    final to = await backupAndRestore(from, id, 'votes');
    expect(to.qrState, isNotNull);
    expect(to.qrState!['votes'], [told], reason: 'a restored device casts no vote it was not asked for, and still says what became of one handed in');
    expect(to.qrState!.keys, isNot(contains('coinGoal')), reason: 'control: as before');
    expect(to.qrState!['ledger'], {'height': 7}, reason: 'the rest is carried as it was');
    // A backup written before this (it still names the votes) is read the same way.
    final old = ShearSession(store: File('${dir.path}/votes-old.json'))..applyFluxBackup({'v': 1, 'qrState': from.qrState});
    expect(old.qrState!['votes'], [told]);
    expect((from.qrState!['votes'] as List).length, 2, reason: 'the device that was asked keeps its own');
    // With nothing but votes to cast, no list is left.
    final only = ShearSession(store: File('${dir.path}/votes-only.json'))
      ..applyFluxBackup({
        'v': 1,
        'qrState': {
          ...from.qrState!,
          'votes': [(from.qrState!['votes'] as List).first],
        },
      });
    expect(only.qrState!.keys, isNot(contains('votes')));
  });

  test('a wallet opened from such a backup reads that record: it says that the vote may still land, and has none to cast', () async {
    final id = createIdentity(Uint8List(32)..[0] = 0x79);
    final node = _Node(testChainWith(QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x51), [testShe]));
    final from = ShearSession(store: File('${dir.path}/told.json'));
    final old = open(id, from, node);
    await atTip(old, node.chain);
    await old.controller.saveState();
    from.qrState = {
      ...from.qrState!,
      'votes': [
        {'lock': 'cd' * 48, 'choice': 'up', 'tags': [1], 'ballot': 1, 'epoch': 0, 'fee': '1000'},
        {'lock': 'cd' * 48, 'choice': 'up', 'ballot': 1, 'second': 0, 'sent': 1, 'was': 0, 'leaf': 3, 'hold': {'at': 25, 'voteIn': 0}},
      ],
    };
    expect(open(id, from, node).controller.votesQueued, 1, reason: 'control: the device that was asked still has it to cast');
    final fresh = open(id, await backupAndRestore(from, id, 'told'), node);
    expect(fresh.controller.votesQueued, 0);
    expect(fresh.controller.voteFaults, ['qr_vote_unanswered']);
  }, skip: skip);
}
