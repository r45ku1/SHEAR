// Round 11 of the review lanes (qr_hold_r11_test.dart), the rules that need names the code did not have
// then: what a Reserve action's hold keeps of its epoch, and the locks each action can be asked for with.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/qr/qr_keys.dart' show QrWalletKeys;
import 'package:shear_wallet/qr/qr_lock_book.dart' show QrOwnLock;
import 'package:shear_wallet/qr/qr_private_codes.dart' show qrMainPayCode;
import 'package:shear_wallet/qr/qr_send_panel.dart' show qrParseShe;
import 'package:shear_wallet/qr/qr_suite.dart' show QrError;
import 'package:shear_wallet/qr/qr_wallet_client.dart' show QrSubmitAnswer;
import 'package:shear_wallet/qr/qr_wallet_ffi.dart' show qrWalletOpenLibrary;
import 'package:shear_wallet/qr/qr_wallet_ledger.dart' show QrAnchorHold;

import 'support/qr_test_chain.dart';

class _LostNode extends TestNode {
  _LostNode(super.chain);
  bool lose = false;
  bool silent = false;

  @override
  Future<QrSubmitAnswer> submit(Map<String, Object?> item) async {
    if (silent) {
      asked.add(item);
      return Completer<QrSubmitAnswer>().future;
    }
    if (!lose) return super.submit(item);
    asked.add(item);
    throw QrError('qr_wallet_timeout');
  }
}

void main() {
  setUpAll(() {
    expect(Platform.environment['SHEAR_QR_WALLET_LIB'], isNotNull,
        reason: 'SHEAR_QR_WALLET_LIB is not set: point it at the wallet native library. These cases do not skip without it.');
    qrWalletOpenLibrary();
  });

  // Fails when the epoch is left out of the wallet file (QrAnchorHold.toJson or fromJson).
  test('VS-R11-3: the hold of a vote and of a withdrawal keeps its epoch in the wallet file', () {
    QrAnchorHold again(QrAnchorHold h) => QrAnchorHold.fromJson(jsonDecode(jsonEncode(h.toJson())))!;
    expect(again(const QrAnchorHold(at: 50, voteIn: 0)).voteIn, 0);
    expect(again(const QrAnchorHold(at: 50, withdrawIn: 2)).withdrawIn, 2);
    final old = QrAnchorHold.fromJson({'at': 50})!;
    expect([old.voteIn, old.withdrawIn], [null, null]);
  });

  // Fails when a lock with an unanswered action is offered for another one (locksFor without its look at
  // the kind), or for none.
  test('PA-R11-1: a lock whose stake claim got no answer is offered for that claim again, and for nothing else', () async {
    final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x78);
    final chain = testChainWith(keys, [qrParseShe('4')!, qrParseShe('2')!], others: []);
    final node = _LostNode(chain);
    final c = testController(testSync(keys), node);
    addTearDown(c.dispose);
    await c.round();
    await c.lock(locks: 1, unit: 0, fee: testLevy, book: testBook, prove: testProve);
    node.mine();
    chain.empty(72);
    await c.round();
    List<int> places(List<QrOwnLock> locks) => [for (final l in locks) l.position];
    final lock = c.locksFree.single.position;
    node.lose = true;
    await expectLater(c.reserve(mode: 'claim', lock: lock, fee: testLevy, book: testBook, prove: testProve),
        throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_wallet_timeout')));
    expect(places(c.locksFor('claim')), [lock]);
    expect([places(c.locksFor('vote')), places(c.locksFor('withdraw')), places(c.locksFree)], everyElement(isEmpty));
  });

  // Fail when a wait of the controller is not ended by dispose() (Future.timeout or Future.delayed in place
  // of _within and _pause), or when a closed wallet still saves (saveState or _saveKept without their look
  // at _disposed).
  group('a wallet that is closed leaves no timer running, writes nothing more and hands nothing in:', () {
    for (final (i, name) in const ['the save after a read is slow', 'the save before a hand-in is slow', 'the node does not answer a hand-in', 'the node said to wait'].indexed) {
      test(name, () async {
        final timers = <Timer>[];
        Iterable<Timer> running() => timers.where((t) => t.isActive);
        // Every timer started by what the wallet does; those of the test itself are not among them.
        final watched = Zone.current.fork(
            specification: ZoneSpecification(createTimer: (self, parent, zone, wait, end) {
          final t = parent.createTimer(zone, wait, end);
          timers.add(t);
          return t;
        }));
        Future<void> until(bool Function() done) async {
          for (var n = 0; n < 2000 && !done(); n++) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(done(), isTrue, reason: 'control: waited for');
        }

        final keys = QrWalletKeys.fromSeed(Uint8List(32)..[0] = 0x80 + i);
        final two = qrParseShe('2')!;
        final node = _LostNode(testChainWith(keys, [two, two]));
        var saves = 0;
        Completer<void>? slow = i == 0 ? Completer<void>() : null;
        final c = testController(testSync(keys), node, save: (_) async {
          saves += 1;
          await slow?.future;
        });
        Object? ended;
        final Future<void> doing;
        if (i == 0) {
          doing = watched.run(() => c.round());
          await until(() => saves == 1);
        } else {
          await c.round();
          if (i == 1) slow = Completer<void>();
          if (i == 2) node.silent = true;
          if (i == 3) node.answerOf = (_) => const QrSubmitAnswer(false, 'wallet_submit_rate');
          final before = saves;
          // The wait the node asks for is the one between claims, so that case has a credit to claim.
          if (i == 3) {
            final file = testShares(keys, 1, 0x66);
            await c.importMinedShares(file.text);
            node.chain.add(credits: [
              {'amount': testShe, 'commitment': file.cms.single},
            ]);
            await c.round();
          }
          doing = watched
              .run(() async => i == 3
                  ? await c.claimAll(fee: testLevy, book: testBook, prove: testProve)
                  : await c.send(to: qrMainPayCode(keys, addressIndex: 0), amount: qrParseShe('0.5')!, fee: testLevy, book: testBook, prove: testProve))
              .then<void>((_) {}, onError: (Object e) {
            ended = e;
          });
          await until(() => i == 1 ? saves > before : node.asked.isNotEmpty);
        }
        await until(() => running().isNotEmpty);
        final written = saves, asked = node.asked.length;
        c.dispose();
        expect(running(), isEmpty);
        await doing.timeout(const Duration(seconds: 5));
        if (i == 1 || i == 2) expect(ended, isNotNull, reason: 'the send is not said to have gone');
        slow?.complete();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(running(), isEmpty);
        expect(saves, written);
        expect(node.asked, hasLength(asked));
        await expectLater(c.saveState(), throwsA(isA<QrError>().having((e) => e.reason, 'reason', 'qr_wallet_file')));
        expect(saves, written);
      });
    }
  });
}
