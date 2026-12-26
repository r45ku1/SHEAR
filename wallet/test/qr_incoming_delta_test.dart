// What waits, asked again on one link (PROT P2-1, CA P2-2, FUX P2-1; WH P3-2). The node sends each
// transaction once on a link, then only what is new, and in the end of each answer the digests of
// what it sent before that is gone (sentinel/src/wallet_service.js waitingFrames). The wallet's
// poll (lib/qr/qr_incoming_poll.dart) keeps its view of the link to match: what was opened stays
// opened, what is gone goes, and a link that breaks that (a transaction sent twice, a digest named
// gone that it never sent, more than a fresh block holds) is lying: nothing is shown, and the link
// is dialled again. The work on the UI isolate is one step for each item new or gone: none at all
// for a round with nothing new, and the digests that key the view are made in the job, off the UI
// isolate.
//
// The trial decryption is a stand-in here (QrIncomingPoll run): the items are shapes only.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_block.dart';
import 'package:shear_wallet/qr/qr_incoming_poll.dart';
import 'package:shear_wallet/qr/qr_keys.dart';
import 'package:shear_wallet/qr/qr_networks.dart';
import 'package:shear_wallet/qr/qr_private_codes.dart';
import 'package:shear_wallet/qr/qr_wallet_ledger.dart';
import 'package:shear_wallet/qr/qr_wire.dart';

final Uint8List _book = QrNetwork.regtest(genesisTimeMs: BigInt.from(1797574232000)).book;
final Uint8List _ct = Uint8List(qrDeliveryCtBytes);

/// The `i`th claim-shaped item: a core of a claim's length that names `i`, one ciphertext.
Map<String, Object?> _item(int i) => {
      'kind': qrKindClaim,
      'core': Uint8List(qrClaimCoreLen)
        ..[0] = i & 0xff
        ..[1] = i >> 8,
      'cts': [_ct],
    };

/// The digest the stand-in job gives the `i`th item.
Uint8List _digest(int i) => Uint8List(48)
  ..[0] = i & 0xff
  ..[1] = i >> 8
  ..[47] = 0xd1;

Uint8List _page(List<Map<String, Object?>> items) => qrWireEncode({'t': QrWaitingMsg.waiting, 'tip': 5, 'items': items});
Uint8List _end(int count, [List<Uint8List> gone = const []]) => qrWireEncode({'t': QrWaitingMsg.waitingEnd, 'tip': 5, 'count': count, 'gone': gone});

/// The frames of an answer that lists `items` new, in pages of 1,000, and names `gone`.
List<Uint8List> _answer(List<int> items, [List<int> gone = const []]) => [
      for (var i = 0; i < items.length; i += 1000) _page([for (final k in items.skip(i).take(1000)) _item(k)]),
      _end(items.length, [for (final k in gone) _digest(k)]),
    ];

/// One link that answers each getWaiting with the next of `answers`, read by the real reader.
class _Scripted implements QrWaitingSource {
  _Scripted(this.answers);
  final List<List<Uint8List>> answers;
  int _at = 0;
  @override
  Future<QrWaitingAnswer> waiting() async {
    final reader = QrWaitingReader();
    QrWaitingAnswer? got;
    for (final f in answers[_at++]) {
      got = reader.take(f);
    }
    return got!;
  }
}

