// C-013: Spendable is only what a send can use (Raskul's standing rule).
//
// A send proves each input against a published anchor (crypto/admit_v3.js):
// a note minted at height h sits in an anchor only from inclusion height
// readyHeight(h) = ceil(h / 8) * 8 + 9 (ANCHOR_QUANTUM 8, K 9). The wallet
// counted a note Spendable at 9 confirmations (tip >= h + 8), so for up to
// seven blocks a note was painted Spendable while every send that picked it
// failed fs1_anchor (devnet-core stage 7, the restored-wallet send).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_admit.dart';
import 'package:shear_wallet/shear_fs1.dart';
import 'package:shear_wallet/shear_identity.dart';
import 'package:shear_wallet/shear_ledger.dart';
import 'package:shear_wallet/shear_vault_reward.dart' show hiddenChangeNote;

import 'support/she.dart';

Uint8List _seedOf(ShearIdentity id) => Uint8List.fromList([
      for (var i = 0; i < 32; i++) int.parse(id.seedHex.substring(i * 2, i * 2 + 2), radix: 16),
    ]);

void main() {
  const nanos = 300000000000; // 3 SHE

  Map<String, dynamic> sealedOn(String dest, Uint8List seed, int height) {
    final note = hiddenChangeNote(
      nanos,
      hash20FromAddress(dest)!,
      spendSeed: seed,
      admitBase: admitPub(admitBaseScalar(seed)),
    );
    expect(note, isNotNull, reason: 'a real sealed note');
    return {
      ...note!,
      'address': dest,
      'dest': dest,
      'kind': 'send',
      'nanos': nanos,
      'spendSeed': seed,
      'verified': true,
      'height': height,
    };
  }

  ShearLedger ledgerAt(ShearIdentity id, int tip) {
    final ledger = ShearLedger()..bindIdentity(id);
    ledger.noteLiveHeight(tip);
    ledger.settleTo(tip);
    return ledger;
  }

  int spendableUnits(ShearLedger ledger, ShearIdentity id) {
    ledger.recheckRestFrameSpendableNanos(id.address, paymentCode: id.paymentCode);
    return ledger.spendableOwnedNanos(id.address, paymentCode: id.paymentCode).toInt();
  }

  test('the ready height is the one crypto/admit_v3.js readyHeight gives', () {
    // Same table as crypto/fs1_ready_parity.test.js asserts against readyHeight().
    const table = {1: 17, 7: 17, 8: 17, 9: 25, 15: 25, 16: 25, 17: 33, 100: 113, 104: 113};
    for (final e in table.entries) {
      expect(fs1ReadyHeight(e.key), e.value, reason: 'h=${e.key}');
    }
    expect(fs1ReadyHeight(0), isNull);
    expect(kFs1AnchorQuantum, 8);
    expect(kFs1AnchorConfirmations, 9);
  });

  test('a sealed note 9 deep but in no anchor yet is not Spendable, and is once the next block can carry it', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final probe = ledgerAt(id, 17);
    final home = probe.homeDest(id.address, paymentCode: id.paymentCode);
    final note = sealedOn(home, seed, 9); // ready at inclusion height 25

    expect(spendableNote(note, tip: 17), isFalse, reason: '9 confirmations, no anchor holds it');
    expect(spendableNote(note, tip: 23), isFalse, reason: 'inclusion 24 < ready 25');
    expect(spendableNote(note, tip: 24), isTrue, reason: 'inclusion 25 = ready 25');
    // The header-depth path counts depth only: an unready note there is wait, not short.
    expect(spendableNote(note, tip: 17, ignoreConfs: true), isTrue);

    final early = ledgerAt(id, 17)..rememberNote(note);
    expect(spendableUnits(early, id), 0, reason: 'the painted Spendable never names an unprovable note');
    final ready = ledgerAt(id, 24)..rememberNote(Map<String, dynamic>.from(note));
    expect(spendableUnits(ready, id), nanos);
  });

  test('an unready note is Pending, so Spendable + Pending stays the whole', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (final tip in [17, 20, 23, 24, 30]) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(sealedOn(home, seed, 9));
      final spendable = spendableUnits(ledger, id);
      final pending = ledger.pendingNanos(id.address, paymentCode: id.paymentCode).toInt();
      expect(spendable + pending, nanos, reason: 'tip $tip: the note is in exactly one figure');
      expect(spendable, tip >= 24 ? nanos : 0, reason: 'tip $tip');
    }
  });

  // Owner card, 6 Dec 2026: a coin 9 deep that no anchor holds yet is on the
  // Anchoring line, not Unconfirmed (anchoring_display_test.dart). Each test
  // below still names every coin once, over all the home lines.
  int anchoringUnits(ShearLedger ledger, ShearIdentity id) =>
      ledger.anchoringIncomingSum(id.address, paymentCode: id.paymentCode).units.toInt();

  test('round 13 WH-R13-2: the home screen names an unready note replayed as a receive once, on one line', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (final tip in [10, 17, 20, 23]) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote(sealedOn(home, seed, 9)); // ready at inclusion 25
      final spendable = spendableUnits(ledger, id);
      final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
      final anchoring = anchoringUnits(ledger, id);
      final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
      expect(spendable, 0, reason: 'tip $tip: not ready');
      expect(unconfirmed + anchoring + pendingLine, nanos,
          reason: 'tip $tip: the home lines name the note once (Unconfirmed $unconfirmed, Anchoring $anchoring, Pending $pendingLine)');
      expect(anchoring, tip >= 17 ? nanos : 0, reason: 'tip $tip: 9 deep from tip 17');
    }
  });

  test('round 13 WH-R13-3: a round credit 9 deep stays Anchoring until an anchor can hold it', () {
    final id = createIdentity();
    for (final tip in [17, 23, 24]) {
      final ledger = ShearLedger()..bindIdentity(id);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.noteLiveHeight(tip);
      ledger.confirmRound(address: home, pot: she('1'), height: 9);
      ledger.settleTo(tip);
      // A history page without the round's row drops it at 9 confirmations
      // (the pending vortex keeps rows by confirmations, counted from the
      // verified tip settleTo just set); the immature credit is then the
      // coin's only record, and settleTo and the Unconfirmed sum must hold it
      // until an anchor can (admit_v3 readyHeight).
      ledger.adoptLiveHistory(ledger.payKey(home), [
        ShearTx(id: 'live-other', from: home, to: 'ssa1other', units: she('0.1'), kind: 'send', height: 2, confirmed: true),
      ]);
      expect(ledger.pendingTxs(id.address).where((t) => t.height == 9), isEmpty,
          reason: 'tip $tip: the round row is gone; only the immature credit is left');
      final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
      final anchoring = anchoringUnits(ledger, id);
      expect(unconfirmed, 0, reason: 'tip $tip: 9 deep, so not Unconfirmed');
      expect(anchoring, tip < 24 ? kUnitsPerShe : 0, reason: 'tip $tip: the credit at 9 is ready from inclusion 25');
      expect(spendableUnits(ledger, id), 0, reason: 'a bare round credit is never Spendable');
    }
  });

  test('round 13 WH-R13-3: an unproven read-page note 9 deep is named once, and never Spendable', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (final tip in [17, 20, 24]) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote({...sealedOn(home, seed, 9), 'readOpen': true, 'bodyProven': false});
      final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
      final anchoring = anchoringUnits(ledger, id);
      final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
      expect(spendableUnits(ledger, id), 0, reason: 'tip $tip: unproven');
      expect(unconfirmed + anchoring + pendingLine, nanos,
          reason: 'tip $tip: named once (Unconfirmed $unconfirmed, Anchoring $anchoring, Pending $pendingLine)');
      // Anchored but unproven (tip 24) waits on its proof: Unconfirmed, not Anchoring.
      if (tip >= 24) expect(anchoring, 0, reason: 'tip $tip: anchored, waiting on its proof');
    }
  });

  test('round 15 WH-R15-1: an unmined own note is named once, on the Pending line', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final ledger = ledgerAt(id, 20);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(Map<String, dynamic>.from(sealedOn(home, seed, 9))..remove('height'));
    final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
    final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
    expect(spendableUnits(ledger, id), 0, reason: 'unmined');
    expect(pendingLine, nanos, reason: 'own unmined change is the Pending line (change_height_test)');
    expect(unconfirmed + pendingLine, nanos, reason: 'named once (Unconfirmed $unconfirmed, Pending $pendingLine)');
  });

  test('round 17 S17-1: one unmined note hides one height-less row, not every equal row', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final ledger = ledgerAt(id, 20);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    ledger.rememberNote(Map<String, dynamic>.from(sealedOn(home, seed, 9))..remove('height'));
    // A second coin: a payout row on home that no block holds yet.
    ledger.mergeChainTx(ShearTx(
      id: 'withdraw-unmined',
      from: 'reserve',
      to: home,
      units: BigInt.from(nanos),
      kind: 'withdraw',
      confirmed: false,
    ));
    final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
    final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
    expect(pendingLine, nanos, reason: 'the own note is Pending');
    expect(unconfirmed + pendingLine, 2 * nanos,
        reason: 'two coins, once each (Unconfirmed $unconfirmed, Pending $pendingLine)');
  });

  test('round 17 S17-1: an unmined note on another dest does not hide a height-less row on home', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final ledger = ledgerAt(id, 20);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final other = ledger.newDest(id.address, paymentCode: id.paymentCode);
    expect(ledger.payKey(other), isNot(ledger.payKey(home)), reason: 'two dests');
    // No amount field: the Pending line counts it (by nanos) but no replayed
    // row stands for it, so only the dest match keeps it off the home row.
    ledger.rememberNote(Map<String, dynamic>.from(sealedOn(other, seed, 9))
      ..remove('height')
      ..remove('amount'));
    ledger.mergeChainTx(ShearTx(
      id: 'receive-unmined',
      from: 'someone',
      to: home,
      units: BigInt.from(nanos),
      kind: 'receive',
      confirmed: false,
    ));
    final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
    final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
    expect(pendingLine, nanos, reason: 'the note on the other dest is Pending');
    expect(unconfirmed + pendingLine, 2 * nanos,
        reason: 'two coins, once each (Unconfirmed $unconfirmed, Pending $pendingLine)');
  });

  test('round 15 CA P3-4: two equal unready notes in one block are two coins, each on one line', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final ledger = ledgerAt(id, 20);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final a = sealedOn(home, seed, 9);
    final b = sealedOn(home, seed, 9);
    expect(a['commit'], isNot(b['commit']), reason: 'two distinct notes');
    ledger.rememberNote(a);
    ledger.rememberNote(b);
    final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
    final anchoring = anchoringUnits(ledger, id);
    final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
    expect(unconfirmed + anchoring + pendingLine, 2 * nanos,
        reason: 'both coins, once each (Unconfirmed $unconfirmed, Anchoring $anchoring, Pending $pendingLine)');
  });

  test('round 15 VS15-P3-1: a Reserve withdraw payout 9 deep is Anchoring once, not Pending', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (final tip in [17, 20, 23]) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.rememberNote({...sealedOn(home, seed, 9), 'kind': 'withdraw'});
      ledger.mergeChainTx(ShearTx(
        id: 'withdraw-9',
        from: 'reserve',
        to: home,
        units: BigInt.from(nanos),
        kind: 'withdraw',
        height: 9,
        confirmed: true,
      ));
      final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
      final anchoring = anchoringUnits(ledger, id);
      final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
      expect(anchoring, nanos, reason: 'tip $tip: an incoming payout 9 deep is Anchoring');
      expect(unconfirmed, 0, reason: 'tip $tip: not also Unconfirmed');
      expect(pendingLine, 0, reason: 'tip $tip: not also Pending');
    }
  });

  test('round 15 S15-1: an immature credit and its note, with no incoming row, are named once', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (final tip in [17, 23]) {
      final ledger = ShearLedger()..bindIdentity(id);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      ledger.noteLiveHeight(tip);
      ledger.confirmRound(address: home, pot: BigInt.from(nanos), height: 9);
      ledger.settleTo(tip);
      ledger.adoptLiveHistory(ledger.payKey(home), [
        ShearTx(id: 'live-other', from: home, to: 'ssa1other', units: she('0.1'), kind: 'send', height: 2, confirmed: true),
      ]);
      // A note whose replayed row is not an incoming kind (kind 'change'), so
      // only the immature credit names the coin on the Unconfirmed line.
      ledger.rememberNote({...sealedOn(home, seed, 9), 'kind': 'change'});
      final unconfirmed = ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt();
      final anchoring = anchoringUnits(ledger, id);
      final pendingLine = ledger.unminedChangeNanos(id.address, paymentCode: id.paymentCode).toInt();
      expect(unconfirmed + anchoring + pendingLine, nanos,
          reason: 'tip $tip: named once (Unconfirmed $unconfirmed, Anchoring $anchoring, Pending $pendingLine)');
    }
  });

  test('a note minted on the quantum boundary is ready at exactly 9 confirmations', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final home = ledgerAt(id, 24).homeDest(id.address, paymentCode: id.paymentCode);
    final note = sealedOn(home, seed, 16); // ready at 25: tip 24 is 9 deep
    expect(spendableNote(note, tip: 23), isFalse);
    expect(spendableNote(note, tip: 24), isTrue);
  });

  test('the send pool draws only ready notes, so a send never meets fs1_anchor on a picked note', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    final ledger = ledgerAt(id, 20);
    final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
    final old = sealedOn(home, seed, 8); // ready 17
    final young = sealedOn(home, seed, 10); // 11 deep at 20, ready 25
    final pool = poolSpendableNotes({
      'notes': [old, young],
      'tip': 20,
      'confs': 9,
    });
    expect(pool.free.map((r) => r['i']).toList(), [0]);
    expect(pool.freeSum, BigInt.from(nanos));
  });

  test('W15 (Supply P3-2): two equal withdraw payouts of one tx are Unconfirmed twice, one row each', () {
    final id = createIdentity();
    final seed = _seedOf(id);
    for (final tip in [17, 20, 23]) {
      final ledger = ledgerAt(id, tip);
      final home = ledger.homeDest(id.address, paymentCode: id.paymentCode);
      // One withdraw tx, two outputs of the same value to the same dest: one
      // chain row names the tx, each note is its own coin.
      ledger.mergeChainTx(ShearTx(
        id: 'withdraw-9',
        from: 'reserve',
        to: home,
        units: BigInt.from(nanos),
        kind: 'withdraw',
        height: 9,
        confirmed: true,
      ));
      ledger.rememberNote({...sealedOn(home, seed, 9), 'kind': 'withdraw'});
      ledger.rememberNote({...sealedOn(home, seed, 9), 'kind': 'withdraw'});
      // 9 deep from tip 17: both coins are on the Anchoring line (owner card, 6 Dec 2026).
      expect(anchoringUnits(ledger, id), 2 * nanos, reason: 'tip $tip: both coins arriving, once each');
      expect(ledger.unconfirmedIncomingNanos(id.address, paymentCode: id.paymentCode).toInt(), 0);
      final rows = ledger.transactions.where((t) => t.kind == 'withdraw' && t.height == 9).toList();
      expect(rows, hasLength(2), reason: 'tip $tip: one row per coin');
      // A replay of the opened notes binds each note to its own row again.
      ledger.shearviewTxs(id.address);
      expect(ledger.transactions.where((t) => t.kind == 'withdraw' && t.height == 9), hasLength(2));
      expect(anchoringUnits(ledger, id), 2 * nanos);
    }
  });
}