void main() {
  final skip = Platform.environment['SHEAR_QR_WALLET_LIB'] == null ? 'needs the wallet native library (SHEAR_QR_WALLET_LIB)' : null;

  test('the end names what is gone, as whole digests, in the answer; the bounds are a fresh block\'s', () {
    final r = QrWaitingReader();
    expect(r.take(_page([_item(1)])), isNull);
    final got = r.take(_end(1, [_digest(7), _digest(9)]))!;
    expect([got.tip, got.items.length, [for (final g in got.gone) g[0]]], [5, 1, [7, 9]]);
    final none = QrWaitingReader().take(_end(0))!;
    expect([none.items, none.gone], [isEmpty, isEmpty]);
    expect(qrWaitingMaxBytes, 48 * 1024 * 1024, reason: 'params.js MAX_FRESH_BLOCK_BYTES');
  });

  group('one link, asked again (QrIncomingPoll)', () {
    // The stand-in job: each item's digest from the number its core names, and the jobs it ran.
    final jobs = <int>[];
    Future<List<QrWaitingSeen?>> run(QrWaitingJob job) async {
      jobs.add(job.items.length);
      return [
        for (final it in job.items) QrWaitingSeen(_digest((it['core'] as Uint8List)[0] | (it['core'] as Uint8List)[1] << 8), const [], const []),
      ];
    }

    QrWalletLedger ledger() => QrWalletLedger(keys: QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x61), codes: QrPrivateCodes.fresh(birth: 0), book: _book);

    test('a fresh answer is one step an item on the UI isolate, keyed in the job; a round with nothing new is no step and no job; one gone is one step', () async {
      jobs.clear();
      const n = 8080;
      final all = [for (var i = 0; i < n; i++) i];
      final link = _Scripted([_answer(all), _answer([]), _answer([], [5]), _answer([])]);
      final poll = QrIncomingPoll(run: run);
      final l = ledger();
      final t1 = await poll.tick(l, link);
      expect([t1.asked, t1.failed], [true, false]);
      expect(jobs, [n], reason: 'one job for the new items, off the UI isolate');
      expect(poll.uiItems, n, reason: 'one step an item, no more');
      expect(poll.opened, n);
      for (var round = 0; round < 2; round++) {
        final t = await poll.tick(l, link);
        expect([t.asked, t.failed, t.changed], [true, false, false]);
        expect(jobs, [n], reason: 'nothing new: no job');
        expect(poll.uiItems, round == 0 ? 0 : 1, reason: round == 0 ? 'nothing new: no step at all' : 'one gone: one step');
        expect(poll.fault, isNull);
      }
      final t4 = await poll.tick(l, link);
      expect([t4.failed, poll.uiItems, jobs], [false, 0, [n]]);
    }, skip: skip);

    test('a link that sends a transaction it sent before, or names gone what it never sent or sent and named gone already, is lying: nothing shown, failed', () async {
      final poll = QrIncomingPoll(run: run);
      final l = ledger();
      for (final (why, answers) in [
        ('sent again', [_answer([1, 2]), _answer([2])]),
        ('twice in one answer', [_answer([3, 3])]),
        ('gone, never sent', [_answer([1]), _answer([], [9])]),
        ('gone twice', [_answer([1, 2]), _answer([], [2]), _answer([], [2])]),
      ]) {
        final link = _Scripted(answers);
        QrIncomingTick? last;
        for (var i = 0; i < answers.length; i++) {
          last = await poll.tick(l, link);
        }
        expect([last!.asked, last.failed], [true, true], reason: why);
        expect(poll.fault, 'qr_wallet_answer', reason: why);
        expect(poll.all, isEmpty, reason: why);
      }
    }, skip: skip);

    test('a link whose view the wallet let go (a ledger with no book) is not asked again as if it were whole: it is dialled again', () async {
      final poll = QrIncomingPoll(run: run);
      final l = ledger();
      final bare = QrWalletLedger(keys: QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x61), codes: QrPrivateCodes.fresh(birth: 0));
      final link = _Scripted([_answer([1, 2]), _answer([3])]);
      expect((await poll.tick(l, link)).failed, isFalse);
      final t2 = await poll.tick(bare, link);
      expect([t2.asked, t2.failed, poll.fault], [false, true, 'no_book'], reason: 'what the link was sent is let go: the link is out of step');
      final t3 = await poll.tick(l, link);
      expect([t3.asked, t3.failed], [false, true], reason: 'not read as a whole view: it would lack 1 and 2');
      expect(poll.all, isEmpty);
      // A link that was never asked loses nothing: a ledger with no book on it is no fault of the link.
      final fresh = _Scripted([_answer([1])]);
      expect((await poll.tick(bare, fresh)).failed, isFalse);
      expect((await poll.tick(l, fresh)).failed, isFalse);
      expect(poll.uiItems, 1);
    }, skip: skip);

    test('what one link holds stays within a fresh block over all its answers: past it the link is lying', () async {
      final poll = QrIncomingPoll(run: run);
      final l = ledger();
      // 8,080 claim-shaped items of 6,229 bytes are the most that 48 MiB holds.
      final link = _Scripted([_answer([for (var i = 0; i < 4040; i++) i]), _answer([for (var i = 4040; i < 8080; i++) i]), _answer([8080])]);
      expect((await poll.tick(l, link)).failed, isFalse);
      expect((await poll.tick(l, link)).failed, isFalse, reason: 'at the bound');
      expect((await poll.tick(l, link)).failed, isTrue, reason: 'one more is past it');
      // A new link (another source) starts again from nothing.
      final fresh = _Scripted([_answer([1])]);
      expect((await poll.tick(l, fresh)).failed, isFalse);
      expect(poll.uiItems, 1);
    }, skip: skip);

    // PA P2-1 (round 2): a private code made or entered is no network event: the link is kept and
    // asked as before, at its time. Nor is it any work: every key was tried on what the link sent
    // (qr_private_codes.dart), so a payment to a code not made here yet shows from the first.
    test('a payment to a private code not made here yet shows at once; the code made while the link lists it keeps the link, asked as before, and opens nothing again', () async {
      // The stand-in job: item 2 makes a note that only the second of the wallet's keys (slot 1) opens.
      final slotsSeen = <int>[];
      Future<List<QrWaitingSeen?>> runSlots(QrWaitingJob job) async {
        slotsSeen.add(job.delivery.length);
        return [
          for (final it in job.items)
            () {
              final k = (it['core'] as Uint8List)[0] | (it['core'] as Uint8List)[1] << 8;
              final opens = k == 2 && job.delivery.length >= 2;
              return QrWaitingSeen(_digest(k), const [], [if (opens) QrWaitingOpened(Uint8List(48)..[0] = 0xc2, BigInt.from(700), Uint8List(48), Uint8List(0))]);
            }(),
        ];
      }

      for (final codes in [QrPrivateCodes.fresh(birth: 0), QrPrivateCodes.restored(birth: 0)]) {
        slotsSeen.clear();
        final poll = QrIncomingPoll(run: runSlots);
        final l = QrWalletLedger(keys: QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x61), codes: codes, book: _book);
        final link = _Scripted([_answer([1, 2]), _answer([]), _answer([3])]);
        final t1 = await poll.tick(l, link);
        expect([t1.asked, t1.failed], [true, false]);
        expect([for (final w in poll.all) w.amount], [BigInt.from(700)], reason: 'the payment to the code not made here yet');
        expect(slotsSeen, [9], reason: 'the main key and all 8 private code keys');
        final before = l.codes.scanSlots(l.height + 1);
        l.codes.make(l.keys, height: l.height);
        expect(l.codes.scanSlots(l.height + 1), before, reason: 'the keys tried are the same');
        final t2 = await poll.tick(l, link);
        expect([t2.asked, t2.failed, t2.changed, poll.fault], [true, false, false, null], reason: 'the link is asked as before');
        expect(link._at, 2, reason: 'the same link, asked once more, no other ask');
        expect(slotsSeen, [9], reason: 'nothing is opened again for the code');
        expect(poll.all.length, 1, reason: 'still listed, still shown');
        final t3 = await poll.tick(l, link);
        expect([t3.asked, t3.failed, poll.fault], [true, false, null]);
        expect(slotsSeen, [9, 9], reason: 'the new item, with the same keys');
        expect(poll.all.length, 1);
      }
    }, skip: skip);
  });
}
